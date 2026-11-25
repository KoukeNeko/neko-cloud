package main

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestCleanRel(t *testing.T) {
	for in, want := range map[string]string{
		"": ".", "/": ".", "../..": ".", "a/../../b": "b", `a\b`: "a/b", "/x/y/": "x/y", `..\..\Windows`: "Windows",
	} {
		if got := cleanRel(in); got != want {
			t.Errorf("cleanRel(%q) = %q, want %q", in, got, want)
		}
	}
}

func jpegBytes(t *testing.T, c color.Color) []byte {
	img := image.NewRGBA(image.Rect(0, 0, 64, 48))
	for x := range 64 {
		for y := range 48 {
			img.Set(x, y, c)
		}
	}
	var b bytes.Buffer
	if err := jpeg.Encode(&b, img, nil); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

type client struct {
	t     *testing.T
	base  string
	token string
}

func (c *client) do(method, path string, body any, want int) map[string]any {
	c.t.Helper()
	var rd io.Reader
	switch b := body.(type) {
	case nil:
	case []byte:
		rd = bytes.NewReader(b)
	default:
		j, _ := json.Marshal(b)
		rd = bytes.NewReader(j)
	}
	req, _ := http.NewRequest(method, c.base+path, rd)
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		c.t.Fatal(err)
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		c.t.Fatalf("%s %s: status %d, want %d: %s", method, path, res.StatusCode, want, raw)
	}
	var out map[string]any
	if len(raw) > 0 && raw[0] == '{' {
		json.Unmarshal(raw, &out)
	}
	if len(raw) > 0 && raw[0] == '[' {
		var arr []any
		json.Unmarshal(raw, &arr)
		out = map[string]any{"list": arr}
	}
	return out
}

func drain(t *testing.T, s *Server) {
	t.Helper()
	for range 100 {
		worked, err := s.runOneJob(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		if !worked {
			return
		}
	}
	t.Fatal("job queue never drained")
}

func TestEndToEnd(t *testing.T) {
	dsn := os.Getenv("NEKO_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set NEKO_TEST_DATABASE_URL to a scratch database to run")
	}
	ctx := context.Background()
	cfg := loadConfig()
	cfg.DatabaseURL, cfg.DataDir = dsn, t.TempDir()
	s, err := openServer(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(ctx, `DROP SCHEMA public CASCADE; CREATE SCHEMA public;`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(ctx, schemaSQL); err != nil {
		t.Fatal(err)
	}
	defer s.db.Close()
	ts := httptest.NewServer(s.routes())
	defer ts.Close()
	c := &client{t: t, base: ts.URL}

	// First-run setup creates the admin exactly once.
	if c.do("GET", "/api/setup", nil, 200)["needsSetup"] != true {
		t.Fatal("expected needsSetup")
	}
	c.do("GET", "/api/me", nil, 401)
	c.token = c.do("POST", "/api/setup", map[string]string{"username": "admin", "password": "correct horse"}, 200)["token"].(string)
	c.do("POST", "/api/setup", map[string]string{"username": "evil", "password": "12345678"}, 409)
	c.do("POST", "/api/login", map[string]string{"username": "admin", "password": "wrong pass"}, 401)

	// A library with one photo and one non-media file.
	dir := t.TempDir()
	os.MkdirAll(filepath.Join(dir, "sub"), 0o755)
	os.WriteFile(filepath.Join(dir, "sub", "a.jpg"), jpegBytes(t, color.RGBA{200, 30, 30, 255}), 0o644)
	os.WriteFile(filepath.Join(dir, "notes.txt"), []byte("hi"), 0o644)
	c.do("POST", "/api/admin/libraries", map[string]any{"name": "Home", "path": "relative/path"}, 400)
	lib := c.do("POST", "/api/admin/libraries", map[string]any{"name": "Home", "path": dir, "photos": true}, 201)["id"].(string)
	drain(t, s)

	// Files: listing, traversal is clamped to the library root.
	ls := c.do("GET", "/api/files?lib="+lib+"&path=/", nil, 200)["entries"].([]any)
	if len(ls) != 2 || ls[0].(map[string]any)["name"] != "sub" {
		t.Fatalf("listing: %v", ls)
	}
	c.do("GET", "/api/files/download?lib="+lib+"&path=..%2F..%2Fnotes.txt", nil, 200)
	c.do("GET", "/api/files/download?lib="+lib+"&path=..%2F..%2Fwindows%2Fwin.ini", nil, 404)

	// Photos: scanned, thumbnailed.
	tl := c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)
	if len(tl) != 1 || tl[0].(map[string]any)["thumbReady"] != true {
		t.Fatalf("timeline: %v", tl)
	}
	assetID := tl[0].(map[string]any)["id"].(string)
	c.do("GET", "/api/photos/"+assetID+"/thumb", nil, 200)
	c.do("GET", "/api/photos/"+assetID+"/original", nil, 200)

	// Upload (backup) is atomic and refuses to overwrite.
	c.do("PUT", "/api/files/upload?lib="+lib+"&path=Backup/b.jpg", jpegBytes(t, color.RGBA{30, 200, 30, 255}), 201)
	c.do("PUT", "/api/files/upload?lib="+lib+"&path=Backup/b.jpg", []byte("x"), 409)
	drain(t, s)
	if n := len(c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)); n != 2 {
		t.Fatalf("after upload timeline has %d", n)
	}

	// Albums survive moves: via API and behind the server's back.
	album := c.do("POST", "/api/albums", map[string]string{"name": "Trip"}, 201)["id"].(string)
	c.do("POST", "/api/albums/"+album+"/assets", map[string]any{"ids": []string{assetID}}, 204)
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "sub", "to": "moved"}, 204)
	if p := c.do("GET", "/api/photos/"+assetID, nil, 200)["path"]; p != "moved/a.jpg" {
		t.Fatalf("API move: path %v", p)
	}
	os.MkdirAll(filepath.Join(dir, "elsewhere"), 0o755)
	os.Rename(filepath.Join(dir, "moved", "a.jpg"), filepath.Join(dir, "elsewhere", "a.jpg"))
	c.do("POST", "/api/admin/libraries/"+lib+"/scan", nil, 202)
	drain(t, s)
	if p := c.do("GET", "/api/photos/"+assetID, nil, 200)["path"]; p != "elsewhere/a.jpg" {
		t.Fatalf("disk move: path %v", p)
	}
	if n := len(c.do("GET", "/api/albums/"+album, nil, 200)["assets"].([]any)); n != 1 {
		t.Fatalf("album lost its photo after move: %d", n)
	}

	// Delete goes to trash, not oblivion.
	c.do("DELETE", "/api/files?lib="+lib+"&path=elsewhere/a.jpg", nil, 204)
	if _, err := os.Stat(filepath.Join(dir, "elsewhere", "a.jpg")); !os.IsNotExist(err) {
		t.Fatal("file still in place after delete")
	}
	trash := c.do("GET", "/api/files?lib="+lib+"&path="+trashDir, nil, 200)["entries"].([]any)
	if len(trash) != 1 {
		t.Fatalf("trash: %v", trash)
	}
	if n := len(c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)); n != 1 {
		t.Fatalf("deleted photo still in timeline: %d", n)
	}

	// Non-admins can browse but not administer.
	c.do("POST", "/api/admin/users", map[string]any{"username": "kid", "password": "kidpassword"}, 201)
	kid := &client{t: t, base: ts.URL}
	kid.token = kid.do("POST", "/api/login", map[string]string{"username": "kid", "password": "kidpassword"}, 200)["token"].(string)
	kid.do("GET", "/api/admin/system", nil, 403)
	kid.do("GET", "/api/files?lib="+lib, nil, 200)
	kid.do("GET", "/api/albums/"+album, nil, 404) // albums are private

	sys := c.do("GET", "/api/admin/system", nil, 200)
	if sys["jobs"].(map[string]any)["failed"].(float64) != 0 {
		t.Fatalf("failed jobs: %v", c.do("GET", "/api/admin/jobs", nil, 200))
	}
	c.do("POST", "/api/logout", nil, 204)
	c.do("GET", "/api/me", nil, 401)
}
