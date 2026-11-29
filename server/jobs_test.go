package main

import (
	"context"
	"os"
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
