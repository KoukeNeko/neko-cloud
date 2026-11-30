package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image/jpeg"
	"io"
	"io/fs"
	"log"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/rwcarlsen/goexif/exif"
)

func (s *Server) wakeWorkers() { s.signal(s.jobWake, sigJobs) }

func (s *Server) enqueue(ctx context.Context, kind string, payload any) error {
	queued, err := queueJob(ctx, s.db, kind, payload)
	if queued {
		s.wakeWorkers()
	}
	return err
}

func queueJob(ctx context.Context, db interface {
	Exec(context.Context, string, ...any) (pgconn.CommandTag, error)
}, kind string, payload any) (bool, error) {
	b, _ := json.Marshal(payload)
	// A signed-in request (an upload, a backup, a rescan) has someone waiting on it, so its jobs go ahead of
	// a library scan's backlog: claims run in run_after order, and these get the earliest possible one.
	if ctx.Value(ctxKey{}) != nil {
		tag, err := db.Exec(ctx, `UPDATE jobs SET run_after='-infinity' WHERE status='queued' AND kind=$1 AND payload=$2::jsonb`, kind, b)
		if err != nil || tag.RowsAffected() > 0 {
			return err == nil, err
		}
		_, err = db.Exec(ctx, `INSERT INTO jobs (kind, payload, run_after) VALUES ($1, $2::jsonb, '-infinity')`, kind, b)
		return err == nil, err
	}
	// Skip if an identical job is already waiting.
	tag, err := db.Exec(ctx, `INSERT INTO jobs (kind, payload) SELECT $1, $2::jsonb
		WHERE NOT EXISTS (SELECT 1 FROM jobs WHERE status='queued' AND kind=$1 AND payload=$2::jsonb)`, kind, b)
	return err == nil && tag.RowsAffected() > 0, err
}

func (s *Server) runWorkers(ctx context.Context) {
	host, _ := os.Hostname()
	name := host + " · " + s.cfg.Role // stable across restarts, so the list does not fill with dead PIDs
	go s.backfill(ctx)
	var wg sync.WaitGroup
	for i := range s.cfg.Workers {
		// With two or more workers, the first indexes only songs, so a photo backlog never holds up music.
		kinds := jobKinds
		if i == 0 && s.cfg.Workers > 1 {
			kinds = musicJobKinds
		}
		wg.Go(func() {
			for ctx.Err() == nil {
				if worked, err := s.runOneJob(ctx, kinds); err != nil || !worked {
					select {
					case <-ctx.Done():
					case <-s.jobWake:
					case <-time.After(2 * time.Second):
					}
				}
			}
		})
	}
	var purged time.Time
	for ctx.Err() == nil {
		if err := s.reclaimExpiredJobs(ctx); err != nil && ctx.Err() == nil {
			log.Printf("reclaim jobs: %v", err)
		}
		s.db.Exec(ctx, `INSERT INTO workers (name, last_seen, role, version) VALUES ($1, now(), $2, $3)
			ON CONFLICT (name) DO UPDATE SET last_seen = now(), role = $2, version = $3`, name, s.cfg.Role, version)
		if time.Since(purged) > time.Hour {
			purged = time.Now()
			if err := s.purgeTrash(ctx); err != nil {
				log.Printf("purge trash: %v", err)
			}
		}
		select {
		case <-ctx.Done():
		case <-time.After(10 * time.Second):
		}
	}
	wg.Wait()
}

func (s *Server) reclaimExpiredJobs(ctx context.Context) error {
	tag, err := s.db.Exec(ctx, `UPDATE jobs
		SET status = CASE WHEN attempts < 3 THEN 'queued' ELSE 'failed' END,
		    error = 'worker stopped renewing the job lease', run_after = now(), updated_at = now(), lease_id = NULL
		WHERE status='running' AND updated_at < now() - interval '15 minutes'`)
	if err == nil && tag.RowsAffected() > 0 {
		s.wakeWorkers()
	}
	return err
}

// runOneJob claims and runs one job. Reports false when the queue was empty.
func (s *Server) runOneJob(ctx context.Context, kinds []string) (bool, error) {
	var id int64
	var kind, lease string
	var payload []byte
	var attempts int
	err := pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		// Claims take turns, so the NOT EXISTS below sees a copy another worker claimed a moment ago.
		if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext('claim_job'))`); err != nil {
			return err
		}
		return tx.QueryRow(ctx, `
			UPDATE jobs SET status='running', attempts=attempts+1, updated_at=now(), lease_id=gen_random_uuid()
			WHERE id = (SELECT id FROM jobs j WHERE status='queued' AND run_after <= now()
			            -- A copy of a running job waits: two scans of one library at once double the disk load.
			            AND NOT EXISTS (SELECT 1 FROM jobs r WHERE r.status='running' AND r.kind=j.kind AND r.payload=j.payload)
			            AND j.kind = ANY($1)
		            ORDER BY run_after, id FOR UPDATE SKIP LOCKED LIMIT 1)
			RETURNING id, kind, payload, attempts, lease_id::text`, kinds).Scan(&id, &kind, &payload, &attempts, &lease)
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	jobCtx, cancel := context.WithCancel(ctx)
	heartbeatDone := make(chan struct{})
	go func() {
		defer close(heartbeatDone)
		ticker := time.NewTicker(30 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-jobCtx.Done():
				return
			case <-ticker.C:
				renewCtx, stop := context.WithTimeout(jobCtx, 25*time.Second)
				tag, err := s.db.Exec(renewCtx, `UPDATE jobs SET updated_at=now()
					WHERE id=$1 AND lease_id=$2::uuid AND status='running'`, id, lease)
				stop()
				if err != nil {
					// A busy disk can make one renewal miss its 25 s; the 15-minute lease covers the next tries.
					log.Printf("job %d %s: renew lease: %v", id, kind, err)
					continue
				}
				if tag.RowsAffected() == 0 { // reclaimed or deleted: another worker owns it now, or it was dropped
					cancel()
					return
				}
			}
		}
	}()
	err = s.performJob(jobCtx, kind, payload)
	stopped := jobCtx.Err() != nil
	cancel()
	<-heartbeatDone
	if stopped {
		// A graceful shutdown or a failed heartbeat can give the job back immediately.
		// The lease predicate prevents an old worker from changing a newer worker's job.
		releaseCtx, stop := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer stop()
		_, err := s.db.Exec(releaseCtx, `UPDATE jobs SET status='queued', attempts=attempts-1,
			updated_at=now(), lease_id=NULL WHERE id=$1 AND lease_id=$2::uuid AND status='running'`, id, lease)
		return true, err
	}
	if err == nil {
		_, err = s.db.Exec(ctx, `UPDATE jobs SET status='done', error=NULL, updated_at=now(), lease_id=NULL
			WHERE id=$1 AND lease_id=$2::uuid AND status='running'`, id, lease)
		return true, err
	}
	log.Printf("job %d %s failed (attempt %d): %v", id, kind, attempts, err)
	if attempts < 3 {
		_, err = s.db.Exec(ctx, `UPDATE jobs SET status='queued', error=$3, run_after=now() + $4 * interval '30 seconds',
			updated_at=now(), lease_id=NULL WHERE id=$1 AND lease_id=$2::uuid AND status='running'`, id, lease, err.Error(), attempts)
	} else {
		_, err = s.db.Exec(ctx, `UPDATE jobs SET status='failed', error=$3, updated_at=now(), lease_id=NULL
			WHERE id=$1 AND lease_id=$2::uuid AND status='running'`, id, lease, err.Error())
	}
	return true, err
}

func (s *Server) performJob(ctx context.Context, kind string, payload []byte) error {
	var p map[string]string
	if err := json.Unmarshal(payload, &p); err != nil {
		return err
	}
	run, ok := jobHandlers[kind]
	if !ok {
		return fmt.Errorf("unknown job kind %q", kind)
	}
	return run(s, ctx, p)
}

// jobHandlers is every job kind this build runs. Workers claim only these, so an older worker
// beside a newer API leaves a new kind queued for an updated worker instead of failing it.
var jobHandlers = map[string]func(*Server, context.Context, map[string]string) error{
	"scan_library": func(s *Server, ctx context.Context, p map[string]string) error { return s.jobScan(ctx, p["library"]) },
	"index_asset":  func(s *Server, ctx context.Context, p map[string]string) error { return s.jobIndex(ctx, p["asset"]) },
	"geo_asset":    func(s *Server, ctx context.Context, p map[string]string) error { return s.jobGeo(ctx, p["asset"]) },
	"ml_asset":     func(s *Server, ctx context.Context, p map[string]string) error { return s.jobML(ctx, p["asset"]) },
	"index_track": func(s *Server, ctx context.Context, p map[string]string) error {
		return s.jobIndexTrack(ctx, p["track"])
	},
}

var jobKinds = slices.Collect(maps.Keys(jobHandlers))

var musicJobKinds = []string{"index_track"}

func skipDir(name string) bool {
	return strings.HasPrefix(name, ".neko") || name == "@eaDir" || name == "#recycle" || name == "#snapshot" || name == ".git"
}

// jobScan walks a library. Missing files are marked first, so that index jobs
// for new paths can match a moved file's old row by hash.
func (s *Server) jobScan(ctx context.Context, libID string) error {
	l, err := s.library(ctx, libID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // library was removed
	} else if err != nil {
		return err
	}
	if l.Photos {
		type seen struct {
			rel  string
			info fs.FileInfo
		}
		var files []seen
		root, err := openRoot(l)
		if err != nil {
			return err
		}
		defer root.Close()
		start := l.PhotoFolder
		if start == "" {
			start = "."
		}
		err = fs.WalkDir(root.FS(), start, func(p string, d fs.DirEntry, err error) error {
			if ctx.Err() != nil { // lease lost or shutting down: a walk of a large library runs for hours otherwise
				return ctx.Err()
			}
			if err != nil {
				if p == start {
					return err
				}
				log.Printf("scan %s: skipped %s: %v", l.Name, p, err) // unreadable subfolder (often NAS permissions): keep scanning
				return nil
			}
			if d.IsDir() {
				if p != start && skipDir(d.Name()) {
					return filepath.SkipDir
				}
				return nil
			}
			if mediaKind(d.Name()) == "" || !d.Type().IsRegular() {
				return nil
			}
			info, err := d.Info()
			if err != nil {
				return nil
			}
			if !utf8.ValidString(p) { // Postgres text can't hold it, and one such name would fail the whole scan
				log.Printf("scan %s: skipped %q: file name is not UTF-8", l.Name, p)
				return nil
			}
			files = append(files, seen{p, info})
			return nil
		})
		if err != nil {
			return err
		}
		paths := make([]string, len(files))
		for i, f := range files {
			paths[i] = f.rel
		}
		if _, err := s.db.Exec(ctx, `UPDATE assets SET missing = true WHERE library_id=$1 AND NOT missing AND deleted_at IS NULL
			AND NOT (rel_path = ANY($2))
			AND EXISTS (SELECT 1 FROM libraries WHERE id=$1 AND photos AND photo_folder=$3)`, l.ID, paths, l.PhotoFolder); err != nil {
			return err
		}
		for _, f := range files {
			if err := s.trackFile(ctx, l.ID, f.rel, f.info); err != nil {
				if ctx.Err() != nil {
					return err
				}
				log.Printf("scan %s: skipped %s: %v", l.Name, f.rel, err) // one bad file must not stop the rest
			}
		}
	}
	if err := s.scanMusic(ctx, l); err != nil { // music.go
		return err
	}
	if !l.Photos {
		return nil
	}
	// Rows indexed before locations were stored: read just their location.
	rows, err := s.db.Query(ctx, `SELECT id FROM assets WHERE library_id=$1 AND thumb_ready AND NOT geo_checked AND NOT missing AND deleted_at IS NULL`, l.ID)
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := s.enqueue(ctx, "geo_asset", map[string]string{"asset": id}); err != nil {
			return err
		}
	}
	return nil
}

func (s *Server) jobIndex(ctx context.Context, assetID string) error {
	var libID, rel, kind string
	err := s.db.QueryRow(ctx, `SELECT library_id, rel_path, kind FROM assets WHERE id=$1 AND NOT missing AND deleted_at IS NULL`, assetID).Scan(&libID, &rel, &kind)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	} else if err != nil {
		return err
	}
	l, err := s.library(ctx, libID)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	sum, err := hashFileContext(ctx, root, rel)
	if err != nil {
		return err
	}
	full := filepath.Join(l.Path, filepath.FromSlash(rel))

	// Same bytes as a missing asset: the file was moved. Keep the old identity.
	var oldID string
	err = s.db.QueryRow(ctx, `SELECT id FROM assets WHERE library_id=$1 AND sha256=$2 AND missing AND deleted_at IS NULL AND id<>$3
		AND ($4 = '' OR starts_with(rel_path, $4 || '/')) LIMIT 1`, libID, sum, assetID, l.PhotoFolder).Scan(&oldID)
	if err == nil {
		tx, err := s.db.Begin(ctx)
		if err != nil {
			return err
		}
		defer tx.Rollback(ctx)
		if _, err := tx.Exec(ctx, `DELETE FROM assets WHERE id=$1`, assetID); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE assets SET rel_path=$2, missing=false WHERE id=$1`, oldID, rel); err != nil {
			return err
		}
		if err := tx.Commit(ctx); err != nil {
			return err
		}
		assetID = oldID
		var ready bool
		s.db.QueryRow(ctx, `SELECT thumb_ready FROM assets WHERE id=$1`, assetID).Scan(&ready)
		if ready {
			return nil
		}
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return err
	}

	thumb := s.thumbPath(assetID)
	if err := os.MkdirAll(filepath.Dir(thumb), 0o755); err != nil {
		return err
	}
	in, err := hoovInput(full, thumb+".head")
	if err != nil {
		return err
	}
	defer os.Remove(thumb + ".head")
	pr := s.probe(ctx, in)
	if kind == "image" {
		readExif(root, rel, &pr)
	}
	src := in
	if isRaw(rel) {
		// ffmpeg can't develop RAW; use the camera's embedded JPEG preview.
		prev := thumb + ".raw.jpg"
		if err := extractPreview(full, prev); err == nil {
			defer os.Remove(prev)
			src = prev
			if p := s.probe(ctx, prev); p.width != nil {
				pr.width, pr.height = p.width, p.height
			}
		}
	}
	if err := s.makeThumb(ctx, src, thumb, kind, pr.durationMs); err != nil {
		return err
	}
	var motion *int64
	if ext := strings.ToLower(filepath.Ext(rel)); kind == "image" && (ext == ".jpg" || ext == ".jpeg") {
		if st, err := os.Stat(full); err == nil && st.Size() < 64<<20 {
			if data, err := os.ReadFile(full); err == nil {
				if off := findMotionOffset(data); off > 0 {
					motion = &off
				}
			}
		}
	}
	var place *string
	if pr.lat != nil {
		place = s.placeName(*pr.lat, *pr.lon)
	}
	// ffmpeg auto-rotates thumbnails; store display orientation so clients can lay out before decoding.
	if pr.width != nil && pr.height != nil {
		if f, err := os.Open(thumb); err == nil {
			c, err := jpeg.DecodeConfig(f)
			f.Close()
			if err == nil && c.Width != c.Height && (c.Width < c.Height) != (*pr.width < *pr.height) {
				pr.width, pr.height = pr.height, pr.width
			}
		}
	}
	_, err = s.db.Exec(ctx, `UPDATE assets SET sha256=$2, taken_at=$3, width=$4, height=$5, duration_ms=$6, lat=$7, lon=$8, geo_checked=true, thumb_ready=true,
		motion_offset=$9, place=$10, ml_done=false WHERE id=$1`,
		assetID, sum, pr.taken, pr.width, pr.height, pr.durationMs, pr.lat, pr.lon, motion, place)
	if err != nil {
		return err
	}
	if err := s.pairLivePhoto(ctx, assetID); err != nil {
		return err
	}
	if s.cfg.MLURL != "" && kind == "image" {
		return s.enqueue(ctx, "ml_asset", map[string]string{"asset": assetID})
	}
	return nil
}

// jobGeo backfills the location of an asset indexed before locations were stored.
func (s *Server) jobGeo(ctx context.Context, assetID string) error {
	var libID, rel, kind string
	err := s.db.QueryRow(ctx, `SELECT library_id, rel_path, kind FROM assets WHERE id=$1 AND NOT missing AND deleted_at IS NULL`, assetID).Scan(&libID, &rel, &kind)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	} else if err != nil {
		return err
	}
	l, err := s.library(ctx, libID)
	if err != nil {
		return err
	}
	var pr probeResult
	if kind == "image" {
		root, err := os.OpenRoot(l.Path)
		if err != nil {
			return err
		}
		defer root.Close()
		readExif(root, rel, &pr)
	} else {
		pr = s.probe(ctx, filepath.Join(l.Path, filepath.FromSlash(rel)))
	}
	var place *string
	if pr.lat != nil {
		place = s.placeName(*pr.lat, *pr.lon)
	}
	_, err = s.db.Exec(ctx, `UPDATE assets SET lat=$2, lon=$3, place=$4, geo_checked=true WHERE id=$1`, assetID, pr.lat, pr.lon, place)
	return err
}

func hashFileContext(ctx context.Context, root *os.Root, rel string) (string, error) {
	f, err := root.Open(rel)
	if err != nil {
		return "", err
	}
	defer f.Close()
	if info, err := f.Stat(); err != nil {
		return "", err
	} else if !info.Mode().IsRegular() {
		return "", fmt.Errorf("%s is not a regular file", rel)
	}
	h := sha256.New()
	if _, err := io.Copy(h, cancelReader{ctx, f}); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

type cancelReader struct {
	context.Context
	io.Reader
}

func (r cancelReader) Read(p []byte) (int, error) {
	if err := r.Err(); err != nil {
		return 0, err
	}
	return r.Reader.Read(p)
}

type probeResult struct {
	width, height, durationMs *int
	taken                     *time.Time
	lat, lon                  *float64
}

// parseISO6709 reads the "+25.0330+121.5654/" location tag phones write into videos.
func parseISO6709(s string) (lat, lon float64, ok bool) {
	s = strings.TrimSuffix(strings.TrimSpace(s), "/")
	if len(s) < 4 {
		return 0, 0, false
	}
	i := strings.IndexAny(s[1:], "+-")
	if i < 0 {
		return 0, 0, false
	}
	rest := s[i+1:]
	if j := strings.IndexAny(rest[1:], "+-"); j >= 0 {
		rest = rest[:j+1] // drop altitude
	}
	lat, e1 := strconv.ParseFloat(s[:i+1], 64)
	lon, e2 := strconv.ParseFloat(rest, 64)
	return lat, lon, e1 == nil && e2 == nil && validLatLon(lat, lon)
}

// validLatLon rejects out-of-range values and the 0,0 many cameras write when they have no fix.
func validLatLon(lat, lon float64) bool {
	return lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180 && !(lat == 0 && lon == 0)
}

func (s *Server) probe(ctx context.Context, file string) probeResult {
	var pr probeResult
	out, err := exec.CommandContext(ctx, s.cfg.FFprobe, "-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_stream_groups", file).Output()
	if err != nil {
		return pr
	}
	var j struct {
		Streams []struct {
			CodecType string `json:"codec_type"`
			Width     int    `json:"width"`
			Height    int    `json:"height"`
		} `json:"streams"`
		StreamGroups []struct {
			Type       string `json:"type"`
			Components []struct {
				Width  int `json:"width"`
				Height int `json:"height"`
			} `json:"components"`
		} `json:"stream_groups"`
		Format struct {
			Duration string            `json:"duration"`
			Tags     map[string]string `json:"tags"`
		} `json:"format"`
	}
	if json.Unmarshal(out, &j) != nil {
		return pr
	}
	for _, st := range j.Streams {
		if st.CodecType == "video" && st.Width > 0 {
			w, h := st.Width, st.Height
			pr.width, pr.height = &w, &h
			break
		}
	}
	for _, g := range j.StreamGroups { // a HEIC's streams are its 512 px tiles; the grid has the real size
		if g.Type == "Tile Grid" && len(g.Components) > 0 && g.Components[0].Width > 0 {
			w, h := g.Components[0].Width, g.Components[0].Height
			pr.width, pr.height = &w, &h
		}
	}
	if d, err := strconv.ParseFloat(j.Format.Duration, 64); err == nil && d > 0.05 {
		ms := int(d * 1000)
		pr.durationMs = &ms
	}
	if t, err := time.Parse(time.RFC3339Nano, j.Format.Tags["creation_time"]); err == nil {
		pr.taken = &t
	}
	for _, k := range []string{"location", "com.apple.quicktime.location.ISO6709"} {
		if lat, lon, ok := parseISO6709(j.Format.Tags[k]); ok {
			pr.lat, pr.lon = &lat, &lon
			break
		}
	}
	return pr
}

// readExif fills the capture time and GPS position from EXIF when present.
// shortcut: goexif reads JPEG/TIFF-based files; other containers work only if they hold a plain "Exif\0\0" block (HEIC, CR3). Upgrade to exiftool for XMP-only or odd files.
func readExif(root *os.Root, rel string, pr *probeResult) {
	f, err := root.Open(rel)
	if err != nil {
		return
	}
	defer f.Close()
	x, err := exif.Decode(f)
	if err != nil {
		// HEIC/CR3 keep a plain EXIF block inside their own container.
		blk := exifBlock(root, rel)
		if blk == nil {
			return
		}
		if x, err = exif.Decode(bytes.NewReader(blk)); err != nil {
			return
		}
	}
	if t, err := x.DateTime(); err == nil {
		pr.taken = &t
	}
	if lat, lon, err := x.LatLong(); err == nil && validLatLon(lat, lon) {
		pr.lat, pr.lon = &lat, &lon
	}
}

// hoovInput is how ffmpeg should open file. Some iPhone clips start with an empty placeholder moov inside a
// top-level "hoov" box; ffmpeg reads that one, skips the real moov at the end and finds no frames. For those,
// ffmpeg reads a copy of the first bytes with the box renamed "skip" (written to head), then the rest of
// the file in place, so the clip is never copied or changed.
func hoovInput(file, head string) (string, error) {
	f, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer f.Close()
	b := make([]byte, 64)
	n, _ := io.ReadFull(f, b)
	b = b[:n]
	if len(b) < 16 || string(b[4:8]) != "ftyp" || strings.Contains(file, "|") {
		return file, nil
	}
	at := int(binary.BigEndian.Uint32(b))
	if at < 8 || at+8 > len(b) || string(b[at+4:at+8]) != "hoov" {
		return file, nil
	}
	b = b[:at+8]
	copy(b[at+4:], "skip")
	if err := os.WriteFile(head, b, 0o644); err != nil {
		return "", err
	}
	return fmt.Sprintf("concat:%s|subfile,,start,%d,end,0,,:%s", head, at+8, file), nil
}

func (s *Server) makeThumb(ctx context.Context, src, dst, kind string, durationMs *int) error {
	args := []string{"-v", "error", "-y"}
	if kind == "video" && durationMs != nil && *durationMs > 2000 {
		args = append(args, "-ss", "1")
	}
	tmp := dst + ".tmp.jpg"
	args = append(args, "-i", src, "-frames:v", "1",
		scaleFlag(src), "scale='min(512,iw)':'min(512,ih)':force_original_aspect_ratio=decrease", "-q:v", "4", tmp)
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	if out, err := exec.CommandContext(ctx, s.cfg.FFmpeg, args...).CombinedOutput(); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("ffmpeg: %v: %s", err, strings.TrimSpace(string(out)))
	}
	return os.Rename(tmp, dst)
}

// scaleFlag picks how to pass a scale filter for src. ffmpeg 8.1 stitches the tile grid of an
// iPhone HEIC in a filtergraph of its own, which refuses a -vf but feeds a -filter_complex.
func scaleFlag(src string) string {
	switch strings.ToLower(filepath.Ext(src)) {
	case ".heic", ".heif":
		return "-filter_complex"
	}
	return "-vf"
}
