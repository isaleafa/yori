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

func TestOpsAdguardAndHostStatus(t *testing.T) {
	enabled := true
	var gotDuration int64
	agh := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/control/status":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"running":                      true,
				"protection_enabled":           enabled,
				"protection_disabled_duration": gotDuration,
				"version":                      "v1.0.2",
			})
		case "/control/stats":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"num_dns_queries":       1000,
				"num_blocked_filtering": 250,
				"avg_processing_time":   0.0012,
			})
		case "/control/protection":
			var body struct {
				Enabled  bool  `json:"enabled"`
				Duration int64 `json:"duration"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			enabled = body.Enabled
			gotDuration = body.Duration
			w.WriteHeader(http.StatusOK)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer agh.Close()

	snapPath := filepath.Join(t.TempDir(), "host_status.json")
	_ = os.WriteFile(snapPath, []byte(`{"hostname":"homelab-01","gpus":[],"containers_running":42}`), 0644)

	app := &service{
		db:             k40TestDB(t),
		admin:          "admin-secret-value-1234",
		device:         "device-secret-value-1234",
		adguardBase:    agh.URL,
		hostStatusPath: snapPath,
	}
	h := app.routes()

	// Unauthenticated rejected.
	req := httptest.NewRequest(http.MethodGet, "/api/adguard/status", nil)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", w.Code)
	}

	// Pause for 300s (clamped if >86400).
	req = httptest.NewRequest(http.MethodPost, "/api/adguard/protection", strings.NewReader(`{"enabled":false,"duration_sec":300}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK || enabled || gotDuration != 300000 {
		t.Fatalf("unexpected pause: code=%d enabled=%v dur=%d body=%s", w.Code, enabled, gotDuration, w.Body.String())
	}

	// Host status returns snapshot.
	req = httptest.NewRequest(http.MethodGet, "/api/host/status", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"homelab-01"`) {
		t.Fatalf("unexpected host status: code=%d body=%s", w.Code, w.Body.String())
	}
}
