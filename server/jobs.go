package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/rwcarlsen/goexif/exif"
)

func (s *Server) enqueue(ctx context.Context, kind string, payload any) error {
	b, _ := json.Marshal(payload)
	// Skip if an identical job is already waiting.
	_, err := s.db.Exec(ctx, `INSERT INTO jobs (kind, payload) SELECT $1, $2::jsonb
		WHERE NOT EXISTS (SELECT 1 FROM jobs WHERE status='queued' AND kind=$1 AND payload=$2::jsonb)`, kind, b)
	return err
}

func (s *Server) runWorkers(ctx context.Context) {
	host, _ := os.Hostname()
	name := host + " · " + s.cfg.Role // stable across restarts, so the list does not fill with dead PIDs
	s.db.Exec(ctx, `UPDATE jobs SET status='queued' WHERE status='running' AND updated_at < now() - interval '15 minutes'`)
	var wg sync.WaitGroup
	for range s.cfg.Workers {
		wg.Go(func() {
			for ctx.Err() == nil {
				if worked, err := s.runOneJob(ctx); err != nil || !worked {
					select {
					case <-ctx.Done():
					case <-time.After(2 * time.Second):
					}
				}
			}
		})
	}
	for ctx.Err() == nil {
		s.db.Exec(ctx, `INSERT INTO workers (name, last_seen) VALUES ($1, now())
			ON CONFLICT (name) DO UPDATE SET last_seen = now()`, name)
		select {
		case <-ctx.Done():
		case <-time.After(10 * time.Second):
		}
	}
	wg.Wait()
}

// runOneJob claims and runs one job. Reports false when the queue was empty.
func (s *Server) runOneJob(ctx context.Context) (bool, error) {
	var id int64
	var kind string
	var payload []byte
	var attempts int
	err := s.db.QueryRow(ctx, `
		UPDATE jobs SET status='running', attempts=attempts+1, updated_at=now()
		WHERE id = (SELECT id FROM jobs WHERE status='queued' AND run_after <= now()
		            ORDER BY id FOR UPDATE SKIP LOCKED LIMIT 1)
		RETURNING id, kind, payload, attempts`).Scan(&id, &kind, &payload, &attempts)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	var p map[string]string
	json.Unmarshal(payload, &p)
	switch kind {
	case "scan_library":
		err = s.jobScan(ctx, p["library"])
	case "index_asset":
		err = s.jobIndex(ctx, p["asset"])
	default:
		err = fmt.Errorf("unknown job kind %q", kind)
	}
	if err == nil {
		_, err = s.db.Exec(ctx, `UPDATE jobs SET status='done', error=NULL, updated_at=now() WHERE id=$1`, id)
		return true, err
	}
	log.Printf("job %d %s failed (attempt %d): %v", id, kind, attempts, err)
	if attempts < 3 {
		_, err = s.db.Exec(ctx, `UPDATE jobs SET status='queued', error=$2, run_after=now() + $3 * interval '30 seconds', updated_at=now() WHERE id=$1`, id, err.Error(), attempts)
	} else {
		_, err = s.db.Exec(ctx, `UPDATE jobs SET status='failed', error=$2, updated_at=now() WHERE id=$1`, id, err.Error())
	}
	return true, err
}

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
	type seen struct {
		rel  string
		info fs.FileInfo
	}
	var files []seen
	err = filepath.WalkDir(l.Path, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if p == l.Path {
				return err
			}
			return nil // unreadable subfolder: skip, keep scanning
		}
		if d.IsDir() {
			if p != l.Path && skipDir(d.Name()) {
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
		rel, _ := filepath.Rel(l.Path, p)
		files = append(files, seen{filepath.ToSlash(rel), info})
		return nil
	})
	if err != nil {
		return err
	}
	paths := make([]string, len(files))
	for i, f := range files {
		paths[i] = f.rel
	}
	if _, err := s.db.Exec(ctx, `UPDATE assets SET missing = true WHERE library_id=$1 AND NOT missing AND NOT (rel_path = ANY($2))`, l.ID, paths); err != nil {
		return err
	}
	for _, f := range files {
		if err := s.trackFile(ctx, l.ID, f.rel, f.info); err != nil {
			return err
		}
	}
	return nil
}

func (s *Server) jobIndex(ctx context.Context, assetID string) error {
	var libID, rel, kind string
	err := s.db.QueryRow(ctx, `SELECT library_id, rel_path, kind FROM assets WHERE id=$1 AND NOT missing`, assetID).Scan(&libID, &rel, &kind)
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
	sum, err := hashFile(root, rel)
	if err != nil {
		return err
	}
	full := filepath.Join(l.Path, filepath.FromSlash(rel))

	// Same bytes as a missing asset: the file was moved. Keep the old identity.
	var oldID string
	err = s.db.QueryRow(ctx, `SELECT id FROM assets WHERE library_id=$1 AND sha256=$2 AND missing AND id<>$3 LIMIT 1`, libID, sum, assetID).Scan(&oldID)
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

	pr := s.probe(ctx, full)
	if kind == "image" {
		if t, ok := exifTime(root, rel); ok {
			pr.taken = &t
		}
	}
	thumb := s.thumbPath(assetID)
	if err := os.MkdirAll(filepath.Dir(thumb), 0o755); err != nil {
		return err
	}
	if err := s.makeThumb(ctx, full, thumb, kind, pr.durationMs); err != nil {
		return err
	}
	_, err = s.db.Exec(ctx, `UPDATE assets SET sha256=$2, taken_at=$3, width=$4, height=$5, duration_ms=$6, thumb_ready=true WHERE id=$1`,
		assetID, sum, pr.taken, pr.width, pr.height, pr.durationMs)
	return err
}

func hashFile(root *os.Root, rel string) (string, error) {
	f, err := root.Open(rel)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

type probeResult struct {
	width, height, durationMs *int
	taken                     *time.Time
}

func (s *Server) probe(ctx context.Context, file string) probeResult {
	var pr probeResult
	out, err := exec.CommandContext(ctx, s.cfg.FFprobe, "-v", "error", "-print_format", "json", "-show_format", "-show_streams", file).Output()
	if err != nil {
		return pr
	}
	var j struct {
		Streams []struct {
			CodecType string `json:"codec_type"`
			Width     int    `json:"width"`
			Height    int    `json:"height"`
		} `json:"streams"`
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
	if d, err := strconv.ParseFloat(j.Format.Duration, 64); err == nil && d > 0.05 {
		ms := int(d * 1000)
		pr.durationMs = &ms
	}
	if t, err := time.Parse(time.RFC3339Nano, j.Format.Tags["creation_time"]); err == nil {
		pr.taken = &t
	}
	return pr
}

// shortcut: goexif reads JPEG/TIFF-based files only; HEIC falls back to ffprobe's creation_time or mtime. Upgrade to exiftool when HEIC dates matter.
func exifTime(root *os.Root, rel string) (time.Time, bool) {
	f, err := root.Open(rel)
	if err != nil {
		return time.Time{}, false
	}
	defer f.Close()
	x, err := exif.Decode(f)
	if err != nil {
		return time.Time{}, false
	}
	t, err := x.DateTime()
	return t, err == nil
}

func (s *Server) makeThumb(ctx context.Context, src, dst, kind string, durationMs *int) error {
	args := []string{"-v", "error", "-y"}
	if kind == "video" && durationMs != nil && *durationMs > 2000 {
		args = append(args, "-ss", "1")
	}
	tmp := dst + ".tmp.jpg"
	args = append(args, "-i", src, "-frames:v", "1",
		"-vf", "scale='min(512,iw)':'min(512,ih)':force_original_aspect_ratio=decrease", "-q:v", "4", tmp)
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	if out, err := exec.CommandContext(ctx, s.cfg.FFmpeg, args...).CombinedOutput(); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("ffmpeg: %v: %s", err, strings.TrimSpace(string(out)))
	}
	return os.Rename(tmp, dst)
}
