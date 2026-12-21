<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useEventSource } from './composables/useEventSource'
import FeedRichDetail from './components/FeedRichDetail.vue'
import {
  ApiError,
  deleteFeedItems,
  fetchFeedItems,
  markFeedRead,
  sendPboxItem,
  starFeedItem,
  type FeedCounts,
  type FeedItem,
  type FeedQuery,
  type MarkFeedReadInput,
} from './api'
import { copyText } from './clipboard'
import { formatFullDate, formatReceivedAt, toIsoDate } from './format'
import {
  parseRichFeedDoc,
  summarizeRichFeedDoc,
  type RichFeedDoc,
} from './feedRich'

const emit = defineEmits<{
  toast: [message: string]
  unauthorized: []
  'unread-change': [count: number]
}>()

type FilterKey = 'all' | 'alert' | 'paper' | 'brief' | 'schedule' | 'ops' | 'duty' | 'mail' | 'starred'

const FILTERS: { key: FilterKey; label: string }[] = [
  { key: 'all', label: '全部' },
  { key: 'alert', label: '告警' },
  { key: 'paper', label: '论文' },
  { key: 'brief', label: '资讯' },
  { key: 'schedule', label: '日程' },
  { key: 'ops', label: '运维' },
  { key: 'duty', label: '值班' },
  { key: 'mail', label: '邮件' },
  { key: 'starred', label: '星标' },
]

const CHANNEL_LABELS: Record<string, string> = {
  paper: '论文',
  brief: '资讯',
  schedule: '日程',
  ops: '运维',
  duty: '值班',
  mail: '邮件',
  general: '综合',
}

const LEVEL_LABELS: Record<string, string> = {
  info: '信息',
  success: '成功',
  warn: '提醒',
  alert: '告警',
  error: '错误',
}

const PAGE_SIZE = 50

function emptyCounts(): FeedCounts {
  return { all: 0, alert: 0, paper: 0, brief: 0, schedule: 0, ops: 0, duty: 0, mail: 0, general: 0, starred: 0, unread: 0 }
}

const activeChannel = ref<FilterKey>('all')
const searchQuery = ref('')
const appliedSearch = ref('')
const items = ref<FeedItem[]>([])
const counts = ref<FeedCounts>(emptyCounts())
const unreadTotal = ref(0)
const hasMore = ref(false)
const loading = ref(false)
const loadingMore = ref(false)
const markingAll = ref(false)
const errorText = ref('')
const expandedId = ref<number | null>(null)
const pendingKeys = ref<Record<string, boolean>>({})
const isDesktop = ref(typeof window !== 'undefined' && window.matchMedia('(min-width: 1024px)').matches)
let desktopMediaQuery: MediaQueryList | null = null

function updateDesktopMatch(event?: MediaQueryListEvent): void {
  isDesktop.value = event ? event.matches : Boolean(desktopMediaQuery?.matches)
}

const activeItem = computed<FeedItem | null>(() => {
  if (expandedId.value === null) return null
  return items.value.find((entry) => entry.id === expandedId.value) ?? null
})

let requestSeq = 0
let searchTimer: number | undefined
let requestController: AbortController | null = null
let refreshQueued = false

function isBusy(id: number, action: string): boolean {
  return pendingKeys.value[`${action}:${id}`] === true
}

function setBusy(id: number, action: string, value: boolean): void {
  const key = `${action}:${id}`
  const next = { ...pendingKeys.value }
  if (value) next[key] = true
  else delete next[key]
  pendingKeys.value = next
}

function channelLabel(channel: string): string {
  return CHANNEL_LABELS[channel] || '播报'
}

function levelLabel(level: string): string {
  return LEVEL_LABELS[level] || '信息'
}

function filterCount(key: FilterKey): number {
  return counts.value[key] ?? 0
}

async function load(options: { silent?: boolean; append?: boolean } = {}): Promise<void> {
  const { silent = false, append = false } = options
  if (append && (loadingMore.value || loading.value || !hasMore.value)) return
  if (!append && loading.value) {
    if (silent) refreshQueued = true
    return
  }

  const seq = ++requestSeq
  let before: number | undefined
  if (append) {
    const last = items.value[items.value.length - 1]
    if (!last) {
      hasMore.value = false
      return
    }
    before = last.id
    loadingMore.value = true
  } else if (!silent) {
    loading.value = true
    errorText.value = ''
  }

  try {
    const query: FeedQuery = { limit: PAGE_SIZE }
    if (activeChannel.value === 'starred') query.starred = true
    else if (activeChannel.value !== 'all') query.channel = activeChannel.value
    if (appliedSearch.value) query.q = appliedSearch.value
    if (before !== undefined) query.before = before

    requestController?.abort()
    requestController = new AbortController()
    const result = await fetchFeedItems(query, { signal: requestController.signal })
    if (seq !== requestSeq) return

    if (append) {
      const known = new Set(items.value.map((item) => item.id))
      const fresh = result.items.filter((item) => !known.has(item.id))
      items.value = [...items.value, ...fresh]
      hasMore.value = result.has_more && result.items.length > 0
    } else {
      const known = new Map(items.value.map((item) => [item.id, item]))
      for (const item of result.items) known.set(item.id, { ...known.get(item.id), ...item })
      items.value = [...known.values()].sort((left, right) => right.id - left.id)
      hasMore.value = hasMore.value || result.has_more
      if (expandedId.value !== null && !result.items.some((item) => item.id === expandedId.value)) {
        expandedId.value = null
      }
    }
    counts.value = result.counts
    unreadTotal.value = result.unread_total
    errorText.value = ''
    emit('unread-change', unreadTotal.value)
  } catch (error) {
    if (seq !== requestSeq) return
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    const message = error instanceof ApiError ? error.message : '读取播报失败，请稍后重试'
    if (!silent || items.value.length === 0) errorText.value = message
    if (append) emit('toast', message)
  } finally {
    if (append) loadingMore.value = false
    else if (seq === requestSeq) {
      loading.value = false
      if (refreshQueued) {
        refreshQueued = false
        void load({ silent: true })
      }
    }
  }
}

function selectChannel(key: FilterKey): void {
  if (activeChannel.value === key) return
  activeChannel.value = key
  expandedId.value = null
  items.value = []
  hasMore.value = false
  requestController?.abort()
  void load()
}

function applySearch(): void {
  const next = searchQuery.value.trim()
  if (next === appliedSearch.value) return
  appliedSearch.value = next
  expandedId.value = null
  items.value = []
  hasMore.value = false
  requestController?.abort()
  void load()
}

function onSearchInput(): void {
  if (searchTimer !== undefined) window.clearTimeout(searchTimer)
  searchTimer = window.setTimeout(() => {
    searchTimer = undefined
    applySearch()
  }, 320)
}

const canMarkAll = computed(() => {
  if (markingAll.value || loading.value) return false
  if (activeChannel.value === 'all') return unreadTotal.value > 0
  if (activeChannel.value === 'starred') return items.value.some((item) => !item.read)
  return items.value.length > 0
})

async function markAllRead(): Promise<void> {
  if (markingAll.value) return
  let input: MarkFeedReadInput
  if (activeChannel.value === 'starred') {
    const ids = items.value.filter((item) => !item.read).map((item) => item.id)
    if (ids.length === 0) {
      emit('toast', '本栏没有未读播报')
      return
    }
    input = { ids }
  } else if (activeChannel.value === 'all') {
    input = { all: true }
  } else {
    input = { all: true, channel: activeChannel.value }
  }

  markingAll.value = true
  try {
    await markFeedRead(input)
    items.value = items.value.map((item) => ({ ...item, read: true }))
    await load({ silent: true })
    emit('toast', '本栏已标为已读')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '标记已读失败，请稍后重试')
  } finally {
    markingAll.value = false
  }
}

async function markItemRead(item: FeedItem): Promise<void> {
  if (item.read) return
  const target = items.value.find((entry) => entry.id === item.id)
  if (!target || target.read) return

  const previousUnread = unreadTotal.value
  const previousCountUnread = counts.value.unread
  target.read = true
  unreadTotal.value = Math.max(0, previousUnread - 1)
  counts.value = { ...counts.value, unread: Math.max(0, previousCountUnread - 1) }
  emit('unread-change', unreadTotal.value)

  try {
    await markFeedRead({ ids: [item.id] })
  } catch (error) {
    const current = items.value.find((entry) => entry.id === item.id)
    if (current) current.read = false
    unreadTotal.value = previousUnread
    counts.value = { ...counts.value, unread: previousCountUnread }
    emit('unread-change', unreadTotal.value)
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '标记已读失败，请稍后重试')
  }
}

function openItem(item: FeedItem): void {
  if (!isDesktop.value && expandedId.value === item.id) {
    expandedId.value = null
    return
  }
  expandedId.value = item.id
  if (!item.read) void markItemRead(item)
}

function isEditableTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false
  const tag = target.tagName
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable
}

function onFeedKeydown(event: KeyboardEvent): void {
  if (!isDesktop.value || event.metaKey || event.ctrlKey || event.altKey) return
  if (isEditableTarget(event.target)) return
  if (event.key === 'Escape' && expandedId.value !== null) {
    expandedId.value = null
    return
  }
  if (event.key !== 'j' && event.key !== 'k') return
  if (items.value.length === 0) return
  event.preventDefault()
  const idx = expandedId.value === null ? -1 : items.value.findIndex((entry) => entry.id === expandedId.value)
  let nextIdx = 0
  if (event.key === 'j') {
    nextIdx = idx < 0 ? 0 : Math.min(items.value.length - 1, idx + 1)
  } else {
    nextIdx = idx <= 0 ? 0 : idx - 1
  }
  const nextItem = items.value[nextIdx]
  if (!nextItem) return
  openItem(nextItem)
  const cardEl = document.querySelector<HTMLElement>(`[data-feed-id="${nextItem.id}"]`)
  cardEl?.scrollIntoView({ block: 'nearest', behavior: 'smooth' })
}

async function toggleStar(item: FeedItem): Promise<void> {
  if (isBusy(item.id, 'star')) return
  const next = !item.starred
  const previousItems = items.value
  const previousCounts = counts.value
  setBusy(item.id, 'star', true)
  const target = items.value.find((entry) => entry.id === item.id)
  if (target) target.starred = next
  counts.value = {
    ...counts.value,
    starred: Math.max(0, counts.value.starred + (next ? 1 : -1)),
  }
  if (activeChannel.value === 'starred' && !next) {
    items.value = items.value.filter((entry) => entry.id !== item.id)
    if (expandedId.value === item.id) expandedId.value = null
  }
  try {
    await starFeedItem(item.id, next)
    emit('toast', next ? '已星标收藏' : '已取消星标')
  } catch (error) {
    items.value = previousItems
    counts.value = previousCounts
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '更新星标失败，请稍后重试')
  } finally {
    setBusy(item.id, 'star', false)
  }
}

async function handleTransfer(item: FeedItem): Promise<void> {
  if (isBusy(item.id, 'transfer')) return
  setBusy(item.id, 'transfer', true)
  try {
    const payload = `【${channelLabel(item.channel)}】${item.title || '播报'}\n${item.body_md}`.trim()
    await sendPboxItem(payload)
    emit('toast', '已转存到「发给自己」')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '转存失败，请稍后重试')
  } finally {
    setBusy(item.id, 'transfer', false)
  }
}

async function handleCopy(item: FeedItem): Promise<void> {
  const text = item.body_md || item.title || ''
  if (!text) {
    emit('toast', '没有可复制的内容')
    return
  }
  const ok = await copyText(text)
  emit('toast', ok ? '原文已复制' : '复制失败，请长按文字手动复制')
}

async function handleDelete(item: FeedItem): Promise<void> {
  if (isBusy(item.id, 'delete')) return
  if (!window.confirm(`确认删除播报「${item.title || '无标题'}」？`)) return
  setBusy(item.id, 'delete', true)
  const previousItems = items.value
  const previousCounts = counts.value
  const previousUnread = unreadTotal.value
  const previousExpanded = expandedId.value
  items.value = items.value.filter((entry) => entry.id !== item.id)
  if (expandedId.value === item.id) expandedId.value = null
  try {
    await deleteFeedItems([item.id])
    if (item) {
      const nextCounts = { ...counts.value }
      nextCounts.all = Math.max(0, nextCounts.all - 1)
      const channelKey = item.channel as keyof FeedCounts
      if (channelKey in nextCounts) {
        nextCounts[channelKey] = Math.max(0, nextCounts[channelKey] - 1)
      }
      if (item.level === 'warn' || item.level === 'alert' || item.level === 'error') {
        nextCounts.alert = Math.max(0, nextCounts.alert - 1)
      }
      if (item.starred) nextCounts.starred = Math.max(0, nextCounts.starred - 1)
      if (!item.read) {
        nextCounts.unread = Math.max(0, nextCounts.unread - 1)
        unreadTotal.value = Math.max(0, unreadTotal.value - 1)
        emit('unread-change', unreadTotal.value)
      }
      counts.value = nextCounts
    }
    emit('toast', '已删除')
  } catch (error) {
    items.value = previousItems
    counts.value = previousCounts
    unreadTotal.value = previousUnread
    expandedId.value = previousExpanded
    emit('unread-change', unreadTotal.value)
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '删除失败，请稍后重试')
  } finally {
    setBusy(item.id, 'delete', false)
  }
}

/* ---------- Structured rich document cache & safe renderers ---------- */

const richDocCache = new Map<string, RichFeedDoc>()
const renderCache = new Map<number, { version: string; doc: RichFeedDoc; summary: string }>()

function parsedRichDoc(item: FeedItem): RichFeedDoc {
  const key = `${item.id}:${item.channel}:${item.level}:${item.source}:${item.body_md.length}:${item.title}`
  let cached = richDocCache.get(key)
  if (cached) return cached
  cached = parseRichFeedDoc(item)
  if (richDocCache.size >= 200) {
    const oldestKey = richDocCache.keys().next().value
    if (oldestKey !== undefined) richDocCache.delete(oldestKey)
  }
  richDocCache.set(key, cached)
  return cached
}

function renderData(item: FeedItem): { doc: RichFeedDoc; summary: string } {
  const version = `${item.id}:${item.body_md.length}:${item.title}:${item.channel}:${item.level}`
  const cached = renderCache.get(item.id)
  if (cached?.version === version) return cached
  const value = { version, doc: parsedRichDoc(item), summary: '' }
  value.summary = summarizeRichFeedDoc(value.doc, summaryText(item.body_md))
  renderCache.set(item.id, value)
  return value
}

function summaryText(body: string): string {
  const clean = (body || '')
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/`([^`]*)`/g, '$1')
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/https?:\/\/\S+/g, ' ')
    .replace(/^\s{0,3}(?:#{1,6}|>|[-*+]|\d+[.)])\s+/gm, '')
    .replace(/[*_~]+/g, '')
    .replace(/\s+/g, ' ')
    .trim()
  return clean || '（无正文）'
}

const liveEvents = useEventSource('/api/feed/events', {
  event: 'feed',
  onMessage: () => void load({ silent: true }),
  onVisible: () => void load({ silent: true }),
  onUnauthorized: () => emit('unauthorized'),
})

onMounted(() => {
  desktopMediaQuery = window.matchMedia('(min-width: 1024px)')
  updateDesktopMatch()
  desktopMediaQuery.addEventListener('change', updateDesktopMatch)
  window.addEventListener('keydown', onFeedKeydown)
  void load()
})

onBeforeUnmount(() => {
  desktopMediaQuery?.removeEventListener('change', updateDesktopMatch)
  desktopMediaQuery = null
  window.removeEventListener('keydown', onFeedKeydown)
  requestSeq += 1
  requestController?.abort()
  liveEvents.stop()
  if (searchTimer !== undefined) {
    window.clearTimeout(searchTimer)
    searchTimer = undefined
  }
  richDocCache.clear()
  renderCache.clear()
})

defineExpose({ reload: () => load() })
</script>

<template>
  <section class="feed-section" aria-label="播报">
    <div class="feed-toolbar">
      <input
        v-model="searchQuery"
        type="search"
        class="feed-search"
        placeholder="搜索播报标题、正文或来源…"
        aria-label="搜索播报"
        @input="onSearchInput"
        @keyup.enter="applySearch"
      />
      <button
        type="button"
        class="feed-mark-all"
        :disabled="!canMarkAll"
        @click="markAllRead"
      >
        {{ markingAll ? '处理中…' : '本栏全部已读' }}
      </button>
    </div>

    <div class="feed-filters" role="tablist" aria-label="播报频道筛选">
      <button
        v-for="filter in FILTERS"
        :key="filter.key"
        type="button"
        role="tab"
        class="feed-filter"
        :class="{ active: activeChannel === filter.key }"
        :aria-selected="activeChannel === filter.key"
        @click="selectChannel(filter.key)"
      >
        <span>{{ filter.label }}</span>
        <span class="feed-filter-count">{{ filterCount(filter.key) }}</span>
      </button>
    </div>

    <div class="feed-status">
      <span>共 {{ counts.all }} 条播报</span>
      <span v-if="unreadTotal > 0">{{ unreadTotal }} 条未读</span>
      <span v-else>已全部已读</span>
    </div>

    <div v-if="errorText" class="inline-alert feed-alert" role="alert">
      <span>{{ errorText }}</span>
      <button type="button" @click="load()">重试</button>
    </div>

    <div v-if="loading && items.length === 0" class="feed-loading" role="status" aria-live="polite">
      正在加载播报…
    </div>

    <div v-else-if="!loading && items.length === 0" class="empty-state feed-empty">
      <p class="empty-kicker">播报</p>
      <h3>暂时没有播报</h3>
      <p>{{ appliedSearch ? '换个关键词试试，或切换到其他频道。' : '新播报到达后会实时出现在这里。' }}</p>
    </div>

    <div v-else class="feed-workspace">
      <div class="feed-list-pane">
        <div class="feed-list">
          <article
            v-for="item in items"
            :key="item.id"
            :data-feed-id="item.id"
            class="feed-card"
            :class="[
              `feed-level-${item.level}`,
              {
                'is-unread': !item.read,
                'is-expanded': !isDesktop && expandedId === item.id,
                'is-selected': isDesktop && expandedId === item.id,
              },
            ]"
          >
            <div
              class="feed-card-main"
              tabindex="0"
              :aria-expanded="expandedId === item.id"
              @click="openItem(item)"
              @keydown.enter.prevent="openItem(item)"
              @keydown.space.prevent="openItem(item)"
            >
              <span class="feed-level-bar" aria-hidden="true"></span>
              <div class="feed-card-head">
                <div class="feed-card-tags">
                  <span class="feed-level-pill" :class="`feed-level-pill-${item.level}`">{{ levelLabel(item.level) }}</span>
                  <span class="feed-channel-pill">{{ channelLabel(item.channel) }}</span>
                  <span class="feed-source" :title="item.source">{{ item.source || '未知来源' }}</span>
                  <time :datetime="toIsoDate(item.created_at)" :title="formatFullDate(item.created_at)">
                    {{ formatReceivedAt(item.created_at) }}
                  </time>
                </div>
                <div class="feed-card-tools">
                  <span v-if="!item.read" class="feed-unread-dot" aria-label="未读"></span>
                  <button
                    type="button"
                    class="feed-star-btn"
                    :class="{ starred: item.starred }"
                    :aria-pressed="item.starred"
                    :aria-label="item.starred ? '取消星标' : '星标收藏'"
                    :disabled="isBusy(item.id, 'star')"
                    @click.stop="toggleStar(item)"
                  >
                    {{ item.starred ? '★' : '☆' }}
                  </button>
                </div>
              </div>
              <h3 class="feed-title">{{ item.title || '（无标题）' }}</h3>
              <p v-if="isDesktop || expandedId !== item.id" class="feed-summary">
                {{ renderData(item).summary }}
              </p>
              <span v-if="!isDesktop && expandedId !== item.id" class="feed-expand-hint">点击展开阅读</span>
            </div>

            <div v-if="!isDesktop && expandedId === item.id" class="feed-detail">
              <FeedRichDetail
                :item="item"
                :doc="renderData(item).doc"
                :busy-star="isBusy(item.id, 'star')"
                :busy-transfer="isBusy(item.id, 'transfer')"
                :busy-delete="isBusy(item.id, 'delete')"
                @toggle-star="toggleStar"
                @transfer="handleTransfer"
                @copy="handleCopy"
                @delete="handleDelete"
              />
            </div>
          </article>
        </div>

        <div v-if="hasMore && items.length > 0" class="feed-more">
          <button
            type="button"
            class="secondary-button feed-more-btn"
            :disabled="loadingMore || loading"
            @click="load({ append: true })"
          >
            {{ loadingMore ? '正在加载更多…' : '加载更多' }}
          </button>
        </div>
      </div>

      <aside v-if="isDesktop" class="feed-reader-pane" aria-label="播报正文阅读区">
        <div v-if="activeItem" class="feed-reader-card" :class="`feed-level-${activeItem.level}`">
          <header class="feed-reader-head">
            <div class="feed-card-tags">
              <span class="feed-level-pill" :class="`feed-level-pill-${activeItem.level}`">{{ levelLabel(activeItem.level) }}</span>
              <span class="feed-channel-pill">{{ channelLabel(activeItem.channel) }}</span>
              <span class="feed-source" :title="activeItem.source">{{ activeItem.source || '未知来源' }}</span>
              <time :datetime="toIsoDate(activeItem.created_at)" :title="formatFullDate(activeItem.created_at)">
                {{ formatFullDate(activeItem.created_at) }}
              </time>
            </div>
            <h2 class="feed-reader-title">{{ activeItem.title || '（无标题）' }}</h2>
          </header>

          <FeedRichDetail
            :item="activeItem"
            :doc="renderData(activeItem).doc"
            :busy-star="isBusy(activeItem.id, 'star')"
            :busy-transfer="isBusy(activeItem.id, 'transfer')"
            :busy-delete="isBusy(activeItem.id, 'delete')"
            @toggle-star="toggleStar"
            @transfer="handleTransfer"
            @copy="handleCopy"
            @delete="handleDelete"
          />
        </div>

        <div v-else class="feed-reader-empty">
          <p class="empty-kicker">桌面阅读区</p>
          <h3>从左侧选择一条播报阅读</h3>
          <p>点击任意卡片即在此展开完整排版；可使用 <kbd>J</kbd> / <kbd>K</kbd> 切换条目，<kbd>/</kbd> 快速搜索。</p>
        </div>
      </aside>
    </div>
  </section>
</template>
