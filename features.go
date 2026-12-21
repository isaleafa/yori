package main

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const appDeepLinkURL = "smsstation://open"

var (
	reSignature   = regexp.MustCompile(`^\s*[【\[]([^】\]]{2,16})[】\]]`)
	reStripSig    = regexp.MustCompile(`[【\[][^】\]]{1,24}[】\]]`)
	rePrefixedOTP = regexp.MustCompile(`(?i)\b(?:G|FB|MS|WA|TG|X)-([0-9]{4,8})\b`)
	reOTPBefore   = regexp.MustCompile(`(?i)(?:验证码|验证密码|校验码|动态码|动态密码|确认码|安全码|登录码|认证码|认证密码|随机码|随机密码|短信密码|一次性密码|激活码|授权码|verification\s*code|security\s*code|account\s*code|passcode|one[- ]?time\s*(?:pass)?code|otp|\bpin\b|code\s*(?:is)?)[^0-9]{0,20}([0-9]{4,8})(?:[^0-9]|$)`)
	reOTPHash     = regexp.MustCompile(`(?:#|＃)\s*([0-9]{4,8})(?:[^0-9]|$)`)
	reOTPAfter    = regexp.MustCompile(`(?i)(?:^|[^0-9])([0-9]{4,8})[^0-9]{1,24}(?:是|为)?\s*(?:您|你)?(?:的)?(?:\s*[A-Za-z0-9\p{Han}]{0,14})?\s*(?:验证码|验证密码|校验码|动态码|动态密码|确认码|安全码|登录码|认证码|认证密码|随机码|一次性密码|verification\s*code|passcode|otp)`)
	rePickupShelf = regexp.MustCompile(`(?:取件码|取货码|提货码|开箱码|领取码|凭码|可凭|请凭|凭|货架号?)[：:为是\s]*([A-Za-z0-9]{1,4}(?:-[A-Za-z0-9]{1,5}){1,2})(?:[^A-Za-z0-9-]|$)`)
	rePickupNum   = regexp.MustCompile(`(?:取件码|取货码|提货码|开箱码|领取码|凭码)[：:为是\s]*([0-9]{4,8})(?:[^0-9]|$)`)
	rePickupPlace = regexp.MustCompile(`(?:已到|已到达|已放入|已存至|送至|到)([^，,。；;！!\n]{2,22}(?:合作点|驿站|快递柜|代收点|自提点|自提柜|丰巢柜?))`)
	reDigits      = regexp.MustCompile(`\d+`)
	reBalanceYuan = regexp.MustCompile(`余额(?:为|是)?[：:]?(-?\d+(?:\.\d+)?)元`)
)

func isOutgoingCallBody(body string) bool {
	return strings.Contains(body, "去电拨出") || strings.Contains(body, "去电挂机")
}

func isMissedCallBody(body string) bool {
	return strings.Contains(body, "未接来电")
}

func extractSMSSignature(body string) string {
	if m := reSignature.FindStringSubmatch(body); len(m) > 1 {
		return strings.TrimSpace(m[1])
	}
	return ""
}

func extractSMSCode(body string) string {
	cleaned := reStripSig.ReplaceAllString(body, " ")
	for _, re := range []*regexp.Regexp{rePrefixedOTP, reOTPBefore, reOTPHash, reOTPAfter} {
		if m := re.FindStringSubmatch(cleaned); len(m) > 1 {
			return m[1]
		}
	}
	return ""
}

func extractSMSPickup(body string) (code, subtitle string) {
	ctxOK := false
	for _, kw := range []string{"快递", "包裹", "快件", "驿站", "驿小哥", "菜鸟", "丰巢", "兔喜", "妈妈驿站", "速递易", "合作点", "代收点", "自提", "取件", "取货", "提货", "快递柜"} {
		if strings.Contains(body, kw) {
			ctxOK = true
			break
		}
	}
	if !ctxOK {
		return "", ""
	}
	if m := rePickupShelf.FindStringSubmatch(body); len(m) > 1 {
		code = m[1]
	} else if m := rePickupNum.FindStringSubmatch(body); len(m) > 1 {
		code = m[1]
	}
	if code == "" {
		return "", ""
	}
	carrier := ""
	lower := strings.ToLower(body)
	for _, c := range []string{"顺丰", "京东", "中通", "圆通", "申通", "韵达", "极兔", "邮政", "EMS", "德邦", "丹鸟", "跨越"} {
		if strings.Contains(lower, strings.ToLower(c)) {
			carrier = c
			break
		}
	}
	place := ""
	if m := rePickupPlace.FindStringSubmatch(body); len(m) > 1 {
		place = strings.TrimSpace(m[1])
	}
	if place == "" {
		place = extractSMSSignature(body)
	}
	parts := make([]string, 0, 2)
	if carrier != "" {
		parts = append(parts, carrier)
	}
	if place != "" {
		parts = append(parts, place)
	}
	if len(parts) == 0 {
		return code, "快递取件"
	}
	return code, strings.Join(parts, " · ")
}

func validBarkKey(key string) bool {
	n := len(key)
	return n == 16 || n == 24 || n == 32
}

func encryptBarkPayload(plain []byte, key string) (ciphertextB64, ivASCII string, err error) {
	block, err := aes.NewCipher([]byte(key))
	if err != nil {
		return "", "", err
	}
	var rawIV [8]byte
	if _, err := rand.Read(rawIV[:]); err != nil {
		return "", "", err
	}
	ivASCII = hex.EncodeToString(rawIV[:]) // 16 printable ASCII chars as expected by Bark app
	padLen := aes.BlockSize - (len(plain) % aes.BlockSize)
	padded := make([]byte, len(plain)+padLen)
	copy(padded, plain)
	for i := len(plain); i < len(padded); i++ {
		padded[i] = byte(padLen)
	}
	out := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, []byte(ivASCII)).CryptBlocks(out, padded)
	return base64.StdEncoding.EncodeToString(out), ivASCII, nil
}

func (s *service) buildBarkFields(job *deliveryJob, encrypted bool) map[string]string {
	sim1, sim2 := simTails()
	title := "Yori"
	group := "SMS"
	switch {
	case strings.Contains(job.simSlot, sim1):
		title = "尾号 " + sim1
		group = sim1
	case strings.Contains(job.simSlot, sim2):
		title = "尾号 " + sim2
		group = sim2
	case job.source == "k40":
		title = "尾号 " + sim1
		group = sim1
	}

	fields := map[string]string{
		"title": title,
		"body":  "收到一条新短信",
		"group": group,
		"url":   appDeepLinkURL,
	}

	if isCallReminderBody(job.body) {
		caller := strings.TrimSpace(job.sender)
		if caller == "" {
			caller = "未知号码"
		}
		if isMissedCallBody(job.body) {
			fields["title"] = title + " 未接来电"
			fields["level"] = "passive"
			if encrypted {
				fields["body"] = "来电号码：" + caller
				fields["copy"] = caller
			} else {
				fields["body"] = "收到一条未接来电"
			}
			return fields
		}
		fields["title"] = "📞 " + title + " 来电"
		fields["level"] = "timeSensitive"
		fields["sound"] = "bell"
		if encrypted {
			fields["body"] = "来电号码：" + caller
			fields["copy"] = caller
		} else {
			fields["body"] = "收到一个来电"
		}
		return fields
	}

	sig := extractSMSSignature(job.body)
	if code, sub := extractSMSPickup(job.body); code != "" {
		fields["title"] = "📦 " + title + " · 取件"
		if encrypted {
			fields["body"] = code + " · " + sub
			fields["copy"] = code
		} else {
			fields["body"] = "收到一条取件通知"
		}
		return fields
	}

	if otp := extractSMSCode(job.body); otp != "" {
		prefix := ""
		if sig != "" {
			prefix = "【" + sig + "】"
		}
		if encrypted {
			fields["body"] = prefix + "验证码：" + otp
			fields["copy"] = otp
		} else {
			fields["body"] = prefix + "收到一条验证码"
		}
		return fields
	}

	if encrypted {
		trimmed := strings.TrimSpace(strings.ReplaceAll(job.body, "\n", " "))
		runes := []rune(trimmed)
		if len(runes) > 72 {
			trimmed = string(runes[:72]) + "…"
		}
		if trimmed != "" {
			fields["body"] = trimmed
		}
	} else if sig != "" {
		fields["body"] = "【" + sig + "】收到一条新短信"
	}
	return fields
}

func (s *service) sendBarkFields(ctx context.Context, fields map[string]string) error {
	if s.bark == "" {
		return nil
	}
	var payload []byte
	if validBarkKey(s.barkKey) {
		inner, err := json.Marshal(fields)
		if err != nil {
			return err
		}
		ct, iv, err := encryptBarkPayload(inner, s.barkKey)
		if err != nil {
			return err
		}
		payload, _ = json.Marshal(map[string]string{
			"device_key": s.bark,
			"ciphertext": ct,
			"iv":         iv,
		})
	} else {
		wire := make(map[string]string, len(fields)+1)
		for k, v := range fields {
			wire[k] = v
		}
		wire["device_key"] = s.bark
		payload, _ = json.Marshal(wire)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.endpoint, bytes.NewReader(payload))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.sharedHTTPClient(false).Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 8193))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK || len(body) > 8192 {
		return fmt.Errorf("bark status %d", resp.StatusCode)
	}
	var result struct{ Code int }
	if json.Unmarshal(body, &result) != nil || result.Code != http.StatusOK {
		return fmt.Errorf("bark rejected")
	}
	return nil
}

func (s *service) markPickedUp(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		ID       int64 `json:"id"`
		PickedUp bool  `json:"picked_up"`
	}
	if json.NewDecoder(r.Body).Decode(&input) != nil || input.ID <= 0 {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	val := 0
	if input.PickedUp {
		val = 1
	}
	var err error
	if input.PickedUp {
		_, err = s.db.ExecContext(r.Context(), "UPDATE messages SET is_picked_up=1, is_read=1 WHERE id=?", input.ID)
	} else {
		_, err = s.db.ExecContext(r.Context(), "UPDATE messages SET is_picked_up=? WHERE id=?", val, input.ID)
	}
	if err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	s.broadcastSMS()
	w.WriteHeader(http.StatusNoContent)
}

func (s *service) deleteMessages(w http.ResponseWriter, r *http.Request) {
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
	query := "DELETE FROM messages WHERE id IN (?" + strings.Repeat(",?", len(ids)-1) + ")"
	args := make([]any, 0, len(ids))
	for _, id := range ids {
		args = append(args, id)
	}
	if _, err := s.db.ExecContext(r.Context(), query, args...); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	s.broadcastSMS()
	w.WriteHeader(http.StatusNoContent)
}

func parseBatteryPercent(raw string) (int, bool) {
	m := reDigits.FindString(raw)
	if m == "" {
		return 0, false
	}
	v, err := strconv.Atoi(m)
	if err != nil || v < 0 || v > 100 {
		return 0, false
	}
	return v, true
}

func isBatteryCharging(status, plugged string) bool {
	p := strings.TrimSpace(plugged)
	if p != "" && p != "无" && !strings.Contains(p, "未") {
		return true
	}
	s := strings.TrimSpace(status)
	if strings.Contains(s, "未") || strings.Contains(s, "不") || strings.Contains(s, "放电") {
		return false
	}
	return strings.Contains(s, "充电") || strings.Contains(s, "充满")
}

func (s *service) startK40Monitor(ctx context.Context) {
	if !s.k40Configured() || s.bark == "" {
		return
	}
	go func() {
		// Wait briefly after startup before first check.
		select {
		case <-ctx.Done():
			return
		case <-time.After(2 * time.Minute):
		}
		ticker := time.NewTicker(5 * time.Minute)
		defer ticker.Stop()

		consecutiveFails := 0
		offlineAlerted := false
		lowBatteryAlerted := false

		checkOnce := func() {
			res, err := s.callK40(ctx, "/battery/query", map[string]any{}, k40QueryTimeout)
			if err != nil || res.Code != 200 {
				consecutiveFails++
				if consecutiveFails >= 2 && !offlineAlerted {
					offlineAlerted = true
					s.enqueueBark(map[string]string{
						"title": "⚠️ 红米 K40 离线",
						"body":  "已连续 10 分钟无法连接 K40 隧道，请检查电源、Wi-Fi 或 SmsForwarder。",
						"group": "Alert",
						"level": "timeSensitive",
						"url":   appDeepLinkURL,
					})
				}
				return
			}
			consecutiveFails = 0
			if offlineAlerted {
				offlineAlerted = false
				s.enqueueBark(map[string]string{
					"title": "✅ 红米 K40 已恢复在线",
					"body":  "短信与来电转发隧道已重新连接。",
					"group": "Alert",
					"url":   appDeepLinkURL,
				})
			}

			var info struct {
				Level   string `json:"level"`
				Status  string `json:"status"`
				Plugged string `json:"plugged"`
			}
			if json.Unmarshal(res.Data, &info) != nil {
				return
			}
			pct, ok := parseBatteryPercent(info.Level)
			if !ok {
				return
			}
			charging := isBatteryCharging(info.Status, info.Plugged)
			if !charging && pct <= 20 && !lowBatteryAlerted {
				lowBatteryAlerted = true
				s.enqueueBark(map[string]string{
					"title": "🔋 红米 K40 电量低",
					"body":  fmt.Sprintf("当前电量 %d%% 且未充电，请检查电源线。", pct),
					"group": "Alert",
					"level": "timeSensitive",
					"url":   appDeepLinkURL,
				})
			} else if charging || pct >= 35 {
				lowBatteryAlerted = false
			}
		}

		for {
			checkOnce()
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
}

const (
	dailyUsageScheduleKey        = "daily_usage_schedule"
	defaultDailyUsageHour        = 8
	defaultDailyUsageMinute      = 30
	dailyUsageTriggerWindowMins  = 5
)

type dailyUsageSchedule struct {
	Enabled     bool   `json:"enabled"`
	Hour        int    `json:"hour"`
	Minute      int    `json:"minute"`
	LastRunDate string `json:"last_run_date,omitempty"`
}

func defaultDailyUsageSchedule() dailyUsageSchedule {
	return dailyUsageSchedule{
		Enabled: true,
		Hour:    defaultDailyUsageHour,
		Minute:  defaultDailyUsageMinute,
	}
}

func (s *service) loadDailyUsageSchedule(ctx context.Context) dailyUsageSchedule {
	cfg := defaultDailyUsageSchedule()
	if s.db == nil {
		return cfg
	}
	var raw string
	if err := s.db.QueryRowContext(ctx, `SELECT value FROM app_settings WHERE key = ?`, dailyUsageScheduleKey).Scan(&raw); err != nil {
		return cfg
	}
	var parsed dailyUsageSchedule
	if err := json.Unmarshal([]byte(raw), &parsed); err != nil {
		return cfg
	}
	if parsed.Hour < 0 || parsed.Hour > 23 || parsed.Minute < 0 || parsed.Minute > 59 {
		return cfg
	}
	return parsed
}

func (s *service) saveDailyUsageSchedule(ctx context.Context, cfg dailyUsageSchedule) error {
	raw, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	_, err = s.db.ExecContext(ctx,
		`INSERT INTO app_settings(key, value) VALUES(?, ?)
		 ON CONFLICT(key) DO UPDATE SET value = excluded.value`,
		dailyUsageScheduleKey, string(raw),
	)
	return err
}

func shouldRunDailyUsageQuery(now time.Time, cfg dailyUsageSchedule) (bool, string) {
	if !cfg.Enabled || cfg.Hour < 0 || cfg.Hour > 23 || cfg.Minute < 0 || cfg.Minute > 59 {
		return false, ""
	}
	cst := now.In(cstZone)
	today := cst.Format("2006-01-02")
	if cfg.LastRunDate == today {
		return false, today
	}
	nowMin := cst.Hour()*60 + cst.Minute()
	targetMin := cfg.Hour*60 + cfg.Minute
	diff := nowMin - targetMin
	if diff >= 0 && diff < dailyUsageTriggerWindowMins {
		return true, today
	}
	return false, today
}

func (s *service) handleUsageScheduleGet(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	writeJSON(w, http.StatusOK, s.loadDailyUsageSchedule(r.Context()))
}

func (s *service) handleUsageScheduleSet(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var input struct {
		Enabled *bool `json:"enabled"`
		Hour    *int  `json:"hour"`
		Minute  *int  `json:"minute"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&input); err != nil {
		writeJSONError(w, http.StatusBadRequest, "参数格式错误")
		return
	}
	s.usageSchedMu.Lock()
	cfg := s.loadDailyUsageSchedule(r.Context())
	if input.Enabled != nil {
		cfg.Enabled = *input.Enabled
	}
	if input.Hour != nil {
		if *input.Hour < 0 || *input.Hour > 23 {
			s.usageSchedMu.Unlock()
			writeJSONError(w, http.StatusBadRequest, "小时需在 0–23 之间")
			return
		}
		cfg.Hour = *input.Hour
	}
	if input.Minute != nil {
		if *input.Minute < 0 || *input.Minute > 59 {
			s.usageSchedMu.Unlock()
			writeJSONError(w, http.StatusBadRequest, "分钟需在 0–59 之间")
			return
		}
		cfg.Minute = *input.Minute
	}
	// If user moved today's schedule to a future time today, allow it to run at the new time.
	cst := time.Now().In(cstZone)
	today := cst.Format("2006-01-02")
	if cfg.LastRunDate == today && cst.Hour()*60+cst.Minute() < cfg.Hour*60+cfg.Minute {
		cfg.LastRunDate = ""
	}
	err := s.saveDailyUsageSchedule(r.Context(), cfg)
	s.usageSchedMu.Unlock()
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, "保存定时查询配置失败")
		return
	}
	writeJSON(w, http.StatusOK, cfg)
}

func (s *service) runDailyUsageQueryStep(ctx context.Context, now time.Time, sentToday map[string]bool, sentDate *string, pause time.Duration) bool {
	s.usageSchedMu.Lock()
	cfg := s.loadDailyUsageSchedule(ctx)
	s.usageSchedMu.Unlock()

	due, today := shouldRunDailyUsageQuery(now, cfg)
	if !due {
		return false
	}
	if *sentDate != today {
		clear(sentToday)
		*sentDate = today
	}

	slot1, slot2 := 1, 2
	if strings.TrimSpace(os.Getenv("K40_SLOTS_SWAPPED")) == "1" {
		slot1, slot2 = 2, 1
	}
	queries := []struct {
		slot int
		to   string
		body string
	}{
		{slot1, "10086", "CXLL"},
		{slot1, "10086", "YE"},
		{slot2, "10001", "108"},
		{slot2, "10001", "102"},
	}

	allOK := true
	for i, q := range queries {
		if ctx.Err() != nil {
			return false
		}
		key := fmt.Sprintf("%d:%s:%s", q.slot, q.to, q.body)
		if sentToday[key] {
			continue
		}
		res, err := s.callK40(ctx, "/sms/send", map[string]any{
			"sim_slot":      q.slot,
			"phone_numbers": q.to,
			"msg_content":   q.body,
		}, k40SendSMSTimeout)
		if err != nil || res == nil || res.Code != 200 {
			allOK = false
			log.Printf("daily usage query slot=%d to=%s failed: err=%v", q.slot, q.to, err)
		} else {
			sentToday[key] = true
		}
		if pause > 0 && i < len(queries)-1 {
			select {
			case <-ctx.Done():
				return false
			case <-time.After(pause):
			}
		}
	}

	if allOK && ctx.Err() == nil {
		s.usageSchedMu.Lock()
		latest := s.loadDailyUsageSchedule(ctx)
		latest.LastRunDate = today
		if err := s.saveDailyUsageSchedule(ctx, latest); err != nil {
			log.Printf("save daily usage schedule run date failed: %v", err)
		}
		s.usageSchedMu.Unlock()
		return true
	}
	return false
}

func (s *service) startDailyUsageQuery(ctx context.Context) {
	if !s.k40Configured() {
		return
	}
	go func() {
		ticker := time.NewTicker(time.Minute)
		defer ticker.Stop()
		sentToday := map[string]bool{}
		sentDate := ""
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-ticker.C:
				s.runDailyUsageQueryStep(ctx, now, sentToday, &sentDate, 3*time.Second)
			}
		}
	}()
}

func (s *service) maybeAlertLowBalance(sender, simSlot, body string) {
	if s.bark == "" {
		return
	}
	cleanSender := strings.TrimPrefix(strings.TrimSpace(sender), "+86")
	if cleanSender != "10086" && cleanSender != "10001" && cleanSender != "10010" {
		return
	}
	m := reBalanceYuan.FindStringSubmatch(strings.ReplaceAll(body, " ", ""))
	if len(m) < 2 {
		return
	}
	val, err := strconv.ParseFloat(m[1], 64)
	if err != nil || val >= 10.0 {
		return
	}
	today := time.Now().In(cstZone).Format("2006-01-02")
	key := simSlot + ":" + today
	s.lowBalMu.Lock()
	if s.lowBalAlerted == nil {
		s.lowBalAlerted = map[string]bool{}
	}
	for alertedKey := range s.lowBalAlerted {
		if !strings.HasSuffix(alertedKey, ":"+today) {
			delete(s.lowBalAlerted, alertedKey)
		}
	}
	if s.lowBalAlerted[key] {
		s.lowBalMu.Unlock()
		return
	}
	s.lowBalAlerted[key] = true
	s.lowBalMu.Unlock()

	alertBody := "当前余额偏低，请打开 Yori 查看详情。"
	if validBarkKey(s.barkKey) {
		alertBody = fmt.Sprintf("当前余额 %.2f 元，请注意及时充值。", val)
	}
	s.enqueueBark(map[string]string{
		"title": fmt.Sprintf("💳 尾号 %s 余额不足", simSlot),
		"body":  alertBody,
		"group": "Alert",
		"url":   appDeepLinkURL,
	})
}
