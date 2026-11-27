package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

func TestDetectLanURLUsesOutboundRoute(t *testing.T) {
	got := detectLanURL("0.0.0.0:8099")
	if !strings.HasPrefix(got, "http://") || !strings.HasSuffix(got, ":8099") {
		t.Fatalf("detectLanURL = %q", got)
	}
	// On a machine with a default route, the pick must be that route's source address,
	// not whichever private NIC (e.g. a Hyper-V 172.x switch) is enumerated first.
	if c, err := net.Dial("udp4", "192.0.2.1:9"); err == nil {
		ip := c.LocalAddr().(*net.UDPAddr).IP.To4()
		c.Close()
		if ip != nil && ip.IsPrivate() && got != "http://"+ip.String()+":8099" {
			t.Fatalf("detectLanURL = %q, want outbound %s", got, ip)
		}
	}
	t.Log(got)
}

func TestPrivateIPAndRateLimiter(t *testing.T) {
	for ip, want := range map[string]bool{
		"127.0.0.1":    true,
		"::1":          true,
		"192.168.1.24": true,
		"10.0.0.5":     true,
		"172.20.1.5":   true,
		"100.88.10.2":  true, // Tailscale CGNAT
		"8.8.8.8":      false,
		"220.135.48.9": false,
		"172.32.0.1":   false,
	} {
		if got := isPrivateIPStr(ip); got != want {
			t.Errorf("isPrivateIPStr(%q) = %v, want %v", ip, got, want)
		}
	}

	trusted, untrusted := &Server{cfg: Config{TrustProxy: true}}, &Server{}
	for _, tc := range []struct {
		s    *Server
		xff  string
		want bool
	}{
		{trusted, "", true},                            // direct LAN (httptest RemoteAddr is loopback)
		{trusted, "192.168.1.5", true},                 // proxied LAN client
		{trusted, "192.168.1.5, 220.135.48.91", false}, // spoofed left entry, real WAN hop appended by proxy
		{untrusted, "192.168.1.5", false},              // proxy headers without trust: can't tell, assume WAN
		{untrusted, "", true},
	} {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = "127.0.0.1:5000"
		if tc.xff != "" {
			r.Header.Set("X-Forwarded-For", tc.xff)
		}
		if got := tc.s.isPrivateRequest(r); got != tc.want {
			t.Errorf("trust=%v xff=%q: private=%v, want %v", tc.s.cfg.TrustProxy, tc.xff, got, tc.want)
		}
	}

	rl := newRateLimiter()
	for i := range 4 {
		rl.recordFailure("k")
		if rl.isLocked("k") {
			t.Fatalf("locked too early at attempt %d", i+1)
		}
	}
	rl.recordFailure("k")
	if !rl.isLocked("k") {
		t.Fatal("expected lockout after 5 failures")
	}
	rl.reset("k")
	if rl.isLocked("k") {
		t.Fatal("expected unlock after reset")
	}
}

func TestTrustedProxyPeers(t *testing.T) {
	s := &Server{cfg: Config{TrustedProxies: proxyNetworks("172.29.197.3,2001:db8:1234::/64")}}
	for peer, want := range map[string]bool{
		"172.29.197.3:8888":       true,
		"172.29.197.4:8888":       false,
		"127.0.0.1:8888":          false,
		"[2001:db8:1234::5]:8888": true,
	} {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = peer
		if got := s.trustedProxyPeer(r); got != want {
			t.Errorf("trusted peer %s = %t, want %t", peer, got, want)
		}
	}
}

func TestRemoteAccessAndPairingEndToEnd(t *testing.T) {
	dsn := os.Getenv("NEKO_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set NEKO_TEST_DATABASE_URL to run")
	}
	ctx := context.Background()
	cfg := loadConfig()
	cfg.DatabaseURL, cfg.DataDir = dsn, t.TempDir()
	cfg.SetupToken = "secret-boot-token"
	s, err := openServer(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer s.db.Close()
	if _, err := s.db.Exec(ctx, `DROP SCHEMA public CASCADE; CREATE SCHEMA public;`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(ctx, schemaSQL); err != nil {
		t.Fatal(err)
	}
	s.metaMu.Lock()
	s.serverID = ""
	s.connectCfg = nil
	s.metaMu.Unlock()
	s.initRemoteSecurity(ctx)

	ts := httptest.NewServer(s.routes())
	defer ts.Close()
	c := &client{t: t, base: ts.URL}

	// 1. Health includes persistent serverId & security headers.
	resp, err := http.Get(ts.URL + "/api/health")
	if err != nil {
		t.Fatal(err)
	}
	if resp.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("missing security header: %v", resp.Header)
	}
	var health map[string]string
	json.NewDecoder(resp.Body).Decode(&health)
	resp.Body.Close()
	if health["serverId"] == "" {
		t.Fatal("expected non-empty serverId in /api/health")
	}

	// 2. Setup token enforcement when configured.
	if st := c.do("GET", "/api/setup", nil, 200); st["requiresToken"] != true {
		t.Fatalf("expected requiresToken=true, got %v", st)
	}
	c.do("POST", "/api/setup", map[string]string{"username": "admin", "password": "correct horse"}, 403)
	setupRes := c.do("POST", "/api/setup", map[string]string{
		"username": "admin", "password": "correct horse", "setupToken": "secret-boot-token",
		"deviceName": "MacBook Pro · Safari", "platform": "web",
	}, 200)
	c.token = setupRes["token"].(string)
	if setupRes["serverId"] != health["serverId"] {
		t.Fatalf("login serverId %v != health %v", setupRes["serverId"], health["serverId"])
	}

	// LAN route proof: only a server holding this session can answer the nonce.
	th := hashToken(c.token)
	nonce := "0123456789abcdef0123"
	mac := hmac.New(sha256.New, []byte(th))
	mac.Write([]byte(nonce))
	if got := c.do("GET", "/api/health?key="+th[:16]+"&nonce="+nonce, nil, 200)["proof"]; got != hex.EncodeToString(mac.Sum(nil)) {
		t.Fatalf("route proof = %v", got)
	}
	if got := c.do("GET", "/api/health?key=0000000000000000&nonce="+nonce, nil, 200)["proof"]; got != nil {
		t.Fatalf("unknown key must not get a proof, got %v", got)
	}

	// 3. Create family user mom.
	mom := c.do("POST", "/api/admin/users", map[string]any{"username": "mom", "password": "family pass"}, 201)
	momID := mom["id"].(string)

	// 4. Admin connect settings validation & persistence.
	c.do("PUT", "/api/admin/connect", map[string]any{"wanUrl": "http://insecure.example.com"}, 400)
	updated := c.do("PUT", "/api/admin/connect", map[string]any{
		"mode":            "standard",
		"wanUrl":          "https://my-neko.duckdns.org",
		"lanUrl":          ts.URL,
		"trustProxy":      true,
		"requireApproval": true,
		"adminLanOnly":    true,
	}, 200)
	if updated["wanUrl"] != "https://my-neko.duckdns.org" || updated["adminLanOnly"] != true {
		t.Fatalf("unexpected connect settings: %v", updated)
	}
	// Proven clients learn the current WAN (how paired devices follow a renamed Funnel / new domain); others don't.
	if got := c.do("GET", "/api/health?key="+th[:16]+"&nonce="+nonce, nil, 200)["wan"]; got != "https://my-neko.duckdns.org" {
		t.Fatalf("proven health wan = %v", got)
	}
	if got := c.do("GET", "/api/health", nil, 200)["wan"]; got != nil {
		t.Fatalf("unproven health must not reveal wan, got %v", got)
	}

	// 5. Probe self LAN URL succeeds & matches serverId.
	probe := c.do("POST", "/api/admin/connect/probe", map[string]string{"url": ts.URL}, 200)
	if probe["ok"] != true {
		t.Fatalf("expected probe ok=true, got %v", probe)
	}

	// 6. Trusted proxy: X-Forwarded-Proto=https sets Secure cookie, and external X-Forwarded-For is blocked on /api/admin/* when adminLanOnly=true.
	req, _ := http.NewRequest("GET", ts.URL+"/api/me", nil)
	req.Header.Set("Authorization", "Bearer "+c.token)
	req.Header.Set("X-Forwarded-Proto", "https")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if !strings.Contains(res.Header.Get("Set-Cookie"), "Secure") {
		t.Fatalf("expected Secure cookie behind trusted proxy, got %q", res.Header.Get("Set-Cookie"))
	}

	wanAdminReq, _ := http.NewRequest("GET", ts.URL+"/api/admin/connect", nil)
	wanAdminReq.Header.Set("Authorization", "Bearer "+c.token)
	wanAdminReq.Header.Set("X-Forwarded-For", "220.135.48.91")
	wanAdminRes, err := http.DefaultClient.Do(wanAdminReq)
	if err != nil {
		t.Fatal(err)
	}
	wanAdminRes.Body.Close()
	if wanAdminRes.StatusCode != 403 {
		t.Fatalf("expected 403 for WAN admin access when adminLanOnly=true, got %d", wanAdminRes.StatusCode)
	}

	// 7. QR Pairing with 2-step approval for family user mom.
	pair := c.do("POST", "/api/pair/create", map[string]any{"userId": momID}, 201)
	pairID := pair["id"].(string)
	pairCode := pair["code"].(string)
	if !strings.HasPrefix(pair["uri"].(string), "nekocloud://pair?") {
		t.Fatalf("unexpected pair uri: %v", pair["uri"])
	}

	// Phone claims pairing code -> pending with 6-digit verifyCode + pollToken.
	unauth := &client{t: t, base: ts.URL}
	claim := unauth.do("POST", "/api/pair/claim", map[string]string{
		"code": pairCode, "deviceName": "Pixel 9 Pro", "platform": "android",
	}, 200)
	if claim["status"] != "pending" || claim["verifyCode"] == "" || claim["pollToken"] == nil {
		t.Fatalf("expected pending claim, got %v", claim)
	}
	pollToken := claim["pollToken"].(string)

	// Reusing the same code fails (single-use).
	unauth.do("POST", "/api/pair/claim", map[string]string{"code": pairCode}, 404)

	// Web polls pair status and sees pending + verifyCode.
	st := c.do("GET", "/api/pair/"+pairID, nil, 200)
	if st["status"] != "pending" || st["verifyCode"] != claim["verifyCode"] || st["deviceName"] != "Pixel 9 Pro" {
		t.Fatalf("unexpected pair status: %v", st)
	}

	// Phone polls before approval -> still pending.
	p1 := unauth.do("POST", "/api/pair/poll", map[string]string{"id": pairID, "pollToken": pollToken}, 200)
	if p1["status"] != "pending" {
		t.Fatalf("expected pending poll, got %v", p1)
	}

	// Admin approves on web -> phone picks up token once.
	c.do("POST", "/api/pair/"+pairID+"/approve", nil, 200)
	p2 := unauth.do("POST", "/api/pair/poll", map[string]string{"id": pairID, "pollToken": pollToken}, 200)
	if p2["status"] != "approved" || p2["token"] == nil {
		t.Fatalf("expected approved token, got %v", p2)
	}
	momToken := p2["token"].(string)
	// Second pickup fails (token burned on pickup).
	unauth.do("POST", "/api/pair/poll", map[string]string{"id": pairID, "pollToken": pollToken}, 404)

	// Mom's new session works on /api/me and appears in admin sessions.
	momClient := &client{t: t, base: ts.URL, token: momToken}
	meMom := momClient.do("GET", "/api/me", nil, 200)
	if meMom["username"] != "mom" {
		t.Fatalf("expected mom, got %v", meMom)
	}
	sessions := c.do("GET", "/api/admin/sessions", nil, 200)["list"].([]any)
	if len(sessions) != 2 {
		t.Fatalf("expected 2 sessions, got %d", len(sessions))
	}

	// Admin revokes mom's session -> mom immediately gets 401.
	var momSID string
	for _, raw := range sessions {
		m := raw.(map[string]any)
		if m["username"] == "mom" {
			momSID = m["id"].(string)
		}
	}
	c.do("DELETE", "/api/admin/sessions/"+momSID, nil, 204)
	momClient.do("GET", "/api/me", nil, 401)

	// 8. Immediate pairing (requireApproval=false) + LAN-only mode omits WAN URL.
	c.do("PUT", "/api/admin/connect", map[string]any{"wanUrl": "", "requireApproval": false}, 200)
	pair2 := c.do("POST", "/api/pair/create", nil, 201)
	if pair2["wanServer"] != "" {
		t.Fatalf("expected empty wanServer in LAN-only mode, got %v", pair2["wanServer"])
	}
	claim2 := unauth.do("POST", "/api/pair/claim", map[string]string{
		"code": pair2["code"].(string), "deviceName": "iPad Air", "platform": "ios",
	}, 200)
	if claim2["status"] != "approved" || claim2["token"] == nil {
		t.Fatalf("expected immediate approval, got %v", claim2)
	}

	// 9. Tailscale Funnel share-only mode blocks /api/login from Funnel but allows /api/health.
	c.do("PUT", "/api/admin/connect", map[string]any{
		"mode": "funnel", "funnelUrl": "https://neko.family.ts.net", "funnelScope": "share",
	}, 200)
	fnReq, _ := http.NewRequest("POST", ts.URL+"/api/login", bytes.NewReader([]byte(`{"username":"admin","password":"x"}`)))
	fnReq.Header.Set("Tailscale-Funnel-Request", "1")
	fnRes, _ := http.DefaultClient.Do(fnReq)
	fnRes.Body.Close()
	if fnRes.StatusCode != 403 {
		t.Fatalf("expected 403 for Funnel login in share-only mode, got %d", fnRes.StatusCode)
	}

	// 10. Rate limit triggers 429 after 5 failed logins.
	for range 5 {
		unauth.do("POST", "/api/login", map[string]string{"username": "mom", "password": "wrong pass"}, 401)
	}
	unauth.do("POST", "/api/login", map[string]string{"username": "mom", "password": "family pass"}, 429)
}
