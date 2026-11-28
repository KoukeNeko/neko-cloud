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
	a := composeUpdate{dir: dir, stateDir: dir}
	envPath := filepath.Join(dir, ".env")
	original := "NEKO_MEDIA=/volume1/homes\nNEKO_VERSION=0.0.1\nNEKO_BIND=127.0.0.1:8890\n"
	if err := os.WriteFile(envPath, []byte(original), 0o600); err != nil {
		t.Fatal(err)
	}
	job := backendUpdate{Target: "0.0.2", State: "running"}
	var pulls [][]string
	var up []string
	var failPull = true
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
		case slices.Contains(args, "ps"):
			return []byte("db\nnekod\nworker\n"), nil
		case args[0] == "pull":
			pulls = append(pulls, args[3:])
			if failPull {
				return nil, errors.New("image download failed")
			}
		case args[0] == "up":
			if target != "" || !slices.Contains(args, "--no-build") || !slices.Contains(args, "--no-deps") {
				t.Fatalf("must deploy the saved pin without touching dependencies: %v", args)
			}
			up = append(up, args[len(args)-1])
		default:
			t.Fatalf("unexpected docker command %v", args)
		}
		return nil, nil
	}
	if err := a.redeploy(t.Context(), &job, compose); err == nil {
		t.Fatal("accepted a failed pull")
	}
	current, _ := os.ReadFile(envPath)
	if string(current) != original || len(up) != 0 {
		t.Fatalf("changed deployment after pull failed: %v", up)
	}
	failPull = false
	if err := a.redeploy(t.Context(), &job, compose); err != nil {
		t.Fatal(err)
	}
	current, _ = os.ReadFile(envPath)
	if !strings.HasPrefix(string(current), original) || !strings.HasSuffix(string(current), "NEKO_VERSION=0.0.2\n") {
		t.Fatal("version was not pinned while preserving existing settings")
	}
	selected := []string{"nekod", "worker", "ml"}
	if !reflect.DeepEqual(pulls, [][]string{selected, selected}) || !slices.Equal(up, []string{"ml", "nekod", "worker"}) {
		t.Fatalf("unexpected container operations, pull: %v, up: %v", pulls, up)
	}
	job.Services = []string{"nekod", "db"}
	if err := a.redeploy(t.Context(), &job, compose); err == nil || len(pulls) != 2 {
		t.Fatal("a request attempted to pull an unmanaged service")
	}
}
