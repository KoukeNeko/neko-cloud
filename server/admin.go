package main

import (
	"context"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

func (s *Server) system(w http.ResponseWriter, r *http.Request) error {
	ctx := r.Context()
	var dbVersion string
	s.db.QueryRow(ctx, `SHOW server_version`).Scan(&dbVersion)
	var users, libs, assets, missing int
	s.db.QueryRow(ctx, `SELECT (SELECT count(*) FROM users), (SELECT count(*) FROM libraries),
		(SELECT count(*) FROM assets WHERE NOT missing), (SELECT count(*) FROM assets WHERE missing)`).Scan(&users, &libs, &assets, &missing)

	jobs := map[string]int{"queued": 0, "running": 0, "done": 0, "failed": 0}
	rows, err := s.db.Query(ctx, `SELECT status, count(*) FROM jobs GROUP BY status`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var st string
		var n int
		rows.Scan(&st, &n)
		jobs[st] = n
	}
	rows.Close()

	type worker struct {
		Name     string    `json:"name"`
		LastSeen time.Time `json:"lastSeen"`
		Online   bool      `json:"online"`
		Version  string    `json:"version"`
	}
	workers := []worker{}
	rows, err = s.db.Query(ctx, `SELECT name, last_seen, last_seen > now() - interval '30 seconds', version FROM workers
		WHERE last_seen > now() - interval '1 hour' ORDER BY last_seen DESC`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var wk worker
		rows.Scan(&wk.Name, &wk.LastSeen, &wk.Online, &wk.Version)
		workers = append(workers, wk)
	}
	rows.Close()

	type storage struct {
		ID          string `json:"id"`
		Name        string `json:"name"`
		Path        string `json:"path"`
		Available   bool   `json:"available"`
		Total       uint64 `json:"total"`
		Free        uint64 `json:"free"`
		Assets      int    `json:"assets"`
		Photos      bool   `json:"photos"`
		PhotoFolder string `json:"photoFolder"`
	}
	stores := []storage{}
	rows, err = s.db.Query(ctx, `SELECT l.id, l.name, l.path, count(a.id) FILTER (WHERE NOT a.missing), l.photos, l.photo_folder
		FROM libraries l LEFT JOIN assets a ON a.library_id = l.id GROUP BY l.id ORDER BY l.name`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var st storage
		rows.Scan(&st.ID, &st.Name, &st.Path, &st.Assets, &st.Photos, &st.PhotoFolder)
		stores = append(stores, st)
	}
	rows.Close()
	for i := range stores {
		if fi, err := os.Stat(stores[i].Path); err == nil && fi.IsDir() {
			stores[i].Available = true
			stores[i].Total, stores[i].Free, _ = diskUsage(stores[i].Path)
		}
	}

	writeJSON(w, 200, map[string]any{
		"version": version, "role": s.cfg.Role, "os": runtime.GOOS + "/" + runtime.GOARCH,
		"startedAt": s.started, "database": "PostgreSQL " + dbVersion,
		"counts": map[string]int{"users": users, "libraries": libs, "assets": assets, "missing": missing},
		"jobs":   jobs, "workers": workers, "storage": stores,
	})
	return nil
}

func (s *Server) listUsers(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT u.id, u.username, u.is_admin, u.created_at,
		(SELECT max(created_at) FROM sessions WHERE user_id = u.id) FROM users u ORDER BY u.username`)
	if err != nil {
		return err
	}
	defer rows.Close()
	type row struct {
		User
		CreatedAt time.Time  `json:"createdAt"`
		LastLogin *time.Time `json:"lastLogin"`
	}
	out := []row{}
	for rows.Next() {
		var u row
		rows.Scan(&u.ID, &u.Username, &u.IsAdmin, &u.CreatedAt, &u.LastLogin)
		out = append(out, u)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

func (s *Server) createUser(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Username, Password string
		IsAdmin            bool
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	u, err := s.insertUser(r.Context(), strings.TrimSpace(in.Username), in.Password, in.IsAdmin)
	if err != nil {
		return err
	}
	writeJSON(w, 201, u)
	return nil
}

func (s *Server) deleteUser(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	if id == userOf(r).ID {
		return errBad("不能刪除自己的帳號")
	}
	tag, err := s.db.Exec(r.Context(), `DELETE FROM users WHERE id::text=$1
		AND (NOT is_admin OR (SELECT count(*) FROM users WHERE is_admin) > 1)`, id)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個使用者，或他是最後一位管理員")
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) resetPassword(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Password string }
	if err := decode(r, &in); err != nil {
		return err
	}
	return s.setPassword(w, r, r.PathValue("id"), in.Password)
}

// folders lists the subfolders of a server path for the setup folder picker. Admins can already
// add any absolute path as a library, so browsing grants nothing new. Empty path = the media root.
func (s *Server) folders(w http.ResponseWriter, r *http.Request) error {
	p := strings.TrimSpace(r.URL.Query().Get("path"))
	if p == "" {
		p = s.cfg.MediaRoot
		if fi, err := os.Stat(p); err != nil || !fi.IsDir() {
			p, _ = os.UserHomeDir()
		}
	}
	if !filepath.IsAbs(p) {
		return errBad("請填寫伺服器上的完整資料夾路徑")
	}
	p = filepath.Clean(p)
	ents, err := os.ReadDir(p)
	if err != nil {
		return errBad("無法開啟這個資料夾：" + p)
	}
	used := map[string]string{}
	rows, err := s.db.Query(r.Context(), `SELECT path, name FROM libraries`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var lp, ln string
		if rows.Scan(&lp, &ln) == nil {
			used[filepath.Clean(lp)] = ln
		}
	}
	rows.Close()
	type dir struct {
		Name    string `json:"name"`
		Path    string `json:"path"`
		Library string `json:"library,omitempty"` // name of the library already at this path
	}
	dirs := []dir{}
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".") || strings.HasPrefix(e.Name(), "@") || strings.HasPrefix(e.Name(), "#") {
			continue // .neko-trash, Synology @eaDir, #recycle
		}
		full := filepath.Join(p, e.Name())
		if fi, err := os.Stat(full); err == nil && fi.IsDir() { // Stat follows symlinked folders
			dirs = append(dirs, dir{e.Name(), full, used[full]})
		}
	}
	parent := filepath.Dir(p)
	if parent == p {
		parent = ""
	}
	writeJSON(w, 200, map[string]any{"path": p, "parent": parent, "root": s.cfg.MediaRoot, "library": used[p], "dirs": dirs})
	return nil
}

// nested reports whether child is strictly inside parent.
func nested(child, parent string) bool {
	rel, err := filepath.Rel(parent, child)
	return err == nil && rel != "." && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) && !filepath.IsAbs(rel)
}

// checkNested refuses a library inside another (or around one) when both index photos, since the same
// photos would show twice. A Files-only parent (photos off) may hold a photo library, e.g. home and home/Photos.
func checkNested(ctx context.Context, tx pgx.Tx, selfID, path string, photos bool) error {
	if !photos {
		return nil
	}
	rows, err := tx.Query(ctx, `SELECT name, path, photo_folder FROM libraries WHERE photos AND id::text <> $1`, selfID)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var ln, lp, folder string
		if err := rows.Scan(&ln, &lp, &folder); err != nil {
			return err
		}
		lp = filepath.Join(lp, filepath.FromSlash(folder))
		if lp == path || nested(path, lp) || nested(lp, path) {
			return errBad("這個資料夾和儲存空間「" + ln + "」是上下層，兩邊都索引相片會重複；請先關閉其中一個的「索引相片與影片」")
		}
	}
	return rows.Err()
}

// setLibraryPhotos turns photo indexing on or off. Off hides the library's photos (marked missing, so
// albums and favourites come back if it is turned on again); on rescans.
func (s *Server) setLibraryPhotos(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Photos bool
		Folder *string
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	id := r.PathValue("id")
	ctx := r.Context()
	err := pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `LOCK TABLE libraries, assets IN SHARE ROW EXCLUSIVE MODE`); err != nil {
			return err
		}
		var path, folder string
		if err := tx.QueryRow(ctx, `SELECT path, photo_folder FROM libraries WHERE id::text = $1`, id).Scan(&path, &folder); err != nil {
			if err == pgx.ErrNoRows {
				return errNotFound("找不到這個儲存空間")
			}
			return err
		}
		if in.Folder != nil {
			folder = *in.Folder
			if folder != "" {
				if !fs.ValidPath(folder) || folder == "." {
					return errBad("請選擇儲存空間內的資料夾")
				}
				for _, part := range strings.Split(folder, "/") {
					if skipDir(part) {
						return errBad("不能索引此資料夾")
					}
				}
				root, err := openRoot(Library{Path: path})
				if err != nil {
					return err
				}
				defer root.Close()
				if fi, err := root.Lstat(folder); err != nil || !fi.IsDir() {
					return errBad("找不到這個資料夾")
				}
			}
		}
		if err := checkNested(ctx, tx, id, filepath.Join(path, filepath.FromSlash(folder)), in.Photos); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE libraries SET photos = $2, photo_folder = $3, photo_files = NULL WHERE id::text = $1`, id, in.Photos, folder); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE assets SET missing = true WHERE library_id::text = $1 AND NOT missing
			AND (NOT $2::boolean OR (deleted_at IS NULL AND $3 <> '' AND NOT starts_with(rel_path, $3 || '/')))`, id, in.Photos, folder); err != nil {
			return err
		}
		// A scan already walking the old folder would hold the queued one back for hours; dropping its row
		// makes its heartbeat fail, which cancels the walk.
		if _, err := tx.Exec(ctx, `DELETE FROM jobs WHERE kind='scan_library' AND status='running' AND payload->>'library' = $1`, id); err != nil {
			return err
		}
		if in.Photos {
			_, err := queueJob(ctx, tx, "scan_library", map[string]string{"library": id})
			return err
		}
		return nil
	})
	if err != nil {
		return err
	}
	s.wakeWorkers()
	s.requestReindex() // recounts photo_files for the new folder
	w.WriteHeader(204)
	return nil
}

func (s *Server) createLibrary(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Name, Path string
		Photos     bool
		Owner      string // user id; empty = admins only, share it with members later
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	in.Name, in.Path = strings.TrimSpace(in.Name), strings.TrimSpace(in.Path)
	if in.Name == "" || len(in.Name) > 100 {
		return errBad("名稱需為 1 到 100 個字元")
	}
	if !filepath.IsAbs(in.Path) {
		return errBad("請填寫伺服器上的完整資料夾路徑")
	}
	in.Path = filepath.Clean(in.Path)
	if fi, err := os.Stat(in.Path); err != nil || !fi.IsDir() {
		return errBad("伺服器上找不到這個資料夾：" + in.Path)
	}
	var l Library
	var owner *string
	if in.Owner != "" {
		if err := s.db.QueryRow(r.Context(), `SELECT id::text FROM users WHERE id::text = $1`, in.Owner).Scan(&in.Owner); err != nil {
			return errBad("找不到這個擁有者")
		}
		owner = &in.Owner
	}
	ctx := r.Context()
	if err := pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `LOCK TABLE libraries IN SHARE ROW EXCLUSIVE MODE`); err != nil {
			return err
		}
		if err := checkNested(ctx, tx, "", in.Path, in.Photos); err != nil {
			return err
		}
		err := tx.QueryRow(ctx, `INSERT INTO libraries (name, path, photos, owner_id) VALUES ($1,$2,$3,$4::uuid)
			ON CONFLICT (name) DO NOTHING RETURNING id, name, path, photos`, in.Name, in.Path, in.Photos, owner).Scan(&l.ID, &l.Name, &l.Path, &l.Photos)
		if err == pgx.ErrNoRows {
			return httpError{409, "已經有同名的儲存空間"}
		}
		return err
	}); err != nil {
		return err
	}
	l.Role = "owner"
	s.requestReindex()
	s.requestWatchRefresh()
	if err := s.enqueue(r.Context(), "scan_library", map[string]string{"library": l.ID}); err != nil {
		return err
	}
	writeJSON(w, 201, l)
	return nil
}

// deleteLibrary forgets the library. Files on disk are never touched.
func (s *Server) deleteLibrary(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	rows, err := s.db.Query(r.Context(), `SELECT id FROM assets WHERE library_id::text=$1`, id)
	if err != nil {
		return err
	}
	var ids []string
	for rows.Next() {
		var a string
		rows.Scan(&a)
		ids = append(ids, a)
	}
	rows.Close()
	tag, err := s.db.Exec(r.Context(), `DELETE FROM libraries WHERE id::text=$1`, id)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個儲存空間")
	}
	for _, a := range ids {
		os.Remove(s.thumbPath(a))
	}
	s.requestWatchRefresh()
	w.WriteHeader(204)
	return nil
}

func (s *Server) scanLibrary(w http.ResponseWriter, r *http.Request) error {
	l, err := s.library(r.Context(), r.PathValue("id"))
	if err != nil {
		return errNotFound("找不到這個儲存空間")
	}
	s.requestReindex() // "rescan" also picks up files changed outside Neko for search
	if err := s.enqueue(r.Context(), "scan_library", map[string]string{"library": l.ID}); err != nil {
		return err
	}
	w.WriteHeader(202)
	return nil
}

func (s *Server) listJobs(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT id, kind, payload::text, status, attempts, coalesce(error,''), created_at, updated_at
		FROM jobs WHERE status <> 'done' OR updated_at > now() - interval '1 hour'
		ORDER BY (status='running') DESC, (status='failed') DESC, updated_at DESC LIMIT 100`)
	if err != nil {
		return err
	}
	defer rows.Close()
	type job struct {
		ID        int64     `json:"id"`
		Kind      string    `json:"kind"`
		Payload   string    `json:"payload"`
		Status    string    `json:"status"`
		Attempts  int       `json:"attempts"`
		Error     string    `json:"error"`
		CreatedAt time.Time `json:"createdAt"`
		UpdatedAt time.Time `json:"updatedAt"`
	}
	out := []job{}
	for rows.Next() {
		var j job
		rows.Scan(&j.ID, &j.Kind, &j.Payload, &j.Status, &j.Attempts, &j.Error, &j.CreatedAt, &j.UpdatedAt)
		out = append(out, j)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

func (s *Server) retryJobs(w http.ResponseWriter, r *http.Request) error {
	tag, err := s.db.Exec(r.Context(), `UPDATE jobs SET status='queued', attempts=0, run_after=now(), updated_at=now() WHERE status='failed'`)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]int64{"retried": tag.RowsAffected()})
	return nil
}

// dismissJobs drops failed jobs the admin chose to ignore: all of them, or the one in the path.
// Only failed rows go, so a queued or running job is never lost.
func (s *Server) dismissJobs(w http.ResponseWriter, r *http.Request) error {
	tag, err := s.db.Exec(r.Context(), `DELETE FROM jobs WHERE status='failed' AND ($1 = '' OR id::text = $1)`, r.PathValue("id"))
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]int64{"dismissed": tag.RowsAffected()})
	return nil
}
