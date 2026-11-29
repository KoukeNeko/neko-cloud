// nekod: the Neko Cloud NAS server. One binary, roles: api, worker, or all.
package main

import (
	"context"
	"crypto/sha256"
	_ "embed"
	"errors"
	"fmt"
	"log"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

var version = "0.1.0" // release builds set it with -ldflags "-X main.version=…"

//go:embed schema.sql
var schemaSQL string

type Config struct {
	DatabaseURL    string
	Listen         string
	DataDir        string // thumbnails live here, never inside a library
	Role           string
	Workers        int
	FFmpeg         string
	FFprobe        string
	MLURL          string   // optional machine-learning service (CLIP search, faces); empty = off
	GeoNamesURL    string   // city table for place names; "off" disables
	WebURL         *url.URL // a NEKO_ROLE=web service that serves the web app; nil serves it in-process
	TrustProxy     bool     // trust X-Forwarded-Proto / X-Forwarded-For from a local reverse proxy
	TrustedProxies []netip.Prefix
	PublicURL      string // optional default WAN HTTPS URL
	LanURL         string // optional default LAN URL
	SetupToken     string // optional explicit first-run setup token
	MediaRoot      string // where the folder picker starts; the container's /media mount
	UpdateDir      string // private volume shared with the optional Compose update agent
	LyricsOnline   bool   // look up lyrics on KuGou, NetEase and LRCLIB (sends title, artist and album there)
}

type Server struct {
	cfg        Config
	db         *pgxpool.Pool
	started    time.Time
	kick       chan struct{} // wakes indexLoop early
	watchKick  chan struct{} // wakes watchLoop when libraries change
	jobWake    chan struct{} // wakes an idle worker immediately when a job is queued
	limiter    *rateLimiter
	setupToken string
	metaMu     sync.RWMutex
	serverID   string
	connectCfg *ConnectSettings
	releases   releaseCache
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func loadConfig() Config {
	w, _ := strconv.Atoi(env("NEKO_WORKERS", "0"))
	if w <= 0 {
		w = max(1, runtime.NumCPU()/2)
	}
	trustProxy := strings.EqualFold(env("NEKO_TRUST_PROXY", ""), "true") || env("NEKO_TRUST_PROXY", "") == "1"
	return Config{
		DatabaseURL:    env("NEKO_DATABASE_URL", "postgres://postgres@localhost:5432/neko"),
		Listen:         env("NEKO_LISTEN", ":8080"),
		DataDir:        env("NEKO_DATA", "./data"),
		Role:           env("NEKO_ROLE", "all"),
		Workers:        w,
		FFmpeg:         env("NEKO_FFMPEG", "ffmpeg"),
		FFprobe:        env("NEKO_FFPROBE", "ffprobe"),
		MLURL:          strings.TrimSuffix(env("NEKO_ML_URL", ""), "/"),
		GeoNamesURL:    env("NEKO_GEONAMES", "https://download.geonames.org/export/dump/cities15000.zip"),
		TrustProxy:     trustProxy,
		TrustedProxies: proxyNetworks(env("NEKO_TRUSTED_PROXIES", "127.0.0.1/32,::1/128")),
		PublicURL:      strings.TrimRight(strings.TrimSpace(env("NEKO_PUBLIC_URL", "")), "/"),
		LanURL:         strings.TrimRight(strings.TrimSpace(env("NEKO_LAN_URL", "")), "/"),
		SetupToken:     strings.TrimSpace(env("NEKO_SETUP_TOKEN", "")),
		MediaRoot:      env("NEKO_MEDIA_ROOT", "/media"),
		UpdateDir:      os.Getenv("NEKO_UPDATE_DIR"),
		LyricsOnline:   env("NEKO_LYRICS_ONLINE", "on") != "off",
	}
}

func openServer(ctx context.Context, cfg Config) (*Server, error) {
	if err := os.MkdirAll(cfg.DataDir, 0o755); err != nil {
		return nil, err
	}
	dbConfig, err := pgxpool.ParseConfig(cfg.DatabaseURL)
	if err != nil {
		return nil, err
	}
	// PostgreSQL can otherwise wait for the kernel's default (often two hours)
	// when a replaced container disappears halfway through COPY FROM STDIN.
	// Preserve settings explicitly supplied by the administrator.
	for name, value := range map[string]string{
		"tcp_keepalives_idle":              "20",
		"tcp_keepalives_interval":          "5",
		"tcp_keepalives_count":             "3",
		"client_connection_check_interval": "5s",
	} {
		if _, configured := dbConfig.ConnConfig.RuntimeParams[name]; !configured {
			dbConfig.ConnConfig.RuntimeParams[name] = value
		}
	}
	db, err := pgxpool.NewWithConfig(ctx, dbConfig)
	if err != nil {
		return nil, err
	}
	ready := false
	defer func() {
		if !ready {
			db.Close()
		}
	}()
	// Postgres may still be starting under compose: retry for ~30s.
	for i := 0; ; i++ {
		if err = db.Ping(ctx); err == nil || i == 30 {
			break
		}
		time.Sleep(time.Second)
	}
	if err != nil {
		return nil, err
	}
	// A query left running by a stopped nekod can hold a table lock for a long time; fail loudly instead of
	// hanging before the port opens (the whole script is one implicit transaction, so SET LOCAL covers it).
	// The script takes exclusive table locks even when it changes nothing, which a busy separate worker
	// turns into lock timeouts and deadlocks, so run it only when it differs from the applied one.
	schemaHash := fmt.Sprintf("%x", sha256.Sum256([]byte(schemaSQL)))
	var applied string
	db.QueryRow(ctx, `SELECT value FROM server_meta WHERE key = 'schema_hash'`).Scan(&applied) // none yet: apply
	if applied != schemaHash {
		log.Printf("nekod %s preparing the database", version)
		script := "SET LOCAL lock_timeout = '2min';\n" + schemaSQL +
			"\nINSERT INTO server_meta (key, value) VALUES ('schema_hash', '" + schemaHash + "') ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;"
		if _, err := db.Exec(ctx, script); err != nil {
			return nil, fmt.Errorf("database schema: %w (a query from before the restart may still hold a lock; restarting the db container ends it)", err)
		}
	}
	s := &Server{
		cfg:       cfg,
		db:        db,
		started:   time.Now(),
		kick:      make(chan struct{}, 1),
		watchKick: make(chan struct{}, 1),
		jobWake:   make(chan struct{}, 1),
		limiter:   newRateLimiter(),
	}
	s.initRemoteSecurity(ctx)
	ready = true
	return s, nil
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if len(os.Args) == 2 && os.Args[1] == "update-agent" {
		if err := runUpdateAgent(ctx); err != nil {
			log.Fatalf("update agent: %v", err)
		}
		return
	}
	cfg := loadConfig()
	if !roles[cfg.Role] {
		log.Fatalf("NEKO_ROLE=%q: use all, api, worker or web", cfg.Role)
	}
	if raw := os.Getenv("NEKO_WEB_URL"); raw != "" {
		u, err := url.Parse(raw)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			log.Fatalf("NEKO_WEB_URL=%q: use the web service's address, like http://web:8080", raw)
		}
		cfg.WebURL = u
	}
	if cfg.Role == "web" {
		web := http.NewServeMux()
		web.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("ok")) }) // the image's HEALTHCHECK
		web.Handle("/", webFiles())
		serve(ctx, cfg, web)
		return
	}

	s, err := openServer(ctx, cfg)
	if err != nil {
		log.Fatalf("startup: %v", err)
	}
	defer s.db.Close()

	if cfg.runsJobs() {
		workersDone := make(chan struct{})
		go func() {
			defer close(workersDone)
			s.runWorkers(ctx)
		}()
		defer func() {
			stop()
			// Running jobs go back to the queue as they stop; Compose waits 30 s (stop_grace_period).
			select {
			case <-workersDone:
			case <-time.After(25 * time.Second):
			}
		}()
		go s.runFileLoops(ctx)
	}
	handler := s.routes()
	if cfg.Role == "worker" {
		go s.listenSignals(ctx)
		// Only the image's HEALTHCHECK probe: a worker is healthy while it reaches Postgres.
		health := http.NewServeMux()
		health.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
			if err := s.db.Ping(r.Context()); err != nil {
				http.Error(w, "database unavailable", http.StatusServiceUnavailable)
				return
			}
			w.Write([]byte("ok"))
		})
		handler = health
	}
	serve(ctx, cfg, handler)
}

func serve(ctx context.Context, cfg Config, handler http.Handler) {
	srv := &http.Server{Addr: cfg.Listen, Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	go func() {
		<-ctx.Done()
		sctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		srv.Shutdown(sctx)
	}()
	log.Printf("nekod %s listening on %s (role=%s, workers=%d)", version, cfg.Listen, cfg.Role, cfg.Workers)
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}
