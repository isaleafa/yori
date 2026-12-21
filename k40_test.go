package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"
	"database/sql"
)

func k40TestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := openDB(filepath.Join(t.TempDir(), "k40.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return db
}

func TestSignSmsForwarder(t *testing.T) {
	ts := int64(1700000000123)
	sec := "test-k40-secret-1234"
	got := signSmsForwarder(sec, ts)

	mac := hmac.New(sha256.New, []byte(sec))
	mac.Write([]byte(fmt.Sprintf("%d\n%s", ts, sec)))
	want := url.QueryEscape(base64.StdEncoding.EncodeToString(mac.Sum(nil)))
	if got != want {
		t.Fatalf("sign mismatch: got %q want %q", got, want)
	}
	if signSmsForwarder("", ts) != "" {
		t.Fatalf("empty secret should produce empty sign")
	}
}

func TestK40WebhookAndDedup(t *testing.T) {
	db := k40TestDB(t)
	app := &service{
		db:     db,
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
		bark:   "",
	}
	h := app.routes()

	// Unauthenticated request rejected.
	req := httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(`{"from":"10086","org_content":"验证码 882190"}`))
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", w.Code)
	}

	// JSON webhook with valid Bearer token succeeds and deduplicates on repeat.
	payload := `{"from":"10086","org_content":"您的验证码是 882190，5分钟内有效。","receive_time":"2026-12-18 00:45:00","card_slot":"SIM1_中国移动"}`
	for i := 0; i < 2; i++ {
		req = httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(payload))
		req.Header.Set("Authorization", "Bearer "+app.device)
		req.Header.Set("Content-Type", "application/json")
		w = httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("attempt %d: expected 200, got %d", i, w.Code)
		}
	}

	// Form-urlencoded webhook also works.
	form := url.Values{
		"from":         {"13800138000"},
		"org_content":  {"来电提醒测试"},
		"receive_time": {"2026-12-18 00:46:00"},
	}
	req = httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(form.Encode()))
	req.Header.Set("Authorization", "Bearer "+app.device)
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("form webhook expected 200, got %d", w.Code)
	}

	// Also seed one legacy F50 row and verify source separation in DB and /api/messages.
	if _, err := db.Exec(`INSERT INTO messages(fingerprint,sender,body,received_at,status,source) VALUES(x'01020304','10001','电信流量提醒',1765990020,'sent','f50')`); err != nil {
		t.Fatal(err)
	}

	var k40Count, f50Count int
	if err := db.QueryRow("SELECT COUNT(*) FROM messages WHERE source='k40'").Scan(&k40Count); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow("SELECT COUNT(*) FROM messages WHERE source='f50'").Scan(&f50Count); err != nil {
		t.Fatal(err)
	}
	if k40Count != 2 || f50Count != 1 {
		t.Fatalf("expected k40=2 f50=1, got k40=%d f50=%d", k40Count, f50Count)
	}
	var slot string
	if err := db.QueryRow("SELECT sim_slot FROM messages WHERE sender='10086'").Scan(&slot); err != nil || slot != "1001" {
		t.Fatalf("expected normalized sim_slot=1001, got %q err=%v", slot, err)
	}
	if got := normalizeSimTail("SIM2_中国电信", "10001"); got != "2002" {
		t.Fatalf("expected 2002, got %q", got)
	}
	if got := normalizeSimTail("SIM1_13900002002", "1069000"); got != "2002" {
		t.Fatalf("explicit tail 2002 must win over SIM1, got %q", got)
	}
	if got := normalizeSimTail("SIM2_13800001001", "1069000"); got != "1001" {
		t.Fatalf("explicit tail 1001 must win over SIM2, got %q", got)
	}
}

func TestK40RemoteControlAndSignature(t *testing.T) {
	const signSecret = "k40-sign-secret-0123456789"
	var lastPath string
	var lastBody map[string]any

	mockK40 := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lastPath = r.URL.Path
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		lastBody = body
		ts := int64(body["timestamp"].(float64))
		if body["sign"] != signSmsForwarder(signSecret, ts) {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{"code": 500, "msg": "签名校验失败"})
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/battery/query":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 200,
				"msg":  "success",
				"data": map[string]any{"level": "82%", "status": "充电中", "plugged": "AC"},
			})
		case "/sms/send":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 200,
				"msg":  "success",
				"data": "success",
			})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer mockK40.Close()

	db := k40TestDB(t)
	app := &service{
		db:       db,
		admin:    "admin-secret-value-1234",
		device:   "device-secret-value-1234",
		frpToken: "frp-token-value-12345678",
		k40Sign:  signSecret,
		k40Base:  mockK40.URL,
	}
	h := app.routes()

	// Battery query requires admin auth.
	req := httptest.NewRequest(http.MethodGet, "/api/k40/battery", nil)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", w.Code)
	}

	req = httptest.NewRequest(http.MethodGet, "/api/k40/battery", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("battery expected 200, got %d", w.Code)
	}
	if lastPath != "/battery/query" {
		t.Fatalf("expected /battery/query, got %q", lastPath)
	}
	var batResp struct {
		Online bool           `json:"online"`
		Data   map[string]any `json:"data"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &batResp); err != nil || !batResp.Online || batResp.Data["level"] != "82%" {
		t.Fatalf("unexpected battery response: %s", w.Body.String())
	}

	// Send SMS validates sim_slot and forwards signed request.
	badReq := httptest.NewRequest(http.MethodPost, "/api/k40/sms/send", bytes.NewBufferString(`{"phone_numbers":"10086","msg_content":"CXLL","sim_slot":3}`))
	badReq.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, badReq)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("invalid sim_slot expected 400, got %d", w.Code)
	}

	sendReq := httptest.NewRequest(http.MethodPost, "/api/k40/sms/send", bytes.NewBufferString(`{"phone_numbers":"10086","msg_content":"CXLL","sim_slot":1}`))
	sendReq.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, sendReq)
	if w.Code != http.StatusOK {
		t.Fatalf("send sms expected 200, got %d: %s", w.Code, w.Body.String())
	}
	if lastPath != "/sms/send" {
		t.Fatalf("expected /sms/send, got %q", lastPath)
	}
	dataObj := lastBody["data"].(map[string]any)
	if dataObj["phone_numbers"] != "10086" || dataObj["msg_content"] != "CXLL" {
		t.Fatalf("unexpected forwarded sms data: %#v", dataObj)
	}

	// Setup endpoint returns ready-to-paste frpc.toml with wss.
	setupReq := httptest.NewRequest(http.MethodGet, "/api/k40/setup", nil)
	setupReq.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, setupReq)
	if w.Code != http.StatusOK {
		t.Fatalf("setup expected 200, got %d", w.Code)
	}
	if !strings.Contains(w.Body.String(), `transport.protocol = \"wss\"`) {
		t.Fatalf("setup response missing wss frpc config: %s", w.Body.String())
	}
}

func TestFrpWSRejectsPlainHTTP(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusSwitchingProtocols)
	}))
	defer upstream.Close()

	app := &service{
		db:       k40TestDB(t),
		admin:    "admin-secret-value-1234",
		device:   "device-secret-value-1234",
		frpProxy: newFrpProxy(upstream.URL),
	}
	h := app.routes()

	// Non-WebSocket request must get 404.
	req := httptest.NewRequest(http.MethodGet, frpWebsocketPath, nil)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNotFound {
		t.Fatalf("plain GET to /~!frp expected 404, got %d", w.Code)
	}
}

func TestMacWebhookGUIDAndCallPriorityBark(t *testing.T) {
	var barkPayloads []map[string]string
	mockBark := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var p map[string]string
		_ = json.NewDecoder(r.Body).Decode(&p)
		barkPayloads = append(barkPayloads, p)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"code":200,"message":"success"}`))
	}))
	defer mockBark.Close()

	db := k40TestDB(t)
	app := &service{
		db:       db,
		admin:    "admin-secret-value-1234",
		device:   "device-secret-value-1234",
		bark:     "test-bark-key",
		endpoint: mockBark.URL,
	}
	h := app.routes()

	// 1. K40 SMS with GUID deduplicates cleanly and normalizes to 1001.
	k40Payload := `{"msg_guid":"GUID-ABC-1","from":"10690001","org_content":"【驿小哥】您的顺丰快递已到，可凭76-2-2016取件","receive_time":"2026-12-18 11:30:00","sim_slot":"SIM1_1001"}`
	for i := 0; i < 2; i++ {
		req := httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(k40Payload))
		req.Header.Set("Authorization", "Bearer "+app.device)
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("k40 webhook expected 200, got %d", w.Code)
		}
	}

	// 2. Silent backfill does not enqueue Bark.
	silentPayload := `{"msg_guid":"GUID-OLD-1","from":"10086","org_content":"历史回补测试","receive_time":"2026-09-16 12:00:00","silent":true}`
	req := httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(silentPayload))
	req.Header.Set("Authorization", "Bearer "+app.device)
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("silent webhook expected 200, got %d", w.Code)
	}

	// 3. K40 call reminder triggers timeSensitive high-priority Bark with caller ID.
	callPayload := `{"from":"13800138000","org_content":"通话类型：来电提醒\n通话时间：2026-12-18 11:35:00","receive_time":"2026-12-18 11:35:00","card_slot":"SIM2_2002"}`
	req = httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(callPayload))
	req.Header.Set("Authorization", "Bearer "+app.device)
	req.Header.Set("Content-Type", "application/json")
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("call webhook expected 200, got %d", w.Code)
	}

	// Drain Bark delivery synchronously.
	if !app.deliverDue(t.Context()) {
		t.Fatalf("expected deliverDue to process pending items")
	}
	if len(barkPayloads) != 2 {
		t.Fatalf("expected 2 Bark payloads (pickup + k40 call, excluding silent), got %d: %#v", len(barkPayloads), barkPayloads)
	}
	if barkPayloads[0]["title"] != "📦 尾号 1001 · 取件" || barkPayloads[0]["body"] != "收到一条取件通知" || barkPayloads[0]["copy"] != "" {
		t.Fatalf("unexpected unencrypted pickup bark payload: %#v", barkPayloads[0])
	}
	if barkPayloads[1]["title"] != "📞 尾号 2002 来电" || barkPayloads[1]["level"] != "timeSensitive" || strings.Contains(barkPayloads[1]["body"], "13800138000") || barkPayloads[1]["copy"] != "" {
		t.Fatalf("unexpected unencrypted call priority bark payload: %#v", barkPayloads[1])
	}
}

func TestK40WebhookDualSimSameSecondDedupe(t *testing.T) {
	db := k40TestDB(t)
	app := &service{
		db:     db,
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
	}
	h := app.routes()
	for _, slot := range []string{"SIM1_1001", "SIM2_2002"} {
		payload := `{"from":"10690000","org_content":"相同广播内容","receive_time":"2026-12-18 21:00:00","card_slot":"` + slot + `"}`
		req := httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(payload))
		req.Header.Set("Authorization", "Bearer "+app.device)
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("webhook %s failed: %d", slot, w.Code)
		}
	}
	var count int
	if err := db.QueryRow("SELECT COUNT(*) FROM messages").Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 2 {
		t.Fatalf("expected 2 distinct messages for dual SIM same-second same-body, got %d", count)
	}
}

func TestK40ConfigAndWOL(t *testing.T) {
	const signSecret = "k40-sign-secret-0123456789"
	var lastPath string
	var lastData map[string]any
	mockK40 := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lastPath = r.URL.Path
		var body struct {
			Data map[string]any `json:"data"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		lastData = body.Data
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/config/query" {
			_, _ = w.Write([]byte(`{"code":200,"msg":"success","data":{"version_name":"3.5.0","version_code":300,"enable_api_wol":true,"enable_api_location":false,"extra_sim1":"secret","sim_info_list":{"1":{"carrier_name":"中国电信","country_iso":"cn","sim_slot_index":1,"subscription_id":6,"number":"13900002002"},"0":{"carrier_name":"中国移动","country_iso":"cn","sim_slot_index":0,"subscription_id":7,"number":"13800001001"}}}}`))
			return
		}
		_, _ = w.Write([]byte(`{"code":200,"msg":"ok","data":""}`))
	}))
	defer mockK40.Close()

	app := &service{
		db:       k40TestDB(t),
		admin:    "admin-secret-value-1234",
		k40Base:  mockK40.URL,
		k40Sign:  signSecret,
		frpToken: "test-frp-token-123456",
	}
	h := app.routes()

	req := httptest.NewRequest(http.MethodGet, "/api/k40/config", nil)
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("config expected 200, got %d", w.Code)
	}
	if strings.Contains(w.Body.String(), "13800001001") || strings.Contains(w.Body.String(), "13900002002") {
		t.Fatalf("config must not leak raw SIM numbers: %s", w.Body.String())
	}
	if !strings.Contains(w.Body.String(), `"version_name":"3.5.0"`) {
		t.Fatalf("missing version_name: %s", w.Body.String())
	}

	// Invalid MAC rejected.
	req = httptest.NewRequest(http.MethodPost, "/api/k40/wol", strings.NewReader(`{"mac":"not-a-mac"}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for invalid MAC, got %d", w.Code)
	}

	// Valid MAC forwarded normalized.
	req = httptest.NewRequest(http.MethodPost, "/api/k40/wol", strings.NewReader(`{"mac":"aa-bb-cc-dd-ee-ff","ip":"192.168.10.255"}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusOK || lastPath != "/wol/send" || lastData["mac"] != "AA:BB:CC:DD:EE:FF" {
		t.Fatalf("unexpected wol result: code=%d path=%q data=%#v", w.Code, lastPath, lastData)
	}
}
