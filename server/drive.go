package main

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path"
	"sort"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// Drive features on top of the plain file API: trash with restore, stars, search, recent,
// zip download and copies. Search and recent read the file index (index.go).

const searchLimit = 200

// likeArg escapes LIKE's wildcards so a search for "50%" means the text.
func likeArg(s string) string {
	return "%" + strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(s) + "%"
}

// indexed runs a file_index query and returns its rows as entries.
func (s *Server) indexed(r *http.Request, sql string, args ...any) ([]Entry, error) {
	rows, err := s.db.Query(r.Context(), `SELECT library_id::text, rel_path, name, dir, size, mtime FROM file_index f WHERE `+canSee(r, "f.library_id")+` AND `+sql, args...)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (Entry, error) {
		var e Entry
		return e, row.Scan(&e.Lib, &e.Path, &e.Name, &e.Dir, &e.Size, &e.Mtime)
	})
	if err == nil {
		err = s.annotate(r, out)
	}
	return out, err
}

// searchFiles matches every word of q inside file and folder names (case-insensitive);
// names that start with the query come first, then shorter names.
func (s *Server) searchFiles(w http.ResponseWriter, r *http.Request) error {
	q := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("q")))
	words := strings.Fields(q)
	if len(words) == 0 {
		return errBad("請輸入要搜尋的文字")
	}
	args := []any{q, r.URL.Query().Get("lib")}
	where := `($2 = '' OR f.library_id::text = $2)`
	for _, wd := range words {
		args = append(args, likeArg(wd))
		where += fmt.Sprintf(` AND lower(f.name) LIKE $%d`, len(args))
	}
	out, err := s.indexed(r, where+fmt.Sprintf(` ORDER BY NOT starts_with(lower(f.name), $1), length(f.name), f.name LIMIT %d`, searchLimit+1), args...)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"entries": out[:min(len(out), searchLimit)], "truncated": len(out) > searchLimit})
	return nil
}

const recentLimit = 50

// recentFiles is the most recently modified files across every library.
func (s *Server) recentFiles(w http.ResponseWriter, r *http.Request) error {
	out, err := s.indexed(r, fmt.Sprintf(`NOT f.dir ORDER BY f.mtime DESC LIMIT %d`, recentLimit))
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

// ---- stars ----

func (s *Server) listStarred(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT l.id::text, l.path, sf.rel_path FROM starred_files sf
		JOIN libraries l ON l.id = sf.library_id WHERE sf.user_id = $1 AND `+canSee(r, "l.id")+` ORDER BY sf.created_at DESC`, userOf(r).ID)
	if err != nil {
		return err
	}
	type star struct{ lib, dir, rel string }
	stars, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (star, error) {
		var st star
		err := row.Scan(&st.lib, &st.dir, &st.rel)
		return st, err
	})
	if err != nil {
		return err
	}
	roots := map[string]*os.Root{}
	defer func() {
		for _, rt := range roots {
			rt.Close()
		}
	}()
	out := []Entry{}
	for _, st := range stars {
		root, ok := roots[st.lib]
		if !ok {
			root, _ = os.OpenRoot(st.dir) // nil when the disk is offline
			roots[st.lib] = root
		}
		if root == nil {
			continue
		}
		info, err := root.Stat(st.rel)
		if err != nil {
			continue // deleted or moved outside Neko: hidden, and back if it returns
		}
		out = append(out, Entry{Name: info.Name(), Path: st.rel, Dir: info.IsDir(), Size: info.Size(), Mtime: info.ModTime(), Lib: st.lib})
	}
	if err := s.annotate(r, out); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

func (s *Server) setStar(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path string }
	if r.Method == http.MethodDelete {
		in.Lib, in.Path = r.URL.Query().Get("lib"), r.URL.Query().Get("path")
	} else if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.openFor(r, in.Lib, in.Path, false) // a star is the user's own, not a change to the library
	if err != nil {
		return err
	}
	defer root.Close()
	if r.Method == http.MethodDelete {
		_, err = s.db.Exec(r.Context(), `DELETE FROM starred_files WHERE user_id=$1 AND library_id=$2 AND rel_path=$3`, userOf(r).ID, lib.ID, rel)
	} else {
		if rel == "." {
			return errBad("不能為整個儲存空間加星號")
		}
		if _, err := root.Stat(rel); err != nil {
			return err
		}
		_, err = s.db.Exec(r.Context(), `INSERT INTO starred_files (user_id, library_id, rel_path) VALUES ($1,$2,$3)
			ON CONFLICT DO NOTHING`, userOf(r).ID, lib.ID, rel)
	}
	if err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// ---- trash ----

type trashItem struct {
	Entry
	From      string    `json:"from"` // where restore puts it back
	DeletedAt time.Time `json:"deletedAt"`
}

// trashOrigin guesses where an item came from by its <stamp>-<name> trash name, for items
// trashed before Neko recorded origins. The guess is the library root.
func trashOrigin(name string) (string, time.Time) {
	if len(name) > len(trashStamp)+1 && name[len(trashStamp)] == '-' {
		if t, err := time.ParseInLocation(trashStamp, name[:len(trashStamp)], time.Local); err == nil {
			return name[len(trashStamp)+1:], t
		}
	}
	return name, time.Time{}
}

// photoTrash is the library's trash items owned by Photos' "Recently deleted"; Drive leaves them alone.
func (s *Server) photoTrash(r *http.Request, lib string) (map[string]bool, error) {
	rows, err := s.db.Query(r.Context(), `SELECT trash_path FROM assets WHERE library_id::text = $1 AND trash_path IS NOT NULL`, lib)
	if err != nil {
		return nil, err
	}
	paths, err := pgx.CollectRows(rows, pgx.RowTo[string])
	out := map[string]bool{}
	for _, p := range paths {
		out[p] = true
	}
	return out, err
}

func (s *Server) listTrash(w http.ResponseWriter, r *http.Request) error {
	libs, err := s.libraries(r)
	if err != nil {
		return err
	}
	type origin struct {
		from string
		at   time.Time
	}
	known := map[string]origin{}
	rows, err := s.db.Query(r.Context(), `SELECT library_id::text, trash_path, orig_path, deleted_at FROM trash_files`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var lib, tp string
		var o origin
		if err := rows.Scan(&lib, &tp, &o.from, &o.at); err != nil {
			return err
		}
		known[lib+"\x00"+tp] = o
	}
	if err := rows.Err(); err != nil {
		return err
	}
	out := []trashItem{}
	for _, l := range libs {
		root, err := os.OpenRoot(l.Path)
		if err != nil {
			continue
		}
		photos, err := s.photoTrash(r, l.ID)
		if err != nil {
			root.Close()
			return err
		}
		des, _ := fs.ReadDir(root.FS(), trashDir) // no trash folder yet = empty
		for _, de := range des {
			tp := trashDir + "/" + de.Name()
			info, err := de.Info()
			if err != nil || photos[tp] || strings.HasPrefix(de.Name(), ".neko-part-") {
				continue
			}
			o, ok := known[l.ID+"\x00"+tp]
			if !ok {
				o.from, o.at = trashOrigin(de.Name())
				if o.at.IsZero() {
					o.at = info.ModTime()
				}
			}
			out = append(out, trashItem{Entry{Name: path.Base(o.from), Path: tp, Dir: de.IsDir(), Size: info.Size(), Mtime: info.ModTime(), Lib: l.ID}, o.from, o.at})
		}
		root.Close()
	}
	sort.Slice(out, func(i, j int) bool { return out[i].DeletedAt.After(out[j].DeletedAt) })
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

func (s *Server) restoreFile(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.open(r, in.Lib, in.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	if path.Dir(rel) != trashDir {
		return errBad("只能還原垃圾桶裡的項目")
	}
	if _, err := root.Lstat(rel); err != nil {
		return err
	}
	if photos, err := s.photoTrash(r, lib.ID); err != nil {
		return err
	} else if photos[rel] {
		return errBad("這是相片，請到相片的「最近刪除」還原")
	}
	var to string
	err = s.db.QueryRow(r.Context(), `SELECT orig_path FROM trash_files WHERE library_id=$1 AND trash_path=$2`, lib.ID, rel).Scan(&to)
	if errors.Is(err, pgx.ErrNoRows) {
		to, _ = trashOrigin(path.Base(rel))
	} else if err != nil {
		return err
	}
	if _, err := root.Lstat(to); err == nil {
		return httpError{409, "原本的位置已經有同名項目，請先改名或移走它"}
	}
	if err := root.MkdirAll(path.Dir(to), 0o755); err != nil {
		return err
	}
	err = s.relocate(r.Context(), root, lib.ID, rel, to, func(tx pgx.Tx) error {
		for _, t := range []string{"file_owners", "item_shares", "tracks"} { // stale rows of something deleted outside Neko
			if _, err := tx.Exec(r.Context(), `DELETE FROM `+t+` WHERE library_id = $1 AND `+under("rel_path"), lib.ID, to); err != nil {
				return err
			}
		}
		if err := repoint(r.Context(), tx, lib.ID, rel, to, "shares", "file_owners", "item_shares", "tracks"); err != nil {
			return err
		}
		if _, err := tx.Exec(r.Context(), `DELETE FROM trash_files WHERE library_id=$1 AND trash_path=$2`, lib.ID, rel); err != nil {
			return err
		}
		_, err := tx.Exec(r.Context(), `UPDATE assets SET missing = false WHERE library_id = $1 AND deleted_at IS NULL AND `+under("rel_path"), lib.ID, to)
		return err
	})
	if err != nil {
		return err
	}
	info, _ := root.Stat(to)
	s.logActivity(r.Context(), userOf(r).ID, lib.ID, to, info != nil && info.IsDir(), "restore", "")
	writeJSON(w, 200, map[string]string{"path": to})
	return nil
}

// emptyTrash permanently deletes everything in the trash of every library the user may edit,
// except photos waiting in Photos' "Recently deleted".
func (s *Server) emptyTrash(w http.ResponseWriter, r *http.Request) error {
	libs, err := s.libraries(r)
	if err != nil {
		return err
	}
	for _, l := range libs {
		if l.Role == "view" {
			continue
		}
		if err := s.emptyLibraryTrash(r, l); err != nil {
			return err
		}
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) emptyLibraryTrash(r *http.Request, l Library) error {
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return nil // offline disk: nothing to empty now
	}
	defer root.Close()
	photos, err := s.photoTrash(r, l.ID)
	if err != nil {
		return err
	}
	des, _ := fs.ReadDir(root.FS(), trashDir)
	for _, de := range des {
		if tp := trashDir + "/" + de.Name(); !photos[tp] {
			if err := s.destroy(r.Context(), root, l.ID, tp); err != nil {
				return err
			}
		}
	}
	return nil
}

// ---- copy and zip ----

// copyFile makes "<name> 的副本" next to a file or folder. Symlinks inside a folder are skipped.
func (s *Server) copyFile(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.open(r, in.Lib, in.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	src, err := root.Lstat(rel)
	if err != nil {
		return err
	}
	if rel == "." || nekoPath(rel) {
		return errBad("不能複製這個項目")
	}
	ext := path.Ext(rel)
	if src.IsDir() {
		ext = ""
	}
	to := freeName(root, path.Dir(rel), strings.TrimSuffix(path.Base(rel), ext)+" 的副本"+ext)
	err = fs.WalkDir(root.FS(), rel, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		dst := to + strings.TrimPrefix(p, rel)
		switch {
		case d.IsDir():
			return root.Mkdir(dst, 0o755)
		case d.Type().IsRegular():
			return copyOne(root, p, dst)
		}
		return nil
	})
	if err != nil {
		root.RemoveAll(to) // never leave a half copy behind
		return err
	}
	s.indexPaths(r.Context(), root, lib.ID, to)
	s.setOwner(r.Context(), userOf(r).ID, lib.ID, to)
	s.logActivity(r.Context(), userOf(r).ID, lib.ID, to, src.IsDir(), "copy", rel)
	err = fs.WalkDir(root.FS(), to, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return err
		}
		if !lib.Photos && !isAudio(p) {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		return s.trackFile(r.Context(), lib.ID, p, info)
	})
	if err != nil {
		return err
	}
	info, err := root.Stat(to)
	if err != nil {
		return err
	}
	writeJSON(w, 201, Entry{Name: info.Name(), Path: to, Dir: info.IsDir(), Size: info.Size(), Mtime: info.ModTime(), Lib: lib.ID})
	return nil
}

func copyOne(root *os.Root, from, to string) error {
	src, err := root.Open(from)
	if err != nil {
		return err
	}
	defer src.Close()
	dst, err := root.OpenFile(to, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	_, err = io.Copy(dst, src)
	if cerr := dst.Close(); err == nil {
		err = cerr
	}
	return err
}

// trashDays is how long Drive keeps trashed items before deleting them for good.
const trashDays = 30

// purgeTrash permanently deletes Drive trash older than trashDays. Photos' "Recently deleted"
// is not in trash_files, so it is left alone. Offline disks are retried next time.
func (s *Server) purgeTrash(ctx context.Context) error {
	rows, err := s.db.Query(ctx, `SELECT t.library_id::text, l.path, t.trash_path FROM trash_files t
		JOIN libraries l ON l.id = t.library_id WHERE t.deleted_at < now() - make_interval(days => $1)`, trashDays)
	if err != nil {
		return err
	}
	type item struct{ lib, dir, rel string }
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (item, error) {
		var it item
		return it, row.Scan(&it.lib, &it.dir, &it.rel)
	})
	if err != nil {
		return err
	}
	for _, it := range items {
		root, err := os.OpenRoot(it.dir)
		if err != nil {
			continue // offline disk: try again next hour
		}
		if err := s.destroy(ctx, root, it.lib, it.rel); err != nil {
			log.Printf("purge %s: %v", it.rel, err)
		}
		root.Close()
	}
	return nil
}

// destroy deletes a trash item for good: its rows (trash entry, share links, photo rows), the
// files and their history. The rows go in a transaction that commits only once the disk is
// done, so a failed delete leaves the item in the trash, still listed and still retryable.
func (s *Server) destroy(ctx context.Context, root *os.Root, libID, rel string) error {
	return pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		for _, q := range []string{
			`DELETE FROM trash_files WHERE library_id::text = $1 AND ` + under("trash_path"),
			`DELETE FROM shares WHERE library_id::text = $1 AND ` + under("rel_path"),
			`DELETE FROM file_owners WHERE library_id::text = $1 AND ` + under("rel_path"),
			`DELETE FROM item_shares WHERE library_id::text = $1 AND ` + under("rel_path"),
			`UPDATE assets SET missing = true WHERE library_id::text = $1 AND ` + under("rel_path"),
		} {
			if _, err := tx.Exec(ctx, q, libID, rel); err != nil {
				return err
			}
		}
		if err := root.RemoveAll(rel); err != nil {
			return err
		}
		return dropVersions(root, rel)
	})
}

func (s *Server) zipFiles(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, _, _, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	var rels []string
	for _, p := range q["path"] {
		rt, _, rel, err := s.open(r, q.Get("lib"), p) // each path: a user with one shared item may zip only inside it
		if err != nil {
			return err
		}
		rt.Close()
		rels = append(rels, rel)
	}
	return writeZip(w, root.FS(), rels, "Neko Cloud 下載")
}

// writeZip streams files and folders as one zip. Paths are checked before anything is sent;
// a failure mid-stream aborts the connection so the browser reports a failed download
// instead of saving a truncated zip.
func writeZip(w http.ResponseWriter, fsys fs.FS, rels []string, fallback string) error {
	if len(rels) == 0 {
		return errBad("請選擇要下載的項目")
	}
	for _, rel := range rels {
		if _, err := fs.Stat(fsys, rel); err != nil {
			return err
		}
	}
	name := fallback
	if len(rels) == 1 && rels[0] != "." {
		name = path.Base(rels[0])
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", "attachment; filename*=UTF-8''"+urlEscape(name+".zip"))
	zw := zip.NewWriter(w)
	for _, rel := range rels {
		base := path.Dir(rel)
		err := fs.WalkDir(fsys, rel, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if p != rel && strings.HasPrefix(d.Name(), ".neko") {
				if d.IsDir() {
					return fs.SkipDir
				}
				return nil
			}
			if p == "." {
				return nil // zipping a whole library: its contents go at the top level
			}
			if !d.IsDir() && !d.Type().IsRegular() {
				return nil // symlinks could point outside what was asked for
			}
			name := p
			if base != "." {
				name = strings.TrimPrefix(p, base+"/")
			}
			if d.IsDir() {
				_, err := zw.Create(name + "/")
				return err
			}
			info, err := d.Info()
			if err != nil {
				return err
			}
			hdr, err := zip.FileInfoHeader(info)
			if err != nil {
				return err
			}
			hdr.Name, hdr.Method = name, zip.Deflate
			fw, err := zw.CreateHeader(hdr)
			if err != nil {
				return err
			}
			f, err := fsys.Open(p)
			if err != nil {
				return err
			}
			defer f.Close()
			_, err = io.Copy(fw, f)
			return err
		})
		if err != nil {
			log.Printf("zip %s: %v", rel, err)
			panic(http.ErrAbortHandler)
		}
	}
	return zw.Close()
}
