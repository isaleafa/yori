package main

import (
	"encoding/json"
	"net/http"
	"os"
	"strings"
)

// ToolMeta describes a registered tool panel shown in Web & iOS clients.
type ToolMeta struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
	Category    string `json:"category"`
	Enabled     bool   `json:"enabled"`
}

// ToolModule is the extension point for adding new DIY tools to Yori.
// To add a new tool:
//  1. Create a Go file implementing ToolModule and call registerTool(...) in init().
//  2. Register a matching frontend component in web/src/tools/registry.ts.
type ToolModule interface {
	Meta(s *service) ToolMeta
	RegisterRoutes(mux *http.ServeMux, s *service)
}

// LineConfig describes a SIM line shown in SMS, Usage, and K40 panels.
type LineConfig struct {
	Tail        string `json:"tail"`
	Label       string `json:"label"`
	Carrier     string `json:"carrier"`
	Slot        int    `json:"slot"`
	QueryNumber string `json:"query_number,omitempty"`
	DataCmd     string `json:"data_cmd,omitempty"`
	BillCmd     string `json:"bill_cmd,omitempty"`
	Phone       string `json:"phone,omitempty"`
}

var registeredTools []ToolModule

func registerTool(m ToolModule) {
	registeredTools = append(registeredTools, m)
}

func (s *service) registerToolRoutes(mux *http.ServeMux) {
	for _, m := range registeredTools {
		m.RegisterRoutes(mux, s)
	}
}

func (s *service) toolManifest() []ToolMeta {
	out := make([]ToolMeta, 0, len(registeredTools))
	for _, m := range registeredTools {
		meta := m.Meta(s)
		if meta.Enabled {
			out = append(out, meta)
		}
	}
	return out
}

func defaultLines() []LineConfig {
	return []LineConfig{
		{
			Tail:        "1001",
			Label:       "尾号 1001",
			Carrier:     "中国移动",
			Slot:        1,
			QueryNumber: "10086",
			DataCmd:     "CXLL",
			BillCmd:     "YE",
		},
		{
			Tail:        "2002",
			Label:       "尾号 2002",
			Carrier:     "中国电信",
			Slot:        2,
			QueryNumber: "10001",
			DataCmd:     "108",
			BillCmd:     "102",
		},
	}
}

func loadLineConfigs(path string) []LineConfig {
	data, err := os.ReadFile(path)
	if err != nil {
		return defaultLines()
	}
	var structured []LineConfig
	if err := json.Unmarshal(data, &structured); err == nil && len(structured) > 0 {
		return structured
	}
	// Legacy map format: {"1001": "138xxxx1001", "2002": "189xxxx2002"}
	var legacy map[string]string
	if err := json.Unmarshal(data, &legacy); err == nil && len(legacy) > 0 {
		lines := defaultLines()
		for i := range lines {
			if phone, ok := legacy[lines[i].Tail]; ok {
				lines[i].Phone = strings.TrimSpace(phone)
			}
		}
		return lines
	}
	return defaultLines()
}

func (s *service) handleConfig(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	siteName := strings.TrimSpace(os.Getenv("YORI_SITE_NAME"))
	if siteName == "" {
		siteName = "Yori"
	}
	lines := s.lineConfigs
	if len(lines) == 0 {
		lines = defaultLines()
	}
	publicLines := make([]LineConfig, 0, len(lines))
	for _, l := range lines {
		l.Phone = "" // Never expose full phone number to browser
		publicLines = append(publicLines, l)
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"site_name": siteName,
		"demo":      s.demoMode,
		"lines":     publicLines,
		"tools":     s.toolManifest(),
	})
}

// Built-in core tools registered via ToolModule.
type builtinTool struct {
	id          string
	name        string
	description string
	category    string
	enabledFn   func(s *service) bool
}

func (b builtinTool) Meta(s *service) ToolMeta {
	enabled := true
	if b.enabledFn != nil {
		enabled = b.enabledFn(s)
	}
	return ToolMeta{
		ID:          b.id,
		Name:        b.name,
		Description: b.description,
		Category:    b.category,
		Enabled:     enabled,
	}
}

func (b builtinTool) RegisterRoutes(*http.ServeMux, *service) {}

func init() {
	registerTool(builtinTool{
		id:          "overview",
		name:        "总览",
		description: "AdGuard DNS 防护、主机资源与关键服务状态",
		category:    "system",
	})
	registerTool(builtinTool{
		id:          "resets",
		name:        "重置监控",
		description: "AI Agent 额度重置窗口与公开故障追踪",
		category:    "system",
	})
	registerTool(builtinTool{
		id:          "k40",
		name:        "备用机远控",
		description: "备用机电量、SmsForwarder 能力、WOL 与定时查话费",
		category:    "device",
	})
	registerTool(builtinTool{
		id:          "cleaner",
		name:        "一键洗图",
		description: "纯浏览器本地移除图片 EXIF/元数据",
		category:    "utility",
	})
}
