package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestPboxProxyAuthAndRouting(t *testing.T) {
	var gotMethod, gotPath, gotQuery, gotAuth, gotBody string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotMethod = r.Method
		gotPath = r.URL.Path
		gotQuery = r.URL.RawQuery
		gotAuth = r.Header.Get("Authorization")
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"items":[],"has_more":false}`))
	}))
	defer upstream.Close()

	app := &service{
		db:        k40TestDB(t),
		admin:     "admin-secret-value-1234",
		device:    "device-secret-value-1234",
		pboxBase:  upstream.URL,
		pboxToken: "pbox-secret-token-123456",
	}
	h := app.routes()

	// Unauthenticated rejected.
	req := httptest.NewRequest(http.MethodGet, "/api/pbox/items", nil)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", w.Code)
	}

	// List strips disallowed query params and forwards Bearer token.
	req = httptest.NewRequest(http.MethodGet, "/api/pbox/items?limit=10&evil=1&unread=1", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK || gotPath != "/api/items" || strings.Contains(gotQuery, "evil") || gotAuth != "Bearer pbox-secret-token-123456" {
		t.Fatalf("unexpected list proxy: code=%d path=%q query=%q auth=%q", w.Code, gotPath, gotQuery, gotAuth)
	}

	// POST forwards body.
	req = httptest.NewRequest(http.MethodPost, "/api/pbox/items", strings.NewReader(`{"text":"hello"}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	req.Header.Set("Content-Type", "application/json")
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK || gotMethod != http.MethodPost || gotBody != `{"text":"hello"}` {
		t.Fatalf("unexpected create proxy: code=%d method=%q body=%q", w.Code, gotMethod, gotBody)
	}

	// Invalid ID rejected.
	req = httptest.NewRequest(http.MethodPost, "/api/pbox/items/abc/ask-ai", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for non-numeric id, got %d", w.Code)
	}

	// Valid ask-ai routed properly.
	req = httptest.NewRequest(http.MethodPost, "/api/pbox/items/42/ask-ai", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK || gotPath != "/api/items/42/ask-ai" {
		t.Fatalf("unexpected ask-ai proxy: code=%d path=%q", w.Code, gotPath)
	}
}

func TestPboxEventsStream(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/events" || r.Header.Get("Authorization") != "Bearer pbox-secret-token-123456" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		_, _ = io.WriteString(w, ": connected\n\nevent: created\ndata: {\"id\":99}\n\n")
		flusher.Flush()
	}))
	defer upstream.Close()

	app := &service{
		db:        k40TestDB(t),
		admin:     "admin-secret-value-1234",
		device:    "device-secret-value-1234",
		pboxBase:  upstream.URL,
		pboxToken: "pbox-secret-token-123456",
	}
	h := app.routes()

	req := httptest.NewRequest(http.MethodGet, "/api/pbox/events", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	body := w.Body.String()
	if w.Code != http.StatusOK || !strings.Contains(body, ": connected") || !strings.Contains(body, "data: 1") {
		t.Fatalf("unexpected pbox events response: code=%d body=%q", w.Code, body)
	}
}
