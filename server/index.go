package main

import (
	"context"
	"io/fs"
	"log"
	"os"
	"path"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// The file index (table file_index) lets search and "recent" answer from Postgres instead of
// walking disks. Writes through Neko update it in place (indexPaths); a full rebuild per library
// (reindex) runs at start, when a library is added and every reindexEvery, to catch changes made
// outside Neko (SMB, rsync).
const reindexEvery = 15 * time.Minute

type fileRow struct {
	rel, name string
	dir       bool
	size      int64
	mtime     time.Time
}

// walkIndex calls emit for start (a file or folder) and everything under it, in rel_path byte order
// (the column is COLLATE "C"), so a full pass can be merged with the stored rows without holding
// either side in memory. It skips the folders the scans skip: Neko's own, the NAS's thumbnails,
// recycle bin and snapshots, and .git. Unreadable entries are skipped, not fatal.
func walkIndex(root *os.Root, start string, emit func(fileRow) error) error {
	info, err := root.Lstat(start)
	if err != nil {
		return nil
	}
	if start != "." {
		if indexSkipped(path.Base(start), info.IsDir()) || !info.IsDir() && !info.Mode().IsRegular() {
			return nil
		}
		if err := emit(fileRow{start, path.Base(start), info.IsDir(), info.Size(), info.ModTime()}); err != nil {
			return err
		}
	}
	if !info.IsDir() {
		return nil
	}
	return walkIndexDir(root, start, emit)
}

func indexSkipped(name string, dir bool) bool {
	return dir && skipDir(name) || strings.HasPrefix(name, ".neko")
}

func walkIndexDir(root *os.Root, dir string, emit func(fileRow) error) error {
	entries, err := fs.ReadDir(root.FS(), dir)
	if err != nil {
		return nil
	}
	// A folder's own row sorts by its name and its contents by name + "/": "a" < "a-b" < "a/x".
	type step struct {
		key     string
		e       fs.DirEntry
		descend bool
	}
	steps := make([]step, 0, len(entries))
	for _, e := range entries {
		if indexSkipped(e.Name(), e.IsDir()) {
			continue
		}
		steps = append(steps, step{e.Name(), e, false})
		if e.IsDir() {
			steps = append(steps, step{e.Name() + "/", e, true})
		}
	}
	slices.SortFunc(steps, func(a, b step) int { return strings.Compare(a.key, b.key) })
	for _, st := range steps {
		rel := path.Join(dir, st.e.Name())
		if st.descend {
			if err := walkIndexDir(root, rel, emit); err != nil {
				return err
			}
			continue
		}
		if info, err := st.e.Info(); err == nil && (st.e.IsDir() || st.e.Type().IsRegular()) {
			if err := emit(fileRow{rel, st.e.Name(), st.e.IsDir(), info.Size(), info.ModTime()}); err != nil {
				return err
			}
		}
	}
	return nil
}

func copyRows(ctx context.Context, tx pgx.Tx, lib string, rows []fileRow) error {
	_, err := tx.CopyFrom(ctx, pgx.Identifier{"file_index"}, []string{"library_id", "rel_path", "name", "dir", "size", "mtime"},
		pgx.CopyFromSlice(len(rows), func(i int) ([]any, error) {
			r := rows[i]
			return []any{lib, r.rel, r.name, r.dir, r.size, r.mtime}, nil
		}))
	return err
}

// reindex brings one library's rows up to date with the disk.
func (s *Server) reindex(ctx context.Context, l Library) error {
	_, err := s.reindexChanged(ctx, l)
	return err
}

// reindexChanged is reindex that also reports whether the library's files on disk differed from
// the previous index snapshot (so periodic rescans catch external changes even when fsnotify misses).
// The walk and the stored rows (both in rel_path order) are merged as they stream, so memory stays
// at one batch however many files the library holds.
func (s *Server) reindexChanged(ctx context.Context, l Library) (bool, error) {
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return false, nil // offline library: keep its last known rows
	}
	defer root.Close()
	stored, err := s.db.Query(ctx, `SELECT rel_path, dir, size, mtime FROM file_index WHERE library_id = $1 ORDER BY rel_path`, l.ID)
	if err != nil {
		return false, err
	}
	defer stored.Close()
	var prev fileRow
	more := true
	next := func() error {
		if more = stored.Next(); more {
			return stored.Scan(&prev.rel, &prev.dir, &prev.size, &prev.mtime)
		}
		return stored.Err()
	}
	if err := next(); err != nil {
		return false, err
	}

	// Write only what differs: rewriting every row of a big library each pass bloats the table and
	// keeps a slow disk busy for longer than the pass interval. Each batch commits on its own, so a
	// first index cut off by a restart keeps what it wrote.
	var put []fileRow
	var gone []string
	changed := false
	flush := func() error {
		if len(put) == 0 && len(gone) == 0 {
			return nil
		}
		changed = true
		tx, err := s.db.Begin(ctx)
		if err != nil {
			return err
		}
		defer tx.Rollback(ctx)
		if err := lockIndex(ctx, tx, l.ID); err != nil {
			return err
		}
		// Clearing the new paths too drops a row an upload indexed since the stored rows were read.
		for _, r := range put {
			gone = append(gone, r.rel)
		}
		if _, err := tx.Exec(ctx, `DELETE FROM file_index WHERE library_id = $1 AND rel_path = ANY($2)`, l.ID, gone); err != nil {
			return err
		}
		if err := copyRows(ctx, tx, l.ID, put); err != nil {
			return err
		}
		put, gone = put[:0], gone[:0]
		return tx.Commit(ctx)
	}
	seen, photos, music := 0, 0, 0
	err = walkIndex(root, ".", func(r fileRow) error {
		seen++
		photo, audio := scanCounted(r, l.PhotoFolder)
		photos, music = photos+b2i(photo), music+b2i(audio)
		for more && prev.rel < r.rel { // gone from disk
			gone = append(gone, prev.rel)
			if err := next(); err != nil {
				return err
			}
		}
		if more && prev.rel == r.rel {
			same := prev.dir == r.dir && prev.size == r.size && prev.mtime.UnixMicro() == r.mtime.UnixMicro()
			if err := next(); err != nil {
				return err
			}
			if same {
				return nil
			}
		}
		put = append(put, r)
		if len(put)+len(gone) >= indexBatch {
			return flush()
		}
		return nil
	})
	if err != nil {
		return changed, err
	}
	if seen == 0 {
		// An empty folder where files were indexed is far likelier an unmounted disk than a
		// library emptied behind Neko's back: keep the old rows rather than blank out search.
		return false, nil
	}
	if _, err := s.db.Exec(ctx, `UPDATE libraries SET music_files = $2,
		photo_files = CASE WHEN photos AND photo_folder = $4 THEN $3::int END WHERE id = $1`, l.ID, music, photos, l.PhotoFolder); err != nil {
		return changed, err
	}
	for ; more; err = next() {
		if err != nil {
			return changed, err
		}
		gone = append(gone, prev.rel)
		if len(gone) >= indexBatch {
			if err := flush(); err != nil {
				return changed, err
			}
		}
	}
	if err != nil {
		return changed, err
	}
	return changed, flush()
}

var indexBatch = 50_000 // rows per commit; a var so tests can use small batches

// indexPaths refreshes the rows for each rel (and everything under it) after a write, plus the
// folders above it, which an upload may have just created.
func (s *Server) indexPaths(ctx context.Context, root *os.Root, lib string, rels ...string) {
	err := func() error {
		tx, err := s.db.Begin(ctx)
		if err != nil {
			return err
		}
		defer tx.Rollback(ctx)
		if err := lockIndex(ctx, tx, lib); err != nil {
			return err
		}
		for _, rel := range rels {
			if rel == "." || rel == "" || nekoPath(rel) { // trash and history are never indexed
				continue
			}
			// rel_path is COLLATE "C", so "rel/" .. "rel0" is exactly the subtree ('0' follows '/').
			if _, err := tx.Exec(ctx, `DELETE FROM file_index WHERE library_id = $1 AND (rel_path = $2 OR (rel_path > $2 || '/' AND rel_path < $2 || '0'))`, lib, rel); err != nil {
				return err
			}
			var rows []fileRow
			walkIndex(root, rel, func(r fileRow) error { rows = append(rows, r); return nil })
			up := ancestors(rel)
			for _, dir := range up {
				if info, err := root.Stat(dir); err == nil {
					rows = append(rows, fileRow{dir, path.Base(dir), true, info.Size(), info.ModTime()})
				}
			}
			if _, err := tx.Exec(ctx, `DELETE FROM file_index WHERE library_id = $1 AND rel_path = ANY($2)`, lib, up); err != nil {
				return err
			}
			if err := copyRows(ctx, tx, lib, rows); err != nil {
				return err
			}
		}
		return tx.Commit(ctx)
	}()
	if err != nil {
		log.Printf("index %s %v: %v", lib, rels, err) // the next full rebuild repairs it
	}
}

// lockIndex serialises index writes per library until the transaction ends: two uploads into one
// folder each delete-then-copy the shared parent rows, and without it the later commit hit
// file_index_pkey because neither delete saw the other's uncommitted rows.
func lockIndex(ctx context.Context, tx pgx.Tx, lib string) error {
	_, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext('file_index:' || $1))`, lib)
	return err
}

func ancestors(rel string) []string {
	var out []string
	for dir := path.Dir(rel); dir != "."; dir = path.Dir(dir) {
		out = append(out, dir)
	}
	return out
}

// indexLoop rebuilds every library at start and then every reindexEvery; kick asks for an early
// pass (a library was just added).
func (s *Server) indexLoop(ctx context.Context) {
	for {
		rows, err := s.db.Query(ctx, `SELECT id, name, path, photos, photo_folder FROM libraries`)
		if err == nil {
			libs, _ := pgx.CollectRows(rows, func(row pgx.CollectableRow) (Library, error) {
				var l Library
				return l, row.Scan(&l.ID, &l.Name, &l.Path, &l.Photos, &l.PhotoFolder)
			})
			for _, l := range libs {
				changed, err := s.reindexChanged(ctx, l)
				if err != nil && ctx.Err() == nil {
					log.Printf("reindex %s: %v", l.Name, err)
					continue
				}
				if changed {
					if err := s.enqueue(ctx, "scan_library", map[string]string{"library": l.ID}); err != nil && ctx.Err() == nil {
						log.Printf("reindex scan %s: %v", l.Name, err)
					}
				}
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-s.kick:
		case <-time.After(reindexEvery):
		}
	}
}

// requestReindex wakes indexLoop without blocking; one pending wake is enough.
func (s *Server) requestReindex() { s.signal(s.kick, sigReindex) }

// scanCounted reports whether r is a file the scans track, outside skipped folders: a photo or video
// under the photo folder (jobScan) or audio anywhere (scanMusic).
func scanCounted(r fileRow, photoFolder string) (photo, audio bool) {
	if r.dir {
		return false, false
	}
	skipped := func(rel string) bool { return slices.ContainsFunc(strings.Split(path.Dir(rel), "/"), skipDir) }
	audio = isAudio(r.name) && !skipped(r.rel)
	rel, ok := r.rel, true
	if photoFolder != "" {
		rel, ok = strings.CutPrefix(rel, photoFolder+"/")
	}
	photo = ok && mediaKind(r.name) != "" && utf8.ValidString(r.rel) && !skipped(rel)
	return photo, audio
}

func b2i(b bool) int {
	if b {
		return 1
	}
	return 0
}
