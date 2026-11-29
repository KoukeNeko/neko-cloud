package main

import (
	"context"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// TestNestedPhotoLibrary: a Files-only home may hold a photo library (home/Photos), but two nested
// libraries never both index photos; turning photos off hides the library's photos.
func TestNestedPhotoLibrary(t *testing.T) {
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

	home := t.TempDir()
	photos := filepath.Join(home, "Photos")
	os.MkdirAll(photos, 0o755)
	os.WriteFile(filepath.Join(home, "texture.png"), []byte("x"), 0o644)
	lib := c.do("POST", "/api/admin/libraries", map[string]any{"name": "home", "path": home, "photos": true}, 201)["id"].(string)
	info, _ := os.Stat(filepath.Join(home, "texture.png"))
	if err := s.trackFile(ctx, lib, "texture.png", info); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(photos, "keep.png"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := s.jobScan(ctx, lib); err != nil {
		t.Fatal(err)
	}
	var assetID string
	if err := s.db.QueryRow(ctx, `SELECT id FROM assets WHERE library_id=$1 AND rel_path='Photos/keep.png'`, lib).Scan(&assetID); err != nil {
		t.Fatal(err)
	}
	c.do("PUT", "/api/admin/libraries/"+lib+"/photos", map[string]any{"photos": true, "folder": "../Photos"}, 400)
	var stale int64
	if err := s.db.QueryRow(ctx, `INSERT INTO jobs (kind, payload, status, attempts, lease_id)
		VALUES ('scan_library', jsonb_build_object('library', $1::text), 'running', 1, gen_random_uuid()) RETURNING id`, lib).Scan(&stale); err != nil {
		t.Fatal(err)
	}
	c.do("PUT", "/api/admin/libraries/"+lib+"/photos", map[string]any{"photos": true, "folder": "Photos"}, 204)
	var staleLeft bool
	if err := s.db.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM jobs WHERE id=$1)`, stale).Scan(&staleLeft); err != nil || staleLeft {
		t.Fatalf("scan of the old folder kept running: left=%v err=%v", staleLeft, err)
	}
	if err := s.trackFile(ctx, lib, "texture.png", info); err != nil {
		t.Fatal(err)
	}
	if err := s.jobScan(ctx, lib); err != nil {
		t.Fatal(err)
	}
	var scopedID string
	if err := s.db.QueryRow(ctx, `SELECT id FROM assets WHERE library_id=$1 AND NOT missing`, lib).Scan(&scopedID); err != nil || scopedID != assetID {
		t.Fatalf("scoping removed or replaced an in-scope photo: id=%s err=%v", scopedID, err)
	}
	var outsideMissing bool
	if err := s.db.QueryRow(ctx, `SELECT missing FROM assets WHERE library_id=$1 AND rel_path='texture.png'`, lib).Scan(&outsideMissing); err != nil || !outsideMissing {
		t.Fatalf("out-of-scope photo was visible: missing=%v err=%v", outsideMissing, err)
	}
	// Index status counts what the scans would track: photos under the folder outside @eaDir, audio anywhere.
	os.MkdirAll(filepath.Join(photos, "@eaDir"), 0o755)
	os.WriteFile(filepath.Join(photos, "@eaDir", "SYNOPHOTO_THUMB_M.jpg"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(photos, "song.mp3"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(home, "root.mp3"), []byte("x"), 0o644)
	if st := c.do("GET", "/api/photos/status", nil, 200); st["total"] != nil {
		t.Fatalf("total before the folder was counted: %v", st)
	}
	l, err := s.library(ctx, lib)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.reindex(ctx, l); err != nil {
		t.Fatal(err)
	}
	if st := c.do("GET", "/api/photos/status", nil, 200); st["total"] != float64(1) || st["indexed"] != float64(0) {
		t.Fatalf("photo status: %v", st)
	}
	if files := c.do("GET", "/api/music", nil, 200)["files"]; files != float64(2) {
		t.Fatalf("music files: %v", files)
	}
	c.do("PUT", "/api/admin/libraries/"+lib+"/photos", map[string]any{"photos": true, "folder": ""}, 204)
	if err := s.jobScan(ctx, lib); err != nil {
		t.Fatal(err)
	}

	c.do("POST", "/api/admin/libraries", map[string]any{"name": "Photos", "path": photos, "photos": true}, 400)
	c.do("PUT", "/api/admin/libraries/"+lib+"/photos", map[string]any{"photos": false}, 204)
	var shown int
	s.db.QueryRow(ctx, `SELECT count(*) FROM assets WHERE library_id::text = $1 AND NOT missing`, lib).Scan(&shown)
	if shown != 0 {
		t.Fatalf("photos of a Files-only library still shown: %d", shown)
	}
	c.do("POST", "/api/admin/libraries", map[string]any{"name": "Photos", "path": photos, "photos": true}, 201)
	c.do("PUT", "/api/admin/libraries/"+lib+"/photos", map[string]any{"photos": true}, 400) // would show home/Photos twice
}
