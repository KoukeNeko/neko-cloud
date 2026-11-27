package main

import (
	"context"
	"io/fs"
	"log"
	"os"
	"path"
	"strings"
	"time"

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

// walkIndex lists start (a file or folder) and everything under it, skipping Neko's own folders.
func walkIndex(root *os.Root, start string) []fileRow {
	var out []fileRow
	fs.WalkDir(root.FS(), start, func(p string, d fs.DirEntry, err error) error {
		if err != nil || p == "." {
			return nil // unreadable entries are skipped, not fatal
		}
		if strings.HasPrefix(d.Name(), ".neko") {
			if d.IsDir() {
				return fs.SkipDir
			}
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

// reindex rebuilds one library's rows in a single transaction, so search never sees it half done.
func (s *Server) reindex(ctx context.Context, l Library) error {
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return nil // offline library: keep its last known rows
	}
	rows := walkIndex(root, ".")
	root.Close()
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err := lockIndex(ctx, tx, l.ID); err != nil {
		return err
	}
	if len(rows) == 0 {
		// An empty folder where files were indexed is far likelier an unmounted disk than a
		// library emptied behind Neko's back: keep the old rows rather than blank out search.
		var had bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM file_index WHERE library_id = $1)`, l.ID).Scan(&had); err != nil || had {
			return err
		}
	}
	if _, err := tx.Exec(ctx, `DELETE FROM file_index WHERE library_id = $1`, l.ID); err != nil {
		return err
	}
	if err := copyRows(ctx, tx, l.ID, rows); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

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
		rows, err := s.db.Query(ctx, `SELECT id, name, path, photos FROM libraries`)
		if err == nil {
			libs, _ := pgx.CollectRows(rows, func(row pgx.CollectableRow) (Library, error) {
				var l Library
				return l, row.Scan(&l.ID, &l.Name, &l.Path, &l.Photos)
			})
			for _, l := range libs {
				if err := s.reindex(ctx, l); err != nil && ctx.Err() == nil {
					log.Printf("reindex %s: %v", l.Name, err)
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
func (s *Server) requestReindex() {
	select {
	case s.kick <- struct{}{}:
	default:
	}
}
