package main

import (
	"crypto/rand"
	"encoding/base64"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// Share links: anyone with the link can view (and download) the shared photos without signing in.
// A link shares an album (it follows later changes) or a fixed set of photos.

type share struct {
	Token     string     `json:"token"`
	Title     string     `json:"title"`
	AlbumID   *string    `json:"albumId,omitempty"`
	Count     int        `json:"count"`
	CreatedAt time.Time  `json:"createdAt"`
	ExpiresAt *time.Time `json:"expiresAt,omitempty"`
	Path      string     `json:"path"`
}

func (s *Server) createShare(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		AlbumID string
		IDs     []string
		Title   string
		Days    int
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	u := userOf(r)
	var album *string
	title := strings.TrimSpace(in.Title)
	if in.AlbumID != "" {
		r.SetPathValue("id", in.AlbumID)
		al, err := s.album(r, false)
		if err != nil {
			return err
		}
		album = &al.ID
		if title == "" {
			title = al.Name
		}
		in.IDs = nil
	} else if len(in.IDs) == 0 || len(in.IDs) > 5000 {
		return errBad("請選擇 1 到 5000 張相片")
	}
	if title == "" {
		title = u.Username + " 分享的相片"
	}
	if len(title) > 200 {
		return errBad("標題太長")
	}
	var exp *time.Time
	if in.Days > 0 {
		t := time.Now().Add(time.Duration(in.Days) * 24 * time.Hour)
		exp = &t
	}
	b := make([]byte, 16)
	rand.Read(b)
	tok := base64.RawURLEncoding.EncodeToString(b)
	var ids any
	if album == nil {
		ids = in.IDs
	}
	if _, err := s.db.Exec(r.Context(), `INSERT INTO shares (token, owner_id, album_id, asset_ids, title, expires_at)
		VALUES ($1,$2,$3,(SELECT array_agg(id) FROM assets WHERE id::text = ANY($4::text[])),$5,$6)`, tok, u.ID, album, ids, title, exp); err != nil {
		return err
	}
	writeJSON(w, 201, share{Token: tok, Title: title, AlbumID: album, CreatedAt: time.Now(), ExpiresAt: exp, Path: "/s/" + tok})
	return nil
}

func (s *Server) listShares(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT token, title, album_id::text,
		coalesce(cardinality(asset_ids), (SELECT count(*) FROM album_assets aa WHERE aa.album_id = sh.album_id)::int),
		created_at, expires_at FROM shares sh WHERE owner_id=$1 ORDER BY created_at DESC`, userOf(r).ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	out := []share{}
	for rows.Next() {
		var sh share
		if err := rows.Scan(&sh.Token, &sh.Title, &sh.AlbumID, &sh.Count, &sh.CreatedAt, &sh.ExpiresAt); err != nil {
			return err
		}
		sh.Path = "/s/" + sh.Token
		out = append(out, sh)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

func (s *Server) deleteShare(w http.ResponseWriter, r *http.Request) error {
	_, err := s.db.Exec(r.Context(), `DELETE FROM shares WHERE token=$1 AND owner_id=$2`, r.PathValue("token"), userOf(r).ID)
	w.WriteHeader(204)
	return err
}

// sharedAssets returns a live link's title and photos, or 404 for unknown or expired links.
func (s *Server) sharedAssets(r *http.Request) (string, []Asset, error) {
	var title string
	var album *string
	var ids []string
	err := s.db.QueryRow(r.Context(), `SELECT title, album_id::text, asset_ids::text[] FROM shares
		WHERE token=$1 AND (expires_at IS NULL OR expires_at > now())`, r.PathValue("token")).Scan(&title, &album, &ids)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", nil, errNotFound("這個分享連結不存在或已過期")
	} else if err != nil {
		return "", nil, err
	}
	var rows pgx.Rows
	if album != nil {
		rows, err = s.db.Query(r.Context(), `SELECT `+assetCols+` FROM album_assets aa JOIN assets a ON a.id = aa.asset_id
			WHERE aa.album_id::text = $1 AND NOT a.missing AND a.deleted_at IS NULL ORDER BY coalesce(a.taken_at, a.mtime) DESC`, *album)
	} else {
		rows, err = s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a
			WHERE a.id::text = ANY($1) AND NOT a.missing AND a.deleted_at IS NULL ORDER BY coalesce(a.taken_at, a.mtime) DESC`, ids)
	}
	if err != nil {
		return "", nil, err
	}
	list, err := scanAssets(rows)
	return title, list, err
}

// publicAsset is the shared view of a photo: no library ids or paths, only the file name.
type publicAsset struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Kind       string     `json:"kind"`
	TakenAt    *time.Time `json:"takenAt"`
	Width      *int       `json:"width"`
	Height     *int       `json:"height"`
	DurationMs *int       `json:"durationMs"`
	Place      *string    `json:"place,omitempty"`
}

func (s *Server) publicShare(w http.ResponseWriter, r *http.Request) error {
	title, list, err := s.sharedAssets(r)
	if err != nil {
		return err
	}
	out := make([]publicAsset, len(list))
	for i, a := range list {
		out[i] = publicAsset{a.ID, a.Path[strings.LastIndex(a.Path, "/")+1:], a.Kind, a.TakenAt, a.Width, a.Height, a.DurationMs, a.Place}
	}
	writeJSON(w, 200, map[string]any{"title": title, "assets": out})
	return nil
}

// publicFile serves a shared photo's thumbnail or original after checking it belongs to the link.
func (s *Server) publicFile(w http.ResponseWriter, r *http.Request) error {
	_, list, err := s.sharedAssets(r)
	if err != nil {
		return err
	}
	id := r.PathValue("asset")
	for _, a := range list {
		if a.ID != id {
			continue
		}
		r.SetPathValue("id", id)
		if r.PathValue("what") == "thumb" {
			return s.thumb(w, r)
		}
		return s.original(w, r)
	}
	return errNotFound("這張相片不在分享內容裡")
}

func (s *Server) sharePage(w http.ResponseWriter, r *http.Request) error {
	b, err := webFS.ReadFile("web/share.html")
	if err != nil {
		return err
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Referrer-Policy", "no-referrer") // keep the token out of Referer headers
	w.Write(b)
	return nil
}
