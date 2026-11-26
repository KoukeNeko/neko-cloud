package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"io"
	"net/http"
	"os"
	"path"
	"sort"
	"strconv"
	"strings"
	"time"
)

type Library struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Path   string `json:"path"`
	Photos bool   `json:"photos"`
	Total  uint64 `json:"total,omitempty"` // size of the disk the library lives on
	Free   uint64 `json:"free,omitempty"`
}

const trashDir = ".neko-trash"

func (s *Server) library(ctx context.Context, id string) (Library, error) {
	var l Library
	err := s.db.QueryRow(ctx, `SELECT id, name, path, photos FROM libraries WHERE id::text=$1`, id).
		Scan(&l.ID, &l.Name, &l.Path, &l.Photos)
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

// open resolves ?lib= and ?path= into an os.Root plus a root-relative path.
func (s *Server) open(r *http.Request, lib, rel string) (*os.Root, Library, string, error) {
	l, err := s.library(r.Context(), lib)
	if err != nil {
		return nil, l, "", errNotFound("找不到這個儲存空間")
	}
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return nil, l, "", httpError{503, "儲存空間的資料夾無法存取：" + l.Name}
	}
	return root, l, cleanRel(rel), nil
}

func (s *Server) listLibraries(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT id, name, path, photos FROM libraries ORDER BY name`)
	if err != nil {
		return err
	}
	defer rows.Close()
	out := []Library{}
	for rows.Next() {
		var l Library
		rows.Scan(&l.ID, &l.Name, &l.Path, &l.Photos)
		l.Total, l.Free, _ = diskUsage(l.Path)
		if !userOf(r).IsAdmin {
			l.Path = "" // host paths are admin-only detail
		}
		out = append(out, l)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

type Entry struct {
	Name  string    `json:"name"`
	Path  string    `json:"path"`
	Dir   bool      `json:"dir"`
	Size  int64     `json:"size"`
	Mtime time.Time `json:"mtime"`
}

func (s *Server) listDir(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, _, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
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
		out = append(out, Entry{Name: de.Name(), Path: path.Join(rel, de.Name()), Dir: de.IsDir(), Size: info.Size(), Mtime: info.ModTime()})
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
	root, _, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	info, err := root.Stat(rel)
	if err != nil {
		return err
	}
	writeJSON(w, 200, Entry{Name: info.Name(), Path: rel, Dir: info.IsDir(), Size: info.Size(), Mtime: info.ModTime()})
	return nil
}

func (s *Server) download(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, _, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	return serveFile(w, r, root, rel)
}

func serveFile(w http.ResponseWriter, r *http.Request, root *os.Root, rel string) error {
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
	w.Header().Set("Content-Disposition", `attachment; filename*=UTF-8''`+strings.ReplaceAll(urlEscape(info.Name()), "+", "%20"))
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
	if _, err := root.Stat(rel); err == nil && q.Get("overwrite") != "1" {
		return httpError{409, "檔案已經存在"}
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
	n, err := io.Copy(f, r.Body)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && r.ContentLength >= 0 && n != r.ContentLength {
		err = errBad("上傳中斷，檔案不完整")
	}
	if err != nil {
		root.Remove(tmp)
		return err
	}
	if ms, perr := strconv.ParseInt(r.Header.Get("X-Mtime"), 10, 64); perr == nil {
		t := time.UnixMilli(ms)
		root.Chtimes(tmp, t, t) // keep the original capture time for backups
	}
	if err := root.Rename(tmp, rel); err != nil {
		root.Remove(tmp)
		return err
	}
	info, err := root.Stat(rel)
	if err != nil {
		return err
	}
	if lib.Photos {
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
	root, _, rel, err := s.open(r, in.Lib, in.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := root.Mkdir(rel, 0o755); err != nil {
		return err
	}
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
	if _, err := root.Stat(to); err == nil {
		return httpError{409, "目的地已經有同名項目"}
	}
	if err := root.Rename(from, to); err != nil {
		return err
	}
	// Keep asset identity (albums etc.) across the move.
	_, err = s.db.Exec(r.Context(), `
		UPDATE assets SET rel_path = $3 || substr(rel_path, length($2) + 1)
		WHERE library_id = $1 AND (rel_path = $2 OR left(rel_path, length($2) + 1) = $2 || '/')`, lib.ID, from, to)
	if err != nil {
		return err
	}
	w.WriteHeader(204)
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
	if _, err := root.Lstat(rel); err != nil {
		return err
	}
	if strings.HasPrefix(rel, trashDir+"/") {
		if q.Get("permanent") != "1" {
			return errBad("項目已在垃圾桶；要永久刪除請加上 permanent=1")
		}
		err = root.RemoveAll(rel)
	} else {
		if err := root.MkdirAll(trashDir, 0o755); err != nil {
			return err
		}
		err = root.Rename(rel, path.Join(trashDir, time.Now().Format("20060102-150405")+"-"+path.Base(rel)))
	}
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `
		UPDATE assets SET missing = true
		WHERE library_id = $1 AND (rel_path = $2 OR left(rel_path, length($2) + 1) = $2 || '/')`, lib.ID, rel)
	if err != nil {
		return err
	}
	w.WriteHeader(204)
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
