package main

import (
	"crypto/aes"
	"crypto/cipher"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestBarkEncryptionRoundTrip(t *testing.T) {
	key := "0123456789abcdef"
	plain := `{"title":"尾号 1001","body":"【瑞幸咖啡】验证码：486884","copy":"486884"}`
	ctB64, iv, err := encryptBarkPayload([]byte(plain), key)
	if err != nil {
		t.Fatal(err)
	}
	if len(iv) != 16 {
		t.Fatalf("expected 16-char iv, got %d (%q)", len(iv), iv)
	}
	ct, err := base64.StdEncoding.DecodeString(ctB64)
	if err != nil {
		t.Fatal(err)
	}
	block, _ := aes.NewCipher([]byte(key))
	dec := make([]byte, len(ct))
	cipher.NewCBCDecrypter(block, []byte(iv)).CryptBlocks(dec, ct)
	pad := int(dec[len(dec)-1])
	got := string(dec[:len(dec)-pad])
	if got != plain {
		t.Fatalf("roundtrip mismatch: got %q want %q", got, plain)
	}
}

func TestBuildBarkFieldsAndOutgoingSilence(t *testing.T) {
	app := &service{bark: "test-key"}
	pickupPlain := app.buildBarkFields(&deliveryJob{
		simSlot: "1001",
		body:    "【驿小哥】您好，您的顺丰快递5907已到海思路999号华东理工顺丰合作点，可凭76-2-2016领取。",
	}, false)
	if pickupPlain["title"] != "📦 尾号 1001 · 取件" || pickupPlain["body"] != "收到一条取件通知" || pickupPlain["copy"] != "" || pickupPlain["url"] != appDeepLinkURL {
		t.Fatalf("unencrypted pickup must redact code/place: %#v", pickupPlain)
	}
	pickupEnc := app.buildBarkFields(&deliveryJob{
		simSlot: "1001",
		body:    "【驿小哥】您好，您的顺丰快递5907已到海思路999号华东理工顺丰合作点，可凭76-2-2016领取。",
	}, true)
	if pickupEnc["title"] != "📦 尾号 1001 · 取件" || pickupEnc["copy"] != "76-2-2016" || pickupEnc["url"] != appDeepLinkURL {
		t.Fatalf("unexpected encrypted pickup fields: %#v", pickupEnc)
	}
	otpPlain := app.buildBarkFields(&deliveryJob{
		simSlot: "1001",
		body:    "【瑞幸咖啡】验证码 ：486884，2分钟后即失效",
	}, false)
	if strings.Contains(otpPlain["body"], "486884") {
		t.Fatalf("unencrypted OTP push must not leak digits: %#v", otpPlain)
	}
	otpEnc := app.buildBarkFields(&deliveryJob{
		simSlot: "2002",
		body:    "【谷歌信息技术】G-878010 是您的 Google 验证码。",
	}, true)
	if otpEnc["copy"] != "878010" || !strings.Contains(otpEnc["body"], "878010") {
		t.Fatalf("encrypted OTP push should include code: %#v", otpEnc)
	}
	missedPlain := app.buildBarkFields(&deliveryJob{
		simSlot: "1001",
		sender:  "13800138000",
		body:    "通讯录名：未知号码\n通话类型：未接来电",
	}, false)
	if missedPlain["level"] != "passive" || missedPlain["copy"] != "" || strings.Contains(missedPlain["body"], "13800138000") {
		t.Fatalf("unencrypted missed call must redact caller: %#v", missedPlain)
	}
	missedEnc := app.buildBarkFields(&deliveryJob{
		simSlot: "1001",
		sender:  "13800138000",
		body:    "通讯录名：未知号码\n通话类型：未接来电",
	}, true)
	if missedEnc["level"] != "passive" || missedEnc["copy"] != "13800138000" {
		t.Fatalf("encrypted missed call should include copy: %#v", missedEnc)
	}
}

func TestPickupAndDeleteEndpoints(t *testing.T) {
	db := k40TestDB(t)
	app := &service{
		db:     db,
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
	}
	h := app.routes()

	// Insert a pickup message and an outgoing call message.
	for _, body := range []string{
		`{"from":"10690001","org_content":"【中通快递】凭38-3-5113到阳光花园菜鸟驿站取件","receive_time":"2026-12-18 20:00:00"}`,
		`{"from":"13800001001","org_content":"通话类型：去电挂机","receive_time":"2026-12-18 20:01:00"}`,
	} {
		req := httptest.NewRequest(http.MethodPost, "/api/k40/webhook", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+app.device)
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("webhook failed: %d", w.Code)
		}
	}

	// Mark id=1 picked up.
	req := httptest.NewRequest(http.MethodPost, "/api/pickup", strings.NewReader(`{"id":1,"picked_up":true}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNoContent {
		t.Fatalf("pickup expected 204, got %d", w.Code)
	}

	var picked, read int
	if err := db.QueryRow("SELECT is_picked_up, is_read FROM messages WHERE id=1").Scan(&picked, &read); err != nil || picked != 1 || read != 1 {
		t.Fatalf("expected picked=1 read=1, got picked=%d read=%d err=%v", picked, read, err)
	}

	// Delete id=2.
	req = httptest.NewRequest(http.MethodPost, "/api/messages/delete", strings.NewReader(`{"ids":[2]}`))
	req.Header.Set("Authorization", "Bearer "+app.admin)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusNoContent {
		t.Fatalf("delete expected 204, got %d", w.Code)
	}

	var count int
	_ = db.QueryRow("SELECT COUNT(*) FROM messages").Scan(&count)
	if count != 1 {
		t.Fatalf("expected 1 message left, got %d", count)
	}
	_ = json.Marshal
}

func TestIsBatteryCharging(t *testing.T) {
	if isBatteryCharging("未充电", "") {
		t.Fatal("未充电 must not be treated as charging")
	}
	if isBatteryCharging("未充电", "未插电") {
		t.Fatal("未充电 + 未插电 must not be treated as charging")
	}
	if isBatteryCharging("放电中", "无") {
		t.Fatal("放电中 must not be treated as charging")
	}
	if !isBatteryCharging("充电中", "") {
		t.Fatal("充电中 must be treated as charging")
	}
	if !isBatteryCharging("充满", "") {
		t.Fatal("充满 must be treated as charging")
	}
	if !isBatteryCharging("未充电", "AC") {
		t.Fatal("AC plugged must be treated as charging")
	}
}

func TestMigrateDBAutoincrement(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`CREATE TABLE messages(
		id INTEGER PRIMARY KEY,
		fingerprint BLOB UNIQUE NOT NULL,
		sender TEXT,
		body TEXT,
		received_at INTEGER,
		status TEXT
	);
	INSERT INTO messages(fingerprint,sender,body,received_at,status) VALUES(X'01','10086','a',1,'sent');
	INSERT INTO messages(fingerprint,sender,body,received_at,status) VALUES(X'02','10086','b',2,'sent');`); err != nil {
		t.Fatal(err)
	}
	if err := migrateDB(db); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`DELETE FROM messages WHERE id = 2`); err != nil {
		t.Fatal(err)
	}
	var newID int64
	if err := db.QueryRow(`INSERT INTO messages(fingerprint,sender,body,received_at,status) VALUES(X'03','10086','c',3,'sent') RETURNING id`).Scan(&newID); err != nil {
		t.Fatal(err)
	}
	if newID != 3 {
		t.Fatalf("expected AUTOINCREMENT id=3 after deleting 2, got %d", newID)
	}
}

func TestDailyUsageScheduleAPIAndTriggerWindow(t *testing.T) {
	svc := &service{
		db:     k40TestDB(t),
		admin:  "admin-secret-value-1234",
		device: "device-secret-value-1234",
	}
	h := svc.routes()

	// Unauthenticated rejected
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/k40/usage-schedule", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", rec.Code)
	}

	// Default is enabled 08:30
	req := httptest.NewRequest(http.MethodGet, "/api/k40/usage-schedule", nil)
	req.Header.Set("Authorization", "Bearer "+svc.admin)
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	var got dailyUsageSchedule
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if !got.Enabled || got.Hour != 8 || got.Minute != 30 {
		t.Fatalf("unexpected default schedule: %+v", got)
	}

	// Invalid hour rejected
	badReq := httptest.NewRequest(http.MethodPost, "/api/k40/usage-schedule", strings.NewReader(`{"hour":25,"minute":0}`))
	badReq.Header.Set("Authorization", "Bearer "+svc.admin)
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, badReq)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for invalid hour, got %d", rec.Code)
	}

	// Save custom time 21:45 and disabled=false
	saveReq := httptest.NewRequest(http.MethodPost, "/api/k40/usage-schedule", strings.NewReader(`{"enabled":true,"hour":21,"minute":45}`))
	saveReq.Header.Set("Authorization", "Bearer "+svc.admin)
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, saveReq)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	loaded := svc.loadDailyUsageSchedule(t.Context())
	if !loaded.Enabled || loaded.Hour != 21 || loaded.Minute != 45 {
		t.Fatalf("expected persisted 21:45, got %+v", loaded)
	}

	// Trigger window checks
	at2144 := time.Date(2026, 12, 20, 21, 44, 0, 0, cstZone)
	at2145 := time.Date(2026, 12, 20, 21, 45, 0, 0, cstZone)
	at2149 := time.Date(2026, 12, 20, 21, 49, 0, 0, cstZone)
	at2150 := time.Date(2026, 12, 20, 21, 50, 0, 0, cstZone)
	if due, _ := shouldRunDailyUsageQuery(at2144, loaded); due {
		t.Fatalf("21:44 should not trigger 21:45")
	}
	if due, day := shouldRunDailyUsageQuery(at2145, loaded); !due || day != "2026-12-20" {
		t.Fatalf("21:45 should trigger, got due=%v day=%s", due, day)
	}
	if due, _ := shouldRunDailyUsageQuery(at2149, loaded); !due {
		t.Fatalf("21:49 should still be inside 5m window")
	}
	if due, _ := shouldRunDailyUsageQuery(at2150, loaded); due {
		t.Fatalf("21:50 should be outside 5m window")
	}
	loaded.LastRunDate = "2026-12-20"
	if due, _ := shouldRunDailyUsageQuery(at2145, loaded); due {
		t.Fatalf("already ran today must not double-trigger")
	}
	loaded.LastRunDate = ""
	loaded.Enabled = false
	if due, _ := shouldRunDailyUsageQuery(at2145, loaded); due {
		t.Fatalf("disabled schedule must not trigger")
	}
}

func TestRunDailyUsageQueryRetriesOnlyFailedWithoutPrematureCommit(t *testing.T) {
	failOnce := true
	sent := map[string]int{}
	k40Srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Data struct {
				Slot    int    `json:"sim_slot"`
				Numbers string `json:"phone_numbers"`
				Content string `json:"msg_content"`
			} `json:"data"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		key := req.Data.Numbers + ":" + req.Data.Content
		sent[key]++
		w.Header().Set("Content-Type", "application/json")
		if key == "10001:108" && failOnce {
			failOnce = false
			_ = json.NewEncoder(w).Encode(map[string]any{"code": 500, "msg": "busy"})
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"code": 200, "msg": "ok"})
	}))
	defer k40Srv.Close()

	svc := &service{
		db:        k40TestDB(t),
		admin:     "admin-secret-value-1234",
		device:    "device-secret-value-1234",
		k40Base:  k40Srv.URL,
		k40Sign:  "test-k40-secret",
	}
	if err := svc.saveDailyUsageSchedule(t.Context(), dailyUsageSchedule{Enabled: true, Hour: 9, Minute: 15}); err != nil {
		t.Fatalf("save schedule: %v", err)
	}

	sentToday := map[string]bool{}
	sentDate := ""
	at0915 := time.Date(2026, 12, 20, 9, 15, 0, 0, cstZone)

	// First pass: 10001:108 fails once -> LastRunDate must remain empty
	if done := svc.runDailyUsageQueryStep(t.Context(), at0915, sentToday, &sentDate, 0); done {
		t.Fatalf("expected partial failure to return false")
	}
	if got := svc.loadDailyUsageSchedule(t.Context()).LastRunDate; got != "" {
		t.Fatalf("LastRunDate must not be committed on partial failure, got %q", got)
	}

	// Second pass (1 min later): only 10001:108 is retried, others not duplicated -> LastRunDate committed
	at0916 := time.Date(2026, 12, 20, 9, 16, 0, 0, cstZone)
	if done := svc.runDailyUsageQueryStep(t.Context(), at0916, sentToday, &sentDate, 0); !done {
		t.Fatalf("expected retry pass to succeed")
	}
	if got := svc.loadDailyUsageSchedule(t.Context()).LastRunDate; got != "2026-12-20" {
		t.Fatalf("expected LastRunDate=2026-12-20 after all succeed, got %q", got)
	}
	if sent["10086:CXLL"] != 1 || sent["10086:YE"] != 1 || sent["10001:102"] != 1 || sent["10001:108"] != 2 {
		t.Fatalf("unexpected SMS send counts: %+v", sent)
	}
}
