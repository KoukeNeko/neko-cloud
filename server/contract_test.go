package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func loadSharedJSON(t *testing.T, name string, out any) {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("..", "shared", name))
	if err != nil {
		t.Fatalf("read shared/%s: %v", name, err)
	}
	if err := json.Unmarshal(b, out); err != nil {
		t.Fatalf("parse shared/%s: %v", name, err)
	}
}

func TestSharedContractRoutesAndRules(t *testing.T) {
	var contract struct {
		APIPrefix string `json:"apiPrefix"`
		Rules     struct {
			TrashDir        string   `json:"trashDir"`
			ImageExtensions []string `json:"imageExtensions"`
			VideoExtensions []string `json:"videoExtensions"`
		} `json:"rules"`
		Endpoints []struct {
			ID     string `json:"id"`
			Method string `json:"method"`
			Path   string `json:"path"`
			Auth   string `json:"auth"`
		} `json:"endpoints"`
	}
	loadSharedJSON(t, "contract.json", &contract)

	if contract.Rules.TrashDir != trashDir {
		t.Errorf("trashDir mismatch: server=%q contract=%q", trashDir, contract.Rules.TrashDir)
	}
	wantKinds := map[string]string{}
	for _, ext := range contract.Rules.ImageExtensions {
		wantKinds[ext] = "image"
	}
	for _, ext := range contract.Rules.VideoExtensions {
		wantKinds[ext] = "video"
	}
	if len(wantKinds) != len(mediaKinds) {
		t.Errorf("mediaKinds count mismatch: server=%d contract=%d", len(mediaKinds), len(wantKinds))
	}
	for ext, kind := range wantKinds {
		if mediaKinds[ext] != kind {
			t.Errorf("mediaKinds[%q] = %q, contract wants %q", ext, mediaKinds[ext], kind)
		}
	}

	// Verify every user/auth endpoint in contract.json is registered on Server.routes()
	// (unauthenticated calls hit requireUser -> 401 rather than fallback 404 "沒有這個 API").
	srv := &Server{}
	mux := srv.routes()
	for _, ep := range contract.Endpoints {
		if ep.Auth != "user" {
			continue
		}
		p := contract.APIPrefix + ep.Path
		for _, ph := range []string{"{id}", "{asset}", "{user}", "{token}", "{what}"} {
			p = strings.ReplaceAll(p, ph, "00000000-0000-0000-0000-000000000001")
		}
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(ep.Method, p, nil)
		mux.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("endpoint %s (%s %s): got status %d (%s), want 401 from registered auth route",
				ep.ID, ep.Method, p, rec.Code, strings.TrimSpace(rec.Body.String()))
		}
	}
}

func TestSharedFixturesConformance(t *testing.T) {
	var fx struct {
		ValidateDeviceName []struct {
			Input string `json:"input"`
			Valid bool   `json:"valid"`
		} `json:"validateDeviceName"`
		DefaultBackupFolder []struct {
			Platform string `json:"platform"`
			Name     string `json:"name"`
			Want     string `json:"want"`
		} `json:"defaultBackupFolder"`
		JSONSamples map[string]json.RawMessage `json:"jsonSamples"`
	}
	loadSharedJSON(t, "fixtures.json", &fx)

	for _, tc := range fx.ValidateDeviceName {
		err := validDeviceName(strings.TrimSpace(tc.Input))
		if (err == nil) != tc.Valid {
			t.Errorf("validDeviceName(%q): err=%v, want valid=%v", tc.Input, err, tc.Valid)
		}
	}

	for _, tc := range fx.DefaultBackupFolder {
		if got := defaultBackupFolder(tc.Platform, tc.Name); got != tc.Want {
			t.Errorf("defaultBackupFolder(%q, %q) = %q, want %q", tc.Platform, tc.Name, got, tc.Want)
		}
	}

	var asset Asset
	if err := json.Unmarshal(fx.JSONSamples["assetFull"], &asset); err != nil {
		t.Fatalf("unmarshal assetFull: %v", err)
	}
	if asset.ID == "" || !asset.ThumbReady || !asset.Motion || asset.Place == nil || *asset.Place != "京都" {
		t.Errorf("unexpected decoded assetFull: %+v", asset)
	}

	var lib Library
	if err := json.Unmarshal(fx.JSONSamples["library"], &lib); err != nil {
		t.Fatalf("unmarshal library: %v", err)
	}
	if lib.ID != "lib-1" || !lib.Photos || lib.Total != 4000000000000 {
		t.Errorf("unexpected decoded library: %+v", lib)
	}

	var dev BackupDevice
	if err := json.Unmarshal(fx.JSONSamples["backupDevice"], &dev); err != nil {
		t.Fatalf("unmarshal backupDevice: %v", err)
	}
	if dev.ID != "dev-1" || dev.DefaultFolder != "手機備份/Pixel 9" || dev.Items != 128 {
		t.Errorf("unexpected decoded backupDevice: %+v", dev)
	}
}
