package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
)

func (s *service) messages(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var before int64
	if raw := r.URL.Query().Get("before"); raw != "" {
		value, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || value <= 0 {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		before = value
	}
	sourceFilter := strings.TrimSpace(r.URL.Query().Get("source"))
	if sourceFilter != "" && sourceFilter != "f50" && sourceFilter != "k40" {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	var rows *sql.Rows
	var err error
	switch {
	case before > 0 && sourceFilter != "":
		rows, err = s.db.QueryContext(r.Context(), `SELECT id,sender,body,received_at,status,is_read,is_picked_up,source,sim_slot
			FROM messages WHERE id < ? AND source = ? ORDER BY id DESC LIMIT ?`, before, sourceFilter, messagePageSize+1)
	case before > 0:
		rows, err = s.db.QueryContext(r.Context(), `SELECT id,sender,body,received_at,status,is_read,is_picked_up,source,sim_slot
			FROM messages WHERE id < ? ORDER BY id DESC LIMIT ?`, before, messagePageSize+1)
	case sourceFilter != "":
		rows, err = s.db.QueryContext(r.Context(), `SELECT id,sender,body,received_at,status,is_read,is_picked_up,source,sim_slot
			FROM messages WHERE source = ? ORDER BY id DESC LIMIT ?`, sourceFilter, messagePageSize+1)
	default:
		rows, err = s.db.QueryContext(r.Context(), `SELECT id,sender,body,received_at,status,is_read,is_picked_up,source,sim_slot
			FROM messages ORDER BY id DESC LIMIT ?`, messagePageSize+1)
	}
	if err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	defer rows.Close()
	list := make([]map[string]any, 0, messagePageSize)
	hasMore := false
	for rows.Next() {
		var id, ts int64
		var sender, body, status, source, simSlot string
		var isRead, isPickedUp int
		if rows.Scan(&id, &sender, &body, &ts, &status, &isRead, &isPickedUp, &source, &simSlot) != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		if len(list) >= messagePageSize {
			hasMore = true
			continue
		}
		if source == "" {
			source = "f50"
		}
		item := map[string]any{
			"id":          id,
			"sender":      sender,
			"body":        body,
			"received_at": ts,
			"status":      status,
			"read":        isRead != 0,
			"picked_up":   isPickedUp != 0,
			"source":      source,
		}
		if simSlot != "" {
			item["sim_slot"] = simSlot
		}
		list = append(list, item)
	}
	if rows.Err() != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	resp := map[string]any{
		"messages": list,
		"has_more": hasMore,
		"bark":     s.bark != "",
	}
	if len(s.linePhones) > 0 {
		resp["lines"] = s.linePhones
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *service) markRead(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		IDs []int64 `json:"ids"`
	}
	if json.NewDecoder(r.Body).Decode(&input) != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	seen := make(map[int64]struct{}, len(input.IDs))
	ids := make([]int64, 0, len(input.IDs))
	for _, id := range input.IDs {
		if id <= 0 {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if len(ids) > messageReadChunkSize {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	for start := 0; start < len(ids); start += messageReadChunkSize {
		end := min(start+messageReadChunkSize, len(ids))
		query := "UPDATE messages SET is_read=1 WHERE id IN (?" + strings.Repeat(",?", end-start-1) + ")"
		args := make([]any, 0, end-start)
		for _, id := range ids[start:end] {
			args = append(args, id)
		}
		if _, err := s.db.ExecContext(r.Context(), query, args...); err != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	}
	w.WriteHeader(http.StatusNoContent)
}

func isCallReminderBody(body string) bool {
	return strings.Contains(body, "来电提醒") || strings.Contains(body, "通话类型") || strings.Contains(body, "通话时间")
}
