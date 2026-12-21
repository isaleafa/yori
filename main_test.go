package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func request(handler http.Handler, method, target, body, bearer string, cookie *http.Cookie) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	if cookie != nil {
		req.AddCookie(cookie)
	}
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	return w
}

func login(t *testing.T, handler http.Handler) *http.Cookie {
	t.Helper()
	w := request(handler, http.MethodPost, "/api/login", `{"password":"admin"}`, "", nil)
	if w.Code != http.StatusNoContent {
		t.Fatalf("login status = %d", w.Code)
	}
	cookies := w.Result().Cookies()
	if len(cookies) == 0 {
		t.Fatal("missing session cookie")
	}
	return cookies[0]
}

func newBarkMock(t *testing.T, statuses ...int) (*httptest.Server, *atomic.Int32) {
	t.Helper()
	var count atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload map[string]string
		if json.NewDecoder(r.Body).Decode(&payload) != nil || payload["device_key"] == "" {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		index := int(count.Add(1)) - 1
		status := http.StatusOK
		if index < len(statuses) {
			status = statuses[index]
		}
		if status != http.StatusOK {
			w.WriteHeader(status)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"code":200}`)
	}))
	t.Cleanup(server.Close)
	return server, &count
}

func waitFor(t *testing.T, timeout time.Duration, condition func() bool, message string) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if condition() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal(message)
}

func waitWorkerStopped(t *testing.T, s *service) {
	t.Helper()
	waitFor(t, time.Second, func() bool { return !s.deliveryRunning.Load() }, "delivery worker did not stop")
}

func newTestApp(t *testing.T, endpoint, bark string) *service {
	t.Helper()
	db, err := openDB(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	s := &service{
		db:            db,
		admin:         "admin",
		device:        "device",
		bark:          bark,
		endpoint:      endpoint,
		retryBase:     10 * time.Millisecond,
		retryMax:      25 * time.Millisecond,
		leaseDuration: 200 * time.Millisecond,
		pollInterval:  5 * time.Millisecond,
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.startDelivery(ctx)
	t.Cleanup(func() {
		cancel()
		waitWorkerStopped(t, s)
		db.Close()
	})
	return s
}

func lastMessageState(t *testing.T, db *sql.DB) (int64, string) {
	t.Helper()
	var id int64
	var status string
	if err := db.QueryRow("SELECT id,status FROM messages ORDER BY id DESC LIMIT 1").Scan(&id, &status); err != nil {
		t.Fatal(err)
	}
	return id, status
}

func messageCount(t *testing.T, db *sql.DB) int {
	t.Helper()
	var count int
	if err := db.QueryRow("SELECT count(*) FROM messages").Scan(&count); err != nil {
		t.Fatal(err)
	}
	return count
}

func TestInbox(t *testing.T) {
	mock, pushes := newBarkMock(t)
	s := newTestApp(t, mock.URL, "bark-test-key")
	handler := s.routes()

	sms := `{"sender":"10086","body":"123456 ' \" \n 中文","time":"2026-12-17 10:00:00"}`
	if w := request(handler, http.MethodGet, "/api/messages", "", "", nil); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated messages status = %d", w.Code)
	}
	if w := request(handler, http.MethodPost, "/api/login", `{"password":"bad"}`, "", nil); w.Code != http.StatusUnauthorized {
		t.Fatalf("bad login status = %d", w.Code)
	}
	if w := request(handler, http.MethodPost, "/api/k40/webhook", sms, "wrong", nil); w.Code != http.StatusUnauthorized {
		t.Fatalf("wrong device status = %d", w.Code)
	}

	var wg sync.WaitGroup
	for range 10 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			w := request(handler, http.MethodPost, "/api/k40/webhook", sms, "device", nil)
			if w.Code != http.StatusOK {
				t.Errorf("duplicate ingest status = %d", w.Code)
			}
		}()
	}
	wg.Wait()
	waitFor(t, 2*time.Second, func() bool { return pushes.Load() == 1 }, "first message was not pushed")
	waitFor(t, 2*time.Second, func() bool {
		_, status := lastMessageState(t, s.db)
		return status == "sent"
	}, "first message was not marked sent")
	time.Sleep(30 * time.Millisecond)
	if pushes.Load() != 1 || messageCount(t, s.db) != 1 {
		t.Fatalf("duplicate input produced pushes=%d rows=%d", pushes.Load(), messageCount(t, s.db))
	}

	second := strings.Replace(sms, "10:00", "11:00", 1)
	if w := request(handler, http.MethodPost, "/api/k40/webhook", second, "device", nil); w.Code != http.StatusOK {
		t.Fatalf("second ingest status = %d", w.Code)
	}
	waitFor(t, 2*time.Second, func() bool { return pushes.Load() == 2 }, "second message was not pushed")
	waitFor(t, 2*time.Second, func() bool {
		_, status := lastMessageState(t, s.db)
		return status == "sent"
	}, "second message was not marked sent")

	cookie := login(t, handler)
	w := request(handler, http.MethodGet, "/api/messages", "", "", cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("messages status = %d", w.Code)
	}
	var page struct {
		Messages []struct {
			ID         int64
			Sender     string
			Body       string
			ReceivedAt int64 `json:"received_at"`
			Status     string
			Read       bool
		}
		HasMore bool `json:"has_more"`
		Bark    bool
	}
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	if len(page.Messages) != 2 || page.Messages[0].Status != "sent" || page.Messages[1].Status != "sent" ||
		page.Messages[1].Body != "123456 ' \" \n 中文" || page.Messages[0].Read || page.Messages[1].Read ||
		page.HasMore || !page.Bark {
		t.Fatalf("unexpected messages response: %s", w.Body.String())
	}

	if w := request(handler, http.MethodPost, "/api/logout", "", "", cookie); w.Code != http.StatusNoContent {
		t.Fatalf("logout status = %d", w.Code)
	}
	if w := request(handler, http.MethodGet, "/api/messages", "", "", cookie); w.Code != http.StatusUnauthorized {
		t.Fatalf("post-logout messages status = %d", w.Code)
	}
}

func TestDeliveryRetrySurvivesRestartWithoutDuplicatePush(t *testing.T) {
	mock, pushes := newBarkMock(t, http.StatusInternalServerError, http.StatusOK)
	path := filepath.Join(t.TempDir(), "restart.db")
	db, err := openDB(path)
	if err != nil {
		t.Fatal(err)
	}
	s1 := &service{db: db, admin: "admin", device: "device", bark: "bark-test-key", endpoint: mock.URL}
	sms := `{"sender":"10086","body":"restart check","time":"2026-12-17 12:00:00"}`
	if w := request(s1.routes(), http.MethodPost, "/api/k40/webhook", sms, "device", nil); w.Code != http.StatusOK {
		t.Fatalf("ingest status = %d", w.Code)
	}
	_, status := lastMessageState(t, db)
	if status != "pending" {
		t.Fatalf("new message status = %q, want pending", status)
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}

	db, err = openDB(path)
	if err != nil {
		t.Fatal(err)
	}
	_, status = lastMessageState(t, db)
	if status != "pending" {
		t.Fatalf("reopen changed pending status to %q", status)
	}
	s2 := &service{
		db:            db,
		admin:         "admin",
		device:        "device",
		bark:          "bark-test-key",
		endpoint:      mock.URL,
		retryBase:     10 * time.Millisecond,
		retryMax:      25 * time.Millisecond,
		leaseDuration: 200 * time.Millisecond,
		pollInterval:  5 * time.Millisecond,
	}
	ctx, cancel := context.WithCancel(context.Background())
	s2.startDelivery(ctx)
	t.Cleanup(func() {
		cancel()
		waitWorkerStopped(t, s2)
		db.Close()
	})

	waitFor(t, 2*time.Second, func() bool { return pushes.Load() == 1 }, "initial delivery was not attempted")
	waitFor(t, 2*time.Second, func() bool {
		_, current := lastMessageState(t, db)
		return current == "failed"
	}, "failed attempt was not recorded")
	waitFor(t, 2*time.Second, func() bool { return pushes.Load() == 2 }, "failed delivery was not retried")
	waitFor(t, 2*time.Second, func() bool {
		_, current := lastMessageState(t, db)
		return current == "sent"
	}, "retried delivery was not marked sent")

	if w := request(s2.routes(), http.MethodPost, "/api/k40/webhook", sms, "device", nil); w.Code != http.StatusOK {
		t.Fatalf("duplicate ingest status = %d", w.Code)
	}
	time.Sleep(40 * time.Millisecond)
	if pushes.Load() != 2 || messageCount(t, db) != 1 {
		t.Fatalf("duplicate after retry produced pushes=%d rows=%d", pushes.Load(), messageCount(t, db))
	}
}

func TestSameSecondDistinctSMSAndInvalidPayloadIsolation(t *testing.T) {
	mock, pushes := newBarkMock(t)
	s := newTestApp(t, mock.URL, "bark-test-key")
	handler := s.routes()
	base := time.Date(2026, 12, 17, 10, 0, 0, 0, time.FixedZone("CST", 8*3600))
	payload := func(guid string, offset time.Duration) string {
		return fmt.Sprintf(`{"from":"10086","org_content":"same text","receive_time":%q,"msg_guid":%q}`,
			base.Add(offset).Format("2006-01-02 15:04:05"), guid)
	}
	first, second := payload("guid-10", 123*time.Millisecond), payload("guid-11", 900*time.Millisecond)
	for _, body := range []string{first, second} {
		if w := request(handler, http.MethodPost, "/api/k40/webhook", body, "device", nil); w.Code != http.StatusOK {
			t.Fatalf("distinct same-second ingest status = %d", w.Code)
		}
	}
	waitFor(t, 2*time.Second, func() bool { return pushes.Load() == 2 }, "same-second distinct messages were not both pushed")
	waitFor(t, 2*time.Second, func() bool {
		var sent int
		return s.db.QueryRow("SELECT count(*) FROM messages WHERE status='sent'").Scan(&sent) == nil && sent == 2
	}, "same-second distinct messages were not both sent")

	if w := request(handler, http.MethodPost, "/api/k40/webhook", first, "device", nil); w.Code != http.StatusOK {
		t.Fatalf("retry same guid status = %d", w.Code)
	}
	time.Sleep(30 * time.Millisecond)
	if pushes.Load() != 2 || messageCount(t, s.db) != 2 {
		t.Fatalf("stable GUID retry duplicated push/row: pushes=%d rows=%d", pushes.Load(), messageCount(t, s.db))
	}

	bad := []string{
		`{invalid`,
		`{"from":"10086","org_content":"","receive_time":"2026-12-17 10:00:00"}`,
	}
	for _, body := range bad {
		if w := request(handler, http.MethodPost, "/api/k40/webhook", body, "device", nil); w.Code != http.StatusBadRequest {
			t.Fatalf("invalid ingest status = %d for %s", w.Code, body)
		}
	}
	third := payload("guid-12", 2*time.Second)
	if w := request(handler, http.MethodPost, "/api/k40/webhook", third, "device", nil); w.Code != http.StatusOK {
		t.Fatalf("valid message after invalid payload status = %d", w.Code)
	}
	waitFor(t, 2*time.Second, func() bool { return pushes.Load() == 3 }, "valid message after invalid payload was blocked")
}

func TestMessagesPaginationAndReadPersistence(t *testing.T) {
	path := filepath.Join(t.TempDir(), "messages.db")
	db, err := openDB(path)
	if err != nil {
		t.Fatal(err)
	}
	for i := 1; i <= messagePageSize+5; i++ {
		if _, err = db.Exec("INSERT INTO messages(fingerprint,sender,body,received_at,status) VALUES(?,?,?,?,?)",
			[]byte(fmt.Sprintf("fp-%d", i)), "10086", fmt.Sprintf("body-%d", i), 1000-i, "sent"); err != nil {
			t.Fatal(err)
		}
	}
	s := &service{db: db, admin: "admin", device: "device"}
	handler := s.routes()
	cookie := login(t, handler)
	type listedMessage struct {
		ID         int64
		Sender     string
		Body       string
		ReceivedAt int64 `json:"received_at"`
		Status     string
		Read       bool
	}
	type pageResponse struct {
		Messages []listedMessage
		HasMore  bool `json:"has_more"`
		Bark     bool
	}
	readPage := func(target string) pageResponse {
		t.Helper()
		w := request(handler, http.MethodGet, target, "", "", cookie)
		if w.Code != http.StatusOK {
			t.Fatalf("GET %s status = %d", target, w.Code)
		}
		var page pageResponse
		if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
			t.Fatal(err)
		}
		return page
	}

	first := readPage("/api/messages")
	if len(first.Messages) != messagePageSize || !first.HasMore || first.Messages[0].ID != messagePageSize+5 ||
		first.Messages[len(first.Messages)-1].ID != 6 || first.Bark {
		t.Fatalf("first page mismatch: len=%d has_more=%v first=%v last=%v", len(first.Messages), first.HasMore, first.Messages[0], first.Messages[len(first.Messages)-1])
	}
	second := readPage("/api/messages?before=6")
	if len(second.Messages) != 5 || second.HasMore || second.Messages[0].ID != 5 || second.Messages[4].ID != 1 {
		t.Fatalf("second page mismatch: %+v", second)
	}
	if empty := readPage("/api/messages?before=1"); len(empty.Messages) != 0 || empty.HasMore {
		t.Fatalf("empty page mismatch: %+v", empty)
	}
	for _, target := range []string{"/api/messages?before=abc", "/api/messages?before=0", "/api/messages?before=-1"} {
		if w := request(handler, http.MethodGet, target, "", "", cookie); w.Code != http.StatusBadRequest {
			t.Fatalf("invalid %s status = %d", target, w.Code)
		}
	}

	if w := request(handler, http.MethodPost, "/api/read", `{"ids":[1]}`, "", nil); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated read status = %d", w.Code)
	}
	for _, body := range []string{`{`, `{"ids":[0]}`, `{"ids":[-1]}`} {
		if w := request(handler, http.MethodPost, "/api/read", body, "", cookie); w.Code != http.StatusBadRequest {
			t.Fatalf("invalid read body %q status = %d", body, w.Code)
		}
	}
	if w := request(handler, http.MethodPost, "/api/read", `{"ids":[205,204,6,205,99999]}`, "", cookie); w.Code != http.StatusNoContent {
		t.Fatalf("read update status = %d", w.Code)
	}
	first = readPage("/api/messages")
	for _, message := range first.Messages {
		wantRead := message.ID == 205 || message.ID == 204 || message.ID == 6
		if message.Read != wantRead {
			t.Fatalf("message %d read=%v want=%v", message.ID, message.Read, wantRead)
		}
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	db, err = openDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	s.db = db
	first = readPage("/api/messages")
	if !first.Messages[0].Read || !first.Messages[1].Read {
		t.Fatal("read flags did not persist across database reopen")
	}
}

func TestOpenDBMigratesLegacySchemaWithoutDataLoss(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(`CREATE TABLE messages(id INTEGER PRIMARY KEY, fingerprint BLOB UNIQUE NOT NULL,sender TEXT,body TEXT,received_at INTEGER,status TEXT);
		CREATE TABLE sessions(token BLOB PRIMARY KEY,expires INTEGER);
		INSERT INTO messages(fingerprint,sender,body,received_at,status) VALUES(x'01','a','first',100,'sent');
		INSERT INTO messages(fingerprint,sender,body,received_at,status) VALUES(x'02','b','second',200,'pending');`); err != nil {
		t.Fatal(err)
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		db, err = openDB(path)
		if err != nil {
			t.Fatal(err)
		}
		if count := messageCount(t, db); count != 2 {
			t.Fatalf("legacy row count = %d", count)
		}
		var sentStatus, pendingStatus string
		var isRead, attempts int
		if err = db.QueryRow("SELECT status FROM messages WHERE id=1").Scan(&sentStatus); err != nil {
			t.Fatal(err)
		}
		if err = db.QueryRow("SELECT status,is_read,push_attempts FROM messages WHERE id=2").Scan(&pendingStatus, &isRead, &attempts); err != nil {
			t.Fatal(err)
		}
		if sentStatus != "sent" || pendingStatus != "pending" || isRead != 0 || attempts != 0 {
			t.Fatalf("migration changed legacy data: sent=%q pending=%q read=%d attempts=%d", sentStatus, pendingStatus, isRead, attempts)
		}
		if err = db.Close(); err != nil {
			t.Fatal(err)
		}
	}
}

type healthPayload struct {
	Status string `json:"status"`
	Checks map[string]struct {
		OK         bool `json:"ok"`
		Configured bool `json:"configured"`
		Running    bool `json:"running"`
		Online     bool `json:"online"`
	} `json:"checks"`
}

func decodeHealth(t *testing.T, w *httptest.ResponseRecorder) healthPayload {
	t.Helper()
	var payload healthPayload
	if err := json.Unmarshal(w.Body.Bytes(), &payload); err != nil {
		t.Fatalf("health response is not JSON: %v body=%q", err, w.Body.String())
	}
	return payload
}

func TestHealthChecksReportDependencies(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "health.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	s := &service{db: db, admin: "admin", device: "device"}
	handler := s.routes()
	w := request(handler, http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("unconfigured k40 health status = %d", w.Code)
	}
	payload := decodeHealth(t, w)
	if payload.Status != "degraded" || !payload.Checks["database"].OK || !payload.Checks["delivery"].OK || payload.Checks["k40"].Configured {
		t.Fatalf("unexpected unconfigured k40 health payload: %s", w.Body.String())
	}
	s.frpToken = "frp-token-123456"
	s.k40Sign = "k40-sign-123456"
	s.k40Base = "http://frps:15000"
	w = request(handler, http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusOK || decodeHealth(t, w).Status != "ok" {
		t.Fatalf("configured k40 health mismatch: %d %s", w.Code, w.Body.String())
	}

	workerService := &service{db: db, admin: "admin", device: "device", bark: "bark-key", frpToken: "frp-token-123456", k40Sign: "k40-sign-123456", k40Base: "http://frps:15000"}
	w = request(workerService.routes(), http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusServiceUnavailable {
		t.Fatalf("stopped required delivery worker health = %d", w.Code)
	}
	ctx, cancel := context.WithCancel(context.Background())
	workerService.startDelivery(ctx)
	waitFor(t, time.Second, func() bool { return workerService.deliveryRunning.Load() }, "health worker did not start")
	w = request(workerService.routes(), http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusOK || !decodeHealth(t, w).Checks["delivery"].Running {
		t.Fatalf("running delivery worker health = %d %s", w.Code, w.Body.String())
	}
	cancel()
	waitWorkerStopped(t, workerService)

	dnsDB, err := openDB(filepath.Join(t.TempDir(), "dns-health.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer dnsDB.Close()
	badDNS := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer badDNS.Close()
	dnsService := &service{db: dnsDB, admin: "admin", device: "device", frpToken: "frp-token-123456", k40Sign: "k40-sign-123456", k40Base: "http://frps:15000", doh: newDoHProxy("dns-token-123456", badDNS.URL)}
	w = request(dnsService.routes(), http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusServiceUnavailable || decodeHealth(t, w).Checks["dns"].OK {
		t.Fatalf("failed DNS health = %d %s", w.Code, w.Body.String())
	}
	goodDNS := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		if len(body) < 17 {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		body[2] |= 0x80
		body[6], body[7] = 0, 1
		body = append(body, make([]byte, 12)...)
		w.Header().Set("Content-Type", "application/dns-message")
		_, _ = w.Write(body)
	}))
	defer goodDNS.Close()
	dnsService.doh = newDoHProxy("dns-token-123456", goodDNS.URL)
	w = request(dnsService.routes(), http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusOK || !decodeHealth(t, w).Checks["dns"].OK {
		t.Fatalf("healthy DNS health = %d %s", w.Code, w.Body.String())
	}

	closedDB, err := openDB(filepath.Join(t.TempDir(), "closed.db"))
	if err != nil {
		t.Fatal(err)
	}
	closedService := &service{db: closedDB, admin: "admin", device: "device"}
	closedHandler := closedService.routes()
	closedDB.Close()
	w = request(closedHandler, http.MethodGet, "/api/health", "", "admin", nil)
	if w.Code != http.StatusServiceUnavailable || decodeHealth(t, w).Checks["database"].OK {
		t.Fatalf("closed database health = %d %s", w.Code, w.Body.String())
	}
}

func TestAllowedOrigins(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "origins.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	handler := (&service{db: db, admin: "admin"}).routes()

	for _, allowed := range []string{
		"https://yori.example.com:19443",
	} {
		req := httptest.NewRequest(http.MethodPost, "/api/login", strings.NewReader(`{"password":"admin"}`))
		req.Header.Set("Origin", allowed)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != http.StatusNoContent {
			t.Fatalf("Origin %q status = %d, want 204", allowed, w.Code)
		}
	}

	req := httptest.NewRequest(http.MethodPost, "/api/login", strings.NewReader(`{"password":"admin"}`))
	req.Header.Set("Origin", "https://evil.example.com")
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	if w.Code != http.StatusForbidden {
		t.Fatalf("untrusted Origin status = %d, want 403", w.Code)
	}
}
