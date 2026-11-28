package main

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// ConnectSettings describes how clients reach nekod over LAN and WAN.
type ConnectSettings struct {
	ServerID        string `json:"serverId"`
	Mode            string `json:"mode"`            // "funnel" | "standard"
	FunnelURL       string `json:"funnelUrl"`       // e.g. https://neko.family.ts.net
	FunnelScope     string `json:"funnelScope"`     // "all" | "share"
	WanURL          string `json:"wanUrl"`          // standard mode WAN HTTPS URL (optional)
	LanURL          string `json:"lanUrl"`          // local LAN URL for fast Wi-Fi sync
	TrustProxy      bool   `json:"trustProxy"`      // trust X-Forwarded-Proto / X-Forwarded-For
	RequireApproval bool   `json:"requireApproval"` // require 6-digit web confirmation on QR scan
	AdminLanOnly    bool   `json:"adminLanOnly"`    // restrict /api/admin/* to LAN / private IPs
}

type SessionInfo struct {
	ID         string    `json:"id"`
	UserID     string    `json:"userId"`
	Username   string    `json:"username"`
	DeviceName string    `json:"deviceName"`
	Platform   string    `json:"platform"`
	LastIP     string    `json:"lastIp"`
	Via        string    `json:"via"`
	CreatedAt  time.Time `json:"createdAt"`
	LastSeenAt time.Time `json:"lastSeenAt"`
	ExpiresAt  time.Time `json:"expiresAt"`
	Current    bool      `json:"current"`
}

// ---- Rate limiter (in-memory, zero external dependency) ----

type rateEntry struct {
	fails     []time.Time
	lockUntil time.Time
}

type rateLimiter struct {
	mu      sync.Mutex
	entries map[string]*rateEntry
	maxFail int
	window  time.Duration
	lockout time.Duration
}

func newRateLimiter() *rateLimiter {
	return &rateLimiter{
		entries: make(map[string]*rateEntry),
		maxFail: 5,
		window:  5 * time.Minute,
		lockout: 5 * time.Minute,
	}
}

func (rl *rateLimiter) isLocked(key string) bool {
	if rl == nil || key == "" {
		return false
	}
	rl.mu.Lock()
	defer rl.mu.Unlock()
	e, ok := rl.entries[key]
	if !ok {
		return false
	}
	now := time.Now()
	if now.Before(e.lockUntil) {
		return true
	}
	return false
}

func (rl *rateLimiter) recordFailure(key string) {
	if rl == nil || key == "" {
		return
	}
	rl.mu.Lock()
	defer rl.mu.Unlock()
	now := time.Now()
	// Bound map size against memory exhaustion from spoofed keys.
	if len(rl.entries) > 4096 {
		for k, v := range rl.entries {
			if now.After(v.lockUntil) && (len(v.fails) == 0 || now.Sub(v.fails[len(v.fails)-1]) > rl.window) {
				delete(rl.entries, k)
			}
		}
	}
	e := rl.entries[key]
	if e == nil {
		e = &rateEntry{}
		rl.entries[key] = e
	}
	cutoff := now.Add(-rl.window)
	kept := e.fails[:0]
	for _, t := range e.fails {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	kept = append(kept, now)
	e.fails = kept
	if len(e.fails) >= rl.maxFail {
		e.lockUntil = now.Add(rl.lockout)
		e.fails = nil
	}
}

func (rl *rateLimiter) reset(key string) {
	if rl == nil || key == "" {
		return
	}
	rl.mu.Lock()
	defer rl.mu.Unlock()
	delete(rl.entries, key)
}

// ---- Startup identity & setup token ----

func newRandomHex(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func newUUIDv4() string {
	b := make([]byte, 16)
	rand.Read(b)
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

func newVerifyCode() string {
	n, _ := rand.Int(rand.Reader, big.NewInt(1_000_000))
	s := fmt.Sprintf("%06d", n.Int64())
	return s[:3] + " " + s[3:]
}

func detectLanURL(listen string) string {
	port := "8080"
	if _, p, err := net.SplitHostPort(listen); err == nil && p != "" {
		port = p
	}
	// Prefer the address the OS routes outbound traffic from: the first private interface is
	// often a virtual switch (Hyper-V / WSL / Docker 172.x) that phones can't reach.
	// A UDP "dial" only picks a route; no packet is sent.
	if c, err := net.Dial("udp4", "192.0.2.1:9"); err == nil {
		ip := c.LocalAddr().(*net.UDPAddr).IP.To4()
		c.Close()
		if ip != nil && ip.IsPrivate() {
			return fmt.Sprintf("http://%s:%s", ip, port)
		}
	}
	ifaces, err := net.Interfaces()
	if err == nil {
		for _, iface := range ifaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
				continue
			}
			addrs, _ := iface.Addrs()
			for _, a := range addrs {
				ipNet, ok := a.(*net.IPNet)
				if !ok {
					continue
				}
				ip4 := ipNet.IP.To4()
				if ip4 == nil || !ip4.IsPrivate() {
					continue
				}
				return fmt.Sprintf("http://%s:%s", ip4.String(), port)
			}
		}
	}
	return "http://127.0.0.1:" + port
}

func (s *Server) initRemoteSecurity(ctx context.Context) {
	_ = s.getServerID(ctx)
	var users int
	_ = s.db.QueryRow(ctx, `SELECT count(*) FROM users`).Scan(&users)
	if s.cfg.SetupToken != "" {
		s.setupToken = s.cfg.SetupToken
	} else if users == 0 {
		s.setupToken = newRandomHex(12)
		log.Printf("first-run WAN setup token: %s (not needed on LAN/localhost)", s.setupToken)
	}
	_ = s.getConnectSettings(ctx)
}

func (s *Server) getServerID(ctx context.Context) string {
	if s.db == nil {
		return ""
	}
	s.metaMu.RLock()
	id := s.serverID
	s.metaMu.RUnlock()
	if id != "" {
		return id
	}
	var stored string
	err := s.db.QueryRow(ctx, `SELECT value FROM server_meta WHERE key='server_id'`).Scan(&stored)
	if errors.Is(err, pgx.ErrNoRows) {
		stored = newUUIDv4()
		_, _ = s.db.Exec(ctx, `INSERT INTO server_meta (key, value) VALUES ('server_id', $1) ON CONFLICT (key) DO NOTHING`, stored)
		_ = s.db.QueryRow(ctx, `SELECT value FROM server_meta WHERE key='server_id'`).Scan(&stored)
	}
	if stored != "" {
		s.metaMu.Lock()
		s.serverID = stored
		s.metaMu.Unlock()
	}
	return stored
}

func (s *Server) defaultConnectSettings(ctx context.Context) ConnectSettings {
	lan := s.cfg.LanURL
	if lan == "" {
		lan = detectLanURL(s.cfg.Listen)
	}
	mode := "standard"
	funnelURL := ""
	wanURL := s.cfg.PublicURL
	if strings.Contains(strings.ToLower(wanURL), ".ts.net") {
		mode = "funnel"
		funnelURL = wanURL
		wanURL = ""
	}
	return ConnectSettings{
		ServerID:        s.getServerID(ctx),
		Mode:            mode,
		FunnelURL:       funnelURL,
		FunnelScope:     "all",
		WanURL:          wanURL,
		LanURL:          lan,
		TrustProxy:      s.cfg.TrustProxy,
		RequireApproval: true,
		AdminLanOnly:    false,
	}
}

func (s *Server) getConnectSettings(ctx context.Context) ConnectSettings {
	if s.db == nil {
		return ConnectSettings{Mode: "standard", FunnelScope: "all", TrustProxy: s.cfg.TrustProxy, RequireApproval: true}
	}
	s.metaMu.RLock()
	cached := s.connectCfg
	s.metaMu.RUnlock()
	if cached != nil {
		out := *cached
		if out.ServerID == "" {
			out.ServerID = s.getServerID(ctx)
		}
		return out
	}
	cfg := s.defaultConnectSettings(ctx)
	rows, err := s.db.Query(ctx, `SELECT key, value FROM server_meta WHERE key LIKE 'connect_%'`)
	if err == nil {
		defer rows.Close()
		for rows.Next() {
			var k, v string
			if rows.Scan(&k, &v) != nil {
				continue
			}
			switch k {
			case "connect_mode":
				if v == "funnel" || v == "standard" {
					cfg.Mode = v
				}
			case "connect_funnel_url":
				cfg.FunnelURL = v
			case "connect_funnel_scope":
				if v == "all" || v == "share" {
					cfg.FunnelScope = v
				}
			case "connect_wan_url":
				cfg.WanURL = v
			case "connect_lan_url":
				if v != "" {
					cfg.LanURL = v
				}
			case "connect_trust_proxy":
				cfg.TrustProxy = v == "true" || v == "1"
			case "connect_require_approval":
				cfg.RequireApproval = v == "true" || v == "1"
			case "connect_admin_lan_only":
				cfg.AdminLanOnly = v == "true" || v == "1"
			}
		}
	}
	s.metaMu.Lock()
	c := cfg
	s.connectCfg = &c
	s.metaMu.Unlock()
	return cfg
}

func (s *Server) saveConnectSettings(ctx context.Context, cfg ConnectSettings) error {
	kv := map[string]string{
		"connect_mode":             cfg.Mode,
		"connect_funnel_url":       cfg.FunnelURL,
		"connect_funnel_scope":     cfg.FunnelScope,
		"connect_wan_url":          cfg.WanURL,
		"connect_lan_url":          cfg.LanURL,
		"connect_trust_proxy":      fmt.Sprintf("%t", cfg.TrustProxy),
		"connect_require_approval": fmt.Sprintf("%t", cfg.RequireApproval),
		"connect_admin_lan_only":   fmt.Sprintf("%t", cfg.AdminLanOnly),
	}
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	for k, v := range kv {
		if _, err := tx.Exec(ctx, `INSERT INTO server_meta (key, value) VALUES ($1,$2)
			ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value`, k, v); err != nil {
			return err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	cfg.ServerID = s.getServerID(ctx)
	s.metaMu.Lock()
	c := cfg
	s.connectCfg = &c
	s.metaMu.Unlock()
	return nil
}

func (s *Server) effectiveWanURL(ctx context.Context) string {
	cfg := s.getConnectSettings(ctx)
	if cfg.Mode == "funnel" {
		if cfg.FunnelScope == "share" {
			return ""
		}
		return cfg.FunnelURL
	}
	return cfg.WanURL
}

// shareBaseURL is the one place public /s/ links get their origin: the Funnel URL (also in
// share-only scope, which exists for exactly these links), else the standard WAN URL, else the
// LAN URL so links still work at home while no WAN is set up.
func (s *Server) shareBaseURL(ctx context.Context) string {
	cfg := s.getConnectSettings(ctx)
	if cfg.Mode == "funnel" && cfg.FunnelURL != "" {
		return cfg.FunnelURL
	}
	if cfg.Mode != "funnel" && cfg.WanURL != "" {
		return cfg.WanURL
	}
	return cfg.LanURL
}

// ---- Network / Proxy / Security helpers ----

func (s *Server) trustProxy(ctx context.Context) bool {
	if s.cfg.TrustProxy {
		return true
	}
	return s.getConnectSettings(ctx).TrustProxy
}

func proxyNetworks(raw string) []netip.Prefix {
	networks := make([]netip.Prefix, 0)
	for _, entry := range strings.Split(raw, ",") {
		entry = strings.TrimSpace(entry)
		if addr, err := netip.ParseAddr(entry); err == nil {
			addr = addr.Unmap()
			networks = append(networks, netip.PrefixFrom(addr, addr.BitLen()))
		} else if prefix, err := netip.ParsePrefix(entry); err == nil {
			networks = append(networks, prefix.Masked())
		} else {
			log.Printf("ignoring invalid NEKO_TRUSTED_PROXIES entry %q", entry)
		}
	}
	return networks
}

func peerIP(r *http.Request) string {
	peer := strings.TrimSpace(r.RemoteAddr)
	if host, _, err := net.SplitHostPort(peer); err == nil {
		return host
	}
	return peer
}

func (s *Server) trustedProxyPeer(r *http.Request) bool {
	addr, err := netip.ParseAddr(peerIP(r))
	if err != nil {
		return false
	}
	addr = addr.Unmap()
	if s.cfg.TrustedProxies == nil { // in-process defaults
		return addr.IsLoopback()
	}
	for _, network := range s.cfg.TrustedProxies {
		if network.Contains(addr) {
			return true
		}
	}
	return false
}

func (s *Server) forwardedByTrustedProxy(r *http.Request) bool {
	return s.trustedProxyPeer(r) && s.trustProxy(r.Context())
}

func (s *Server) funnelRequest(r *http.Request) bool {
	return r.Header.Get("Tailscale-Funnel-Request") != "" && s.trustedProxyPeer(r)
}

func (s *Server) isHTTPS(r *http.Request) bool {
	if r.TLS != nil {
		return true
	}
	if s.forwardedByTrustedProxy(r) && strings.EqualFold(strings.TrimSpace(r.Header.Get("X-Forwarded-Proto")), "https") {
		return true
	}
	return false
}

func (s *Server) clientIP(r *http.Request) string {
	if s.forwardedByTrustedProxy(r) {
		// Rightmost entry is the one our proxy appended; anything left of it is client-supplied and spoofable.
		if xff := r.Header.Values("X-Forwarded-For"); len(xff) > 0 {
			parts := strings.Split(xff[len(xff)-1], ",")
			if addr, err := netip.ParseAddr(strings.TrimSpace(parts[len(parts)-1])); err == nil {
				return addr.Unmap().String()
			}
		}
	}
	return peerIP(r)
}

func isPrivateIPStr(ipStr string) bool {
	addr, err := netip.ParseAddr(strings.Trim(ipStr, "[]"))
	if err != nil {
		return false
	}
	addr = addr.Unmap()
	if addr.IsLoopback() || addr.IsPrivate() || addr.IsLinkLocalUnicast() {
		return true
	}
	// Tailscale CGNAT 100.64.0.0/10
	if addr.Is4() {
		b := addr.As4()
		if b[0] == 100 && b[1] >= 64 && b[1] <= 127 {
			return true
		}
	}
	return false
}

func (s *Server) isPrivateRequest(r *http.Request) bool {
	if s.funnelRequest(r) {
		return false
	}
	// A proxied request we don't trust may come from anywhere; the private hop address proves nothing.
	if !s.forwardedByTrustedProxy(r) && (r.Header.Get("X-Forwarded-For") != "" || r.Header.Get("Forwarded") != "") {
		return false
	}
	return isPrivateIPStr(s.clientIP(r))
}

func (s *Server) requestVia(r *http.Request) string {
	if s.isPrivateRequest(r) {
		return "lan"
	}
	return "wan"
}

func (s *Server) setupNeedsToken(r *http.Request) bool {
	if s.cfg.SetupToken != "" {
		return true
	}
	if s.setupToken == "" {
		return false
	}
	return !s.isPrivateRequest(r)
}

func (s *Server) adminBlockedForRequest(r *http.Request) bool {
	cfg := s.getConnectSettings(r.Context())
	return cfg.AdminLanOnly && !s.isPrivateRequest(r)
}

func (s *Server) isFunnelShareOnlyBlocked(r *http.Request) bool {
	if !s.funnelRequest(r) {
		return false
	}
	cfg := s.getConnectSettings(r.Context())
	if cfg.Mode != "funnel" || cfg.FunnelScope != "share" {
		return false
	}
	p := r.URL.Path
	if p == "/api/health" || strings.HasPrefix(p, "/s/") || strings.HasPrefix(p, "/api/s/") ||
		strings.HasPrefix(p, "/vendor/") || strings.HasPrefix(p, "/fonts/") ||
		p == "/share.html" || p == "/style.css" || p == "/preview.js" || p == "/preview-parsers.js" || p == "/preview.css" {
		return false
	}
	return true
}

func (s *Server) securityMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("X-Frame-Options", "SAMEORIGIN")
		if s.isHTTPS(r) {
			w.Header().Set("Strict-Transport-Security", "max-age=31536000; includeSubDomains")
		}
		if s.isFunnelShareOnlyBlocked(r) {
			writeJSON(w, 403, map[string]string{"error": "外網目前僅開放公開分享連結"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

// routeProof lets a client confirm a LAN address is really its server before sending the token there
// (serverId alone is public). key = first 16 hex of sha256(token); proof = HMAC-SHA256(sha256hex(token), nonce).
// The 64-bit key prefix leaves the other 192 bits of the HMAC key unknown to whoever answers the probe.
func (s *Server) routeProof(ctx context.Context, key, nonce string) string {
	if s.db == nil || len(key) != 16 || len(nonce) < 16 || len(nonce) > 128 {
		return ""
	}
	var th string
	if s.db.QueryRow(ctx, `SELECT token_hash FROM sessions WHERE left(token_hash, 16) = $1 AND expires_at > now() LIMIT 1`, key).Scan(&th) != nil {
		return ""
	}
	m := hmac.New(sha256.New, []byte(th))
	m.Write([]byte(nonce))
	return hex.EncodeToString(m.Sum(nil))
}

// ---- Device label & session creation ----

func inferDeviceFromUA(ua string) (name, platform string) {
	low := strings.ToLower(ua)
	switch {
	case strings.Contains(low, "nekocloud-android"):
		return "Android 裝置", "android"
	case strings.Contains(low, "nekocloud-apple"):
		return "Apple 裝置", "ios"
	case strings.Contains(low, "nekocloud-windows"):
		return "Windows 電腦", "windows"
	case strings.Contains(low, "iphone"):
		return "iPhone · 瀏覽器", "web"
	case strings.Contains(low, "ipad"):
		return "iPad · 瀏覽器", "web"
	case strings.Contains(low, "android"):
		return "Android · 瀏覽器", "web"
	case strings.Contains(low, "mac os x") || strings.Contains(low, "macintosh"):
		return "Mac · 瀏覽器", "web"
	case strings.Contains(low, "windows"):
		return "Windows · 瀏覽器", "web"
	case strings.Contains(low, "linux"):
		return "Linux · 瀏覽器", "web"
	default:
		return "未知裝置", "web"
	}
}

func sanitizeDeviceLabel(name, platform, ua string) (string, string) {
	dn, pl := inferDeviceFromUA(ua)
	name = strings.TrimSpace(name)
	platform = strings.ToLower(strings.TrimSpace(platform))
	if name != "" {
		r := []rune(name)
		if len(r) > 80 {
			name = string(r[:80])
		}
		dn = name
	}
	if platform != "" {
		switch platform {
		case "web", "android", "ios", "macos", "windows", "linux":
			pl = platform
		}
	}
	return dn, pl
}

func (s *Server) createSession(ctx context.Context, userID, deviceName, platform string, r *http.Request) (string, time.Time, error) {
	tok := newRandomHex(32)
	exp := time.Now().Add(30 * 24 * time.Hour)
	dn, pl := sanitizeDeviceLabel(deviceName, platform, r.UserAgent())
	ip := s.clientIP(r)
	via := s.requestVia(r)
	if _, err := s.db.Exec(ctx, `
		INSERT INTO sessions (token_hash, user_id, device_name, platform, last_ip, via, expires_at, last_seen_at)
		VALUES ($1,$2,$3,$4,$5,$6,$7,now())`,
		hashToken(tok), userID, dn, pl, ip, via, exp); err != nil {
		return "", time.Time{}, err
	}
	_, _ = s.db.Exec(ctx, `DELETE FROM sessions WHERE expires_at < now() OR last_seen_at < now() - interval '30 days'`)
	return tok, exp, nil
}

// ---- Session management endpoints ----

func (s *Server) querySessions(ctx context.Context, userFilter, currentSID string) ([]SessionInfo, error) {
	q := `SELECT s.id::text, s.user_id::text, u.username, s.device_name, s.platform, s.last_ip, s.via,
	             s.created_at, s.last_seen_at, s.expires_at
	      FROM sessions s JOIN users u ON u.id = s.user_id
	      WHERE s.expires_at > now() AND s.last_seen_at > now() - interval '30 days'`
	var args []any
	if userFilter != "" {
		q += ` AND s.user_id::text = $1`
		args = append(args, userFilter)
	}
	q += ` ORDER BY (s.id::text = $` + fmt.Sprintf("%d", len(args)+1) + `) DESC, s.last_seen_at DESC`
	args = append(args, currentSID)

	rows, err := s.db.Query(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []SessionInfo{}
	for rows.Next() {
		var si SessionInfo
		if err := rows.Scan(&si.ID, &si.UserID, &si.Username, &si.DeviceName, &si.Platform, &si.LastIP, &si.Via,
			&si.CreatedAt, &si.LastSeenAt, &si.ExpiresAt); err != nil {
			return nil, err
		}
		if si.DeviceName == "" {
			si.DeviceName = "已登入裝置"
		}
		si.Current = si.ID == currentSID
		out = append(out, si)
	}
	return out, rows.Err()
}

func (s *Server) listOwnSessions(w http.ResponseWriter, r *http.Request) error {
	list, err := s.querySessions(r.Context(), userOf(r).ID, sessionIDOf(r))
	if err != nil {
		return err
	}
	writeJSON(w, 200, list)
	return nil
}

func (s *Server) deleteOwnSession(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	tag, err := s.db.Exec(r.Context(), `DELETE FROM sessions WHERE id::text=$1 AND user_id::text=$2`, id, userOf(r).ID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個裝置的工作階段")
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) listAdminSessions(w http.ResponseWriter, r *http.Request) error {
	list, err := s.querySessions(r.Context(), "", sessionIDOf(r))
	if err != nil {
		return err
	}
	writeJSON(w, 200, list)
	return nil
}

func (s *Server) deleteAdminSession(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	tag, err := s.db.Exec(r.Context(), `DELETE FROM sessions WHERE id::text=$1`, id)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個裝置的工作階段")
	}
	w.WriteHeader(204)
	return nil
}

// ---- Admin connect settings & probe ----

func validateOptionalHTTPSURL(raw string, label string) (string, error) {
	v := strings.TrimRight(strings.TrimSpace(raw), "/")
	if v == "" {
		return "", nil
	}
	u, err := url.Parse(v)
	if err != nil || u.Host == "" {
		return "", errBad(label + "格式錯誤")
	}
	if u.Scheme != "https" {
		return "", errBad(label + "請以 https:// 開頭，避免憑證與相片明文外洩")
	}
	return v, nil
}

func validateLanURL(raw string) (string, error) {
	v := strings.TrimRight(strings.TrimSpace(raw), "/")
	if v == "" {
		return "", nil
	}
	u, err := url.Parse(v)
	if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return "", errBad("區網直連位址需以 http:// 或 https:// 開頭")
	}
	return v, nil
}

func (s *Server) getAdminConnect(w http.ResponseWriter, r *http.Request) error {
	cfg := s.getConnectSettings(r.Context())
	writeJSON(w, 200, cfg)
	return nil
}

func (s *Server) putAdminConnect(w http.ResponseWriter, r *http.Request) error {
	cur := s.getConnectSettings(r.Context())
	var in struct {
		Mode            *string `json:"mode"`
		FunnelURL       *string `json:"funnelUrl"`
		FunnelScope     *string `json:"funnelScope"`
		WanURL          *string `json:"wanUrl"`
		LanURL          *string `json:"lanUrl"`
		TrustProxy      *bool   `json:"trustProxy"`
		RequireApproval *bool   `json:"requireApproval"`
		AdminLanOnly    *bool   `json:"adminLanOnly"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.Mode != nil {
		if *in.Mode != "funnel" && *in.Mode != "standard" {
			return errBad("連線方式只支援 funnel 或 standard")
		}
		cur.Mode = *in.Mode
	}
	if in.FunnelScope != nil {
		if *in.FunnelScope != "all" && *in.FunnelScope != "share" {
			return errBad("外網開放範圍只支援 all 或 share")
		}
		cur.FunnelScope = *in.FunnelScope
	}
	if in.FunnelURL != nil {
		v, err := validateOptionalHTTPSURL(*in.FunnelURL, "Tailscale Funnel 網址")
		if err != nil {
			return err
		}
		cur.FunnelURL = v
	}
	if in.WanURL != nil {
		v, err := validateOptionalHTTPSURL(*in.WanURL, "外網公開網址")
		if err != nil {
			return err
		}
		cur.WanURL = v
	}
	if in.LanURL != nil {
		v, err := validateLanURL(*in.LanURL)
		if err != nil {
			return err
		}
		if v == "" {
			v = detectLanURL(s.cfg.Listen)
		}
		cur.LanURL = v
	}
	if in.TrustProxy != nil {
		cur.TrustProxy = *in.TrustProxy
	}
	if in.RequireApproval != nil {
		cur.RequireApproval = *in.RequireApproval
	}
	if in.AdminLanOnly != nil {
		cur.AdminLanOnly = *in.AdminLanOnly
	}
	if err := s.saveConnectSettings(r.Context(), cur); err != nil {
		return err
	}
	writeJSON(w, 200, cur)
	return nil
}

func (s *Server) probeAdminConnect(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		URL string `json:"url"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	target := strings.TrimRight(strings.TrimSpace(in.URL), "/")
	if target == "" {
		cfg := s.getConnectSettings(r.Context())
		target = s.effectiveWanURL(r.Context())
		if target == "" {
			target = cfg.LanURL
		}
	}
	u, err := url.Parse(target)
	if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return errBad("檢測網址格式錯誤")
	}
	if !isPrivateIPStr(u.Hostname()) && !strings.HasSuffix(strings.ToLower(u.Hostname()), ".local") && u.Hostname() != "localhost" && u.Scheme != "https" {
		return errBad("外網公開網址必須使用 https://")
	}
	httpClient := &http.Client{Timeout: 3 * time.Second}
	t0 := time.Now()
	req, err := http.NewRequestWithContext(r.Context(), "GET", target+"/api/health", nil)
	if err != nil {
		return errBad("無法建立檢測請求")
	}
	resp, err := httpClient.Do(req)
	latency := time.Since(t0).Milliseconds()
	if err != nil {
		writeJSON(w, 200, map[string]any{
			"ok":        false,
			"url":       target,
			"latencyMs": latency,
			"error":     fmt.Sprintf("連不上 %s：%v", target, err),
		})
		return nil
	}
	defer resp.Body.Close()
	var health struct {
		Status   string `json:"status"`
		Version  string `json:"version"`
		ServerID string `json:"serverId"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&health)
	wantID := s.getServerID(r.Context())
	matched := resp.StatusCode == 200 && health.Status == "ok" && (health.ServerID == "" || health.ServerID == wantID)
	msg := ""
	if !matched {
		if resp.StatusCode != 200 {
			msg = fmt.Sprintf("伺服器回應 HTTP %d", resp.StatusCode)
		} else if health.ServerID != "" && health.ServerID != wantID {
			msg = "連線到的不是這台 Neko Cloud 伺服器（serverId 不符）"
		} else {
			msg = "健康檢查回應格式不符"
		}
	}
	writeJSON(w, 200, map[string]any{
		"ok":        matched,
		"url":       target,
		"https":     u.Scheme == "https",
		"latencyMs": latency,
		"serverId":  health.ServerID,
		"error":     msg,
	})
	return nil
}

// ---- QR Code Pairing API ----

func buildPairURI(wan, lan, code string) string {
	q := url.Values{}
	if wan != "" {
		q.Set("w", wan)
	}
	if lan != "" {
		q.Set("l", lan)
	}
	q.Set("c", code)
	return "nekocloud://pair?" + q.Encode()
}

func (s *Server) createPair(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		UserID          string `json:"userId"`
		RequireApproval *bool  `json:"requireApproval"`
	}
	// Empty body is valid.
	if r.Body != nil && r.ContentLength != 0 {
		if err := decode(r, &in); err != nil {
			return err
		}
	}
	me := userOf(r)
	targetUserID := me.ID
	if in.UserID != "" && in.UserID != me.ID {
		if !me.IsAdmin {
			return httpError{403, "只有管理員可以替其他使用者建立配對碼"}
		}
		var exists string
		if err := s.db.QueryRow(r.Context(), `SELECT id::text FROM users WHERE id::text=$1`, in.UserID).Scan(&exists); err != nil {
			return errNotFound("找不到這個使用者")
		}
		targetUserID = exists
	}

	cfg := s.getConnectSettings(r.Context())
	reqApproval := cfg.RequireApproval
	if in.RequireApproval != nil {
		reqApproval = *in.RequireApproval
	}

	// Clean expired codes opportunistically.
	_, _ = s.db.Exec(r.Context(), `DELETE FROM pairing_codes WHERE expires_at < now()`)

	code := newRandomHex(32)
	exp := time.Now().Add(3 * time.Minute)
	var id string
	if err := s.db.QueryRow(r.Context(), `
		INSERT INTO pairing_codes (code_hash, user_id, created_by, require_approval, expires_at)
		VALUES ($1, $2::uuid, $3::uuid, $4, $5) RETURNING id::text`,
		hashToken(code), targetUserID, me.ID, reqApproval, exp).Scan(&id); err != nil {
		return err
	}

	wan := s.effectiveWanURL(r.Context())
	lan := cfg.LanURL
	if wan == "" && lan == "" {
		scheme := "http"
		if s.isHTTPS(r) {
			scheme = "https"
		}
		if r.Host != "" {
			lan = scheme + "://" + r.Host
		}
	}

	writeJSON(w, 201, map[string]any{
		"id":              id,
		"code":            code,
		"uri":             buildPairURI(wan, lan, code),
		"expiresAt":       exp,
		"wanServer":       wan,
		"lanServer":       lan,
		"requireApproval": reqApproval,
	})
	return nil
}

func (s *Server) claimPair(w http.ResponseWriter, r *http.Request) error {
	ip := s.clientIP(r)
	if s.limiter != nil && s.limiter.isLocked("pair:ip:"+ip) {
		return httpError{429, "嘗試次數過多，請稍後再試"}
	}
	var in struct {
		Code       string `json:"code"`
		DeviceName string `json:"deviceName"`
		Platform   string `json:"platform"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	code := strings.TrimSpace(in.Code)
	if len(code) < 16 {
		if s.limiter != nil {
			s.limiter.recordFailure("pair:ip:" + ip)
		}
		return httpError{400, "配對碼無效或已過期"}
	}

	dn, pl := sanitizeDeviceLabel(in.DeviceName, in.Platform, r.UserAgent())
	via := s.requestVia(r)
	verify := newVerifyCode()
	pollTok := newRandomHex(32)

	var (
		id          string
		userID      string
		reqApproval bool
		exp         time.Time
	)
	// Atomic transition: only an 'open', non-expired code can be claimed once.
	err := s.db.QueryRow(r.Context(), `
		UPDATE pairing_codes
		SET status = CASE WHEN require_approval THEN 'pending' ELSE 'approved' END,
		    verify_code = CASE WHEN require_approval THEN $2 ELSE '' END,
		    poll_hash = CASE WHEN require_approval THEN $3 ELSE NULL END,
		    device_name = $4,
		    platform = $5,
		    claim_ip = $6,
		    claim_via = $7
		WHERE code_hash = $1 AND status = 'open' AND expires_at > now()
		RETURNING id::text, user_id::text, require_approval, expires_at`,
		hashToken(code), verify, hashToken(pollTok), dn, pl, ip, via).Scan(&id, &userID, &reqApproval, &exp)
	if errors.Is(err, pgx.ErrNoRows) {
		if s.limiter != nil {
			s.limiter.recordFailure("pair:ip:" + ip)
		}
		return httpError{404, "配對碼無效、已使用或已過期"}
	} else if err != nil {
		return err
	}

	cfg := s.getConnectSettings(r.Context())
	wan := s.effectiveWanURL(r.Context())
	if reqApproval {
		writeJSON(w, 200, map[string]any{
			"status":     "pending",
			"id":         id,
			"verifyCode": verify,
			"pollToken":  pollTok,
			"expiresAt":  exp,
			"serverId":   cfg.ServerID,
			"wanServer":  wan,
			"lanServer":  cfg.LanURL,
		})
		return nil
	}

	// Immediate approval: burn row and issue session right away.
	_, _ = s.db.Exec(r.Context(), `DELETE FROM pairing_codes WHERE id::text=$1`, id)
	var u User
	if err := s.db.QueryRow(r.Context(), `SELECT id, username, is_admin FROM users WHERE id::text=$1`, userID).
		Scan(&u.ID, &u.Username, &u.IsAdmin); err != nil {
		return err
	}
	tok, sessExp, err := s.createSession(r.Context(), u.ID, dn, pl, r)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{
		"status":    "approved",
		"id":        id,
		"token":     tok,
		"expiresAt": sessExp,
		"user":      u,
		"serverId":  cfg.ServerID,
		"wanServer": wan,
		"lanServer": cfg.LanURL,
	})
	return nil
}

func (s *Server) getPairStatus(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	me := userOf(r)
	var (
		createdBy  string
		status     string
		username   string
		deviceName string
		platform   string
		ip         string
		via        string
		verifyCode string
		exp        time.Time
	)
	err := s.db.QueryRow(r.Context(), `
		SELECT p.created_by::text, p.status, u.username, p.device_name, p.platform, p.claim_ip, p.claim_via, p.verify_code, p.expires_at
		FROM pairing_codes p JOIN users u ON u.id = p.user_id
		WHERE p.id::text = $1`, id).Scan(&createdBy, &status, &username, &deviceName, &platform, &ip, &via, &verifyCode, &exp)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("找不到這個配對請求")
	} else if err != nil {
		return err
	}
	if !me.IsAdmin && createdBy != me.ID {
		return httpError{403, "沒有權限查看這個配對請求"}
	}
	if time.Now().After(exp) && (status == "open" || status == "pending") {
		status = "expired"
	}
	writeJSON(w, 200, map[string]any{
		"id":         id,
		"status":     status,
		"username":   username,
		"deviceName": deviceName,
		"platform":   platform,
		"ip":         ip,
		"via":        via,
		"verifyCode": verifyCode,
		"expiresAt":  exp,
	})
	return nil
}

// listPendingPairs lists devices that scanned a code and wait for an admin's approval, so any admin screen can show them.
func (s *Server) listPendingPairs(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `
		SELECT p.id::text, u.username, p.device_name, p.platform, p.verify_code, p.expires_at
		FROM pairing_codes p JOIN users u ON u.id = p.user_id
		WHERE p.status = 'pending' AND p.expires_at > now() ORDER BY p.expires_at`)
	if err != nil {
		return err
	}
	defer rows.Close()
	out := []map[string]any{}
	for rows.Next() {
		var id, username, device, platform, code string
		var exp time.Time
		if err := rows.Scan(&id, &username, &device, &platform, &code, &exp); err != nil {
			return err
		}
		out = append(out, map[string]any{"id": id, "status": "pending", "username": username, "deviceName": device,
			"platform": platform, "verifyCode": code, "expiresAt": exp})
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

func (s *Server) approvePair(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	me := userOf(r)
	var (
		userID     string
		createdBy  string
		deviceName string
		platform   string
		claimIP    string
		claimVia   string
	)
	err := s.db.QueryRow(r.Context(), `
		SELECT user_id::text, created_by::text, device_name, platform, claim_ip, claim_via
		FROM pairing_codes
		WHERE id::text=$1 AND status='pending' AND expires_at > now()`, id).
		Scan(&userID, &createdBy, &deviceName, &platform, &claimIP, &claimVia)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("找不到待核准的配對請求，或已經過期")
	} else if err != nil {
		return err
	}
	if !me.IsAdmin && createdBy != me.ID {
		return httpError{403, "沒有權限核准這個配對請求"}
	}

	tok := newRandomHex(32)
	exp := time.Now().Add(30 * 24 * time.Hour)
	var sid string
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	if err := tx.QueryRow(r.Context(), `
		INSERT INTO sessions (token_hash, user_id, device_name, platform, last_ip, via, expires_at, last_seen_at)
		VALUES ($1, $2::uuid, $3, $4, $5, $6, $7, now()) RETURNING id::text`,
		hashToken(tok), userID, deviceName, platform, claimIP, claimVia, exp).Scan(&sid); err != nil {
		return err
	}
	tag, err := tx.Exec(r.Context(), `
		UPDATE pairing_codes SET status='approved', issued_token=$2
		WHERE id::text=$1 AND status='pending' AND expires_at > now()`, id, tok)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return httpError{409, "這個配對請求已被處理"}
	}
	if err := tx.Commit(r.Context()); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"status": "approved", "sessionId": sid})
	return nil
}

func (s *Server) rejectPair(w http.ResponseWriter, r *http.Request) error {
	id := r.PathValue("id")
	me := userOf(r)
	var createdBy string
	err := s.db.QueryRow(r.Context(), `SELECT created_by::text FROM pairing_codes WHERE id::text=$1`, id).Scan(&createdBy)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("找不到這個配對請求")
	} else if err != nil {
		return err
	}
	if !me.IsAdmin && createdBy != me.ID {
		return httpError{403, "沒有權限拒絕這個配對請求"}
	}
	_, err = s.db.Exec(r.Context(), `UPDATE pairing_codes SET status='rejected', issued_token=NULL WHERE id::text=$1`, id)
	if err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) pollPair(w http.ResponseWriter, r *http.Request) error {
	ip := s.clientIP(r)
	if s.limiter != nil && s.limiter.isLocked("pair:ip:"+ip) {
		return httpError{429, "嘗試次數過多，請稍後再試"}
	}
	var in struct {
		ID        string `json:"id"`
		PollToken string `json:"pollToken"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.ID == "" || len(in.PollToken) < 16 {
		return errBad("缺少配對憑證")
	}

	var (
		status      string
		userID      string
		issuedToken *string
		exp         time.Time
	)
	err := s.db.QueryRow(r.Context(), `
		SELECT status, user_id::text, issued_token, expires_at
		FROM pairing_codes
		WHERE id::text=$1 AND poll_hash=$2`, in.ID, hashToken(in.PollToken)).
		Scan(&status, &userID, &issuedToken, &exp)
	if errors.Is(err, pgx.ErrNoRows) {
		if s.limiter != nil {
			s.limiter.recordFailure("pair:ip:" + ip)
		}
		return errNotFound("配對請求不存在或已失效")
	} else if err != nil {
		return err
	}
	if time.Now().After(exp) {
		_, _ = s.db.Exec(r.Context(), `DELETE FROM pairing_codes WHERE id::text=$1`, in.ID)
		writeJSON(w, 200, map[string]any{"status": "expired"})
		return nil
	}
	switch status {
	case "pending":
		writeJSON(w, 200, map[string]any{"status": "pending", "expiresAt": exp})
		return nil
	case "rejected":
		_, _ = s.db.Exec(r.Context(), `DELETE FROM pairing_codes WHERE id::text=$1`, in.ID)
		writeJSON(w, 200, map[string]any{"status": "rejected"})
		return nil
	case "approved":
		// Atomically retrieve and burn the issued_token so it can only ever be picked up once.
		var tok string
		err := s.db.QueryRow(r.Context(), `
			DELETE FROM pairing_codes WHERE id::text=$1 AND status='approved' AND issued_token IS NOT NULL
			RETURNING issued_token`, in.ID).Scan(&tok)
		if errors.Is(err, pgx.ErrNoRows) {
			return errNotFound("配對憑證已被領取")
		} else if err != nil {
			return err
		}
		var u User
		if err := s.db.QueryRow(r.Context(), `SELECT id, username, is_admin FROM users WHERE id::text=$1`, userID).
			Scan(&u.ID, &u.Username, &u.IsAdmin); err != nil {
			return err
		}
		cfg := s.getConnectSettings(r.Context())
		writeJSON(w, 200, map[string]any{
			"status":    "approved",
			"id":        in.ID,
			"token":     tok,
			"user":      u,
			"serverId":  cfg.ServerID,
			"wanServer": s.effectiveWanURL(r.Context()),
			"lanServer": cfg.LanURL,
		})
		return nil
	default:
		writeJSON(w, 200, map[string]any{"status": status})
		return nil
	}
}
