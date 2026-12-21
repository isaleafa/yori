package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"
)

const (
	feedMaxBodyBytes = 131072
	feedPageDefault  = 50
	feedPageMax      = 200
)

var validFeedChannels = map[string]bool{
	"paper":    true,
	"brief":    true,
	"schedule": true,
	"ops":      true,
	"duty":     true,
	"mail":     true,
	"general":  true,
}

var validFeedLevels = map[string]bool{
	"info":    true,
	"success": true,
	"warn":    true,
	"alert":   true,
	"error":   true,
}

func normalizeFeedChannel(raw string) string {
	c := strings.ToLower(strings.TrimSpace(raw))
	if validFeedChannels[c] {
		return c
	}
	return "general"
}

func normalizeFeedLevel(raw string) string {
	l := strings.ToLower(strings.TrimSpace(raw))
	if validFeedLevels[l] {
		return l
	}
	return "info"
}

func escapeLike(raw string) string {
	raw = strings.ReplaceAll(raw, `\`, `\\`)
	raw = strings.ReplaceAll(raw, "%", `\%`)
	return strings.ReplaceAll(raw, "_", `\_`)
}

func feedChannelLabel(ch string) string {
	switch ch {
	case "paper":
		return "论文"
	case "brief":
		return "资讯"
	case "schedule":
		return "日程"
	case "ops":
		return "运维"
	case "duty":
		return "值班"
	case "mail":
		return "邮件"
	default:
		return "播报"
	}
}

func (s *service) validDeviceOrAdmin(r *http.Request) bool {
	if s.isAdmin(r) {
		return true
	}
	auth := strings.TrimSpace(r.Header.Get("Authorization"))
	if !strings.HasPrefix(auth, "Bearer ") {
		return false
	}
	token := strings.TrimSpace(strings.TrimPrefix(auth, "Bearer "))
	if s.device == "" || token == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(token), []byte(s.device)) == 1
}

func (s *service) handleFeedPush(w http.ResponseWriter, r *http.Request) {
	if !s.validDeviceOrAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		Channel   string `json:"channel"`
		Level     string `json:"level"`
		Title     string `json:"title"`
		BodyMD    string `json:"body_md"`
		Source    string `json:"source"`
		DedupeKey string `json:"dedupe_key"`
		CreatedAt int64  `json:"created_at"`
		Notify    string `json:"notify"`
	}
	if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	title := strings.TrimSpace(input.Title)
	bodyMD := strings.TrimSpace(input.BodyMD)
	if title == "" || len([]rune(title)) > 200 || len(bodyMD) > feedMaxBodyBytes {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "标题不能为空且正文不可超过 128KB"})
		return
	}
	channel := normalizeFeedChannel(input.Channel)
	level := normalizeFeedLevel(input.Level)
	source := strings.TrimSpace(input.Source)
	if runes := []rune(source); len(runes) > 64 {
		source = string(runes[:64])
	}
	dedupeKey := strings.TrimSpace(input.DedupeKey)
	if len(dedupeKey) > 160 {
		sum := sha256.Sum256([]byte(dedupeKey))
		dedupeKey = "sha256:" + hex.EncodeToString(sum[:])
	}
	createdAt := input.CreatedAt
	if createdAt <= 0 {
		createdAt = time.Now().Unix()
	}

	var id int64
	var duplicate bool
	var err error
	if dedupeKey != "" {
		err = s.db.QueryRowContext(r.Context(),
			`INSERT INTO feed_items(channel,level,title,body_md,source,dedupe_key,created_at)
			 VALUES(?,?,?,?,?,?,?)
			 ON CONFLICT(dedupe_key) DO NOTHING RETURNING id`,
			channel, level, title, bodyMD, source, dedupeKey, createdAt,
		).Scan(&id)
		if errors.Is(err, sql.ErrNoRows) {
			duplicate = true
			err = s.db.QueryRowContext(r.Context(), `SELECT id FROM feed_items WHERE dedupe_key = ?`, dedupeKey).Scan(&id)
		}
	} else {
		err = s.db.QueryRowContext(r.Context(),
			`INSERT INTO feed_items(channel,level,title,body_md,source,created_at)
			 VALUES(?,?,?,?,?,?) RETURNING id`,
			channel, level, title, bodyMD, source, createdAt,
		).Scan(&id)
	}
	if err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}

	if !duplicate {
		s.invalidateFeedCounts()
		s.broadcastFeed()
		s.notifyFeedBark(channel, level, title, bodyMD, strings.ToLower(strings.TrimSpace(input.Notify)))
	}

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"ok":        true,
		"id":        id,
		"duplicate": duplicate,
	})
}

func (s *service) notifyFeedBark(channel, level, title, bodyMD, notifyMode string) {
	if s.bark == "" || notifyMode == "silent" {
		return
	}
	isUrgent := level == "alert" || level == "error"
	shouldPush := isUrgent || notifyMode == "always" || level == "warn" || channel == "duty"
	if !shouldPush {
		return
	}
	fields := map[string]string{
		"group": "Feed",
		"url":   "smsstation://feed",
	}
	prefix := "📰 " + feedChannelLabel(channel)
	if isUrgent {
		prefix = "🚨 " + feedChannelLabel(channel) + "告警"
		fields["level"] = "timeSensitive"
		fields["sound"] = "bell"
	} else if level == "warn" {
		prefix = "⚠️ " + feedChannelLabel(channel)
	}
	if validBarkKey(s.barkKey) {
		fields["title"] = prefix + " · " + title
		clean := strings.TrimSpace(strings.ReplaceAll(bodyMD, "\n", " "))
		runes := []rune(clean)
		if len(runes) > 90 {
			clean = string(runes[:90]) + "…"
		}
		if clean == "" {
			clean = title
		}
		fields["body"] = clean
	} else {
		fields["title"] = prefix
		fields["body"] = "收到一条新播报，请打开 Yori 查看"
	}

	s.enqueueBark(fields)
}

func (s *service) invalidateFeedCounts() {
	s.feedCountMu.Lock()
	s.feedCountValid = false
	s.feedCountMu.Unlock()
}

func (s *service) feedCountsForRequest(ctx context.Context, useCache bool) (map[string]int, error) {
	if useCache {
		s.feedCountMu.Lock()
		if s.feedCountValid {
			counts := make(map[string]int, len(s.feedCounts))
			for key, value := range s.feedCounts {
				counts[key] = value
			}
			s.feedCountMu.Unlock()
			return counts, nil
		}
		s.feedCountMu.Unlock()
	}

	var allC, alertC, paperC, briefC, scheduleC, opsC, dutyC, mailC, genC, starC, unreadC int
	if err := s.db.QueryRowContext(ctx, `SELECT
		COUNT(*),
		COALESCE(SUM(CASE WHEN level IN ('alert','error','warn') THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='paper' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='brief' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='schedule' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='ops' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='duty' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='mail' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN channel='general' THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN is_starred=1 THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN is_read=0 THEN 1 ELSE 0 END),0)
		FROM feed_items`).Scan(&allC, &alertC, &paperC, &briefC, &scheduleC, &opsC, &dutyC, &mailC, &genC, &starC, &unreadC); err != nil {
		return nil, err
	}
	counts := map[string]int{
		"all": allC, "alert": alertC, "paper": paperC, "brief": briefC,
		"schedule": scheduleC, "ops": opsC, "duty": dutyC, "mail": mailC, "general": genC,
		"starred": starC, "unread": unreadC,
	}
	s.feedCountMu.Lock()
	s.feedCounts = make(map[string]int, len(counts))
	for key, value := range counts {
		s.feedCounts[key] = value
	}
	s.feedCountValid = true
	s.feedCountMu.Unlock()
	return counts, nil
}

func (s *service) handleFeedList(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	q := r.URL.Query()
	channel := strings.ToLower(strings.TrimSpace(q.Get("channel")))
	starredOnly := q.Get("starred") == "1"
	unreadOnly := q.Get("unread") == "1"
	search := strings.TrimSpace(q.Get("q"))
	limit := feedPageDefault
	if raw := strings.TrimSpace(q.Get("limit")); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && n >= 1 && n <= feedPageMax {
			limit = n
		}
	}
	var before int64
	if raw := strings.TrimSpace(q.Get("before")); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n <= 0 {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		before = n
	}

	conds := []string{"1=1"}
	args := []any{}
	switch channel {
	case "", "all":
	case "alert":
		conds = append(conds, "level IN ('alert','error','warn')")
	default:
		if validFeedChannels[channel] {
			conds = append(conds, "channel = ?")
			args = append(args, channel)
		}
	}
	if starredOnly {
		conds = append(conds, "is_starred = 1")
	}
	if unreadOnly {
		conds = append(conds, "is_read = 0")
	}
	if search != "" {
		like := "%" + escapeLike(search) + "%"
		conds = append(conds, "(title LIKE ? ESCAPE '\\' OR body_md LIKE ? ESCAPE '\\' OR source LIKE ? ESCAPE '\\')")
		args = append(args, like, like, like)
	}
	if before > 0 {
		conds = append(conds, "id < ?")
		args = append(args, before)
	}
	args = append(args, limit+1)

	query := fmt.Sprintf(
		`SELECT id,channel,level,title,body_md,source,COALESCE(dedupe_key,''),created_at,is_read,is_starred
		 FROM feed_items WHERE %s ORDER BY id DESC LIMIT ?`,
		strings.Join(conds, " AND "),
	)
	rows, err := s.db.QueryContext(r.Context(), query, args...)
	if err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	defer rows.Close()

	items := make([]map[string]any, 0, limit)
	hasMore := false
	for rows.Next() {
		var id, createdAt int64
		var ch, lvl, title, bodyMD, src, dkey string
		var isRead, isStarred int
		if err := rows.Scan(&id, &ch, &lvl, &title, &bodyMD, &src, &dkey, &createdAt, &isRead, &isStarred); err != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		if len(items) >= limit {
			hasMore = true
			continue
		}
		items = append(items, map[string]any{
			"id":         id,
			"channel":    ch,
			"level":      lvl,
			"title":      title,
			"body_md":    bodyMD,
			"source":     src,
			"dedupe_key": dkey,
			"created_at": createdAt,
			"read":       isRead != 0,
			"starred":    isStarred != 0,
		})
	}
	if rows.Err() != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}

	counts, err := s.feedCountsForRequest(r.Context(), before > 0)
	if err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"items":        items,
		"has_more":     hasMore,
		"unread_total": counts["unread"],
		"counts":       counts,
	})
}

func (s *service) handleFeedRead(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		IDs     []int64 `json:"ids"`
		All     bool    `json:"all"`
		Channel string  `json:"channel"`
	}
	if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	if input.All {
		ch := strings.ToLower(strings.TrimSpace(input.Channel))
		var err error
		switch ch {
		case "", "all":
			_, err = s.db.ExecContext(r.Context(), `UPDATE feed_items SET is_read = 1 WHERE is_read = 0`)
		case "alert":
			_, err = s.db.ExecContext(r.Context(), `UPDATE feed_items SET is_read = 1 WHERE is_read = 0 AND level IN ('alert','error','warn')`)
		case "starred":
			_, err = s.db.ExecContext(r.Context(), `UPDATE feed_items SET is_read = 1 WHERE is_read = 0 AND is_starred = 1`)
		default:
			if !validFeedChannels[ch] {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			_, err = s.db.ExecContext(r.Context(), `UPDATE feed_items SET is_read = 1 WHERE is_read = 0 AND channel = ?`, ch)
		}
		if err != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		s.invalidateFeedCounts()
		s.broadcastFeed()
		w.WriteHeader(http.StatusNoContent)
		return
	}
	ids := make([]int64, 0, len(input.IDs))
	seen := map[int64]bool{}
	for _, id := range input.IDs {
		if id > 0 && !seen[id] {
			seen[id] = true
			ids = append(ids, id)
		}
	}
	if len(ids) == 0 || len(ids) > messageReadChunkSize {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	query := "UPDATE feed_items SET is_read = 1 WHERE id IN (?" + strings.Repeat(",?", len(ids)-1) + ")"
	args := make([]any, 0, len(ids))
	for _, id := range ids {
		args = append(args, id)
	}
	if _, err := s.db.ExecContext(r.Context(), query, args...); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	s.invalidateFeedCounts()
	s.broadcastFeed()
	w.WriteHeader(http.StatusNoContent)
}

func (s *service) handleFeedStar(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		ID      int64 `json:"id"`
		Starred bool  `json:"starred"`
	}
	if err := json.NewDecoder(r.Body).Decode(&input); err != nil || input.ID <= 0 {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	val := 0
	if input.Starred {
		val = 1
	}
	if _, err := s.db.ExecContext(r.Context(), `UPDATE feed_items SET is_starred = ? WHERE id = ?`, val, input.ID); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	s.invalidateFeedCounts()
	s.broadcastFeed()
	w.WriteHeader(http.StatusNoContent)
}

func (s *service) handleFeedDelete(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		IDs []int64 `json:"ids"`
	}
	if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	ids := make([]int64, 0, len(input.IDs))
	seen := map[int64]bool{}
	for _, id := range input.IDs {
		if id > 0 && !seen[id] {
			seen[id] = true
			ids = append(ids, id)
		}
	}
	if len(ids) == 0 || len(ids) > messageReadChunkSize {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	query := "DELETE FROM feed_items WHERE id IN (?" + strings.Repeat(",?", len(ids)-1) + ")"
	args := make([]any, 0, len(ids))
	for _, id := range ids {
		args = append(args, id)
	}
	if _, err := s.db.ExecContext(r.Context(), query, args...); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	s.invalidateFeedCounts()
	s.broadcastFeed()
	w.WriteHeader(http.StatusNoContent)
}
