package main

import (
	"compress/gzip"
	"encoding/json"
	"io"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestOpenDBEnablesSQLitePragmas(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "pragma.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var journal, synchronous, busy string
	if err := db.QueryRow("PRAGMA journal_mode").Scan(&journal); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow("PRAGMA synchronous").Scan(&synchronous); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow("PRAGMA busy_timeout").Scan(&busy); err != nil {
		t.Fatal(err)
	}
	if journal != "wal" || synchronous != "1" || busy != "5000" {
		t.Fatalf("unexpected SQLite pragmas journal=%q synchronous=%q busy=%q", journal, synchronous, busy)
	}

	memory, err := openDB(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer memory.Close()
}

func TestGzipAndCacheHeaders(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "gzip.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := &service{db: db, admin: "admin-token-123456", device: "device-token-123456"}
	h := app.routes()
	request := httptest.NewRequest(http.MethodGet, "/api/messages", nil)
	request.Header.Set("Authorization", "Bearer "+app.admin)
	request.Header.Set("Accept-Encoding", "gzip")
	recorder := httptest.NewRecorder()
	h.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusOK || recorder.Header().Get("Content-Encoding") != "gzip" || recorder.Header().Get("Content-Length") != "" || recorder.Header().Get("Vary") != "Accept-Encoding" {
		t.Fatalf("gzip response headers code=%d headers=%v", recorder.Code, recorder.Header())
	}
	if csp := recorder.Header().Get("Content-Security-Policy"); !strings.Contains(csp, "img-src 'self' blob: data:") {
		t.Fatalf("expected CSP to allow blob/data images for local cleaner, got %q", csp)
	}
	reader, err := gzip.NewReader(strings.NewReader(recorder.Body.String()))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadAll(reader); err != nil {
		t.Fatal(err)
	}
	_ = reader.Close()

	entries, err := fs.ReadDir(assets, "web/dist/assets")
	if err != nil {
		t.Fatal(err)
	}
	var jsAsset string
	for _, entry := range entries {
		if !entry.IsDir() && strings.HasSuffix(entry.Name(), ".js") {
			jsAsset = "/assets/" + entry.Name()
			break
		}
	}
	if jsAsset == "" {
		t.Fatal("expected at least one built JS asset under web/dist/assets")
	}
	staticReq := httptest.NewRequest(http.MethodGet, jsAsset, nil)
	staticReq.Header.Set("Accept-Encoding", "gzip")
	static := httptest.NewRecorder()
	h.ServeHTTP(static, staticReq)
	if static.Code != http.StatusOK || static.Header().Get("Cache-Control") != "public, max-age=31536000, immutable" || static.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("asset response code=%d headers=%v", static.Code, static.Header())
	}
	manifest := httptest.NewRecorder()
	h.ServeHTTP(manifest, httptest.NewRequest(http.MethodGet, "/manifest.webmanifest", nil))
	if manifest.Header().Get("Cache-Control") != "public, max-age=3600" {
		t.Fatalf("manifest cache header = %q", manifest.Header().Get("Cache-Control"))
	}
}

func TestGzipMiddlewarePreservesSSEAndFlush(t *testing.T) {
	handler := (&service{}).gzipMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, "data: 1\n\n")
		w.(http.Flusher).Flush()
	}))
	request := httptest.NewRequest(http.MethodGet, "/stream", nil)
	request.Header.Set("Accept-Encoding", "gzip")
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusOK || recorder.Header().Get("Content-Encoding") != "" || recorder.Body.String() != "data: 1\n\n" {
		t.Fatalf("SSE response code=%d headers=%v body=%q", recorder.Code, recorder.Header(), recorder.Body.String())
	}
}

func TestFeedSearchEscapesLikeWildcards(t *testing.T) {
	if got := escapeLike("a%b_c\\d"); got != "a\\%b\\_c\\\\d" {
		t.Fatalf("escapeLike = %q", got)
	}
}

func TestAcceptsGzipNegotiation(t *testing.T) {
	cases := []struct {
		header string
		want   bool
	}{
		{"gzip", true},
		{"br, GZIP;q=0.5", true},
		{"gzip;q=0", false},
		{"gzip;q=0.000", false},
		{"*;q=0, gzip", true},
		{"*;q=1, gzip;q=0", false},
		{"*", true},
		{"*;q=0", false},
		{"deflate, br", false},
	}
	for _, tc := range cases {
		if got := acceptsGzip(tc.header); got != tc.want {
			t.Fatalf("acceptsGzip(%q) = %v, want %v", tc.header, got, tc.want)
		}
	}
}

func TestMarkReadRejectsMoreThan500IDs(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "mark-read.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := &service{db: db, admin: "admin-token-123456", device: "device-token-123456"}
	ids := make([]int64, messageReadChunkSize+1)
	for index := range ids {
		ids[index] = int64(index + 1)
	}
	body, err := json.Marshal(map[string]any{"ids": ids})
	if err != nil {
		t.Fatal(err)
	}
	request := httptest.NewRequest(http.MethodPost, "/api/read", strings.NewReader(string(body)))
	request.Header.Set("Authorization", "Bearer "+app.admin)
	recorder := httptest.NewRecorder()
	app.routes().ServeHTTP(recorder, request)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("markRead status=%d body=%q", recorder.Code, recorder.Body.String())
	}
}

func TestFeedCountCacheInvalidatesOnWrites(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "feed-counts.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := &service{
		db:     db,
		admin:  "admin-token-123456",
		device: "device-token-123456",
	}
	handler := app.routes()
	push := func(title string) {
		request := httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(`{"title":"`+title+`","body_md":"body"}`))
		request.Header.Set("Authorization", "Bearer "+app.device)
		recorder := httptest.NewRecorder()
		handler.ServeHTTP(recorder, request)
		if recorder.Code != http.StatusOK {
			t.Fatalf("feed push status=%d body=%q", recorder.Code, recorder.Body.String())
		}
	}
	push("first")
	list := func(path string) map[string]int {
		request := httptest.NewRequest(http.MethodGet, path, nil)
		request.Header.Set("Authorization", "Bearer "+app.admin)
		recorder := httptest.NewRecorder()
		handler.ServeHTTP(recorder, request)
		if recorder.Code != http.StatusOK {
			t.Fatalf("feed list status=%d body=%q", recorder.Code, recorder.Body.String())
		}
		var response struct {
			Counts map[string]int `json:"counts"`
		}
		if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		return response.Counts
	}
	if got := list("/api/feed"); got["all"] != 1 {
		t.Fatalf("initial count=%d", got["all"])
	}
	push("second")
	if got := list("/api/feed?before=999"); got["all"] != 2 {
		t.Fatalf("invalidated paging count=%d", got["all"])
	}
}

func TestHostStatusETag(t *testing.T) {
	path := filepath.Join(t.TempDir(), "host_status.json")
	if err := os.WriteFile(path, []byte(`{"ok":true}`), 0o644); err != nil {
		t.Fatal(err)
	}
	db, err := openDB(filepath.Join(t.TempDir(), "etag.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := &service{db: db, admin: "admin-token-123456", hostStatusPath: path}
	first := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/host/status", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	app.routes().ServeHTTP(first, req)
	if first.Code != http.StatusOK || first.Header().Get("ETag") == "" {
		t.Fatalf("initial ETag response code=%d headers=%v", first.Code, first.Header())
	}
	second := httptest.NewRecorder()
	req = httptest.NewRequest(http.MethodGet, "/api/host/status", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	req.Header.Set("If-None-Match", first.Header().Get("ETag"))
	app.routes().ServeHTTP(second, req)
	if second.Code != http.StatusNotModified {
		t.Fatalf("conditional response code=%d body=%q", second.Code, second.Body.String())
	}
}

func TestPboxEventHubSharesOneUpstreamAndStops(t *testing.T) {
	var connections atomic.Int32
	upstreamDone := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		connections.Add(1)
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = io.WriteString(w, "data: event\n\n")
		if flusher, ok := w.(http.Flusher); ok {
			flusher.Flush()
		}
		<-r.Context().Done()
		close(upstreamDone)
	}))
	defer server.Close()
	hub := newPboxEventHub(server.URL, "token", &http.Client{})
	first, ok := hub.subscribe()
	if !ok {
		t.Fatal("first subscriber rejected")
	}
	second, ok := hub.subscribe()
	if !ok {
		t.Fatal("second subscriber rejected")
	}
	for _, ch := range []chan []byte{first, second} {
		select {
		case event := <-ch:
			if string(event) != "data: 1\n\n" {
				t.Fatalf("unexpected event %q", event)
			}
		case <-time.After(time.Second):
			t.Fatal("subscriber did not receive event")
		}
	}
	if connections.Load() != 1 {
		t.Fatalf("upstream connections = %d", connections.Load())
	}
	hub.unsubscribe(first)
	hub.unsubscribe(second)
	select {
	case <-upstreamDone:
	case <-time.After(time.Second):
		t.Fatal("upstream connection did not stop")
	}
	hub.close()
}

func TestPboxEventHubCloseUnblocksSubscribers(t *testing.T) {
	hub := newPboxEventHub("http://127.0.0.1:1", "token", &http.Client{})
	ch, ok := hub.subscribe()
	if !ok {
		t.Fatal("subscriber rejected")
	}
	hub.close()
	select {
	case _, open := <-ch:
		if open {
			t.Fatal("subscriber channel remained open")
		}
	case <-time.After(time.Second):
		t.Fatal("subscriber channel remained open")
	}
}
