package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestDoHProxyAuthRFC8484AndIsolation(t *testing.T) {
	var seenMethod, seenPath, seenCookie, seenAuth string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenMethod = r.Method
		seenPath = r.URL.Path
		seenCookie = r.Header.Get("Cookie")
		seenAuth = r.Header.Get("Authorization")
		body, _ := io.ReadAll(r.Body)
		w.Header().Set("Content-Type", "application/dns-message")
		w.Header().Set("Set-Cookie", "agh=leaked")
		w.WriteHeader(http.StatusOK)
		body[2] |= 128
		_, _ = w.Write(body)
	}))
	defer upstream.Close()

	db, err := openDB(t.TempDir() + "/doh.db")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	token := "test-doh-secret-token-123456"
	s := &service{
		db:     db,
		admin:  "admin-secret-123456",
		device: "device-secret-123456",
		doh:    newDoHProxy(token, upstream.URL+"/dns-query"),
	}
	srv := httptest.NewServer(s.routes())
	defer srv.Close()

	sampleDNS := []byte{0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 'a', 0x00, 0x00, 0x01, 0x00, 0x01}

	answer := bytes.Clone(sampleDNS)
	answer[2] |= 128
	// Wrong token -> 404
	resp, err := http.Get(srv.URL + "/dns-query/wrong-token?dns=" + base64.RawURLEncoding.EncodeToString(sampleDNS))
	if err != nil || resp.StatusCode != 404 {
		t.Fatalf("wrong token expected 404, got err=%v resp=%v", err, resp)
	}
	resp.Body.Close()

	// Missing token -> 404 (not falling through to static files)
	resp, err = http.Get(srv.URL + "/dns-query")
	if err != nil || resp.StatusCode != 404 {
		t.Fatalf("missing token expected 404, got err=%v resp=%v", err, resp)
	}
	resp.Body.Close()

	// Valid GET RFC 8484 -> converted to upstream POST /dns-query without leaking headers
	req, _ := http.NewRequest("GET", srv.URL+"/dns-query/"+token+"?dns="+base64.RawURLEncoding.EncodeToString(sampleDNS), nil)
	req.Header.Set("Cookie", "__Host-inbox=secret")
	req.Header.Set("Authorization", "Bearer secret")
	resp, err = http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("valid GET DoH failed: err=%v resp=%v", err, resp)
	}
	gotBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !bytes.Equal(gotBody, answer) {
		t.Fatalf("GET DoH body mismatch")
	}
	if resp.Header.Get("Content-Type") != "application/dns-message" {
		t.Fatalf("unexpected Content-Type: %q", resp.Header.Get("Content-Type"))
	}
	if resp.Header.Get("Set-Cookie") != "" {
		t.Fatalf("upstream Set-Cookie leaked")
	}
	if seenMethod != "POST" || seenPath != "/dns-query" || seenCookie != "" || seenAuth != "" {
		t.Fatalf("upstream isolation broken: method=%s path=%s cookie=%q auth=%q", seenMethod, seenPath, seenCookie, seenAuth)
	}

	// Valid POST RFC 8484
	req, _ = http.NewRequest("POST", srv.URL+"/dns-query/"+token, bytes.NewReader(sampleDNS))
	req.Header.Set("Content-Type", "application/dns-message")
	resp, err = http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("valid POST DoH failed: err=%v resp=%v", err, resp)
	}
	gotBody, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	if !bytes.Equal(gotBody, answer) {
		t.Fatalf("POST DoH body mismatch")
	}

	// Wrong Content-Type -> 415
	req, _ = http.NewRequest("POST", srv.URL+"/dns-query/"+token, bytes.NewReader(sampleDNS))
	req.Header.Set("Content-Type", "application/json")
	resp, err = http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != 415 {
		t.Fatalf("wrong content-type expected 415, got %d", resp.StatusCode)
	}
	resp.Body.Close()

	// Oversized POST (> 65535) -> 413
	big := make([]byte, dohMaxDNSBytes+1)
	req, _ = http.NewRequest("POST", srv.URL+"/dns-query/"+token, bytes.NewReader(big))
	req.Header.Set("Content-Type", "application/dns-message")
	resp, err = http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != 413 {
		t.Fatalf("oversized POST expected 413, got %d", resp.StatusCode)
	}
	resp.Body.Close()
}

func TestDNSHealth(t *testing.T) {
	for _, mode := range []string{"ok", "servfail", "echo", "wrong-id", "empty", "html", "timeout"} {
		t.Run(mode, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				body, _ := io.ReadAll(r.Body)
				w.Header().Set("Content-Type", "application/dns-message")
				body[2] |= 128
				body[7] = 1
				body = append(body, 0, 0, 2, 0, 1, 0, 0, 0, 60, 0, 3, 1, 'a', 0)
				switch mode {
				case "servfail":
					body[3] = 2
				case "echo":
					body[2] = 1
				case "wrong-id":
					body[1]++
				case "empty":
					body = nil
				case "html":
					w.Header().Set("Content-Type", "text/html")
				case "timeout":
					<-r.Context().Done()
					return
				}
				_, _ = w.Write(body)
			}))
			defer server.Close()
			s := service{doh: newDoHProxy("test", server.URL)}
			ctx, cancel := context.WithTimeout(context.Background(), time.Second)
			defer cancel()
			if s.dnsHealthy(ctx) != (mode == "ok") {
				t.Fatal("unexpected DNS health")
			}
		})
	}
}
