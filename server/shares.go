package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"path"
	"sort"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"golang.org/x/crypto/bcrypt"
)

// Share links: anyone with the link can view (and download) without signing in.
// A link shares an album (it follows later changes), a fixed set of photos, or a file or
// folder in a library (it follows moves made through the API).

type share struct {
	Token     string     `json:"token"`
	Title     string     `json:"title"`
	AlbumID   *string    `json:"albumId,omitempty"`
	Count     int        `json:"count"`
	CreatedAt time.Time  `json:"createdAt"`
	ExpiresAt *time.Time `json:"expiresAt,omitempty"`
	Path      string     `json:"path"`
	URL       string     `json:"url"` // full public link from shareBaseURL; clients use it as is
	Lib       *string    `json:"lib,omitempty"`
	File      *string    `json:"file,omitempty"` // shared file or folder, relative to the library
	Password  bool       `json:"hasPassword"`    // the hash itself never leaves the server
	Download  bool       `json:"allowDownload"`
	Views     int        `json:"views"`
}

// shareCols are the columns scanShare reads, in order.
const shareCols = `token, title, album_id::text,
	coalesce(cardinality(asset_ids), (SELECT count(*) FROM album_assets aa WHERE aa.album_id = sh.album_id)::int),
	created_at, expires_at, library_id::text, rel_path, password_hash IS NOT NULL, allow_download, views`

func scanShare(row pgx.Row) (share, error) {
	var sh share
	err := row.Scan(&sh.Token, &sh.Title, &sh.AlbumID, &sh.Count, &sh.CreatedAt, &sh.ExpiresAt, &sh.Lib, &sh.File, &sh.Password, &sh.Download, &sh.Views)
	sh.Path = "/s/" + sh.Token
	return sh, err
}

// sharePassword validates and hashes a link password; "" clears it.
func sharePassword(p string) (*string, error) {
	if p == "" {
		return nil, nil
	}
	if len(p) < 4 || len(p) > 72 {
		return nil, errBad("連結密碼需為 4 到 72 個字元")
	}
	h, err := bcrypt.GenerateFromPassword([]byte(p), bcrypt.DefaultCost)
	hs := string(h)
	return &hs, err
}

// nekoPath reports whether a path is inside Neko's own folders (trash, partial uploads).
func nekoPath(rel string) bool {
	for _, seg := range strings.Split(rel, "/") {
		if strings.HasPrefix(seg, ".neko") {
			return true
		}
	}
	return false
}

func (s *Server) createShare(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		AlbumID       string
		IDs           []string
		Lib           string
		Path          string
		Title         string
		Days          int
		Password      string
		AllowDownload *bool
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	pw, err := sharePassword(in.Password)
	if err != nil {
		return err
	}
	allow := in.AllowDownload == nil || *in.AllowDownload
	u := userOf(r)
	var album, lib, file *string
	var linkDir bool
	title := strings.TrimSpace(in.Title)
	if in.Lib != "" {
		root, l, rel, err := s.open(r, in.Lib, in.Path)
		if err != nil {
			return err
		}
		info, err := root.Stat(rel)
		root.Close()
		if err != nil {
			return err
		}
		if rel == "." || nekoPath(rel) {
			return errBad("不能分享整個儲存空間或垃圾桶裡的項目")
		}
		lib, file, linkDir = &l.ID, &rel, info.IsDir()
		if title == "" {
			title = info.Name()
		}
		in.IDs = nil
	} else if in.AlbumID != "" {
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
	if album == nil && lib == nil {
		ids = in.IDs
	}
	if _, err := s.db.Exec(r.Context(), `INSERT INTO shares (token, owner_id, album_id, asset_ids, title, expires_at, library_id, rel_path, password_hash, allow_download)
		VALUES ($1,$2,$3,(SELECT array_agg(id) FROM assets a WHERE id::text = ANY($4::text[]) AND `+canSee(r, "a.library_id")+`),$5,$6,$7,$8,$9,$10)`, tok, u.ID, album, ids, title, exp, lib, file, pw, allow); err != nil {
		return err
	}
	if lib != nil {
		s.logActivity(r.Context(), u.ID, *lib, *file, linkDir, "link", "")
	}
	writeJSON(w, 201, share{Token: tok, Title: title, AlbumID: album, CreatedAt: time.Now(), ExpiresAt: exp, Path: "/s/" + tok,
		URL: s.shareBaseURL(r.Context()) + "/s/" + tok, Lib: lib, File: file, Password: pw != nil, Download: allow})
	return nil
}

func (s *Server) listShares(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT `+shareCols+` FROM shares sh WHERE owner_id=$1 ORDER BY created_at DESC`, userOf(r).ID)
	if err != nil {
		return err
	}
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (share, error) { return scanShare(row) })
	if err != nil {
		return err
	}
	base := s.shareBaseURL(r.Context())
	for i := range out {
		out[i].URL = base + out[i].Path
	}
	writeJSON(w, 200, out)
	return nil
}

// updateShare changes a link's options: days (0 = never expires) counts from now, password ""
// removes it, allowDownload false makes the link preview-only. Omitted fields stay as they are.
func (s *Server) updateShare(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Days          *int
		Password      *string
		AllowDownload *bool
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	tok, uid := r.PathValue("token"), userOf(r).ID
	if in.Days != nil {
		if *in.Days < 0 || *in.Days > 3650 {
			return errBad("到期天數需為 0 到 3650")
		}
		var exp *time.Time
		if *in.Days > 0 {
			t := time.Now().Add(time.Duration(*in.Days) * 24 * time.Hour)
			exp = &t
		}
		if _, err := s.db.Exec(r.Context(), `UPDATE shares SET expires_at=$3 WHERE token=$1 AND owner_id=$2`, tok, uid, exp); err != nil {
			return err
		}
	}
	if in.Password != nil {
		pw, err := sharePassword(*in.Password)
		if err != nil {
			return err
		}
		if _, err := s.db.Exec(r.Context(), `UPDATE shares SET password_hash=$3 WHERE token=$1 AND owner_id=$2`, tok, uid, pw); err != nil {
			return err
		}
	}
	if in.AllowDownload != nil {
		if _, err := s.db.Exec(r.Context(), `UPDATE shares SET allow_download=$3 WHERE token=$1 AND owner_id=$2`, tok, uid, *in.AllowDownload); err != nil {
			return err
		}
	}
	sh, err := scanShare(s.db.QueryRow(r.Context(), `SELECT `+shareCols+` FROM shares sh WHERE token=$1 AND owner_id=$2`, tok, uid))
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("找不到這個分享連結")
	} else if err != nil {
		return err
	}
	sh.URL = s.shareBaseURL(r.Context()) + sh.Path
	writeJSON(w, 200, sh)
	return nil
}

// shareKey is the unlock cookie's value for a password link: only the server knows the hash,
// and a new password changes it, which locks out everyone who unlocked the old one.
func shareKey(token, hash string) string { return hashToken(token + "\x00" + hash) }

func shareCookie(token string) string { return "neko_s_" + hashToken(token)[:16] }

// unlockShare checks a link's password and hands the browser a cookie for that link only.
func (s *Server) unlockShare(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Password string }
	if err := decode(r, &in); err != nil {
		return err
	}
	tok, key := r.PathValue("token"), "share:"+s.clientIP(r)
	if s.limiter != nil && s.limiter.isLocked(key) {
		return httpError{429, "嘗試次數過多，請 5 分鐘後再試"}
	}
	var hash *string
	err := s.db.QueryRow(r.Context(), `SELECT password_hash FROM shares WHERE token=$1 AND (expires_at IS NULL OR expires_at > now())`, tok).Scan(&hash)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("這個分享連結不存在或已過期")
	} else if err != nil {
		return err
	}
	if hash != nil && bcrypt.CompareHashAndPassword([]byte(*hash), []byte(in.Password)) != nil {
		if s.limiter != nil {
			s.limiter.recordFailure(key)
		}
		return httpError{403, "密碼不正確"}
	}
	if hash != nil {
		http.SetCookie(w, &http.Cookie{Name: shareCookie(tok), Value: shareKey(tok, *hash), Path: "/api/s/" + tok,
			HttpOnly: true, Secure: s.isHTTPS(r), SameSite: http.SameSiteLaxMode})
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) deleteShare(w http.ResponseWriter, r *http.Request) error {
	_, err := s.db.Exec(r.Context(), `DELETE FROM shares WHERE token=$1 AND owner_id=$2`, r.PathValue("token"), userOf(r).ID)
	w.WriteHeader(204)
	return err
}

type shareRow struct {
	title            string
	album, lib, file *string
	ids              []string
	download         bool
}

// shareByToken finds a live link, or 404 for unknown or expired links. A file link also dies
// when its creator loses access to the library. A password link answers 401 until unlocked.
func (s *Server) shareByToken(r *http.Request) (shareRow, error) {
	var sh shareRow
	var hash *string
	tok := r.PathValue("token")
	err := s.db.QueryRow(r.Context(), `SELECT title, album_id::text, asset_ids::text[], library_id::text, rel_path, password_hash, allow_download FROM shares
		WHERE token=$1 AND (expires_at IS NULL OR expires_at > now())
		AND (library_id IS NULL OR lib_role(library_id, owner_id) IS NOT NULL)`, tok).Scan(&sh.title, &sh.album, &sh.ids, &sh.lib, &sh.file, &hash, &sh.download)
	if errors.Is(err, pgx.ErrNoRows) {
		return sh, errNotFound("這個分享連結不存在或已過期")
	}
	if err == nil && hash != nil {
		c, cerr := r.Cookie(shareCookie(tok))
		if cerr != nil || subtle.ConstantTimeCompare([]byte(c.Value), []byte(shareKey(tok, *hash))) != 1 {
			return sh, httpError{401, "這個連結需要密碼"}
		}
	}
	return sh, err
}

// sharedAssets returns a photo link's photos; a file link has none.
func (s *Server) sharedAssets(r *http.Request, sh shareRow) ([]Asset, error) {
	var rows pgx.Rows
	var err error
	switch {
	case sh.lib != nil:
		return nil, nil
	case sh.album != nil:
		rows, err = s.db.Query(r.Context(), `SELECT `+assetCols+` FROM album_assets aa JOIN assets a ON a.id = aa.asset_id
			WHERE aa.album_id::text = $1 AND NOT a.missing AND a.deleted_at IS NULL ORDER BY coalesce(a.taken_at, a.mtime) DESC`, *sh.album)
	default:
		rows, err = s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a
			WHERE a.id::text = ANY($1) AND NOT a.missing AND a.deleted_at IS NULL ORDER BY coalesce(a.taken_at, a.mtime) DESC`, sh.ids)
	}
	if err != nil {
		return nil, err
	}
	return scanAssets(rows)
}

// shareTarget opens a file link and resolves ?path= inside it. The returned root is the shared
// folder itself (or a shared file's folder), so neither ".." nor a symlink can reach past it.
// rel is relative to that root; the caller closes it.
func (s *Server) shareTarget(r *http.Request) (root *os.Root, sh shareRow, rel string, err error) {
	root, sh, _, rel, _, err = s.shareTargetLib(r)
	return root, sh, rel, err
}

func (s *Server) shareTargetLib(r *http.Request) (root *os.Root, sh shareRow, l Library, rel, libRel string, err error) {
	sh, err = s.shareByToken(r)
	if err != nil {
		return nil, sh, l, "", "", err
	}
	if sh.lib == nil {
		return nil, sh, l, "", "", errNotFound("這個分享連結沒有檔案")
	}
	l, err = s.library(r.Context(), *sh.lib) // no user here: the link itself is the permission
	if err != nil {
		return nil, sh, l, "", "", errNotFound("這個分享連結不存在或已過期")
	}
	lib, err := openRoot(l)
	if err != nil {
		return nil, sh, l, "", "", err
	}
	defer lib.Close()
	base := cleanRel(*sh.file)
	if nekoPath(base) { // in the trash: the link sleeps until the item is restored
		return nil, sh, l, "", "", errNotFound("這個分享連結不存在或已過期")
	}
	info, err := lib.Stat(base)
	if err != nil {
		return nil, sh, l, "", "", err
	}
	rel = cleanRel(r.URL.Query().Get("path")) // cleanRel clamps ".."
	dir := base
	libRel = path.Join(base, rel)
	if !info.IsDir() {
		dir, rel = path.Dir(base), path.Base(base) // a file link has nothing to browse
		libRel = base
	}
	if nekoPath(rel) {
		return nil, sh, l, "", "", errNotFound("找不到")
	}
	root, err = lib.OpenRoot(dir)
	if err != nil {
		return nil, sh, l, "", "", err
	}
	return root, sh, l, rel, libRel, nil
}

// publicFolder is the public view of a file link: the item, and a listing when it's a folder.
// Paths are relative to the shared item, never the library.
func (s *Server) publicFolder(w http.ResponseWriter, r *http.Request) error {
	root, sh, rel, err := s.shareTarget(r)
	if err != nil {
		return err
	}
	defer root.Close()
	info, err := root.Stat(rel)
	if err != nil {
		return err
	}
	shown := rel // what the public page passes back as ?path=; "" is the shared item itself
	if rel == "." || !info.IsDir() {
		shown = ""
	}
	out := map[string]any{"title": sh.title, "path": shown, "allowDownload": sh.download,
		"file": Entry{Name: info.Name(), Path: shown, Dir: info.IsDir(), Size: info.Size(), Mtime: info.ModTime()}}
	if info.IsDir() {
		des, err := fs.ReadDir(root.FS(), rel)
		if err != nil {
			return err
		}
		entries := []Entry{}
		for _, de := range des {
			fi, err := de.Info()
			if err != nil || strings.HasPrefix(de.Name(), ".neko") {
				continue
			}
			entries = append(entries, Entry{Name: de.Name(), Path: path.Join(rel, de.Name()), Dir: de.IsDir(), Size: fi.Size(), Mtime: fi.ModTime()})
		}
		sort.Slice(entries, func(i, j int) bool {
			if entries[i].Dir != entries[j].Dir {
				return entries[i].Dir
			}
			return strings.ToLower(entries[i].Name) < strings.ToLower(entries[j].Name)
		})
		out["entries"] = entries
	}
	writeJSON(w, 200, out)
	return nil
}

func (s *Server) publicShareFile(w http.ResponseWriter, r *http.Request) error {
	root, sh, rel, err := s.shareTarget(r)
	if err != nil {
		return err
	}
	defer root.Close()
	inline := r.URL.Query().Get("inline") == "1"
	if !sh.download && !inline {
		return httpError{403, "這個連結只能線上預覽"}
	}
	return serveFile(w, r, root, rel, inline)
}

func (s *Server) publicShareZip(w http.ResponseWriter, r *http.Request) error {
	root, sh, rel, err := s.shareTarget(r)
	if err != nil {
		return err
	}
	defer root.Close()
	if !sh.download {
		return httpError{403, "這個連結只能線上預覽"}
	}
	return writeZip(w, root.FS(), []string{rel}, sh.title)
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
	sh, err := s.shareByToken(r)
	var he httpError
	if errors.As(err, &he) && he.code == 401 {
		writeJSON(w, 401, map[string]any{"error": he.msg, "password": true}) // the page asks for it
		return nil
	} else if err != nil {
		return err
	}
	if r.URL.Query().Get("path") == "" { // a visit, not a click inside a shared folder
		s.db.Exec(r.Context(), `UPDATE shares SET views = views + 1 WHERE token=$1`, r.PathValue("token"))
	}
	if sh.lib != nil {
		return s.publicFolder(w, r)
	}
	list, err := s.sharedAssets(r, sh)
	if err != nil {
		return err
	}
	title := sh.title
	out := make([]publicAsset, len(list))
	for i, a := range list {
		out[i] = publicAsset{a.ID, a.Path[strings.LastIndex(a.Path, "/")+1:], a.Kind, a.TakenAt, a.Width, a.Height, a.DurationMs, a.Place}
	}
	writeJSON(w, 200, map[string]any{"title": title, "assets": out, "allowDownload": sh.download})
	return nil
}

// publicFile serves a shared photo's thumbnail or original after checking it belongs to the link.
func (s *Server) publicFile(w http.ResponseWriter, r *http.Request) error {
	sh, err := s.shareByToken(r)
	if err != nil {
		return err
	}
	list, err := s.sharedAssets(r, sh)
	if err != nil {
		return err
	}
	id := r.PathValue("asset")
	for _, a := range list {
		if a.ID != id {
			continue
		}
		// A preview-only link never hands out a photo's full-resolution original; videos still
		// stream the original because there is nothing else to play.
		if r.PathValue("what") == "thumb" || (!sh.download && a.Kind == "image") {
			return s.serveThumb(w, r, a) // the link is the permission; there is no user
		}
		return s.serveOriginal(w, r, a)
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
