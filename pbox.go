package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const (
	pboxMaxUploadBytes = 55 << 20
	pboxRequestTimeout = 2 * time.Minute
	pboxDefaultBaseURL = "https://pbox.example.com"
)

func (s *service) pboxConfigured() bool {
	return s.pboxBase != "" && s.pboxToken != ""
}

func (s *service) proxyPbox(w http.ResponseWriter, r *http.Request, upstreamMethod, upstreamPath string, allowQuery bool, streamBody bool) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	if !s.pboxConfigured() {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "服务端尚未配置「发给自己」收件箱令牌"})
		return
	}

	targetURL := joinUpstream(s.pboxBase, upstreamPath)
	if allowQuery {
		allowed := url.Values{}
		src := r.URL.Query()
		for _, k := range []string{"limit", "unread", "search", "type", "before"} {
			if v := strings.TrimSpace(src.Get(k)); v != "" {
				allowed.Set(k, v)
			}
		}
		if encoded := allowed.Encode(); encoded != "" {
			targetURL += "?" + encoded
		}
	}

	rc := http.NewResponseController(w)
	deadline := time.Now().Add(pboxRequestTimeout)
	_ = rc.SetReadDeadline(deadline)
	_ = rc.SetWriteDeadline(deadline)

	ctx, cancel := context.WithTimeout(r.Context(), pboxRequestTimeout)
	defer cancel()

	var bodyReader io.Reader
	if streamBody && r.Body != nil {
		bodyReader = r.Body
	}
	req, err := http.NewRequestWithContext(ctx, upstreamMethod, targetURL, bodyReader)
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	req.Header.Set("Authorization", "Bearer "+s.pboxToken)
	req.Header.Set("Accept", "*/*")
	if streamBody {
		if ct := r.Header.Get("Content-Type"); ct != "" {
			req.Header.Set("Content-Type", ct)
		}
		if r.ContentLength > 0 {
			req.ContentLength = r.ContentLength
		}
	}

	resp, err := s.sharedHTTPClient(false).Do(req)
	if err != nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "无法连接个人收件箱服务"})
		return
	}
	defer resp.Body.Close()

	for _, hdr := range []string{"Content-Type", "Content-Disposition", "Content-Length", "ETag"} {
		if v := resp.Header.Get(hdr); v != "" {
			w.Header().Set(hdr, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	if _, err := io.Copy(w, resp.Body); err != nil {
		log.Printf("pbox proxy response copy failed path=%s: %v", upstreamPath, err)
	}
}

func parsePositiveID(raw string) (string, bool) {
	v, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
	if err != nil || v <= 0 {
		return "", false
	}
	return strconv.FormatInt(v, 10), true
}

func (s *service) pboxList(w http.ResponseWriter, r *http.Request) {
	s.proxyPbox(w, r, http.MethodGet, "/api/items", true, false)
}

func (s *service) pboxCreate(w http.ResponseWriter, r *http.Request) {
	s.proxyPbox(w, r, http.MethodPost, "/api/items", false, true)
}

func (s *service) pboxFile(w http.ResponseWriter, r *http.Request) {
	id, ok := parsePositiveID(r.PathValue("id"))
	if !ok {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	s.proxyPbox(w, r, http.MethodGet, "/api/items/"+id+"/file", false, false)
}

func (s *service) pboxRead(w http.ResponseWriter, r *http.Request) {
	id, ok := parsePositiveID(r.PathValue("id"))
	if !ok {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	s.proxyPbox(w, r, http.MethodPost, "/api/items/"+id+"/read", false, false)
}

func (s *service) pboxReadAll(w http.ResponseWriter, r *http.Request) {
	s.proxyPbox(w, r, http.MethodPost, "/api/items/read-all", false, false)
}

func (s *service) pboxDelete(w http.ResponseWriter, r *http.Request) {
	id, ok := parsePositiveID(r.PathValue("id"))
	if !ok {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	s.proxyPbox(w, r, http.MethodDelete, "/api/items/"+id, false, false)
}

func (s *service) pboxAskAI(w http.ResponseWriter, r *http.Request) {
	id, ok := parsePositiveID(r.PathValue("id"))
	if !ok {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	s.proxyPbox(w, r, http.MethodPost, "/api/items/"+id+"/ask-ai", false, false)
}

func (s *service) pboxEvents(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	if !s.pboxConfigured() {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	flusher, ok := w.(http.Flusher)
	if !ok {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	hub := s.ensurePboxEvents()
	ch, ok := hub.subscribe()
	if !ok {
		w.WriteHeader(http.StatusTooManyRequests)
		return
	}
	defer hub.unsubscribe(ch)
	rc := http.NewResponseController(w)
	_ = rc.SetWriteDeadline(time.Time{})
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache, no-store")
	w.Header().Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)
	_, _ = fmt.Fprint(w, ": connected\n\n")
	flusher.Flush()
	ticker := time.NewTicker(eventPingInterval)
	defer ticker.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case event, open := <-ch:
			if !open || event == nil {
				return
			}
			if _, err := w.Write(event); err != nil {
				return
			}
			flusher.Flush()
		case <-ticker.C:
			if _, err := fmt.Fprint(w, ": ping\n\n"); err != nil {
				return
			}
			flusher.Flush()
		}
	}
}
