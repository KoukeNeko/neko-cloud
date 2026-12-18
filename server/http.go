package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"net/http"
	"net/http/httputil"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"golang.org/x/crypto/bcrypt"
)

//go:embed web
var webFS embed.FS

type User struct {
	ID       string `json:"id"`
	Username string `json:"username"`
	IsAdmin  bool   `json:"isAdmin"`
}

type ctxKey struct{}
type sessionIDKey struct{}

func userOf(r *http.Request) User { return r.Context().Value(ctxKey{}).(User) }
func sessionIDOf(r *http.Request) string {
	v, _ := r.Context().Value(sessionIDKey{}).(string)
	return v
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

type httpError struct {
	code int
	msg  string
}

func (e httpError) Error() string { return e.msg }

func errBad(msg string) error      { return httpError{400, msg} }
func errNotFound(msg string) error { return httpError{404, msg} }

// handler adapts func(w, r) error so handlers can just return errors.
type handler func(w http.ResponseWriter, r *http.Request) error

func (h handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	err := h(w, r)
	if err == nil {
		return
	}
	var he httpError
	switch {
	case errors.As(err, &he):
		writeJSON(w, he.code, map[string]string{"error": he.msg})
	// os.Root's "path escapes from parent" (a symlink pointing out) is unexported, so match its text:
	// from outside, something you may not reach doesn't exist.
	case errors.Is(err, pgx.ErrNoRows), errors.Is(err, fs.ErrNotExist), strings.Contains(err.Error(), "path escapes from parent"):
		writeJSON(w, 404, map[string]string{"error": "找不到"})
	case errors.Is(err, fs.ErrExist):
		writeJSON(w, 409, map[string]string{"error": "已經存在"})
	default:
		log.Printf("%s %s: %v", r.Method, r.URL.Path, err)
		writeJSON(w, 500, map[string]string{"error": "伺服器內部錯誤"})
	}
}

func decode(r *http.Request, v any) error {
	if err := json.NewDecoder(http.MaxBytesReader(nil, r.Body, 1<<20)).Decode(v); err != nil {
		return errBad("請求格式錯誤")
	}
	return nil
}

func (s *Server) routes() http.Handler {
	mux := http.NewServeMux()
	pub := func(p string, h handler) { mux.Handle(p, h) }
	auth := func(p string, h handler) { mux.Handle(p, s.requireUser(h, false)) }
	admin := func(p string, h handler) { mux.Handle(p, s.requireUser(h, true)) }

	pub("GET /api/health", func(w http.ResponseWriter, r *http.Request) error {
		out := map[string]string{"status": "ok", "version": version, "serverId": s.getServerID(r.Context())}
		if p := s.routeProof(r.Context(), r.URL.Query().Get("key"), r.URL.Query().Get("nonce")); p != "" {
			out["proof"] = p
			// Only proven clients learn the current WAN address, so a renamed Funnel / new
			// domain reaches paired devices the next time they see this server on the LAN.
			out["wan"] = s.effectiveWanURL(r.Context())
		}
		writeJSON(w, 200, out)
		return nil
	})
	pub("GET /api/setup", s.getSetup)
	pub("POST /api/setup", s.postSetup)
	pub("POST /api/login", s.login)
	auth("POST /api/logout", s.logout)
	auth("GET /api/me", func(w http.ResponseWriter, r *http.Request) error {
		if tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer "); ok {
			// The web app's <img>, <video> and download links can't send headers: hand it a cookie.
			http.SetCookie(w, &http.Cookie{Name: sessionCookie, Value: tok, Path: "/api/", MaxAge: 30 * 24 * 3600,
				HttpOnly: true, Secure: s.isHTTPS(r), SameSite: http.SameSiteStrictMode})
		}
		writeJSON(w, 200, userOf(r))
		return nil
	})
	auth("POST /api/me/password", s.changeOwnPassword)
	auth("GET /api/sessions", s.listOwnSessions)
	auth("DELETE /api/sessions/{id}", s.deleteOwnSession)
	auth("POST /api/pair/create", s.createPair)
	auth("GET /api/pair/{id}", s.getPairStatus)
	auth("POST /api/pair/{id}/approve", s.approvePair)
	auth("POST /api/pair/{id}/reject", s.rejectPair)
	pub("POST /api/pair/claim", s.claimPair)
	pub("POST /api/pair/poll", s.pollPair)

	auth("GET /api/libraries", s.listLibraries)
	auth("POST /api/libraries/rescan", s.rescanLibraries)
	auth("GET /api/libraries/{id}/members", s.listMembers)
	auth("PUT /api/libraries/{id}/members", s.putMember)
	auth("DELETE /api/libraries/{id}/members/{user}", s.deleteMember)
	auth("GET /api/files", s.listDir)
	auth("GET /api/files/stat", s.statFile)
	auth("GET /api/files/download", s.download)
	auth("GET /api/files/preview", s.previewFile)
	auth("GET /api/files/archive", s.archiveFile)
	auth("PUT /api/files/upload", s.upload)
	auth("PUT /api/uploads/{id}", s.putUploadPart)
	auth("POST /api/files/mkdir", s.mkdir)
	auth("POST /api/files/move", s.move)
	auth("DELETE /api/files", s.deleteFile)
	auth("GET /api/files/search", s.searchFiles)
	auth("GET /api/files/recent", s.recentFiles)
	auth("GET /api/files/starred", s.listStarred)
	auth("PUT /api/files/starred", s.setStar)
	auth("DELETE /api/files/starred", s.setStar)
	auth("GET /api/files/trash", s.listTrash)
	auth("DELETE /api/files/trash", s.emptyTrash)
	auth("POST /api/files/restore", s.restoreFile)
	auth("POST /api/files/copy", s.copyFile)
	auth("GET /api/files/versions", s.listVersions)
	auth("POST /api/files/versions/restore", s.restoreVersion)
	auth("GET /api/files/zip", s.zipFiles)

	auth("GET /api/backup/devices", s.listDevices)
	auth("GET /api/backup/devices/{id}", s.getDevice)
	auth("PUT /api/backup/devices/{id}", s.putDevice)
	auth("DELETE /api/backup/devices/{id}", s.deleteDevice)
	auth("POST /api/backup/devices/{id}/check", s.checkBackup)
	auth("PUT /api/backup/devices/{id}/upload", s.backupUpload)

	auth("GET /api/photos/timeline", s.timeline)
	auth("GET /api/photos/months", s.months)
	auth("GET /api/photos/status", s.photosStatus)
	auth("GET /api/photos/favorites", s.listFavorites)
	auth("GET /api/photos/deleted", s.listDeleted)
	auth("GET /api/photos/places", s.places)
	auth("GET /api/photos/collections", s.collections)
	auth("PUT /api/photos/{id}/favorite", s.setFavorite)
	auth("DELETE /api/photos/{id}/favorite", s.setFavorite)
	auth("DELETE /api/photos/{id}", s.deletePhoto)
	auth("POST /api/photos/{id}/restore", s.restorePhoto)
	auth("GET /api/photos/{id}", s.getAsset)
	auth("GET /api/photos/{id}/thumb", s.thumb)
	auth("GET /api/photos/{id}/original", s.original)
	auth("GET /api/photos/memories", s.memories)
	auth("GET /api/photos/duplicates", s.duplicates)
	auth("POST /api/photos/duplicates/dismiss", s.dismissDuplicates)
	auth("GET /api/photos/search", s.smartSearch)
	auth("GET /api/photos/{id}/motion", s.motion)
	auth("GET /api/photos/{id}/info", s.photoInfo)
	auth("GET /api/people", s.listPeople)
	auth("GET /api/people/{id}", s.getPerson)
	auth("PUT /api/people/{id}", s.updatePerson)
	auth("PUT /api/faces/{id}", s.assignFace)
	auth("POST /api/people/{id}/merge", s.mergePerson)
	auth("GET /api/people/{id}/face", s.personFace)
	auth("GET /api/albums", s.listAlbums)
	auth("POST /api/albums", s.createAlbum)
	auth("GET /api/albums/{id}", s.getAlbum)
	auth("PUT /api/albums/{id}", s.renameAlbum)
	auth("DELETE /api/albums/{id}", s.deleteAlbum)
	auth("POST /api/albums/{id}/assets", s.addAlbumAssets)
	auth("DELETE /api/albums/{id}/assets/{asset}", s.removeAlbumAsset)
	auth("POST /api/albums/{id}/members", s.addAlbumMember)
	auth("DELETE /api/albums/{id}/members/{user}", s.removeAlbumMember)
	auth("GET /api/users", s.directory)
	auth("GET /api/shares", s.listShares)
	auth("POST /api/shares", s.createShare)
	auth("DELETE /api/shares/{token}", s.deleteShare)
	pub("GET /api/s/{token}", s.publicShare)
	pub("GET /api/s/{token}/{asset}/{what}", s.publicFile)
	pub("GET /api/s/{token}/file", s.publicShareFile)
	pub("GET /api/s/{token}/preview", s.publicSharePreview)
	pub("GET /api/s/{token}/archive", s.publicShareArchive)
	pub("GET /api/s/{token}/zip", s.publicShareZip)
	pub("GET /s/{token}", s.sharePage)
	s.musicRoutes(auth) // music.go

	s.filesRoutes(auth, pub) // activity.go

	admin("GET /api/admin/system", s.system)
	admin("GET /api/admin/updates", s.getUpdateStatus)
	admin("POST /api/admin/updates", s.requestUpdate)
	admin("GET /api/admin/users", s.listUsers)
	admin("POST /api/admin/users", s.createUser)
	admin("DELETE /api/admin/users/{id}", s.deleteUser)
	admin("POST /api/admin/users/{id}/password", s.resetPassword)
	admin("GET /api/admin/libraries", s.listLibraries)
	admin("POST /api/admin/libraries", s.createLibrary)
	admin("GET /api/admin/folders", s.folders)
	admin("DELETE /api/admin/libraries/{id}", s.deleteLibrary)
	admin("POST /api/admin/libraries/{id}/scan", s.scanLibrary)
	admin("PUT /api/admin/libraries/{id}/photos", s.setLibraryPhotos)
	admin("GET /api/admin/jobs", s.listJobs)
	admin("POST /api/admin/jobs/retry", s.retryJobs)
	admin("DELETE /api/admin/jobs", s.dismissJobs)
	admin("DELETE /api/admin/jobs/{id}", s.dismissJobs)
	admin("GET /api/admin/connect", s.getAdminConnect)
	admin("PUT /api/admin/connect", s.putAdminConnect)
	admin("POST /api/admin/connect/probe", s.probeAdminConnect)
	admin("GET /api/admin/connect/funnel", s.getFunnelStatus)
	admin("POST /api/admin/connect/funnel/rename", s.renameMachine)
	admin("POST /api/admin/connect/funnel/{action}", s.runFunnelAction)
	admin("GET /api/admin/pairs/pending", s.listPendingPairs)
	admin("GET /api/admin/sessions", s.listAdminSessions)
	admin("DELETE /api/admin/sessions/{id}", s.deleteAdminSession)

	mux.Handle("/api/", handler(func(w http.ResponseWriter, r *http.Request) error { return errNotFound("沒有這個 API") }))
	if s.cfg.WebURL != nil {
		mux.Handle("/", &httputil.ReverseProxy{Rewrite: func(pr *httputil.ProxyRequest) { pr.SetURL(s.cfg.WebURL) }})
	} else {
		mux.Handle("/", webFiles())
	}
	return s.securityMiddleware(mux)
}

// webFiles serves the embedded web app: from nekod itself, or from a NEKO_ROLE=web service that
// nekod forwards everything outside the API to.
func webFiles() http.Handler {
	web, _ := fs.Sub(webFS, "web")
	static := http.FileServerFS(web)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if (strings.HasPrefix(r.URL.Path, "/fonts/") && strings.HasSuffix(r.URL.Path, ".woff2")) || strings.HasPrefix(r.URL.Path, "/vendor/") {
			w.Header().Set("Cache-Control", "public, max-age=2592000") // MB-sized, versioned third-party files: no-cache would refetch them on every load
		} else {
			w.Header().Set("Cache-Control", "no-cache") // embedded files have no mtime; without this, upgrades show stale UI
		}
		static.ServeHTTP(w, r)
	})
}

// ---- auth ----

func hashToken(t string) string {
	h := sha256.Sum256([]byte(t))
	return hex.EncodeToString(h[:])
}

const sessionCookie = "neko_session"

func (s *Server) requireUser(h handler, adminOnly bool) http.Handler {
	return handler(func(w http.ResponseWriter, r *http.Request) error {
		tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if c, err := r.Cookie(sessionCookie); !ok && err == nil && (r.Method == http.MethodGet || r.Method == http.MethodHead) {
			tok, ok = c.Value, true // reads only: the cookie must never authorize a change
		}
		if !ok || tok == "" {
			return httpError{401, "請先登入"}
		}
		var u User
		var sid string
		var lastSeen time.Time
		tokHash := hashToken(tok)
		err := s.db.QueryRow(r.Context(), `
			SELECT s.id::text, u.id, u.username, u.is_admin, s.last_seen_at
			FROM sessions s JOIN users u ON u.id = s.user_id
			WHERE s.token_hash = $1 AND s.expires_at > now()
			  AND s.last_seen_at > now() - interval '30 days'`, tokHash).Scan(&sid, &u.ID, &u.Username, &u.IsAdmin, &lastSeen)
		if errors.Is(err, pgx.ErrNoRows) {
			return httpError{401, "登入已過期，請重新登入"}
		} else if err != nil {
			return err
		}
		if adminOnly {
			if !u.IsAdmin {
				return httpError{403, "需要管理員權限"}
			}
			if s.adminBlockedForRequest(r) {
				return httpError{403, "管理介面目前僅限區網存取"}
			}
		}
		if time.Since(lastSeen) > 5*time.Minute {
			_, _ = s.db.Exec(r.Context(), `UPDATE sessions SET last_seen_at=now(), last_ip=$2, via=$3 WHERE token_hash=$1`,
				tokHash, s.clientIP(r), s.requestVia(r))
		}
		ctx := context.WithValue(r.Context(), ctxKey{}, u)
		ctx = context.WithValue(ctx, sessionIDKey{}, sid)
		return h(w, r.WithContext(ctx))
	})
}

func validCredentials(username, password string) error {
	if len(username) < 1 || len(username) > 64 || strings.ContainsAny(username, " /\\") {
		return errBad("帳號需為 1 到 64 個字元，不能有空白或斜線")
	}
	if len(password) < 8 || len(password) > 72 { // bcrypt ignores bytes past 72
		return errBad("密碼需為 8 到 72 個字元")
	}
	return nil
}

func (s *Server) insertUser(ctx context.Context, username, password string, isAdmin bool) (User, error) {
	if err := validCredentials(username, password); err != nil {
		return User{}, err
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return User{}, err
	}
	u := User{Username: username, IsAdmin: isAdmin}
	err = s.db.QueryRow(ctx, `INSERT INTO users (username, password_hash, is_admin) VALUES ($1,$2,$3)
		ON CONFLICT (username) DO NOTHING RETURNING id`, username, hash, isAdmin).Scan(&u.ID)
	if errors.Is(err, pgx.ErrNoRows) {
		return User{}, httpError{409, "這個帳號已經有人使用"}
	}
	return u, err
}

func (s *Server) getSetup(w http.ResponseWriter, r *http.Request) error {
	var n int
	if err := s.db.QueryRow(r.Context(), `SELECT count(*) FROM users`).Scan(&n); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{
		"needsSetup":    n == 0,
		"version":       version,
		"requiresToken": n == 0 && s.setupNeedsToken(r),
	})
	return nil
}

// postSetup creates the first admin. Only works while there are no users.
func (s *Server) postSetup(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Username   string `json:"username"`
		Password   string `json:"password"`
		SetupToken string `json:"setupToken"`
		DeviceName string `json:"deviceName"`
		Platform   string `json:"platform"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if s.setupNeedsToken(r) {
		if len(in.SetupToken) == 0 || subtle.ConstantTimeCompare([]byte(strings.TrimSpace(in.SetupToken)), []byte(s.setupToken)) != 1 {
			return httpError{403, "從外網初始化需要設定安全碼（請查看伺服器啟動日誌或 NEKO_SETUP_TOKEN）"}
		}
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	// Serialize concurrent setup attempts.
	if _, err := tx.Exec(r.Context(), `LOCK TABLE users IN EXCLUSIVE MODE`); err != nil {
		return err
	}
	var n int
	tx.QueryRow(r.Context(), `SELECT count(*) FROM users`).Scan(&n)
	if n > 0 {
		return httpError{409, "伺服器已經設定過了"}
	}
	if err := validCredentials(in.Username, in.Password); err != nil {
		return err
	}
	hash, _ := bcrypt.GenerateFromPassword([]byte(in.Password), bcrypt.DefaultCost)
	if _, err := tx.Exec(r.Context(), `INSERT INTO users (username, password_hash, is_admin) VALUES ($1,$2,true)`, in.Username, hash); err != nil {
		return err
	}
	if err := tx.Commit(r.Context()); err != nil {
		return err
	}
	return s.login(w, r.WithContext(context.WithValue(r.Context(), loginBody{}, loginInput{
		Username: in.Username, Password: in.Password, DeviceName: in.DeviceName, Platform: in.Platform,
	})))
}

type loginBody struct{}
type loginInput struct {
	Username   string `json:"username"`
	Password   string `json:"password"`
	DeviceName string `json:"deviceName"`
	Platform   string `json:"platform"`
	Remember   *bool  `json:"remember"` // false: a short session for a shared computer
}

var dummyHash, _ = bcrypt.GenerateFromPassword([]byte("not-a-user"), bcrypt.DefaultCost)

func (s *Server) login(w http.ResponseWriter, r *http.Request) error {
	in, ok := r.Context().Value(loginBody{}).(loginInput)
	if !ok {
		if err := decode(r, &in); err != nil {
			return err
		}
	}
	ip := s.clientIP(r)
	userKey := strings.ToLower(strings.TrimSpace(in.Username))
	if s.limiter != nil && (s.limiter.isLocked("login:ip:"+ip) || (userKey != "" && s.limiter.isLocked("login:u:"+userKey))) {
		return httpError{429, "登入失敗次數過多，請 5 分鐘後再試"}
	}
	var u User
	var hash []byte
	err := s.db.QueryRow(r.Context(), `SELECT id, username, is_admin, password_hash FROM users WHERE username=$1`, in.Username).
		Scan(&u.ID, &u.Username, &u.IsAdmin, &hash)
	if errors.Is(err, pgx.ErrNoRows) {
		bcrypt.CompareHashAndPassword(dummyHash, []byte(in.Password)) // same timing as a real user
		if s.limiter != nil {
			s.limiter.recordFailure("login:ip:" + ip)
			if userKey != "" {
				s.limiter.recordFailure("login:u:" + userKey)
			}
		}
		return httpError{401, "帳號或密碼錯誤"}
	} else if err != nil {
		return err
	}
	if bcrypt.CompareHashAndPassword(hash, []byte(in.Password)) != nil {
		if s.limiter != nil {
			s.limiter.recordFailure("login:ip:" + ip)
			if userKey != "" {
				s.limiter.recordFailure("login:u:" + userKey)
			}
		}
		return httpError{401, "帳號或密碼錯誤"}
	}
	if s.limiter != nil {
		s.limiter.reset("login:u:" + userKey)
	}
	tok, exp, err := s.createSession(r.Context(), u.ID, in.DeviceName, in.Platform, r)
	if err != nil {
		return err
	}
	if in.Remember != nil && !*in.Remember {
		exp = time.Now().Add(12 * time.Hour)
		if _, err := s.db.Exec(r.Context(), `UPDATE sessions SET expires_at=$2 WHERE token_hash=$1`, hashToken(tok), exp); err != nil {
			return err
		}
	}
	cfg := s.getConnectSettings(r.Context())
	writeJSON(w, 200, map[string]any{
		"token":     tok,
		"expiresAt": exp,
		"user":      u,
		"serverId":  cfg.ServerID,
		"lanServer": cfg.LanURL,
	})
	return nil
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request) error {
	tok := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	_, err := s.db.Exec(r.Context(), `DELETE FROM sessions WHERE token_hash=$1`, hashToken(tok))
	http.SetCookie(w, &http.Cookie{Name: sessionCookie, Path: "/api/", MaxAge: -1})
	w.WriteHeader(204)
	return err
}

func (s *Server) changeOwnPassword(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Current, Password string }
	if err := decode(r, &in); err != nil {
		return err
	}
	var hash []byte
	if err := s.db.QueryRow(r.Context(), `SELECT password_hash FROM users WHERE id=$1`, userOf(r).ID).Scan(&hash); err != nil {
		return err
	}
	if bcrypt.CompareHashAndPassword(hash, []byte(in.Current)) != nil {
		return httpError{403, "目前的密碼不正確"}
	}
	return s.setPassword(w, r, userOf(r).ID, in.Password)
}

func (s *Server) setPassword(w http.ResponseWriter, r *http.Request, id, password string) error {
	if err := validCredentials("x", password); err != nil {
		return err
	}
	hash, _ := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	tag, err := s.db.Exec(r.Context(), `UPDATE users SET password_hash=$2 WHERE id=$1`, id, hash)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個使用者")
	}
	// Sign out everywhere else after a password change.
	s.db.Exec(r.Context(), `DELETE FROM sessions WHERE user_id=$1 AND token_hash <> $2`, id,
		hashToken(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")))
	w.WriteHeader(204)
	return nil
}
