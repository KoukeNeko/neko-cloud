package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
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

// withGPS inserts a minimal big-endian EXIF block (IFD0 -> GPS IFD) after the JPEG's SOI marker.
func withGPS(jpg []byte, lat, lon float64) []byte {
	be := binary.BigEndian
	tiff := make([]byte, 128)
	copy(tiff, "MM\x00\x2a")
	be.PutUint32(tiff[4:], 8)
	be.PutUint16(tiff[8:], 1) // IFD0: one entry, GPSInfo -> 26
	be.PutUint16(tiff[10:], 0x8825)
	be.PutUint16(tiff[12:], 4)
	be.PutUint32(tiff[14:], 1)
	be.PutUint32(tiff[18:], 26)
	be.PutUint16(tiff[26:], 4) // GPS IFD: 4 entries; rationals live at 80 and 104
	entry := func(i int, tag, typ uint16, count uint32, val []byte) {
		e := tiff[28+12*i:]
		be.PutUint16(e, tag)
		be.PutUint16(e[2:], typ)
		be.PutUint32(e[4:], count)
		copy(e[8:12], val)
	}
	off := func(n uint32) []byte { b := make([]byte, 4); be.PutUint32(b, n); return b }
	ref := func(v float64, pos, neg string) (string, float64) {
		if v < 0 {
			return neg, -v
		}
		return pos, v
	}
	dms := func(at int, v float64) {
		d, m := math.Floor(v), math.Floor(math.Mod(v*60, 60))
		sec := (v*3600 - d*3600 - m*60) * 1000
		for i, n := range [][2]uint32{{uint32(d), 1}, {uint32(m), 1}, {uint32(math.Round(sec)), 1000}} {
			be.PutUint32(tiff[at+8*i:], n[0])
			be.PutUint32(tiff[at+8*i+4:], n[1])
		}
	}
	latRef, latAbs := ref(lat, "N", "S")
	lonRef, lonAbs := ref(lon, "E", "W")
	entry(0, 1, 2, 2, []byte(latRef+"\x00"))
	entry(1, 2, 5, 3, off(80))
	entry(2, 3, 2, 2, []byte(lonRef+"\x00"))
	entry(3, 4, 5, 3, off(104))
	dms(80, latAbs)
	dms(104, lonAbs)
	app1 := append([]byte{0xff, 0xe1, 0, 0}, "Exif\x00\x00"...)
	app1 = append(app1, tiff...)
	be.PutUint16(app1[2:], uint16(len(app1)-2))
	return append(append(append([]byte{}, jpg[:2]...), app1...), jpg[2:]...)
}

func TestBackupPath(t *testing.T) {
	taken := time.Date(2026, 3, 5, 7, 8, 9, 0, time.FixedZone("", 8*3600))
	pc := BackupDevice{Name: "DESK", Platform: "windows", DefaultFolder: defaultBackupFolder("windows", "DESK")}
	for _, c := range []struct {
		d    BackupDevice
		name string
		want string
	}{
		{pc, `Trips\Kyoto\a.JPG`, "電腦備份/DESK/Trips/Kyoto/a.JPG"}, // keeps the PC's folder tree
		{func() BackupDevice { d := pc; d.ByMonth = true; return d }(), "Trips/a.jpg", "電腦備份/DESK/2026/03/a.jpg"},
		{func() BackupDevice { d := pc; d.Rename = true; return d }(), "Docs/report.pdf", "電腦備份/DESK/Docs/report.pdf"}, // only media is renamed
		{func() BackupDevice { d := pc; d.Rename = true; return d }(), "clip.MOV", "電腦備份/DESK/IMG_20260305_070809.mov"},
		{func() BackupDevice { d := pc; d.Folder = "x/y"; return d }(), "../../etc/passwd", "x/y/etc/passwd"},
	} {
		if got := backupPath(c.d, c.name, taken); got != c.want {
			t.Errorf("backupPath(%q) = %q, want %q", c.name, got, c.want)
		}
	}
	if withSuffix("a/b.jpg", 2) != "a/b_2.jpg" {
		t.Error("withSuffix")
	}
}

func TestMotionOffset(t *testing.T) {
	jpg := append([]byte("\xFF\xD8\xFF\xE1xmp GCamera:MotionPhoto=\"1\" ... \xFF\xD9"), 0, 0, 0, 0x18)
	mp4 := append(jpg, []byte("ftypmp42\x00\x00\x00\x00rest-of-mp4")...)
	if off := findMotionOffset(mp4); off != int64(len(jpg)-4) {
		t.Fatalf("offset %d, want %d", off, len(jpg)-4)
	}
	if findMotionOffset([]byte("\xFF\xD8 plain jpeg with ftypmp42 text but no marker")) != -1 {
		t.Fatal("plain JPEG must not be a motion photo")
	}
}

func TestCityName(t *testing.T) {
	for in, want := range map[[2]string]string{
		{"Hualien City", "Hualian,花莲,花莲市,花蓮,花蓮市"}: "花蓮",
		{"Taipei", "Taibei,台北,台北市,臺北,臺北市"}:        "臺北",
		{"Kyoto", "Kioto,京都,京都市"}:                 "京都",
		{"Reykjavik", "Reykjavík,Рейкьявик"}:      "Reykjavik",
		{"Los Angeles", "LA,洛杉矶,洛杉磯"}:             "洛杉磯",
		{"Grenoble", "Grenoble,格勒诺布尔"}:            "Grenoble", // only a Simplified name: keep the original
		{"Chiyoda", "千代田区,千代田區"}:                  "千代田區",
	} {
		if got := cityName(in[0], in[1]); got != want {
			t.Errorf("cityName(%q) = %q, want %q", in[0], got, want)
		}
	}
}

func TestISO6709(t *testing.T) {
	for in, want := range map[string][3]float64{
		"+25.0330+121.5654/": {25.033, 121.5654, 1}, "+34.9858+135.7588+012.000/": {34.9858, 135.7588, 1},
		"-33.8688+151.2093/": {-33.8688, 151.2093, 1}, "+00.0000+000.0000/": {0, 0, 0}, "": {0, 0, 0}, "+91.0+10.0/": {0, 0, 0},
	} {
		lat, lon, ok := parseISO6709(in)
		if ok != (want[2] == 1) || (ok && (lat != want[0] || lon != want[1])) {
			t.Errorf("parseISO6709(%q) = %v,%v,%v", in, lat, lon, ok)
		}
	}
}

func TestDupGroups(t *testing.T) {
	t0 := time.Date(2026, 11, 26, 9, 0, 0, 0, time.UTC)
	v := func(x, y float32) []float32 {
		n := float32(math.Sqrt(float64(x*x + y*y)))
		return []float32{x / n, y / n}
	}
	items := []dupItem{
		{id: "a", taken: t0, clip: v(1, 0)},
		{id: "b", taken: t0.Add(time.Minute), clip: v(1, 0.05)},  // burst shot of a
		{id: "c", taken: t0.Add(2 * time.Minute), clip: v(0, 1)}, // something else
		{id: "d", taken: t0.Add(3 * time.Hour), clip: v(1, 0)},   // like a, but hours later
		{id: "e", sha: "x", taken: t0.Add(4 * time.Hour)},        // identical files, any time apart
		{id: "f", sha: "x", taken: t0.Add(400 * time.Hour), clip: v(0, 1)},
	}
	if got := fmt.Sprint(dupGroups(items, 0.95, nil)); got != "[[0 1] [4 5]]" {
		t.Fatalf("groups: %s", got)
	}
	if got := fmt.Sprint(dupGroups(items, 0.95, map[[2]string]bool{{"a", "b"}: true})); got != "[[4 5]]" {
		t.Fatalf("dismissed pair still grouped: %s", got)
	}
}

func TestClipFloor(t *testing.T) {
	// 「食物」 on the ~300-photo demo: best 0.249, median 0.189. The old fixed 0.25 floor returned nothing.
	food := make([]float32, 300)
	for i := range food {
		food[i] = 0.189 // the crowd of unrelated photos
		if i < 10 {
			food[i] = 0.249 - float32(i)*0.002
		}
	}
	if f := clipFloor(food); f > 0.249 || f < 0.2 {
		t.Errorf("food floor %v should keep the best matches", f)
	}
	// A weak query whose best barely clears the crowd returns nothing.
	flat := make([]float32, 300)
	for i := range flat {
		flat[i] = 0.204
	}
	flat[0] = 0.233
	if f := clipFloor(flat); f <= flat[0] {
		t.Errorf("flat floor %v should be above the best %v", f, flat[0])
	}
	if f := clipFloor([]float32{0.23, 0.2}); f != 0.25 { // tiny library keeps the fixed floor
		t.Errorf("tiny floor %v", f)
	}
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
		worked, err := s.runOneJob(context.Background(), jobKinds)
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
	// A one-town GeoNames table, so place names work offline.
	os.MkdirAll(filepath.Join(cfg.DataDir, "geonames"), 0o755)
	os.WriteFile(filepath.Join(cfg.DataDir, "geonames", "cities15000.txt"),
		[]byte("1857910\tKyoto\tKyoto\tKioto,京都,京都市\t35.02107\t135.75385\tP\tPPLA\tJP\n"), 0o644)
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

	// The setup folder picker lists subfolders and marks the ones already added.
	os.MkdirAll(filepath.Join(dir, ".hidden"), 0o755)
	f := c.do("GET", "/api/admin/folders?path="+url.QueryEscape(filepath.Dir(dir)), nil, 200)
	marked := false
	for _, d := range f["dirs"].([]any) {
		if m := d.(map[string]any); m["path"] == dir && m["library"] == "Home" {
			marked = true
		}
	}
	if f["path"] != filepath.Dir(dir) || !marked {
		t.Fatalf("folders = %v", f)
	}
	if sub := c.do("GET", "/api/admin/folders?path="+url.QueryEscape(dir), nil, 200)["dirs"].([]any); len(sub) != 1 {
		t.Fatalf("want only sub/, got %v", sub)
	}
	c.do("GET", "/api/admin/folders?path=relative", nil, 400)
	// Photo libraries can't nest: inside Home, or around it (TestNestedPhotoLibrary covers Files-only parents).
	c.do("POST", "/api/admin/libraries", map[string]any{"name": "Sub", "path": filepath.Join(dir, "sub"), "photos": true}, 400)
	c.do("POST", "/api/admin/libraries", map[string]any{"name": "Up", "path": filepath.Dir(dir), "photos": true}, 400)
	os.Remove(filepath.Join(dir, ".hidden"))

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

	// Pull-to-refresh: a rescan finds a file put on the NAS outside Neko, and a repeat within a minute is skipped.
	os.WriteFile(filepath.Join(dir, "sub", "c.jpg"), jpegBytes(t, color.RGBA{30, 30, 200, 255}), 0o644)
	s.db.Exec(context.Background(), `UPDATE jobs SET updated_at = now() - interval '2 minutes'`)
	if q := c.do("POST", "/api/libraries/rescan?lib="+lib, nil, 202)["queued"]; q != 1.0 {
		t.Fatalf("rescan queued %v", q)
	}
	if q := c.do("POST", "/api/libraries/rescan", nil, 202)["queued"]; q != 0.0 {
		t.Fatalf("repeat rescan queued %v", q)
	}
	drain(t, s)
	if n := len(c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)); n != 3 {
		t.Fatalf("after rescan timeline has %d", n)
	}
	os.Remove(filepath.Join(dir, "sub", "c.jpg")) // back to two photos for the checks below
	c.do("POST", "/api/admin/libraries/"+lib+"/scan", nil, 202)
	drain(t, s)

	// Dismissing failed jobs: one by id, then the rest; a queued job is never touched.
	var f1 int64
	s.db.QueryRow(ctx, `INSERT INTO jobs (kind, payload, status, run_after) VALUES ('x', '{}', 'failed', now()), ('x', '{}', 'failed', now()),
		('x', '{}', 'queued', now() + interval '1 day') RETURNING id`).Scan(&f1)
	if d := c.do("DELETE", fmt.Sprintf("/api/admin/jobs/%d", f1), nil, 200)["dismissed"]; d != 1.0 {
		t.Fatalf("dismiss one: %v", d)
	}
	if d := c.do("DELETE", "/api/admin/jobs", nil, 200)["dismissed"]; d != 1.0 {
		t.Fatalf("dismiss all: %v", d)
	}
	var queued int
	s.db.QueryRow(ctx, `SELECT count(*) FROM jobs WHERE kind='x'`).Scan(&queued)
	if queued != 1 {
		t.Fatalf("queued job lost: %d left", queued)
	}
	s.db.Exec(ctx, `DELETE FROM jobs WHERE kind='x'`)
	if n := len(c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)); n != 2 {
		t.Fatalf("after removing the rescanned photo timeline has %d", n)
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
	if al := c.do("GET", "/api/albums", nil, 200)["list"].([]any)[0].(map[string]any); al["from"] == nil || al["updatedAt"] == nil {
		t.Fatalf("album without dates: %v", al)
	}

	// Delete goes to trash, not oblivion.
	c.do("DELETE", "/api/files?lib="+lib+"&path=elsewhere/a.jpg", nil, 200)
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
	testDrive(t, s, c, lib, dir)

	// Photos: filters, favorites and the month rail.
	count := func(q string) int {
		t.Helper()
		return len(c.do("GET", "/api/photos/timeline"+q, nil, 200)["assets"].([]any))
	}
	bID := c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)[0].(map[string]any)["id"].(string)
	for q, want := range map[string]int{"?kind=video": 0, "?kind=image": 1, "?q=B.JPG": 1, "?q=%25": 0,
		"?lib=" + lib + "&dir=Backup": 1, "?lib=" + lib + "&dir=Back": 0, "?fav=1": 0} {
		if n := count(q); n != want {
			t.Fatalf("timeline%s: %d, want %d", q, n, want)
		}
	}
	c.do("PUT", "/api/photos/"+bID+"/favorite", nil, 204)
	if count("?fav=1") != 1 || len(c.do("GET", "/api/photos/favorites", nil, 200)["list"].([]any)) != 1 {
		t.Fatal("favorite not recorded")
	}
	if f := c.do("GET", "/api/photos/collections", nil, 200)["favorites"].(map[string]any); f["count"] != 1.0 || f["coverId"] != bID {
		t.Fatalf("collections favorites: %v", f)
	}
	months := c.do("GET", "/api/photos/months", nil, 200)["list"].([]any)
	if len(months) != 1 || count("?cursor="+months[0].(map[string]any)["cursor"].(string)) != 1 {
		t.Fatalf("months: %v", months)
	}

	// Recently deleted: out of the timeline, survives a rescan, restores to the same place and ID.
	c.do("DELETE", "/api/photos/"+bID, nil, 204)
	if count("") != 0 || len(c.do("GET", "/api/photos/deleted", nil, 200)["assets"].([]any)) != 1 {
		t.Fatal("deleted photo still in timeline or missing from recently deleted")
	}
	c.do("GET", "/api/photos/"+bID+"/original", nil, 200)
	c.do("POST", "/api/admin/libraries/"+lib+"/scan", nil, 202)
	drain(t, s)
	// A replacement at the same path has its own ID. Moving it leaves the old restore path alone.
	c.do("PUT", "/api/files/upload?lib="+lib+"&path=Backup/b.jpg", jpegBytes(t, color.RGBA{54, 32, 10, 255}), 201)
	active := c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any)
	deleted := c.do("GET", "/api/photos/deleted", nil, 200)["assets"].([]any)
	if len(active) != 1 || len(deleted) != 1 || active[0].(map[string]any)["id"] == bID || deleted[0].(map[string]any)["id"] != bID {
		t.Fatalf("same-name replacement lost photo identity: active=%v, deleted=%v", active, deleted)
	}
	c.do("POST", "/api/photos/"+bID+"/restore", nil, 409)
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "Backup/b.jpg", "to": "Backup/replacement.jpg"}, 204)
	c.do("POST", "/api/photos/"+bID+"/restore", nil, 204)
	replacementID := active[0].(map[string]any)["id"].(string)
	c.do("DELETE", "/api/photos/"+replacementID, nil, 204)
	c.do("DELETE", "/api/photos/"+replacementID+"?permanent=1", nil, 204)
	if _, err := os.Stat(filepath.Join(dir, "Backup", "b.jpg")); err != nil {
		t.Fatal("restore did not put the file back")
	}
	if count("?fav=1") != 1 {
		t.Fatal("restored photo lost its favorite")
	}
	c.do("DELETE", "/api/photos/"+bID, nil, 204)
	c.do("DELETE", "/api/photos/"+bID, nil, 400)
	c.do("DELETE", "/api/photos/"+bID+"?permanent=1", nil, 204)
	c.do("GET", "/api/photos/"+bID, nil, 404)

	// Places: EXIF GPS is stored on index, and a rescan backfills rows indexed before it was.
	c.do("PUT", "/api/files/upload?lib="+lib+"&path=Kyoto/g.jpg", withGPS(jpegBytes(t, color.RGBA{30, 30, 200, 255}), 34.9858, 135.7588), 201)
	drain(t, s)
	places := func() []any { return c.do("GET", "/api/photos/places", nil, 200)["assets"].([]any) }
	pl := places()
	if len(pl) != 1 || math.Abs(pl[0].(map[string]any)["lat"].(float64)-34.9858) > 1e-3 || math.Abs(pl[0].(map[string]any)["lon"].(float64)-135.7588) > 1e-3 {
		t.Fatalf("places: %v", pl)
	}
	if h := fmt.Sprint(c.do("GET", "/api/photos/collections", nil, 200)["places"].(map[string]any)["spots"]); h != "[[35 135.8 1]]" {
		t.Fatalf("collections spots: %s", h)
	}
	s.db.Exec(ctx, `UPDATE assets SET lat=NULL, lon=NULL, geo_checked=false`)
	if len(places()) != 0 {
		t.Fatal("places should be empty after clearing locations")
	}
	c.do("POST", "/api/admin/libraries/"+lib+"/scan", nil, 202)
	drain(t, s)
	if len(places()) != 1 {
		t.Fatal("rescan did not backfill the location")
	}

	// Place names come from the offline table, are searchable, and backfill older rows.
	gID := places()[0].(map[string]any)["id"].(string)
	if p := places()[0].(map[string]any)["place"]; p != "京都" {
		t.Fatalf("place name: %v", p)
	}
	if count("?q=京都") != 1 || len(c.do("GET", "/api/photos/search?q=京都", nil, 200)["assets"].([]any)) != 1 {
		t.Fatal("search by place name")
	}
	s.db.Exec(ctx, `UPDATE assets SET place=NULL`)
	s.backfill(ctx)
	if p := places()[0].(map[string]any)["place"]; p != "京都" {
		t.Fatalf("place backfill: %v", p)
	}

	// Memories: a photo from a year ago today.
	s.db.Exec(ctx, `UPDATE assets SET taken_at = now() - interval '1 year' WHERE id=$1`, gID)
	mem := c.do("GET", "/api/photos/memories", nil, 200)["list"].([]any)
	if len(mem) == 0 || mem[0].(map[string]any)["title"] != "1 年前的今天" {
		t.Fatalf("memories: %v", mem)
	}

	// Duplicates: identical bytes in two places.
	dup := jpegBytes(t, color.RGBA{9, 9, 9, 255})
	c.do("PUT", "/api/files/upload?lib="+lib+"&path=d1.jpg", dup, 201)
	c.do("PUT", "/api/files/upload?lib="+lib+"&path=dups/d2.jpg", dup, 201)
	drain(t, s)
	dups := c.do("GET", "/api/photos/duplicates", nil, 200)
	g := dups["groups"].([]any)
	if len(g) != 1 || len(g[0].([]any)) != 2 || fmt.Sprint(dups["kinds"]) != "[same]" || dups["saving"].(float64) != float64(len(dup)) {
		t.Fatalf("duplicates: %v", dups)
	}
	d1, d2 := g[0].([]any)[0].(map[string]any)["id"].(string), g[0].([]any)[1].(map[string]any)["id"].(string)
	c.do("POST", "/api/photos/duplicates/dismiss", map[string]any{"ids": []string{d1, d2}}, 204)
	if g := c.do("GET", "/api/photos/duplicates", nil, 200)["groups"].([]any); len(g) != 0 {
		t.Fatalf("dismissed duplicates still grouped: %v", g)
	}

	// Year summary, the viewer's info panel, a person's page with who they're seen with, and tagging a face.
	if y := c.do("GET", "/api/photos/months?by=year", nil, 200)["list"].([]any); len(y) == 0 || len(y[0].(map[string]any)["month"].(string)) != 4 {
		t.Fatalf("years: %v", y)
	}
	// lib= may repeat; an unknown library adds nothing.
	all := len(c.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any))
	nolib := "00000000-0000-0000-0000-000000000000"
	if n := len(c.do("GET", "/api/photos/timeline?lib="+nolib+"&lib="+lib, nil, 200)["assets"].([]any)); n != all || all == 0 {
		t.Fatalf("timeline for two libs: %d of %d", n, all)
	}
	if n := len(c.do("GET", "/api/photos/timeline?lib="+nolib, nil, 200)["assets"].([]any)); n != 0 {
		t.Fatalf("timeline for unknown lib: %d", n)
	}
	if mem := c.do("GET", "/api/photos/memories", nil, 200)["list"].([]any); mem[0].(map[string]any)["place"] != "京都" {
		t.Fatalf("memory place: %v", mem[0])
	}
	var mom, kidP, faceID string
	s.db.QueryRow(ctx, `INSERT INTO people (name) VALUES ('媽媽') RETURNING id::text`).Scan(&mom)
	s.db.QueryRow(ctx, `INSERT INTO people (name) VALUES ('小柚') RETURNING id::text`).Scan(&kidP)
	s.db.QueryRow(ctx, `INSERT INTO faces (asset_id, person_id, box, embedding) VALUES ($1, $2, '{0,0,.5,.5}', '{0}'), ($3, $2, '{0,0,.5,.5}', '{0}') RETURNING NULL`, gID, mom, d1).Scan(new(any))
	s.db.QueryRow(ctx, `INSERT INTO faces (asset_id, person_id, box, embedding) VALUES ($1, $2, '{.5,0,.5,.5}', '{0}') RETURNING id::text`, gID, kidP).Scan(&faceID)
	if p := c.do("GET", "/api/people/"+mom, nil, 200); p["count"] != 2.0 || p["with"].([]any)[0].(map[string]any)["name"] != "小柚" {
		t.Fatalf("person: %v", p)
	}
	if count("?person="+mom+"&with="+kidP) != 1 || count("?person="+mom+"&only=1") != 1 || count("?person="+mom) != 2 {
		t.Fatal("person with/only filters")
	}
	info := c.do("GET", "/api/photos/"+gID+"/info", nil, 200)
	if len(info["faces"].([]any)) != 2 || info["folder"] != "Home/Kyoto" {
		t.Fatalf("info: %v", info)
	}
	c.do("PUT", "/api/faces/"+faceID, map[string]string{"name": ""}, 400)
	c.do("PUT", "/api/faces/"+faceID, map[string]string{"person": mom}, 200)
	if count("?person="+mom+"&only=1") != 2 {
		t.Fatal("face not moved to 媽媽")
	}
	if p := c.do("PUT", "/api/faces/"+faceID, map[string]string{"name": "阿哲"}, 200)["person"].(string); count("?person="+p) != 1 {
		t.Fatal("face not tagged as a new person")
	}

	// Share links: public, limited to the shared photos, revocable.
	sh := c.do("POST", "/api/shares", map[string]any{"ids": []string{gID}, "title": "京都"}, 201)
	pub := &client{t: t, base: ts.URL}
	tok := sh["token"].(string)
	if u, _ := sh["url"].(string); !strings.HasSuffix(u, "/s/"+tok) || u != c.do("GET", "/api/shares", nil, 200)["list"].([]any)[0].(map[string]any)["url"] {
		t.Fatalf("share url %q should be the one public link for /s/%s", u, tok)
	}
	if got := pub.do("GET", "/api/s/"+tok, nil, 200); got["title"] != "京都" || len(got["assets"].([]any)) != 1 {
		t.Fatalf("public share: %v", got)
	}
	if _, leaked := pub.do("GET", "/api/s/"+tok, nil, 200)["assets"].([]any)[0].(map[string]any)["path"]; leaked {
		t.Fatal("share exposes the NAS path")
	}
	pub.do("GET", "/api/s/"+tok+"/"+gID+"/thumb", nil, 200)
	pub.do("GET", "/api/s/"+tok+"/"+gID+"/original", nil, 200)
	other := c.do("GET", "/api/photos/timeline?q=d1", nil, 200)["assets"].([]any)[0].(map[string]any)["id"].(string)
	pub.do("GET", "/api/s/"+tok+"/"+other+"/original", nil, 404)
	pub.do("GET", "/s/"+tok, nil, 200)
	if n := len(c.do("GET", "/api/shares", nil, 200)["list"].([]any)); n != 1 {
		t.Fatalf("shares: %d", n)
	}
	c.do("DELETE", "/api/shares/"+tok, nil, 204)
	pub.do("GET", "/api/s/"+tok, nil, 404)
	// A preview-only link serves the thumbnail in place of the full-resolution original.
	view := c.do("POST", "/api/shares", map[string]any{"ids": []string{gID}, "allowDownload": false}, 201)["token"].(string)
	raw := func(p string) []byte {
		res, err := http.Get(ts.URL + p)
		if err != nil || res.StatusCode != 200 {
			t.Fatalf("GET %s: %v %v", p, err, res)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		return b
	}
	if !bytes.Equal(raw("/api/s/"+view+"/"+gID+"/original"), raw("/api/s/"+view+"/"+gID+"/thumb")) {
		t.Fatal("preview-only link handed out the original photo")
	}
	c.do("DELETE", "/api/shares/"+view, nil, 204)
	albumShare := c.do("POST", "/api/shares", map[string]any{"albumId": album}, 201)["token"].(string)
	if got := pub.do("GET", "/api/s/"+albumShare, nil, 200); got["title"] != "Trip" {
		t.Fatalf("album share: %v", got)
	}

	// Non-admins can't administer, and albums are private.
	kidID := c.do("POST", "/api/admin/users", map[string]any{"username": "kid", "password": "kidpassword"}, 201)["id"].(string)
	kid := &client{t: t, base: ts.URL}
	kid.token = kid.do("POST", "/api/login", map[string]string{"username": "kid", "password": "kidpassword"}, 200)["token"].(string)
	kid.do("GET", "/api/admin/system", nil, 403)
	kid.do("GET", "/api/albums/"+album, nil, 404)
	kid.do("POST", "/api/shares", map[string]any{"albumId": album}, 404)

	// Libraries are private to their owner (admins, for one made without an owner) until shared.
	members := "/api/libraries/" + lib + "/members"
	if l := kid.do("GET", "/api/libraries", nil, 200)["list"].([]any); len(l) != 0 {
		t.Fatalf("kid sees libraries: %v", l)
	}
	kid.do("GET", "/api/files?lib="+lib, nil, 404)
	kid.do("GET", "/api/photos/"+assetID, nil, 404)
	kid.do("GET", "/api/photos/"+gID+"/info", nil, 404)
	kid.do("GET", "/api/people/"+mom, nil, 404)
	kid.do("PUT", "/api/faces/"+faceID, map[string]string{"name": "x"}, 404)
	kid.do("GET", "/api/photos/months", nil, 200)
	if tl := kid.do("GET", "/api/photos/timeline", nil, 200)["assets"].([]any); len(tl) != 0 {
		t.Fatalf("kid's timeline: %d photos", len(tl))
	}
	kid.do("GET", members, nil, 404)
	// People span libraries: renaming one needs at least one of their photos in view.
	var person string
	if err := s.db.QueryRow(ctx, `WITH p AS (INSERT INTO people DEFAULT VALUES RETURNING id)
		INSERT INTO faces (asset_id, person_id, box, embedding) SELECT $1, id, '{0,0,1,1}', '{0}' FROM p RETURNING person_id::text`, assetID).Scan(&person); err != nil {
		t.Fatal(err)
	}
	kid.do("PUT", "/api/people/"+person, map[string]string{"name": "x"}, 404)
	// View access: browse, star and favorite, but change nothing and manage nobody.
	c.do("PUT", members, map[string]any{"username": "kid"}, 204)
	if l := kid.do("GET", "/api/libraries", nil, 200)["list"].([]any); len(l) != 1 || l[0].(map[string]any)["role"] != "view" {
		t.Fatalf("kid's libraries: %v", l)
	}
	kid.do("GET", "/api/files?lib="+lib, nil, 200)
	kid.do("GET", "/api/photos/"+assetID, nil, 200)
	kid.do("PUT", "/api/photos/"+assetID+"/favorite", nil, 204)
	kid.do("PUT", "/api/people/"+person, map[string]string{"name": "x"}, 204)
	kid.do("POST", "/api/files/mkdir", map[string]string{"lib": lib, "path": "kid"}, 403)
	kid.do("DELETE", "/api/photos/"+assetID, nil, 403)
	kid.do("PUT", members, map[string]any{"username": "kid", "canEdit": true}, 403)
	// Edit access: changes and links allowed; the owner sees who's in.
	c.do("PUT", members, map[string]any{"username": "kid", "canEdit": true}, 204)
	kid.do("POST", "/api/files/mkdir", map[string]string{"lib": lib, "path": "kid"}, 204)
	kidLink := kid.do("POST", "/api/shares", map[string]any{"lib": lib, "path": "kid"}, 201)["token"].(string)
	pub.do("GET", "/api/s/"+kidLink, nil, 200)
	if m := c.do("GET", members, nil, 200)["members"].([]any); len(m) != 1 || m[0].(map[string]any)["canEdit"] != true {
		t.Fatalf("members: %v", m)
	}
	// Taking access away closes everything, including the links they made.
	c.do("DELETE", members+"/"+kidID, nil, 204)
	kid.do("GET", "/api/files?lib="+lib, nil, 404)
	pub.do("GET", "/api/s/"+kidLink, nil, 404)

	// Shared albums: members view and add; only the owner removes or manages; a member can leave.
	if u := c.do("GET", "/api/users", nil, 200)["list"].([]any); len(u) != 1 || u[0] != "kid" {
		t.Fatalf("directory: %v", u)
	}
	c.do("POST", "/api/albums/"+album+"/members", map[string]string{"username": "nobody"}, 404)
	c.do("POST", "/api/albums/"+album+"/members", map[string]string{"username": "kid"}, 204)
	if al := kid.do("GET", "/api/albums/"+album, nil, 200); al["mine"] != false || al["owner"] != "admin" {
		t.Fatalf("member view: %v", al)
	}
	kid.do("POST", "/api/albums/"+album+"/assets", map[string]any{"ids": []string{gID}}, 204)
	// kid has no access to gID's library any more, so it isn't added; the owner's own photo records who added it.
	if by := c.do("GET", "/api/albums/"+album, nil, 200)["addedBy"].(map[string]any); by[gID] != nil || by[assetID] != "admin" {
		t.Fatalf("album addedBy: %v", by)
	}
	kid.do("DELETE", "/api/albums/"+album+"/assets/"+gID, nil, 403)
	kid.do("POST", "/api/albums/"+album+"/members", map[string]string{"username": "admin"}, 403)
	if l := kid.do("GET", "/api/albums", nil, 200)["list"].([]any); len(l) != 1 || l[0].(map[string]any)["shared"] != true || fmt.Sprint(l[0].(map[string]any)["members"]) != "[kid]" {
		t.Fatalf("member album list: %v", l)
	}
	kid.do("DELETE", "/api/albums/"+album, nil, 204) // leaves, doesn't delete
	kid.do("GET", "/api/albums/"+album, nil, 404)
	c.do("GET", "/api/albums/"+album, nil, 200)

	// Backup devices: the server applies the device's path rule and remembers what was sent.
	dev := "/api/backup/devices/6f1c2a52-6a43-4c63-9a52-2f4a0d1b7c11"
	c.do("PUT", dev, map[string]any{"name": "a/b", "platform": "android"}, 400)
	d := c.do("PUT", dev, map[string]any{"name": "小明的 Pixel", "platform": "android", "library": lib, "byMonth": true, "rename": true}, 200)
	if d["defaultFolder"] != "手機備份/小明的 Pixel" {
		t.Fatalf("device: %v", d)
	}
	kid.do("GET", dev, nil, 404)
	kid.do("PUT", dev, map[string]any{"name": "steal"}, 403)
	up := func(source, name string, body []byte, want int) map[string]any {
		t.Helper()
		req, _ := http.NewRequest("PUT", c.base+dev+"/upload?source="+source+"&name="+name, bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+c.token)
		req.Header.Set("X-Taken", "2026-11-26T09:54:12+08:00")
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		var out map[string]any
		json.NewDecoder(res.Body).Decode(&out)
		if res.StatusCode != want {
			t.Fatalf("backup upload %s: %d %v", name, res.StatusCode, out)
		}
		return out
	}
	p1, p2 := jpegBytes(t, color.RGBA{1, 2, 3, 255}), jpegBytes(t, color.RGBA{200, 100, 50, 255})
	if r := up("ms:1", "PXL_1.jpg", p1, 201); r["path"] != "手機備份/小明的 Pixel/2026/11/IMG_20261126_095412.jpg" {
		t.Fatalf("backup path: %v", r)
	}
	if r := up("ms:2", "PXL_2.jpg", p2, 201); r["path"] != "手機備份/小明的 Pixel/2026/11/IMG_20261126_095412_1.jpg" {
		t.Fatalf("same second, different file: %v", r)
	}
	if r := up("ms:1", "PXL_1.jpg", p1, 200); r["skipped"] != true {
		t.Fatalf("re-upload: %v", r)
	}
	// Same second and same size but different bytes must not be taken for the same photo.
	up("ms:4", "a.jpg", []byte("AAAA"), 201)
	if r := up("ms:5", "b.jpg", []byte("BBBB"), 201); r["path"] != "手機備份/小明的 Pixel/2026/11/IMG_20261126_095412_3.jpg" {
		t.Fatalf("same size, different content: %v", r)
	}
	if r := up("ms:6", "c.jpg", []byte("AAAA"), 200); r["path"] != "手機備份/小明的 Pixel/2026/11/IMG_20261126_095412_2.jpg" {
		t.Fatalf("same content from another source: %v", r)
	}
	chk := c.do("POST", dev+"/check", map[string]any{"items": []map[string]any{{"source": "ms:1", "size": len(p1)}, {"source": "ms:1", "size": 1}, {"source": "ms:9", "size": len(p1)}}}, 200)
	if fmt.Sprint(chk["done"]) != "[true false false]" {
		t.Fatalf("check: %v", chk)
	}
	c.do("PUT", dev, map[string]any{"name": "小明的 Pixel", "platform": "android", "library": lib, "folder": "/Phones/Ming/", "byMonth": false, "rename": false}, 200)
	if r := up("ms:3", "PXL_3.jpg", jpegBytes(t, color.RGBA{9, 8, 7, 255}), 201); r["path"] != "Phones/Ming/PXL_3.jpg" {
		t.Fatalf("custom folder: %v", r)
	}
	if l := c.do("GET", "/api/backup/devices", nil, 200)["list"].([]any); len(l) != 1 || l[0].(map[string]any)["items"].(float64) != 6 {
		t.Fatalf("devices: %v", l)
	}
	// The same bytes already in the library under another name and folder (another app's backup) are not kept twice.
	drain(t, s)
	if r := up("ms:7", "copy-of-1.jpg", p1, 200); r["skipped"] != true || r["path"] != "手機備份/小明的 Pixel/2026/11/IMG_20261126_095412.jpg" {
		t.Fatalf("same photo under another name: %v", r)
	}
	c.do("GET", "/api/files/stat?lib="+lib+"&path=Phones/Ming/copy-of-1.jpg", nil, 404)
	// Both sources name the one indexed asset, so the app can tell this device has it.
	chk = c.do("POST", dev+"/check", map[string]any{"items": []map[string]any{{"source": "ms:1", "size": len(p1)}, {"source": "ms:7", "size": len(p1)}}}, 200)
	if ids := chk["assets"].([]any); fmt.Sprint(chk["done"]) != "[true true]" || ids[0] == "" || ids[0] != ids[1] {
		t.Fatalf("check assets: %v", chk)
	}
	digest := func(content string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(content))) }
	checkRevision := func(verify bool, sha, want string) {
		t.Helper()
		r := c.do("POST", dev+"/check", map[string]any{"verify": verify, "items": []map[string]any{
			{"source": "ms:4", "size": 4, "sha256": sha},
		}}, 200)
		if r["contentChecked"] != true || r["verified"] != verify || fmt.Sprint(r["done"]) != want {
			t.Fatalf("backup revision check: %v, want %s", r, want)
		}
	}
	checkRevision(false, digest("AAAA"), "[true]")
	checkRevision(false, digest("CCCC"), "[false]")
	checkRevision(true, digest("AAAA"), "[true]")
	receiptFile := filepath.Join(dir, "手機備份", "小明的 Pixel", "2026", "11", "IMG_20261126_095412_2.jpg")
	if err := os.WriteFile(receiptFile, []byte("CCCC"), 0o644); err != nil {
		t.Fatal(err)
	}
	checkRevision(true, digest("AAAA"), "[false]")
	if err := os.Remove(receiptFile); err != nil {
		t.Fatal(err)
	}
	checkRevision(false, digest("AAAA"), "[false]")
	c.do("DELETE", dev, nil, 204)
	c.do("GET", "/api/files/stat?lib="+lib+"&path=Phones/Ming/PXL_3.jpg", nil, 200) // forgetting a device keeps its files

	sys := c.do("GET", "/api/admin/system", nil, 200)
	if sys["jobs"].(map[string]any)["failed"].(float64) != 0 {
		t.Fatalf("failed jobs: %v", c.do("GET", "/api/admin/jobs", nil, 200))
	}
	c.do("POST", "/api/logout", nil, 204)
	c.do("GET", "/api/me", nil, 401)
}

// testDrive covers the web drive: keep-both uploads, stars that follow moves, search, recent,
// copies, trash restore, zip, cookie reads and file share links. Uses text files so the
// photo counts in TestEndToEnd stay put.
func testDrive(t *testing.T, s *Server, c *client, lib, dir string) {
	t.Helper()
	q := "?lib=" + lib
	c.do("PUT", "/api/files/upload"+q+"&path=docs/plan.txt", []byte("v1"), 201)
	if p := c.do("PUT", "/api/files/upload"+q+"&path=docs/plan.txt&rename=1", []byte("v2"), 201)["path"]; p != "docs/plan (2).txt" {
		t.Fatalf("keep both: %v", p)
	}
	entries := func(path string) []map[string]any {
		t.Helper()
		var out []map[string]any
		for _, e := range c.do("GET", path, nil, 200)["entries"].([]any) {
			out = append(out, e.(map[string]any))
		}
		return out
	}

	// Stars follow a folder move and show up in listings.
	c.do("PUT", "/api/files/starred", map[string]string{"lib": lib, "path": "docs/plan.txt"}, 204)
	c.do("PUT", "/api/files/starred", map[string]string{"lib": lib, "path": "nope.txt"}, 404)
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "docs", "to": "papers"}, 204)
	if st := entries("/api/files/starred"); len(st) != 1 || st[0]["path"] != "papers/plan.txt" || st[0]["starred"] != true {
		t.Fatalf("starred after move: %v", st)
	}
	if ls := entries("/api/files" + q + "&path=papers"); len(ls) != 2 || ls[0]["starred"] != nil || ls[1]["starred"] != true {
		t.Fatalf("listing stars: %v", ls)
	}

	// Search is case-insensitive and skips the trash; recent lists files only, newest first.
	if n := len(entries("/api/files/search?q=PLAN")); n != 2 {
		t.Fatalf("search: %d", n)
	}
	c.do("GET", "/api/files/search?q=", nil, 400)
	// The index follows the move, needs every word, takes % and _ literally, and a rebuild
	// picks up files written outside Neko.
	if es := entries("/api/files/search?q=docs"); len(es) != 0 {
		t.Fatalf("old folder still indexed: %v", es)
	}
	if es := entries("/api/files/search?q=(2)+PLAN"); len(es) != 1 || es[0]["path"] != "papers/plan (2).txt" {
		t.Fatalf("two words: %v", es)
	}
	os.WriteFile(filepath.Join(dir, "outside 50%.txt"), []byte("x"), 0o644)
	if es := entries("/api/files/search?q=50%25"); len(es) != 0 {
		t.Fatalf("indexed before a rebuild: %v", es)
	}
	l, _ := s.library(context.Background(), lib)
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	if es := entries("/api/files/search?q=50%25"); len(es) != 1 || es[0]["path"] != "outside 50%.txt" {
		t.Fatalf("after rebuild: %v", es)
	}
	if es := entries("/api/files/search?q=5_"); len(es) != 0 {
		t.Fatalf("_ as wildcard: %v", es)
	}
	os.WriteFile(filepath.Join(dir, "outside 50%.txt"), []byte("xyz"), 0o644)
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	if es := entries("/api/files/search?q=50%25"); len(es) != 1 || es[0]["size"] != float64(3) {
		t.Fatalf("changed file: %v", es)
	}
	os.Remove(filepath.Join(dir, "outside 50%.txt"))
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	if es := entries("/api/files/search?q=50%25"); len(es) != 0 {
		t.Fatalf("removed file still indexed: %v", es)
	}
	// The NAS's own folders stay out of the index, like the scans leave them out.
	for _, junk := range []string{"@eaDir/plan.txt/SYNOFILE_THUMB_M.jpg", "#recycle/old plan.txt", ".git/plan.pack"} {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(junk)), 0o755)
		os.WriteFile(filepath.Join(dir, junk), []byte("x"), 0o644)
	}
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{"SYNOFILE", "old+plan", "plan.pack", "eaDir", "recycle"} {
		if es := entries("/api/files/search?q=" + q); len(es) != 0 {
			t.Fatalf("NAS folder indexed (%s): %v", q, es)
		}
	}
	for _, junk := range []string{"@eaDir", "#recycle", ".git"} {
		os.RemoveAll(filepath.Join(dir, junk))
	}
	// Names that sort around "/" merge with the stored rows without spurious changes.
	for _, name := range []string{"order/a/x.txt", "order/a-b.txt", "order/a.txt", "order/a0/y.txt"} {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(name)), 0o755)
		os.WriteFile(filepath.Join(dir, name), []byte("x"), 0o644)
	}
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	if changed, err := s.reindexChanged(context.Background(), l); err != nil || changed {
		t.Fatalf("unchanged library rewritten: %v %v", changed, err)
	}
	if n := len(entries("/api/files/search?q=order")); n != 1 {
		t.Fatalf("order folder: %d rows", n)
	}
	os.RemoveAll(filepath.Join(dir, "order"))
	// New rows bigger than one batch land whole, each batch committed on its own.
	defer func(n int) { indexBatch = n }(indexBatch)
	indexBatch = 2
	batch := []string{"batch a.txt", "batch b.txt", "batch c.txt", "batch d.txt", "batch e.txt"}
	for _, name := range batch {
		os.WriteFile(filepath.Join(dir, name), []byte("x"), 0o644)
	}
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	if n := len(entries("/api/files/search?q=batch")); n != len(batch) {
		t.Fatalf("batched index: %d of %d files", n, len(batch))
	}
	for _, name := range batch {
		os.Remove(filepath.Join(dir, name))
	}
	if err := s.reindex(context.Background(), l); err != nil {
		t.Fatal(err)
	}
	// A library that reads as empty (an unmounted disk) keeps its index.
	empty := t.TempDir()
	if err := s.reindex(context.Background(), Library{ID: lib, Path: empty}); err != nil {
		t.Fatal(err)
	}
	if n := len(entries("/api/files/search?q=PLAN")); n != 2 {
		t.Fatalf("empty mount wiped the index: %d", n)
	}
	if rc := entries("/api/files/recent"); len(rc) == 0 || rc[0]["dir"] != false || strings.HasPrefix(rc[0]["path"].(string), ".neko") {
		t.Fatalf("recent: %v", rc)
	}

	// Copies sit next to the original.
	if p := c.do("POST", "/api/files/copy", map[string]string{"lib": lib, "path": "papers/plan.txt"}, 201)["path"]; p != "papers/plan 的副本.txt" {
		t.Fatalf("copy: %v", p)
	}
	c.do("POST", "/api/files/copy", map[string]string{"lib": lib, "path": "."}, 400)

	// Trash: restore puts it back where it was, keeps the star, refuses to overwrite.
	// Delete answers with the trash path, which is what the web's undo restores.
	trashed := c.do("DELETE", "/api/files"+q+"&path=papers/plan.txt", nil, 200)["trash"]
	var item map[string]any
	for _, e := range entries("/api/files/trash") {
		if e["from"] == "papers/plan.txt" {
			item = e
		}
	}
	if item == nil || item["name"] != "plan.txt" || item["path"] != trashed {
		t.Fatalf("trash item: %v (delete said %v)", item, trashed)
	}
	c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": "papers/plan.txt"}, 400)
	c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": item["path"].(string)}, 200)
	if b, err := os.ReadFile(filepath.Join(dir, "papers", "plan.txt")); err != nil || string(b) != "v1" {
		t.Fatalf("restored file: %q %v", b, err)
	}
	if len(entries("/api/files/starred")) != 1 {
		t.Fatal("restore lost the star")
	}
	c.do("DELETE", "/api/files"+q+"&path=papers/plan.txt", nil, 200)
	c.do("PUT", "/api/files/upload"+q+"&path=papers/plan.txt", []byte("v3"), 201)
	for _, e := range entries("/api/files/trash") {
		if e["from"] == "papers/plan.txt" {
			c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": e["path"].(string)}, 409)
		}
	}

	// Raw GETs: zip contents, and the cookie the web app uses for <img> and downloads.
	get := func(path string, auth func(*http.Request)) *http.Response {
		t.Helper()
		req, _ := http.NewRequest("GET", c.base+path, nil)
		auth(req)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		return res
	}
	bearer := func(req *http.Request) { req.Header.Set("Authorization", "Bearer "+c.token) }
	res := get("/api/files/zip"+q+"&path=papers", bearer)
	body, _ := io.ReadAll(res.Body)
	res.Body.Close()
	zr, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil {
		t.Fatalf("zip: %v (%d %s)", err, res.StatusCode, body)
	}
	names := map[string]bool{}
	for _, f := range zr.File {
		names[f.Name] = true
	}
	if !names["papers/plan.txt"] || !names["papers/plan (2).txt"] || len(names) != 4 {
		t.Fatalf("zip entries: %v", names)
	}
	c.do("GET", "/api/files/zip"+q+"&path=missing", nil, 404)

	res = get("/api/me", bearer)
	res.Body.Close()
	var cookie *http.Cookie
	for _, ck := range res.Cookies() {
		if ck.Name == sessionCookie {
			cookie = ck
		}
	}
	if cookie == nil || !cookie.HttpOnly || cookie.SameSite != http.SameSiteStrictMode {
		t.Fatalf("session cookie: %+v", cookie)
	}
	withCookie := func(req *http.Request) { req.AddCookie(cookie) }
	if res := get("/api/files/download"+q+"&path=papers/plan.txt&inline=1", withCookie); res.StatusCode != 200 || res.Header.Get("Content-Security-Policy") != "sandbox" {
		t.Fatalf("cookie inline download: %d %v", res.StatusCode, res.Header)
	}
	req, _ := http.NewRequest("POST", c.base+"/api/files/mkdir", strings.NewReader(`{"lib":"`+lib+`","path":"x"}`))
	req.AddCookie(cookie)
	if res, _ := http.DefaultClient.Do(req); res.StatusCode != 401 {
		t.Fatalf("cookie must not authorize writes: %d", res.StatusCode)
	}

	// File share links: a folder, browsable and downloadable, confined to itself.
	c.do("POST", "/api/shares", map[string]any{"lib": lib, "path": "/"}, 400)
	tok := c.do("POST", "/api/shares", map[string]any{"lib": lib, "path": "papers"}, 201)["token"].(string)
	pub := &client{t: t, base: c.base}
	sh := pub.do("GET", "/api/s/"+tok, nil, 200)
	if sh["title"] != "papers" || len(sh["entries"].([]any)) != 3 || sh["entries"].([]any)[0].(map[string]any)["path"] != "plan (2).txt" {
		t.Fatalf("public folder: %v", sh)
	}
	pub.do("GET", "/api/s/"+tok+"/file?path=plan.txt", nil, 200)
	pub.do("GET", "/api/s/"+tok+"/file?path=..%2Fnotes.txt", nil, 404)
	pub.do("GET", "/api/s/"+tok+"/zip", nil, 200)
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "papers", "to": "archive"}, 204)
	pub.do("GET", "/api/s/"+tok+"/file?path=plan.txt", nil, 200) // the link followed the move
	if sl := c.do("GET", "/api/shares", nil, 200)["list"].([]any); sl[0].(map[string]any)["file"] != "archive" {
		t.Fatalf("share list: %v", sl)
	}
	// A trashed item's link sleeps, a new file with the old name doesn't inherit it, restore wakes it.
	inTrash := c.do("DELETE", "/api/files"+q+"&path=archive", nil, 200)["trash"].(string)
	c.do("POST", "/api/files/mkdir", map[string]string{"lib": lib, "path": "archive"}, 204)
	pub.do("GET", "/api/s/"+tok, nil, 404)
	c.do("DELETE", "/api/files"+q+"&path=archive", nil, 200)
	c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": inTrash}, 200)
	pub.do("GET", "/api/s/"+tok+"/file?path=plan.txt", nil, 200)
	// The link is confined to its folder even through a symlink that stays inside the library.
	if err := os.Symlink(filepath.Join(dir, "notes.txt"), filepath.Join(dir, "archive", "out.txt")); err == nil {
		pub.do("GET", "/api/s/"+tok+"/file?path=out.txt", nil, 404)
		os.Remove(filepath.Join(dir, "archive", "out.txt"))
	} else {
		t.Logf("symlink check skipped: %v", err)
	}
	c.do("DELETE", "/api/shares/"+tok, nil, 204)
	// Neko's own folders can't be moved into or out of.
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "archive/plan.txt", "to": ".neko-versions/x"}, 400)

	// Overwriting keeps the old copy; restoring a version swaps it back without losing the newer one,
	// and the history follows the file through a move and the trash.
	c.do("PUT", "/api/files/upload"+q+"&path=archive/plan.txt&overwrite=1", []byte("v4"), 201)
	vers := entries("/api/files/versions" + q + "&path=archive/plan.txt")
	if len(vers) != 1 || vers[0]["size"] != float64(2) {
		t.Fatalf("versions: %v", vers)
	}
	c.do("POST", "/api/files/versions/restore", map[string]string{"lib": lib, "path": "archive/plan.txt", "version": "papers/plan.txt"}, 400)
	c.do("POST", "/api/files/versions/restore", map[string]string{"lib": lib, "path": "archive/plan.txt", "version": vers[0]["path"].(string)}, 200)
	if b, _ := os.ReadFile(filepath.Join(dir, "archive", "plan.txt")); string(b) != "v3" {
		t.Fatalf("restored version: %q", b)
	}
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "archive/plan.txt", "to": "archive/plan-moved.txt"}, 204)
	gone := c.do("DELETE", "/api/files"+q+"&path=archive/plan-moved.txt", nil, 200)["trash"].(string)
	c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": gone}, 200)
	if vers := entries("/api/files/versions" + q + "&path=archive/plan-moved.txt"); len(vers) != 1 {
		t.Fatalf("versions after move and trash: %v", vers)
	}
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "archive/plan-moved.txt", "to": "archive/plan.txt"}, 204)

	// A move whose database half fails is undone on disk too.
	root, _ := os.OpenRoot(dir)
	err = s.relocate(context.Background(), root, lib, "archive/plan.txt", "archive/x.txt", func(pgx.Tx) error { return errors.New("db down") })
	root.Close()
	if _, serr := os.Stat(filepath.Join(dir, "archive", "plan.txt")); err == nil || serr != nil {
		t.Fatalf("relocate rollback: %v, %v", err, serr)
	}

	// Folders copy whole, with their contents.
	if p := c.do("POST", "/api/files/copy", map[string]string{"lib": lib, "path": "archive"}, 201)["path"]; p != "archive 的副本" {
		t.Fatalf("folder copy: %v", p)
	}
	if b, err := os.ReadFile(filepath.Join(dir, "archive 的副本", "plan.txt")); err != nil || string(b) != "v3" {
		t.Fatalf("folder copy contents: %q %v", b, err)
	}

	// Trash older than trashDays is purged; newer items stay.
	old := c.do("DELETE", "/api/files"+q+"&path="+url.QueryEscape("archive 的副本"), nil, 200)["trash"].(string)
	before := len(entries("/api/files/trash"))
	if es := entries("/api/files/search?q=" + url.QueryEscape("archive 的副本")); len(es) != 0 {
		t.Fatalf("trash in search: %v", es)
	}
	s.db.Exec(context.Background(), `UPDATE trash_files SET deleted_at = now() - interval '31 days' WHERE trash_path = $1`, old)
	if err := s.purgeTrash(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, filepath.FromSlash(old))); !os.IsNotExist(err) || len(entries("/api/files/trash")) != before-1 {
		t.Fatalf("purge: %v, %d left of %d", err, len(entries("/api/files/trash")), before)
	}

	// Emptying the trash removes Drive's items for good.
	c.do("DELETE", "/api/files/trash", nil, 204)
	if n := len(entries("/api/files/trash")); n != 0 {
		t.Fatalf("trash after empty: %d", n)
	}

	// A file too large for one request through a proxy arrives in chunks; a chunk sent again
	// after a cut connection replaces the partial copy, and a gap is refused.
	part := "/api/uploads/chunk-0123456789abcdef"
	c.do("PUT", "/api/uploads/short?offset=0", []byte("x"), 400)
	c.do("PUT", part+"?offset=0", []byte("big-"), 200)
	c.do("PUT", part+"?offset=9", []byte("x"), 409)
	c.do("PUT", part+"?offset=4", []byte("fi"), 200)
	if got := c.do("PUT", part+"?offset=4", []byte("file-"), 200)["size"]; got != float64(9) {
		t.Fatalf("staged size: %v", got)
	}
	c.do("PUT", "/api/files/upload"+q+"&path=chunks/big.txt&part=chunk-0123456789abcdef", []byte("end"), 201)
	if b, _ := os.ReadFile(filepath.Join(dir, "chunks", "big.txt")); string(b) != "big-file-end" {
		t.Fatalf("chunked upload: %q", b)
	}
	c.do("PUT", "/api/files/upload"+q+"&path=chunks/again.txt&part=chunk-0123456789abcdef", []byte("end"), 409) // used up
	c.do("DELETE", "/api/files"+q+"&path=chunks", nil, 200)
	c.do("DELETE", "/api/files/trash", nil, 204)
}

// With NEKO_WEB_URL the API forwards the web app to the web service and keeps the API itself.
func TestWebServiceProxy(t *testing.T) {
	files := webFiles()
	web := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Served-By", "web")
		files.ServeHTTP(w, r)
	}))
	defer web.Close()
	target, _ := url.Parse(web.URL)
	api := httptest.NewServer((&Server{cfg: Config{WebURL: target}}).routes())
	defer api.Close()

	res, err := http.Get(api.URL + "/")
	if err != nil {
		t.Fatal(err)
	}
	page, _ := io.ReadAll(res.Body)
	res.Body.Close()
	if res.StatusCode != 200 || !strings.Contains(string(page), "<html") || res.Header.Get("X-Served-By") != "web" || res.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("web app through the API: %d %q", res.StatusCode, page[:min(len(page), 80)])
	}
	web.Close() // the API must not depend on the web service
	res, err = http.Get(api.URL + "/api/nothing")
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if res.StatusCode != 404 {
		t.Fatalf("API route went to the web service: %d", res.StatusCode)
	}
}

func TestWalkIndexOrder(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"a/x", "a/y/z", "a-b", "a.txt", "a0/q", "b", ".neko/t", "@eaDir/s", ".nekoignore"} {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(name)), 0o755)
		os.WriteFile(filepath.Join(dir, name), []byte("x"), 0o644)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	var got []string
	walkIndex(root, ".", func(r fileRow) error { got = append(got, r.rel); return nil })
	want := []string{"a", "a-b", "a.txt", "a/x", "a/y", "a/y/z", "a0", "a0/q", "b"}
	if !slices.Equal(got, want) {
		t.Fatalf("walk order %v, want %v", got, want)
	}
	got = nil
	walkIndex(root, "a", func(r fileRow) error { got = append(got, r.rel); return nil })
	if !slices.Equal(got, []string{"a", "a/x", "a/y", "a/y/z"}) {
		t.Fatalf("subtree walk %v", got)
	}
}
