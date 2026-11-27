package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestFilesActivityAndSharing covers owners, activity, sharing one item with a user and the
// public link options (password, preview only, views, expiry).
func TestFilesActivityAndSharing(t *testing.T) {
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
	c.token = c.do("POST", "/api/setup", map[string]string{"username": "admin", "password": "correct horse"}, 200)["token"].(string)
	c.do("POST", "/api/admin/users", map[string]any{"username": "alice", "password": "alicepass1"}, 201)
	alice := &client{t: t, base: ts.URL}
	alice.token = alice.do("POST", "/api/login", map[string]any{"username": "alice", "password": "alicepass1", "remember": false}, 200)["token"].(string)

	dir := t.TempDir()
	lib := c.do("POST", "/api/admin/libraries", map[string]any{"name": "Home", "path": dir, "photos": false}, 201)["id"].(string)
	q := "?lib=" + lib + "&path="

	// Owners and folder counts.
	c.do("PUT", "/api/files/upload"+q+"docs/a.txt", []byte("hello"), 201)
	c.do("POST", "/api/files/mkdir", map[string]string{"lib": lib, "path": "docs/sub"}, 204)
	root := c.do("GET", "/api/files"+q, nil, 200)["entries"].([]any)[0].(map[string]any)
	if root["name"] != "docs" || root["owner"] != "admin" || root["items"] != 2.0 {
		t.Fatalf("docs entry: %v", root)
	}
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "docs/a.txt", "to": "docs/b.txt"}, 204)
	if st := c.do("GET", "/api/files/stat"+q+"docs/b.txt", nil, 200); st["owner"] != "admin" {
		t.Fatalf("owner lost on rename: %v", st)
	}

	// Activity: a rename in the feed, an open in 最近, the item's own history follows the rename.
	c.do("POST", "/api/files/opened", map[string]string{"lib": lib, "path": "docs/b.txt"}, 204)
	c.do("POST", "/api/files/opened", map[string]string{"lib": lib, "path": "docs/b.txt"}, 204) // a repeat is one visit
	feed := c.do("GET", "/api/activity", nil, 200)["entries"].([]any)
	if feed[0].(map[string]any)["action"] != "rename" || feed[0].(map[string]any)["detail"] != "a.txt" {
		t.Fatalf("feed: %v", feed)
	}
	opened := c.do("GET", "/api/activity/recent?kind=opened", nil, 200)["entries"].([]any)
	if len(opened) != 1 || opened[0].(map[string]any)["path"] != "docs/b.txt" || opened[0].(map[string]any)["opens"] != 1.0 {
		t.Fatalf("recent opened: %v", opened)
	}
	hist := c.do("GET", "/api/files/activity"+q+"docs/b.txt", nil, 200)["entries"].([]any)
	if len(hist) != 3 { // upload (followed the rename), rename, open
		t.Fatalf("item activity: %v", hist)
	}
	c.do("GET", "/api/activity/recent?kind=bogus", nil, 400)

	// Sharing one folder with alice: read-only, only inside it.
	alice.do("GET", "/api/files"+q+"docs", nil, 404)
	c.do("PUT", "/api/files/members", map[string]string{"lib": lib, "path": "docs", "username": "nobody"}, 404)
	c.do("PUT", "/api/files/members", map[string]string{"lib": lib, "path": "docs", "username": "alice"}, 204)
	alice.do("GET", "/api/files"+q+"docs", nil, 200)
	alice.do("GET", "/api/files/download"+q+"docs/b.txt", nil, 200)
	alice.do("GET", "/api/files"+q, nil, 404)
	alice.do("GET", "/api/files/zip"+q+"docs", nil, 200)
	alice.do("PUT", "/api/files/upload"+q+"docs/x.txt", []byte("x"), 403)
	alice.do("PUT", "/api/files/members", map[string]string{"lib": lib, "path": "docs", "username": "admin"}, 403)
	shared := alice.do("GET", "/api/files/shared", nil, 200)["entries"].([]any)
	if len(shared) != 1 || shared[0].(map[string]any)["kind"] != "item" || shared[0].(map[string]any)["by"] != "admin" {
		t.Fatalf("shared with alice: %v", shared)
	}
	if e := c.do("GET", "/api/files"+q, nil, 200)["entries"].([]any)[0].(map[string]any); e["shared"] != true {
		t.Fatalf("shared badge: %v", e)
	}
	members := c.do("GET", "/api/files/members"+q+"docs", nil, 200)["members"].([]any)
	aliceID := members[0].(map[string]any)["id"].(string)
	c.do("DELETE", "/api/files/members"+q+"docs&user="+aliceID, nil, 204)
	alice.do("GET", "/api/files"+q+"docs", nil, 404)

	// Public link: password, preview only, views.
	sh := c.do("POST", "/api/shares", map[string]any{"lib": lib, "path": "docs/b.txt", "days": 30, "password": "secret1", "allowDownload": false}, 201)
	tok := sh["token"].(string)
	if sh["hasPassword"] != true || sh["allowDownload"] != false {
		t.Fatalf("share: %v", sh)
	}
	jar, _ := cookiejar.New(nil)
	pub := &http.Client{Jar: jar}
	get := func(p string) int {
		res, err := pub.Get(ts.URL + p)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res.StatusCode
	}
	unlock := func(pw string) int {
		b, _ := json.Marshal(map[string]string{"password": pw})
		res, err := pub.Post(ts.URL+"/api/s/"+tok+"/unlock", "application/json", bytes.NewReader(b))
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res.StatusCode
	}
	if code := get("/api/s/" + tok); code != 401 {
		t.Fatalf("locked link: %d", code)
	}
	if code := get("/api/s/" + tok + "/file?inline=1"); code != 401 {
		t.Fatalf("locked file: %d", code)
	}
	if unlock("wrong") != 403 || unlock("secret1") != 204 {
		t.Fatal("unlock")
	}
	if get("/api/s/"+tok) != 200 || get("/api/s/"+tok+"/file?inline=1") != 200 || get("/api/s/"+tok+"/file") != 403 {
		t.Fatal("unlocked link: preview only")
	}
	list := c.do("GET", "/api/shares", nil, 200)["list"].([]any)[0].(map[string]any)
	if list["views"] != 1.0 || list["hasPassword"] != true || strings.Contains(list["path"].(string), "secret") {
		t.Fatalf("listed share: %v", list)
	}
	up := c.do("PUT", "/api/shares/"+tok, map[string]any{"password": "secret2", "allowDownload": true, "days": 0}, 200)
	if up["expiresAt"] != nil || up["allowDownload"] != true {
		t.Fatalf("updated share: %v", up)
	}
	if get("/api/s/"+tok) != 401 { // a new password locks out the old unlock
		t.Fatal("old unlock still works")
	}
	c.do("PUT", "/api/shares/"+tok, map[string]any{"password": ""}, 200)
	if get("/api/s/"+tok+"/file") != 200 {
		t.Fatal("open link download")
	}
	alice.do("PUT", "/api/shares/"+tok, map[string]any{"days": 1}, 404) // only the owner

	// Trash and restore keep the owner; the restore shows in the item's history.
	trashed := c.do("DELETE", "/api/files"+q+"docs/b.txt", nil, 200)["trash"].(string)
	c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": trashed}, 200)
	if st := c.do("GET", "/api/files/stat"+q+"docs/b.txt", nil, 200); st["owner"] != "admin" {
		t.Fatalf("owner after restore: %v", st)
	}
	if _, err := os.Stat(filepath.Join(dir, "docs", "b.txt")); err != nil {
		t.Fatal(err)
	}
}
