package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"net/http"
	"strings"
	"time"
)

func (s *service) routes() http.Handler {
	mux := http.NewServeMux()
	files, _ := fs.Sub(assets, "web/dist")
	mux.Handle("GET /", http.FileServerFS(files))
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		// Lightweight liveness probe.
		if s.db == nil || s.db.PingContext(r.Context()) != nil {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		fmt.Fprintln(w, "ok")
	})
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		if !s.isAdmin(r) {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		s.health(w, r)
	})
	mux.HandleFunc("POST /api/login", s.login)
	mux.HandleFunc("POST /api/logout", s.logout)
	mux.HandleFunc("GET /api/config", s.handleConfig)
	mux.HandleFunc("GET /api/messages", s.messages)
	mux.HandleFunc("GET /api/events", s.handleEvents)
	mux.HandleFunc("GET /api/feed/events", s.handleFeedEvents)
	mux.HandleFunc("POST /api/feed/push", s.handleFeedPush)
	mux.HandleFunc("GET /api/feed", s.handleFeedList)
	mux.HandleFunc("POST /api/feed/read", s.handleFeedRead)
	mux.HandleFunc("POST /api/feed/star", s.handleFeedStar)
	mux.HandleFunc("POST /api/feed/delete", s.handleFeedDelete)
	mux.HandleFunc("POST /api/read", s.markRead)
	mux.HandleFunc("POST /api/pickup", s.markPickedUp)
	mux.HandleFunc("POST /api/messages/delete", s.deleteMessages)
	mux.HandleFunc("GET /api/pbox/items", s.pboxList)
	mux.HandleFunc("GET /api/pbox/events", s.pboxEvents)
	mux.HandleFunc("POST /api/pbox/items", s.pboxCreate)
	mux.HandleFunc("GET /api/pbox/items/{id}/file", s.pboxFile)
	mux.HandleFunc("POST /api/pbox/items/{id}/read", s.pboxRead)
	mux.HandleFunc("POST /api/pbox/items/read-all", s.pboxReadAll)
	mux.HandleFunc("DELETE /api/pbox/items/{id}", s.pboxDelete)
	mux.HandleFunc("POST /api/pbox/items/{id}/ask-ai", s.pboxAskAI)
	mux.HandleFunc("GET /api/adguard/status", s.handleAdguardStatus)
	mux.HandleFunc("POST /api/adguard/protection", s.handleAdguardProtection)
	mux.HandleFunc("GET /api/host/status", s.handleHostStatus)
	mux.HandleFunc("GET /api/aihot/resets", s.handleAIHotResets)
	mux.HandleFunc("POST /api/k40/webhook", s.k40Webhook)
	mux.HandleFunc("GET /api/k40/setup", s.k40Setup)
	mux.HandleFunc("GET /api/k40/battery", s.k40Battery)
	mux.HandleFunc("GET /api/k40/config", s.k40Config)
	mux.HandleFunc("POST /api/k40/wol", s.k40WOL)
	mux.HandleFunc("POST /api/k40/sms/send", s.k40SendSMS)
	mux.HandleFunc("GET /api/k40/usage-schedule", s.handleUsageScheduleGet)
	mux.HandleFunc("POST /api/k40/usage-schedule", s.handleUsageScheduleSet)
	mux.HandleFunc("GET /api/k40/calls", s.k40Calls)
	mux.HandleFunc("GET /api/app/release", s.handleAppRelease)
	mux.HandleFunc("GET /app/{token}/{file}", s.handleAppDist)
	mux.HandleFunc("GET /dns-query/{token}", s.handleDoH)
	mux.HandleFunc("POST /dns-query/{token}", s.handleDoH)
	mux.HandleFunc("GET /dns-query", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNotFound) })
	mux.HandleFunc("POST /dns-query", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNotFound) })
	s.registerToolRoutes(mux)
	return s.gzipMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == frpWebsocketPath {
			s.handleFrpWS(w, r)
			return
		}
		w.Header().Set("Cache-Control", cacheControlForPath(r.URL.Path))
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; img-src 'self' blob: data:; frame-ancestors 'none'; base-uri 'none'")
		if src := r.Header.Get("Origin"); src != "" && !s.isAllowedOrigin(src) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		limit := int64(65536)
		if r.URL.Path == "/api/pbox/items" && r.Method == http.MethodPost {
			limit = pboxMaxUploadBytes
		} else if r.URL.Path == "/api/feed/push" && r.Method == http.MethodPost {
			limit = 262144
		}
		r.Body = http.MaxBytesReader(w, r.Body, limit)
		mux.ServeHTTP(w, r)
	}))
}

func (s *service) isAllowedOrigin(src string) bool {
	if s.demoMode && (strings.HasPrefix(src, "http://127.0.0.1:") || strings.HasPrefix(src, "http://localhost:")) {
		return true
	}
	if s.publicOrigin != "" && src == strings.TrimRight(s.publicOrigin, "/") {
		return true
	}
	if len(s.allowedOrigins) > 0 {
		for _, allowed := range s.allowedOrigins {
			if src == allowed {
				return true
			}
		}
	}
	for _, allowed := range defaultAllowedOrigins {
		if src == allowed {
			return true
		}
	}
	return false
}

func cacheControlForPath(path string) string {
	switch {
	case strings.HasPrefix(path, "/assets/"):
		return "public, max-age=31536000, immutable"
	case strings.HasPrefix(path, "/icons/") || path == "/manifest.webmanifest":
		return "public, max-age=3600"
	default:
		return "no-store"
	}
}

func (s *service) closeEventHubs() {
	if s.events != nil {
		s.events.close()
	}
	if s.feedEvents != nil {
		s.feedEvents.close()
	}
	if s.pboxEventsHub != nil {
		s.pboxEventsHub.close()
	}
}

func (s *service) health(w http.ResponseWriter, r *http.Request) {
	cacheKey := fmt.Sprintf("%t:%t:%t:%p", s.k40Configured(), s.deliveryRunning.Load(), s.bark != "", s.doh)
	ttl := s.healthCacheTTL
	if ttl == 0 {
		ttl = 5 * time.Second
	}
	if ttl < 0 {
		body, statusCode := s.computeHealth(context.WithoutCancel(r.Context()))
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(statusCode)
		_, _ = w.Write(body)
		return
	}
	for {
		s.healthCacheMu.Lock()
		if len(s.healthCacheBody) > 0 && s.healthCacheKey == cacheKey && time.Since(s.healthCacheAt) < ttl {
			body, statusCode := append([]byte(nil), s.healthCacheBody...), s.healthCacheCode
			s.healthCacheMu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(statusCode)
			_, _ = w.Write(body)
			return
		}
		if s.healthCacheComputing {
			wait := s.healthCacheWait
			s.healthCacheMu.Unlock()
			select {
			case <-r.Context().Done():
				return
			case <-wait:
			}
			continue
		}
		s.healthCacheComputing = true
		s.healthCacheWait = make(chan struct{})
		wait := s.healthCacheWait
		s.healthCacheMu.Unlock()
		body, statusCode := s.computeHealth(context.WithoutCancel(r.Context()))
		s.healthCacheMu.Lock()
		s.healthCacheBody = append([]byte(nil), body...)
		s.healthCacheCode = statusCode
		s.healthCacheKey = cacheKey
		s.healthCacheAt = time.Now()
		s.healthCacheComputing = false
		close(wait)
		s.healthCacheWait = nil
		s.healthCacheMu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(statusCode)
		_, _ = w.Write(body)
		return
	}
}

func (s *service) computeHealth(parent context.Context) ([]byte, int) {
	ctx, cancel := context.WithTimeout(parent, healthCheckTimeout)
	defer cancel()
	databaseOK := s.db != nil && s.db.PingContext(ctx) == nil
	var pending, failed int64
	if databaseOK {
		if err := s.db.QueryRowContext(ctx, `SELECT
			COALESCE(SUM(CASE WHEN status='pending' THEN 1 ELSE 0 END),0),
			COALESCE(SUM(CASE WHEN status='failed' THEN 1 ELSE 0 END),0)
			FROM messages`).Scan(&pending, &failed); err != nil {
			databaseOK = false
		}
	}
	dnsConfigured := s.doh != nil
	dnsOK := !dnsConfigured || s.dnsHealthy(ctx)
	deliveryRunning := s.deliveryRunning.Load()
	deliveryRequired := s.bark != ""
	deliveryOK := !deliveryRequired || deliveryRunning
	k40Configured := s.k40Configured()
	days := 0
	if s.certificates != nil {
		days = s.certificates.remainingDays()
	}
	tlsOK := s.certificates == nil || days >= 21
	rulesOK := !dnsConfigured || filtersCurrent("filters", time.Now())
	statusCode := http.StatusOK
	status := "ok"
	if !databaseOK || !dnsOK || !deliveryOK {
		statusCode = http.StatusServiceUnavailable
		status = "unhealthy"
	} else if pending > 0 || failed > 0 || !k40Configured || !rulesOK || !tlsOK {
		status = "degraded"
	}
	body, _ := json.Marshal(map[string]any{
		"status": status,
		"checks": map[string]any{
			"tls":      map[string]any{"ok": tlsOK, "remaining_days": days},
			"filters":  map[string]any{"ok": rulesOK},
			"database": map[string]any{"ok": databaseOK},
			"dns":      map[string]any{"ok": dnsOK, "configured": dnsConfigured},
			"delivery": map[string]any{"ok": deliveryOK, "running": deliveryRunning, "pending": pending, "failed": failed},
			"k40":      map[string]any{"configured": k40Configured},
			"pbox":     map[string]any{"configured": s.pboxConfigured()},
			"bark":     map[string]any{"configured": s.bark != "", "encrypted": validBarkKey(s.barkKey)},
		},
	})
	return body, statusCode
}
