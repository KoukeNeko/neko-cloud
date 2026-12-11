package main

import (
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"testing"
	"time"
)

func TestParseProbe(t *testing.T) {
	// FLAC: tags on the format; a 24-bit stream and an attached cover.
	flac := []byte(`{"streams":[{"codec_type":"audio","codec_name":"flac","sample_rate":"96000","bits_per_raw_sample":"24"},
		{"codec_type":"video","codec_name":"mjpeg","disposition":{"attached_pic":1}}],
		"format":{"duration":"201.5","bit_rate":"2800000","tags":{"TITLE":"窗邊的午後","ARTIST":"青苔樂隊","ALBUM":"雨天的貓","track":"2/7","DATE":"2025-03-01","LYRICS-eng":"la la"}}}`)
	m := parseProbe(flac, "音樂/青苔樂隊/雨天的貓/02.flac")
	if m.Title != "窗邊的午後" || m.Artist != "青苔樂隊" || m.AlbumArtist != "青苔樂隊" || m.Album != "雨天的貓" || m.Track != 2 || m.Year != 2025 || m.Released != "2025-03-01" {
		t.Fatalf("flac tags: %+v", m)
	}
	if m.Codec != "FLAC" || m.BitDepth != 24 || m.SampleRate != 96000 || m.DurationMs != 201500 || !m.HasPic || m.Lyrics != "la la" || m.Bitrate != 2800 {
		t.Fatalf("flac stream: %+v", m)
	}
	// Opus keeps its comments on the stream; lossy codecs have no bit depth.
	opus := []byte(`{"streams":[{"codec_type":"audio","codec_name":"opus","sample_rate":"48000","bit_rate":"128000","tags":{"title":"Song","album_artist":"Various","artist":"Guest","album":"Mix","TRACKNUMBER":"5","DISCNUMBER":"2/2"}}],
		"format":{"duration":"60"}}`)
	m = parseProbe(opus, "a/b.opus")
	if m.AlbumArtist != "Various" || m.Artist != "Guest" || m.Track != 5 || m.Disc != 2 || m.Codec != "Opus" || m.BitDepth != 0 || m.Bitrate != 128 {
		t.Fatalf("opus: %+v", m)
	}
	// No tags at all: file and folder names, 16-bit PCM in a WAV.
	m = parseProbe([]byte(`{"streams":[{"codec_type":"audio","codec_name":"pcm_s16le","sample_rate":"44100","bits_per_sample":16}],"format":{}}`), "Live Tapes/Take 1.wav")
	if m.Title != "Take 1" || m.Album != "Live Tapes" || m.AlbumArtist != "未知的演出者" || m.Codec != "WAV" || m.BitDepth != 16 {
		t.Fatalf("untagged: %+v", m)
	}
	// Albums group by album artist + title, ignoring case.
	if groupID("Moss", "Rain") != groupID("moss", "RAIN") || groupID("Moss", "Rain") == groupID("Moss", "Rain 2") {
		t.Fatal("groupID")
	}
}

func TestMusicEndToEnd(t *testing.T) {
	dsn := os.Getenv("NEKO_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set NEKO_TEST_DATABASE_URL to a scratch database to run")
	}
	cfg := loadConfig()
	if _, err := exec.LookPath(cfg.FFmpeg); err != nil {
		t.Skip("ffmpeg not on PATH")
	}
	ctx := context.Background()
	cfg.DatabaseURL, cfg.DataDir, cfg.GeoNamesURL, cfg.MLURL = dsn, t.TempDir(), "off", ""
	s, err := openServer(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer s.db.Close()
	s.cfg.LyricsOnline = false // switched on below, against fake providers
	if _, err := s.db.Exec(ctx, `DROP SCHEMA public CASCADE; CREATE SCHEMA public;`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(ctx, schemaSQL); err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewServer(s.routes())
	defer ts.Close()
	c := &client{t: t, base: ts.URL}
	c.token = c.do("POST", "/api/setup", map[string]string{"username": "admin", "password": "correct horse"}, 200)["token"].(string)

	// Two tracks of one album (embedded cover on the first) plus a sidecar .lrc.
	dir := t.TempDir()
	alb := filepath.Join(dir, "音樂", "Moss", "Rain")
	os.MkdirAll(alb, 0o755)
	tone := func(name, title string, n int, cover bool) {
		args := []string{"-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=3"}
		if cover {
			args = append(args, "-f", "lavfi", "-i", "color=c=red:s=64x64:d=1", "-map", "0:a", "-map", "1:v", "-frames:v", "1", "-disposition:v", "attached_pic")
		}
		args = append(args, "-metadata", "title="+title, "-metadata", "artist=Moss", "-metadata", "album=Rain",
			"-metadata", "track="+string(rune('0'+n)), "-metadata", "date=2025", filepath.Join(alb, name))
		if out, err := exec.Command(cfg.FFmpeg, args...).CombinedOutput(); err != nil {
			t.Fatalf("ffmpeg: %v %s", err, out)
		}
	}
	tone("02 B.flac", "Second", 2, false)
	tone("01 A.flac", "First", 1, true)
	os.WriteFile(filepath.Join(alb, "01 A.lrc"), []byte("[00:00.50]hello\n[00:01.80]world\n"), 0o644)
	lib := c.do("POST", "/api/admin/libraries", map[string]any{"name": "Home", "path": dir, "photos": true}, 201)["id"].(string)
	drain(t, s)

	sum := c.do("GET", "/api/music", nil, 200)
	if sum["albums"] != 1.0 || sum["tracks"] != 2.0 || sum["pending"] != 0.0 || sum["scanning"] != false || sum["source"] != "Home / 音樂" || sum["uploadDir"] != "音樂" {
		t.Fatalf("summary: %v", sum)
	}
	albums := c.do("GET", "/api/music/albums", nil, 200)["list"].([]any)
	al := albums[0].(map[string]any)
	if len(albums) != 1 || al["title"] != "Rain" || al["tracks"] != 2.0 || al["codec"] != "FLAC" || al["coverId"] == nil || al["year"] != 2025.0 {
		t.Fatalf("albums: %v", albums)
	}
	detail := c.do("GET", "/api/music/albums/"+al["id"].(string), nil, 200)["tracks"].([]any)
	first := detail[0].(map[string]any)
	if len(detail) != 2 || first["title"] != "First" || first["file"] != "01 A.flac" || detail[1].(map[string]any)["title"] != "Second" {
		t.Fatalf("album tracks out of order: %v", detail)
	}
	id, second := first["id"].(string), detail[1].(map[string]any)["id"].(string)
	c.do("GET", "/api/music/tracks/"+id+"/cover", nil, 200)
	c.do("GET", "/api/music/tracks/"+second+"/cover", nil, 404)
	if ly := c.do("GET", "/api/music/tracks/"+id+"/lyrics", nil, 200); ly["synced"] != true {
		t.Fatalf("lyrics: %v", ly)
	}
	// Online lyrics, from fake providers. KuGou lists a live take of "First" (wrong length) before the
	// real one, which is word-synced with a translation and beats the line-synced .lrc. "Second" has no
	// lyrics of its own; LRCLIB's exact lookup misses and its search finds it.
	hits := map[string]int{}
	var hitsMu sync.Mutex
	fake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hitsMu.Lock()
		hits[r.URL.Path]++
		hitsMu.Unlock()
		q := r.URL.Query()
		switch r.URL.Path {
		case "/kugou/search":
			if q.Get("keyword") == "Moss First" {
				writeJSON(w, 200, map[string]any{"candidates": []map[string]any{
					{"id": "9", "accesskey": "k", "song": "First", "singer": "Moss", "duration": 9000},
					{"id": "1", "accesskey": "k", "song": "First (Album Ver.)", "singer": "Moss", "duration": 31000},
				}})
				return
			}
			writeJSON(w, 200, map[string]any{"candidates": []any{}})
		case "/kugou/download":
			lang := base64.StdEncoding.EncodeToString([]byte(`{"content":[{"type":1,"lyricContent":[["你好"]]}]}`))
			word := "lo" // the live take's lines differ, so it isn't dropped as a repeat
			if q.Get("id") == "9" {
				word = "lo!"
			}
			writeJSON(w, 200, map[string]any{"content": encodeKRC("[language:" + lang + "]\n[500,1000]<0,400,0>hel<400,600,0>" + word + "\n")})
		case "/kugou/songs":
			writeJSON(w, 200, map[string]any{"data": map[string]any{"info": []any{}}})
		case "/qq/search":
			writeJSON(w, 200, map[string]any{"data": map[string]any{"song": map[string]any{"list": []any{}}}})
		case "/netease/search":
			writeJSON(w, 200, map[string]any{"result": map[string]any{"songs": []any{}}})
		case "/lrclib/get":
			http.NotFound(w, r)
		case "/lrclib/search":
			writeJSON(w, 200, []map[string]any{
				{"trackName": "First", "artistName": "Moss", "duration": 30.0, "syncedLyrics": "[00:00.50]another line"},
				{"trackName": "First", "artistName": "Moss", "albumName": "Live at Budokan", "duration": 95.0, "syncedLyrics": "[00:20.00]live line"},
				{"trackName": "Second", "artistName": "Moss", "duration": 30.0, "syncedLyrics": "[00:00.50]second line"},
			})
		}
	}))
	defer fake.Close()
	saved := []string{kugouSearchURL, kugouDownloadURL, neteaseSearchURL, neteaseLyricURL, lrclibURL, qqSearchURL, qqLyricURL, kugouSongsURL}
	kugouSearchURL, kugouDownloadURL, neteaseSearchURL, neteaseLyricURL, lrclibURL = fake.URL+"/kugou/search", fake.URL+"/kugou/download", fake.URL+"/netease/search", fake.URL+"/netease/lyric", fake.URL+"/lrclib"
	qqSearchURL, qqLyricURL, kugouSongsURL = fake.URL+"/qq/search", fake.URL+"/qq/lyric", fake.URL+"/kugou/songs"
	defer func() {
		kugouSearchURL, kugouDownloadURL, neteaseSearchURL, neteaseLyricURL, lrclibURL = saved[0], saved[1], saved[2], saved[3], saved[4]
		qqSearchURL, qqLyricURL, kugouSongsURL = saved[5], saved[6], saved[7]
	}()
	s.cfg.LyricsOnline = true
	s.db.Exec(ctx, `UPDATE tracks SET duration_ms = 30000`) // song-like lengths, so the live take (9s) is too far off
	quick := c.do("GET", "/api/music/tracks/"+id+"/lyrics?quick=1&sources=1", nil, 200)
	if quick["quick"] != true || quick["source"] != "local" || len(hits) != 0 {
		t.Fatalf("quick lyrics should return local lyrics without calling providers: %v (calls %v)", quick, hits)
	}
	ly := c.do("GET", "/api/music/tracks/"+id+"/lyrics?refresh=1", nil, 200)
	if lines, _ := ly["lines"].([]any); ly["source"] != "kugou" || ly["words"] != true || len(lines) != 1 ||
		lines[0].(map[string]any)["tr"] != "你好" || len(lines[0].(map[string]any)["words"].([]any)) != 2 || ly["lyrics"] != "[00:00.50]hello\n" {
		t.Fatalf("online word lyrics: %v (provider calls %v)", ly, hits)
	}
	if ly["alternatives"] != nil {
		t.Fatalf("ordinary lyrics response unexpectedly returned alternatives: %v", ly)
	}
	// A database upgraded from the previous release has only the winning provider cached.
	if _, err := s.db.Exec(ctx, `UPDATE track_lyrics SET body = body - 'options' - 'asked' - 'partial' - 'takes' WHERE track_id=$1`, id); err != nil {
		t.Fatal(err)
	}
	beforeDiscovery := hits["/kugou/search"]
	quick = c.do("GET", "/api/music/tracks/"+id+"/lyrics?quick=1&sources=1", nil, 200)
	if quick["source"] != "kugou" || hits["/kugou/search"] != beforeDiscovery {
		t.Fatalf("quick lyrics should reuse the legacy cached winner: %v (calls %v)", quick, hits)
	}
	for range 2 {
		result := c.do("GET", "/api/music/tracks/"+id+"/lyrics?sources=1", nil, 200)
		alternatives, _ := result["alternatives"].([]any)
		if result["source"] != "kugou" || len(alternatives) != 2 ||
			alternatives[0].(map[string]any)["source"] != "local" || alternatives[1].(map[string]any)["source"] != "lrclib" {
			t.Fatalf("missing lyrics choices: %v", result)
		}
	}
	if hits["/kugou/search"] != beforeDiscovery+1 {
		t.Fatalf("legacy lyrics should be expanded once and then cached: %v", hits)
	}
	// takes=1 adds the takes of other lengths last (KuGou's 9 s one, LRCLIB's live one, with its
	// length and album).
	alternatives, _ := c.do("GET", "/api/music/tracks/"+id+"/lyrics?sources=1&takes=1", nil, 200)["alternatives"].([]any)
	if len(alternatives) != 4 {
		t.Fatalf("takes: %v", alternatives)
	}
	if kugou, live := alternatives[2].(map[string]any), alternatives[3].(map[string]any); kugou["duration"] != 9.0 ||
		live["duration"] != 95.0 || live["album"] != "Live at Budokan" || alternatives[0].(map[string]any)["duration"] != 30.0 {
		t.Fatalf("takes of other lengths: %v", alternatives)
	}
	before := hits["/lrclib/search"]
	for range 2 { // the second time comes from the cache
		if ly := c.do("GET", "/api/music/tracks/"+second+"/lyrics", nil, 200); ly["source"] != "lrclib" || ly["synced"] != true {
			t.Fatalf("lrclib lyrics: %v", ly)
		}
	}
	if hits["/lrclib/search"] != before+1 {
		t.Fatalf("lyrics not cached: %v", hits)
	}
	// Seeking: a Range request is answered with 206.
	req, _ := http.NewRequest("GET", ts.URL+"/api/music/tracks/"+id+"/stream", nil)
	req.Header.Set("Authorization", "Bearer "+c.token)
	req.Header.Set("Range", "bytes=10-99")
	res, err := http.DefaultClient.Do(req)
	if err != nil || res.StatusCode != 206 || res.ContentLength != 90 {
		t.Fatalf("range: %v %v", res, err)
	}
	res.Body.Close()
	if a := c.do("GET", "/api/music/artists", nil, 200)["list"].([]any); len(a) != 1 || a[0].(map[string]any)["albums"] != 1.0 {
		t.Fatalf("artists: %v", a)
	}
	// lib= narrows every list; the summary still names each library with music.
	if s := c.do("GET", "/api/music?lib="+lib, nil, 200); s["tracks"] != 2.0 || len(s["libraries"].([]any)) != 1 {
		t.Fatalf("summary for lib: %v", s)
	}
	other := "00000000-0000-0000-0000-000000000000"
	if s := c.do("GET", "/api/music?lib="+other+"&lib='x", nil, 200); s["tracks"] != 0.0 || s["libraries"].([]any)[0].(map[string]any)["tracks"] != 2.0 {
		t.Fatalf("summary for other lib: %v", s)
	}
	// A library with no music yet is still offered as a source.
	zed := c.do("POST", "/api/admin/libraries", map[string]any{"name": "Zed", "path": t.TempDir(), "photos": false}, 201)["id"].(string)
	if l := c.do("GET", "/api/music", nil, 200)["libraries"].([]any); len(l) != 2 || l[1].(map[string]any)["tracks"] != 0.0 {
		t.Fatalf("empty library not offered: %v", l)
	}
	if l := c.do("GET", "/api/music/tracks?lib="+other+"&lib="+lib, nil, 200)["list"].([]any); len(l) != 2 {
		t.Fatalf("tracks for two libs: %v", l)
	}
	if l := c.do("GET", "/api/music/albums?lib="+other, nil, 200)["list"].([]any); len(l) != 0 {
		t.Fatalf("albums for other lib: %v", l)
	}
	// The saved source choice narrows the lists that name no lib= of their own, and is reported back.
	c.do("PUT", "/api/music/sources", map[string]any{"libs": []string{zed, other}}, 204) // other is no library
	if s := c.do("GET", "/api/music", nil, 200); s["tracks"] != 0.0 || len(s["musicLibs"].([]any)) != 1 || s["musicLibs"].([]any)[0] != zed {
		t.Fatalf("summary from saved source: %v", s)
	}
	if l := c.do("GET", "/api/music/tracks", nil, 200)["list"].([]any); len(l) != 0 {
		t.Fatalf("tracks from saved source: %v", l)
	}
	if l := c.do("GET", "/api/music/tracks?lib="+lib, nil, 200)["list"].([]any); len(l) != 2 {
		t.Fatalf("lib= should replace the saved source: %v", l)
	}
	c.do("GET", "/api/music/tracks/"+id+"/stream", nil, 200) // playing is not narrowed
	c.do("PUT", "/api/music/sources", map[string]any{"libs": nil}, 204)
	if s := c.do("GET", "/api/music", nil, 200); s["tracks"] != 2.0 || len(s["musicLibs"].([]any)) != 0 {
		t.Fatalf("every library again: %v", s)
	}

	// Favorites are per user.
	c.do("PUT", "/api/music/tracks/"+second+"/favorite", nil, 204)
	if f := c.do("GET", "/api/music/tracks?fav=1", nil, 200)["list"].([]any); len(f) != 1 || f[0].(map[string]any)["id"] != second {
		t.Fatalf("favorites: %v", f)
	}

	// Plays: recent is newest first, top counts listens; neither shows another user's history.
	c.do("POST", "/api/music/tracks/"+second+"/play", nil, 204)
	c.do("POST", "/api/music/tracks/"+second+"/play", nil, 204)
	c.do("POST", "/api/music/tracks/"+id+"/play", nil, 204)
	if l := c.do("GET", "/api/music/tracks?played=recent", nil, 200)["list"].([]any); len(l) != 2 || l[0].(map[string]any)["id"] != id {
		t.Fatalf("recent: %v", l)
	}
	if l := c.do("GET", "/api/music/tracks?played=top", nil, 200)["list"].([]any); len(l) != 2 || l[0].(map[string]any)["id"] != second {
		t.Fatalf("top: %v", l)
	}
	if l := c.do("GET", "/api/music/tracks?played=top", nil, 200)["list"].([]any); l[0].(map[string]any)["plays"] != 2.0 || l[1].(map[string]any)["plays"] != 1.0 {
		t.Fatalf("play counts: %v", l)
	}
	// Time slots: the plays just made fall in the current hour's slot, in the zone asked for.
	slot, other := "night", "afternoon"
	switch h := time.Now().UTC().Hour(); {
	case h >= 5 && h <= 10:
		slot, other = "morning", "evening"
	case h >= 11 && h <= 16:
		slot, other = "afternoon", "night"
	case h >= 17 && h <= 21:
		slot, other = "evening", "morning"
	}
	if l := c.do("GET", "/api/music/tracks?played=slot&slot="+slot+"&tz=UTC", nil, 200)["list"].([]any); len(l) != 2 || l[0].(map[string]any)["id"] != second {
		t.Fatalf("slot %s: %v", slot, l)
	}
	if l := c.do("GET", "/api/music/tracks?played=slot&slot="+other+"&tz=UTC", nil, 200)["list"].([]any); len(l) != 0 {
		t.Fatalf("slot %s: %v", other, l)
	}
	c.do("GET", "/api/music/tracks?played=slot&slot=rainy&tz=UTC", nil, 400)
	c.do("GET", "/api/music/tracks?played=slot&slot=night&tz=Mars/Base", nil, 400)
	year := time.Now().UTC().Year()
	if l := c.do("GET", "/api/music/tracks?played=year&year="+strconv.Itoa(year)+"&tz=UTC", nil, 200)["list"].([]any); len(l) != 2 || l[0].(map[string]any)["id"] != second {
		t.Fatalf("year %d: %v", year, l)
	}
	if l := c.do("GET", "/api/music/tracks?played=year&year="+strconv.Itoa(year-1)+"&tz=UTC", nil, 200)["list"].([]any); len(l) != 0 {
		t.Fatalf("year %d: %v", year-1, l)
	}
	c.do("GET", "/api/music/tracks?played=year&year=last&tz=UTC", nil, 400)

	// Playlists: add (twice is fine), reorder, remove; the order holds.
	pl := c.do("POST", "/api/music/playlists", map[string]any{"name": " Drive ", "trackIds": []string{id, second}}, 201)
	if pl["name"] != "Drive" || pl["tracks"] != 2.0 {
		t.Fatalf("playlist: %v", pl)
	}
	pid := pl["id"].(string)
	c.do("POST", "/api/music/playlists", map[string]any{"name": "  "}, 400)
	c.do("POST", "/api/music/playlists/"+pid+"/items", map[string]any{"trackIds": []string{id, "not-a-track"}}, 204)
	items := func() []map[string]any {
		var out []map[string]any
		for _, x := range c.do("GET", "/api/music/playlists/"+pid, nil, 200)["tracks"].([]any) {
			out = append(out, x.(map[string]any))
		}
		return out
	}
	it := items()
	if len(it) != 3 || it[0]["id"] != id || it[1]["id"] != second || it[2]["id"] != id {
		t.Fatalf("items: %v", it)
	}
	i0, i1, i2 := it[0]["itemId"], it[1]["itemId"], it[2]["itemId"]
	c.do("PUT", "/api/music/playlists/"+pid+"/items", map[string]any{"itemIds": []any{i2, i0}}, 400)     // not every item
	c.do("PUT", "/api/music/playlists/"+pid+"/items", map[string]any{"itemIds": []any{i2, i0, i0}}, 400) // duplicate
	c.do("PUT", "/api/music/playlists/"+pid+"/items", map[string]any{"itemIds": []any{i1, i2, i0}}, 204)
	if it = items(); it[0]["id"] != second || it[1]["itemId"] != i2 || it[2]["itemId"] != i0 {
		t.Fatalf("reordered: %v", it)
	}
	c.do("DELETE", "/api/music/playlists/"+pid+"/items/"+jsonNum(i2), nil, 204)
	if it = items(); len(it) != 2 || it[1]["itemId"] != i0 {
		t.Fatalf("after remove: %v", it)
	}
	c.do("PUT", "/api/music/playlists/"+pid, map[string]string{"name": "Road"}, 204)

	// Someone without access to the library sees no music, and nobody else's playlists.
	c.do("POST", "/api/admin/users", map[string]any{"username": "kid", "password": "kidpassword"}, 201)
	kid := &client{t: t, base: ts.URL}
	kid.token = kid.do("POST", "/api/login", map[string]string{"username": "kid", "password": "kidpassword"}, 200)["token"].(string)
	if n := kid.do("GET", "/api/music", nil, 200)["tracks"]; n != 0.0 {
		t.Fatalf("kid sees %v tracks", n)
	}
	kid.do("GET", "/api/music/tracks/"+id+"/stream", nil, 404)
	kid.do("GET", "/api/music/albums/"+al["id"].(string), nil, 404)
	kid.do("PUT", "/api/music/tracks/"+id+"/favorite", nil, 404)
	kid.do("POST", "/api/music/tracks/"+id+"/play", nil, 404)
	if l := kid.do("GET", "/api/music/tracks?played=recent", nil, 200)["list"].([]any); len(l) != 0 {
		t.Fatalf("kid sees another user's plays: %v", l)
	}
	kid.do("GET", "/api/music/playlists/"+pid, nil, 404)
	kid.do("DELETE", "/api/music/playlists/"+pid, nil, 404)
	kp := kid.do("POST", "/api/music/playlists", map[string]any{"name": "Mine", "trackIds": []string{id}}, 201)
	if kp["tracks"] != 0.0 {
		t.Fatalf("kid added a track he can't see: %v", kp)
	}
	// Once shared (view), the music shows up for him too.
	c.do("PUT", "/api/libraries/"+lib+"/members", map[string]any{"username": "kid"}, 204)
	if n := kid.do("GET", "/api/music", nil, 200)["tracks"]; n != 2.0 {
		t.Fatalf("shared: kid sees %v tracks", n)
	}

	// Moving the album through the API keeps the playlist; deleting it hides the tracks until restored.
	c.do("POST", "/api/files/move", map[string]string{"lib": lib, "from": "音樂/Moss", "to": "音樂/Moss2"}, 204)
	if it = items(); len(it) != 2 {
		t.Fatalf("playlist lost tracks on move: %v", it)
	}
	trash := c.do("DELETE", "/api/files?lib="+lib+"&path="+url.QueryEscape("音樂/Moss2"), nil, 200)["trash"].(string)
	if n := c.do("GET", "/api/music", nil, 200)["tracks"]; n != 0.0 {
		t.Fatalf("deleted tracks still listed: %v", n)
	}
	c.do("POST", "/api/admin/libraries/"+lib+"/scan", nil, 202) // a rescan must not forget trashed tracks
	drain(t, s)
	c.do("POST", "/api/files/restore", map[string]string{"lib": lib, "path": trash}, 200)
	if it = items(); len(it) != 2 {
		t.Fatalf("playlist lost tracks on restore: %v", it)
	}
	c.do("DELETE", "/api/music/playlists/"+pid, nil, 204)
	c.do("GET", "/api/music/playlists/"+pid, nil, 404)

	// An uploaded song is indexed too.
	song, err := os.ReadFile(filepath.Join(dir, "音樂", "Moss2", "Rain", "02 B.flac"))
	if err != nil {
		t.Fatal(err)
	}
	c.do("PUT", "/api/files/upload?lib="+lib+"&path="+url.QueryEscape("音樂/new.flac"), song, 201)
	drain(t, s)
	if n := c.do("GET", "/api/music", nil, 200)["tracks"]; n != 3.0 {
		t.Fatalf("after upload: %v tracks", n)
	}
}

func jsonNum(v any) string { return strconv.FormatFloat(v.(float64), 'f', 0, 64) }
