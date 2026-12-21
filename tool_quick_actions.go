package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"time"
)

// QuickAction defines a user-configured DIY button or webhook action.
// Edit config/quick_actions.json (or set YORI_QUICK_ACTIONS_PATH) to customize.
type QuickAction struct {
	ID          string            `json:"id"`
	Title       string            `json:"title"`
	Description string            `json:"description"`
	Method      string            `json:"method,omitempty"`
	URL         string            `json:"url,omitempty"`
	Headers     map[string]string `json:"headers,omitempty"`
	Body        string            `json:"body,omitempty"`
	Category    string            `json:"category,omitempty"`
}

type quickActionsTool struct{}

func init() {
	registerTool(quickActionsTool{})
}

func (quickActionsTool) Meta(s *service) ToolMeta {
	return ToolMeta{
		ID:          "quick_actions",
		Name:        "快捷动作 (DIY)",
		Description: "自定义 Webhook / 脚本按钮示例（可照此 3 步扩展任意工具）",
		Category:    "custom",
		Enabled:     true,
	}
}

func (quickActionsTool) RegisterRoutes(mux *http.ServeMux, s *service) {
	mux.HandleFunc("GET /api/tools/quick-actions", s.handleQuickActionsList)
	mux.HandleFunc("POST /api/tools/quick-actions/run", s.handleQuickActionsRun)
}

func defaultQuickActions() []QuickAction {
	return []QuickAction{
		{
			ID:          "nas-backup",
			Title:       "触发 NAS 增量备份",
			Description: "调用本地备份 Webhook，将照片与数据库同步至冷备盘",
			Category:    "运维",
			Method:      http.MethodPost,
		},
		{
			ID:          "home-lights-off",
			Title:       "关闭书房灯光",
			Description: "通过 Home Assistant Webhook 一键关闭书房主灯与氛围灯",
			Category:    "智能家居",
			Method:      http.MethodPost,
		},
		{
			ID:          "daily-digest",
			Title:       "立即生成今日播报",
			Description: "手动触发信息聚合脚本，推送最新 AI 与论文摘要到播报栏",
			Category:    "自动化",
			Method:      http.MethodPost,
		},
		{
			ID:          "docker-prune",
			Title:       "清理无用镜像缓存",
			Description: "回收悬空 Docker 镜像与构建缓存，释放磁盘空间",
			Category:    "运维",
			Method:      http.MethodPost,
		},
	}
}

func loadQuickActions() []QuickAction {
	path := strings.TrimSpace(os.Getenv("YORI_QUICK_ACTIONS_PATH"))
	if path == "" {
		path = "config/quick_actions.json"
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return defaultQuickActions()
	}
	var actions []QuickAction
	if err := json.Unmarshal(data, &actions); err != nil || len(actions) == 0 {
		return defaultQuickActions()
	}
	return actions
}

func (s *service) handleQuickActionsList(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	actions := loadQuickActions()
	public := make([]map[string]any, 0, len(actions))
	for _, a := range actions {
		public = append(public, map[string]any{
			"id":          a.ID,
			"title":       a.Title,
			"description": a.Description,
			"category":    a.Category,
			"configured":  strings.TrimSpace(a.URL) != "" || s.demoMode,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"demo":    s.demoMode,
		"actions": public,
	})
}

func (s *service) handleQuickActionsRun(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		ID string `json:"id"`
	}
	if json.NewDecoder(r.Body).Decode(&input) != nil || strings.TrimSpace(input.ID) == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "请指定要执行的动作 ID"})
		return
	}
	actions := loadQuickActions()
	var target *QuickAction
	for i := range actions {
		if actions[i].ID == input.ID {
			target = &actions[i]
			break
		}
	}
	if target == nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "未找到对应的快捷动作"})
		return
	}
	if s.demoMode || strings.TrimSpace(target.URL) == "" {
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":      true,
			"id":      target.ID,
			"message": "演示模式：已模拟触发「" + target.Title + "」（在 config/quick_actions.json 填入真实 Webhook URL 即可生效）",
			"ran_at":  time.Now().Unix(),
		})
		return
	}
	method := strings.ToUpper(strings.TrimSpace(target.Method))
	if method == "" {
		method = http.MethodPost
	}
	req, err := http.NewRequestWithContext(r.Context(), method, target.URL, bytes.NewBufferString(target.Body))
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Webhook URL 格式无效"})
		return
	}
	for k, v := range target.Headers {
		req.Header.Set(k, v)
	}
	resp, err := s.sharedHTTPClient(false).Do(req)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": "调用 Webhook 失败：" + err.Error()})
		return
	}
	defer resp.Body.Close()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      resp.StatusCode >= 200 && resp.StatusCode < 300,
		"id":      target.ID,
		"status":  resp.StatusCode,
		"message": "已触发「" + target.Title + "」，HTTP " + http.StatusText(resp.StatusCode),
		"ran_at":  time.Now().Unix(),
	})
}
