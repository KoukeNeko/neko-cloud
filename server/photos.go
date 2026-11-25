package main

import (
	"context"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

var mediaKinds = map[string]string{
	".jpg": "image", ".jpeg": "image", ".png": "image", ".heic": "image", ".heif": "image",
	".webp": "image", ".gif": "image", ".tif": "image", ".tiff": "image", ".avif": "image",
	".dng": "image", ".arw": "image", ".cr2": "image", ".cr3": "image", ".nef": "image", ".raf": "image",
	".mp4": "video", ".mov": "video", ".m4v": "video", ".mkv": "video", ".avi": "video", ".webm": "video",
}

func mediaKind(name string) string { return mediaKinds[strings.ToLower(path.Ext(name))] }

var likeEscape = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

// trackFile upserts an asset row for a media file and queues indexing when it is new or changed.
func (s *Server) trackFile(ctx context.Context, libID, rel string, info fs.FileInfo) error {
	kind := mediaKind(rel)
	if kind == "" || info.IsDir() {
		return nil
	}
	var id string
	var changed bool
	err := s.db.QueryRow(ctx, `
		INSERT INTO assets (library_id, rel_path, kind, size, mtime) VALUES ($1,$2,$3,$4,$5)
		ON CONFLICT (library_id, rel_path) DO UPDATE SET
			missing = false,
			size = EXCLUDED.size, mtime = EXCLUDED.mtime,
			thumb_ready = assets.thumb_ready AND assets.size = EXCLUDED.size AND assets.mtime = EXCLUDED.mtime
		RETURNING id, NOT thumb_ready`, libID, rel, kind, info.Size(), info.ModTime().UTC().Truncate(time.Microsecond)).Scan(&id, &changed)
	if err != nil || !changed {
		return err
	}
	return s.enqueue(ctx, "index_asset", map[string]string{"asset": id})
}

type Asset struct {
	ID         string     `json:"id"`
	LibraryID  string     `json:"libraryId"`
	Path       string     `json:"path"`
	Kind       string     `json:"kind"`
	Size       int64      `json:"size"`
	TakenAt    *time.Time `json:"takenAt"`
	Width      *int       `json:"width"`
	Height     *int       `json:"height"`
	DurationMs *int       `json:"durationMs"`
	ThumbReady bool       `json:"thumbReady"`
	DeletedAt  *time.Time `json:"deletedAt,omitempty"`
	Lat        *float64   `json:"lat,omitempty"`
	Lon        *float64   `json:"lon,omitempty"`
}

const assetCols = `a.id, a.library_id, a.rel_path, a.kind, a.size, coalesce(a.taken_at, a.mtime), a.width, a.height, a.duration_ms, a.thumb_ready, a.deleted_at, a.lat, a.lon`

func scanAssets(rows interface {
	Next() bool
	Scan(...any) error
	Err() error
	Close()
}) ([]Asset, error) {
	defer rows.Close()
	out := []Asset{}
	for rows.Next() {
		var a Asset
		if err := rows.Scan(&a.ID, &a.LibraryID, &a.Path, &a.Kind, &a.Size, &a.TakenAt, &a.Width, &a.Height, &a.DurationMs, &a.ThumbReady, &a.DeletedAt, &a.Lat, &a.Lon); err != nil {
			return nil, err
		}
		out = append(out, a)
	}
	return out, rows.Err()
}

const maxID = "ffffffff-ffff-ffff-ffff-ffffffffffff"

// timeline pages newest-first with a keyset cursor "<RFC3339Nano>_<id>".
// Filters: kind=image|video, fav=1, lib=<id>[&dir=<folder>], q=<filename text>.
func (s *Server) timeline(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	before, beforeID := time.Now().Add(100*365*24*time.Hour), maxID
	if c := q.Get("cursor"); c != "" {
		ts, id, ok := strings.Cut(c, "_")
		t, err := time.Parse(time.RFC3339Nano, ts)
		if !ok || err != nil {
			return errBad("分頁參數錯誤")
		}
		before, beforeID = t, id
	}
	where := []string{"NOT a.missing", "a.deleted_at IS NULL", "(coalesce(a.taken_at, a.mtime), a.id) < ($1, $2::uuid)"}
	args := []any{before, beforeID}
	add := func(cond string, v any) {
		args = append(args, v)
		where = append(where, strings.ReplaceAll(cond, "?", "$"+strconv.Itoa(len(args))))
	}
	if k := q.Get("kind"); k == "image" || k == "video" {
		add("a.kind = ?", k)
	}
	if q.Get("fav") == "1" {
		add("EXISTS (SELECT 1 FROM favorites f WHERE f.asset_id = a.id AND f.user_id = ?)", userOf(r).ID)
	}
	if lib := q.Get("lib"); lib != "" {
		add("a.library_id::text = ?", lib)
		if dir := cleanRel(q.Get("dir")); dir != "." {
			add("starts_with(a.rel_path, ?)", dir+"/")
		}
	}
	if text := strings.TrimSpace(q.Get("q")); text != "" {
		add(`a.rel_path ILIKE ? ESCAPE '\'`, "%"+likeEscape.Replace(text)+"%")
	}
	args = append(args, limit)
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a WHERE `+strings.Join(where, " AND ")+`
		ORDER BY coalesce(a.taken_at, a.mtime) DESC, a.id DESC LIMIT $`+strconv.Itoa(len(args)), args...)
	if err != nil {
		return err
	}
	assets, err := scanAssets(rows)
	if err != nil {
		return err
	}
	next := ""
	if len(assets) == limit {
		last := assets[len(assets)-1]
		next = last.TakenAt.UTC().Format(time.RFC3339Nano) + "_" + last.ID
	}
	writeJSON(w, 200, map[string]any{"assets": assets, "next": next})
	return nil
}

func (s *Server) assetByID(ctx context.Context, id string) (Asset, error) {
	rows, err := s.db.Query(ctx, `SELECT `+assetCols+` FROM assets a WHERE a.id::text = $1`, id)
	if err != nil {
		return Asset{}, err
	}
	list, err := scanAssets(rows)
	if err != nil {
		return Asset{}, err
	}
	if len(list) == 0 {
		return Asset{}, errNotFound("找不到這張相片")
	}
	return list[0], nil
}

func (s *Server) getAsset(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		return err
	}
	writeJSON(w, 200, a)
	return nil
}

func (s *Server) thumbPath(id string) string {
	return filepath.Join(s.cfg.DataDir, "thumbs", id[:2], id+".jpg")
}

func (s *Server) thumb(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		return err
	}
	if !a.ThumbReady {
		return errNotFound("縮圖尚未產生")
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeFile(w, r, s.thumbPath(a.ID))
	return nil
}

func (s *Server) original(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		return err
	}
	l, err := s.library(r.Context(), a.LibraryID)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return httpError{503, "儲存空間的資料夾無法存取"}
	}
	defer root.Close()
	p := a.Path
	if a.DeletedAt != nil {
		if err := s.db.QueryRow(r.Context(), `SELECT trash_path FROM assets WHERE id=$1`, a.ID).Scan(&p); err != nil {
			return err
		}
	}
	return serveFile(w, r, root, p)
}

// months lists how many photos each month has, newest first, with the
// timeline cursor that starts at that month (for the date rail).
func (s *Server) months(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT to_char(m, 'YYYY-MM'), n, m + interval '1 month' FROM (
		SELECT date_trunc('month', coalesce(taken_at, mtime)) m, count(*) n FROM assets
		WHERE NOT missing AND deleted_at IS NULL GROUP BY 1) t ORDER BY m DESC`)
	if err != nil {
		return err
	}
	defer rows.Close()
	type month struct {
		Month  string `json:"month"`
		Count  int    `json:"count"`
		Cursor string `json:"cursor"`
	}
	out := []month{}
	for rows.Next() {
		var m month
		var end time.Time
		if err := rows.Scan(&m.Month, &m.Count, &end); err != nil {
			return err
		}
		m.Cursor = end.UTC().Format(time.RFC3339Nano) + "_" + maxID
		out = append(out, m)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

// ---- favorites (per user) ----

func (s *Server) listFavorites(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT asset_id::text FROM favorites WHERE user_id=$1`, userOf(r).ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	ids := []string{}
	for rows.Next() {
		var id string
		rows.Scan(&id)
		ids = append(ids, id)
	}
	writeJSON(w, 200, ids)
	return rows.Err()
}

func (s *Server) setFavorite(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		return err
	}
	if r.Method == http.MethodPut {
		_, err = s.db.Exec(r.Context(), `INSERT INTO favorites (user_id, asset_id) VALUES ($1,$2) ON CONFLICT DO NOTHING`, userOf(r).ID, a.ID)
	} else {
		_, err = s.db.Exec(r.Context(), `DELETE FROM favorites WHERE user_id=$1 AND asset_id=$2`, userOf(r).ID, a.ID)
	}
	w.WriteHeader(204)
	return err
}

// ---- recently deleted ----

func (s *Server) assetRoot(ctx context.Context, a Asset) (*os.Root, error) {
	l, err := s.library(ctx, a.LibraryID)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return nil, httpError{503, "儲存空間的資料夾無法存取"}
	}
	return root, nil
}

// places lists every photo with a location, newest first; clients cluster them on the map.
// shortcut: returns all geotagged assets in one reply; add a bbox/zoom-level clustering query once libraries pass ~50k geotagged items.
func (s *Server) places(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a
		WHERE a.lat IS NOT NULL AND NOT a.missing AND a.deleted_at IS NULL
		ORDER BY coalesce(a.taken_at, a.mtime) DESC, a.id DESC`)
	if err != nil {
		return err
	}
	assets, err := scanAssets(rows)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"assets": assets})
	return nil
}

func (s *Server) listDeleted(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a
		WHERE a.deleted_at IS NOT NULL AND NOT a.missing ORDER BY a.deleted_at DESC, a.id`)
	if err != nil {
		return err
	}
	assets, err := scanAssets(rows)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"assets": assets})
	return nil
}

// deletePhoto moves the file into .neko-trash and remembers where it came from.
// Deleting an already-deleted photo with ?permanent=1 erases it for good.
func (s *Server) deletePhoto(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		return err
	}
	root, err := s.assetRoot(r.Context(), a)
	if err != nil {
		return err
	}
	defer root.Close()
	if a.DeletedAt != nil {
		if r.URL.Query().Get("permanent") != "1" {
			return errBad("相片已在「最近刪除」；要永久刪除請加上 permanent=1")
		}
		var tp string
		if err := s.db.QueryRow(r.Context(), `SELECT trash_path FROM assets WHERE id=$1`, a.ID).Scan(&tp); err != nil {
			return err
		}
		if err := root.Remove(tp); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		os.Remove(s.thumbPath(a.ID))
		_, err = s.db.Exec(r.Context(), `DELETE FROM assets WHERE id=$1`, a.ID)
		w.WriteHeader(204)
		return err
	}
	if err := root.MkdirAll(trashDir, 0o755); err != nil {
		return err
	}
	tp := path.Join(trashDir, time.Now().Format("20060102-150405")+"-"+a.ID[:8]+"-"+path.Base(a.Path))
	if err := root.Rename(a.Path, tp); err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `UPDATE assets SET deleted_at=now(), trash_path=$2 WHERE id=$1`, a.ID, tp)
	w.WriteHeader(204)
	return err
}

func (s *Server) restorePhoto(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		return err
	}
	if a.DeletedAt == nil {
		return errBad("這張相片沒有被刪除")
	}
	root, err := s.assetRoot(r.Context(), a)
	if err != nil {
		return err
	}
	defer root.Close()
	if _, err := root.Lstat(a.Path); err == nil {
		return httpError{409, "原來的位置已經有同名檔案"}
	}
	var tp string
	if err := s.db.QueryRow(r.Context(), `SELECT trash_path FROM assets WHERE id=$1`, a.ID).Scan(&tp); err != nil {
		return err
	}
	if dir := path.Dir(a.Path); dir != "." {
		if err := root.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	if err := root.Rename(tp, a.Path); err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `UPDATE assets SET deleted_at=NULL, trash_path=NULL WHERE id=$1`, a.ID)
	w.WriteHeader(204)
	return err
}

// ---- albums (private to their owner) ----

func (s *Server) listAlbums(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `
		SELECT al.id, al.name, count(aa.asset_id),
		       (SELECT aa2.asset_id FROM album_assets aa2 WHERE aa2.album_id = al.id ORDER BY aa2.added_at LIMIT 1)
		FROM albums al LEFT JOIN album_assets aa ON aa.album_id = al.id
		WHERE al.owner_id = $1 GROUP BY al.id ORDER BY al.name`, userOf(r).ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	type album struct {
		ID    string  `json:"id"`
		Name  string  `json:"name"`
		Count int     `json:"count"`
		Cover *string `json:"coverId"`
	}
	out := []album{}
	for rows.Next() {
		var a album
		rows.Scan(&a.ID, &a.Name, &a.Count, &a.Cover)
		out = append(out, a)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

func (s *Server) createAlbum(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Name string }
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.Name = strings.TrimSpace(in.Name); in.Name == "" || len(in.Name) > 200 {
		return errBad("相簿名稱需為 1 到 200 個字元")
	}
	var id string
	if err := s.db.QueryRow(r.Context(), `INSERT INTO albums (owner_id, name) VALUES ($1,$2) RETURNING id`, userOf(r).ID, in.Name).Scan(&id); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]string{"id": id, "name": in.Name})
	return nil
}

func (s *Server) ownAlbum(r *http.Request) (string, string, error) {
	var id, name string
	err := s.db.QueryRow(r.Context(), `SELECT id, name FROM albums WHERE id::text=$1 AND owner_id=$2`, r.PathValue("id"), userOf(r).ID).Scan(&id, &name)
	if err != nil {
		return "", "", errNotFound("找不到這本相簿")
	}
	return id, name, nil
}

func (s *Server) getAlbum(w http.ResponseWriter, r *http.Request) error {
	id, name, err := s.ownAlbum(r)
	if err != nil {
		return err
	}
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM album_assets aa JOIN assets a ON a.id = aa.asset_id
		WHERE aa.album_id = $1 AND NOT a.missing AND a.deleted_at IS NULL ORDER BY coalesce(a.taken_at, a.mtime) DESC`, id)
	if err != nil {
		return err
	}
	assets, err := scanAssets(rows)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"id": id, "name": name, "assets": assets})
	return nil
}

func (s *Server) deleteAlbum(w http.ResponseWriter, r *http.Request) error {
	id, _, err := s.ownAlbum(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `DELETE FROM albums WHERE id=$1`, id)
	w.WriteHeader(204)
	return err
}

func (s *Server) addAlbumAssets(w http.ResponseWriter, r *http.Request) error {
	id, _, err := s.ownAlbum(r)
	if err != nil {
		return err
	}
	var in struct{ IDs []string }
	if err := decode(r, &in); err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `INSERT INTO album_assets (album_id, asset_id)
		SELECT $1, a.id FROM assets a WHERE a.id::text = ANY($2) ON CONFLICT DO NOTHING`, id, in.IDs)
	w.WriteHeader(204)
	return err
}

func (s *Server) removeAlbumAsset(w http.ResponseWriter, r *http.Request) error {
	id, _, err := s.ownAlbum(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `DELETE FROM album_assets WHERE album_id=$1 AND asset_id::text=$2`, id, r.PathValue("asset"))
	w.WriteHeader(204)
	return err
}
