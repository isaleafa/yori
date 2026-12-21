package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	frpWebsocketPath  = "/~!frp"
	k40QueryTimeout   = 8 * time.Second
	k40SendSMSTimeout = 15 * time.Second
	k40MaxResponse    = 1 << 20
)

var cstZone = time.FixedZone("CST", 8*3600)

func newFrpProxy(rawUpstream string) *httputil.ReverseProxy {
	rawUpstream = strings.TrimSpace(rawUpstream)
	if rawUpstream == "" {
		return nil
	}
	target, err := url.Parse(rawUpstream)
	if err != nil || target.Scheme == "" || target.Host == "" {
		return nil
	}
	proxy := httputil.NewSingleHostReverseProxy(target)
	proxy.FlushInterval = -1
	proxy.Transport = &http.Transport{
		DialContext: (&net.Dialer{
			Timeout:   10 * time.Second,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		ResponseHeaderTimeout: 15 * time.Second,
		IdleConnTimeout:       90 * time.Second,
		ForceAttemptHTTP2:     false,
	}
	proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		log.Printf("frp websocket proxy failed: %v", err)
		w.WriteHeader(http.StatusBadGateway)
	}
	return proxy
}

func (s *service) isAdmin(r *http.Request) bool {
	if s.admin != "" && matches(r.Header.Get("Authorization"), "Bearer "+s.admin) {
		return true
	}
	return s.validSession(r)
}

func (s *service) handleFrpWS(w http.ResponseWriter, r *http.Request) {
	if s.frpProxy == nil || !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Time{})
	_ = rc.SetWriteDeadline(time.Time{})
	s.frpProxy.ServeHTTP(w, r)
}

func signSmsForwarder(secret string, tsMillis int64) string {
	if secret == "" {
		return ""
	}
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte(fmt.Sprintf("%d\n%s", tsMillis, secret)))
	encoded := base64.StdEncoding.EncodeToString(mac.Sum(nil))
	return url.QueryEscape(encoded)
}

func parseK40Timestamp(rawTime, rawTS string, fallback time.Time) time.Time {
	rawTime = strings.TrimSpace(rawTime)
	if rawTime != "" {
		for _, layout := range []string{
			"2006-01-02 15:04:05",
			"2006/01/02 15:04:05",
			time.RFC3339,
		} {
			if t, err := time.ParseInLocation(layout, rawTime, cstZone); err == nil {
				return t
			}
		}
	}
	rawTS = strings.TrimSpace(rawTS)
	if rawTS != "" {
		if n, err := strconv.ParseInt(rawTS, 10, 64); err == nil && n > 0 {
			if n > 1_000_000_000_000 {
				return time.UnixMilli(n).In(cstZone)
			}
			return time.Unix(n, 0).In(cstZone)
		}
	}
	return fallback.In(cstZone)
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if trimmed := strings.TrimSpace(v); trimmed != "" {
			return trimmed
		}
	}
	return ""
}

func stringifyAny(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case json.Number:
		return x.String()
	case float64:
		return strconv.FormatInt(int64(x), 10)
	case int64:
		return strconv.FormatInt(x, 10)
	case int:
		return strconv.Itoa(x)
	default:
		return ""
	}
}

func simTails() (string, string) {
	sim1 := strings.TrimSpace(os.Getenv("SIM1_TAIL"))
	if sim1 == "" {
		sim1 = "1001"
	}
	sim2 := strings.TrimSpace(os.Getenv("SIM2_TAIL"))
	if sim2 == "" {
		sim2 = "2002"
	}
	return sim1, sim2
}

func normalizeSimTail(rawSlot, sender string) string {
	sim1, sim2 := simTails()
	trimmed := strings.TrimSpace(rawSlot)
	upper := strings.ToUpper(trimmed)
	switch {
	case strings.Contains(trimmed, sim1):
		return sim1
	case strings.Contains(trimmed, sim2):
		return sim2
	case strings.Contains(trimmed, "移动") || strings.Contains(upper, "CMCC"):
		return sim1
	case strings.Contains(trimmed, "电信") || strings.Contains(upper, "CTCC"):
		return sim2
	case strings.Contains(upper, "SIM1"):
		return sim1
	case strings.Contains(upper, "SIM2"):
		return sim2
	case sender == "10001":
		return sim2
	default:
		return sim1
	}
}

func (s *service) k40Webhook(w http.ResponseWriter, r *http.Request) {
	if !matches(r.Header.Get("Authorization"), "Bearer "+s.device) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}

	var sender, body, rawTime, rawTS, simSlot, msgGUID string
	const src = "k40"
	var silent bool
	ct := strings.ToLower(r.Header.Get("Content-Type"))
	if strings.Contains(ct, "application/x-www-form-urlencoded") {
		if err := r.ParseForm(); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		sender = firstNonEmpty(r.FormValue("from"), r.FormValue("sender"), r.FormValue("phone"))
		body = firstNonEmpty(r.FormValue("org_content"), r.FormValue("content"), r.FormValue("msg"), r.FormValue("body"))
		rawTime = firstNonEmpty(r.FormValue("receive_time"), r.FormValue("time"))
		rawTS = r.FormValue("timestamp")
		simSlot = firstNonEmpty(r.FormValue("card_slot"), r.FormValue("sim_slot"))
		msgGUID = strings.TrimSpace(r.FormValue("msg_guid"))
		silent = r.FormValue("silent") == "true" || r.FormValue("silent") == "1"
	} else {
		raw, err := io.ReadAll(r.Body)
		if err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		dec := json.NewDecoder(bytes.NewReader(raw))
		dec.UseNumber()
		var payload map[string]any
		if err := dec.Decode(&payload); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		sender = firstNonEmpty(
			stringifyAny(payload["from"]),
			stringifyAny(payload["sender"]),
			stringifyAny(payload["phone"]),
		)
		body = firstNonEmpty(
			stringifyAny(payload["org_content"]),
			stringifyAny(payload["content"]),
			stringifyAny(payload["msg"]),
			stringifyAny(payload["body"]),
		)
		rawTime = firstNonEmpty(
			stringifyAny(payload["receive_time"]),
			stringifyAny(payload["time"]),
		)
		rawTS = stringifyAny(payload["timestamp"])
		simSlot = firstNonEmpty(
			stringifyAny(payload["card_slot"]),
			stringifyAny(payload["sim_slot"]),
		)
		msgGUID = strings.TrimSpace(stringifyAny(payload["msg_guid"]))
		if b, ok := payload["silent"].(bool); ok {
			silent = b
		}
	}
	if runes := []rune(simSlot); len(runes) > 40 {
		simSlot = string(runes[:40])
	}

	if body == "" {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	if sender == "" {
		sender = "未知来源"
	}
	simSlot = normalizeSimTail(simSlot, sender)

	ts := parseK40Timestamp(rawTime, rawTS, time.Now())
	formattedTime := ts.In(cstZone).Format("2006-01-02 15:04:05")
	var fp [32]byte
	if msgGUID != "" {
		fpPayload, _ := json.Marshal(struct {
			Source string `json:"source"`
			GUID   string `json:"guid"`
		}{src, msgGUID})
		fp = sha256.Sum256(fpPayload)
	} else {
		fpPayload, _ := json.Marshal(struct {
			Source  string `json:"source"`
			SimSlot string `json:"sim_slot"`
			Sender  string `json:"sender"`
			Body    string `json:"body"`
			Time    string `json:"time"`
		}{src, simSlot, sender, body, formattedTime})
		fp = sha256.Sum256(fpPayload)
	}

	status := "pending"
	if s.bark == "" || silent || isOutgoingCallBody(body) {
		status = "disabled"
	}
	var id int64
	err := s.db.QueryRowContext(r.Context(),
		"INSERT INTO messages(fingerprint,sender,body,received_at,status,source,sim_slot) VALUES(?,?,?,?,?,?,?) ON CONFLICT(fingerprint) DO NOTHING RETURNING id",
		fp[:], sender, body, ts.Unix(), status, src, simSlot,
	).Scan(&id)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	if status == "pending" {
		s.notifyDelivery()
	}
	if err == nil {
		s.broadcastSMS()
		if !silent {
			s.maybeAlertLowBalance(sender, simSlot, body)
		}
	}

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(map[string]any{
		"code": 200,
		"msg":  "ok",
	})
}

func (s *service) k40Configured() bool {
	return s.frpToken != "" && s.k40Sign != "" && s.k40Base != ""
}

func (s *service) k40Setup(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	pub := s.releasePublicOrigin()
	u, _ := url.Parse(pub)
	host := u.Hostname()
	port := u.Port()
	if port == "" {
		port = "443"
	}
	frpcToml := ""
	if s.frpToken != "" {
		frpcToml = fmt.Sprintf(`serverAddr = "%s"
serverPort = %s
auth.method = "token"
auth.token = "%s"
transport.protocol = "wss"

[[proxies]]
name = "k40-http"
type = "tcp"
localIP = "127.0.0.1"
localPort = 5000
remotePort = 15000`, host, port, s.frpToken)
	}

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"configured":           s.k40Configured(),
		"webhook_url":          pub + "/api/k40/webhook",
		"webhook_header_name":  "Authorization",
		"webhook_header_value": "Bearer " + s.device,
		"webhook_template":     `{"from":"[from]","org_content":"[org_content]","receive_time":"[receive_time]","timestamp":"[timestamp]","card_slot":"[card_slot]"}`,
		"http_port":            5000,
		"http_sign_secret":     s.k40Sign,
		"frpc_toml":            frpcToml,
	})
}

type k40APIResponse struct {
	Code int             `json:"code"`
	Msg  string          `json:"msg"`
	Data json.RawMessage `json:"data"`
}

func (s *service) callK40(ctx context.Context, path string, data any, timeout time.Duration) (*k40APIResponse, error) {
	if s.k40Base == "" {
		return nil, errors.New("服务端尚未配置 K40 远程控制通道")
	}
	reqCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	ts := time.Now().UnixMilli()
	bodyObj := map[string]any{
		"data":      data,
		"timestamp": ts,
		"sign":      signSmsForwarder(s.k40Sign, ts),
	}
	rawBody, err := json.Marshal(bodyObj)
	if err != nil {
		return nil, err
	}

	endpoint := strings.TrimRight(s.k40Base, "/") + path
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, endpoint, bytes.NewReader(rawBody))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json; charset=utf-8")

	resp, err := s.sharedHTTPClient(false).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	respBytes, err := io.ReadAll(io.LimitReader(resp.Body, k40MaxResponse+1))
	if err != nil {
		return nil, err
	}
	if len(respBytes) > k40MaxResponse {
		return nil, errors.New("K40 响应体过大")
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("K40 返回 HTTP %d", resp.StatusCode)
	}
	var parsed k40APIResponse
	if err := json.Unmarshal(respBytes, &parsed); err != nil {
		return nil, errors.New("K40 返回数据格式异常")
	}
	return &parsed, nil
}

func (s *service) k40Battery(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	if !s.k40Configured() {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": false,
			"online":     false,
			"error":      "服务端未配置 K40 FRP 隧道",
		})
		return
	}
	res, err := s.callK40(r.Context(), "/battery/query", map[string]any{}, k40QueryTimeout)
	if err != nil {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": true,
			"online":     false,
			"error":      "K40 暂未连上隧道（请确认 SmsForwarder 的主动控制服务端与 Frpc 均已启动）",
		})
		return
	}
	if res.Code != 200 {
		msg := strings.TrimSpace(res.Msg)
		if msg == "" {
			msg = fmt.Sprintf("K40 拒绝请求（code=%d）", res.Code)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": true,
			"online":     true,
			"error":      msg,
		})
		return
	}
	var data any
	_ = json.Unmarshal(res.Data, &data)
	_ = json.NewEncoder(w).Encode(map[string]any{
		"configured": true,
		"online":     true,
		"data":       data,
	})
}

func (s *service) k40SendSMS(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		PhoneNumbers string `json:"phone_numbers"`
		MsgContent   string `json:"msg_content"`
		SimSlot      int    `json:"sim_slot"`
	}
	if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	phone := strings.TrimSpace(input.PhoneNumbers)
	content := strings.TrimSpace(input.MsgContent)
	slot := input.SimSlot
	if slot == 0 {
		slot = 1
	}
	if phone == "" || len(phone) > 120 || content == "" || len(content) > 1000 || (slot != 1 && slot != 2) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "请输入有效的号码、短信内容和卡槽（1 或 2）"})
		return
	}

	res, err := s.callK40(r.Context(), "/sms/send", map[string]any{
		"sim_slot":      slot,
		"phone_numbers": phone,
		"msg_content":   content,
	}, k40SendSMSTimeout)
	w.Header().Set("Content-Type", "application/json")
	if err != nil {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok":    false,
			"error": "无法连接 K40 发送短信，请确认 Frpc 隧道与主动控制服务端在线",
		})
		return
	}
	if res.Code != 200 {
		w.WriteHeader(http.StatusBadGateway)
		msg := strings.TrimSpace(res.Msg)
		if msg == "" {
			msg = fmt.Sprintf("K40 发信失败（code=%d）", res.Code)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": msg})
		return
	}
	_ = json.NewEncoder(w).Encode(map[string]any{
		"ok":  true,
		"msg": firstNonEmpty(res.Msg, "已提交 K40 发送"),
	})
}

func (s *service) k40Calls(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	if !s.k40Configured() {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "服务端未配置 K40 FRP 隧道"})
		return
	}
	res, err := s.callK40(r.Context(), "/call/query", map[string]any{
		"type":      0,
		"page_num":  1,
		"page_size": 15,
	}, k40QueryTimeout)
	if err != nil {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "K40 暂未连上隧道"})
		return
	}
	if res.Code != 200 {
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": firstNonEmpty(res.Msg, "读取通话记录失败")})
		return
	}
	var data any
	_ = json.Unmarshal(res.Data, &data)
	_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "data": data})
}

var reMACAddress = regexp.MustCompile(`^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$`)

func (s *service) k40Config(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	if !s.k40Configured() {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": false,
			"online":     false,
			"error":      "服务端未配置 K40 FRP 隧道",
		})
		return
	}
	res, err := s.callK40(r.Context(), "/config/query", map[string]any{}, k40QueryTimeout)
	if err != nil {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": true,
			"online":     false,
			"error":      "K40 暂未连上隧道",
		})
		return
	}
	if res.Code != 200 {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": true,
			"online":     true,
			"error":      firstNonEmpty(res.Msg, fmt.Sprintf("K40 拒绝请求（code=%d）", res.Code)),
		})
		return
	}
	var raw struct {
		VersionName  string `json:"version_name"`
		VersionCode  int    `json:"version_code"`
		BatteryQuery bool   `json:"enable_api_battery_query"`
		CallQuery    bool   `json:"enable_api_call_query"`
		Clone        bool   `json:"enable_api_clone"`
		ContactAdd   bool   `json:"enable_api_contact_add"`
		ContactQuery bool   `json:"enable_api_contact_query"`
		Location     bool   `json:"enable_api_location"`
		SMSQuery     bool   `json:"enable_api_sms_query"`
		SMSSend      bool   `json:"enable_api_sms_send"`
		WOL          bool   `json:"enable_api_wol"`
		SimInfoList  map[string]struct {
			CarrierName    string `json:"carrier_name"`
			CountryISO     string `json:"country_iso"`
			SimSlotIndex   int    `json:"sim_slot_index"`
			SubscriptionID int    `json:"subscription_id"`
		} `json:"sim_info_list"`
	}
	if err := json.Unmarshal(res.Data, &raw); err != nil {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"configured": true,
			"online":     true,
			"error":      "K40 配置格式异常",
		})
		return
	}
	type simOut struct {
		Slot           int    `json:"slot"`
		CarrierName    string `json:"carrier_name"`
		CountryISO     string `json:"country_iso"`
		SubscriptionID int    `json:"subscription_id"`
	}
	sims := make([]simOut, 0, len(raw.SimInfoList))
	for _, v := range raw.SimInfoList {
		sims = append(sims, simOut{
			Slot:           v.SimSlotIndex + 1,
			CarrierName:    v.CarrierName,
			CountryISO:     v.CountryISO,
			SubscriptionID: v.SubscriptionID,
		})
	}
	sort.Slice(sims, func(i, j int) bool { return sims[i].Slot < sims[j].Slot })

	_ = json.NewEncoder(w).Encode(map[string]any{
		"configured":   true,
		"online":       true,
		"version_name": raw.VersionName,
		"version_code": raw.VersionCode,
		"capabilities": map[string]bool{
			"battery_query": raw.BatteryQuery,
			"call_query":    raw.CallQuery,
			"clone":         raw.Clone,
			"contact_add":   raw.ContactAdd,
			"contact_query": raw.ContactQuery,
			"location":      raw.Location,
			"sms_query":     raw.SMSQuery,
			"sms_send":      raw.SMSSend,
			"wol":           raw.WOL,
		},
		"sims": sims,
	})
}

func (s *service) k40WOL(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	if !s.k40Configured() {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "服务端未配置 K40 FRP 隧道"})
		return
	}
	var input struct {
		MAC  string `json:"mac"`
		IP   string `json:"ip"`
		Port int    `json:"port"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&input); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "请求格式错误"})
		return
	}
	mac := strings.ToUpper(strings.ReplaceAll(strings.TrimSpace(input.MAC), "-", ":"))
	if !reMACAddress.MatchString(mac) {
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "请输入有效的 MAC 地址（如 AA:BB:CC:DD:EE:FF）"})
		return
	}
	ip := strings.TrimSpace(input.IP)
	if ip != "" && net.ParseIP(ip) == nil {
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "请输入有效的 IP 地址"})
		return
	}
	port := input.Port
	if port == 0 {
		port = 9
	}
	if port < 1 || port > 65535 {
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "端口必须在 1–65535 之间"})
		return
	}
	payload := map[string]any{"mac": mac, "port": strconv.Itoa(port)}
	if ip != "" {
		payload["ip"] = ip
	}
	res, err := s.callK40(r.Context(), "/wol/send", payload, k40QueryTimeout)
	if err != nil {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": "K40 暂未连上隧道"})
		return
	}
	if res.Code != 200 {
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": firstNonEmpty(res.Msg, "发送唤醒包失败")})
		return
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "msg": firstNonEmpty(res.Msg, "已发送 WoL 魔术包")})
}
