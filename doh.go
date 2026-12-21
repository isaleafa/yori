package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"io"
	"log"
	"mime"
	"net/http"
	"os"
	"strings"
	"time"
)

const (
	dohMaxDNSBytes   = 65535
	dohMinDNSBytes   = 12
	dohMaxConcurrent = 32
	dohTimeout       = 5 * time.Second
)

type dohProxy struct {
	token     string
	upstream  string
	client    *http.Client
	sem       chan struct{}
	healthSem chan struct{}
}

func optionalSecret(name string) string {
	data, err := os.ReadFile("private/" + name)
	if err != nil {
		return ""
	}
	val := strings.TrimSpace(string(data))
	if len(val) < 16 {
		log.Printf("secret %s ignored: too short", name)
		return ""
	}
	return val
}

func newDoHProxy(token, upstream string) *dohProxy {
	if token == "" || upstream == "" {
		return nil
	}
	transport := &http.Transport{
		MaxIdleConns:        32,
		MaxIdleConnsPerHost: 32,
		IdleConnTimeout:     60 * time.Second,
	}
	return &dohProxy{
		token:    token,
		upstream: upstream,
		client: &http.Client{
			Transport: transport,
			Timeout:   dohTimeout,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
		sem:       make(chan struct{}, dohMaxConcurrent),
		healthSem: make(chan struct{}, 1),
	}
}

func (s *service) handleDoH(w http.ResponseWriter, r *http.Request) {
	if s.doh == nil {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	token := r.PathValue("token")
	if token == "" || !matches(token, s.doh.token) {
		w.WriteHeader(http.StatusNotFound)
		return
	}

	var wire []byte
	switch r.Method {
	case http.MethodGet:
		vals, ok := r.URL.Query()["dns"]
		if !ok || len(vals) != 1 || vals[0] == "" {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if len(vals[0]) > base64.RawURLEncoding.EncodedLen(dohMaxDNSBytes) {
			w.WriteHeader(http.StatusRequestEntityTooLarge)
			return
		}
		decoded, err := base64.RawURLEncoding.DecodeString(vals[0])
		if err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		wire = decoded
	case http.MethodPost:
		mt, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
		if err != nil || mt != "application/dns-message" {
			w.WriteHeader(http.StatusUnsupportedMediaType)
			return
		}
		raw, err := io.ReadAll(io.LimitReader(r.Body, dohMaxDNSBytes+1))
		if err != nil {
			var maxErr *http.MaxBytesError
			if errors.As(err, &maxErr) {
				w.WriteHeader(http.StatusRequestEntityTooLarge)
				return
			}
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if len(raw) > dohMaxDNSBytes {
			w.WriteHeader(http.StatusRequestEntityTooLarge)
			return
		}
		wire = raw
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}

	if len(wire) < dohMinDNSBytes || len(wire) > dohMaxDNSBytes {
		w.WriteHeader(http.StatusBadRequest)
		return
	}

	body, status := s.doh.exchange(r.Context(), wire)
	if status != http.StatusOK {
		w.WriteHeader(status)
		return
	}
	w.Header().Set("Content-Type", "application/dns-message")
	_, _ = w.Write(body)
}

func (s *service) dnsHealthy(ctx context.Context) bool {
	if s.doh == nil {
		return false
	}
	// Root NS query. Require a successful answer, including at least one record.
	query := []byte{0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1}
	body, status := s.doh.exchangeWithSemaphore(ctx, query, s.doh.healthSem)
	return status == http.StatusOK && len(body) >= len(query)+12 &&
		body[2]&2 == 0 && body[3]&15 == 0 && (body[6] != 0 || body[7] != 0) &&
		bytes.Equal(body[12:17], query[12:])
}

func (d *dohProxy) exchange(ctx context.Context, wire []byte) ([]byte, int) {
	return d.exchangeWithSemaphore(ctx, wire, d.sem)
}

func (d *dohProxy) exchangeWithSemaphore(ctx context.Context, wire []byte, sem chan struct{}) ([]byte, int) {
	select {
	case sem <- struct{}{}:
		defer func() { <-sem }()
	default:
		return nil, http.StatusTooManyRequests
	}
	ctx, cancel := context.WithTimeout(ctx, dohTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, d.upstream, bytes.NewReader(wire))
	if err != nil {
		return nil, http.StatusBadGateway
	}
	req.Header.Set("Content-Type", "application/dns-message")
	req.Header.Set("Accept", "application/dns-message")
	resp, err := d.client.Do(req)
	if err != nil {
		if errors.Is(err, context.DeadlineExceeded) {
			return nil, http.StatusGatewayTimeout
		}
		return nil, http.StatusBadGateway
	}
	defer resp.Body.Close()
	mt, _, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if resp.StatusCode != http.StatusOK || err != nil || mt != "application/dns-message" {
		return nil, http.StatusBadGateway
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, dohMaxDNSBytes+1))
	if errors.Is(err, context.DeadlineExceeded) {
		return nil, http.StatusGatewayTimeout
	}
	if err != nil || len(body) < dohMinDNSBytes || len(body) > dohMaxDNSBytes ||
		body[2]&0x80 == 0 || !bytes.Equal(body[:2], wire[:2]) {
		return nil, http.StatusBadGateway
	}
	return body, http.StatusOK
}
