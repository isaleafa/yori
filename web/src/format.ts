const FULL_DATE_FORMATTER = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric',
  month: 'long',
  day: 'numeric',
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
})

const TIME_FORMATTER = new Intl.DateTimeFormat('zh-CN', {
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
})

function pad(value: number): string {
  return String(value).padStart(2, '0')
}

function isSameDay(left: Date, right: Date): boolean {
  return (
    left.getFullYear() === right.getFullYear() &&
    left.getMonth() === right.getMonth() &&
    left.getDate() === right.getDate()
  )
}

export function formatReceivedAt(unixSeconds: number): string {
  const date = new Date(unixSeconds * 1000)
  if (Number.isNaN(date.getTime())) return '时间未知'

  const now = new Date()
  const time = TIME_FORMATTER.format(date)

  if (isSameDay(date, now)) return `今天 ${time}`

  const yesterday = new Date(now)
  yesterday.setDate(now.getDate() - 1)
  if (isSameDay(date, yesterday)) return `昨天 ${time}`

  if (date.getFullYear() === now.getFullYear()) {
    return `${date.getMonth() + 1}月${date.getDate()}日 ${time}`
  }

  return `${date.getFullYear()}年${date.getMonth() + 1}月${date.getDate()}日 ${time}`
}

export function formatFullDate(unixSeconds: number): string {
  const date = new Date(unixSeconds * 1000)
  if (Number.isNaN(date.getTime())) return '时间未知'
  return FULL_DATE_FORMATTER.format(date)
}

export function formatClockTime(date: Date): string {
  return `${pad(date.getHours())}:${pad(date.getMinutes())}`
}

export function formatBytes(size: number): string {
  if (!Number.isFinite(size) || size < 0) return '0 B'
  if (size < 1024) return `${size} B`
  if (size < 1024 * 1024) return `${(size / 1024).toFixed(1)} KB`
  return `${(size / (1024 * 1024)).toFixed(2)} MB`
}

export function toIsoDate(unixSeconds: number): string {
  const date = new Date(unixSeconds * 1000)
  return Number.isNaN(date.getTime()) ? '' : date.toISOString()
}

export function extractVerificationCode(body: string): string | null {
  // 0. Strip leading/trailing Chinese signature brackets 【...】 to avoid picking numbers inside signatures.
  const cleaned = body.replace(/[【\[][^】\]]{1,24}[】\]]/g, ' ')

  // 1. Common prefixed codes (e.g. Google G-878010, Facebook FB-123456)
  const prefixed = cleaned.match(/\b(?:G|FB|MS|WA|TG|X)-(\d{4,8})\b/i)
  if (prefixed?.[1]) return prefixed[1]

  // 2. Keyword before code (covers 验证码/验证密码/动态密码/随机码/一次性密码/Apple Account Code/OTP/PIN)
  const keywordBefore = cleaned.match(
    /(?:验证码|验证密码|校验码|动态码|动态密码|确认码|安全码|登录码|认证码|认证密码|随机码|随机密码|短信密码|一次性密码|激活码|授权码|verification\s*code|security\s*code|account\s*code|passcode|one[- ]?time\s*(?:pass)?code|otp|\bpin\b|code\s*(?:is)?)(?:[^\d]{0,20})(\d{4,8})(?!\d)/i,
  )
  if (keywordBefore?.[1]) return keywordBefore[1]

  // 3. Hash code (#123456 or ＃123456)
  const hashCode = cleaned.match(/(?:#|＃)\s*(\d{4,8})(?!\d)/)
  if (hashCode?.[1]) return hashCode[1]

  // 4. Code before keyword (e.g. "878010 是您的 Google 验证码", "123456为您的登录验证密码")
  const keywordAfter = cleaned.match(
    /(?:^|[^\d])(\d{4,8})(?!\d)[^\d]{0,24}(?:是|为)?\s*(?:您|你)?(?:的)?(?:\s*[A-Za-z0-9\u4e00-\u9fa5]{0,14})?\s*(?:验证码|验证密码|校验码|动态码|动态密码|确认码|安全码|登录码|认证码|认证密码|随机码|一次性密码|verification\s*code|passcode|otp)/i,
  )
  if (keywordAfter?.[1]) return keywordAfter[1]

  // 5. Fallback: explicit OTP context + single remaining 4-8 digit numeric candidate (excluding years/dates/durations)
  const hasCodeContext = /验证|校验|动态码|动态密码|确认码|安全码|随机码|verification\s*code|passcode|\botp\b/i.test(cleaned)
  if (!hasCodeContext) return null

  const stripped = cleaned
    .replace(/\b20\d{2}[-/年]\d{1,2}(?:[-/月]\d{1,2})?/g, ' ')
    .replace(/\d{1,2}:\d{2}(?::\d{2})?/g, ' ')
    .replace(/\b\d+\s*(?:分钟|小时|秒|min|minutes|hrs?)\b/gi, ' ')
    .replace(/(?:\+?86)?1[3-9]\d{9}\b/g, ' ')
    .replace(/\b10\d{3,}\b/g, ' ')

  const candidates: string[] = []
  for (const match of stripped.matchAll(/(?:^|[^\d])(\d{4,8})(?!\d)/g)) {
    const val = match[1]
    if (!val) continue
    if (/^20\d{2}$/.test(val)) continue
    candidates.push(val)
  }
  const uniqueCandidates = [...new Set(candidates)]
  return uniqueCandidates.length === 1 ? uniqueCandidates[0] : null
}

export function isCallReminder(body: string): boolean {
  return (
    body.includes('来电提醒') ||
    body.includes('通话类型') ||
    body.includes('通话时间') ||
    body.includes('未接来电')
  )
}

export function isOutgoingCall(body: string): boolean {
  return body.includes('去电拨出') || body.includes('去电挂机')
}

const CARRIER_SENDERS = new Set(['10086', '10001', '10010', '10000', '10086100', '1008611', '1008600'])

export function isCarrierServiceMessage(sender: string, body: string): boolean {
  const normalized = sender.replace(/^\+?86/, '').trim()
  if (!CARRIER_SENDERS.has(normalized)) return false
  // Keep carrier OTP / verification messages in the main inbox so user never misses them.
  if (extractVerificationCode(body)) return false
  return true
}

export interface PickupInfo {
  code: string
  station: string | null
  carrier: string | null
  place: string | null
  subtitle: string
}

export function extractSignature(body: string): string | null {
  const match = body.match(/^\s*[【\[]([^】\]]{2,16})[】\]]/)
  const name = match?.[1]?.trim()
  return name ? name : null
}

export function displaySender(sender: string, body: string): string {
  const sig = extractSignature(body)
  if (sig && (sender.startsWith('106') || sender.length >= 11)) {
    return sig
  }
  return sender || '未知发送方'
}

const PICKUP_CONTEXT_KEYWORDS = [
  '快递',
  '包裹',
  '快件',
  '驿站',
  '驿小哥',
  '菜鸟',
  '丰巢',
  '兔喜',
  '妈妈驿站',
  '速递易',
  '合作点',
  '代收点',
  '自提',
  '取件',
  '取货',
  '提货',
  '快递柜',
]

const PICKUP_ACTION_KEYWORDS = [
  '取件码',
  '取货码',
  '提货码',
  '开箱码',
  '领取码',
  '凭码',
  '可凭',
  '凭',
  '货架',
  '取件',
  '领取',
  '自提',
]

const PICKUP_CARRIERS = [
  '顺丰',
  '京东',
  '中通',
  '圆通',
  '申通',
  '韵达',
  '极兔',
  '邮政',
  'EMS',
  '德邦',
  '丹鸟',
  '跨越',
]

export function extractPickupInfo(body: string): PickupInfo | null {
  if (!PICKUP_CONTEXT_KEYWORDS.some((kw) => body.includes(kw))) return null
  if (!PICKUP_ACTION_KEYWORDS.some((kw) => body.includes(kw))) return null

  let code: string | null = null
  const m1 = body.match(
    /(?:取件码|取货码|提货码|开箱码|领取码|凭码|可凭|请凭|凭|货架号?)[：:为是\s]*([A-Za-z0-9]{1,4}(?:-[A-Za-z0-9]{1,5}){1,2})(?![A-Za-z0-9-])/,
  )
  if (m1?.[1]) {
    code = m1[1]
  } else {
    const m2 = body.match(
      /(?:取件码|取货码|提货码|开箱码|领取码|凭码)[：:为是\s]*([0-9]{4,8})(?![0-9])/,
    )
    if (m2?.[1]) {
      code = m2[1]
    } else {
      const m3 = body.match(/(?:可凭|请凭|凭)[：:\s]*([0-9]{4,8})(?=\s*(?:到店|取件|取货|领取|开箱))/)
      if (m3?.[1]) {
        code = m3[1]
      } else {
        const m4 = body.match(/(?:^|[^A-Za-z0-9-])([A-Za-z0-9]{1,3}-[0-9]{1,3}-[0-9]{2,5})(?![A-Za-z0-9-])/)
        if (m4?.[1]) code = m4[1]
      }
    }
  }

  if (!code) return null

  const lower = body.toLowerCase()
  const carrier = PICKUP_CARRIERS.find((c) => lower.includes(c.toLowerCase())) ?? null
  const placeMatch = body.match(
    /(?:已到|已到达|已放入|已存至|送至|到)([^，,。；;！!\n]{2,22}(?:合作点|驿站|快递柜|代收点|自提点|自提柜|丰巢柜?))/,
  )
  const place = placeMatch?.[1]?.trim() || null
  const station = extractSignature(body)
  const parts = [carrier, place ?? station].filter((v): v is string => Boolean(v && v.trim()))
  return {
    code,
    station,
    carrier,
    place,
    subtitle: parts.length > 0 ? parts.join(' · ') : '快递取件',
  }
}

export interface BodySegment {
  text: string
  href?: string
}

const BODY_LINK_RE =
  /(?:https?:\/\/[^\s\u4e00-\u9fff<>"'‘’“”（）【】《》，。；！？、]+|(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:cn|com|net|org|co|cc|me|io|im|tv|hk|tw|app|xyz|vip|top|icu|shop|gov|edu|site|link|work|club|info|biz|la|gg|to|ly|gl|be|in|jp|uk|de|fr)(?:\.[a-z]{2})?(?:\/[A-Za-z0-9._~:/?#[\]@!$&'()*+,;=%-]*)?)/gi

export function splitBodyWithLinks(body: string): BodySegment[] {
  if (!body) return [{ text: '（空白短信）' }]
  const segments: BodySegment[] = []
  let lastIndex = 0
  BODY_LINK_RE.lastIndex = 0
  let match: RegExpExecArray | null
  while ((match = BODY_LINK_RE.exec(body)) !== null) {
    const start = match.index
    if (start > 0 && /[@/._A-Za-z0-9-]/.test(body[start - 1])) {
      continue
    }
    let raw = match[0]
    while (raw.length > 0 && /[.,;:!?)\]}]/.test(raw[raw.length - 1])) {
      raw = raw.slice(0, -1)
    }
    if (!raw) continue
    const lower = raw.toLowerCase()
    const hasScheme = lower.startsWith('http://') || lower.startsWith('https://')
    if (!hasScheme && !lower.startsWith('www.') && !raw.includes('/')) {
      continue
    }
    if (start > lastIndex) {
      segments.push({ text: body.slice(lastIndex, start) })
    }
    segments.push({ text: raw, href: hasScheme ? raw : `https://${raw}` })
    lastIndex = start + raw.length
  }
  if (lastIndex < body.length) {
    segments.push({ text: body.slice(lastIndex) })
  }
  return segments.length > 0 ? segments : [{ text: body }]
}
