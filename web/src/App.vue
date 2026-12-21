<script setup lang="ts">
import { computed, defineAsyncComponent, nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { useEventSource } from './composables/useEventSource'
import MessageBody from './MessageBody.vue'
import {
  ApiError,
  deleteMessages,
  fetchFeedItems,
  fetchMessages,
  login,
  logout,
  markMessagesRead,
  sendPboxItem,
  setPickupStatus,
} from './api'
import { copyText } from './clipboard'
import {
  displaySender,
  extractPickupInfo,
  extractVerificationCode,
  formatClockTime,
  formatFullDate,
  formatReceivedAt,
  isCallReminder,
  isCarrierServiceMessage,
  isOutgoingCall,
  toIsoDate,
  type PickupInfo,
} from './format'
import {
  MESSAGE_STATUS_LABELS,
  applyReadReceipt,
  unreadMessageIds,
  barkConfigLabel,
  initialPageState,
  mergeOlderMessages,
  oldestMessageId,
  mergeFreshMessages,
} from './inbox'
import { TOOL_REGISTRY } from './tools/registry'
import { DEFAULT_SIM1_TAIL, DEFAULT_SIM2_TAIL, messageTail, type LineTail } from './usage'
import type { Message, MessagesResponse } from './types'

type Screen = 'checking' | 'login' | 'inbox' | 'connection-error'

interface DisplayMessage extends Message {
  code: string | null
  pickup: PickupInfo | null
  isCall: boolean
  isCarrier: boolean
  title: string
}

const screen = ref<Screen>('checking')
const password = ref('')
const passwordVisible = ref(false)
const passwordInput = ref<HTMLInputElement | null>(null)
const loginError = ref('')
const loggingIn = ref(false)

const messages = ref<Message[]>([])
const bark = ref(false)
const lastUpdated = ref<Date | null>(null)
const refreshing = ref(false)
const refreshError = ref('')
const hasMore = ref(false)
const loadingMore = ref(false)
const loadMoreError = ref('')
const readSyncSupported = ref(false)
const readError = ref('')
const loggingOut = ref(false)
const connectionError = ref('')

const copiedTarget = ref<string | null>(null)
const toastMessage = ref('')
type ActiveSection = 'messages' | 'feed' | 'usage' | 'pbox' | 'tools'

const activeSection = ref<ActiveSection>('messages')
const activeToolView = ref<string>('overview')
const feedUnread = ref(0)
const smsSearchQuery = ref('')
const selectedMessageId = ref<number | null>(null)
const isDesktop = ref(typeof window !== 'undefined' && window.matchMedia('(min-width: 1024px)').matches)
let desktopMediaQuery: MediaQueryList | null = null

const feedRef = ref<{ reload?: () => Promise<void> | void } | null>(null)
const pboxRef = ref<{ reload?: () => Promise<void> | void } | null>(null)
const toolsRef = ref<{ refreshActive?: () => void } | null>(null)

const DESKTOP_TOOL_SHORTCUTS = TOOL_REGISTRY.map((item) => ({ id: item.id, label: item.label }))

const SECTION_META: Record<ActiveSection, { title: string; subtitle: string }> = {
  messages: { title: '短信收件箱', subtitle: '双卡实时同步 · 验证码与快递自动聚合' },
  feed: { title: '信息播报', subtitle: 'AI 资讯、论文精选、运维告警与日程汇总' },
  usage: { title: '话费与流量', subtitle: '双卡实时余量与运营商回信' },
  pbox: { title: '发给自己', subtitle: '跨设备剪贴板、文件与 AI 摘要同步' },
  tools: { title: '工作台工具', subtitle: '主机监控、重置追踪、备用机远控与 DIY 插件' },
}

function updateDesktopMatch(event?: MediaQueryListEvent): void {
  isDesktop.value = event ? event.matches : Boolean(desktopMediaQuery?.matches)
}

function selectSection(next: ActiveSection): void {
  activeSection.value = next
}

function openToolShortcut(tool: string): void {
  activeToolView.value = tool
  activeSection.value = 'tools'
}

type SmsCategory = 'all' | 'otp' | 'pickup' | 'call' | 'normal'
type FolderCategory = 'otp' | 'pickup' | 'call'

const FOLDER_CATEGORIES: { key: FolderCategory; label: string; icon: string }[] = [
  { key: 'otp', label: '验证码', icon: '🔑' },
  { key: 'pickup', label: '快递', icon: '📦' },
  { key: 'call', label: '通话', icon: '📞' },
]

function messageCategory(m: { isCall: boolean; pickup: PickupInfo | null; code: string | null }): Exclude<SmsCategory, 'all'> {
  if (m.isCall) return 'call'
  if (m.pickup) return 'pickup'
  if (m.code) return 'otp'
  return 'normal'
}

const lineFilter = ref<'all' | LineTail>('all')
const categoryFilter = ref<SmsCategory>('all')
const PICKED_UP_STORAGE_KEY = 'sms_station_picked_up_ids'

const Usage = defineAsyncComponent({ loader: () => import('./Usage.vue'), delay: 80 })
const K40Panel = defineAsyncComponent({ loader: () => import('./K40Panel.vue'), delay: 80 })
const PersonalInbox = defineAsyncComponent({ loader: () => import('./PersonalInbox.vue'), delay: 80 })
const Tools = defineAsyncComponent({ loader: () => import('./Tools.vue'), delay: 80 })
const Feed = defineAsyncComponent({ loader: () => import('./Feed.vue'), delay: 80 })

function loadPickedUpIDs(): Set<number> {
  try {
    const raw = window.localStorage.getItem(PICKED_UP_STORAGE_KEY)
    if (!raw) return new Set()
    const ids = raw
      .split(',')
      .map((s) => Number(s.trim()))
      .filter((n) => Number.isInteger(n) && n > 0)
    return new Set(ids)
  } catch {
    return new Set()
  }
}

const pickedUpIDs = ref<Set<number>>(loadPickedUpIDs())
const pendingPickupUpdates = new Set<number>()

function isPickedUp(message: Message): boolean {
  if (typeof message.picked_up === 'boolean') return message.picked_up
  return pickedUpIDs.value.has(message.id)
}

function togglePickedUp(id: number): void {
  if (pendingPickupUpdates.has(id)) return
  const msg = messages.value.find((m) => m.id === id)
  const markingDone = msg ? !isPickedUp(msg) : !pickedUpIDs.value.has(id)
  const previousMessages = messages.value
  const previousPickedUp = new Set(pickedUpIDs.value)
  pendingPickupUpdates.add(id)
  const next = new Set(pickedUpIDs.value)
  if (markingDone) {
    next.add(id)
    showToast('已标记为已取件')
  } else {
    next.delete(id)
    showToast('已恢复为待取件')
  }
  pickedUpIDs.value = next
  messages.value = messages.value.map((m) => (m.id === id ? { ...m, picked_up: markingDone, read: markingDone ? true : m.read } : m))
  persistPickedUpIDs(next)
  void setPickupStatus(id, markingDone).catch((error) => {
    if (error instanceof ApiError && error.status === 401) {
      showLogin('登录已过期，请重新输入密码')
      return
    }
    messages.value = previousMessages
    pickedUpIDs.value = previousPickedUp
    persistPickedUpIDs(previousPickedUp)
    showToast(friendlyError(error, '同步取件状态失败，已恢复原状态'))
  }).finally(() => {
    pendingPickupUpdates.delete(id)
  })
}

function persistPickedUpIDs(ids: ReadonlySet<number>): void {
  try {
    const trimmed = [...ids].sort((a, b) => b - a).slice(0, 200)
    window.localStorage.setItem(PICKED_UP_STORAGE_KEY, trimmed.join(','))
  } catch {
    // Ignore storage quota / private-mode errors
  }
}

async function handleForwardToSelf(message: DisplayMessage): Promise<void> {
  const payload = `[${sourceBadgeLabel(message)} · ${message.title}]\n${message.body}`
  try {
    await sendPboxItem(payload)
    showToast('已转存到「发给自己」')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      showLogin('登录已过期，请重新输入密码')
      return
    }
    showToast(friendlyError(error, '转存失败，请稍后重试'))
  }
}

async function handleDeleteMessage(id: number): Promise<void> {
  if (!window.confirm('确认删除这条短信？')) return
  try {
    await deleteMessages([id])
    messages.value = messages.value.filter((m) => m.id !== id)
    showToast('已删除')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      showLogin('登录已过期，请重新输入密码')
      return
    }
    showToast(friendlyError(error, '删除失败，请稍后重试'))
  }
}

let authEpoch = 0
const pendingRead = new Set<number>()
let readSyncRunningEpoch: number | null = null
let readSyncRequestedEpoch: number | null = null
let copyResetTimer: number | undefined
let toastTimer: number | undefined
let inboxRequestController: AbortController | null = null
let refreshTimer: number | undefined
let pendingRefresh = false

function abortInboxRequest(): void {
  inboxRequestController?.abort()
  inboxRequestController = null
}

function scheduleRefreshInbox(): void {
  if (refreshTimer !== undefined) window.clearTimeout(refreshTimer)
  refreshTimer = window.setTimeout(() => {
    refreshTimer = undefined
    if (refreshing.value) {
      pendingRefresh = true
      return
    }
    if (screen.value === 'inbox') void refreshInbox()
  }, 250)
}

const liveEvents = useEventSource('/api/events', {
  event: 'sms',
  enabled: () => screen.value === 'inbox',
  onMessage: scheduleRefreshInbox,
  onVisible: () => {
    if (screen.value === 'inbox') void refreshInbox()
  },
  onUnauthorized: () => showLogin('登录已过期，请重新输入密码'),
})

const displayMetadataCache = new Map<string, Omit<DisplayMessage, keyof Message>>()

function enrichMessage(message: Message): DisplayMessage {
  const key = `${message.id}:${message.body}:${message.sender}`
  let metadata = displayMetadataCache.get(key)
  if (!metadata) {
    metadata = {
      code: extractVerificationCode(message.body),
      pickup: extractPickupInfo(message.body),
      isCall: isCallReminder(message.body),
      isCarrier: isCarrierServiceMessage(message.sender, message.body),
      title: displaySender(message.sender, message.body),
    }
    if (displayMetadataCache.size > 500) displayMetadataCache.delete(displayMetadataCache.keys().next().value as string)
    displayMetadataCache.set(key, metadata)
  }
  return { ...message, ...metadata }
}

const enrichedMessages = computed<DisplayMessage[]>(() => messages.value.map(enrichMessage))

const mainMessages = computed(() => enrichedMessages.value.filter((m) => !m.isCarrier && !isOutgoingCall(m.body)))
const carrierMessages = computed(() => enrichedMessages.value.filter((m) => m.isCarrier))

const lineCounts = computed(() => {
  let sim1 = 0
  let sim2 = 0
  const pool = activeSection.value === 'usage' ? carrierMessages.value : mainMessages.value
  for (const m of pool) {
    if (messageTail(m) === DEFAULT_SIM1_TAIL) sim1 += 1
    else sim2 += 1
  }
  return { all: pool.length, sim1, sim2 }
})

const lineScopedMessages = computed<DisplayMessage[]>(() => {
  const pool = activeSection.value === 'usage' ? carrierMessages.value : mainMessages.value
  return pool.filter((message) => {
    if (lineFilter.value === 'all') return true
    return messageTail(message) === lineFilter.value
  })
})

const categoryFolders = computed(() => {
  if (activeSection.value !== 'messages') return []
  return FOLDER_CATEGORIES.map((meta) => {
    const items = lineScopedMessages.value.filter((m) => messageCategory(m) === meta.key)
    const latest = items[0]
    const unread = readSyncSupported.value ? unreadMessageIds(items).length : 0
    return { ...meta, items, count: items.length, latest, unread }
  }).filter((f) => f.count > 0)
})

const activeFolderLabel = computed(() => {
  const found = FOLDER_CATEGORIES.find((f) => f.key === categoryFilter.value)
  return found ? `${found.icon} ${found.label}` : '全部短信'
})

const displayMessages = computed<DisplayMessage[]>(() => {
  const query = smsSearchQuery.value.trim().toLowerCase()
  let base: DisplayMessage[]
  if (activeSection.value !== 'messages') {
    base = lineScopedMessages.value
  } else if (query) {
    base = lineScopedMessages.value
  } else if (categoryFilter.value === 'all') {
    base = isDesktop.value
      ? lineScopedMessages.value
      : lineScopedMessages.value.filter((m) => messageCategory(m) === 'normal')
  } else {
    base = lineScopedMessages.value.filter((m) => messageCategory(m) === categoryFilter.value)
  }

  if (!query) return base
  return base.filter((m) => {
    const hay = `${m.title} ${m.sender} ${m.body} ${m.code ?? ''} ${m.pickup?.code ?? ''}`.toLowerCase()
    return hay.includes(query)
  })
})

const selectedMessage = computed<DisplayMessage | null>(() => {
  if (displayMessages.value.length === 0) return null
  if (selectedMessageId.value !== null) {
    const found = displayMessages.value.find((m) => m.id === selectedMessageId.value)
    if (found) return found
  }
  return displayMessages.value[0] ?? null
})

function selectMessage(message: DisplayMessage): void {
  selectedMessageId.value = message.id
  markRead(message)
}

async function prefetchFeedUnread(epoch: number): Promise<void> {
  try {
    const res = await fetchFeedItems({ limit: 1 })
    if (epoch !== authEpoch) return
    feedUnread.value = res.unread_total
  } catch {
    // Ignore non-blocking badge prefetch errors
  }
}

async function handleGlobalRefresh(): Promise<void> {
  if (activeSection.value === 'feed') {
    await feedRef.value?.reload?.()
    return
  }
  if (activeSection.value === 'pbox') {
    await pboxRef.value?.reload?.()
    return
  }
  if (activeSection.value === 'tools') {
    toolsRef.value?.refreshActive?.()
    return
  }
  await refreshInbox()
}

function isEditableElement(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false
  const tag = target.tagName
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable
}

function handleGlobalKeydown(event: KeyboardEvent): void {
  if (screen.value !== 'inbox') return
  if (event.metaKey || event.ctrlKey || event.altKey) return

  if (event.key === 'Escape') {
    if (document.activeElement instanceof HTMLInputElement && document.activeElement.type === 'search') {
      document.activeElement.blur()
    }
    return
  }

  if (isEditableElement(event.target)) return

  const sectionOrder: ActiveSection[] = ['messages', 'feed', 'usage', 'pbox', 'tools']
  const digit = Number(event.key)
  if (digit >= 1 && digit <= sectionOrder.length) {
    const next = sectionOrder[digit - 1]
    if (next) {
      event.preventDefault()
      selectSection(next)
    }
    return
  }

  if (event.key === '/') {
    const searchInput = document.querySelector<HTMLInputElement>(
      '.desktop-main input[type="search"]:not([disabled]), .inbox-view input[type="search"]:not([disabled])',
    )
    if (searchInput) {
      event.preventDefault()
      searchInput.focus()
      searchInput.select()
    }
    return
  }

  if (event.key === 'r' || event.key === 'R') {
    event.preventDefault()
    void handleGlobalRefresh()
  }
}

const pendingPickups = computed(() => {
  const cutoff = Math.floor(Date.now() / 1000) - 14 * 24 * 3600
  return lineScopedMessages.value
    .filter((m): m is DisplayMessage & { pickup: PickupInfo } =>
      Boolean(m.pickup) && m.received_at >= cutoff && !isPickedUp(m),
    )
    .slice(0, 6)
})

function sourceBadgeLabel(message: Message): string {
  const tail = messageTail(message)
  return `尾号 ${tail}`
}

function sourceBadgeClass(message: Message): string {
  return messageTail(message) === DEFAULT_SIM1_TAIL ? 'source-k40' : 'source-f50'
}

const lastUpdatedLabel = computed(() =>
  lastUpdated.value ? formatClockTime(lastUpdated.value) : '',
)
const unreadCount = computed(() =>
  readSyncSupported.value ? unreadMessageIds(messages.value).length : 0,
)

function friendlyError(error: unknown, fallback: string): string {
  return error instanceof ApiError ? error.message : fallback
}

function applyInbox(payload: MessagesResponse, merge = false): void {
  const page = initialPageState(payload)
  const merged = merge ? mergeFreshMessages(messages.value, page.messages, pickedUpIDs.value).messages : page.messages
  messages.value = merged
  const nextPicked = new Set(pickedUpIDs.value)
  for (const m of page.messages) {
    if (m.picked_up === true) nextPicked.add(m.id)
    else if (m.picked_up === false) nextPicked.delete(m.id)
  }
  pickedUpIDs.value = nextPicked
  persistPickedUpIDs(nextPicked)
  bark.value = payload.bark
  hasMore.value = merge ? hasMore.value || page.hasMore : page.hasMore
  loadMoreError.value = ''
  readSyncSupported.value = payload.readSyncSupported
  readError.value = ''
  lastUpdated.value = new Date()
  refreshError.value = ''
}

function clearInbox(): void {
  pendingRead.clear()
  messages.value = []
  bark.value = false
  hasMore.value = false
  loadingMore.value = false
  loadMoreError.value = ''
  readSyncSupported.value = false
  readError.value = ''
  readSyncRequestedEpoch = null
  lastUpdated.value = null
  refreshError.value = ''
  copiedTarget.value = null
}

function showLogin(message = ''): void {
  liveEvents.stop()
  abortInboxRequest()
  authEpoch += 1
  readSyncRequestedEpoch = null
  clearInbox()
  password.value = ''
  passwordVisible.value = false
  loginError.value = message
  connectionError.value = ''
  screen.value = 'login'
  window.scrollTo({ top: 0, behavior: 'auto' })
}

async function checkSession(): Promise<void> {
  const epoch = ++authEpoch
  screen.value = 'checking'
  connectionError.value = ''

  try {
    abortInboxRequest()
    inboxRequestController = new AbortController()
    const payload = await fetchMessages(undefined, { signal: inboxRequestController.signal })
    if (epoch !== authEpoch) return
    applyInbox(payload)
    screen.value = 'inbox'
    liveEvents.start()
    syncUnreadMessages()
    void prefetchFeedUnread(epoch)
  } catch (error) {
    if (epoch !== authEpoch) return
    if (error instanceof ApiError && error.status === 401) {
      screen.value = 'login'
      loginError.value = ''
      return
    }
    connectionError.value = friendlyError(error, '无法连接短信服务，请稍后重试')
    screen.value = 'connection-error'
  }
}

function clearLoginError(): void {
  if (loginError.value) loginError.value = ''
}

function togglePasswordVisibility(): void {
  passwordVisible.value = !passwordVisible.value
}

async function submitLogin(): Promise<void> {
  if (loggingIn.value) return

  const secret = password.value
  if (!secret) {
    loginError.value = '请输入访问密码'
    await nextTick()
    passwordInput.value?.focus()
    return
  }

  const epoch = ++authEpoch
  loggingIn.value = true
  loginError.value = ''

  try {
    abortInboxRequest()
    inboxRequestController = new AbortController()
    await login(secret, { signal: inboxRequestController.signal })
    if (epoch !== authEpoch) return

    password.value = ''
    passwordVisible.value = false
    screen.value = 'checking'

    const payload = await fetchMessages(undefined, { signal: inboxRequestController.signal })
    if (epoch !== authEpoch) return
    applyInbox(payload)
    screen.value = 'inbox'
    liveEvents.start()
    syncUnreadMessages()
    void prefetchFeedUnread(epoch)
  } catch (error) {
    if (epoch !== authEpoch) return

    if (error instanceof ApiError && error.status === 401) {
      loginError.value = screen.value === 'checking' ? '登录状态未生效，请重试' : error.message
      screen.value = 'login'
      return
    }

    connectionError.value = friendlyError(error, '无法读取短信，请稍后重试')
    screen.value = 'connection-error'
  } finally {
    loggingIn.value = false
  }
}

async function refreshInbox(): Promise<void> {
  if (refreshing.value) {
    pendingRefresh = true
    return
  }
  if (loadingMore.value) return

  const epoch = authEpoch
  refreshing.value = true
  refreshError.value = ''

  try {
    abortInboxRequest()
    inboxRequestController = new AbortController()
    const payload = await fetchMessages(undefined, { signal: inboxRequestController.signal })
    if (epoch !== authEpoch) return
    payload.messages = applyReadReceipt(payload.messages, messages.value.filter(m => m.read).map(m => m.id))
    applyInbox(payload, true)
    syncUnreadMessages()
  } catch (error) {
    if (epoch !== authEpoch) return

    if (error instanceof ApiError && error.status === 401) {
      showLogin('登录已过期，请重新输入密码')
      return
    }

    const message = friendlyError(error, '刷新失败，请稍后重试')
    refreshError.value = messages.value.length > 0 ? `${message}，当前显示上次内容` : message
  } finally {
    refreshing.value = false
    if (pendingRefresh && epoch === authEpoch) {
      pendingRefresh = false
      scheduleRefreshInbox()
    }
  }
}

async function loadMoreMessages(): Promise<void> {
  if (loadingMore.value || refreshing.value || !hasMore.value) return

  const cursor = oldestMessageId(messages.value)
  if (cursor === null) {
    hasMore.value = false
    return
  }

  const epoch = authEpoch
  loadingMore.value = true
  loadMoreError.value = ''

  try {
    abortInboxRequest()
    inboxRequestController = new AbortController()
    const payload = await fetchMessages(cursor, { signal: inboxRequestController.signal })
    if (epoch !== authEpoch) return

    const merged = mergeOlderMessages(messages.value, payload.messages, cursor)
    messages.value = merged.messages
    if (!payload.readSyncSupported) readSyncSupported.value = false

    if (payload.has_more && !merged.progressed) {
      hasMore.value = false
      loadMoreError.value = '服务没有返回更早的短信，已停止加载'
      return
    }

    hasMore.value = payload.has_more
    lastUpdated.value = new Date()
    syncUnreadMessages()
  } catch (error) {
    if (epoch !== authEpoch) return

    if (error instanceof ApiError && error.status === 401) {
      showLogin('登录已过期，请重新输入密码')
      return
    }

    loadMoreError.value = friendlyError(error, '加载更早短信失败，请稍后重试')
  } finally {
    loadingMore.value = false
  }
}

function markRead(message: Message): void {
  if (message.read || !readSyncSupported.value) return
  pendingRead.add(message.id)
  syncUnreadMessages()
}

function canSyncRead(): boolean {
  return (
    screen.value === 'inbox' &&
    readSyncSupported.value &&
    document.visibilityState !== 'hidden' &&
    pendingRead.size > 0
  )
}

function syncUnreadMessages(): void {
  if (!canSyncRead()) return
  if (readSyncRunningEpoch !== null) {
    readSyncRequestedEpoch = authEpoch
    return
  }
  void drainReadSync()
}

async function drainReadSync(): Promise<void> {
  if (!canSyncRead() || readSyncRunningEpoch !== null) return

  const epoch = authEpoch
  readSyncRunningEpoch = epoch
  readSyncRequestedEpoch = null

  try {
    while (epoch === authEpoch && canSyncRead()) {
      const ids = Array.from(pendingRead).slice(0, 100)
      const result = await markMessagesRead(ids)
      if (epoch !== authEpoch) return

      if (result === 'unsupported') {
        readSyncSupported.value = false
        readError.value = ''
        return
      }

      for (const id of ids) pendingRead.delete(id)
      messages.value = applyReadReceipt(messages.value, ids)
      readError.value = ''
    }
  } catch (error) {
    if (epoch !== authEpoch) return

    if (error instanceof ApiError && error.status === 401) {
      showLogin('登录已过期，请重新输入密码')
      return
    }

    readError.value = friendlyError(error, '已读状态同步失败，请稍后重试')
  } finally {
    if (readSyncRunningEpoch === epoch) readSyncRunningEpoch = null
    if (readSyncRequestedEpoch === authEpoch && canSyncRead()) {
      readSyncRequestedEpoch = null
      void drainReadSync()
    }
  }
}

async function handleLogout(): Promise<void> {
  if (loggingOut.value) return
  loggingOut.value = true

  try {
    abortInboxRequest()
    await logout()
    password.value = ''
    passwordVisible.value = false
    loginError.value = ''
    showLogin()
  } catch (error) {
    showToast(friendlyError(error, '退出失败，请稍后重试'))
  } finally {
    loggingOut.value = false
  }
}

function showToast(message: string): void {
  toastMessage.value = message
  if (toastTimer !== undefined) window.clearTimeout(toastTimer)
  toastTimer = window.setTimeout(() => {
    toastMessage.value = ''
    toastTimer = undefined
  }, 2200)
}

async function handleCopy(text: string, target: string, successMessage: string): Promise<void> {
  if (!text) return

  const copied = await copyText(text)
  if (!copied) {
    showToast('复制失败，请长按文字手动复制')
    return
  }

  copiedTarget.value = target
  if (copyResetTimer !== undefined) window.clearTimeout(copyResetTimer)
  copyResetTimer = window.setTimeout(() => {
    copiedTarget.value = null
    copyResetTimer = undefined
  }, 1800)

  showToast(successMessage)
}

onMounted(() => {
  desktopMediaQuery = window.matchMedia('(min-width: 1024px)')
  updateDesktopMatch()
  desktopMediaQuery.addEventListener('change', updateDesktopMatch)
  window.addEventListener('keydown', handleGlobalKeydown)
  void checkSession()
})

onBeforeUnmount(() => {
  desktopMediaQuery?.removeEventListener('change', updateDesktopMatch)
  desktopMediaQuery = null
  window.removeEventListener('keydown', handleGlobalKeydown)
  liveEvents.stop()
  abortInboxRequest()
  if (refreshTimer !== undefined) window.clearTimeout(refreshTimer)
  if (copyResetTimer !== undefined) window.clearTimeout(copyResetTimer)
  if (toastTimer !== undefined) window.clearTimeout(toastTimer)
})
</script>

<template>
  <main class="app-shell" :class="`screen-${screen}`">
    <Transition name="screen" mode="out-in">
      <section v-if="screen === 'checking'" key="checking" class="center-view" role="status" aria-live="polite">
        <p class="eyebrow">短信中转</p>
        <h1>正在打开收件箱</h1>
        <p class="center-copy">正在检查登录状态…</p>
        <div class="progress-line" aria-hidden="true"><span></span></div>
      </section>

      <section v-else-if="screen === 'connection-error'" key="error" class="center-view">
        <p class="eyebrow">连接中断</p>
        <h1>暂时无法读取短信</h1>
        <p class="center-copy">{{ connectionError }}</p>
        <div class="center-actions">
          <button type="button" class="primary-button" @click="checkSession">重新连接</button>
        </div>
      </section>

      <section v-else-if="screen === 'login'" key="login" class="auth-view">
        <header class="brand-header">
          <p class="eyebrow">Yori</p>
          <h1>登录 Yori</h1>
          <p class="auth-lead">输入访问密码，查看短信、复制验证码并确认推送状态。</p>
        </header>

        <form class="auth-card" novalidate @submit.prevent="submitLogin">
          <label for="password">访问密码</label>
          <div class="password-field" :class="{ 'has-error': loginError }">
            <input
              id="password"
              ref="passwordInput"
              v-model="password"
              :type="passwordVisible ? 'text' : 'password'"
              name="password"
              autocomplete="current-password"
              autocapitalize="none"
              spellcheck="false"
              enterkeyhint="go"
              placeholder="请输入密码"
              :aria-invalid="Boolean(loginError)"
              :aria-describedby="loginError ? 'password-error' : undefined"
              @input="clearLoginError"
            />
            <button
              type="button"
              class="field-toggle"
              :aria-label="passwordVisible ? '隐藏密码' : '显示密码'"
              @click="togglePasswordVisibility"
            >
              {{ passwordVisible ? '隐藏' : '显示' }}
            </button>
          </div>
          <p v-if="loginError" id="password-error" class="form-error" role="alert">{{ loginError }}</p>
          <button type="submit" class="primary-button" :disabled="loggingIn">
            {{ loggingIn ? '正在登录…' : '进入 Yori' }}
          </button>
        </form>

        <p class="auth-note">密码仅用于本次验证，不会保存在浏览器中。</p>
      </section>

      <section v-else key="inbox" class="inbox-view">
        <aside class="desktop-sidebar" aria-label="桌面主导航">
          <div class="sidebar-brand">
            <h1 class="sidebar-title">Yori</h1>
            <p class="sidebar-sub">
              <span class="sidebar-live-dot" aria-hidden="true"></span>
              {{ lastUpdated ? `更新于 ${lastUpdatedLabel}` : '实时同步中' }}
            </p>
          </div>

          <nav class="sidebar-nav" role="tablist" aria-label="主栏目">
            <button
              type="button"
              role="tab"
              class="sidebar-item"
              :aria-selected="activeSection === 'messages'"
              :class="{ active: activeSection === 'messages' }"
              @click="selectSection('messages')"
            >
              <span class="sidebar-item-label">
                <svg class="sidebar-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                  <path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z" />
                </svg>
                <span>短信</span>
              </span>
              <span v-if="readSyncSupported && unreadCount > 0" class="sidebar-badge is-alert">{{ unreadCount }}</span>
              <span v-else class="sidebar-count">{{ mainMessages.length }}</span>
            </button>

            <button
              type="button"
              role="tab"
              class="sidebar-item"
              :aria-selected="activeSection === 'feed'"
              :class="{ active: activeSection === 'feed' }"
              @click="selectSection('feed')"
            >
              <span class="sidebar-item-label">
                <svg class="sidebar-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                  <path d="M4 22h16a2 2 0 0 0 2-2V4a2 2 0 0 0-2-2H8a2 2 0 0 0-2 2v16a2 2 0 0 1-2 2Zm0 0a2 2 0 0 1-2-2v-9c0-1.1.9-2 2-2h2" />
                  <path d="M18 14h-8" />
                  <path d="M15 18h-5" />
                  <path d="M10 6h8v4h-8V6Z" />
                </svg>
                <span>播报</span>
              </span>
              <span v-if="feedUnread > 0" class="sidebar-badge is-alert">{{ feedUnread > 99 ? '99+' : feedUnread }}</span>
            </button>

            <button
              type="button"
              role="tab"
              class="sidebar-item"
              :aria-selected="activeSection === 'usage'"
              :class="{ active: activeSection === 'usage' }"
              @click="selectSection('usage')"
            >
              <span class="sidebar-item-label">
                <svg class="sidebar-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                  <path d="M2 20h.01" />
                  <path d="M7 20v-4" />
                  <path d="M12 20v-8" />
                  <path d="M17 20V8" />
                  <path d="M22 4v16" />
                </svg>
                <span>话费流量</span>
              </span>
              <span class="sidebar-count">{{ carrierMessages.length }}</span>
            </button>

            <button
              type="button"
              role="tab"
              class="sidebar-item"
              :aria-selected="activeSection === 'pbox'"
              :class="{ active: activeSection === 'pbox' }"
              @click="selectSection('pbox')"
            >
              <span class="sidebar-item-label">
                <svg class="sidebar-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                  <polyline points="22 12 16 12 14 15 10 15 8 12 2 12" />
                  <path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z" />
                </svg>
                <span>发给自己</span>
              </span>
            </button>

            <button
              type="button"
              role="tab"
              class="sidebar-item"
              :aria-selected="activeSection === 'tools'"
              :class="{ active: activeSection === 'tools' }"
              @click="selectSection('tools')"
            >
              <span class="sidebar-item-label">
                <svg class="sidebar-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                  <rect x="3" y="3" width="7" height="7" rx="1.5" />
                  <rect x="14" y="3" width="7" height="7" rx="1.5" />
                  <rect x="3" y="14" width="7" height="7" rx="1.5" />
                  <rect x="14" y="14" width="7" height="7" rx="1.5" />
                </svg>
                <span>工具</span>
              </span>
            </button>

            <div v-if="activeSection === 'tools'" class="sidebar-subnav" aria-label="工具子菜单">
              <button
                v-for="tool in DESKTOP_TOOL_SHORTCUTS"
                :key="tool.id"
                type="button"
                class="sidebar-subitem"
                :class="{ active: activeToolView === tool.id }"
                @click="openToolShortcut(tool.id)"
              >
                {{ tool.label }}
              </button>
            </div>
          </nav>

          <div class="sidebar-footer">
            <span class="sidebar-meta-line" :title="bark ? '服务端已配置 Bark 推送' : '尚未配置 Bark 推送'">
              {{ barkConfigLabel(bark) }}
            </span>
            <button type="button" class="sidebar-logout-btn" :disabled="loggingOut" @click="handleLogout">
              {{ loggingOut ? '退出中…' : '退出登录' }}
            </button>
          </div>
        </aside>

        <div class="desktop-main">
        <header class="topbar">
          <div class="title-group">
            <h1 class="mobile-brand-title">Yori</h1>
            <div class="desktop-page-heading">
              <h2>{{ SECTION_META[activeSection].title }}</h2>
              <p>{{ SECTION_META[activeSection].subtitle }}</p>
            </div>
          </div>
          <div class="topbar-actions" role="group" aria-label="收件箱操作">
            <button
              type="button"
              class="text-button"
              :disabled="refreshing || loadingMore"
              @click="handleGlobalRefresh"
            >
              {{ refreshing ? '刷新中' : '刷新' }}
            </button>
            <button type="button" class="text-button mobile-logout-btn" :disabled="loggingOut" @click="handleLogout">
              {{ loggingOut ? '退出中' : '退出' }}
            </button>
          </div>
        </header>

        <div class="section-tabs section-tabs-5" role="tablist" aria-label="主栏目切换">
          <button
            type="button"
            role="tab"
            :aria-selected="activeSection === 'messages'"
            :class="{ active: activeSection === 'messages' }"
            @click="activeSection = 'messages'"
          >
            短信 ({{ mainMessages.length }})
          </button>
          <button
            type="button"
            role="tab"
            :aria-selected="activeSection === 'feed'"
            :class="{ active: activeSection === 'feed' }"
            @click="activeSection = 'feed'"
          >
            播报
            <span v-if="feedUnread > 0" class="feed-tab-badge">{{ feedUnread > 99 ? '99+' : feedUnread }}</span>
          </button>
          <button
            type="button"
            role="tab"
            :aria-selected="activeSection === 'usage'"
            :class="{ active: activeSection === 'usage' }"
            @click="activeSection = 'usage'"
          >
            话费流量 ({{ carrierMessages.length }})
          </button>
          <button
            type="button"
            role="tab"
            :aria-selected="activeSection === 'pbox'"
            :class="{ active: activeSection === 'pbox' }"
            @click="activeSection = 'pbox'"
          >
            发给自己
          </button>
          <button
            type="button"
            role="tab"
            :aria-selected="activeSection === 'tools'"
            :class="{ active: activeSection === 'tools' }"
            @click="activeSection = 'tools'"
          >
            工具
          </button>
        </div>

        <PersonalInbox
          v-if="activeSection === 'pbox'"
          ref="pboxRef"
          @toast="showToast"
          @unauthorized="showLogin('登录已过期，请重新输入密码')"
        />

        <Feed
          v-else-if="activeSection === 'feed'"
          ref="feedRef"
          @toast="showToast"
          @unauthorized="showLogin('登录已过期，请重新输入密码')"
          @unread-change="feedUnread = $event"
        />

        <Tools
          v-else-if="activeSection === 'tools'"
          ref="toolsRef"
          v-model:active-view="activeToolView"
          @toast="showToast"
          @unauthorized="showLogin('登录已过期，请重新输入密码')"
        />

        <template v-else>
        <Usage
          v-if="activeSection === 'usage'"
          :messages="messages"
          :active-line="lineFilter"
          @toast="showToast"
          @unauthorized="showLogin('登录已过期，请重新输入密码')"
        />

        <div v-if="activeSection === 'usage'" class="usage-k40-bar">
          <K40Panel @toast="showToast" @unauthorized="showLogin('登录已过期，请重新输入密码')" />
        </div>

        <div class="sms-workspace" :class="{ 'is-usage': activeSection === 'usage' }">
        <div class="sms-main-col">
        <div v-if="refreshError" class="inline-alert" role="alert">
          <span>{{ refreshError }}</span>
          <button type="button" @click="refreshInbox">重试</button>
        </div>

        <div v-if="readError" class="inline-alert" role="alert">
          <span>{{ readError }}</span>
          <button type="button" @click="syncUnreadMessages">重试</button>
        </div>

        <section
          class="messages-section"
          aria-labelledby="messages-heading"
          :aria-busy="refreshing || loadingMore"
        >
          <div class="list-header">
            <h2 id="messages-heading">{{ activeSection === 'usage' ? '运营商回信' : '最近短信' }}</h2>
            <span v-if="(activeSection === 'messages' && categoryFilter === 'all' && !smsSearchQuery.trim() ? lineScopedMessages.length : displayMessages.length) > 0">
              {{ activeSection === 'messages' && categoryFilter === 'all' && !smsSearchQuery.trim() ? lineScopedMessages.length : displayMessages.length }} 条<span v-if="readSyncSupported && unreadCount > 0"> · {{ unreadCount }} 未读</span>
            </span>
          </div>

          <div class="sms-filter-bar">
            <div class="source-tabs" role="tablist" aria-label="按接收尾号分组">
              <button
                type="button"
                role="tab"
                :aria-selected="lineFilter === 'all'"
                :class="{ active: lineFilter === 'all' }"
                @click="lineFilter = 'all'"
              >
                全部 ({{ lineCounts.all }})
              </button>
              <button
                type="button"
                role="tab"
                :aria-selected="lineFilter === DEFAULT_SIM1_TAIL"
                :class="{ active: lineFilter === DEFAULT_SIM1_TAIL }"
                @click="lineFilter = DEFAULT_SIM1_TAIL"
              >
                {{ DEFAULT_SIM1_TAIL }} ({{ lineCounts.sim1 }})
              </button>
              <button
                type="button"
                role="tab"
                :aria-selected="lineFilter === DEFAULT_SIM2_TAIL"
                :class="{ active: lineFilter === DEFAULT_SIM2_TAIL }"
                @click="lineFilter = DEFAULT_SIM2_TAIL"
              >
                {{ DEFAULT_SIM2_TAIL }} ({{ lineCounts.sim2 }})
              </button>
            </div>

            <div class="sms-search-wrap">
              <input
                v-model="smsSearchQuery"
                type="search"
                class="sms-search-input"
                placeholder="搜索发件人、内容、验证码或取件码…"
                aria-label="搜索短信"
              />
            </div>
          </div>

          <div v-if="activeSection === 'messages' && isDesktop" class="sms-desktop-cats" role="tablist" aria-label="按短信分类筛选">
            <button
              type="button"
              role="tab"
              class="sms-cat-pill"
              :class="{ active: categoryFilter === 'all' }"
              :aria-selected="categoryFilter === 'all'"
              @click="categoryFilter = 'all'"
            >
              全部 <span>{{ lineScopedMessages.length }}</span>
            </button>
            <button
              v-for="folder in categoryFolders"
              :key="`cat-${folder.key}`"
              type="button"
              role="tab"
              class="sms-cat-pill"
              :class="{ active: categoryFilter === folder.key }"
              :aria-selected="categoryFilter === folder.key"
              @click="categoryFilter = folder.key"
            >
              {{ folder.label }}
              <span>{{ folder.count }}</span>
              <em v-if="folder.unread > 0" class="sms-cat-unread">{{ folder.unread }}</em>
            </button>
            <button
              type="button"
              role="tab"
              class="sms-cat-pill"
              :class="{ active: categoryFilter === 'normal' }"
              :aria-selected="categoryFilter === 'normal'"
              @click="categoryFilter = 'normal'"
            >
              普通
              <span>{{ lineScopedMessages.filter((m) => messageCategory(m) === 'normal').length }}</span>
            </button>
          </div>

          <div v-if="activeSection === 'messages' && !isDesktop && categoryFilter !== 'all'" class="category-folder-bar">
            <button type="button" class="category-back-btn" @click="categoryFilter = 'all'">‹ 返回全部</button>
            <strong class="category-folder-bar-title">{{ activeFolderLabel }}</strong>
            <span class="category-folder-bar-count">{{ displayMessages.length }} 条</span>
          </div>

          <div v-if="activeSection === 'messages' && !isDesktop && categoryFilter === 'all' && !smsSearchQuery.trim() && categoryFolders.length > 0" class="category-folders" aria-label="短信分类聚合">
            <button
              v-for="folder in categoryFolders"
              :key="folder.key"
              type="button"
              class="category-folder-card"
              :class="`category-folder-${folder.key}`"
              @click="categoryFilter = folder.key"
            >
              <span class="category-folder-icon" aria-hidden="true">{{ folder.icon }}</span>
              <span class="category-folder-body">
                <span class="category-folder-top">
                  <span class="category-folder-title">{{ folder.label }}</span>
                  <span class="category-folder-total">{{ folder.count }}</span>
                  <span v-if="folder.latest" class="category-folder-time">{{ formatReceivedAt(folder.latest.received_at) }}</span>
                </span>
                <span class="category-folder-bottom">
                  <p v-if="folder.latest" class="category-folder-preview">{{ folder.latest.title }}：{{ folder.latest.body.replace(/\s+/g, ' ').trim() }}</p>
                  <span v-if="folder.unread > 0" class="category-folder-unread">{{ folder.unread }}</span>
                  <span class="category-folder-chevron" aria-hidden="true">›</span>
                </span>
              </span>
            </button>
          </div>

          <div v-if="activeSection === 'messages' && !isDesktop && categoryFilter === 'all' && !smsSearchQuery.trim() && categoryFolders.length > 0 && displayMessages.length > 0" class="normal-section-label">
            <span>普通短信</span>
            <span>{{ displayMessages.length }} 条</span>
          </div>

          <!-- Desktop compact SMS list (Master) -->
          <div v-if="isDesktop && activeSection === 'messages' && displayMessages.length > 0" class="sms-compact-list">
            <article
              v-for="message in displayMessages"
              :key="message.id"
              class="sms-compact-row"
              :class="{
                'is-unread': readSyncSupported && !message.read,
                'is-selected': selectedMessage?.id === message.id,
              }"
              @click="selectMessage(message)"
            >
              <div class="sms-compact-top">
                <div class="sms-compact-sender">
                  <span v-if="readSyncSupported && !message.read" class="sms-unread-dot" aria-label="未读"></span>
                  <strong :title="message.sender">{{ message.title }}</strong>
                  <span class="source-pill" :class="sourceBadgeClass(message)">{{ messageTail(message) }}</span>
                </div>
                <time :datetime="toIsoDate(message.received_at)" :title="formatFullDate(message.received_at)">
                  {{ formatReceivedAt(message.received_at) }}
                </time>
              </div>
              <p class="sms-compact-preview">{{ message.body.replace(/\s+/g, ' ').trim() }}</p>
              <div v-if="message.pickup || message.code" class="sms-compact-chip-row">
                <button
                  v-if="message.pickup"
                  type="button"
                  class="sms-inline-code is-pickup"
                  @click.stop="handleCopy(message.pickup.code, `pickup-${message.id}`, `取件码 ${message.pickup.code} 已复制`)"
                >
                  <span>{{ isPickedUp(message) ? '已取' : '取件码' }}</span>
                  <strong>{{ message.pickup.code }}</strong>
                </button>
                <button
                  v-else-if="message.code"
                  type="button"
                  class="sms-inline-code"
                  @click.stop="handleCopy(message.code, `code-${message.id}`, '验证码已复制')"
                >
                  <span>验证码</span>
                  <strong>{{ message.code }}</strong>
                </button>
              </div>
            </article>
          </div>

          <!-- Mobile SMS list & Usage carrier messages -->
          <div v-else-if="displayMessages.length > 0" class="message-list">
            <article
              v-for="message in displayMessages"
              :key="message.id"
              class="message-card"
              @click="selectMessage(message)"
              :class="{
                'is-unread': readSyncSupported && !message.read,
              }"
            >
              <header class="message-header">
                <div class="message-identity">
                  <div class="message-sender-row">
                    <h3 :title="message.sender">{{ message.title }}</h3>
                    <span class="source-pill" :class="sourceBadgeClass(message)">
                      {{ sourceBadgeLabel(message) }}
                    </span>
                  </div>
                  <time :datetime="toIsoDate(message.received_at)" :title="formatFullDate(message.received_at)">
                    {{ formatReceivedAt(message.received_at) }}
                  </time>
                </div>
                <div class="message-badges">
                  <button
                    type="button"
                    :disabled="message.read"
                    v-if="readSyncSupported"
                    class="read-badge"
                    :class="message.read ? 'is-read' : 'is-unread'"
                    :title="message.read ? '已同步为已读' : '点击标为已读'"
                  >
                    {{ message.read ? '已读' : '未读' }}
                  </button>
                  <span
                    class="status-badge"
                    :class="`status-${message.status}`"
                    :title="`Bark 推送状态：${MESSAGE_STATUS_LABELS[message.status]}`"
                  >
                    {{ MESSAGE_STATUS_LABELS[message.status] }}
                  </span>
                </div>
              </header>

              <MessageBody :body="message.body" :id="message.id" />

              <footer class="message-footer">
                <div v-if="message.pickup" class="code-snippet pickup-snippet" :class="{ 'is-picked': isPickedUp(message) }" aria-label="识别到的取件码">
                  <span>{{ isPickedUp(message) ? '已取件' : '取件码' }}</span>
                  <strong>{{ message.pickup.code }}</strong>
                </div>
                <div v-else-if="message.code" class="code-snippet" aria-label="识别到的验证码">
                  <span>验证码</span>
                  <strong>{{ message.code }}</strong>
                </div>
                <div class="message-actions" :class="{ 'only-copy': !message.code && !message.pickup }">
                  <button
                    v-if="message.pickup"
                    type="button"
                    class="copy-button pickup-copy-btn"
                    @click.stop="handleCopy(message.pickup.code, `pickup-${message.id}`, `取件码 ${message.pickup.code} 已复制`)"
                  >
                    {{ copiedTarget === `pickup-${message.id}` ? '已复制' : '复制取件码' }}
                  </button>
                  <button
                    v-if="message.pickup"
                    type="button"
                    class="copy-button"
                    @click.stop="togglePickedUp(message.id)"
                  >
                    {{ isPickedUp(message) ? '恢复待取' : '标记已取' }}
                  </button>
                  <button
                    v-else-if="message.code"
                    type="button"
                    class="copy-button primary-copy"
                    @click.stop="handleCopy(message.code, `code-${message.id}`, '验证码已复制')"
                  >
                    {{ copiedTarget === `code-${message.id}` ? '已复制' : '复制验证码' }}
                  </button>
                  <button
                    v-if="message.isCall && message.sender"
                    type="button"
                    class="copy-button primary-copy"
                    @click.stop="handleCopy(message.sender, `phone-${message.id}`, `号码 ${message.sender} 已复制`)"
                  >
                    {{ copiedTarget === `phone-${message.id}` ? '已复制' : '复制号码' }}
                  </button>
                  <button
                    type="button"
                    class="copy-button"
                    :disabled="!message.body"
                    @click.stop="handleCopy(message.body, `text-${message.id}`, '短信全文已复制')"
                  >
                    {{ copiedTarget === `text-${message.id}` ? '已复制' : '复制全文' }}
                  </button>
                  <button
                    type="button"
                    class="copy-button"
                    @click.stop="handleForwardToSelf(message)"
                  >
                    发给自己
                  </button>
                  <button
                    type="button"
                    class="copy-button danger-copy"
                    @click.stop="handleDeleteMessage(message.id)"
                  >
                    删除
                  </button>
                </div>
              </footer>
            </article>
          </div>

          <div v-else-if="smsSearchQuery.trim()" class="empty-state">
            <p class="empty-kicker">搜索结果</p>
            <h3>没有匹配的短信</h3>
            <p>换个关键词试试，或清空搜索查看全部短信。</p>
            <button type="button" class="secondary-button" @click="smsSearchQuery = ''">
              清空搜索
            </button>
          </div>

          <div v-else-if="categoryFilter !== 'all' || categoryFolders.length === 0" class="empty-state">
            <p class="empty-kicker">收件箱为空</p>
            <h3>暂时没有短信</h3>
            <p>收到新短信后，点「刷新」即可查看。</p>
            <button type="button" class="secondary-button" :disabled="refreshing" @click="refreshInbox">
              {{ refreshing ? '正在刷新…' : '立即刷新' }}
            </button>
          </div>

          <div v-if="loadMoreError" class="inline-alert load-more-alert" role="alert">
            <span>{{ loadMoreError }}</span>
            <button v-if="hasMore" type="button" @click="loadMoreMessages">重试</button>
          </div>

          <div v-if="hasMore && !loadMoreError" class="history-actions">
            <button
              type="button"
              class="secondary-button load-more-button"
              :disabled="loadingMore || refreshing"
              @click="loadMoreMessages"
            >
              {{ loadingMore ? '正在加载更早短信…' : '加载更早短信' }}
            </button>
          </div>
        </section>
        </div>

        <aside v-if="activeSection === 'messages'" class="sms-side-col" aria-label="快捷看板与详情">
          <div v-if="(isDesktop || categoryFilter === 'all' || categoryFilter === 'pickup') && pendingPickups.length > 0" class="pickup-board" aria-label="待取快递">
            <div class="pickup-board-header">
              <span class="pickup-board-title">待取快递</span>
              <span class="pickup-board-count">{{ pendingPickups.length }} 件</span>
            </div>
            <div class="pickup-board-list">
              <div v-for="item in pendingPickups" :key="`pickup-${item.id}`" class="pickup-row">
                <div class="pickup-main">
                  <div class="pickup-code-line">
                    <strong class="pickup-code">{{ item.pickup.code }}</strong>
                    <span class="source-pill" :class="sourceBadgeClass(item)">
                      {{ sourceBadgeLabel(item) }}
                    </span>
                  </div>
                  <p class="pickup-sub">
                    {{ item.pickup.subtitle }} · {{ formatReceivedAt(item.received_at) }}
                  </p>
                </div>
                <div class="pickup-actions">
                  <button
                    type="button"
                    class="pickup-btn pickup-copy"
                    @click="handleCopy(item.pickup.code, `pickup-top-${item.id}`, `取件码 ${item.pickup.code} 已复制`)"
                  >
                    {{ copiedTarget === `pickup-top-${item.id}` ? '已复制' : '复制' }}
                  </button>
                  <button
                    type="button"
                    class="pickup-btn pickup-done"
                    @click="togglePickedUp(item.id)"
                  >
                    已取
                  </button>
                </div>
              </div>
            </div>
          </div>

          <section v-if="isDesktop && selectedMessage" class="sms-detail-card" aria-label="当前短信详情">
            <header class="sms-detail-head">
              <div>
                <div class="message-sender-row">
                  <h3>{{ selectedMessage.title }}</h3>
                  <span class="source-pill" :class="sourceBadgeClass(selectedMessage)">
                    {{ sourceBadgeLabel(selectedMessage) }}
                  </span>
                </div>
                <p class="sms-detail-meta">
                  {{ selectedMessage.sender }} · {{ formatFullDate(selectedMessage.received_at) }}
                </p>
              </div>
              <div class="message-badges">
                <span v-if="readSyncSupported" class="read-badge" :class="selectedMessage.read ? 'is-read' : 'is-unread'">
                  {{ selectedMessage.read ? '已读' : '未读' }}
                </span>
                <span class="status-badge" :class="`status-${selectedMessage.status}`">
                  {{ MESSAGE_STATUS_LABELS[selectedMessage.status] }}
                </span>
              </div>
            </header>

            <div v-if="selectedMessage.pickup" class="sms-detail-highlight is-pickup">
              <div>
                <span>{{ isPickedUp(selectedMessage) ? '已取件' : '取件码' }}</span>
                <strong>{{ selectedMessage.pickup.code }}</strong>
              </div>
              <div class="sms-detail-hl-actions">
                <button
                  type="button"
                  class="copy-button pickup-copy-btn"
                  @click="handleCopy(selectedMessage.pickup.code, `detail-pickup-${selectedMessage.id}`, `取件码 ${selectedMessage.pickup.code} 已复制`)"
                >
                  {{ copiedTarget === `detail-pickup-${selectedMessage.id}` ? '已复制' : '复制取件码' }}
                </button>
                <button type="button" class="copy-button" @click="togglePickedUp(selectedMessage.id)">
                  {{ isPickedUp(selectedMessage) ? '恢复待取' : '标已取' }}
                </button>
              </div>
            </div>
            <div v-else-if="selectedMessage.code" class="sms-detail-highlight">
              <div>
                <span>验证码</span>
                <strong>{{ selectedMessage.code }}</strong>
              </div>
              <button
                type="button"
                class="copy-button primary-copy"
                @click="handleCopy(selectedMessage.code, `detail-code-${selectedMessage.id}`, '验证码已复制')"
              >
                {{ copiedTarget === `detail-code-${selectedMessage.id}` ? '已复制' : '复制验证码' }}
              </button>
            </div>

            <div class="sms-detail-body">
              <MessageBody :body="selectedMessage.body" :id="selectedMessage.id" :full="true" />
            </div>

            <footer class="sms-detail-actions">
              <button
                v-if="readSyncSupported && !selectedMessage.read"
                type="button"
                class="copy-button primary-copy"
                @click="markRead(selectedMessage)"
              >
                标为已读
              </button>
              <button
                v-if="selectedMessage.isCall && selectedMessage.sender"
                type="button"
                class="copy-button primary-copy"
                @click="handleCopy(selectedMessage.sender, `detail-phone-${selectedMessage.id}`, `号码 ${selectedMessage.sender} 已复制`)"
              >
                {{ copiedTarget === `detail-phone-${selectedMessage.id}` ? '已复制' : '复制号码' }}
              </button>
              <button
                type="button"
                class="copy-button"
                @click="handleCopy(selectedMessage.body, `detail-text-${selectedMessage.id}`, '短信全文已复制')"
              >
                {{ copiedTarget === `detail-text-${selectedMessage.id}` ? '已复制' : '复制全文' }}
              </button>
              <button type="button" class="copy-button" @click="handleForwardToSelf(selectedMessage)">
                发给自己
              </button>
              <button type="button" class="copy-button danger-copy" @click="handleDeleteMessage(selectedMessage.id)">
                删除
              </button>
            </footer>
          </section>

          <K40Panel @toast="showToast" @unauthorized="showLogin('登录已过期，请重新输入密码')" />

          <div class="push-meta mobile-push-meta">
            <span
              :title="bark ? '服务端已配置 Bark 地址，每条短信的推送结果以卡片状态为准' : '服务端尚未配置 Bark 推送地址'"
            >
              {{ barkConfigLabel(bark) }}
            </span>
            <span v-if="lastUpdated">收件箱更新于 {{ lastUpdatedLabel }}</span>
          </div>
        </aside>
        </div>
        </template>
        </div>
      </section>
    </Transition>

    <Transition name="toast">
      <div v-if="toastMessage" class="toast" role="status" aria-live="polite">{{ toastMessage }}</div>
    </Transition>
  </main>
</template>
