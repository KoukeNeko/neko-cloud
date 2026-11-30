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
	"time"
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
		worked, err := s.runOneJob(ctx, jobKinds)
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

func testServer(t *testing.T, role string) *Server {
	t.Helper()
	dsn := os.Getenv("NEKO_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set NEKO_TEST_DATABASE_URL to a scratch database to run")
	}
	cfg := loadConfig()
	cfg.DatabaseURL, cfg.DataDir, cfg.Role = dsn, t.TempDir(), role
	s, err := openServer(context.Background(), cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(s.db.Close)
	return s
}

// A worker older than the API leaves a job kind it cannot run queued for an updated worker.
func TestUnknownJobKindStaysQueued(t *testing.T) {
	s := testServer(t, "worker")
	ctx := context.Background()
	var id int64
	if err := s.db.QueryRow(ctx, `INSERT INTO jobs (kind, payload) VALUES ('from_the_future', '{}') RETURNING id`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	defer s.db.Exec(ctx, `DELETE FROM jobs WHERE id=$1`, id)
	for {
		worked, err := s.runOneJob(ctx, jobKinds)
		if err != nil {
			t.Fatal(err)
		}
		if !worked {
			break
		}
	}
	var status string
	var attempts int
	if err := s.db.QueryRow(ctx, `SELECT status, attempts FROM jobs WHERE id=$1`, id).Scan(&status, &attempts); err != nil {
		t.Fatal(err)
	}
	if status != "queued" || attempts != 0 {
		t.Fatalf("unknown kind was claimed: %s after %d attempts", status, attempts)
	}
}

// A job a signed-in request queues runs before the ones a scan queued earlier.
func TestRequestJobsGoFirst(t *testing.T) {
	s := testServer(t, "worker")
	bg := context.Background()
	if _, err := queueJob(bg, s.db, "index_track", map[string]string{"track": "00000000-0000-0000-0000-00000000000a"}); err != nil {
		t.Fatal(err)
	}
	if _, err := queueJob(context.WithValue(bg, ctxKey{}, User{}), s.db, "index_track", map[string]string{"track": "00000000-0000-0000-0000-00000000000b"}); err != nil {
		t.Fatal(err)
	}
	defer s.db.Exec(bg, `DELETE FROM jobs WHERE kind='index_track' AND payload->>'track' LIKE '00000000-%'`)
	if _, err := s.runOneJob(bg, jobKinds); err != nil {
		t.Fatal(err)
	}
	var claimed string
	if err := s.db.QueryRow(bg, `SELECT payload->>'track' FROM jobs WHERE kind='index_track' AND attempts > 0 AND payload->>'track' LIKE '00000000-%'`).Scan(&claimed); err != nil || claimed[len(claimed)-1] != 'b' {
		t.Fatalf("claimed %q first: %v", claimed, err)
	}
}

// The music worker takes a song even when older photo jobs are waiting.
func TestMusicWorkerSkipsPhotoBacklog(t *testing.T) {
	s := testServer(t, "worker")
	bg := context.Background()
	queueJob(bg, s.db, "index_asset", map[string]string{"asset": "00000000-0000-0000-0000-0000000000a1"})
	queueJob(bg, s.db, "index_track", map[string]string{"track": "00000000-0000-0000-0000-0000000000b1"})
	defer s.db.Exec(bg, `DELETE FROM jobs WHERE payload->>'asset' = '00000000-0000-0000-0000-0000000000a1' OR payload->>'track' = '00000000-0000-0000-0000-0000000000b1'`)
	if _, err := s.runOneJob(bg, musicJobKinds); err != nil {
		t.Fatal(err)
	}
	var photo, song int
	s.db.QueryRow(bg, `SELECT (SELECT attempts FROM jobs WHERE payload->>'asset' = '00000000-0000-0000-0000-0000000000a1'),
		(SELECT attempts FROM jobs WHERE payload->>'track' = '00000000-0000-0000-0000-0000000000b1')`).Scan(&photo, &song)
	if photo != 0 || song != 1 {
		t.Fatalf("photo attempts %d, song attempts %d", photo, song)
	}
}

// An API process wakes a separate worker through Postgres.
func TestAPIWakesWorkerProcess(t *testing.T) {
	worker, api := testServer(t, "worker"), testServer(t, "api")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go worker.listenSignals(ctx)
	deadline := time.After(10 * time.Second)
	for {
		api.requestReindex() // repeated: the listener may not be subscribed yet
		select {
		case <-worker.kick:
			return
		case <-time.After(200 * time.Millisecond):
		case <-deadline:
			t.Fatal("worker was not woken")
		}
	}
}

// Only one process runs the file index and disk watch; another waits for the lock.
func TestFileLoopsRunOnce(t *testing.T) {
	a, b := testServer(t, "worker"), testServer(t, "worker")
	ctx, cancel := context.WithCancel(context.Background())
	held := make(chan error, 1)
	go func() { held <- a.holdFileLoops(ctx) }()
	deadline := time.Now().Add(10 * time.Second)
	for {
		var locked bool
		a.db.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM pg_locks WHERE locktype='advisory' AND objid::int = hashtext('neko_file_loops') AND granted)`).Scan(&locked)
		if locked {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("first worker never took the lock")
		}
		time.Sleep(50 * time.Millisecond)
	}
	done := make(chan error, 1)
	go func() { done <- b.holdFileLoops(ctx) }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("second worker ran the loops while the first held them")
	}
	cancel()
	<-held
}

// A restart with an unchanged schema must not wait for the table locks a busy worker holds, like a
// long file index transaction.
func TestRestartSkipsAppliedSchema(t *testing.T) {
	s := testServer(t, "api")
	ctx := context.Background()
	tx, err := s.db.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `LOCK TABLE libraries, file_index IN ROW EXCLUSIVE MODE`); err != nil {
		t.Fatal(err)
	}
	start, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	again, err := openServer(start, s.cfg)
	if err != nil {
		t.Fatal(err)
	}
	again.db.Close()
}

// An iPhone clip that opens with a placeholder moov in a "hoov" box is read with that box renamed.
func TestHoovInput(t *testing.T) {
	dir := t.TempDir()
	clip, head := filepath.Join(dir, "IMG_0134.MOV"), filepath.Join(dir, "head")
	ftyp := []byte("\x00\x00\x00\x14ftypqt  \x00\x00\x00\x00qt  ")
	body := append(append([]byte{}, ftyp...), []byte("\x00\x00\x00\x10hoov12345678\x00\x00\x00\x08mdat")...)
	if err := os.WriteFile(clip, body, 0o644); err != nil {
		t.Fatal(err)
	}
	in, err := hoovInput(clip, head)
	if err != nil || in != "concat:"+head+"|subfile,,start,28,end,0,,:"+clip {
		t.Fatalf("input %q: %v", in, err)
	}
	if b, _ := os.ReadFile(head); string(b) != string(ftyp)+"\x00\x00\x00\x10skip" {
		t.Fatalf("head %q", b)
	}
	plain := filepath.Join(dir, "plain.MOV")
	os.WriteFile(plain, append(append([]byte{}, ftyp...), []byte("\x00\x00\x00\x08mdat")...), 0o644)
	if in, _ := hoovInput(plain, head); in != plain {
		t.Fatalf("plain clip changed to %q", in)
	}
}
