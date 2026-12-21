package main

import (
	"compress/gzip"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func newAIHotTestService(t *testing.T, baseURL string) *service {
	t.Helper()
	return &service{
		db:        k40TestDB(t),
		admin:     "admin-secret-value-1234",
		device:    "device-secret-value-1234",
		aihotBase: baseURL,
	}
}

func TestHandleAIHotResetsUnauthorized(t *testing.T) {
	svc := newAIHotTestService(t, "")
	h := svc.routes()
	req := httptest.NewRequest(http.MethodGet, "/api/aihot/resets", nil)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", rec.Code)
	}
}

func TestHandleAIHotResetsFetchCacheETagAndBackoff(t *testing.T) {
	var hits atomic.Int64
	var codexFail atomic.Bool
	var codexRateLimit atomic.Bool

	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if gotUA := r.Header.Get("User-Agent"); gotUA != aihotUserAgent {
			t.Errorf("unexpected User-Agent: %q", gotUA)
		}
		if !strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			t.Errorf("expected gzip Accept-Encoding, got %q", r.Header.Get("Accept-Encoding"))
		}

		etag := `"etag-` + strings.TrimPrefix(r.URL.Path, "/api/v1/") + `"`
		if r.URL.Path == "/api/v1/codex-resets" {
			if codexRateLimit.Load() {
				w.Header().Set("Retry-After", "120")
				w.WriteHeader(http.StatusTooManyRequests)
				return
			}
			if codexFail.Load() {
				w.WriteHeader(http.StatusBadGateway)
				return
			}
		}
		if r.Header.Get("If-None-Match") == etag {
			w.Header().Set("ETag", etag)
			w.WriteHeader(http.StatusNotModified)
			return
		}

		payload := map[string]any{
			"checkedAt": "2026-12-20T08:00:00+08:00",
			"count":     0,
			"monitor":   map[string]any{"status": "healthy"},
			"outage":    nil,
			"events":    []any{},
		}
		switch r.URL.Path {
		case "/api/v1/codex-resets":
			events := make([]map[string]any, 0, 12)
			events = append(events, map[string]any{
				"id":           "ev-pending",
				"label":        "全员重置",
				"displayLabel": "额度重置",
				"status":       "announced",
				"title":        "Tibo 预告将重置额度",
				"scope":        "",
				"updatedAt":    "2026-12-19T13:41:43+08:00",
				"url":          "https://aihot.news/codex-reset",
				"presentation": map[string]any{
					"status":     "announced",
					"scopeLabel": "Plus / Pro",
				},
				"schedule": map[string]any{"label": "北京时间预计 12月20日 08:00 前"},
				"estimate": map[string]any{"label": "北京时间 12月20日 02:00–08:00", "reason": "推算说明"},
				"posts": []map[string]any{
					{
						"author":      "thsottiaux",
						"publishedAt": "2026-12-19T13:41:43+08:00",
						"stage":       "预告",
						"text":        "简短摘录",
						"fullText":    "完整中文翻译正文",
						"url":         "https://x.com/thsottiaux/status/1",
					},
				},
			})
			for i := 0; i < 11; i++ {
				events = append(events, map[string]any{
					"id":           "ev-old-" + string(rune('a'+i)),
					"label":        "全员重置",
					"displayLabel": "额度重置",
					"status":       "confirmed",
					"title":        "历史确认重置",
					"occurredOn":   "2026-12-15",
					"updatedAt":    "2026-12-15T08:00:00+08:00",
					"url":          "javascript:alert(1)",
				})
			}
			payload["count"] = 71
			payload["events"] = events
			payload["outage"] = map[string]any{
				"author":       "thsottiaux",
				"publishedAt":  "2026-12-20T01:00:00+08:00",
				"text":         "服务短暂异常",
				"originalText": "brief outage",
				"url":          "https://x.com/thsottiaux/status/99",
			}
		case "/api/v1/minimax-resets":
			payload["count"] = 6
			payload["events"] = []map[string]any{
				{
					"id":           "mm-1",
					"label":        "发重置卡",
					"displayLabel": "重置卡发放",
					"status":       "confirmed",
					"title":        "重置卡已发放",
					"confirmedAt":  "2026-12-17T14:04:50+08:00",
					"updatedAt":    "2026-12-17T14:04:50+08:00",
					"url":          "https://aihot.news/minimax-reset",
				},
			}
		}

		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("ETag", etag)
		gz := gzip.NewWriter(w)
		_ = json.NewEncoder(gz).Encode(payload)
		_ = gz.Close()
	}))
	defer upstream.Close()

	svc := newAIHotTestService(t, upstream.URL)
	fakeNow := time.Date(2026, 12, 20, 8, 30, 0, 0, time.UTC)
	store := svc.aihotStore()
	store.now = func() time.Time { return fakeNow }
	h := svc.routes()

	call := func(path string) (*httptest.ResponseRecorder, aihotResetsResponse) {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Authorization", "Bearer "+svc.admin)
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		var out aihotResetsResponse
		if rec.Code == http.StatusOK {
			if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
				t.Fatalf("decode response: %v", err)
			}
		}
		return rec, out
	}

	// 1. Cold fetch hits all 5 agents once
	rec, out := call("/api/aihot/resets")
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if hits.Load() != 5 {
		t.Fatalf("expected 5 upstream hits, got %d", hits.Load())
	}
	if len(out.Agents) != 5 {
		t.Fatalf("expected 5 agents, got %d", len(out.Agents))
	}
	codex := out.Agents[0]
	if codex.ID != "codex" || codex.TotalCount != 71 || codex.PendingCount != 1 {
		t.Fatalf("unexpected codex summary: %+v", codex)
	}
	if len(codex.Events) != aihotMaxEventsPerAgent {
		t.Fatalf("expected capped %d events, got %d", aihotMaxEventsPerAgent, len(codex.Events))
	}
	if codex.Events[0].PostText != "完整中文翻译正文" || codex.Events[0].Scope != "Plus / Pro" {
		t.Fatalf("unexpected first event: %+v", codex.Events[0])
	}
	if codex.Events[1].URL != "https://aihot.news/codex-reset" {
		t.Fatalf("expected unsafe javascript: URL sanitized to page URL, got %q", codex.Events[1].URL)
	}
	if codex.Outage == nil || codex.Outage.Text != "服务短暂异常" {
		t.Fatalf("expected outage parsed, got %+v", codex.Outage)
	}
	if codex.LatestConfirmedAt != "2026-12-15" {
		t.Fatalf("expected latest confirmed 2026-12-15, got %q", codex.LatestConfirmedAt)
	}
	// Verify out-of-order confirmed timestamps pick the newest one
	older := "2026-12-01T08:00:00+08:00"
	newer := "2026-12-18T09:30:00+08:00"
	unordered := convertAIHotSnapshot(aihotAgentSpecs[0], aihotUpstreamSnapshot{
		Events: []aihotUpstreamEvent{
			{ID: "old", Status: "confirmed", Title: "旧重置", ConfirmedAt: &older},
			{ID: "new", Status: "confirmed", Title: "新重置", ConfirmedAt: &newer},
		},
	})
	if unordered.LatestConfirmedAt != newer || unordered.LatestConfirmedTitle != "新重置" {
		t.Fatalf("expected newest confirmed event selected regardless of order, got %q (%q)", unordered.LatestConfirmedAt, unordered.LatestConfirmedTitle)
	}

	// 2. Within TTL + cooldown: neither normal nor ?refresh=1 hits upstream
	fakeNow = fakeNow.Add(10 * time.Second)
	_, _ = call("/api/aihot/resets")
	_, _ = call("/api/aihot/resets?refresh=1")
	if hits.Load() != 5 {
		t.Fatalf("expected cache & cooldown to avoid upstream hits, got %d", hits.Load())
	}

	// 3. Past cooldown with ?refresh=1: sends If-None-Match and reuses cached data on 304
	fakeNow = fakeNow.Add(35 * time.Second)
	rec, out = call("/api/aihot/resets?refresh=1")
	if rec.Code != http.StatusOK || out.Stale {
		t.Fatalf("expected clean 304 refresh, code=%d stale=%v", rec.Code, out.Stale)
	}
	if hits.Load() != 10 {
		t.Fatalf("expected 10 upstream hits after conditional refresh, got %d", hits.Load())
	}
	if out.Agents[0].TotalCount != 71 || len(out.Agents[0].Events) != aihotMaxEventsPerAgent {
		t.Fatalf("expected cached codex data preserved on 304, got %+v", out.Agents[0])
	}

	// 4. Rate limit on Codex triggers Retry-After backoff while keeping stale Codex data
	codexRateLimit.Store(true)
	fakeNow = fakeNow.Add(6 * time.Minute)
	rec, out = call("/api/aihot/resets")
	if rec.Code != http.StatusOK || !out.Stale {
		t.Fatalf("expected 200 stale=true on partial 429, code=%d stale=%v", rec.Code, out.Stale)
	}
	if out.Agents[0].Error == "" || out.Agents[0].TotalCount != 71 {
		t.Fatalf("expected codex stale data + error note, got %+v", out.Agents[0])
	}
	hitsBeforeBackoff := hits.Load()

	// Next refresh 40s later must skip codex due to 120s Retry-After (only 4 agents queried)
	fakeNow = fakeNow.Add(40 * time.Second)
	_, out = call("/api/aihot/resets?refresh=1")
	if delta := hits.Load() - hitsBeforeBackoff; delta != 4 {
		t.Fatalf("expected 4 upstream hits while codex in Retry-After backoff, got %d", delta)
	}
	if !out.Stale {
		t.Fatalf("expected stale=true while codex in backoff")
	}
}

func TestHandleAIHotResetsColdStartAllFailReturns502(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer upstream.Close()

	svc := newAIHotTestService(t, upstream.URL)
	h := svc.routes()

	req := httptest.NewRequest(http.MethodGet, "/api/aihot/resets", nil)
	req.Header.Set("Authorization", "Bearer "+svc.admin)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 on total cold-start failure, got %d", rec.Code)
	}
}
