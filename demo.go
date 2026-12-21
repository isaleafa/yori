package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// runDemoServer launches a zero-config, completely sanitized local HTTP server
// with realistic sample data for instant evaluation and clean screenshots.
func runDemoServer(ctx context.Context) {
	tmpDir, err := os.MkdirTemp("", "yori-demo-*")
	if err != nil {
		log.Fatal(err)
	}
	defer os.RemoveAll(tmpDir)

	db, err := openDB(filepath.Join(tmpDir, "demo.db"))
	if err != nil {
		log.Fatal(err)
	}
	defer db.Close()

	now := time.Now().Unix()
	seedDemoData(db, now)

	hostSnapPath := filepath.Join(tmpDir, "host_status.json")
	writeDemoHostSnapshot(hostSnapPath, now)

	adguardMock := newDemoAdGuardServer()
	defer adguardMock.Close()

	pboxMock := newDemoPboxServer(now)
	defer pboxMock.Close()

	k40Mock := newDemoK40Server()
	defer k40Mock.Close()

	aihotMock := newDemoAIHotServer(now)
	defer aihotMock.Close()

	port := strings.TrimSpace(os.Getenv("PORT"))
	if port == "" {
		port = "8080"
	}
	addr := port
	if !strings.Contains(addr, ":") {
		addr = "127.0.0.1:" + port
	}

	app := &service{
		db:             db,
		admin:          "demo-admin-password",
		device:         "demo-device-token",
		bark:           "demo-bark-key",
		barkKey:        "0123456789abcdef",
		frpToken:       "demo-frp-token-123456",
		k40Sign:        "demo-k40-sign-123456",
		k40Base:        k40Mock.URL,
		pboxBase:       pboxMock.URL,
		pboxToken:      "demo-pbox-token-123456",
		adguardBase:    adguardMock.URL,
		hostStatusPath: hostSnapPath,
		aihotBase:      aihotMock.URL,
		publicOrigin:   "http://" + addr,
		lineConfigs:    defaultLines(),
		demoMode:       true,
	}

	baseHandler := app.routes()
	demoHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/logout" {
			r.Header.Set("Authorization", "Bearer "+app.admin)
		}
		baseHandler.ServeHTTP(w, r)
	})

	server := http.Server{
		Addr:              addr,
		Handler:           demoHandler,
		ReadTimeout:       10 * time.Second,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      45 * time.Second,
		IdleTimeout:       60 * time.Second,
	}
	log.Printf("Yori DEMO_MODE listening on http://%s (auto-signed-in with sanitized sample data)", addr)
	errCh := make(chan error, 1)
	go func() { errCh <- server.ListenAndServe() }()

	select {
	case err := <-errCh:
		if err != nil && err != http.ErrServerClosed {
			log.Fatal(err)
		}
	case <-ctx.Done():
		app.closeEventHubs()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		_ = server.Shutdown(shutdownCtx)
		cancel()
	}
}

func seedDemoData(db *sql.DB, now int64) {
	msgs := []struct {
		sender   string
		body     string
		ts       int64
		status   string
		read     int
		pickedUp int
		source   string
		slot     string
	}{
		{"1069000188", "【菜鸟驿站】您的圆通包裹已到达阳光花园3栋菜鸟驿站，请凭取件码 28-4-1096 及时领取，营业时间 09:00-21:00。", now - 180, "sent", 0, 0, "k40", "1001"},
		{"1069000233", "【GitHub】验证码：492817，用于登录您的个人账号。5 分钟内有效，请勿向他人泄露。", now - 540, "sent", 0, 0, "k40", "1001"},
		{"1069000511", "【顺丰速运】您的快件已放入东门丰巢快递柜，请凭取件码 846219 取件，24 小时内免费存放。", now - 1900, "sent", 1, 0, "k40", "2002"},
		{"95555", "【招商银行】您尾号 8842 的储蓄卡于今日 09:15 快捷支付人民币 38.50 元（星巴克咖啡），当前活期余额 12,480.60 元。", now - 4200, "sent", 1, 0, "k40", "1001"},
		{"1069000602", "【Cloudflare】您的登录验证码为 731054，如非本人操作请立即修改密码。", now - 7600, "sent", 1, 0, "k40", "2002"},
		{"021-60008899", "通话类型：来电提醒\n通话时间：今日 08:42\n对方未留言，已自动通过加密 Bark 推送至 iPhone。", now - 11000, "sent", 1, 0, "k40", "2002"},
		{"1069000777", "【顺丰同城】您的文件已由骑手签收送达，感谢使用顺丰同城急送服务。", now - 19200, "sent", 1, 0, "k40", "1001"},
		{"10086", "尊敬的客户，截至今日 08:30，您本月国内通用流量总量 80.00GB，已用 26.40GB，剩余流量 53.60GB。当前账户余额为 64.20元，本月已产生话费 39.00元。", now - 14400, "sent", 1, 0, "k40", "1001"},
		{"10001", "尊敬的客户，截至今日 08:30，您当前账户余额是 42.80元。套餐内免费量：国内上网共35.00GB，已用8.25GB；定向流量共30GB，已用4.10GB。", now - 14200, "sent", 1, 0, "k40", "2002"},
	}
	for i := len(msgs) - 1; i >= 0; i-- {
		m := msgs[i]
		fp := sha256.Sum256([]byte(fmt.Sprintf("demo:%d:%s:%s", i, m.sender, m.body)))
		if _, err := db.Exec(
			`INSERT INTO messages (fingerprint, sender, body, received_at, status, is_read, is_picked_up, source, sim_slot) VALUES (?,?,?,?,?,?,?,?,?)`,
			fp[:], m.sender, m.body, m.ts, m.status, m.read, m.pickedUp, m.source, m.slot,
		); err != nil {
			log.Printf("demo seed message error: %v", err)
		}
	}

	feeds := []struct {
		channel string
		level   string
		source  string
		title   string
		body    string
		ts      int64
		read    int
		starred int
	}{
		{
			channel: "brief",
			level:   "info",
			source:  "AI Daily Digest",
			title:   "AI 工程早报 · 本地部署与 Agent 工作流进展（3 条精选）",
			body: "今日 AI 工程精选\n\n" +
				"1. **边缘推理 · [单二进制本地 Agent 网关成为个人部署新趋势](https://example.com/edge-gateway)**（Hacker News）\n" +
				"   越来越多开发者采用 Go + SQLite + Embedded WebUI 替代重型微服务，内存占用控制在 30MB 以内，单台闲置 Mini PC 即可全天候稳定运行。\n" +
				"   > **可带走：** 把高频日常工具收拢进一个自托管入口，比装十几个独立 App 更容易长期维护。\n" +
				"   原文：[查看讨论](https://example.com/edge-gateway)\n\n" +
				"2. **端侧安全 · [Bark 端到端 AES 加密推送最佳实践](https://example.com/bark-e2ee)**（Self-Hosted Weekly）\n" +
				"   在自建短信与告警推送链路中，使用 AES-128-CBC 加密敏感字段（验证码、取件码）可确保 APNs 通道与中转服务器全程不可见明文。\n" +
				"   > **可带走：** 只要配置 16 位密钥，通知体验几乎无损，安全性却提升一个量级。\n\n" +
				"3. **效率工具 · [用 SideStore 私有源分发个人 SwiftUI App](https://example.com/sidestore-source)**（iOS Indie）\n" +
				"   无需每年 99 美元开发者账号，配合标准 `source.json` 即可在 iPhone 上像 App Store 一样接收自己的版本更新与更新日志。\n",
			ts:      now - 900,
			read:    0,
			starred: 1,
		},
		{
			channel: "ops",
			level:   "info",
			source:  "homelab-monitor",
			title:   "家庭实验室健康快照 · 全部核心服务正常",
			body: "统计窗口：过去 24 小时\n" +
				"网关状态：TLS 证书剩余 89 天 · 0 次 5xx\n\n" +
				"- 错误：0 条\n" +
				"- 告警：1 条\n" +
				"- 5xx：0 条\n\n" +
				"### 需关注服务\n" +
				"- **yori-frps-1**（1 条告警）：04:12 备用机 Wi-Fi 切换触发一次 3 秒重连，已自动恢复\n\n" +
				"### 无日志 / 静默服务\n" +
				"yori-inbox-1 · yori-adguardhome-1 · pbox-app-1 · grafana · new-api\n",
			ts:      now - 3600,
			read:    0,
			starred: 0,
		},
		{
			channel: "paper",
			level:   "info",
			source:  "arXiv Tracker",
			title:   "每日论文精选 · 高效长上下文与多模态检索（2 篇）",
			body: "候选 42 篇 · 精选 2 篇\n\n" +
				"今日重点关注长上下文稀疏注意力与本地端侧量化推理。\n\n" +
				"1. **Adaptive Block-Sparse Attention for Edge LLMs** · 2026-12-20 · [arXiv](https://arxiv.org/abs/2612.00001)\n" +
				"   作者：A. Researcher, B. Engineer\n" +
				"   - **核心价值**：在 32K 上下文下将 KV Cache 显存占用降低 58%，单卡 24GB 即可流畅并发。\n" +
				"   - **可复现性**：提供纯 PyTorch / Triton 实现，支持直接接入 vLLM。\n\n" +
				"2. **Unified Multimodal Personal Knowledge Indexing** · 2026-12-19 · [arXiv](https://arxiv.org/abs/2612.00002)\n" +
				"   作者：C. Lin, D. Zhang\n" +
				"   - **核心价值**：将截图、聊天记录、邮件和网页摘录统一向量索引，个人设备本地检索 P95 延迟低于 40ms。\n",
			ts:      now - 10800,
			read:    1,
			starred: 1,
		},
		{
			channel: "mail",
			level:   "info",
			source:  "Mail Digest",
			title:   "今日邮件摘要 · 2 封需处理 / 3 封可略过",
			body: "收件时段：昨日 20:00 — 今日 09:00\n\n" +
				"### 需要处理\n" +
				"- **域名续费确认（example.com）** · `me@example.com`\n" +
				"  域名将在 30 天后到期，自动续费已开启，请确认绑定卡余额充足。\n" +
				"  - **要做**：登录注册商核对账单\n" +
				"  - **时间**：本周五前\n\n" +
				"- **GitHub PR #42 Review 请求** · `dev@example.com`\n" +
				"  协作者提交了新的插件注册表测试用例，等待合并确认。\n\n" +
				"### 可略过\n" +
				"- **Cloudflare 月度流量周报** · `me@example.com`\n" +
				"  本周总请求 14.2k，缓存命中率 82%。\n",
			ts:      now - 18000,
			read:    1,
			starred: 0,
		},
		{
			channel: "schedule",
			level:   "warn",
			source:  "Calendar Bot",
			title:   "今日日程提醒 · 下午 15:00 同步周会",
			body: "今天有 2 项重点安排：\n\n" +
				"- **15:00 – 16:00** 项目架构评审会（会议室 B / 腾讯会议）\n" +
				"- **20:30** 整理 Yori 开源文档与 SideStore 教程配图\n",
			ts:      now - 25200,
			read:    1,
			starred: 0,
		},
	}
	for i := len(feeds) - 1; i >= 0; i-- {
		f := feeds[i]
		_, _ = db.Exec(
			`INSERT INTO feed_items (channel, level, source, title, body_md, created_at, is_read, is_starred) VALUES (?,?,?,?,?,?,?,?)`,
			f.channel, f.level, f.source, f.title, f.body, f.ts, f.read, f.starred,
		)
	}
}

func writeDemoHostSnapshot(path string, now int64) {
	snap := map[string]any{
		"hostname":           "homelab-gpu-01",
		"updated_at":         now,
		"uptime_sec":         1843200,
		"cpu_count":          16,
		"load_1":             1.84,
		"load_5":             2.12,
		"load_15":            1.96,
		"mem_used_mb":        24576,
		"mem_total_mb":       65536,
		"disk_used_gb":       412.0,
		"disk_total_gb":      1000.0,
		"disk_free_gb":       588.0,
		"disk_pct":           41.2,
		"containers_running": 14,
		"alerts":             []any{},
		"gpus": []map[string]any{
			{"index": 0, "name": "NVIDIA RTX 4090", "mem_used_mb": 10240, "mem_total_mb": 24576, "util_pct": 28, "temp_c": 46, "power_w": 118.0},
			{"index": 1, "name": "NVIDIA RTX 4090", "mem_used_mb": 2048, "mem_total_mb": 24576, "util_pct": 4, "temp_c": 37, "power_w": 34.0},
		},
		"services": []map[string]any{
			{"name": "yori-inbox-1", "label": "Yori 主服务", "running": true, "healthy": true, "status": "Up 18 days"},
			{"name": "yori-adguardhome-1", "label": "AdGuard Home", "running": true, "healthy": true, "status": "Up 18 days"},
			{"name": "yori-frps-1", "label": "frps 隧道 (备用机)", "running": true, "healthy": true, "status": "Up 18 days"},
			{"name": "pbox-app-1", "label": "发给自己 (app)", "running": true, "healthy": true, "status": "Up 18 days"},
			{"name": "grafana", "label": "Grafana", "running": true, "healthy": true, "status": "Up 18 days"},
			{"name": "new-api", "label": "API Gateway", "running": true, "healthy": true, "status": "Up 18 days"},
		},
		"new_api_quotas": []map[string]any{
			{"env": "prod", "account": "main-gateway", "status": "healthy", "quota_usd": 48.60, "updated_at": "刚刚"},
			{"env": "dev", "account": "dev-sandbox", "status": "healthy", "quota_usd": 19.25, "updated_at": "刚刚"},
		},
	}
	raw, _ := json.MarshalIndent(snap, "", "  ")
	_ = os.WriteFile(path, raw, 0644)
}

func newDemoAdGuardServer() *httptest.Server {
	var mu sync.Mutex
	enabled := true
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch r.URL.Path {
		case "/control/status":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"running":            true,
				"protection_enabled": enabled,
				"version":            "0.107.56",
			})
		case "/control/stats":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"num_dns_queries":       48290,
				"num_blocked_filtering": 9142,
				"avg_processing_time":   0.0042,
			})
		case "/control/protection":
			var body struct {
				Enabled bool `json:"enabled"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			enabled = body.Enabled
			w.WriteHeader(http.StatusOK)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
}

func newDemoPboxServer(now int64) *httptest.Server {
	var mu sync.Mutex
	nextID := 105
	items := []map[string]any{
		{
			"id":           104,
			"source_label": "iPhone",
			"text":         "https://github.com/isaleafa/yori — 下午记得整理一下开源 README 和架构图",
			"created_at":   now - 1200,
			"read_at":      nil,
		},
		{
			"id":           103,
			"source_label": "MacBook Pro",
			"text":         "SideStore 私有源发布 Checklist：\n1. 更新 Info.plist 版本号\n2. 运行 scripts/release-ios.sh\n3. 在手机 SideStore 下拉刷新源验证更新",
			"created_at":   now - 5400,
			"read_at":      now - 4800,
			"ai_summary":   "总结了 SideStore 私有源的 3 步发版流程：改版本号 → 跑自动化发版脚本 → 手机端下拉刷新验收。",
		},
		{
			"id":           102,
			"source_label": "本机 CLI",
			"text":         "docker compose up -d && curl -fsS https://yori.example.com:19443/health",
			"created_at":   now - 18000,
			"read_at":      now - 17000,
		},
	}

	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/api/items":
			_ = json.NewEncoder(w).Encode(map[string]any{"items": items})
		case r.Method == http.MethodPost && r.URL.Path == "/api/items":
			_ = r.ParseMultipartForm(10 << 20)
			text := strings.TrimSpace(r.FormValue("text"))
			item := map[string]any{
				"id":           nextID,
				"source_label": "Web 桌面端",
				"text":         text,
				"created_at":   time.Now().Unix(),
				"read_at":      nil,
			}
			nextID++
			items = append([]map[string]any{item}, items...)
			_ = json.NewEncoder(w).Encode(item)
		case r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/read"):
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"ok":true}`))
		case r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/ask-ai"):
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"ok":true}`))
		case r.Method == http.MethodDelete && strings.HasPrefix(r.URL.Path, "/api/items/"):
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"ok":true}`))
		default:
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{}`))
		}
	}))
}

func newDemoK40Server() *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/battery/query":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 200,
				"msg":  "success",
				"data": map[string]any{
					"level":       "94%",
					"status":      "充电中",
					"plugged":     "AC",
					"temperature": "31.2℃",
					"voltage":     "4.28V",
					"health":      "良好",
				},
			})
		case "/config/query":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 200,
				"msg":  "success",
				"data": map[string]any{
					"version_name":        "3.5.0",
					"version_code":        300,
					"enable_api_battery_query": true,
					"enable_api_sms_send":      true,
					"enable_api_sms_query":     true,
					"enable_api_call_query":    true,
					"enable_api_wol":           true,
					"sim_info_list": map[string]any{
						"0": map[string]any{"carrier_name": "中国移动", "country_iso": "cn", "sim_slot_index": 0, "subscription_id": 1},
						"1": map[string]any{"carrier_name": "中国电信", "country_iso": "cn", "sim_slot_index": 1, "subscription_id": 2},
					},
				},
			})
		default:
			_ = json.NewEncoder(w).Encode(map[string]any{"code": 200, "msg": "演示模式已受理"})
		}
	}))
}

func newDemoAIHotServer(now int64) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"events":[],"outages":[]}`))
	}))
}
