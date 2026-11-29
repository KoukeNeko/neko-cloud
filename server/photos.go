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

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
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
	if isAudio(rel) && !info.IsDir() {
		return s.trackAudio(ctx, libID, rel, info) // uploads of music land in the music index (music.go)
	}
	kind := mediaKind(rel)
	if kind == "" || info.IsDir() {
		return nil
	}
	var id string
	var changed bool
	err := s.db.QueryRow(ctx, `
		INSERT INTO assets (library_id, rel_path, kind, size, mtime) VALUES ($1,$2,$3,$4,$5)
		ON CONFLICT (library_id, rel_path) WHERE deleted_at IS NULL DO UPDATE SET
			missing = false,
			size = EXCLUDED.size, mtime = EXCLUDED.mtime,
			thumb_ready = assets.thumb_ready AND assets.size = EXCLUDED.size AND assets.mtime = EXCLUDED.mtime
		RETURNING id, NOT thumb_ready`, libID, rel, kind, info.Size(), info.ModTime().UTC().Truncate(time.Microsecond)).Scan(&id, &changed)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // the path is outside the library's photo folder
	}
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
	Place      *string    `json:"place,omitempty"`
	Motion     bool       `json:"motion,omitempty"` // has a playable motion clip (motion photo or Live Photo)
	SHA        *string    `json:"-"`
}

const assetCols = `a.id, a.library_id, a.rel_path, a.kind, a.size, coalesce(a.taken_at, a.mtime), a.width, a.height, a.duration_ms, a.thumb_ready, a.deleted_at, a.lat, a.lon,
	nullif(a.place, ''), (a.motion_offset IS NOT NULL OR a.live_id IS NOT NULL), a.sha256`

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
		if err := rows.Scan(&a.ID, &a.LibraryID, &a.Path, &a.Kind, &a.Size, &a.TakenAt, &a.Width, &a.Height, &a.DurationMs, &a.ThumbReady, &a.DeletedAt, &a.Lat, &a.Lon, &a.Place, &a.Motion, &a.SHA); err != nil {
			return nil, err
		}
		out = append(out, a)
	}
	return out, rows.Err()
}

const maxID = "ffffffff-ffff-ffff-ffff-ffffffffffff"

// timeline pages newest-first with a keyset cursor "<RFC3339Nano>_<id>"; filters as in photoFilters.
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
	where, args := photoFilters(r, []string{"NOT a.missing", "NOT a.hidden", "a.deleted_at IS NULL", "(coalesce(a.taken_at, a.mtime), a.id) < ($1, $2::uuid)", canSee(r, "a.library_id")},
		[]any{before, beforeID})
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

// photoFilters adds the timeline's optional filters to a query: kind=image|video, fav=1,
// lib=<id>[&dir=<folder>] (lib may repeat to keep several libraries; dir needs exactly one), q=<name, place or person>, place=<name>, and person=<id> with
// with=<id> (also in the photo) or only=1 (nobody else in it).
func photoFilters(r *http.Request, where []string, args []any) ([]string, []any) {
	q := r.URL.Query()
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
	if libs := q["lib"]; len(libs) > 0 && libs[0] != "" {
		add("a.library_id::text = ANY(?)", libs)
		if dir := cleanRel(q.Get("dir")); len(libs) == 1 && dir != "." {
			add("starts_with(a.rel_path, ?)", dir+"/")
		}
	}
	if text := strings.TrimSpace(q.Get("q")); text != "" {
		// File or folder name, place name, or a named person.
		add(`(a.rel_path ILIKE ? ESCAPE '\' OR a.place ILIKE $X ESCAPE '\' OR EXISTS (SELECT 1 FROM faces f JOIN people p ON p.id = f.person_id
			WHERE f.asset_id = a.id AND p.name <> '' AND p.name ILIKE $X ESCAPE '\'))`, "%"+likeEscape.Replace(text)+"%")
		where[len(where)-1] = strings.ReplaceAll(where[len(where)-1], "$X", "$"+strconv.Itoa(len(args)))
	}
	if p := q.Get("person"); p != "" {
		add("EXISTS (SELECT 1 FROM faces f WHERE f.asset_id = a.id AND f.person_id::text = ?)", p)
		if w := q.Get("with"); w != "" {
			add("EXISTS (SELECT 1 FROM faces f WHERE f.asset_id = a.id AND f.person_id::text = ?)", w)
		}
		if q.Get("only") == "1" {
			add("NOT EXISTS (SELECT 1 FROM faces f WHERE f.asset_id = a.id AND f.person_id::text IS DISTINCT FROM ?)", p)
		}
	}
	if p := q.Get("place"); p != "" {
		add("a.place = ?", p)
	}
	return where, args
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

// assetFor finds a photo the signed-in user may see: through its library, or through an album
// they own or were added to. Changing the photo itself (write) needs edit access to its library.
func (s *Server) assetFor(r *http.Request, id string, write bool) (Asset, error) {
	a, err := s.assetByID(r.Context(), id)
	if err != nil {
		return a, err
	}
	var role *string
	var inAlbum bool
	uid := userOf(r).ID
	if err := s.db.QueryRow(r.Context(), `SELECT lib_role($1::uuid, $2::uuid), EXISTS (SELECT 1 FROM album_assets aa JOIN albums al ON al.id = aa.album_id
		WHERE aa.asset_id = $3::uuid AND (al.owner_id = $2::uuid OR EXISTS (SELECT 1 FROM album_members m WHERE m.album_id = al.id AND m.user_id = $2::uuid)))`,
		a.LibraryID, uid, a.ID).Scan(&role, &inAlbum); err != nil {
		return a, err
	}
	switch {
	case role != nil && (!write || *role != "view"), role == nil && inAlbum && !write:
		return a, nil
	case role != nil || inAlbum:
		return a, httpError{403, "你只能檢視這張相片，不能修改"}
	}
	return a, errNotFound("找不到這張相片")
}

func (s *Server) getAsset(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetFor(r, r.PathValue("id"), false)
	if err != nil {
		return err
	}
	writeJSON(w, 200, a)
	return nil
}

// photoInfo fills the viewer's info panel: camera settings read from the file, the faces in it,
// the albums (of this user) it is in, and the library folder it lives in.
func (s *Server) photoInfo(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetFor(r, r.PathValue("id"), false)
	if err != nil {
		return err
	}
	ctx := r.Context()
	camera := map[string]string{}
	if a.Kind == "image" && a.DeletedAt == nil {
		if root, err := s.assetRoot(ctx, a); err == nil {
			camera = readCamera(root, a.Path)
			root.Close()
		}
	}
	type face struct {
		ID     string    `json:"id"`
		Person *string   `json:"person"`
		Name   string    `json:"name"`
		Box    []float32 `json:"box"`
	}
	rows, err := s.db.Query(ctx, `SELECT f.id::text, p.id::text, coalesce(p.name, ''), f.box FROM faces f
		LEFT JOIN people p ON p.id = f.person_id WHERE f.asset_id = $1 AND NOT coalesce(p.hidden, false) ORDER BY f.box[1]`, a.ID)
	if err != nil {
		return err
	}
	faces, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (face, error) {
		var f face
		return f, row.Scan(&f.ID, &f.Person, &f.Name, &f.Box)
	})
	if err != nil {
		return err
	}
	type album struct {
		ID   string `json:"id"`
		Name string `json:"name"`
	}
	rows, err = s.db.Query(ctx, `SELECT al.id::text, al.name FROM album_assets aa JOIN albums al ON al.id = aa.album_id
		WHERE aa.asset_id = $1 AND (al.owner_id = $2 OR EXISTS (SELECT 1 FROM album_members m WHERE m.album_id = al.id AND m.user_id = $2)) ORDER BY al.name`, a.ID, userOf(r).ID)
	if err != nil {
		return err
	}
	albums, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (album, error) {
		var x album
		return x, row.Scan(&x.ID, &x.Name)
	})
	if err != nil {
		return err
	}
	folder := ""
	if l, err := s.library(ctx, a.LibraryID); err == nil {
		folder = l.Name
		if d := path.Dir(a.Path); d != "." {
			folder += "/" + d
		}
	}
	writeJSON(w, 200, map[string]any{"camera": camera, "faces": faces, "albums": albums, "folder": folder})
	return nil
}

func (s *Server) thumbPath(id string) string {
	return filepath.Join(s.cfg.DataDir, "thumbs", id[:2], id+".jpg")
}

func (s *Server) thumb(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetFor(r, r.PathValue("id"), false)
	if err != nil {
		return err
	}
	return s.serveThumb(w, r, a)
}

// serveThumb and serveOriginal send a photo the caller has already been allowed to see.
func (s *Server) serveThumb(w http.ResponseWriter, r *http.Request, a Asset) error {
	if !a.ThumbReady {
		return errNotFound("縮圖尚未產生")
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeFile(w, r, s.thumbPath(a.ID))
	return nil
}

func (s *Server) original(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetFor(r, r.PathValue("id"), false)
	if err != nil {
		return err
	}
	return s.serveOriginal(w, r, a)
}

func (s *Server) serveOriginal(w http.ResponseWriter, r *http.Request, a Asset) error {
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
	return serveFile(w, r, root, p, false)
}

// months lists how many photos each month (by=year: each year) has, newest first, with the
// timeline cursor that starts there, its videos, most photographed places and three cover photos:
// the date rail and the month and year views. Takes the timeline's filters.
func (s *Server) months(w http.ResponseWriter, r *http.Request) error {
	unit, format := "month", "YYYY-MM"
	if r.URL.Query().Get("by") == "year" {
		unit, format = "year", "YYYY"
	}
	where, args := photoFilters(r, []string{"NOT a.missing", "NOT a.hidden", "a.deleted_at IS NULL", canSee(r, "a.library_id")}, nil)
	cond := strings.Join(where, " AND ")
	period := `date_trunc('` + unit + `', coalesce(a.taken_at, a.mtime))`
	rows, err := s.db.Query(r.Context(), `SELECT to_char(m, '`+format+`'), n, v, m + interval '1 `+unit+`', coalesce(covers, '{}') FROM (
		SELECT `+period+` m, count(*) n, count(*) FILTER (WHERE a.kind = 'video') v,
			(array_agg(a.id::text ORDER BY a.id) FILTER (WHERE a.thumb_ready))[1:3] covers
		FROM assets a WHERE `+cond+` GROUP BY 1) t ORDER BY m DESC`, args...)
	if err != nil {
		return err
	}
	type month struct {
		Month  string   `json:"month"`
		Count  int      `json:"count"`
		Videos int      `json:"videos"`
		Cursor string   `json:"cursor"`
		Covers []string `json:"covers"`
		Places []string `json:"places"` // most photos first, at most 3
	}
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (month, error) {
		var m month
		var end time.Time
		err := row.Scan(&m.Month, &m.Count, &m.Videos, &end, &m.Covers)
		m.Cursor, m.Places = end.UTC().Format(time.RFC3339Nano)+"_"+maxID, []string{}
		return m, err
	})
	if err != nil {
		return err
	}
	rows, err = s.db.Query(r.Context(), `SELECT to_char(`+period+`, '`+format+`'), a.place FROM assets a
		WHERE `+cond+` AND a.place <> '' GROUP BY 1, 2 ORDER BY 1, count(*) DESC, 2`, args...)
	if err != nil {
		return err
	}
	at := map[string]int{}
	for i, m := range out {
		at[m.Month] = i
	}
	for rows.Next() {
		var key, place string
		if err := rows.Scan(&key, &place); err != nil {
			rows.Close()
			return err
		}
		if i, ok := at[key]; ok && len(out[i].Places) < 3 {
			out[i].Places = append(out[i].Places, place)
		}
	}
	rows.Close()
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
	a, err := s.assetFor(r, r.PathValue("id"), false) // a favorite is the user's own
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

// collections sums up the Albums tab's smart collections in one reply: how many, and a cover for each.
func (s *Server) collections(w http.ResponseWriter, r *http.Request) error {
	type collection struct {
		Count int          `json:"count"`
		Cover *string      `json:"coverId,omitempty"`
		Names []string     `json:"names,omitempty"` // places: the most photographed
		Faces []string     `json:"faces,omitempty"` // people: the first few, as person ids
		Spots [][3]float64 `json:"spots,omitempty"` // places: [lat, lon, photos] per 0.1° cell, drawn as dots
	}
	var fav, vid, places, people collection
	live := `NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND ` + canSee(r, "a.library_id")
	const newest = ` ORDER BY coalesce(a.taken_at, a.mtime) DESC LIMIT 1`
	const isFav = `EXISTS (SELECT 1 FROM favorites f WHERE f.asset_id = a.id AND f.user_id = $1)`
	err := s.db.QueryRow(r.Context(), `SELECT
		(SELECT count(*) FROM assets a WHERE `+live+` AND `+isFav+`),
		(SELECT a.id::text FROM assets a WHERE `+live+` AND a.thumb_ready AND `+isFav+newest+`),
		(SELECT count(*) FROM assets a WHERE `+live+` AND a.kind = 'video'),
		(SELECT a.id::text FROM assets a WHERE `+live+` AND a.thumb_ready AND a.kind = 'video'`+newest+`),
		(SELECT count(DISTINCT a.place) FROM assets a WHERE `+live+` AND a.place <> ''),
		array(SELECT a.place FROM assets a WHERE `+live+` AND a.place <> '' GROUP BY a.place ORDER BY count(*) DESC LIMIT 2),
		(SELECT count(*) FROM (`+peopleSQL(r)+`) p WHERE NOT p.hidden),
		array(SELECT p.id::text FROM (`+peopleSQL(r)+`) p WHERE NOT p.hidden LIMIT 3)`, userOf(r).ID).
		Scan(&fav.Count, &fav.Cover, &vid.Count, &vid.Cover, &places.Count, &places.Names, &people.Count, &people.Faces)
	if err != nil {
		return err
	}
	// Cells, not photos: a few hundred points show the same spread as every geotagged photo, at a fraction of the reply.
	rows, err := s.db.Query(r.Context(), `SELECT round(a.lat::numeric, 1)::float8, round(a.lon::numeric, 1)::float8, count(*)::float8
		FROM assets a WHERE `+live+` AND a.lat IS NOT NULL GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 500`)
	if err != nil {
		return err
	}
	if places.Spots, err = pgx.CollectRows(rows, func(r pgx.CollectableRow) ([3]float64, error) {
		var c [3]float64
		return c, r.Scan(&c[0], &c[1], &c[2])
	}); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]collection{"favorites": fav, "videos": vid, "places": places, "people": people})
	return nil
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
		WHERE a.lat IS NOT NULL AND NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND `+canSee(r, "a.library_id")+`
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
		WHERE a.deleted_at IS NOT NULL AND NOT a.missing AND `+canSee(r, "a.library_id")+` ORDER BY a.deleted_at DESC, a.id`)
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
	a, err := s.assetFor(r, r.PathValue("id"), true)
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
		ctx := r.Context()
		if err := pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
			var tp string
			err := tx.QueryRow(ctx, `DELETE FROM assets WHERE id=$1 AND deleted_at IS NOT NULL RETURNING trash_path`, a.ID).Scan(&tp)
			if errors.Is(err, pgx.ErrNoRows) {
				return httpError{409, "相片已變更，請重新整理"}
			}
			if err != nil {
				return err
			}
			if err := root.Remove(tp); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return err
			}
			return nil
		}); err != nil {
			return err
		}
		os.Remove(s.thumbPath(a.ID))
		w.WriteHeader(204)
		return nil
	}
	if err := root.MkdirAll(trashDir, 0o755); err != nil {
		return err
	}
	tp := freeName(root, trashDir, time.Now().Format(trashStamp)+"-"+a.ID[:8]+"-"+path.Base(a.Path))
	ctx := r.Context()
	moved := false
	err = pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, `UPDATE assets SET deleted_at=now(), trash_path=$2
			WHERE id=$1 AND rel_path=$3 AND deleted_at IS NULL AND NOT missing`, a.ID, tp, a.Path)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return httpError{409, "相片已變更，請重新整理"}
		}
		err = moveFileNoReplace(root, a.Path, tp)
		moved = err == nil
		return err
	})
	if err != nil {
		if moved {
			return errors.Join(err, moveFileNoReplace(root, tp, a.Path))
		}
		return err
	}
	s.indexPaths(ctx, root, a.LibraryID, a.Path)
	w.WriteHeader(204)
	return nil
}

func (s *Server) restorePhoto(w http.ResponseWriter, r *http.Request) error {
	a, err := s.assetFor(r, r.PathValue("id"), true)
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
	if dir := path.Dir(a.Path); dir != "." {
		if err := root.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	ctx := r.Context()
	var tp string
	moved := false
	err = pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		if err := tx.QueryRow(ctx, `SELECT trash_path FROM assets WHERE id=$1 AND deleted_at IS NOT NULL FOR UPDATE`, a.ID).Scan(&tp); err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return httpError{409, "相片已變更，請重新整理"}
			}
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE assets SET deleted_at=NULL, trash_path=NULL WHERE id=$1`, a.ID); err != nil {
			var pgErr *pgconn.PgError
			if errors.As(err, &pgErr) && pgErr.ConstraintName == "assets_current_path" {
				return httpError{409, "原來的位置已經有同名檔案"}
			}
			return err
		}
		err := moveFileNoReplace(root, tp, a.Path)
		moved = err == nil
		if errors.Is(err, fs.ErrExist) {
			return httpError{409, "原來的位置已經有同名檔案"}
		}
		return err
	})
	if err != nil {
		if moved {
			return errors.Join(err, moveFileNoReplace(root, a.Path, tp))
		}
		return err
	}
	s.indexPaths(ctx, root, a.LibraryID, a.Path)
	w.WriteHeader(204)
	return nil
}

// photosStatus compares the photos indexed so far (with a thumbnail) with the photo files on disk.
func (s *Server) photosStatus(w http.ResponseWriter, r *http.Request) error {
	var st struct {
		Indexed  int  `json:"indexed"`
		Total    *int `json:"total"` // null until every photo library has had a file-index pass
		Scanning bool `json:"scanning"`
	}
	if err := s.db.QueryRow(r.Context(), `SELECT
		(SELECT count(*) FROM assets a JOIN libraries l ON l.id = a.library_id
			WHERE l.photos AND a.thumb_ready AND NOT a.missing AND a.deleted_at IS NULL AND `+canSee(r, "l.id")+`),
		(SELECT CASE WHEN bool_and(l.photo_files IS NOT NULL) THEN sum(l.photo_files)::int END FROM libraries l
			WHERE l.photos AND `+canSee(r, "l.id")+`),
		EXISTS (SELECT 1 FROM jobs j JOIN libraries l ON l.id::text = j.payload->>'library'
			WHERE j.kind = 'scan_library' AND j.status IN ('queued', 'running') AND l.photos AND `+canSee(r, "l.id")+`)`).
		Scan(&st.Indexed, &st.Total, &st.Scanning); err != nil {
		return err
	}
	writeJSON(w, 200, st)
	return nil
}
