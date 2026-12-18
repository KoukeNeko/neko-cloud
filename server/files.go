package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type Library struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Path        string `json:"path"`
	Photos      bool   `json:"photos"`
	PhotoFolder string `json:"-"`
	Total       uint64 `json:"total,omitempty"` // size of the disk the library lives on
	Free        uint64 `json:"free,omitempty"`
	Role        string `json:"role,omitempty"` // the signed-in user's access: owner, edit or view
}

// canSee is a SQL condition: the signed-in user may see rows whose library is col.
// The user id is spliced in rather than bound so callers keep their own $n numbering;
// it is our own users.id from the session, never client input.
func canSee(r *http.Request, col string) string {
	if u := userOf(r); !u.IsAdmin {
		return "lib_role(" + col + ", '" + u.ID + "'::uuid) IS NOT NULL"
	}
	return "TRUE"
}

const (
	trashDir   = ".neko-trash"
	trashStamp = "20060102-150405" // trash names are <stamp>-<original name>
)

func (s *Server) library(ctx context.Context, id string) (Library, error) {
	var l Library
	err := s.db.QueryRow(ctx, `SELECT id, name, path, photos, photo_folder FROM libraries WHERE id::text=$1`, id).
		Scan(&l.ID, &l.Name, &l.Path, &l.Photos, &l.PhotoFolder)
	return l, err
}

// cleanRel turns a client path ("/a/b", "a\\b", "") into a root-relative path.
// os.Root does the real confinement (rejects "..", absolute paths and escaping symlinks).
func cleanRel(p string) string {
	p = path.Clean("/" + strings.ReplaceAll(p, "\\", "/"))
	if p == "/" {
		return "."
	}
	return p[1:]
}

// open resolves ?lib= and ?path= into an os.Root plus a root-relative path, for a user
// allowed in: reads (GET, HEAD) need view access, anything else needs edit.
func (s *Server) open(r *http.Request, lib, rel string) (*os.Root, Library, string, error) {
	return s.openFor(r, lib, rel, r.Method != "GET" && r.Method != "HEAD")
}

// openFor is open with the access level spelled out, for writes that only touch the user's
// own data (a star) and so need just view access.
func (s *Server) openFor(r *http.Request, lib, rel string, write bool) (*os.Root, Library, string, error) {
	var l Library
	var role *string
	err := s.db.QueryRow(r.Context(), `SELECT id, name, path, photos, lib_role(id, $2::uuid) FROM libraries WHERE id::text=$1`,
		lib, userOf(r).ID).Scan(&l.ID, &l.Name, &l.Path, &l.Photos, &role)
	if err == nil && role == nil && !nekoPath(cleanRel(rel)) && s.itemShared(r, l.ID, cleanRel(rel)) {
		view := "view" // one item shared with this user: read-only, and only inside it
		role = &view
	}
	if err != nil || role == nil { // no access looks the same as no library
		return nil, l, "", errNotFound("找不到這個儲存空間")
	}
	if l.Role = *role; l.Role == "view" && write {
		return nil, l, "", httpError{403, "你只能檢視「" + l.Name + "」，不能修改"}
	}
	root, err := openRoot(l)
	return root, l, cleanRel(rel), err
}

func openRoot(l Library) (*os.Root, error) {
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return nil, httpError{503, "儲存空間的資料夾無法存取：" + l.Name}
	}
	return root, nil
}

// libraries lists what the signed-in user can see, with their role in each.
func (s *Server) libraries(r *http.Request) ([]Library, error) {
	rows, err := s.db.Query(r.Context(), `SELECT id, name, path, photos, role FROM
		(SELECT *, lib_role(id, $1::uuid) role FROM libraries) l WHERE role IS NOT NULL ORDER BY name`, userOf(r).ID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (Library, error) {
		var l Library
		err := row.Scan(&l.ID, &l.Name, &l.Path, &l.Photos, &l.Role)
		return l, err
	})
}

func (s *Server) listLibraries(w http.ResponseWriter, r *http.Request) error {
	out, err := s.libraries(r)
	if err != nil {
		return err
	}
	for i := range out {
		out[i].Total, out[i].Free, _ = diskUsage(out[i].Path)
		if !userOf(r).IsAdmin {
			out[i].Path = "" // host paths are admin-only detail
		}
	}
	writeJSON(w, 200, out)
	return nil
}

// rescanLibraries is what pull-to-refresh asks for: look again for files added to the NAS outside Neko,
// in the libraries the user can see (or just the lib= ones). A library already being scanned, or scanned
// in the last minute, is skipped, so pulling repeatedly costs nothing.
func (s *Server) rescanLibraries(w http.ResponseWriter, r *http.Request) error {
	tag, err := s.db.Exec(r.Context(), `INSERT INTO jobs (kind, payload)
		SELECT 'scan_library', jsonb_build_object('library', l.id::text) FROM libraries l
		WHERE `+canSee(r, "l.id")+libsOnly(r, "l.id")+`
		AND NOT EXISTS (SELECT 1 FROM jobs j WHERE j.kind = 'scan_library' AND j.payload->>'library' = l.id::text
			AND (j.status IN ('queued', 'running') OR j.updated_at > now() - interval '1 minute'))`)
	if err != nil {
		return err
	}
	s.requestReindex()
	if tag.RowsAffected() > 0 {
		s.wakeWorkers()
	}
	writeJSON(w, 202, map[string]int64{"queued": tag.RowsAffected()})
	return nil
}

type Entry struct {
	Name  string    `json:"name"`
	Path  string    `json:"path"`
	Dir   bool      `json:"dir"`
	Size  int64     `json:"size"`
	Mtime time.Time `json:"mtime"`
	Lib   string    `json:"lib,omitempty"`
	Asset string    `json:"asset,omitempty"` // photo id when a thumbnail exists
	Star  bool      `json:"starred,omitempty"`
	Owner string    `json:"owner,omitempty"`  // who created it through Neko, else the library's owner
	Items *int      `json:"items,omitempty"`  // a folder's entry count, in listings
	Share bool      `json:"shared,omitempty"` // shared with other users one by one
}

// annotate fills in thumbnails and the caller's stars for entries that already carry Lib.
func (s *Server) annotate(r *http.Request, es []Entry) error {
	if len(es) == 0 {
		return nil
	}
	libs, paths := make([]string, len(es)), make([]string, len(es))
	at := map[string]int{}
	for i, e := range es {
		libs[i], paths[i] = e.Lib, e.Path
		at[e.Lib+"\x00"+e.Path] = i
	}
	rows, err := s.db.Query(r.Context(), `
		SELECT k.lib, k.p, a.id::text, sf.user_id IS NOT NULL, coalesce(ou.username, lu.username, ''),
		       EXISTS (SELECT 1 FROM item_shares i WHERE i.library_id::text = k.lib AND i.rel_path = k.p)
		FROM unnest($1::text[], $2::text[]) AS k(lib, p)
		LEFT JOIN assets a ON a.library_id::text = k.lib AND a.rel_path = k.p AND a.thumb_ready AND a.deleted_at IS NULL
		LEFT JOIN starred_files sf ON sf.user_id = $3 AND sf.library_id::text = k.lib AND sf.rel_path = k.p
		LEFT JOIN file_owners fo ON fo.library_id::text = k.lib AND fo.rel_path = k.p
		LEFT JOIN users ou ON ou.id = fo.user_id
		LEFT JOIN libraries l ON l.id::text = k.lib
		LEFT JOIN users lu ON lu.id = l.owner_id`, libs, paths, userOf(r).ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var lib, p string
		var asset *string
		var star bool
		var owner string
		var shared bool
		if err := rows.Scan(&lib, &p, &asset, &star, &owner, &shared); err != nil {
			return err
		}
		e := &es[at[lib+"\x00"+p]]
		e.Star, e.Owner, e.Share = star, owner, shared
		if asset != nil {
			e.Asset = *asset
		}
	}
	return rows.Err()
}

func (s *Server) listDir(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	d, err := root.Open(rel)
	if err != nil {
		return err
	}
	defer d.Close()
	des, err := d.ReadDir(-1)
	if err != nil {
		return errBad("這不是資料夾")
	}
	out := []Entry{}
	for _, de := range des {
		if strings.HasPrefix(de.Name(), ".neko") && rel == "." && de.Name() != trashDir {
			continue
		}
		info, err := de.Info()
		if err != nil {
			continue
		}
		e := Entry{Name: de.Name(), Path: path.Join(rel, de.Name()), Dir: de.IsDir(), Size: info.Size(), Mtime: info.ModTime(), Lib: lib.ID}
		if e.Dir {
			e.Items = countItems(root, e.Path)
		}
		out = append(out, e)
	}
	if err := s.annotate(r, out); err != nil {
		return err
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Dir != out[j].Dir {
			return out[i].Dir
		}
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	writeJSON(w, 200, map[string]any{"path": rel, "entries": out})
	return nil
}

func (s *Server) statFile(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	info, err := root.Stat(rel)
	if err != nil {
		return err
	}
	e := []Entry{{Name: info.Name(), Path: rel, Dir: info.IsDir(), Size: info.Size(), Mtime: info.ModTime(), Lib: lib.ID}}
	if e[0].Dir {
		e[0].Items = countItems(root, rel)
	}
	if err := s.annotate(r, e); err != nil {
		return err
	}
	writeJSON(w, 200, e[0])
	return nil
}

// countItems is how many entries a folder shows (Neko's own folders excluded); nil if unreadable.
func countItems(root *os.Root, rel string) *int {
	d, err := root.Open(rel)
	if err != nil {
		return nil
	}
	defer d.Close()
	names, err := d.Readdirnames(-1)
	if err != nil {
		return nil
	}
	n := 0
	for _, name := range names {
		if !strings.HasPrefix(name, ".neko") {
			n++
		}
	}
	return &n
}

func (s *Server) download(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, _, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	return serveFile(w, r, root, rel, q.Get("inline") == "1")
}

// serveFile sends a file as a download, or inline for the web preview. Inline files are
// sandboxed (except PDF, which the browser's viewer needs) so an uploaded HTML or SVG can't
// run script on this origin.
func serveFile(w http.ResponseWriter, r *http.Request, root *os.Root, rel string, inline bool) error {
	f, err := root.Open(rel)
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if info.IsDir() {
		return errBad("無法下載資料夾")
	}
	disp := "attachment"
	if inline {
		disp = "inline"
		if !strings.EqualFold(path.Ext(info.Name()), ".pdf") {
			w.Header().Set("Content-Security-Policy", "sandbox")
		}
	}
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", disp+"; filename*=UTF-8''"+urlEscape(info.Name()))
	http.ServeContent(w, r, info.Name(), info.ModTime(), f) // handles Range for video seeking
	return nil
}

// upload streams the body to a temp file, then renames it into place so a
// cut connection never leaves a half-written file under the real name.
func (s *Server) upload(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	if rel == "." {
		return errBad("路徑必須是檔案")
	}
	body, want, done, err := s.uploadBody(r)
	if err != nil {
		return err
	}
	defer done()
	overwrite, keepBoth := q.Get("overwrite") == "1", q.Get("rename") == "1"
	if !overwrite && !keepBoth {
		if _, err := root.Lstat(rel); err == nil {
			return httpError{409, "檔案已經存在"}
		}
	}
	created := []string{} // folders this upload creates belong to the uploader too
	for _, dir := range ancestors(rel) {
		if _, err := root.Stat(dir); err != nil {
			created = append(created, dir)
		}
	}
	if err := root.MkdirAll(path.Dir(rel), 0o755); err != nil {
		return err
	}
	b := make([]byte, 6)
	rand.Read(b)
	tmp := path.Join(path.Dir(rel), ".neko-part-"+hex.EncodeToString(b))
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	defer root.Remove(tmp)
	n, err := io.Copy(f, body)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && want >= 0 && n != want {
		err = errBad("上傳中斷，檔案不完整")
	}
	if err != nil {
		return err
	}
	if ms, perr := strconv.ParseInt(r.Header.Get("X-Mtime"), 10, 64); perr == nil {
		t := time.UnixMilli(ms)
		root.Chtimes(tmp, t, t) // keep the original capture time for backups
	}
	var saved string
	if overwrite {
		if old, err := root.Lstat(rel); err == nil && old.Mode().IsRegular() {
			if saved, err = saveVersion(root, rel); err != nil {
				return err
			}
		}
		if err := root.Rename(tmp, rel); err != nil {
			if saved != "" {
				return errors.Join(err, moveFileNoReplace(root, saved, rel))
			}
			return err
		}
	} else {
		dir, name := path.Dir(rel), path.Base(rel)
		for {
			err := root.Link(tmp, rel)
			if err == nil {
				break
			}
			if !errors.Is(err, os.ErrExist) {
				return err
			}
			if !keepBoth {
				return httpError{409, "檔案已經存在"}
			}
			if err := r.Context().Err(); err != nil {
				return err
			}
			rel = freeName(root, dir, name)
		}
	}
	s.indexPaths(r.Context(), root, lib.ID, rel)
	uid := userOf(r).ID
	if saved != "" {
		s.logActivity(r.Context(), uid, lib.ID, rel, false, "modify", "")
	} else {
		s.setOwner(r.Context(), uid, lib.ID, append(created, rel)...)
		s.logActivity(r.Context(), uid, lib.ID, rel, false, "upload", "")
	}
	info, err := root.Stat(rel)
	if err != nil {
		return err
	}
	if lib.Photos || isAudio(rel) { // music is indexed in every library
		if err := s.trackFile(r.Context(), lib.ID, rel, info); err != nil {
			return err
		}
	}
	writeJSON(w, 201, Entry{Name: info.Name(), Path: rel, Size: info.Size(), Mtime: info.ModTime()})
	return nil
}

func (s *Server) mkdir(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.open(r, in.Lib, in.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := root.Mkdir(rel, 0o755); err != nil {
		return err
	}
	s.indexPaths(r.Context(), root, lib.ID, rel)
	s.setOwner(r.Context(), userOf(r).ID, lib.ID, rel)
	s.logActivity(r.Context(), userOf(r).ID, lib.ID, rel, true, "mkdir", "")
	w.WriteHeader(204)
	return nil
}

func (s *Server) move(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, From, To string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, from, err := s.open(r, in.Lib, in.From)
	if err != nil {
		return err
	}
	defer root.Close()
	to := cleanRel(in.To)
	if from == "." || to == "." {
		return errBad("不能移動儲存空間的根目錄")
	}
	if nekoPath(from) || nekoPath(to) { // trash and version history have their own endpoints
		return errBad("不能移進或移出 Neko 的系統資料夾")
	}
	if _, err := root.Stat(to); err == nil {
		return httpError{409, "目的地已經有同名項目"}
	}
	err = s.relocate(r.Context(), root, lib.ID, from, to, func(tx pgx.Tx) error {
		// Photos (albums etc.), stars and share links follow the move. A star left on the
		// destination by a file deleted outside Neko would collide, so drop it first.
		for _, t := range []string{"starred_files", "file_owners", "item_shares", "tracks"} {
			if _, err := tx.Exec(r.Context(), `DELETE FROM `+t+` WHERE library_id = $1 AND `+under("rel_path"), lib.ID, to); err != nil {
				return err
			}
		}
		return repoint(r.Context(), tx, lib.ID, from, to, "assets", "starred_files", "shares", "file_owners", "item_shares", "file_activity", "tracks")
	})
	if err != nil {
		return err
	}
	info, _ := root.Stat(to)
	if path.Dir(from) == path.Dir(to) {
		s.logActivity(r.Context(), userOf(r).ID, lib.ID, to, info != nil && info.IsDir(), "rename", path.Base(from))
	} else {
		s.logActivity(r.Context(), userOf(r).ID, lib.ID, to, info != nil && info.IsDir(), "move", from)
	}
	w.WriteHeader(204)
	return nil
}

// relocate renames from to to on disk, history included, then runs fix in one database
// transaction. If the database part fails the disk is put back, so the two never disagree.
func (s *Server) relocate(ctx context.Context, root *os.Root, libID, from, to string, fix func(pgx.Tx) error) error {
	if err := root.Rename(from, to); err != nil {
		return err
	}
	if err := moveVersions(root, from, to); err != nil {
		root.Rename(to, from)
		return err
	}
	if err := pgx.BeginFunc(ctx, s.db, fix); err != nil {
		moveVersions(root, to, from)
		root.Rename(to, from)
		return err
	}
	s.indexPaths(ctx, root, libID, from, to)
	return nil
}

// repoint makes rows in tables that point at from (or inside it) point at to.
func repoint(ctx context.Context, tx pgx.Tx, libID, from, to string, tables ...string) error {
	for _, t := range tables {
		where := under("rel_path")
		if t == "assets" {
			where += " AND deleted_at IS NULL"
		}
		if _, err := tx.Exec(ctx, `UPDATE `+t+` SET rel_path = $3 || substr(rel_path, length($2) + 1)
			WHERE library_id = $1 AND `+where, libID, from, to); err != nil {
			return err
		}
	}
	return nil
}

// under matches a path column equal to $2 or anything inside that folder.
func under(col string) string {
	return "(" + col + " = $2 OR left(" + col + ", length($2) + 1) = $2 || '/')"
}

// freeName returns dir/name, or dir/"stem (2).ext", "stem (3).ext"… whichever is free.
func freeName(root *os.Root, dir, name string) string {
	ext := path.Ext(name)
	stem := strings.TrimSuffix(name, ext)
	for i := 2; ; i++ {
		p := path.Join(dir, name)
		if _, err := root.Lstat(p); err != nil {
			return p
		}
		name = fmt.Sprintf("%s (%d)%s", stem, i, ext)
	}
}

// moveFileNoReplace publishes an existing file without replacing a concurrent writer's file.
func moveFileNoReplace(root *os.Root, from, to string) error {
	if err := root.Link(from, to); err != nil {
		return err
	}
	if err := root.Remove(from); err != nil {
		return errors.Join(err, root.Remove(to))
	}
	return nil
}

// deleteFile moves into the library's .neko-trash instead of destroying data.
// ?permanent=1 is only honoured for items already in the trash.
func (s *Server) deleteFile(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	if rel == "." || rel == trashDir {
		return errBad("不能刪除根目錄或垃圾桶")
	}
	orig, err := root.Lstat(rel)
	if err != nil {
		return err
	}
	if strings.HasPrefix(rel, trashDir+"/") {
		if q.Get("permanent") != "1" {
			return errBad("項目已在垃圾桶；要永久刪除請加上 permanent=1")
		}
		if err := s.destroy(r.Context(), root, lib.ID, rel); err != nil {
			return err
		}
		w.WriteHeader(204)
		return nil
	}
	if err := root.MkdirAll(trashDir, 0o755); err != nil {
		return err
	}
	// freeName: two deletes of the same name in one second must not overwrite each other.
	to := freeName(root, trashDir, time.Now().Format(trashStamp)+"-"+path.Base(rel))
	err = s.relocate(r.Context(), root, lib.ID, rel, to, func(tx pgx.Tx) error {
		// Links go into the trash with the item: dead while it's there, alive again on restore,
		// and never handed to a new file that later takes the old name.
		if err := repoint(r.Context(), tx, lib.ID, rel, to, "shares", "file_owners", "item_shares", "tracks"); err != nil {
			return err
		}
		if _, err := tx.Exec(r.Context(), `INSERT INTO trash_files (library_id, trash_path, orig_path) VALUES ($1, $2, $3)
			ON CONFLICT (library_id, trash_path) DO UPDATE SET orig_path = excluded.orig_path, deleted_at = now()`, lib.ID, to, rel); err != nil {
			return err
		}
		_, err := tx.Exec(r.Context(), `UPDATE assets SET missing = true WHERE library_id = $1 AND deleted_at IS NULL AND `+under("rel_path"), lib.ID, rel)
		return err
	})
	if err != nil {
		return err
	}
	s.logActivity(r.Context(), userOf(r).ID, lib.ID, rel, orig.IsDir(), "delete", "")
	writeJSON(w, 200, map[string]string{"trash": to}) // where it went, so the client can undo
	return nil
}

func urlEscape(s string) string {
	var b strings.Builder
	for _, c := range []byte(s) {
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("-._~", c) >= 0 {
			b.WriteByte(c)
		} else {
			b.WriteString("%" + strings.ToUpper(hex.EncodeToString([]byte{c})))
		}
	}
	return b.String()
}
