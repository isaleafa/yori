import type { Message, MessagesResponse, MessageStatus } from './types.ts'

const MESSAGE_STATUSES = new Set<MessageStatus>(['sent', 'pending', 'failed', 'disabled'])
const READ_ROUTE_UNSUPPORTED_STATUSES = new Set([404, 405, 501])

export interface RequestOptions {
  signal?: AbortSignal
}

interface RequestJsonOptions extends RequestOptions {
  method?: string
  body?: BodyInit | null
  headers?: Record<string, string>
  cache?: RequestCache
  parse?: 'json' | 'none'
  errorMessage?: string
  unauthorizedMessage?: string
}

function isAbortError(error: unknown): boolean {
  return error instanceof DOMException && error.name === 'AbortError'
}

export class ApiError extends Error {
  readonly status: number

  constructor(message: string, status: number) {
    super(message)
    this.name = 'ApiError'
    this.status = status
  }
}

async function requestJson<T>(
  url: string,
  options: RequestJsonOptions = {},
): Promise<T> {
  const headers: Record<string, string> = { Accept: 'application/json', ...options.headers }
  if (options.body !== undefined && options.body !== null && typeof options.body === 'string') {
    headers['Content-Type'] ??= 'application/json'
  }

  let response: Response
  try {
    response = await fetch(url, {
      method: options.method ?? 'GET',
      credentials: 'same-origin',
      cache: options.cache ?? 'no-store',
      headers,
      body: options.body,
      signal: options.signal,
    })
  } catch (error) {
    if (isAbortError(error)) throw error
    throw new ApiError('网络连接失败，请检查网络后重试', 0)
  }

  if (response.status === 401) throw new ApiError(options.unauthorizedMessage || '登录已过期，请重新登录', 401)
  if (!response.ok) {
    let payload: unknown = null
    const text = await response.text().catch(() => '')
    if (text) {
      try {
        payload = JSON.parse(text)
      } catch {
        payload = null
      }
    }
    const message =
      typeof payload === 'object' && payload !== null && typeof (payload as { error?: unknown }).error === 'string'
        ? (payload as { error: string }).error
        : ''
    throw new ApiError(message || options.errorMessage || '请求失败，请稍后重试', response.status)
  }
  if (options.parse === 'none' || response.status === 204) return undefined as T

  const text = await response.text().catch(() => '')
  if (!text) throw new ApiError(options.errorMessage || '服务返回数据格式异常', 0)
  try {
    return JSON.parse(text) as T
  } catch {
    throw new ApiError(options.errorMessage || '服务返回数据格式异常', 0)
  }
}

export function messagesUrl(before?: number): string {
  if (before === undefined) return '/api/messages'
  if (!Number.isSafeInteger(before) || before <= 0) {
    throw new ApiError('分页参数异常', 0)
  }
  return `/api/messages?before=${before}`
}

export function parseMessagesResponse(value: unknown): MessagesResponse {
  if (typeof value !== 'object' || value === null) {
    throw new ApiError('短信数据格式异常', 0)
  }

  const data = value as { messages?: unknown; bark?: unknown; has_more?: unknown }
  if (!Array.isArray(data.messages) || typeof data.bark !== 'boolean') {
    throw new ApiError('短信数据格式异常', 0)
  }
  if (data.has_more !== undefined && typeof data.has_more !== 'boolean') {
    throw new ApiError('短信数据格式异常', 0)
  }

  const parsed = data.messages.map((item) => {
    if (typeof item !== 'object' || item === null) {
      throw new ApiError('短信数据格式异常', 0)
    }

    const message = item as Record<string, unknown>
    if (
      !Number.isSafeInteger(message.id) ||
      (message.id as number) <= 0 ||
      typeof message.sender !== 'string' ||
      typeof message.body !== 'string' ||
      typeof message.received_at !== 'number' ||
      !Number.isFinite(message.received_at) ||
      typeof message.status !== 'string' ||
      !MESSAGE_STATUSES.has(message.status as MessageStatus)
    ) {
      throw new ApiError('短信数据格式异常', 0)
    }
    if (message.read !== undefined && typeof message.read !== 'boolean') {
      throw new ApiError('短信数据格式异常', 0)
    }

    return { raw: message, read: message.read }
  })

  const hasReadFields = parsed.length > 0 && parsed.every((item) => typeof item.read === 'boolean')
  if (parsed.some((item) => item.read !== undefined) && !hasReadFields) {
    throw new ApiError('短信数据格式异常', 0)
  }

  const messages: Message[] = parsed.map(({ raw, read }) => ({
    id: raw.id as number,
    sender: raw.sender as string,
    body: raw.body as string,
    received_at: raw.received_at as number,
    status: raw.status as MessageStatus,
    read: typeof read === 'boolean' ? read : false,
    picked_up: typeof raw.picked_up === 'boolean' ? raw.picked_up : undefined,
    source: raw.source === 'k40' ? 'k40' : 'f50',
    sim_slot: typeof raw.sim_slot === 'string' && raw.sim_slot.trim() ? raw.sim_slot.trim() : undefined,
  }))

  const hasMoreField = typeof data.has_more === 'boolean'
  return {
    messages,
    bark: data.bark,
    has_more: typeof data.has_more === 'boolean' ? data.has_more : false,
    readSyncSupported: hasReadFields || (messages.length === 0 && hasMoreField),
  }
}

export async function login(password: string, options: RequestOptions = {}): Promise<void> {
  await requestJson<undefined>('/api/login', {
    method: 'POST',
    body: JSON.stringify({ password }),
    signal: options.signal,
    parse: 'none',
    errorMessage: '登录失败，请稍后重试',
    unauthorizedMessage: '密码不正确，请重试',
  })
}

export async function fetchMessages(before?: number, options: RequestOptions = {}): Promise<MessagesResponse> {
  const url = messagesUrl(before)
  const payload = await requestJson<unknown>(url, {
    signal: options.signal,
    errorMessage: '读取短信失败，请稍后重试',
  })
  try {
    return parseMessagesResponse(payload)
  } catch (error) {
    if (error instanceof ApiError) throw error
    throw new ApiError('短信数据格式异常', 0)
  }
}

export type MarkReadResult = 'updated' | 'unsupported'

export async function markMessagesRead(ids: readonly number[], options: RequestOptions = {}): Promise<MarkReadResult> {
  const uniqueIds = [...new Set(ids)]
  if (uniqueIds.length === 0) return 'updated'
  if (uniqueIds.some((id) => !Number.isSafeInteger(id) || id <= 0)) {
    throw new ApiError('已读参数异常', 0)
  }

  try {
    await requestJson<undefined>('/api/read', {
      method: 'POST',
      body: JSON.stringify({ ids: uniqueIds }),
      signal: options.signal,
      parse: 'none',
      errorMessage: '已读状态同步失败，请稍后重试',
    })
  } catch (error) {
    if (error instanceof ApiError && READ_ROUTE_UNSUPPORTED_STATUSES.has(error.status)) return 'unsupported'
    if (error instanceof ApiError) throw error
    throw new ApiError('网络连接失败，已读状态暂未同步', 0)
  }
  return 'updated'
}

export async function logout(options: RequestOptions = {}): Promise<void> {
  try {
    await requestJson<undefined>('/api/logout', {
      method: 'POST',
      signal: options.signal,
      parse: 'none',
      errorMessage: '退出失败，请稍后重试',
    })
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) return
    throw error
  }
}

export interface K40SetupConfig {
  configured: boolean
  webhook_url: string
  webhook_header_name: string
  webhook_header_value: string
  webhook_template: string
  http_port: number
  http_sign_secret: string
  frpc_toml: string
}

export interface K40BatteryResponse {
  configured: boolean
  online: boolean
  data?: Record<string, unknown>
  error?: string
}

export async function fetchK40Setup(options: RequestOptions = {}): Promise<K40SetupConfig> {
  return requestJson<K40SetupConfig>('/api/k40/setup', {
    signal: options.signal,
    errorMessage: '读取 K40 配置失败',
  })
}

export async function fetchK40Battery(options: RequestOptions = {}): Promise<K40BatteryResponse> {
  return requestJson<K40BatteryResponse>('/api/k40/battery', {
    signal: options.signal,
    errorMessage: '查询 K40 电量失败',
  })
}

export async function sendK40Sms(phoneNumbers: string, msgContent: string, simSlot: 1 | 2, options: RequestOptions = {}): Promise<string> {
  const payload = await requestJson<{ ok?: boolean; msg?: string; error?: string }>('/api/k40/sms/send', {
    method: 'POST',
    body: JSON.stringify({
      phone_numbers: phoneNumbers,
      msg_content: msgContent,
      sim_slot: simSlot,
    }),
    signal: options.signal,
    errorMessage: '发送失败，请稍后重试',
  })
  if (!payload.ok) {
    throw new ApiError(payload.error || '发送失败，请稍后重试', 0)
  }
  return payload.msg || '已提交 K40 发送'
}

export async function setPickupStatus(id: number, pickedUp: boolean, options: RequestOptions = {}): Promise<void> {
  await requestJson<undefined>('/api/pickup', {
    method: 'POST',
    body: JSON.stringify({ id, picked_up: pickedUp }),
    signal: options.signal,
    parse: 'none',
    errorMessage: '同步取件状态失败',
  })
}

export async function deleteMessages(ids: number[], options: RequestOptions = {}): Promise<void> {
  if (ids.length === 0) return
  await requestJson<undefined>('/api/messages/delete', {
    method: 'POST',
    body: JSON.stringify({ ids }),
    signal: options.signal,
    parse: 'none',
    errorMessage: '删除短信失败',
  })
}

export interface PboxAttachment {
  name: string
  mime: string
  size: number
  previewable?: boolean
  url?: string
  preview_url?: string | null
}

export interface PboxItem {
  id: number
  text: string | null
  source_label?: string | null
  created_at: number
  read_at?: number | null
  link_title?: string | null
  ai_status?: string | null
  ai_summary?: string | null
  ai_updated_at?: number | null
  reply_to_id?: number | null
  attachment?: PboxAttachment | null
}

export interface PboxListResponse {
  items: PboxItem[]
  has_more?: boolean
}

export async function fetchPboxItems(limit = 30, search = '', options: RequestOptions = {}): Promise<PboxListResponse> {
  const params = new URLSearchParams({ limit: String(limit) })
  if (search.trim()) params.set('search', search.trim())
  return requestJson<PboxListResponse>(`/api/pbox/items?${params.toString()}`, {
    signal: options.signal,
    errorMessage: '读取收件箱失败',
  })
}

export async function sendPboxItem(text: string, file?: File | null, options: RequestOptions = {}): Promise<{ id?: number }> {
  const requestId = typeof crypto !== 'undefined' && crypto.randomUUID ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`
  let payload: { id?: number; error?: string; detail?: string }
  if (file) {
    const form = new FormData()
    form.append('request_id', requestId)
    if (text.trim()) form.append('text', text.trim())
    form.append('file', file, file.name)
    payload = await requestJson<{ id?: number; error?: string; detail?: string }>('/api/pbox/items', {
      method: 'POST',
      body: form,
      signal: options.signal,
      errorMessage: '发送失败',
    })
  } else {
    payload = await requestJson<{ id?: number; error?: string; detail?: string }>('/api/pbox/items', {
      method: 'POST',
      body: JSON.stringify({ text: text.trim(), request_id: requestId }),
      signal: options.signal,
      errorMessage: '发送失败',
    })
  }
  return payload
}

export async function markPboxRead(id: number, options: RequestOptions = {}): Promise<void> {
  await requestJson<undefined>(`/api/pbox/items/${id}/read`, {
    method: 'POST',
    signal: options.signal,
    parse: 'none',
    errorMessage: '标记已读失败',
  })
}

export async function deletePboxItem(id: number, options: RequestOptions = {}): Promise<void> {
  await requestJson<undefined>(`/api/pbox/items/${id}`, {
    method: 'DELETE',
    signal: options.signal,
    parse: 'none',
    errorMessage: '删除失败',
  })
}

export async function askPboxAI(id: number, options: RequestOptions = {}): Promise<void> {
  await requestJson<undefined>(`/api/pbox/items/${id}/ask-ai`, {
    method: 'POST',
    signal: options.signal,
    parse: 'none',
    errorMessage: '提交 AI 总结失败',
  })
}

export interface AdGuardStatus {
  running: boolean
  protection_enabled: boolean
  protection_disabled_duration: number
  protection_disabled_until: string | null
  version: string
  num_dns_queries: number
  num_blocked_filtering: number
  avg_processing_ms: number
}

export interface HostGPU {
  index: number
  name: string
  util_pct: number
  mem_used_mb: number
  mem_total_mb: number
  temp_c: number
  power_w: number
}

export interface HostServiceStatus {
  name: string
  label: string
  running: boolean
  healthy: boolean
  status: string
}

export interface HostAlert {
  name: string
  state: string
  status: string
}

export interface NewApiQuota {
  env: string
  account: string
  quota: number
  quota_usd: number
  status: string
  updated_at: string
  message: string
}

export interface HostStatusSnapshot {
  updated_at: number
  hostname: string
  uptime_sec: number
  cpu_count: number
  load_1: number
  load_5: number
  load_15: number
  mem_used_mb: number
  mem_total_mb: number
  disk_used_gb: number
  disk_total_gb: number
  disk_free_gb: number
  disk_pct: number
  gpus: HostGPU[]
  containers_running: number
  services: HostServiceStatus[]
  alerts: HostAlert[]
  new_api_quotas?: NewApiQuota[]
}

export interface K40ConfigSim {
  slot: number
  carrier_name: string
  country_iso: string
  subscription_id: number
}

export interface K40ConfigResponse {
  configured: boolean
  online: boolean
  error?: string
  version_name?: string
  version_code?: number
  capabilities?: Record<string, boolean>
  sims?: K40ConfigSim[]
}

export interface K40WolResponse {
  ok: boolean
  msg?: string
  error?: string
}

export function fetchAdGuardStatus(options: RequestOptions = {}): Promise<AdGuardStatus> {
  return requestJson<AdGuardStatus>('/api/adguard/status', options)
}

export function setAdGuardProtection(enabled: boolean, durationSec = 0, options: RequestOptions = {}): Promise<AdGuardStatus> {
  return requestJson<AdGuardStatus>('/api/adguard/protection', {
    method: 'POST',
    body: JSON.stringify({ enabled, duration_sec: durationSec }),
    signal: options.signal,
  })
}

export async function fetchHostStatus(options: RequestOptions = {}): Promise<HostStatusSnapshot> {
  const raw = await requestJson<Partial<HostStatusSnapshot>>('/api/host/status', options)
  return {
    updated_at: raw.updated_at ?? 0,
    hostname: raw.hostname ?? '',
    uptime_sec: raw.uptime_sec ?? 0,
    cpu_count: raw.cpu_count ?? 0,
    load_1: raw.load_1 ?? 0,
    load_5: raw.load_5 ?? 0,
    load_15: raw.load_15 ?? 0,
    mem_used_mb: raw.mem_used_mb ?? 0,
    mem_total_mb: raw.mem_total_mb ?? 0,
    disk_used_gb: raw.disk_used_gb ?? 0,
    disk_total_gb: raw.disk_total_gb ?? 0,
    disk_free_gb: raw.disk_free_gb ?? 0,
    disk_pct: raw.disk_pct ?? 0,
    gpus: Array.isArray(raw.gpus) ? raw.gpus : [],
    containers_running: raw.containers_running ?? 0,
    services: Array.isArray(raw.services) ? raw.services : [],
    alerts: Array.isArray(raw.alerts) ? raw.alerts : [],
    new_api_quotas: Array.isArray(raw.new_api_quotas) ? raw.new_api_quotas : [],
  }
}

export function fetchK40Config(options: RequestOptions = {}): Promise<K40ConfigResponse> {
  return requestJson<K40ConfigResponse>('/api/k40/config', options)
}

export async function sendK40Wol(mac: string, ip = '', port?: number, options: RequestOptions = {}): Promise<K40WolResponse> {
  const payload: Record<string, string | number> = { mac: mac.trim() }
  if (ip.trim()) payload.ip = ip.trim()
  if (port !== undefined && Number.isFinite(port) && port > 0) payload.port = port
  const result = await requestJson<K40WolResponse>('/api/k40/wol', {
    method: 'POST',
    body: JSON.stringify(payload),
    signal: options.signal,
  })
  if (!result.ok) throw new ApiError(result.error || '发送唤醒包失败', 0)
  return result
}

export interface AppConfigTool {
  id: string
  name: string
  description: string
  category: string
  enabled: boolean
}

export interface AppConfigResponse {
  site_name: string
  demo: boolean
  tools: AppConfigTool[]
}

export function fetchAppConfig(options: RequestOptions = {}): Promise<AppConfigResponse> {
  return requestJson<AppConfigResponse>('/api/config', options)
}

export interface QuickActionItem {
  id: string
  title: string
  description: string
  category?: string
  configured: boolean
}

export function fetchQuickActions(options: RequestOptions = {}): Promise<{ demo: boolean; actions: QuickActionItem[] }> {
  return requestJson<{ demo: boolean; actions: QuickActionItem[] }>('/api/tools/quick-actions', options)
}

export function runQuickAction(id: string, options: RequestOptions = {}): Promise<{ ok: boolean; id: string; message: string }> {
  return requestJson<{ ok: boolean; id: string; message: string }>('/api/tools/quick-actions/run', {
    method: 'POST',
    body: JSON.stringify({ id }),
    signal: options.signal,
  })
}

export type FeedChannel = 'paper' | 'brief' | 'schedule' | 'ops' | 'duty' | 'mail' | 'general'

export type FeedLevel = 'info' | 'success' | 'warn' | 'alert' | 'error'

export interface FeedItem {
  id: number
  channel: FeedChannel
  level: FeedLevel
  title: string
  body_md: string
  source: string
  dedupe_key: string
  created_at: number
  read: boolean
  starred: boolean
}

export interface FeedCounts {
  all: number
  alert: number
  paper: number
  brief: number
  schedule: number
  ops: number
  duty: number
  mail: number
  general: number
  starred: number
  unread: number
}

export interface FeedListResponse {
  items: FeedItem[]
  has_more: boolean
  unread_total: number
  counts: FeedCounts
}

export interface FeedQuery {
  channel?: string
  starred?: boolean
  unread?: boolean
  q?: string
  before?: number
  limit?: number
}

export interface MarkFeedReadInput {
  ids?: number[]
  all?: boolean
  channel?: string
}

const FEED_CHANNELS = new Set<FeedChannel>(['paper', 'brief', 'schedule', 'ops', 'duty', 'mail', 'general'])
const FEED_LEVELS = new Set<FeedLevel>(['info', 'success', 'warn', 'alert', 'error'])

function feedCount(value: unknown): number {
  const n = typeof value === 'number' ? value : typeof value === 'string' && value.trim() ? Number(value) : NaN
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0
}

function normalizeFeedChannel(value: unknown): FeedChannel {
  if (typeof value === 'string') {
    const ch = value.trim().toLowerCase() as FeedChannel
    if (FEED_CHANNELS.has(ch)) return ch
  }
  return 'general'
}

function normalizeFeedLevel(value: unknown): FeedLevel {
  if (typeof value === 'string') {
    const level = value.trim().toLowerCase() as FeedLevel
    if (FEED_LEVELS.has(level)) return level
  }
  return 'info'
}

function normalizeFeedCounts(value: unknown): FeedCounts {
  const raw = typeof value === 'object' && value !== null ? (value as Record<string, unknown>) : {}
  return {
    all: feedCount(raw.all),
    alert: feedCount(raw.alert),
    paper: feedCount(raw.paper),
    brief: feedCount(raw.brief),
    schedule: feedCount(raw.schedule),
    ops: feedCount(raw.ops),
    duty: feedCount(raw.duty),
    mail: feedCount(raw.mail),
    general: feedCount(raw.general),
    starred: feedCount(raw.starred),
    unread: feedCount(raw.unread),
  }
}

export function parseFeedListResponse(value: unknown): FeedListResponse {
  if (typeof value !== 'object' || value === null) {
    throw new ApiError('播报数据格式异常', 0)
  }
  const data = value as Record<string, unknown>
  const rawItems = Array.isArray(data.items) ? data.items : []
  const items: FeedItem[] = []
  for (const entry of rawItems) {
    if (typeof entry !== 'object' || entry === null) continue
    const raw = entry as Record<string, unknown>
    const id = typeof raw.id === 'number' ? raw.id : Number(raw.id)
    if (!Number.isSafeInteger(id) || id <= 0) continue
    items.push({
      id,
      channel: normalizeFeedChannel(raw.channel),
      level: normalizeFeedLevel(raw.level),
      title: typeof raw.title === 'string' ? raw.title : '',
      body_md: typeof raw.body_md === 'string' ? raw.body_md : '',
      source: typeof raw.source === 'string' ? raw.source : '',
      dedupe_key: typeof raw.dedupe_key === 'string' ? raw.dedupe_key : '',
      created_at: typeof raw.created_at === 'number' && Number.isFinite(raw.created_at) ? raw.created_at : 0,
      read: raw.read === true,
      starred: raw.starred === true,
    })
  }
  const counts = normalizeFeedCounts(data.counts)
  const unreadTotal = data.unread_total === undefined ? counts.unread : feedCount(data.unread_total)
  return {
    items,
    has_more: data.has_more === true,
    unread_total: unreadTotal,
    counts,
  }
}

export async function fetchFeedItems(query: FeedQuery = {}, options: RequestOptions = {}): Promise<FeedListResponse> {
  const params = new URLSearchParams()
  const channel = typeof query.channel === 'string' ? query.channel.trim() : ''
  if (channel && channel !== 'all') params.set('channel', channel)
  if (query.starred) params.set('starred', '1')
  if (query.unread) params.set('unread', '1')
  const search = typeof query.q === 'string' ? query.q.trim() : ''
  if (search) params.set('q', search)
  if (query.before !== undefined && Number.isSafeInteger(query.before) && query.before > 0) {
    params.set('before', String(query.before))
  }
  if (query.limit !== undefined && Number.isSafeInteger(query.limit) && query.limit > 0) {
    params.set('limit', String(query.limit))
  }
  const suffix = params.toString()
  const url = suffix ? `/api/feed?${suffix}` : '/api/feed'

  const payload = await requestJson<unknown>(url, {
    signal: options.signal,
    errorMessage: '读取播报失败，请稍后重试',
  })
  return parseFeedListResponse(payload)
}

async function postFeedAction(url: string, payload: unknown, fallback: string, options: RequestOptions = {}): Promise<void> {
  await requestJson<undefined>(url, {
    method: 'POST',
    body: JSON.stringify(payload),
    signal: options.signal,
    parse: 'none',
    errorMessage: fallback,
  })
}

function cleanFeedIds(ids: readonly number[] | undefined): number[] {
  if (!Array.isArray(ids)) return []
  const seen = new Set<number>()
  for (const id of ids) {
    if (Number.isSafeInteger(id) && id > 0) seen.add(id)
  }
  return [...seen]
}

export async function markFeedRead(input: MarkFeedReadInput, options: RequestOptions = {}): Promise<void> {
  if (input.all) {
    const body: MarkFeedReadInput = { all: true }
    const channel = typeof input.channel === 'string' ? input.channel.trim() : ''
    if (channel) body.channel = channel
    await postFeedAction('/api/feed/read', body, '标记已读失败，请稍后重试', options)
    return
  }
  const ids = cleanFeedIds(input.ids)
  if (ids.length === 0) return
  await postFeedAction('/api/feed/read', { ids }, '标记已读失败，请稍后重试', options)
}

export async function starFeedItem(id: number, starred: boolean, options: RequestOptions = {}): Promise<void> {
  if (!Number.isSafeInteger(id) || id <= 0) {
    throw new ApiError('星标参数异常', 0)
  }
  await postFeedAction('/api/feed/star', { id, starred }, '更新星标失败，请稍后重试', options)
}

export async function deleteFeedItems(ids: number[], options: RequestOptions = {}): Promise<void> {
  const clean = cleanFeedIds(ids)
  if (clean.length === 0) return
  await postFeedAction('/api/feed/delete', { ids: clean }, '删除播报失败，请稍后重试', options)
}

export interface AIHotOutageView {
  author?: string
  published_at?: string
  text?: string
  recovered_at?: string
  reset_event_id?: string
  url?: string
}

export interface AIHotEventView {
  id: string
  status: string
  label: string
  title: string
  scope?: string
  schedule_label?: string
  estimate_label?: string
  estimate_reason?: string
  confirmed_at?: string
  occurred_on?: string
  updated_at?: string
  url?: string
  post_author?: string
  post_stage?: string
  post_text?: string
  post_url?: string
  post_time?: string
}

export interface AIHotAgentSummary {
  id: string
  name: string
  page_url: string
  checked_at?: string
  monitor_status?: string
  total_count: number
  pending_count: number
  outage?: AIHotOutageView | null
  latest_confirmed_at?: string
  latest_confirmed_title?: string
  events: AIHotEventView[]
  error?: string
}

export interface AIHotResetsResponse {
  fetched_at: number
  stale: boolean
  source_url: string
  agents: AIHotAgentSummary[]
}

export async function fetchAIHotResets(refresh = false, options: RequestOptions = {}): Promise<AIHotResetsResponse> {
  const path = refresh ? '/api/aihot/resets?refresh=1' : '/api/aihot/resets'
  const raw = await requestJson<Partial<AIHotResetsResponse>>(path, options)
  return {
    fetched_at: raw.fetched_at ?? 0,
    stale: Boolean(raw.stale),
    source_url: raw.source_url ?? 'https://aihot.news',
    agents: Array.isArray(raw.agents) ? raw.agents : [],
  }
}

export interface DailyUsageSchedule {
  enabled: boolean
  hour: number
  minute: number
  last_run_date?: string
}

export function fetchUsageSchedule(options: RequestOptions = {}): Promise<DailyUsageSchedule> {
  return requestJson<DailyUsageSchedule>('/api/k40/usage-schedule', options)
}

export function saveUsageSchedule(
  payload: { enabled: boolean; hour: number; minute: number },
  options: RequestOptions = {},
): Promise<DailyUsageSchedule> {
  return requestJson<DailyUsageSchedule>('/api/k40/usage-schedule', {
    method: 'POST',
    body: JSON.stringify(payload),
    signal: options.signal,
  })
}
