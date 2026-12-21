package main

import (
	"bufio"
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestEventsSSEBroadcastsOnWebhook(t *testing.T) {
	db := k40TestDB(t)
	app := &service{
		db:     db,
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
	}
	srv := httptest.NewServer(app.routes())
	defer srv.Close()

	// Unauthenticated SSE rejected.
	resp, err := http.Get(srv.URL + "/api/events")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", resp.StatusCode)
	}

	// Authenticated SSE receives event immediately on K40 webhook ingest.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, srv.URL+"/api/events", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	sseResp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer sseResp.Body.Close()
	if sseResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d", sseResp.StatusCode)
	}

	scanner := bufio.NewScanner(sseResp.Body)
	if !scanner.Scan() || !strings.HasPrefix(scanner.Text(), ": connected") {
		t.Fatalf("expected initial connected comment, got %q", scanner.Text())
	}

	// Send a K40 webhook in parallel.
	whReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/api/k40/webhook", strings.NewReader(`{"from":"10086","org_content":"验证码 123456","card_slot":"1001"}`))
	whReq.Header.Set("Authorization", "Bearer "+app.device)
	whReq.Header.Set("Content-Type", "application/json")
	whResp, err := http.DefaultClient.Do(whReq)
	if err != nil {
		t.Fatal(err)
	}
	whResp.Body.Close()
	if whResp.StatusCode != http.StatusOK {
		t.Fatalf("webhook expected 200, got %d", whResp.StatusCode)
	}

	gotEvent := false
	for scanner.Scan() {
		line := scanner.Text()
		if line == "data: 1" {
			gotEvent = true
			break
		}
	}
	if !gotEvent {
		t.Fatalf("did not receive SSE sms event: %v", scanner.Err())
	}
}
