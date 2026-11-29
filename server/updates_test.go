package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestUpdateQueue(t *testing.T) {
	dir := t.TempDir()
	target := "999.0.0"
	s := &Server{cfg: Config{UpdateDir: dir}, releases: releaseCache{tag: target, until: time.Now().Add(time.Minute)}}
	post := func(tag string) (*httptest.ResponseRecorder, error) {
		req := httptest.NewRequest(http.MethodPost, "/api/admin/updates", strings.NewReader(`{"target":"`+tag+`"}`))
		rec := httptest.NewRecorder()
		return rec, s.requestUpdate(rec, req)
	}
	assertStatus := func(err error, code int) {
		t.Helper()
		var reply httpError
		if !errors.As(err, &reply) || reply.code != code {
			t.Fatalf("expected HTTP %d, got %v", code, err)
		}
	}
	_, err := post(target)
	assertStatus(err, http.StatusServiceUnavailable)
	if err := writeUpdateFile(dir, updateHeartbeat, nil, false); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/api/admin/updates", strings.NewReader(`{"target":"999.0.0"}`))
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated update returned %d", rec.Code)
	}
	_, err = post("latest")
	assertStatus(err, http.StatusConflict)
	bg := httptest.NewRequest(http.MethodPost, "/api/admin/updates", strings.NewReader(`{"target":"0.1.0","scope":"background"}`))
	assertStatus(s.requestUpdate(httptest.NewRecorder(), bg), http.StatusConflict) // no separate worker to update
	rec, err = post(target)
	if err != nil || rec.Code != http.StatusAccepted {
		t.Fatalf("queue update: %d %v", rec.Code, err)
	}
	if info := s.updateInfo(target); info.Target != target || info.State != "queued" {
		t.Fatalf("wrong queue state: %+v", info)
	}
	_, err = post(target)
	assertStatus(err, http.StatusConflict)
}

func TestComposeRedeployPreservesProject(t *testing.T) {
	dir := t.TempDir()
	a := composeUpdate{dir: dir, stateDir: dir, project: "neko-cloud"}
	envPath := filepath.Join(dir, ".env")
	original := "NEKO_MEDIA=/volume1/homes\nNEKO_VERSION=0.0.1\nNEKO_BIND=127.0.0.1:8890\n"
	if err := os.WriteFile(envPath, []byte(original), 0o600); err != nil {
		t.Fatal(err)
	}
	job := backendUpdate{Target: "0.0.2", State: "running"}
	var pulls [][]string
	var up []string
	var renamed []string
	var failPull = true
	unhealthy := errors.New("container is unhealthy")
	failStart := true
	compose := func(_ context.Context, target string, args ...string) ([]byte, error) {
		switch {
		case slices.Contains(args, "config"):
			if target == "" {
				env, err := os.ReadFile(envPath)
				if err != nil {
					return nil, err
				}
				target = "0.0.1"
				if strings.HasSuffix(string(env), "NEKO_VERSION=0.0.2\n") {
					target = "0.0.2"
				}
			}
			return json.Marshal(map[string]any{"services": map[string]composeService{
				"nekod":  {Image: serverRepository + ":" + target, Environment: map[string]string{"NEKO_ML_URL": "http://ml:3003/"}},
				"ml":     {Image: serverRepository + "-ml:" + target},
				"worker": {Image: serverRepository + ":" + target},
			}})
		case slices.Contains(args, "--services"):
			return []byte("db\nnekod\nworker\n"), nil
		case slices.Contains(args, "ps"):
			service := args[len(args)-1]
			if service == "nekod" {
				return []byte("container-id 364e843d295d_neko-cloud-nekod-1 running healthy\n"), nil
			}
			return []byte("container-id neko-cloud-" + service + "-1 running\n"), nil
		case args[0] == "pull":
			pulls = append(pulls, args[3:])
			if failPull {
				return nil, errors.New("image download failed")
			}
		case args[0] == "up":
			if target != job.Target || !slices.Contains(args, "--no-build") || !slices.Contains(args, "--no-deps") {
				t.Fatalf("must deploy the target without touching dependencies: %q %v", target, args)
			}
			service := args[len(args)-1]
			if slices.Contains(args, "--wait") {
				t.Fatalf("Compose exits on the first unhealthy status: %v", args)
			}
			up = append(up, service)
			if failStart && service == "nekod" {
				return nil, unhealthy
			}
		default:
			t.Fatalf("unexpected docker command %v", args)
		}
		return nil, nil
	}
	rename := func(_ context.Context, id, name string) error {
		renamed = append(renamed, id, name)
		return nil
	}
	if err := a.redeploy(t.Context(), &job, compose, rename); err == nil {
		t.Fatal("accepted a failed pull")
	}
	current, _ := os.ReadFile(envPath)
	if string(current) != original || len(up) != 0 {
		t.Fatalf("changed deployment after pull failed: %v", up)
	}
	failPull = false
	if err := a.redeploy(t.Context(), &job, compose, rename); !errors.Is(err, unhealthy) || !strings.Contains(err.Error(), "nekod") {
		t.Fatalf("expected nekod health failure, got %v", err)
	}
	current, _ = os.ReadFile(envPath)
	if string(current) != original || !slices.Equal(up, []string{"ml", "nekod"}) {
		t.Fatalf("changed pin or started worker after health failure: %v", up)
	}
	failStart = false
	up = nil
	if err := a.redeploy(t.Context(), &job, compose, rename); err != nil {
		t.Fatal(err)
	}
	current, _ = os.ReadFile(envPath)
	if !strings.HasPrefix(string(current), original) || !strings.HasSuffix(string(current), "NEKO_VERSION=0.0.2\n") {
		t.Fatal("version was not pinned while preserving existing settings")
	}
	selected := []string{"nekod", "worker", "ml"}
	if !reflect.DeepEqual(pulls, [][]string{selected, selected, selected}) || !slices.Equal(up, []string{"ml", "nekod", "worker"}) {
		t.Fatalf("unexpected container operations, pull: %v, up: %v", pulls, up)
	}
	if !slices.Equal(renamed, []string{"container-id", "neko-cloud-nekod-1"}) {
		t.Fatalf("unexpected container renames: %v", renamed)
	}
	job.Services = []string{"nekod", "db"}
	if err := a.redeploy(t.Context(), &job, compose, rename); err == nil || len(pulls) != 3 {
		t.Fatal("a request attempted to pull an unmanaged service")
	}
}

func TestComposeWaitForService(t *testing.T) {
	a := composeUpdate{project: "neko-cloud"}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	compose := func(context.Context, string, ...string) ([]byte, error) {
		cancel()
		return []byte("container-id 364e843d295d_neko-cloud-nekod-1 running unhealthy\n"), nil
	}
	rename := func(context.Context, string, string) error {
		t.Fatal("renamed an unhealthy container")
		return nil
	}
	if err := a.waitForService(ctx, compose, rename, "0.0.8", "nekod", "", time.Minute); !errors.Is(err, context.Canceled) || !strings.Contains(err.Error(), "unhealthy") {
		t.Fatalf("expected wait to track the unhealthy state until canceled, got %v", err)
	}

	checks := 0
	compose = func(context.Context, string, ...string) ([]byte, error) {
		checks++
		if checks == 1 {
			return []byte("container-id neko-cloud-nekod-1 running unhealthy\n"), nil
		}
		return []byte("container-id neko-cloud-nekod-1 running healthy\n"), nil
	}
	if err := a.waitForService(t.Context(), compose, rename, "0.0.8", "nekod", "", 15*time.Second); err != nil || checks != 2 {
		t.Fatalf("expected to accept a late healthy status, checks=%d err=%v", checks, err)
	}
}

// Updating the API (and its web service) alone leaves the worker and ML running; a background update then brings them
// to the API's version without touching nekod.
func TestComposeRedeployScopes(t *testing.T) {
	dir := t.TempDir()
	a := composeUpdate{dir: dir, stateDir: dir, project: "neko-cloud"}
	envPath := filepath.Join(dir, ".env")
	if err := os.WriteFile(envPath, []byte("NEKO_VERSION=0.0.1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var up []string
	compose := func(_ context.Context, target string, args ...string) ([]byte, error) {
		switch {
		case slices.Contains(args, "config"):
			if target == "" {
				env, _ := os.ReadFile(envPath) // the agent appends its pin; the last one wins
				target = strings.TrimSpace(string(env[strings.LastIndex(string(env), "NEKO_VERSION=")+len("NEKO_VERSION="):]))
			}
			return json.Marshal(map[string]any{"services": map[string]composeService{
				"nekod":  {Image: serverRepository + ":" + target},
				"web":    {Image: serverRepository + ":" + target},
				"ml":     {Image: serverRepository + "-ml:" + target},
				"worker": {Image: serverRepository + ":" + target},
			}})
		case slices.Contains(args, "--services"):
			return []byte("db\nnekod\nweb\nworker\nml\n"), nil
		case slices.Contains(args, "ps"):
			return []byte("id neko-cloud-" + args[len(args)-1] + "-1 running\n"), nil
		case args[0] == "up":
			up = append(up, args[len(args)-1])
		}
		return nil, nil
	}
	rename := func(context.Context, string, string) error { return nil }

	api := backendUpdate{Target: "0.0.2", Scope: "api"}
	if err := a.redeploy(t.Context(), &api, compose, rename); err != nil {
		t.Fatal(err)
	}
	if env, _ := os.ReadFile(envPath); !slices.Equal(up, []string{"nekod", "web"}) || !strings.HasSuffix(string(env), "NEKO_VERSION=0.0.2\n") {
		t.Fatalf("API update restarted %v, .env %q", up, env)
	}

	ahead := backendUpdate{Target: "0.0.3", Scope: "background"}
	if err := a.redeploy(t.Context(), &ahead, compose, rename); err == nil {
		t.Fatal("background services moved past the API's version")
	}

	up = nil
	bg := backendUpdate{Target: "0.0.2", Scope: "background"}
	if err := a.redeploy(t.Context(), &bg, compose, rename); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(up, []string{"ml", "worker"}) {
		t.Fatalf("background update restarted %v", up)
	}
}
