package main

import (
	"bytes"
	"context"
	"fmt"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// TestConcurrentUploadIndex: uploads racing into one new folder each rewrite its parent's index row;
// they used to collide on file_index_pkey and leave files out of search.
func TestConcurrentUploadIndex(t *testing.T) {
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
	if _, err := s.db.Exec(ctx, `DROP SCHEMA public CASCADE; CREATE SCHEMA public;`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(ctx, schemaSQL); err != nil {
		t.Fatal(err)
	}
	defer s.db.Close()
	ts := httptest.NewServer(s.routes())
	defer ts.Close()
	c := &client{t: t, base: ts.URL}
	c.token = c.do("POST", "/api/setup", map[string]string{"username": "admin", "password": "correct horse"}, 200)["token"].(string)
	lib := c.do("POST", "/api/admin/libraries", map[string]any{"name": "Home", "path": t.TempDir(), "photos": false}, 201)["id"].(string)
	drain(t, s)

	var logs bytes.Buffer
	log.SetOutput(&logs)
	defer log.SetOutput(os.Stderr)
	const n = 8
	var wg sync.WaitGroup
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req, _ := http.NewRequest("PUT", fmt.Sprintf("%s/api/files/upload?lib=%s&path=new/f%d.txt", ts.URL, lib, i), strings.NewReader("x"))
			req.Header.Set("Authorization", "Bearer "+c.token)
			if res, err := http.DefaultClient.Do(req); err != nil || res.StatusCode != 201 {
				t.Errorf("upload %d: %v %v", i, err, res)
			} else {
				res.Body.Close()
			}
		}()
	}
	wg.Wait()
	var rows int
	if err := s.db.QueryRow(ctx, `SELECT count(*) FROM file_index WHERE library_id = $1`, lib).Scan(&rows); err != nil {
		t.Fatal(err)
	}
	if rows != n+1 || strings.Contains(logs.String(), "duplicate key") { // n files + the folder
		t.Errorf("index rows %d, want %d; log:\n%s", rows, n+1, logs.String())
	}

	for _, keepBoth := range []bool{false, true} {
		t.Run(fmt.Sprintf("same filename, keep both=%t", keepBoth), func(t *testing.T) {
			const dir = "collision"
			name := fmt.Sprintf("%s/file-%t.txt", dir, keepBoth)
			started := make(chan struct{}, 2)
			release := make(chan struct{})
			defer func() {
				if release != nil {
					close(release)
				}
			}()
			statuses := make(chan int, 2)
			routes := s.routes()
			for _, contents := range []string{"first", "second"} {
				body := &gatedUpload{reader: strings.NewReader(contents), started: started, release: release}
				req := httptest.NewRequest("PUT", "/api/files/upload?lib="+lib+"&path="+name, body)
				if keepBoth {
					req.URL.RawQuery += "&rename=1"
				}
				req.Header.Set("Authorization", "Bearer "+c.token)
				go func() {
					rec := httptest.NewRecorder()
					routes.ServeHTTP(rec, req)
					statuses <- rec.Code
				}()
			}
			timeout, cancel := context.WithTimeout(ctx, 5*time.Second)
			defer cancel()
			for range 2 {
				select {
				case <-started:
				case <-timeout.Done():
					t.Fatal("both uploads did not reach the body")
				}
			}
			close(release)
			release = nil
			got := map[int]int{}
			for range 2 {
				select {
				case code := <-statuses:
					got[code]++
				case <-timeout.Done():
					t.Fatal("both uploads did not complete")
				}
			}
			if keepBoth && got[201] != 2 || !keepBoth && (got[201] != 1 || got[409] != 1) {
				t.Fatalf("upload response codes: %v", got)
			}
			if keepBoth {
				l, err := s.library(ctx, lib)
				if err != nil {
					t.Fatal(err)
				}
				first, err := os.ReadFile(l.Path + "/collision/file-true.txt")
				if err != nil {
					t.Fatal(err)
				}
				second, err := os.ReadFile(l.Path + "/collision/file-true (2).txt")
				if err != nil {
					t.Fatal(err)
				}
				if string(first)+string(second) != "firstsecond" && string(first)+string(second) != "secondfirst" {
					t.Fatalf("keep-both lost data: %q and %q", first, second)
				}
			}
		})
	}
}

type gatedUpload struct {
	reader  *strings.Reader
	started chan<- struct{}
	release <-chan struct{}
}

func (g *gatedUpload) Read(p []byte) (int, error) {
	if g.started != nil {
		g.started <- struct{}{}
		g.started = nil
		<-g.release
	}
	return g.reader.Read(p)
}
