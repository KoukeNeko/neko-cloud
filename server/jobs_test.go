package main

import (
	"context"
	"image/jpeg"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"testing"
)

func TestExpiredJobIsRecoveredAfterStartup(t *testing.T) {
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
	defer s.db.Close()
	var id int64
	err = s.db.QueryRow(ctx, `INSERT INTO jobs (kind, payload, status, attempts, lease_id)
		VALUES ('scan_library','{"library":"00000000-0000-0000-0000-000000000000"}','running',1,gen_random_uuid()) RETURNING id`).Scan(&id)
	if err != nil {
		t.Fatal(err)
	}
	defer s.db.Exec(ctx, `DELETE FROM jobs WHERE id=$1`, id)
	check := func(want string, leased bool) {
		t.Helper()
		var status string
		var hasLease bool
		if err := s.db.QueryRow(ctx, `SELECT status, lease_id IS NOT NULL FROM jobs WHERE id=$1`, id).
			Scan(&status, &hasLease); err != nil {
			t.Fatal(err)
		}
		if status != want || hasLease != leased {
			t.Fatalf("job status = %s, leased = %t, want %s, %t", status, hasLease, want, leased)
		}
	}
	if err := s.reclaimExpiredJobs(ctx); err != nil {
		t.Fatal(err)
	}
	check("running", true)
	if _, err := s.db.Exec(ctx, `UPDATE jobs SET updated_at=now() - interval '16 minutes' WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	if err := s.reclaimExpiredJobs(ctx); err != nil {
		t.Fatal(err)
	}
	check("queued", false)
	drain(t, s)
	check("done", false)
}

func TestDuplicateJobWaitsForRunningOne(t *testing.T) {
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
	defer s.db.Close()
	payload := `{"library":"00000000-0000-0000-0000-00000000dup1"}`
	var running, queued int64
	if err := s.db.QueryRow(ctx, `INSERT INTO jobs (kind, payload, status, attempts, lease_id)
		VALUES ('scan_library', $1, 'running', 1, gen_random_uuid()) RETURNING id`, payload).Scan(&running); err != nil {
		t.Fatal(err)
	}
	if err := s.db.QueryRow(ctx, `INSERT INTO jobs (kind, payload) VALUES ('scan_library', $1) RETURNING id`, payload).Scan(&queued); err != nil {
		t.Fatal(err)
	}
	defer s.db.Exec(ctx, `DELETE FROM jobs WHERE id = ANY($1)`, []int64{running, queued})
	for {
		worked, err := s.runOneJob(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if !worked {
			break
		}
	}
	var status string
	if err := s.db.QueryRow(ctx, `SELECT status FROM jobs WHERE id=$1`, queued).Scan(&status); err != nil {
		t.Fatal(err)
	}
	if status != "queued" {
		t.Fatalf("duplicate of a running job was claimed: status %s", status)
	}
}

// An iPhone HEIC is a grid of 512 px tiles; the thumbnail and stored size must be the whole picture.
func TestHEICGridThumb(t *testing.T) {
	cfg := loadConfig()
	out, err := exec.Command(cfg.FFmpeg, "-version").Output()
	if err != nil {
		t.Skip("ffmpeg not on PATH")
	}
	// Older ffmpeg reads one tile; the image ships 8.1 (Dockerfile).
	if m := regexp.MustCompile(`version n?(\d+)\.(\d+)`).FindSubmatch(out); m != nil {
		if major, minor := atoi(m[1]), atoi(m[2]); major < 8 || major == 8 && minor < 1 {
			t.Skipf("ffmpeg %s.%s stitches no HEIC tile grids; needs 8.1", m[1], m[2])
		}
	}
	s := &Server{cfg: cfg}
	pr := s.probe(context.Background(), "testdata/grid.heic")
	if pr.width == nil || *pr.width != 1200 || *pr.height != 800 {
		t.Fatalf("probe size = %v x %v, want 1200 x 800", pr.width, pr.height)
	}
	dst := filepath.Join(t.TempDir(), "t.jpg")
	if err := s.makeThumb(context.Background(), "testdata/grid.heic", dst, "image", nil); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(dst)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	c, err := jpeg.DecodeConfig(f)
	if err != nil {
		t.Fatal(err)
	}
	if c.Width != 512 || c.Height != 341 {
		t.Fatalf("thumb %dx%d, want 512x341", c.Width, c.Height)
	}
}

func atoi(b []byte) int { n, _ := strconv.Atoi(string(b)); return n }
