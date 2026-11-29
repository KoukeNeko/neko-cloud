package main

import (
	"context"
	"log"
	"sync"
	"time"
)

// Roles: "api" serves HTTP, "worker" runs the background work (jobs, the file index and the disk
// watch), "all" does both in one process, and "web" serves only the web app for an api process
// with NEKO_WEB_URL. Splitting them lets an API update restart without cutting off a scan.
var roles = map[string]bool{"all": true, "api": true, "worker": true, "web": true}

func (c Config) runsJobs() bool { return c.Role == "all" || c.Role == "worker" }

// Postgres channels an API process uses to wake the worker processes; listenSignals feeds them
// into the same channels a single "all" process uses directly.
const (
	sigJobs    = "neko_jobs"
	sigReindex = "neko_reindex"
	sigWatch   = "neko_watch"
)

func poke(ch chan struct{}) {
	if ch == nil {
		return
	}
	select {
	case ch <- struct{}{}:
	default:
	}
}

// signal wakes a background loop: in this process when it runs the background work, otherwise
// through Postgres. Other workers that queue jobs need no signal: idle workers poll every 2 s.
func (s *Server) signal(ch chan struct{}, channel string) {
	if s.cfg.runsJobs() {
		poke(ch)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if _, err := s.db.Exec(ctx, `SELECT pg_notify($1, '')`, channel); err != nil {
		log.Printf("notify %s: %v", channel, err) // the loops still run on their own timers
	}
}

// listenSignals turns the API's notifications into wake-ups for this worker's loops.
func (s *Server) listenSignals(ctx context.Context) {
	for ctx.Err() == nil {
		err := func() error {
			pooled, err := s.db.Acquire(ctx)
			if err != nil {
				return err
			}
			conn := pooled.Hijack() // a LISTENing session must not go back to the pool
			defer conn.Close(context.WithoutCancel(ctx))
			for _, ch := range []string{sigJobs, sigReindex, sigWatch} {
				if _, err := conn.Exec(ctx, "LISTEN "+ch); err != nil {
					return err
				}
			}
			for {
				n, err := conn.WaitForNotification(ctx)
				if err != nil {
					return err
				}
				switch n.Channel {
				case sigJobs:
					poke(s.jobWake)
				case sigReindex:
					poke(s.kick)
				case sigWatch:
					poke(s.watchKick)
				}
			}
		}()
		if ctx.Err() == nil {
			log.Printf("listen for wake-ups: %v", err)
			select {
			case <-ctx.Done():
			case <-time.After(5 * time.Second):
			}
		}
	}
}

// runFileLoops keeps the file index and the disk watch running in exactly one process: another
// worker waits for the lock and takes over when the holder stops.
func (s *Server) runFileLoops(ctx context.Context) {
	for ctx.Err() == nil {
		if err := s.holdFileLoops(ctx); err != nil && ctx.Err() == nil {
			log.Printf("file index loops: %v", err)
		}
		select {
		case <-ctx.Done():
		case <-time.After(30 * time.Second):
		}
	}
}

func (s *Server) holdFileLoops(ctx context.Context) error {
	pooled, err := s.db.Acquire(ctx)
	if err != nil {
		return err
	}
	conn := pooled.Hijack() // the session holds the lock; closing it releases the lock
	defer conn.Close(context.WithoutCancel(ctx))
	var held bool
	if err := conn.QueryRow(ctx, `SELECT pg_try_advisory_lock(hashtext('neko_file_loops'))`).Scan(&held); err != nil || !held {
		return err
	}
	loopCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	var wg sync.WaitGroup
	wg.Go(func() { s.indexLoop(loopCtx) })
	wg.Go(func() { s.watchLoop(loopCtx) })
	// A lost session drops the lock, so stop the loops before another worker starts its own.
	for loopCtx.Err() == nil {
		select {
		case <-loopCtx.Done():
		case <-time.After(30 * time.Second):
			if err = conn.Ping(loopCtx); err != nil && loopCtx.Err() == nil {
				cancel()
			}
		}
	}
	wg.Wait()
	return err
}
