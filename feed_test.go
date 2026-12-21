package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestFeedPushDedupeQueryAndActions(t *testing.T) {
	db := k40TestDB(t)
	app := &service{
		db:     db,
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
	}
	h := app.routes()

	// Unauthenticated push rejected.
	req := httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(`{"title":"t","body_md":"b"}`))
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", w.Code)
	}

	// Device token push with dedupe_key.
	body1 := `{"channel":"paper","level":"info","title":"TSFM 论文日报","body_md":"## 精选\n- Paper A","source":"tsfm-paper-watch","dedupe_key":"tsfm-20261219"}`
	req = httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(body1))
	req.Header.Set("Authorization", "Bearer "+app.device)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("push1 expected 200, got %d: %s", w.Code, w.Body.String())
	}
	var res1 struct {
		OK        bool  `json:"ok"`
		ID        int64 `json:"id"`
		Duplicate bool  `json:"duplicate"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &res1)
	if !res1.OK || res1.ID != 1 || res1.Duplicate {
		t.Fatalf("unexpected push1: %#v", res1)
	}

	// Duplicate dedupe_key returns same ID without inserting a second row.
	req = httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(body1))
	req.Header.Set("Authorization", "Bearer "+app.device)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	var res2 struct {
		OK        bool  `json:"ok"`
		ID        int64 `json:"id"`
		Duplicate bool  `json:"duplicate"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &res2)
	if !res2.OK || res2.ID != 1 || !res2.Duplicate {
		t.Fatalf("expected duplicate id=1, got %#v", res2)
	}

	// Push an alert item.
	body2 := `{"channel":"ops","level":"alert","title":"VPS 离线","body_md":"node1 不可达","source":"vps-watch","dedupe_key":"vps-alert-1"}`
	req = httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(body2))
	req.Header.Set("Authorization", "Bearer "+app.device)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("push2 failed: %d", w.Code)
	}

	// List all via admin bearer.
	req = httptest.NewRequest(http.MethodGet, "/api/feed", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("list failed: %d", w.Code)
	}
	var listRes struct {
		Items       []map[string]any `json:"items"`
		UnreadTotal int              `json:"unread_total"`
		Counts      map[string]int   `json:"counts"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &listRes)
	if len(listRes.Items) != 2 || listRes.UnreadTotal != 2 || listRes.Counts["alert"] != 1 || listRes.Counts["paper"] != 1 {
		t.Fatalf("unexpected list: %#v", listRes)
	}

	// Star id=1 and mark alert channel read.
	req = httptest.NewRequest(http.MethodPost, "/api/feed/star", strings.NewReader(`{"id":1,"starred":true}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNoContent {
		t.Fatalf("star expected 204, got %d", w.Code)
	}

	req = httptest.NewRequest(http.MethodPost, "/api/feed/read", strings.NewReader(`{"all":true,"channel":"alert"}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNoContent {
		t.Fatalf("read expected 204, got %d", w.Code)
	}

	req = httptest.NewRequest(http.MethodGet, "/api/feed?starred=1", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	_ = json.Unmarshal(w.Body.Bytes(), &listRes)
	if len(listRes.Items) != 1 || listRes.UnreadTotal != 1 || listRes.Counts["starred"] != 1 {
		t.Fatalf("unexpected starred list: %#v", listRes)
	}

	// Delete id=2.
	req = httptest.NewRequest(http.MethodPost, "/api/feed/delete", strings.NewReader(`{"ids":[2]}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNoContent {
		t.Fatalf("delete expected 204, got %d", w.Code)
	}

	// Long dedupe keys sharing 160-byte prefix must not collide (B2).
	prefix := strings.Repeat("a", 165)
	for i, suffix := range []string{"-one", "-two"} {
		payload, _ := json.Marshal(map[string]any{
			"channel":    "brief",
			"title":      "LongKey " + suffix,
			"body_md":    "body",
			"dedupe_key": prefix + suffix,
		})
		req = httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(string(payload)))
		req.Header.Set("Authorization", "Bearer "+app.device)
		w = httptest.NewRecorder()
		h.ServeHTTP(w, req)
		var r struct {
			OK        bool `json:"ok"`
			Duplicate bool `json:"duplicate"`
		}
		_ = json.Unmarshal(w.Body.Bytes(), &r)
		if w.Code != http.StatusOK || !r.OK || r.Duplicate {
			t.Fatalf("long key %d unexpectedly collided: code=%d res=%#v", i, w.Code, r)
		}
	}

	// Mark only starred read must not clear unstarred unread items (B1).
	req = httptest.NewRequest(http.MethodPost, "/api/feed/read", strings.NewReader(`{"all":true,"channel":"starred"}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNoContent {
		t.Fatalf("starred read expected 204, got %d", w.Code)
	}
	req = httptest.NewRequest(http.MethodGet, "/api/feed", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	_ = json.Unmarshal(w.Body.Bytes(), &listRes)
	if listRes.UnreadTotal != 2 {
		t.Fatalf("expected 2 unstarred items still unread after starred mark-read, got %d", listRes.UnreadTotal)
	}
}

func TestFeedScheduleChannel(t *testing.T) {
	if got := normalizeFeedChannel("schedule"); got != "schedule" {
		t.Fatalf("expected schedule channel preserved, got %q", got)
	}
	if got := feedChannelLabel("schedule"); got != "日程" {
		t.Fatalf("expected 日程 label, got %q", got)
	}
	svc := &service{
		db:     k40TestDB(t),
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
	}
	h := svc.routes()

	pushReq := httptest.NewRequest(http.MethodPost, "/api/feed/push", strings.NewReader(`{"channel":"schedule","source":"shiguangxu","title":"时光序今日日程","body_md":"今日暂无未完成日程。"}`))
	pushReq.Header.Set("Authorization", "Bearer "+svc.device)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, pushReq)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}

	listReq := httptest.NewRequest(http.MethodGet, "/api/feed?channel=schedule", nil)
	listReq.Header.Set("Authorization", "Bearer "+svc.admin)
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, listReq)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	var res struct {
		Items  []map[string]any `json:"items"`
		Counts map[string]int   `json:"counts"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(res.Items) != 1 || res.Counts["schedule"] != 1 || res.Counts["brief"] != 0 {
		t.Fatalf("unexpected schedule feed response: items=%d counts=%+v", len(res.Items), res.Counts)
	}
}
