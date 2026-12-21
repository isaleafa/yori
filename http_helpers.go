package main

import (
	"bufio"
	"compress/gzip"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"
)

func (s *service) sharedHTTPClient(stream bool) *http.Client {
	s.clientInit.Do(func() {
		transport := &http.Transport{
			MaxIdleConns:          64,
			MaxIdleConnsPerHost:   32,
			IdleConnTimeout:       90 * time.Second,
			ResponseHeaderTimeout: 15 * time.Second,
			ForceAttemptHTTP2:     true,
		}
		s.httpClient = &http.Client{
			Transport: transport,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		}
		streamTransport := transport.Clone()
		streamTransport.ResponseHeaderTimeout = 30 * time.Second
		s.streamClient = &http.Client{
			Transport: streamTransport,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		}
	})
	if stream {
		return s.streamClient
	}
	return s.httpClient
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	if status != 0 {
		w.WriteHeader(status)
	}
	_ = json.NewEncoder(w).Encode(value)
}

func writeJSONError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]any{"error": message})
}

func joinUpstream(base, path string) string {
	return strings.TrimRight(base, "/") + "/" + strings.TrimLeft(path, "/")
}

func pipeUpstreamResponse(w http.ResponseWriter, resp *http.Response, headers ...string) error {
	defer resp.Body.Close()
	for _, header := range headers {
		if value := resp.Header.Get(header); value != "" {
			w.Header().Set(header, value)
		}
	}
	w.WriteHeader(resp.StatusCode)
	_, err := io.Copy(w, resp.Body)
	return err
}

type gzipResponseWriter struct {
	request    *http.Request
	writer     http.ResponseWriter
	status     int
	decided    bool
	committed  bool
	compressed bool
	wroteBody  bool
	gzipWriter *gzip.Writer
}

func (w *gzipResponseWriter) Header() http.Header {
	return w.writer.Header()
}

func (w *gzipResponseWriter) WriteHeader(status int) {
	if w.status != 0 || w.committed {
		return
	}
	w.status = status
}

func (w *gzipResponseWriter) Write(data []byte) (int, error) {
	w.wroteBody = true
	if !w.decided && w.Header().Get("Content-Type") == "" && len(data) > 0 {
		w.Header().Set("Content-Type", http.DetectContentType(data))
	}
	w.decide()
	w.commit()
	if w.compressed {
		_, err := w.gzipWriter.Write(data)
		return len(data), err
	}
	return w.writer.Write(data)
}

func (w *gzipResponseWriter) Flush() {
	w.wroteBody = true
	w.decide()
	w.commit()
	if w.compressed {
		_ = w.gzipWriter.Flush()
	}
	if flusher, ok := w.writer.(http.Flusher); ok {
		flusher.Flush()
	}
}

func (w *gzipResponseWriter) Unwrap() http.ResponseWriter {
	return w.writer
}

func (w *gzipResponseWriter) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	hijacker, ok := w.writer.(http.Hijacker)
	if !ok {
		return nil, nil, http.ErrNotSupported
	}
	return hijacker.Hijack()
}

func (w *gzipResponseWriter) Push(target string, opts *http.PushOptions) error {
	pusher, ok := w.writer.(http.Pusher)
	if !ok {
		return http.ErrNotSupported
	}
	return pusher.Push(target, opts)
}

func (w *gzipResponseWriter) decide() {
	if w.decided {
		return
	}
	w.decided = true
	if w.request.Method == http.MethodHead || w.request.Header.Get("Range") != "" || w.Header().Get("Content-Encoding") != "" {
		w.compressed = false
		return
	}
	if w.status == http.StatusNoContent || w.status == http.StatusNotModified || w.status == http.StatusPartialContent || (w.status >= 100 && w.status < 200) {
		w.compressed = false
		return
	}
	w.compressed = acceptsGzip(w.request.Header.Get("Accept-Encoding")) && compressibleResponse(w.request.URL.Path, w.Header().Get("Content-Type"))
}

func (w *gzipResponseWriter) commit() {
	if w.committed {
		return
	}
	if w.status == 0 {
		w.status = http.StatusOK
	}
	if w.compressed {
		w.Header().Del("Content-Length")
		w.Header().Set("Content-Encoding", "gzip")
		seen := false
		for _, value := range w.Header().Values("Vary") {
			for _, token := range strings.Split(value, ",") {
				if strings.EqualFold(strings.TrimSpace(token), "Accept-Encoding") {
					seen = true
					break
				}
			}
			if seen {
				break
			}
		}
		if !seen {
			w.Header().Add("Vary", "Accept-Encoding")
		}
		w.gzipWriter = gzip.NewWriter(w.writer)
	}
	w.writer.WriteHeader(w.status)
	if w.compressed && w.gzipWriter == nil {
		w.gzipWriter = gzip.NewWriter(w.writer)
	}
	w.committed = true
}

func (w *gzipResponseWriter) finish() {
	if !w.wroteBody && !w.committed {
		if w.status > 0 {
			w.writer.WriteHeader(w.status)
			w.committed = true
		}
		return
	}
	if w.compressed && w.gzipWriter != nil {
		_ = w.gzipWriter.Close()
	}
}

func parseQValue(params []string) (float64, bool) {
	q := 1.0
	for _, parameter := range params {
		parameter = strings.TrimSpace(parameter)
		if len(parameter) >= 2 && strings.EqualFold(parameter[:2], "q=") {
			parsed, err := strconv.ParseFloat(strings.TrimSpace(parameter[2:]), 64)
			if err != nil || parsed < 0 || parsed > 1 {
				return 0, false
			}
			q = parsed
		}
	}
	return q, true
}

func acceptsGzip(raw string) bool {
	hasGzip := false
	gzipQ := 0.0
	hasWildcard := false
	wildcardQ := 0.0
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		pieces := strings.Split(part, ";")
		coding := strings.TrimSpace(pieces[0])
		q, ok := parseQValue(pieces[1:])
		if !ok {
			continue
		}
		switch {
		case strings.EqualFold(coding, "gzip"):
			if !hasGzip || q > gzipQ {
				gzipQ = q
			}
			hasGzip = true
		case coding == "*":
			if !hasWildcard || q > wildcardQ {
				wildcardQ = q
			}
			hasWildcard = true
		}
	}
	if hasGzip {
		return gzipQ > 0
	}
	if hasWildcard {
		return wildcardQ > 0
	}
	return false
}

func compressibleResponse(path, contentType string) bool {
	for _, suffix := range []string{".ipa", ".png", ".jpg", ".jpeg", ".webp", ".gz", ".zip"} {
		if strings.HasSuffix(strings.ToLower(path), suffix) {
			return false
		}
	}
	contentType = strings.ToLower(strings.TrimSpace(strings.Split(contentType, ";")[0]))
	if contentType == "text/event-stream" {
		return false
	}
	return strings.HasPrefix(contentType, "text/") || contentType == "application/json" || contentType == "application/javascript" || contentType == "application/xml" || contentType == "image/svg+xml"
}

func (s *service) gzipMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead || r.URL.Path == frpWebsocketPath || strings.HasPrefix(strings.ToLower(r.URL.Path), "/api/events") || strings.HasPrefix(strings.ToLower(r.URL.Path), "/api/feed/events") || strings.HasPrefix(strings.ToLower(r.URL.Path), "/api/pbox/events") {
			next.ServeHTTP(w, r)
			return
		}
		wrapped := &gzipResponseWriter{request: r, writer: w}
		next.ServeHTTP(wrapped, r)
		wrapped.finish()
	})
}
