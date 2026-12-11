package main

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// Music: audio files in any library are indexed into tracks (tags via ffprobe, cover art via
// ffmpeg) and grouped on the fly into albums (album artist + album) and artists (album artist).
// Favorites and playlists are per user.

var audioExts = map[string]bool{
	".mp3": true, ".flac": true, ".m4a": true, ".aac": true, ".alac": true, ".ogg": true, ".oga": true,
	".opus": true, ".wav": true, ".aif": true, ".aiff": true, ".dsf": true,
}

func isAudio(name string) bool { return audioExts[strings.ToLower(path.Ext(name))] }

func (s *Server) musicRoutes(auth func(string, handler)) {
	auth("GET /api/music", s.fromSources(s.musicSummary))
	auth("PUT /api/music/sources", s.setMusicSources)
	auth("GET /api/music/albums", s.fromSources(s.musicAlbumList))
	auth("GET /api/music/albums/{id}", s.fromSources(s.musicAlbum))
	auth("GET /api/music/artists", s.fromSources(s.musicArtists))
	auth("GET /api/music/artists/{id}", s.fromSources(s.musicArtist))
	auth("GET /api/music/tracks", s.fromSources(s.musicTracks))
	auth("GET /api/music/tracks/{id}/cover", s.musicCover)
	auth("GET /api/music/tracks/{id}/stream", s.musicStream)
	auth("GET /api/music/tracks/{id}/lyrics", s.musicLyrics)
	auth("PUT /api/music/tracks/{id}/favorite", s.musicFavorite)
	auth("DELETE /api/music/tracks/{id}/favorite", s.musicFavorite)
	auth("POST /api/music/tracks/{id}/play", s.musicPlay)
	auth("GET /api/music/playlists", s.listPlaylists)
	auth("POST /api/music/playlists", s.createPlaylist)
	auth("GET /api/music/playlists/{id}", s.getPlaylist)
	auth("PUT /api/music/playlists/{id}", s.renamePlaylist)
	auth("DELETE /api/music/playlists/{id}", s.deletePlaylist)
	auth("POST /api/music/playlists/{id}/items", s.addPlaylistItems)
	auth("PUT /api/music/playlists/{id}/items", s.reorderPlaylist)
	auth("DELETE /api/music/playlists/{id}/items/{item}", s.removePlaylistItem)
}

// ---- indexing ----

// scanMusic runs inside a library scan: marks vanished tracks missing and queues new or changed files.
func (s *Server) scanMusic(ctx context.Context, l Library) error {
	var rels []string
	var infos []fs.FileInfo
	err := filepath.WalkDir(l.Path, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if p == l.Path {
				return err
			}
			return nil
		}
		if d.IsDir() {
			if p != l.Path && skipDir(d.Name()) {
				return filepath.SkipDir
			}
			return nil
		}
		if !isAudio(d.Name()) || !d.Type().IsRegular() {
			return nil
		}
		if info, err := d.Info(); err == nil {
			rel, _ := filepath.Rel(l.Path, p)
			rels, infos = append(rels, filepath.ToSlash(rel)), append(infos, info)
		}
		return nil
	})
	if err != nil {
		return err
	}
	// Rows in the trash stay as they are (hidden by trackVisible) so a restore brings back their favorites and playlist spots.
	if _, err := s.db.Exec(ctx, `UPDATE tracks SET missing = true WHERE library_id=$1 AND NOT missing AND NOT starts_with(rel_path, $3) AND NOT (rel_path = ANY($2))`,
		l.ID, rels, trashDir+"/"); err != nil {
		return err
	}
	for i, rel := range rels {
		if err := s.trackAudio(ctx, l.ID, rel, infos[i]); err != nil {
			return err
		}
	}
	return nil
}

// trackAudio upserts a track row and queues reading its tags when it is new or changed.
// shortcut: a file moved outside Neko becomes a new track (favorites/playlists drop it); match by hash like assets if that bites.
func (s *Server) trackAudio(ctx context.Context, libID, rel string, info fs.FileInfo) error {
	var id string
	var changed bool
	err := s.db.QueryRow(ctx, `
		INSERT INTO tracks (library_id, rel_path, size, mtime) VALUES ($1,$2,$3,$4)
		ON CONFLICT (library_id, rel_path) DO UPDATE SET missing = false, size = EXCLUDED.size, mtime = EXCLUDED.mtime,
			ready = tracks.ready AND tracks.size = EXCLUDED.size AND tracks.mtime = EXCLUDED.mtime
		RETURNING id::text, NOT ready OR released IS NULL`, libID, rel, info.Size(), info.ModTime().UTC().Truncate(time.Microsecond)).Scan(&id, &changed)
	if err != nil || !changed {
		return err
	}
	return s.enqueue(ctx, "index_track", map[string]string{"track": id})
}

// Placeholders parseProbe uses when a file has no artist or album tag.
const (
	unknownArtist = "未知的演出者"
	unknownAlbum  = "未知的專輯"
)

type trackMeta struct {
	Title, Artist, AlbumArtist, Album, Genre, Codec, Lyrics, Released string
	Track, Disc, Year, DurationMs, SampleRate, BitDepth, Bitrate      int
	HasPic                                                            bool
}

var leadingInt = regexp.MustCompile(`^\s*(\d+)`)

func atoiLead(s string) int {
	m := leadingInt.FindStringSubmatch(s)
	if m == nil {
		return 0
	}
	n, _ := strconv.Atoi(m[1])
	return n
}

// parseProbe reads ffprobe's JSON into track metadata, falling back to the file and folder names.
func parseProbe(out []byte, rel string) trackMeta {
	var j struct {
		Streams []struct {
			CodecType     string            `json:"codec_type"`
			CodecName     string            `json:"codec_name"`
			SampleRate    string            `json:"sample_rate"`
			BitsPerRaw    string            `json:"bits_per_raw_sample"`
			BitsPerSample int               `json:"bits_per_sample"`
			BitRate       string            `json:"bit_rate"`
			Tags          map[string]string `json:"tags"`
			Disposition   struct {
				AttachedPic int `json:"attached_pic"`
			} `json:"disposition"`
		} `json:"streams"`
		Format struct {
			Duration string            `json:"duration"`
			BitRate  string            `json:"bit_rate"`
			Tags     map[string]string `json:"tags"`
		} `json:"format"`
	}
	json.Unmarshal(out, &j)
	tags := map[string]string{}
	add := func(t map[string]string) {
		for k, v := range t {
			if k = strings.ToLower(k); tags[k] == "" {
				tags[k] = strings.TrimSpace(v)
			}
		}
	}
	add(j.Format.Tags)
	var m trackMeta
	for _, st := range j.Streams {
		switch {
		case st.CodecType == "audio" && m.Codec == "":
			add(st.Tags) // Ogg/Opus keep their comments on the stream
			m.Codec = codecLabel(st.CodecName, path.Ext(rel))
			m.SampleRate, _ = strconv.Atoi(st.SampleRate)
			if m.BitDepth = atoiLead(st.BitsPerRaw); m.BitDepth == 0 && strings.HasPrefix(st.CodecName, "pcm_") {
				m.BitDepth = st.BitsPerSample
			}
			m.Bitrate = atoiLead(st.BitRate) / 1000
		case st.CodecType == "video" && st.Disposition.AttachedPic == 1:
			m.HasPic = true
		}
	}
	if m.Bitrate == 0 {
		m.Bitrate = atoiLead(j.Format.BitRate) / 1000
	}
	if d, err := strconv.ParseFloat(j.Format.Duration, 64); err == nil {
		m.DurationMs = int(d * 1000)
	}
	get := func(keys ...string) string {
		for _, k := range keys {
			if v := tags[k]; v != "" {
				return v
			}
		}
		return ""
	}
	base := path.Base(rel)
	m.Title = firstNonEmpty(get("title"), strings.TrimSuffix(base, path.Ext(base)))
	m.Artist = get("artist", "performer", "album_artist", "albumartist")
	m.AlbumArtist = firstNonEmpty(get("album_artist", "albumartist", "album artist", "band"), m.Artist, unknownArtist)
	m.Artist = firstNonEmpty(m.Artist, m.AlbumArtist)
	dir := path.Base(path.Dir(rel))
	if dir == "." {
		dir = ""
	}
	m.Album = firstNonEmpty(get("album"), dir, unknownAlbum)
	m.Genre = get("genre")
	m.Track, m.Disc = atoiLead(get("track", "tracknumber")), atoiLead(get("disc", "discnumber"))
	date := get("date", "year", "originaldate", "tdor")
	m.Released = releaseDate(date)
	if y := atoiLead(date); y >= 1000 && y <= 9999 {
		m.Year = y
	} else if y > 9999 { // "20250301"
		m.Year = y / 10000 % 10000
	}
	m.Lyrics = get("lyrics", "unsyncedlyrics", "unsynced lyrics", "©lyr")
	for k, v := range tags { // ID3 USLT shows up as "lyrics-eng"
		if m.Lyrics == "" && strings.HasPrefix(k, "lyrics") {
			m.Lyrics = v
		}
	}
	return m
}

// firstNonEmpty returns the first non-empty string.
func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if v != "" {
			return v
		}
	}
	return ""
}

func codecLabel(codec, ext string) string {
	switch {
	case strings.HasPrefix(codec, "pcm_"):
		if e := strings.ToLower(ext); e == ".aif" || e == ".aiff" {
			return "AIFF"
		}
		return "WAV"
	case strings.HasPrefix(codec, "dsd_"):
		return "DSD"
	case codec == "vorbis":
		return "Vorbis"
	case codec == "opus":
		return "Opus"
	}
	return strings.ToUpper(codec)
}

// groupID gives albums and artists a stable id from their names, ignoring case.
func groupID(parts ...string) string {
	h := sha1.Sum([]byte(strings.ToLower(strings.Join(parts, "\x1f"))))
	return hex.EncodeToString(h[:8])
}

func (s *Server) coverPath(id string) string {
	return filepath.Join(s.cfg.DataDir, "covers", id[:2], id+".jpg")
}

var coverNames = []string{"cover.jpg", "folder.jpg", "front.jpg", "album.jpg", "cover.png", "folder.png", "front.png", "cover.jpeg", "folder.jpeg"}

// folderCover finds cover.jpg / folder.jpg (any case) next to a track.
func folderCover(dir string) string {
	des, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	for _, want := range coverNames {
		for _, de := range des {
			if strings.EqualFold(de.Name(), want) && de.Type().IsRegular() {
				return filepath.Join(dir, de.Name())
			}
		}
	}
	return ""
}

func (s *Server) jobIndexTrack(ctx context.Context, id string) error {
	var libID, rel string
	err := s.db.QueryRow(ctx, `SELECT library_id::text, rel_path FROM tracks WHERE id::text=$1 AND NOT missing`, id).Scan(&libID, &rel)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	} else if err != nil {
		return err
	}
	l, err := s.library(ctx, libID)
	if err != nil {
		return err
	}
	full := filepath.Join(l.Path, filepath.FromSlash(rel))
	pctx, cancel := context.WithTimeout(ctx, time.Minute)
	out, err := exec.CommandContext(pctx, s.cfg.FFprobe, "-v", "error", "-print_format", "json", "-show_format", "-show_streams", full).Output()
	cancel()
	if err != nil {
		return fmt.Errorf("ffprobe: %v", err)
	}
	m := parseProbe(out, rel)
	dst := s.coverPath(id)
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	// Embedded art first, then a cover image in the album folder; makeThumb picks the picture stream.
	hasCover := m.HasPic && s.makeThumb(ctx, full, dst, "image", nil) == nil
	if src := folderCover(filepath.Dir(full)); !hasCover && src != "" {
		hasCover = s.makeThumb(ctx, src, dst, "image", nil) == nil
	}
	if !hasCover {
		os.Remove(dst)
	}
	_, err = s.db.Exec(ctx, `UPDATE tracks SET title=$2, artist=$3, album_artist=$4, album=$5, album_id=$6, artist_id=$7, track_no=$8, disc_no=$9,
		year=$10, genre=$11, duration_ms=$12, codec=$13, sample_rate=$14, bit_depth=$15, bitrate=$16, lyrics=$17, has_cover=$18, released=$19, ready=true WHERE id::text=$1`,
		id, m.Title, m.Artist, m.AlbumArtist, m.Album, groupID(m.AlbumArtist, m.Album), groupID(m.AlbumArtist), m.Track, m.Disc,
		m.Year, m.Genre, m.DurationMs, m.Codec, m.SampleRate, m.BitDepth, m.Bitrate, m.Lyrics, hasCover, m.Released)
	return err
}

// releaseDate is the tag's full date as 2006-01-02, or "" when it holds only a year.
func releaseDate(tag string) string {
	tag = strings.TrimSpace(tag)
	for _, layout := range []string{"2006-01-02", "20060102", "2006/01/02", "2006.01.02"} {
		if len(tag) >= len(layout) {
			if d, err := time.Parse(layout, tag[:len(layout)]); err == nil {
				return d.Format("2006-01-02")
			}
		}
	}
	return ""
}

// ---- reading ----

type Track struct {
	ID          string    `json:"id"`
	Title       string    `json:"title"`
	Artist      string    `json:"artist"`
	Album       string    `json:"album"`
	AlbumArtist string    `json:"albumArtist"`
	AlbumID     string    `json:"albumId"`
	ArtistID    string    `json:"artistId"`
	Track       int       `json:"track"`
	Disc        int       `json:"disc"`
	Year        int       `json:"year"`
	Genre       string    `json:"genre"`
	DurationMs  int       `json:"durationMs"`
	Codec       string    `json:"codec"`
	SampleRate  int       `json:"sampleRate"`
	BitDepth    int       `json:"bitDepth"`
	Bitrate     int       `json:"bitrate"`
	HasCover    bool      `json:"hasCover"`
	AddedAt     time.Time `json:"addedAt"`
	Fav         bool      `json:"fav"`
	Plays       int       `json:"plays"`            // the signed-in user's listens, all time
	File        string    `json:"file"`             // the file's name on disk, for saving a download under it
	ItemID      int64     `json:"itemId,omitempty"` // position handle inside a playlist
}

// trackSQL selects visible tracks; $1 is always the signed-in user (for fav and plays).
func trackSQL(r *http.Request) string {
	return `SELECT t.id::text, t.title, t.artist, t.album, t.album_artist, t.album_id, t.artist_id, t.track_no, t.disc_no, t.year, t.genre,
		t.duration_ms, t.codec, t.sample_rate, t.bit_depth, t.bitrate, t.has_cover, t.created_at, regexp_replace(t.rel_path, '^.*/', ''),
		EXISTS (SELECT 1 FROM track_favorites f WHERE f.track_id = t.id AND f.user_id = $1::uuid),
		(SELECT count(*)::int FROM track_plays p WHERE p.track_id = t.id AND p.user_id = $1::uuid) FROM tracks t
		WHERE ` + trackVisible(r)
}

// trackVisible is every track the user may see, narrowed to the repeated lib=<id> values when given.
func trackVisible(r *http.Request) string { return trackSeen(r) + libsOnly(r, "t.library_id") }

func trackSeen(r *http.Request) string { return "t.ready AND " + trackLive(r) }

// trackLive is a track on disk, out of the trash, in a library the user can see; ready or not.
func trackLive(r *http.Request) string {
	return "NOT t.missing AND NOT starts_with(t.rel_path, '" + trashDir + "/') AND " + canSee(r, "t.library_id")
}

var uuidShape = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// libsOnly is " AND col IN (...)" for the repeated lib= query values, or "" without any.
// The ids are spliced in (callers keep their own $n numbering), so only uuid-shaped ones get through.
func libsOnly(r *http.Request, col string) string {
	libs := r.URL.Query()["lib"]
	if len(libs) == 0 || libs[0] == "" {
		return ""
	}
	ok := []string{}
	for _, l := range libs {
		if uuidShape.MatchString(l) {
			ok = append(ok, "'"+l+"'")
		}
	}
	if len(ok) == 0 {
		return " AND false"
	}
	return " AND " + col + " IN (" + strings.Join(ok, ",") + ")"
}

// savedSources is the user's chosen music libraries that still exist, or nil for every library.
func (s *Server) savedSources(r *http.Request) ([]string, error) {
	var libs []string
	err := s.db.QueryRow(r.Context(), `SELECT array(SELECT l.id::text FROM libraries l WHERE l.id = ANY(u.music_libs) ORDER BY l.id)
		FROM users u WHERE u.id = $1 AND u.music_libs IS NOT NULL`, userOf(r).ID).Scan(&libs)
	if errors.Is(err, pgx.ErrNoRows) || len(libs) == 0 {
		return nil, nil
	}
	return libs, err
}

// fromSources lists music from the user's chosen sources when the request names no lib= of its own.
// Playlists, streams and covers are left alone, so a song from another library still plays.
func (s *Server) fromSources(h handler) handler {
	return func(w http.ResponseWriter, r *http.Request) error {
		if len(r.URL.Query()["lib"]) == 0 {
			libs, err := s.savedSources(r)
			if err != nil {
				return err
			}
			if libs != nil {
				q := r.URL.Query()
				q["lib"] = libs
				r.URL.RawQuery = q.Encode()
			}
		}
		return h(w, r)
	}
}

// setMusicSources saves which libraries the user listens to: {"libs": [ids]}, or null / [] for every library.
func (s *Server) setMusicSources(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Libs []string }
	if err := decode(r, &in); err != nil {
		return err
	}
	for _, l := range in.Libs {
		if !uuidShape.MatchString(l) {
			return errBad("無效的儲存空間")
		}
	}
	// Only libraries the user can see are kept; none left means every library.
	_, err := s.db.Exec(r.Context(), `UPDATE users SET music_libs = (SELECT nullif(array_agg(l.id), '{}') FROM libraries l
		WHERE l.id::text = ANY($2::text[]) AND `+canSee(r, "l.id")+`) WHERE id = $1`, userOf(r).ID, in.Libs)
	w.WriteHeader(204)
	return err
}

const trackOrder = ` ORDER BY lower(t.album_artist), lower(t.album), t.disc_no, t.track_no, lower(t.title)`

func scanTracks(rows pgx.Rows, withItem bool) ([]Track, error) {
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (Track, error) {
		var t Track
		dst := []any{&t.ID, &t.Title, &t.Artist, &t.Album, &t.AlbumArtist, &t.AlbumID, &t.ArtistID, &t.Track, &t.Disc, &t.Year, &t.Genre,
			&t.DurationMs, &t.Codec, &t.SampleRate, &t.BitDepth, &t.Bitrate, &t.HasCover, &t.AddedAt, &t.File, &t.Fav, &t.Plays}
		if withItem {
			dst = append(dst, &t.ItemID)
		}
		return t, row.Scan(dst...)
	})
}

type MusicAlbum struct {
	ID         string    `json:"id"`
	Title      string    `json:"title"`
	Artist     string    `json:"artist"`
	ArtistID   string    `json:"artistId"`
	Year       int       `json:"year"`
	Released   string    `json:"released"` // 2006-01-02, or "" when the tags give only a year
	Tracks     int       `json:"tracks"`
	DurationMs int       `json:"durationMs"`
	CoverID    *string   `json:"coverId"` // a track whose cover stands for the album
	Codec      string    `json:"codec"`
	BitDepth   int       `json:"bitDepth"`
	SampleRate int       `json:"sampleRate"`
	AddedAt    time.Time `json:"addedAt"`
}

// albums groups visible tracks; extra is an AND condition using $1 when given.
func (s *Server) albums(r *http.Request, extra string, arg any, order string) ([]MusicAlbum, error) {
	args := []any{}
	where := trackVisible(r)
	if extra != "" {
		where += " AND " + extra
		args = append(args, arg)
	}
	rows, err := s.db.Query(r.Context(), `SELECT t.album_id, min(t.album), min(t.album_artist), min(t.artist_id), max(t.year), coalesce(max(t.released), ''), count(*)::int,
		coalesce(sum(t.duration_ms), 0)::int, (array_agg(t.id::text ORDER BY t.disc_no, t.track_no) FILTER (WHERE t.has_cover))[1],
		mode() WITHIN GROUP (ORDER BY t.codec), max(t.bit_depth), max(t.sample_rate), max(t.created_at)
		FROM tracks t WHERE `+where+` GROUP BY t.album_id ORDER BY `+order, args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (MusicAlbum, error) {
		var a MusicAlbum
		return a, row.Scan(&a.ID, &a.Title, &a.Artist, &a.ArtistID, &a.Year, &a.Released, &a.Tracks, &a.DurationMs, &a.CoverID, &a.Codec, &a.BitDepth, &a.SampleRate, &a.AddedAt)
	})
}

// musicSummary counts the library and names where the music lives (and where uploads go).
func (s *Server) musicSummary(w http.ResponseWriter, r *http.Request) error {
	uid := userOf(r).ID
	out := map[string]any{}
	var albums, tracks, artists int
	if err := s.db.QueryRow(r.Context(), `SELECT count(DISTINCT t.album_id), count(*), count(DISTINCT t.artist_id) FROM tracks t WHERE `+trackVisible(r)).
		Scan(&albums, &tracks, &artists); err != nil {
		return err
	}
	out["albums"], out["tracks"], out["artists"] = albums, tracks, artists
	out["plays"] = true     // listening history (played=, /play); older servers ignore played= and list every track
	out["playSlots"] = true // played=slot and played=year; same caveat
	// Found but not yet read by index_track, so clients can say music is on its way.
	// A scan still walking a library has not found its songs yet.
	var pending int
	var scanning bool
	if err := s.db.QueryRow(r.Context(), `SELECT (SELECT count(*) FROM tracks t WHERE NOT t.ready AND `+trackLive(r)+libsOnly(r, "t.library_id")+`),
		EXISTS (SELECT 1 FROM jobs j JOIN libraries l ON l.id::text = j.payload->>'library'
			WHERE j.kind = 'scan_library' AND j.status IN ('queued', 'running') AND `+canSee(r, "l.id")+libsOnly(r, "l.id")+`)`).
		Scan(&pending, &scanning); err != nil {
		return err
	}
	out["pending"], out["scanning"] = pending, scanning
	// Audio files on disk as of the last file-index pass; null until every library has had one.
	var files *int
	if err := s.db.QueryRow(r.Context(), `SELECT CASE WHEN bool_and(l.music_files IS NOT NULL) THEN sum(l.music_files)::int END
		FROM libraries l WHERE `+canSee(r, "l.id")+libsOnly(r, "l.id")).Scan(&files); err != nil {
		return err
	}
	out["files"] = files
	// Every library the user can see, ignoring lib=, so clients can offer any of them as a music source.
	type libCount struct {
		ID      string `json:"id"`
		Name    string `json:"name"`
		Tracks  int    `json:"tracks"`
		Pending int    `json:"pending"`
	}
	rows, err := s.db.Query(r.Context(), `SELECT l.id::text, l.name, count(t.id) FILTER (WHERE t.ready)::int, count(t.id) FILTER (WHERE NOT t.ready)::int
		FROM libraries l LEFT JOIN tracks t ON t.library_id = l.id AND NOT t.missing AND NOT starts_with(t.rel_path, '`+trashDir+`/')
		WHERE `+canSee(r, "l.id")+` GROUP BY l.id, l.name ORDER BY lower(l.name)`)
	if err != nil {
		return err
	}
	if out["libraries"], err = pgx.CollectRows(rows, pgx.RowToStructByPos[libCount]); err != nil {
		return err
	}
	// The saved choice, so every device shows the same sources ticked; [] is every library
	// (never null, so clients can tell an older server, which leaves the choice to each device).
	chosen, err := s.savedSources(r)
	if err != nil {
		return err
	}
	if chosen == nil {
		chosen = []string{}
	}
	out["musicLibs"] = chosen
	type src struct {
		lib, name, dir string
		role           *string
	}
	rows, err = s.db.Query(r.Context(), `SELECT l.id, l.name, CASE WHEN position('/' in t.rel_path) > 0 THEN split_part(t.rel_path, '/', 1) ELSE '' END d,
		lib_role(l.id, $1::uuid) FROM tracks t JOIN libraries l ON l.id = t.library_id WHERE `+trackVisible(r)+` GROUP BY l.id, l.name, d ORDER BY count(*) DESC`, uid)
	if err != nil {
		return err
	}
	srcs, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (src, error) {
		var x src
		return x, row.Scan(&x.lib, &x.name, &x.dir, &x.role)
	})
	if err != nil {
		return err
	}
	switch {
	case len(srcs) == 1:
		out["source"] = strings.TrimSuffix(srcs[0].name+" / "+srcs[0].dir, " / ")
	case len(srcs) > 1 && srcs[0].lib == srcs[len(srcs)-1].lib:
		out["source"] = srcs[0].name
	case len(srcs) > 1:
		out["source"] = fmt.Sprintf("%d 個儲存空間", len(srcs))
	}
	// Uploads go where most of the music already is, if the user may write there.
	for _, x := range srcs {
		if x.role != nil && *x.role != "view" {
			out["uploadLib"], out["uploadDir"] = x.lib, x.dir
			break
		}
	}
	if out["uploadLib"] == nil {
		libs, err := s.libraries(r)
		if err != nil {
			return err
		}
		for _, l := range libs {
			if l.Role != "view" {
				out["uploadLib"], out["uploadDir"] = l.ID, "音樂"
				break
			}
		}
	}
	writeJSON(w, 200, out)
	return nil
}

func (s *Server) musicAlbumList(w http.ResponseWriter, r *http.Request) error {
	order := "max(t.created_at) DESC, lower(min(t.album))"
	if r.URL.Query().Get("sort") == "name" {
		order = "lower(min(t.album)), t.album_id"
	}
	list, err := s.albums(r, "", nil, order)
	if err != nil {
		return err
	}
	writeJSON(w, 200, list)
	return nil
}

func (s *Server) musicAlbum(w http.ResponseWriter, r *http.Request) error {
	list, err := s.albums(r, "t.album_id = $1", r.PathValue("id"), "1")
	if err != nil {
		return err
	}
	if len(list) == 0 {
		return errNotFound("找不到這張專輯")
	}
	rows, err := s.db.Query(r.Context(), trackSQL(r)+` AND t.album_id = $2 ORDER BY t.disc_no, t.track_no, lower(t.title)`, userOf(r).ID, r.PathValue("id"))
	if err != nil {
		return err
	}
	tracks, err := scanTracks(rows, false)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"album": list[0], "tracks": tracks})
	return nil
}

type MusicArtist struct {
	ID      string  `json:"id"`
	Name    string  `json:"name"`
	Albums  int     `json:"albums"`
	Tracks  int     `json:"tracks"`
	CoverID *string `json:"coverId"`
}

func (s *Server) artists(r *http.Request, id string) ([]MusicArtist, error) {
	q := `SELECT t.artist_id, min(t.album_artist), count(DISTINCT t.album_id)::int, count(*)::int,
		(array_agg(t.id::text ORDER BY t.year DESC, t.disc_no, t.track_no) FILTER (WHERE t.has_cover))[1]
		FROM tracks t WHERE ` + trackVisible(r)
	args := []any{}
	if id != "" {
		q += " AND t.artist_id = $1"
		args = append(args, id)
	}
	rows, err := s.db.Query(r.Context(), q+` GROUP BY t.artist_id ORDER BY lower(min(t.album_artist))`, args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (MusicArtist, error) {
		var a MusicArtist
		return a, row.Scan(&a.ID, &a.Name, &a.Albums, &a.Tracks, &a.CoverID)
	})
}

func (s *Server) musicArtists(w http.ResponseWriter, r *http.Request) error {
	list, err := s.artists(r, "")
	if err != nil {
		return err
	}
	writeJSON(w, 200, list)
	return nil
}

func (s *Server) musicArtist(w http.ResponseWriter, r *http.Request) error {
	list, err := s.artists(r, r.PathValue("id"))
	if err != nil {
		return err
	}
	if len(list) == 0 {
		return errNotFound("找不到這位演出者")
	}
	albums, err := s.albums(r, "t.artist_id = $1", r.PathValue("id"), "max(t.year) DESC, lower(min(t.album))")
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"artist": list[0], "albums": albums})
	return nil
}

// playSlots are the times of day the time-slot stations draw on; ? stands for the play's local time.
var playSlots = map[string]string{
	"morning":   "extract(hour FROM ?) BETWEEN 5 AND 10",
	"afternoon": "extract(hour FROM ?) BETWEEN 11 AND 16",
	"evening":   "extract(hour FROM ?) BETWEEN 17 AND 21",
	"night":     "(extract(hour FROM ?) >= 22 OR extract(hour FROM ?) < 5)",
	"weekend":   "extract(isodow FROM ?) >= 6",
}

// musicTracks lists every visible track; fav=1 keeps the liked ones, artist=<id> one artist's,
// q filters by title, artist or album. played=recent is the user's last 50 played tracks, newest first;
// played=top the 50 played most in the last 30 days. played=slot with slot=<name> and tz=<IANA zone>
// lists the 100 the user plays most at that time of day (or at weekends), for the time-slot stations;
// played=year with year=<YYYY> and tz the 50 played most that year, for the year in review.
// shortcut: no paging; add a keyset cursor once libraries pass ~20k tracks.
func (s *Server) musicTracks(w http.ResponseWriter, r *http.Request) error {
	q, args := trackSQL(r), []any{userOf(r).ID}
	add := func(cond string, v any) {
		args = append(args, v)
		q += " AND " + strings.ReplaceAll(cond, "?", "$"+strconv.Itoa(len(args)))
	}
	if r.URL.Query().Get("fav") == "1" {
		q += " AND EXISTS (SELECT 1 FROM track_favorites f WHERE f.track_id = t.id AND f.user_id = $1::uuid)"
	}
	if a := r.URL.Query().Get("artist"); a != "" {
		add("t.artist_id = ?", a)
	}
	if text := strings.TrimSpace(r.URL.Query().Get("q")); text != "" {
		add(`(t.title ILIKE ? ESCAPE '\' OR t.artist ILIKE ? ESCAPE '\' OR t.album ILIKE ? ESCAPE '\' OR t.album_artist ILIKE ? ESCAPE '\')`,
			"%"+likeEscape.Replace(text)+"%")
	}
	order := trackOrder
	switch r.URL.Query().Get("played") {
	case "recent":
		q += " AND EXISTS (SELECT 1 FROM track_plays p WHERE p.track_id = t.id AND p.user_id = $1::uuid)"
		order = " ORDER BY (SELECT max(p.played_at) FROM track_plays p WHERE p.track_id = t.id AND p.user_id = $1::uuid) DESC LIMIT 50"
	case "top":
		recent := "FROM track_plays p WHERE p.track_id = t.id AND p.user_id = $1::uuid AND p.played_at > now() - interval '30 days'"
		q += " AND EXISTS (SELECT 1 " + recent + ")"
		order = " ORDER BY (SELECT count(*) " + recent + ") DESC, lower(t.title) LIMIT 50"
	case "slot", "year":
		when, limit := playSlots[r.URL.Query().Get("slot")], "100"
		if r.URL.Query().Get("played") == "year" {
			year, err := strconv.Atoi(r.URL.Query().Get("year"))
			if err != nil || year < 2000 || year > 9999 {
				return errBad("未知的年份")
			}
			when, limit = "extract(year FROM ?) = "+strconv.Itoa(year), "50"
		} else if when == "" {
			return errBad("未知的時段")
		}
		loc, err := time.LoadLocation(r.URL.Query().Get("tz"))
		if err != nil {
			return errBad("未知的時區")
		}
		args = append(args, loc.String())
		local := "(p.played_at AT TIME ZONE $" + strconv.Itoa(len(args)) + ")"
		inSlot := "FROM track_plays p WHERE p.track_id = t.id AND p.user_id = $1::uuid AND " + strings.ReplaceAll(when, "?", local)
		q += " AND EXISTS (SELECT 1 " + inSlot + ")"
		order = " ORDER BY (SELECT count(*) " + inSlot + ") DESC, lower(t.title) LIMIT " + limit
	}
	rows, err := s.db.Query(r.Context(), q+order, args...)
	if err != nil {
		return err
	}
	list, err := scanTracks(rows, false)
	if err != nil {
		return err
	}
	writeJSON(w, 200, list)
	return nil
}

// trackFor finds a track the signed-in user may see.
func (s *Server) trackFor(r *http.Request) (libID, rel string, hasCover bool, lyrics string, err error) {
	err = s.db.QueryRow(r.Context(), `SELECT t.library_id::text, t.rel_path, t.has_cover, t.lyrics FROM tracks t WHERE t.id::text = $1 AND `+trackVisible(r),
		r.PathValue("id")).Scan(&libID, &rel, &hasCover, &lyrics)
	if errors.Is(err, pgx.ErrNoRows) {
		err = errNotFound("找不到這首歌")
	}
	return
}

func (s *Server) musicCover(w http.ResponseWriter, r *http.Request) error {
	_, _, has, _, err := s.trackFor(r)
	if err != nil {
		return err
	}
	if !has {
		return errNotFound("這首歌沒有封面")
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeFile(w, r, s.coverPath(r.PathValue("id")))
	return nil
}

func (s *Server) musicStream(w http.ResponseWriter, r *http.Request) error {
	libID, rel, _, _, err := s.trackFor(r)
	if err != nil {
		return err
	}
	l, err := s.library(r.Context(), libID)
	if err != nil {
		return err
	}
	root, err := openRoot(l)
	if err != nil {
		return err
	}
	defer root.Close()
	return serveFile(w, r, root, rel, false) // ServeContent answers Range requests, so seeking works
}

// musicLyrics answers with the song's own lyrics (a sidecar .ttml or .lrc next to the track, then its tags) or,
// when those are missing or less detailed, the best match found online (lyrics.go). lyrics and synced
// stay for older clients; sources=1 includes distinct alternatives, takes=1 among them the takes of
// other lengths (a live version's, to align by hand), quick=1 skips provider requests, and refresh=1
// asks the providers again.
func (s *Server) musicLyrics(w http.ResponseWriter, r *http.Request) error {
	libID, rel, _, text, err := s.trackFor(r)
	if err != nil {
		return err
	}
	text = s.localLyrics(r.Context(), libID, rel, text)
	local := parseLocal(text)
	if local.Synced && strings.Contains(text, "<tt") {
		text = local.text() // older clients read LRC, not TTML
	}
	discover := r.URL.Query().Get("sources") == "1"
	takes := r.URL.Query().Get("takes") == "1"
	quick := r.URL.Query().Get("quick") == "1"
	withKana := r.URL.Query().Get("kana") == "1"
	var q lyricQuery
	if err := s.db.QueryRow(r.Context(), `SELECT title, CASE WHEN artist <> '' THEN artist ELSE album_artist END, album, duration_ms
		FROM tracks WHERE id::text = $1`, r.PathValue("id")).Scan(&q.Title, &q.Artist, &q.Album, &q.DurationMs); err != nil {
		return err
	}
	// The song's own lyrics are timed to it.
	local.Duration, local.Album = float64(q.DurationMs)/1000, q.Album
	docs := []lyricsDoc{local}
	if quick && s.cfg.LyricsOnline {
		cached, _, _ := s.readCachedLyrics(r.Context(), r.PathValue("id"))
		docs = append(docs, cached.Options...)
	} else if s.cfg.LyricsOnline && (local.rank() < 3 || discover) {
		docs = append(docs, s.onlineLyrics(r.Context(), r.PathValue("id"), q, discover, r.URL.Query().Get("refresh") == "1")...)
	}
	options := distinctLyricOptions(docs, q.DurationMs)
	best := local
	if len(options) > 0 && options[0].Source != local.Source {
		best = options[0]
		text = best.text()
	}
	type option struct {
		Lyrics   string      `json:"lyrics"`
		Synced   bool        `json:"synced"`
		Source   string      `json:"source"`
		Words    bool        `json:"words"`
		Lines    []lyricLine `json:"lines"`
		Duration float64     `json:"duration,omitempty"`
		Album    string      `json:"album,omitempty"`
	}
	version := func(d lyricsDoc, text string) option {
		lines := d.Lines
		if withKana {
			lines = japaneseLyricReadings(d)
		}
		return option{text, d.Synced, d.Source, d.Words, lines, d.Duration, d.Album}
	}
	result := struct {
		option
		Alternatives []option `json:"alternatives,omitempty"`
		Quick        bool     `json:"quick,omitempty"`
	}{option: version(best, text), Quick: quick}
	if discover && len(options) > 1 {
		for _, d := range options[1:] {
			if takes || d.fits(q.DurationMs) {
				result.Alternatives = append(result.Alternatives, version(d, d.text()))
			}
		}
	}
	writeJSON(w, 200, result)
	return nil
}

// localLyrics prefers a sidecar .ttml, then .lrc, next to the track over the lyrics in its tags.
func (s *Server) localLyrics(ctx context.Context, libID, rel, text string) string {
	if l, err := s.library(ctx, libID); err == nil {
		if root, err := os.OpenRoot(l.Path); err == nil {
			stem := strings.TrimSuffix(rel, path.Ext(rel))
			for _, ext := range []string{".ttml", ".TTML", ".lrc", ".LRC"} {
				if f, err := root.Open(stem + ext); err == nil {
					b, _ := io.ReadAll(io.LimitReader(f, 2<<20)) // TTML with word spans runs larger than LRC
					f.Close()
					if utf8.Valid(b) && len(strings.TrimSpace(string(b))) > 0 {
						text = strings.TrimPrefix(string(b), string(rune(0xFEFF))) // BOM from Windows editors
						break
					}
				}
			}
			root.Close()
		}
	}
	return text
}

func (s *Server) musicFavorite(w http.ResponseWriter, r *http.Request) error {
	if _, _, _, _, err := s.trackFor(r); err != nil {
		return err
	}
	var err error
	if r.Method == http.MethodPut {
		_, err = s.db.Exec(r.Context(), `INSERT INTO track_favorites (user_id, track_id) VALUES ($1, $2::uuid) ON CONFLICT DO NOTHING`, userOf(r).ID, r.PathValue("id"))
	} else {
		_, err = s.db.Exec(r.Context(), `DELETE FROM track_favorites WHERE user_id = $1 AND track_id::text = $2`, userOf(r).ID, r.PathValue("id"))
	}
	w.WriteHeader(204)
	return err
}

// musicPlay records one listen of a track the user can see.
func (s *Server) musicPlay(w http.ResponseWriter, r *http.Request) error {
	if _, _, _, _, err := s.trackFor(r); err != nil {
		return err
	}
	_, err := s.db.Exec(r.Context(), `INSERT INTO track_plays (user_id, track_id) VALUES ($1, $2::uuid)`, userOf(r).ID, r.PathValue("id"))
	w.WriteHeader(204)
	return err
}

// ---- playlists (private to their owner) ----

type Playlist struct {
	ID         string    `json:"id"`
	Name       string    `json:"name"`
	Tracks     int       `json:"tracks"`
	DurationMs int       `json:"durationMs"`
	CoverID    *string   `json:"coverId"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

func playlistName(n string) (string, error) {
	n = strings.TrimSpace(n)
	if n == "" || utf8.RuneCountInString(n) > 200 {
		return "", errBad("名稱需為 1 到 200 個字元")
	}
	return n, nil
}

// ownPlaylist checks the playlist in {id} belongs to the signed-in user; anyone else's looks missing.
func (s *Server) ownPlaylist(r *http.Request) (string, error) {
	var id string
	err := s.db.QueryRow(r.Context(), `SELECT id::text FROM playlists WHERE id::text = $1 AND owner_id = $2`, r.PathValue("id"), userOf(r).ID).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", errNotFound("找不到這個播放清單")
	}
	return id, err
}

func (s *Server) playlists(r *http.Request, id string) ([]Playlist, error) {
	vis := trackVisible(r)
	q := `SELECT p.id::text, p.name,
		(SELECT count(*)::int FROM playlist_items i JOIN tracks t ON t.id = i.track_id WHERE i.playlist_id = p.id AND ` + vis + `),
		(SELECT coalesce(sum(t.duration_ms), 0)::int FROM playlist_items i JOIN tracks t ON t.id = i.track_id WHERE i.playlist_id = p.id AND ` + vis + `),
		(SELECT t.id::text FROM playlist_items i JOIN tracks t ON t.id = i.track_id WHERE i.playlist_id = p.id AND t.has_cover AND ` + vis + ` ORDER BY i.pos, i.id LIMIT 1),
		p.updated_at FROM playlists p WHERE p.owner_id = $1`
	args := []any{userOf(r).ID}
	if id != "" {
		q += " AND p.id::text = $2"
		args = append(args, id)
	}
	rows, err := s.db.Query(r.Context(), q+` ORDER BY p.updated_at DESC`, args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (Playlist, error) {
		var p Playlist
		return p, row.Scan(&p.ID, &p.Name, &p.Tracks, &p.DurationMs, &p.CoverID, &p.UpdatedAt)
	})
}

func (s *Server) listPlaylists(w http.ResponseWriter, r *http.Request) error {
	list, err := s.playlists(r, "")
	if err != nil {
		return err
	}
	writeJSON(w, 200, list)
	return nil
}

func (s *Server) createPlaylist(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Name     string   `json:"name"`
		TrackIDs []string `json:"trackIds"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	name, err := playlistName(in.Name)
	if err != nil {
		return err
	}
	var id string
	if err := s.db.QueryRow(r.Context(), `INSERT INTO playlists (owner_id, name) VALUES ($1, $2) RETURNING id::text`, userOf(r).ID, name).Scan(&id); err != nil {
		return err
	}
	if err := s.appendItems(r, id, in.TrackIDs); err != nil {
		return err
	}
	list, err := s.playlists(r, id)
	if err != nil {
		return err
	}
	writeJSON(w, 201, list[0])
	return nil
}

func (s *Server) getPlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownPlaylist(r)
	if err != nil {
		return err
	}
	list, err := s.playlists(r, id)
	if err != nil {
		return err
	}
	q := strings.Replace(trackSQL(r), " FROM tracks t", ", i.id FROM playlist_items i JOIN tracks t ON t.id = i.track_id", 1)
	rows, err := s.db.Query(r.Context(), q+` AND i.playlist_id = $2::uuid ORDER BY i.pos, i.id`, userOf(r).ID, id)
	if err != nil {
		return err
	}
	tracks, err := scanTracks(rows, true)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"playlist": list[0], "tracks": tracks})
	return nil
}

func (s *Server) renamePlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownPlaylist(r)
	if err != nil {
		return err
	}
	var in struct{ Name string }
	if err := decode(r, &in); err != nil {
		return err
	}
	name, err := playlistName(in.Name)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `UPDATE playlists SET name = $2, updated_at = now() WHERE id = $1`, id, name)
	w.WriteHeader(204)
	return err
}

func (s *Server) deletePlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownPlaylist(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `DELETE FROM playlists WHERE id = $1`, id)
	w.WriteHeader(204)
	return err
}

// appendItems adds tracks (in the given order) to the end; tracks the user can't see are skipped.
func (s *Server) appendItems(r *http.Request, id string, trackIDs []string) error {
	if len(trackIDs) == 0 {
		return nil
	}
	if len(trackIDs) > 5000 {
		return errBad("一次最多加入 5000 首")
	}
	_, err := s.db.Exec(r.Context(), `INSERT INTO playlist_items (playlist_id, track_id, pos)
		SELECT $1::uuid, t.id, (SELECT coalesce(max(pos), 0) FROM playlist_items WHERE playlist_id = $1::uuid) + u.ord
		FROM unnest($2::text[]) WITH ORDINALITY u(tid, ord) JOIN tracks t ON t.id::text = u.tid
		WHERE `+trackVisible(r), id, trackIDs)
	if err == nil {
		_, err = s.db.Exec(r.Context(), `UPDATE playlists SET updated_at = now() WHERE id = $1`, id)
	}
	return err
}

func (s *Server) addPlaylistItems(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownPlaylist(r)
	if err != nil {
		return err
	}
	var in struct {
		TrackIDs []string `json:"trackIds"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if err := s.appendItems(r, id, in.TrackIDs); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// reorderPlaylist takes every item id of the playlist in the new order.
func (s *Server) reorderPlaylist(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownPlaylist(r)
	if err != nil {
		return err
	}
	var in struct {
		ItemIDs []int64 `json:"itemIds"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	err = pgx.BeginFunc(r.Context(), s.db, func(tx pgx.Tx) error {
		var n int
		if err := tx.QueryRow(r.Context(), `SELECT count(*) FROM playlist_items WHERE playlist_id = $1`, id).Scan(&n); err != nil {
			return err
		}
		tag, err := tx.Exec(r.Context(), `UPDATE playlist_items i SET pos = u.ord FROM unnest($2::bigint[]) WITH ORDINALITY u(item, ord)
			WHERE i.id = u.item AND i.playlist_id = $1`, id, in.ItemIDs)
		if err != nil {
			return err
		}
		// A duplicate or foreign id updates fewer rows than were sent: the list must be exactly this playlist's items.
		if int(tag.RowsAffected()) != len(in.ItemIDs) || n != len(in.ItemIDs) {
			return errBad("播放清單已經變更，請重新整理")
		}
		_, err = tx.Exec(r.Context(), `UPDATE playlists SET updated_at = now() WHERE id = $1`, id)
		return err
	})
	if err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) removePlaylistItem(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownPlaylist(r)
	if err != nil {
		return err
	}
	tag, err := s.db.Exec(r.Context(), `DELETE FROM playlist_items WHERE playlist_id = $1 AND id::text = $2`, id, r.PathValue("item"))
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("播放清單裡沒有這首歌")
	}
	_, err = s.db.Exec(r.Context(), `UPDATE playlists SET updated_at = now() WHERE id = $1`, id)
	w.WriteHeader(204)
	return err
}
