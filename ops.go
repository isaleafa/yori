package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

const (
	adguardDefaultBaseURL = "http://adguardhome:3000"
	adguardRequestTimeout = 6 * time.Second
	defaultHostStatusPath = "data/host_status.json"
)

func (s *service) adguardURL() string {
	if s.adguardBase != "" {
		return strings.TrimRight(s.adguardBase, "/")
	}
	return adguardDefaultBaseURL
}

func (s *service) hostStatusFile() string {
	if s.hostStatusPath != "" {
		return s.hostStatusPath
	}
	return defaultHostStatusPath
}

type adguardStatusResponse struct {
	Running                    bool    `json:"running"`
	ProtectionEnabled          bool    `json:"protection_enabled"`
	ProtectionDisabledDuration int64   `json:"protection_disabled_duration"`
	ProtectionDisabledUntil    *string `json:"protection_disabled_until"`
	Version                    string  `json:"version"`
	NumDNSQueries              int64   `json:"num_dns_queries"`
	NumBlockedFiltering        int64   `json:"num_blocked_filtering"`
	AvgProcessingMs            float64 `json:"avg_processing_ms"`
}

func (s *service) fetchAdguardStatus(ctx context.Context) (*adguardStatusResponse, int, error) {
	ctx, cancel := context.WithTimeout(ctx, adguardRequestTimeout)
	defer cancel()
	client := s.sharedHTTPClient(false)
	base := s.adguardURL()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+"/control/status", nil)
	if err != nil {
		return nil, http.StatusBadGateway, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, http.StatusBadGateway, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, resp.StatusCode, nil
	}
	var st struct {
		Running                    bool    `json:"running"`
		ProtectionEnabled          bool    `json:"protection_enabled"`
		ProtectionDisabledDuration int64   `json:"protection_disabled_duration"`
		ProtectionDisabledUntil    *string `json:"protection_disabled_until"`
		Version                    string  `json:"version"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&st); err != nil {
		return nil, http.StatusBadGateway, err
	}
	out := &adguardStatusResponse{
		Running:                    st.Running,
		ProtectionEnabled:          st.ProtectionEnabled,
		ProtectionDisabledDuration: st.ProtectionDisabledDuration,
		ProtectionDisabledUntil:    st.ProtectionDisabledUntil,
		Version:                    st.Version,
	}

	if sreq, err := http.NewRequestWithContext(ctx, http.MethodGet, base+"/control/stats", nil); err == nil {
		if sresp, err := client.Do(sreq); err == nil {
			defer sresp.Body.Close()
			if sresp.StatusCode == http.StatusOK {
				var stats struct {
					NumDNSQueries       int64   `json:"num_dns_queries"`
					NumBlockedFiltering int64   `json:"num_blocked_filtering"`
					AvgProcessingTime   float64 `json:"avg_processing_time"`
				}
				if json.NewDecoder(io.LimitReader(sresp.Body, 2<<20)).Decode(&stats) == nil {
					out.NumDNSQueries = stats.NumDNSQueries
					out.NumBlockedFiltering = stats.NumBlockedFiltering
					out.AvgProcessingMs = float64(int64(stats.AvgProcessingTime*100000)) / 100.0
				}
			}
		}
	}
	return out, http.StatusOK, nil
}

func (s *service) handleAdguardStatus(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	st, code, err := s.fetchAdguardStatus(r.Context())
	if err != nil || st == nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "无法读取 AdGuard Home 状态"})
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(st)
}

func (s *service) handleAdguardProtection(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var reqBody struct {
		Enabled     bool  `json:"enabled"`
		DurationSec int64 `json:"duration_sec"`
	}
	if err := json.NewDecoder(r.Body).Decode(&reqBody); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	payload := map[string]any{"enabled": reqBody.Enabled}
	if !reqBody.Enabled && reqBody.DurationSec > 0 {
		dur := reqBody.DurationSec
		if dur > 86400 {
			dur = 86400
		}
		payload["duration"] = dur * 1000
	}
	raw, _ := json.Marshal(payload)

	ctx, cancel := context.WithTimeout(r.Context(), adguardRequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.adguardURL()+"/control/protection", bytes.NewReader(raw))
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	client := s.sharedHTTPClient(false)
	resp, err := client.Do(req)
	if err != nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "无法连接 AdGuard Home"})
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "AdGuard Home 拒绝了切换请求"})
		return
	}

	st, code, err := s.fetchAdguardStatus(r.Context())
	if err != nil || st == nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "切换成功但状态读取失败"})
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(st)
}

func (s *service) handleHostStatus(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	path := s.hostStatusFile()
	info, err := os.Stat(path)
	data, readErr := os.ReadFile(path)
	if err != nil || readErr != nil || len(data) == 0 || len(data) > 512*1024 {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "4090 状态快照尚未生成"})
		return
	}
	etagSum := sha256.Sum256([]byte(fmt.Sprintf("%d:%d", info.ModTime().UnixNano(), info.Size())))
	etag := `"` + hex.EncodeToString(etagSum[:]) + `"`
	w.Header().Set("ETag", etag)
	if strings.TrimSpace(r.Header.Get("If-None-Match")) == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(data)
}
