package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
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
	if al := c.do("GET", "/api/albums", nil, 200)["list"].([]any)[0].(map[string]any); al["from"] == nil || al["updatedAt"] == nil {
		t.Fatalf("album without dates: %v", al)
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
	c.do("POST", "/api/photos/"+bID+"/restore", nil, 204)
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
	if g := c.do("GET", "/api/photos/duplicates", nil, 200)["groups"].([]any); len(g) != 1 || len(g[0].([]any)) != 2 {
		t.Fatalf("duplicates: %v", g)
	}

	// Share links: public, limited to the shared photos, revocable.
	sh := c.do("POST", "/api/shares", map[string]any{"ids": []string{gID}, "title": "京都"}, 201)
	pub := &client{t: t, base: ts.URL}
	tok := sh["token"].(string)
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
	albumShare := c.do("POST", "/api/shares", map[string]any{"albumId": album}, 201)["token"].(string)
	if got := pub.do("GET", "/api/s/"+albumShare, nil, 200); got["title"] != "Trip" {
		t.Fatalf("album share: %v", got)
	}

	// Non-admins can browse but not administer.
	c.do("POST", "/api/admin/users", map[string]any{"username": "kid", "password": "kidpassword"}, 201)
	kid := &client{t: t, base: ts.URL}
	kid.token = kid.do("POST", "/api/login", map[string]string{"username": "kid", "password": "kidpassword"}, 200)["token"].(string)
	kid.do("GET", "/api/admin/system", nil, 403)
	kid.do("GET", "/api/files?lib="+lib, nil, 200)
	kid.do("GET", "/api/albums/"+album, nil, 404) // albums are private
	kid.do("POST", "/api/shares", map[string]any{"albumId": album}, 404)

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
	if r := up("ms:3", "PXL_3.jpg", jpegBytes(t, color.RGBA{9, 9, 9, 255}), 201); r["path"] != "Phones/Ming/PXL_3.jpg" {
		t.Fatalf("custom folder: %v", r)
	}
	if l := c.do("GET", "/api/backup/devices", nil, 200)["list"].([]any); len(l) != 1 || l[0].(map[string]any)["items"].(float64) != 6 {
		t.Fatalf("devices: %v", l)
	}
	c.do("DELETE", dev, nil, 204)
	c.do("GET", "/api/files/stat?lib="+lib+"&path=Phones/Ming/PXL_3.jpg", nil, 200) // forgetting a device keeps its files

	sys := c.do("GET", "/api/admin/system", nil, 200)
	if sys["jobs"].(map[string]any)["failed"].(float64) != 0 {
		t.Fatalf("failed jobs: %v", c.do("GET", "/api/admin/jobs", nil, 200))
	}
	c.do("POST", "/api/logout", nil, 204)
	c.do("GET", "/api/me", nil, 401)
}
