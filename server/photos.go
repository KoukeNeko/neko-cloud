package main

import (
	"context"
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
}

const assetCols = `a.id, a.library_id, a.rel_path, a.kind, a.size, coalesce(a.taken_at, a.mtime), a.width, a.height, a.duration_ms, a.thumb_ready`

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
		if err := rows.Scan(&a.ID, &a.LibraryID, &a.Path, &a.Kind, &a.Size, &a.TakenAt, &a.Width, &a.Height, &a.DurationMs, &a.ThumbReady); err != nil {
			return nil, err
		}
		out = append(out, a)
	}
	return out, rows.Err()
}

// timeline pages newest-first with a keyset cursor "<RFC3339Nano>_<id>".
func (s *Server) timeline(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	before, beforeID := time.Now().Add(100*365*24*time.Hour), "ffffffff-ffff-ffff-ffff-ffffffffffff"
	if c := q.Get("cursor"); c != "" {
		ts, id, ok := strings.Cut(c, "_")
		t, err := time.Parse(time.RFC3339Nano, ts)
		if !ok || err != nil {
			return errBad("分頁參數錯誤")
		}
		before, beforeID = t, id
	}
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a
		WHERE NOT a.missing AND (coalesce(a.taken_at, a.mtime), a.id) < ($1, $2::uuid)
		ORDER BY coalesce(a.taken_at, a.mtime) DESC, a.id DESC LIMIT $3`, before, beforeID, limit)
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
	return serveFile(w, r, root, a.Path)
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
		WHERE aa.album_id = $1 AND NOT a.missing ORDER BY coalesce(a.taken_at, a.mtime) DESC`, id)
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
