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

// walkIndex lists start (a file or folder) and everything under it, skipping the folders the scans
// skip: Neko's own, the NAS's thumbnails, recycle bin and snapshots, and .git. Those can hold more
// files than the library itself, and every row stays in memory until the pass is written.
func walkIndex(root *os.Root, start string) []fileRow {
	var out []fileRow
	fs.WalkDir(root.FS(), start, func(p string, d fs.DirEntry, err error) error {
		if err != nil || p == "." {
			return nil // unreadable entries are skipped, not fatal
		}
		if d.IsDir() && skipDir(d.Name()) {
			return fs.SkipDir
		}
		if strings.HasPrefix(d.Name(), ".neko") {
			return nil
		}
		if info, err := d.Info(); err == nil && (d.IsDir() || d.Type().IsRegular()) {
			out = append(out, fileRow{p, d.Name(), d.IsDir(), info.Size(), info.ModTime()})
		}
		return nil
	})
	return out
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
func (s *Server) reindexChanged(ctx context.Context, l Library) (bool, error) {
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return false, nil // offline library: keep its last known rows
	}
	rows := walkIndex(root, ".")
	root.Close()
	// The counts come from the walk alone, so the index status shows the totals before the rows land.
	photos, music := scanCounts(rows, l.PhotoFolder)
	if _, err := s.db.Exec(ctx, `UPDATE libraries SET music_files = $2,
		photo_files = CASE WHEN photos AND photo_folder = $4 THEN $3::int END WHERE id = $1`, l.ID, music, photos, l.PhotoFolder); err != nil {
		return false, err
	}
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return false, err
	}
	defer tx.Rollback(ctx)
	if err := lockIndex(ctx, tx, l.ID); err != nil {
		return false, err
	}
	prevRows, err := tx.Query(ctx, `SELECT rel_path, dir, size, mtime FROM file_index WHERE library_id = $1`, l.ID)
	if err != nil {
		return false, err
	}
	type snap struct {
		dir   bool
		size  int64
		mtime int64
	}
	prev := map[string]snap{}
	for prevRows.Next() {
		var rel string
		var dir bool
		var size int64
		var mtime time.Time
		if err := prevRows.Scan(&rel, &dir, &size, &mtime); err != nil {
			prevRows.Close()
			return false, err
		}
		prev[rel] = snap{dir, size, mtime.UTC().UnixMicro()}
	}
	if err := prevRows.Err(); err != nil {
		prevRows.Close()
		return false, err
	}
	prevRows.Close()

	if len(rows) == 0 && len(prev) > 0 {
		// An empty folder where files were indexed is far likelier an unmounted disk than a
		// library emptied behind Neko's back: keep the old rows rather than blank out search.
		return false, nil
	}
	// Write only what differs: rewriting every row of a big library each pass bloats the table
	// and keeps a slow disk busy for longer than the pass interval.
	var stale []string
	var fresh []fileRow
	for _, r := range rows {
		p, ok := prev[r.rel]
		delete(prev, r.rel)
		if ok && p.dir == r.dir && p.size == r.size && p.mtime == r.mtime.UTC().UnixMicro() {
			continue
		}
		if ok {
			stale = append(stale, r.rel)
		}
		fresh = append(fresh, r)
	}
	for rel := range prev { // gone from disk
		stale = append(stale, rel)
	}
	if len(stale) == 0 && len(fresh) == 0 {
		return false, tx.Commit(ctx)
	}
	if _, err := tx.Exec(ctx, `DELETE FROM file_index WHERE library_id = $1 AND rel_path = ANY($2)`, l.ID, stale); err != nil {
		return false, err
	}
	// A first index of a big library takes long enough to be cut off by a restart; committing in
	// batches keeps what was written, and the next pass's diff writes only the rest.
	for {
		batch := fresh[:min(len(fresh), indexBatch)]
		fresh = fresh[len(batch):]
		if err := copyRows(ctx, tx, l.ID, batch); err != nil {
			return false, err
		}
		if err := tx.Commit(ctx); err != nil {
			return false, err
		}
		if len(fresh) == 0 {
			return true, nil
		}
		if tx, err = s.db.Begin(ctx); err != nil {
			return false, err
		}
		defer tx.Rollback(ctx)
		if err := lockIndex(ctx, tx, l.ID); err != nil {
			return false, err
		}
	}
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
			rows, up := walkIndex(root, rel), ancestors(rel)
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

// scanCounts counts the files the scans track, outside skipped folders: photos and videos under the
// photo folder (jobScan) and audio anywhere (scanMusic).
func scanCounts(rows []fileRow, photoFolder string) (photos, music int) {
	skipped := func(rel string) bool { return slices.ContainsFunc(strings.Split(path.Dir(rel), "/"), skipDir) }
	for _, r := range rows {
		if r.dir {
			continue
		}
		if isAudio(r.name) && !skipped(r.rel) {
			music++
		}
		rel, ok := r.rel, true
		if photoFolder != "" {
			rel, ok = strings.CutPrefix(rel, photoFolder+"/")
		}
		if ok && mediaKind(r.name) != "" && utf8.ValidString(r.rel) && !skipped(rel) {
			photos++
		}
	}
	return photos, music
}
