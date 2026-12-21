package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	defaultAIHotBase        = "https://aihot.news"
	aihotUserAgent          = "aihot-api/2.0.0"
	aihotCacheTTL           = 5 * time.Minute
	aihotManualCooldown     = 30 * time.Second
	aihotRequestTimeout     = 12 * time.Second
	aihotMaxResponseBytes   = 2 << 20
	aihotMaxEventsPerAgent  = 8
)

type aihotAgentSpec struct {
	ID      string
	Name    string
	APIPath string
	PageURL string
}

var aihotAgentSpecs = []aihotAgentSpec{
	{ID: "codex", Name: "Codex", APIPath: "/api/v1/codex-resets", PageURL: "https://aihot.news/codex-reset"},
	{ID: "antigravity", Name: "Antigravity", APIPath: "/api/v1/antigravity-resets", PageURL: "https://aihot.news/antigravity-reset"},
	{ID: "claude", Name: "Claude", APIPath: "/api/v1/claude-resets", PageURL: "https://aihot.news/claude-reset"},
	{ID: "grok-bot", Name: "Grok Bot", APIPath: "/api/v1/grok-bot-resets", PageURL: "https://aihot.news/grok-bot-reset"},
	{ID: "minimax", Name: "MiniMax", APIPath: "/api/v1/minimax-resets", PageURL: "https://aihot.news/minimax-reset"},
}

type aihotResetsResponse struct {
	FetchedAt int64                 `json:"fetched_at"`
	Stale     bool                  `json:"stale"`
	SourceURL string                `json:"source_url"`
	Agents    []aihotAgentSummary   `json:"agents"`
}

type aihotAgentSummary struct {
	ID                   string            `json:"id"`
	Name                 string            `json:"name"`
	PageURL              string            `json:"page_url"`
	CheckedAt            string            `json:"checked_at,omitempty"`
	MonitorStatus        string            `json:"monitor_status,omitempty"`
	TotalCount           int               `json:"total_count"`
	PendingCount         int               `json:"pending_count"`
	Outage               *aihotOutageView  `json:"outage,omitempty"`
	LatestConfirmedAt    string            `json:"latest_confirmed_at,omitempty"`
	LatestConfirmedTitle string            `json:"latest_confirmed_title,omitempty"`
	Events               []aihotEventView  `json:"events"`
	Error                string            `json:"error,omitempty"`
}

type aihotOutageView struct {
	Author       string `json:"author,omitempty"`
	PublishedAt  string `json:"published_at,omitempty"`
	Text         string `json:"text,omitempty"`
	RecoveredAt  string `json:"recovered_at,omitempty"`
	ResetEventID string `json:"reset_event_id,omitempty"`
	URL          string `json:"url,omitempty"`
}

type aihotEventView struct {
	ID             string `json:"id"`
	Status         string `json:"status"`
	Label          string `json:"label"`
	Title          string `json:"title"`
	Scope          string `json:"scope,omitempty"`
	ScheduleLabel  string `json:"schedule_label,omitempty"`
	EstimateLabel  string `json:"estimate_label,omitempty"`
	EstimateReason string `json:"estimate_reason,omitempty"`
	ConfirmedAt    string `json:"confirmed_at,omitempty"`
	OccurredOn     string `json:"occurred_on,omitempty"`
	UpdatedAt      string `json:"updated_at,omitempty"`
	URL            string `json:"url,omitempty"`
	PostAuthor     string `json:"post_author,omitempty"`
	PostStage      string `json:"post_stage,omitempty"`
	PostText       string `json:"post_text,omitempty"`
	PostURL        string `json:"post_url,omitempty"`
	PostTime       string `json:"post_time,omitempty"`
}

// Upstream JSON structures (aligned with https://aihot.news/openapi-v1.json)
type aihotUpstreamSnapshot struct {
	CheckedAt string                `json:"checkedAt"`
	Count     int                   `json:"count"`
	Monitor   *aihotUpstreamMonitor `json:"monitor"`
	Outage    *aihotUpstreamOutage  `json:"outage"`
	Events    []aihotUpstreamEvent  `json:"events"`
}

type aihotUpstreamMonitor struct {
	Status string `json:"status"`
}

type aihotUpstreamOutage struct {
	Author       string  `json:"author"`
	PublishedAt  *string `json:"publishedAt"`
	Text         *string `json:"text"`
	OriginalText string  `json:"originalText"`
	RecoveredAt  *string `json:"recoveredAt"`
	ResetEventID *string `json:"resetEventId"`
	URL          string  `json:"url"`
}

type aihotUpstreamEvent struct {
	ID           string                     `json:"id"`
	Label        string                     `json:"label"`
	DisplayLabel string                     `json:"displayLabel"`
	Status       string                     `json:"status"`
	Title        string                     `json:"title"`
	Scope        string                     `json:"scope"`
	UpdatedAt    string                     `json:"updatedAt"`
	ConfirmedAt  *string                    `json:"confirmedAt"`
	OccurredOn   *string                    `json:"occurredOn"`
	URL          string                     `json:"url"`
	Presentation *aihotUpstreamPresentation `json:"presentation"`
	Schedule     *aihotUpstreamSchedule     `json:"schedule"`
	Estimate     *aihotUpstreamEstimate     `json:"estimate"`
	Posts        []aihotUpstreamPost        `json:"posts"`
}

type aihotUpstreamPresentation struct {
	Status     string  `json:"status"`
	ScopeLabel *string `json:"scopeLabel"`
	AudienceZh *string `json:"audienceZh"`
}

type aihotUpstreamSchedule struct {
	Label string `json:"label"`
}

type aihotUpstreamEstimate struct {
	Label  string `json:"label"`
	Reason string `json:"reason"`
}

type aihotUpstreamPost struct {
	Author       string  `json:"author"`
	PublishedAt  *string `json:"publishedAt"`
	Stage        string  `json:"stage"`
	Text         string  `json:"text"`
	OriginalText string  `json:"originalText"`
	FullText     *string `json:"fullText"`
	URL          string  `json:"url"`
}

type aihotAgentCacheEntry struct {
	etag       string
	summary    aihotAgentSummary
	hasData    bool
	retryAfter time.Time
}

type aihotCacheStore struct {
	mu           sync.Mutex
	entries      map[string]*aihotAgentCacheEntry
	lastFetched  time.Time
	computing    bool
	wait         chan struct{}
	ttl          time.Duration
	cooldown     time.Duration
	now          func() time.Time
}

func newAIHotCacheStore() *aihotCacheStore {
	return &aihotCacheStore{
		entries:  make(map[string]*aihotAgentCacheEntry, len(aihotAgentSpecs)),
		ttl:      aihotCacheTTL,
		cooldown: aihotManualCooldown,
		now:      time.Now,
	}
}

func (s *service) aihotStore() *aihotCacheStore {
	s.aihotCacheInit.Do(func() {
		if s.aihotCache == nil {
			s.aihotCache = newAIHotCacheStore()
		}
	})
	return s.aihotCache
}

func (s *service) aihotBaseURL() string {
	if base := strings.TrimRight(strings.TrimSpace(s.aihotBase), "/"); base != "" {
		return base
	}
	return defaultAIHotBase
}

func safeHTTPURL(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if strings.HasPrefix(trimmed, "https://") || strings.HasPrefix(trimmed, "http://") {
		return trimmed
	}
	return ""
}

func isPendingResetStatus(status string) bool {
	switch status {
	case "announced", "in_progress", "expired_unconfirmed":
		return true
	default:
		return false
	}
}

func parseAIHotRetryAfter(raw string, now time.Time) time.Time {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return time.Time{}
	}
	if secs, err := strconv.Atoi(raw); err == nil && secs > 0 {
		if secs > 3600 {
			secs = 3600
		}
		return now.Add(time.Duration(secs) * time.Second)
	}
	if ts, err := http.ParseTime(raw); err == nil && ts.After(now) {
		if ts.Sub(now) > time.Hour {
			return now.Add(time.Hour)
		}
		return ts
	}
	return time.Time{}
}

func parseAIHotTimestamp(raw string) time.Time {
	s := strings.TrimSpace(raw)
	if s == "" {
		return time.Time{}
	}
	for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02"} {
		if ts, err := time.Parse(layout, s); err == nil {
			return ts
		}
	}
	return time.Time{}
}

func convertAIHotSnapshot(spec aihotAgentSpec, snap aihotUpstreamSnapshot) aihotAgentSummary {
	summary := aihotAgentSummary{
		ID:         spec.ID,
		Name:       spec.Name,
		PageURL:    spec.PageURL,
		CheckedAt:  strings.TrimSpace(snap.CheckedAt),
		TotalCount: snap.Count,
		Events:     make([]aihotEventView, 0, min(len(snap.Events), aihotMaxEventsPerAgent)),
	}
	if summary.TotalCount == 0 {
		summary.TotalCount = len(snap.Events)
	}
	if snap.Monitor != nil {
		summary.MonitorStatus = strings.TrimSpace(snap.Monitor.Status)
	}
	if snap.Outage != nil {
		text := strings.TrimSpace(snap.Outage.OriginalText)
		if snap.Outage.Text != nil && strings.TrimSpace(*snap.Outage.Text) != "" {
			text = strings.TrimSpace(*snap.Outage.Text)
		}
		ov := &aihotOutageView{
			Author: strings.TrimSpace(snap.Outage.Author),
			Text:   text,
			URL:    safeHTTPURL(snap.Outage.URL),
		}
		if snap.Outage.PublishedAt != nil {
			ov.PublishedAt = strings.TrimSpace(*snap.Outage.PublishedAt)
		}
		if snap.Outage.RecoveredAt != nil {
			ov.RecoveredAt = strings.TrimSpace(*snap.Outage.RecoveredAt)
		}
		if snap.Outage.ResetEventID != nil {
			ov.ResetEventID = strings.TrimSpace(*snap.Outage.ResetEventID)
		}
		summary.Outage = ov
	}

	var pending []aihotEventView
	var others []aihotEventView
	var latestConfirmedTime time.Time
	for _, ev := range snap.Events {
		status := strings.TrimSpace(ev.Status)
		if ev.Presentation != nil && strings.TrimSpace(ev.Presentation.Status) != "" {
			status = strings.TrimSpace(ev.Presentation.Status)
		}
		label := strings.TrimSpace(ev.DisplayLabel)
		if label == "" {
			label = strings.TrimSpace(ev.Label)
		}
		scope := ""
		if ev.Presentation != nil {
			if ev.Presentation.ScopeLabel != nil && strings.TrimSpace(*ev.Presentation.ScopeLabel) != "" {
				scope = strings.TrimSpace(*ev.Presentation.ScopeLabel)
			} else if ev.Presentation.AudienceZh != nil && strings.TrimSpace(*ev.Presentation.AudienceZh) != "" {
				scope = strings.TrimSpace(*ev.Presentation.AudienceZh)
			}
		}
		if scope == "" {
			scope = strings.TrimSpace(ev.Scope)
		}

		item := aihotEventView{
			ID:        strings.TrimSpace(ev.ID),
			Status:    status,
			Label:     label,
			Title:     strings.TrimSpace(ev.Title),
			Scope:     scope,
			UpdatedAt: strings.TrimSpace(ev.UpdatedAt),
			URL:       safeHTTPURL(ev.URL),
		}
		if item.URL == "" {
			item.URL = spec.PageURL
		}
		if ev.ConfirmedAt != nil {
			item.ConfirmedAt = strings.TrimSpace(*ev.ConfirmedAt)
		}
		if ev.OccurredOn != nil {
			item.OccurredOn = strings.TrimSpace(*ev.OccurredOn)
		}
		if ev.Schedule != nil {
			item.ScheduleLabel = strings.TrimSpace(ev.Schedule.Label)
		}
		if ev.Estimate != nil {
			item.EstimateLabel = strings.TrimSpace(ev.Estimate.Label)
			item.EstimateReason = strings.TrimSpace(ev.Estimate.Reason)
		}
		if len(ev.Posts) > 0 {
			p := ev.Posts[0]
			item.PostAuthor = strings.TrimSpace(p.Author)
			item.PostStage = strings.TrimSpace(p.Stage)
			item.PostURL = safeHTTPURL(p.URL)
			if p.PublishedAt != nil {
				item.PostTime = strings.TrimSpace(*p.PublishedAt)
			}
			if p.FullText != nil && strings.TrimSpace(*p.FullText) != "" {
				item.PostText = strings.TrimSpace(*p.FullText)
			} else if strings.TrimSpace(p.Text) != "" {
				item.PostText = strings.TrimSpace(p.Text)
			} else {
				item.PostText = strings.TrimSpace(p.OriginalText)
			}
		}

		if status == "confirmed" || status == "likely_completed" {
			candidateRaw := item.UpdatedAt
			switch {
			case item.ConfirmedAt != "":
				candidateRaw = item.ConfirmedAt
			case item.OccurredOn != "":
				candidateRaw = item.OccurredOn
			}
			candidateTime := parseAIHotTimestamp(candidateRaw)
			if summary.LatestConfirmedAt == "" || (!candidateTime.IsZero() && (latestConfirmedTime.IsZero() || candidateTime.After(latestConfirmedTime))) {
				summary.LatestConfirmedAt = candidateRaw
				summary.LatestConfirmedTitle = item.Title
				latestConfirmedTime = candidateTime
			}
		}

		if isPendingResetStatus(status) {
			summary.PendingCount++
			pending = append(pending, item)
		} else {
			others = append(others, item)
		}
	}

	summary.Events = append(summary.Events, pending...)
	for _, ev := range others {
		if len(summary.Events) >= aihotMaxEventsPerAgent {
			break
		}
		summary.Events = append(summary.Events, ev)
	}
	return summary
}

type aihotFetchResult struct {
	spec       aihotAgentSpec
	etag       string
	summary    aihotAgentSummary
	notMod     bool
	retryAfter time.Time
	err        error
}

func (s *service) fetchOneAIHotAgent(ctx context.Context, spec aihotAgentSpec, etag string, now time.Time) aihotFetchResult {
	res := aihotFetchResult{spec: spec}
	reqCtx, cancel := context.WithTimeout(ctx, aihotRequestTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, joinUpstream(s.aihotBaseURL(), spec.APIPath), nil)
	if err != nil {
		res.err = err
		return res
	}
	// Rely on Go's default http.Transport compression (sends Accept-Encoding: gzip and transparently decodes).
	req.Header.Set("User-Agent", aihotUserAgent)
	req.Header.Set("Accept", "application/json")
	if etag != "" {
		req.Header.Set("If-None-Match", etag)
	}

	resp, err := s.sharedHTTPClient(false).Do(req)
	if err != nil {
		res.err = err
		return res
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotModified {
		res.notMod = true
		if nextETag := strings.TrimSpace(resp.Header.Get("ETag")); nextETag != "" {
			res.etag = nextETag
		} else {
			res.etag = etag
		}
		return res
	}
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusServiceUnavailable {
		res.retryAfter = parseAIHotRetryAfter(resp.Header.Get("Retry-After"), now)
		if res.retryAfter.IsZero() {
			res.retryAfter = now.Add(60 * time.Second)
		}
		res.err = fmt.Errorf("AIHOT 上游限流或繁忙 (%d)", resp.StatusCode)
		return res
	}
	if resp.StatusCode != http.StatusOK {
		res.err = fmt.Errorf("AIHOT 上游返回 HTTP %d", resp.StatusCode)
		return res
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, aihotMaxResponseBytes+1))
	if err != nil {
		res.err = err
		return res
	}
	if len(body) > aihotMaxResponseBytes {
		res.err = fmt.Errorf("AIHOT 响应超出体积上限")
		return res
	}

	var snap aihotUpstreamSnapshot
	if err := json.Unmarshal(body, &snap); err != nil {
		res.err = fmt.Errorf("AIHOT 数据解析失败: %w", err)
		return res
	}
	res.etag = strings.TrimSpace(resp.Header.Get("ETag"))
	res.summary = convertAIHotSnapshot(spec, snap)
	return res
}

func (c *aihotCacheStore) buildResponseLocked(stale bool) aihotResetsResponse {
	agents := make([]aihotAgentSummary, 0, len(aihotAgentSpecs))
	for _, spec := range aihotAgentSpecs {
		if entry, ok := c.entries[spec.ID]; ok && entry.hasData {
			cp := entry.summary
			cp.Events = append([]aihotEventView(nil), entry.summary.Events...)
			agents = append(agents, cp)
		} else {
			agents = append(agents, aihotAgentSummary{
				ID:      spec.ID,
				Name:    spec.Name,
				PageURL: spec.PageURL,
				Events:  []aihotEventView{},
				Error:   "暂无数据",
			})
		}
	}
	fetchedUnix := int64(0)
	if !c.lastFetched.IsZero() {
		fetchedUnix = c.lastFetched.Unix()
	}
	return aihotResetsResponse{
		FetchedAt: fetchedUnix,
		Stale:     stale,
		SourceURL: defaultAIHotBase,
		Agents:    agents,
	}
}

func (s *service) getAIHotResets(ctx context.Context, forceRefresh bool) (aihotResetsResponse, int, error) {
	store := s.aihotStore()
	for {
		store.mu.Lock()
		now := store.now()
		hasAny := false
		for _, spec := range aihotAgentSpecs {
			if e, ok := store.entries[spec.ID]; ok && e.hasData {
				hasAny = true
				break
			}
		}
		age := now.Sub(store.lastFetched)
		fresh := !store.lastFetched.IsZero() && hasAny && age < store.ttl
		inCooldown := !store.lastFetched.IsZero() && hasAny && age < store.cooldown
		if (fresh && !forceRefresh) || (forceRefresh && inCooldown) {
			resp := store.buildResponseLocked(false)
			store.mu.Unlock()
			return resp, http.StatusOK, nil
		}
		if store.computing {
			waitCh := store.wait
			store.mu.Unlock()
			select {
			case <-waitCh:
				continue
			case <-ctx.Done():
				return aihotResetsResponse{}, http.StatusGatewayTimeout, ctx.Err()
			}
		}
		store.computing = true
		store.wait = make(chan struct{})
		waitCh := store.wait

		etags := make(map[string]string, len(aihotAgentSpecs))
		skipBackoff := make(map[string]bool, len(aihotAgentSpecs))
		for _, spec := range aihotAgentSpecs {
			if e, ok := store.entries[spec.ID]; ok {
				if e.hasData {
					etags[spec.ID] = e.etag
				}
				if !e.retryAfter.IsZero() && now.Before(e.retryAfter) {
					skipBackoff[spec.ID] = true
				}
			}
		}
		store.mu.Unlock()

		results := make([]aihotFetchResult, len(aihotAgentSpecs))
		var wg sync.WaitGroup
		for i, spec := range aihotAgentSpecs {
			if skipBackoff[spec.ID] {
				results[i] = aihotFetchResult{
					spec: spec,
					err:  fmt.Errorf("上游冷却中，暂用缓存"),
				}
				continue
			}
			wg.Add(1)
			go func(idx int, sp aihotAgentSpec, tag string) {
				defer wg.Done()
				results[idx] = s.fetchOneAIHotAgent(ctx, sp, tag, now)
			}(i, spec, etags[spec.ID])
		}
		wg.Wait()

		store.mu.Lock()
		finishNow := store.now()
		anySuccess := false
		anyError := false
		hasAnyAfter := false
		for _, res := range results {
			entry, ok := store.entries[res.spec.ID]
			if !ok {
				entry = &aihotAgentCacheEntry{}
				store.entries[res.spec.ID] = entry
			}
			if res.err == nil {
				anySuccess = true
				entry.retryAfter = time.Time{}
				if res.notMod && entry.hasData {
					entry.etag = res.etag
					entry.summary.Error = ""
				} else {
					entry.etag = res.etag
					entry.summary = res.summary
					entry.hasData = true
				}
			} else {
				anyError = true
				if !res.retryAfter.IsZero() {
					entry.retryAfter = res.retryAfter
				}
				if entry.hasData {
					entry.summary.Error = res.err.Error()
				}
			}
			if entry.hasData {
				hasAnyAfter = true
			}
		}
		if anySuccess {
			store.lastFetched = finishNow
		}
		resp := store.buildResponseLocked(anyError)
		store.computing = false
		close(waitCh)
		store.mu.Unlock()

		if !hasAnyAfter {
			return aihotResetsResponse{}, http.StatusBadGateway, fmt.Errorf("AIHOT 额度重置监控暂时不可用，请稍后重试")
		}
		return resp, http.StatusOK, nil
	}
}

func (s *service) handleAIHotResets(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	force := r.URL.Query().Get("refresh") == "1" || strings.EqualFold(r.URL.Query().Get("refresh"), "true")
	resp, code, err := s.getAIHotResets(r.Context(), force)
	if err != nil {
		writeJSONError(w, code, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, resp)
}
