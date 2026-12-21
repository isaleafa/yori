import type { Message } from './types.ts'

export type LineTail = string

export interface DataUsageReport {
  total: string
  left: string
  used: string
  date: number
  carrierSender: string
}

export interface BillUsageReport {
  balance: string
  spent?: string
  date: number
  carrierSender: string
}

export interface LineUsageReport {
  tail: LineTail
  label: string
  carrier: string
  k40Slot?: 1 | 2
  data?: DataUsageReport
  bill?: BillUsageReport
}

export const DEFAULT_SIM1_TAIL = '1001'
export const DEFAULT_SIM2_TAIL = '2002'

export function messageTail(
  message: Pick<Message, 'sim_slot' | 'sender' | 'source'>,
  sim1 = DEFAULT_SIM1_TAIL,
  sim2 = DEFAULT_SIM2_TAIL,
): LineTail {
  const slot = (message.sim_slot ?? '').toUpperCase()
  if (slot.includes(sim1) || slot.includes('移动') || slot.includes('CMCC')) return sim1
  if (slot.includes(sim2) || slot.includes('电信') || slot.includes('CTCC')) return sim2
  if (slot.includes('SIM1')) return sim1
  if (slot.includes('SIM2')) return sim2
  if (message.sender === '10001') return sim2
  if (message.sender === '10086') return sim1
  return message.source === 'k40' ? sim1 : sim2
}

function month(time: number): string {
  return new Date(time + 8 * 3600_000).toISOString().slice(0, 7)
}

function gb(amount: string, unit: string): number {
  const upper = unit.toUpperCase()
  const divisor = upper.startsWith('K') ? 1024 * 1024 : upper.startsWith('M') ? 1024 : 1
  return Number(amount) / divisor
}

function parseMobileData(message: Message): DataUsageReport | undefined {
  const text = message.body.toUpperCase().replace(/\s/g, '')
  const match = text.match(/通用流量(?:总量|合计|共计|共|总计|为)?[：:]?(\d+(?:\.\d+)?)([GMK]B?)[,，、;；。]?(?:已用[\d.]+[GMK]B?[,，、;；。]?)?(?:剩余|可用|还剩)(?:流量)?[：:]?(\d+(?:\.\d+)?)([GMK]B?)/)
  if (!match) return
  const total = gb(match[1], match[2])
  const left = gb(match[3], match[4])
  if (!Number.isFinite(total) || total <= 0 || left > total) return
  return {
    total: total.toFixed(2),
    left: left.toFixed(2),
    used: (total - left).toFixed(2),
    date: message.received_at,
    carrierSender: message.sender,
  }
}

function parseTelecomData(message: Message): DataUsageReport | undefined {
  // Parse non-directional "国内上网...共X(GB|MB)，已用Y(GB|MB)" lines from 10001.
  const lines = message.body.split(/[\n；;]+/)
  let total = 0
  let used = 0
  let matched = 0
  for (const rawLine of lines) {
    const line = rawLine.replace(/\s/g, '')
    if (!line.includes('上网') && !line.includes('流量')) continue
    if (line.includes('定向')) continue
    const m = line.match(/共(\d+(?:\.\d+)?)([GMK]B?)[,，、]?已用(\d+(?:\.\d+)?)([GMK]B?)/i)
    if (!m) continue
    const itemTotal = gb(m[1], m[2])
    const itemUsed = gb(m[3], m[4])
    if (!Number.isFinite(itemTotal) || !Number.isFinite(itemUsed) || itemTotal <= 0 || itemUsed > itemTotal) continue
    total += itemTotal
    used += itemUsed
    matched += 1
  }
  if (matched === 0 || total <= 0) return
  const left = Math.max(0, total - used)
  return {
    total: total.toFixed(2),
    left: left.toFixed(2),
    used: used.toFixed(2),
    date: message.received_at,
    carrierSender: message.sender,
  }
}

function parseData(message?: Message): DataUsageReport | undefined {
  if (!message) return
  if (message.body.includes('通用流量')) {
    return parseMobileData(message)
  }
  if (message.sender === '10001' || message.body.includes('套餐内免费量')) {
    return parseTelecomData(message)
  }
  return undefined
}

function parseBill(message?: Message): BillUsageReport | undefined {
  if (!message) return
  const text = message.body.replace(/\s/g, '')
  const balance = text.match(/余额(?:为|是)?[：:]?(-?\d+(?:\.\d+)?)元/)?.[1]
  if (!balance) return
  const spent = text.match(/本月(?:已产生|产生|已用|消费)?话费(?:为|是)?[：:]?(\d+(?:\.\d+)?)元/)?.[1]
  return { balance, spent, date: message.received_at, carrierSender: message.sender }
}

export function usageReports(messages: Message[], now: number) {
  const current = month(now)
  const reports = messages
    .filter(
      (m) =>
        m.sender === '10086' &&
        Number.isFinite(new Date(m.received_at * 1000 + 8 * 3600_000).getTime()) &&
        month(m.received_at * 1000) === current,
    )
    .sort((a, b) => b.received_at - a.received_at || b.id - a.id)
  return {
    data: parseData(reports.find((m) => m.body.includes('通用流量'))),
    bill: parseBill(reports.find((m) => m.body.includes('余额'))),
  }
}

const LINE_META: Record<string, { label: string; carrier: string; k40Slot: 1 | 2 }> = {
  [DEFAULT_SIM1_TAIL]: { label: `尾号 ${DEFAULT_SIM1_TAIL}`, carrier: '中国移动', k40Slot: 1 },
  [DEFAULT_SIM2_TAIL]: { label: `尾号 ${DEFAULT_SIM2_TAIL}`, carrier: '中国电信', k40Slot: 2 },
}

export function usageByLine(messages: Message[], now: number): LineUsageReport[] {
  const current = month(now)
  const carrierSenders = new Set(['10086', '10001', '10010'])
  const relevant = messages
    .filter(
      (m) =>
        carrierSenders.has(m.sender) &&
        Number.isFinite(new Date(m.received_at * 1000 + 8 * 3600_000).getTime()) &&
        month(m.received_at * 1000) === current,
    )
    .sort((a, b) => b.received_at - a.received_at || b.id - a.id)

  const order: LineTail[] = [DEFAULT_SIM1_TAIL, DEFAULT_SIM2_TAIL]
  const out: LineUsageReport[] = []
  for (const tail of order) {
    const group = relevant.filter((m) => messageTail(m) === tail)
    const dataMsg = group.find((m) => Boolean(parseData(m)))
    const billMsg = group.find((m) => Boolean(parseBill(m)))
    const data = parseData(dataMsg)
    const bill = parseBill(billMsg)
    const meta = LINE_META[tail] ?? { label: `尾号 ${tail}`, carrier: '运营商', k40Slot: 1 as const }
    if (data || bill) {
      out.push({
        tail,
        ...meta,
        data,
        bill,
      })
    }
  }
  return out
}
