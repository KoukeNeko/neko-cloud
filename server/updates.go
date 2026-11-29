package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	releaseAPI      = "https://api.github.com/repos/KoukeNeko/neko-cloud/releases/latest"
	updateRequest   = "request.json"
	updateStatus    = "status.json"
	updateHeartbeat = "ready"
)

var releaseVersion = regexp.MustCompile(`^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$`)

type releaseCache struct {
	mu    sync.Mutex
	tag   string
	until time.Time
}

func (c *releaseCache) latest(ctx context.Context) (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if time.Now().Before(c.until) {
		if c.tag != "" {
			return c.tag, nil
		}
		return "", errors.New("latest release unavailable")
	}
	c.tag = ""
	c.until = time.Now().Add(15 * time.Second) // briefly limit retries on GitHub errors
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, releaseAPI, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "NekoCloud")
	res, err := updateHTTPClient.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	var release struct {
		Tag        string `json:"tag_name"`
		Draft      bool   `json:"draft"`
		Prerelease bool   `json:"prerelease"`
	}
	if res.StatusCode != http.StatusOK {
		return "", errors.New("latest release unavailable")
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 4<<20)).Decode(&release); err != nil {
		return "", err
	}
	tag, found := strings.CutPrefix(release.Tag, "v")
	if !found || release.Draft || release.Prerelease || !releaseVersion.MatchString(tag) {
		return "", errors.New("invalid stable release")
	}
	c.tag, c.until = tag, time.Now().Add(5*time.Minute)
	return tag, nil
}

var updateHTTPClient = &http.Client{Timeout: 8 * time.Second}

// The target is always stable. A prerelease can advance to its matching stable version.
func newerRelease(target, current string) bool {
	current = strings.TrimPrefix(current, "v")
	current, _, _ = strings.Cut(current, "+")
	installed, _, prerelease := strings.Cut(current, "-")
	if !releaseVersion.MatchString(target) || !releaseVersion.MatchString(installed) {
		return false
	}
	a, b := strings.Split(target, "."), strings.Split(installed, ".")
	for index := range a {
		x, _ := strconv.Atoi(a[index])
		y, _ := strconv.Atoi(b[index])
		if x != y {
			return x > y
		}
	}
	return prerelease
}

type backendUpdate struct {
	ID       string   `json:"id,omitempty"`
	Target   string   `json:"target"`
	State    string   `json:"state,omitempty"`
	Services []string `json:"services,omitempty"`
	// Scope narrows which services an update restarts: "api" nekod and web, "background" everything
	// else (worker, ml) catching up to the version nekod already runs; empty means all of them.
	Scope string `json:"scope,omitempty"`
}

type updateInfo struct {
	Current   string `json:"current"`
	Latest    string `json:"latest"`
	Available bool   `json:"available"`
	Ready     bool   `json:"ready"`
	State     string `json:"state"`
	Target    string `json:"target"`
	// Version of the separate worker processes ("" without any), so admins can update the API
	// alone and the background work later.
	Background string `json:"background,omitempty"`
}

// backgroundVersion reports a version a live separate worker runs, one behind the API first.
func (s *Server) backgroundVersion(ctx context.Context) string {
	if s.db == nil {
		return ""
	}
	var v string
	s.db.QueryRow(ctx, `SELECT version FROM workers WHERE role = 'worker' AND last_seen > now() - interval '1 minute'
		ORDER BY version = $1, version LIMIT 1`, version).Scan(&v)
	return v
}

func agentReady(dir string) bool {
	if dir == "" {
		return false
	}
	stat, err := os.Stat(filepath.Join(dir, updateHeartbeat))
	return err == nil && time.Since(stat.ModTime()) < 45*time.Second
}

func (s *Server) updateInfo(latest string) updateInfo {
	info := updateInfo{Current: version, Latest: latest, Ready: agentReady(s.cfg.UpdateDir), State: "idle"}
	if dir := s.cfg.UpdateDir; dir != "" {
		if status, err := readUpdate(dir, updateStatus); err == nil {
			info.State, info.Target = status.State, status.Target
		}
		if request, err := readUpdate(dir, updateRequest); err == nil {
			status, _ := readUpdate(dir, updateStatus)
			if status.ID != request.ID || status.State != "running" {
				info.State, info.Target = "queued", request.Target
			}
		}
	}
	info.Available = newerRelease(latest, version) || (latest != "" && info.Target == latest && info.State == "failed" && strings.TrimPrefix(version, "v") == latest)
	return info
}

func (s *Server) getUpdateStatus(w http.ResponseWriter, r *http.Request) error {
	var latest string
	if r.URL.Query().Get("check") == "1" {
		var err error
		latest, err = s.releases.latest(r.Context())
		if err != nil {
			return httpError{503, "無法查詢最新穩定版，請確認 NAS 可以連線至 GitHub"}
		}
	}
	w.Header().Set("Cache-Control", "no-store")
	info := s.updateInfo(latest)
	info.Background = s.backgroundVersion(r.Context())
	writeJSON(w, http.StatusOK, info)
	return nil
}

func (s *Server) requestUpdate(w http.ResponseWriter, r *http.Request) error {
	if !agentReady(s.cfg.UpdateDir) {
		return httpError{503, "Compose 更新服務尚未啟動"}
	}
	var request backendUpdate
	if err := decode(r, &request); err != nil {
		return err
	}
	latest, err := s.releases.latest(r.Context())
	if err != nil {
		return httpError{503, "無法確認最新穩定版"}
	}
	info := s.updateInfo(latest)
	info.Background = s.backgroundVersion(r.Context())
	switch request.Scope {
	case "", "api":
		if request.Target != latest || !info.Available {
			return httpError{409, "更新版本已變更，請重新檢查"}
		}
	case "background":
		current := strings.TrimPrefix(version, "v")
		if request.Target != current || info.Background == "" || strings.TrimPrefix(info.Background, "v") == current {
			return httpError{409, "背景工作已是目前版本"}
		}
	default:
		return errBad("未知的更新範圍")
	}
	request = backendUpdate{ID: rand.Text(), Target: request.Target, Scope: request.Scope}
	raw, err := json.Marshal(request)
	if err != nil {
		return err
	}
	err = writeUpdateFile(s.cfg.UpdateDir, updateRequest, raw, true)
	if errors.Is(err, os.ErrExist) {
		return httpError{409, "已有一筆伺服器更新排程"}
	}
	if err != nil {
		return err
	}
	info = s.updateInfo(latest)
	info.Background = s.backgroundVersion(r.Context())
	writeJSON(w, http.StatusAccepted, info)
	return nil
}

func readUpdate(dir, name string) (backendUpdate, error) {
	var update backendUpdate
	path := filepath.Join(dir, name)
	stat, err := os.Lstat(path)
	if err != nil {
		return update, err
	}
	if !stat.Mode().IsRegular() || stat.Size() > 1024 {
		return update, errors.New("invalid update file")
	}
	file, err := os.Open(path)
	if err != nil {
		return update, err
	}
	defer file.Close()
	err = json.NewDecoder(io.LimitReader(file, 1024)).Decode(&update)
	return update, err
}

// A complete file becomes visible at once. A queued request cannot replace an existing one.
func writeUpdateFile(dir, name string, data []byte, exclusive bool) error {
	file, err := os.CreateTemp(dir, ".neko-update-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, writeErr := file.Write(data)
	if err := errors.Join(writeErr, file.Sync(), file.Close()); err != nil {
		return err
	}
	target := filepath.Join(dir, name)
	if exclusive {
		return os.Link(file.Name(), target)
	}
	return os.Rename(file.Name(), target)
}
