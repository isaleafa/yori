<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import {
  ApiError,
  fetchAIHotResets,
  type AIHotAgentSummary,
  type AIHotEventView,
  type AIHotResetsResponse,
} from '../../api'

const emit = defineEmits<{
  unauthorized: []
  toast: [message: string]
}>()

const snapshot = ref<AIHotResetsResponse | null>(null)
const loading = ref(false)
const error = ref('')
const selectedAgentId = ref<string>('all')

const agents = computed(() => snapshot.value?.agents ?? [])

function isPendingStatus(status: string): boolean {
  return status === 'announced' || status === 'in_progress' || status === 'expired_unconfirmed'
}

function statusMeta(status: string): { label: string; tone: string } {
  switch (status) {
    case 'announced':
      return { label: '预告待落地', tone: 'is-warn' }
    case 'in_progress':
      return { label: '发放中', tone: 'is-warn' }
    case 'expired_unconfirmed':
      return { label: '已过窗口待确认', tone: 'is-warn' }
    case 'likely_completed':
      return { label: '大概率已落地', tone: 'is-ok' }
    case 'confirmed':
      return { label: '已确认', tone: 'is-ok' }
    default:
      return { label: status || '记录', tone: 'is-neutral' }
  }
}

function parseResetDate(raw?: string): { date: Date; dateOnly: boolean } | null {
  const value = (raw ?? '').trim()
  if (!value) return null
  if (/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    const parsed = new Date(`${value}T00:00:00+08:00`)
    return Number.isNaN(parsed.getTime()) ? null : { date: parsed, dateOnly: true }
  }
  const parsed = new Date(value)
  return Number.isNaN(parsed.getTime()) ? null : { date: parsed, dateOnly: false }
}

const MD_TIME_FMT = new Intl.DateTimeFormat('zh-CN', {
  timeZone: 'Asia/Shanghai',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
})

const MD_FMT = new Intl.DateTimeFormat('zh-CN', {
  timeZone: 'Asia/Shanghai',
  month: '2-digit',
  day: '2-digit',
})

const HM_FMT = new Intl.DateTimeFormat('zh-CN', {
  timeZone: 'Asia/Shanghai',
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
})

const DAY_KEY_FMT = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Asia/Shanghai',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
})

function formatDisplayTime(raw?: string): string {
  const parsed = parseResetDate(raw)
  if (!parsed) return raw ?? ''
  return parsed.dateOnly ? MD_FMT.format(parsed.date) : MD_TIME_FMT.format(parsed.date)
}

function formatRelativeDays(raw?: string): string {
  const parsed = parseResetDate(raw)
  if (!parsed) return ''
  const targetKey = DAY_KEY_FMT.format(parsed.date)
  const todayKey = DAY_KEY_FMT.format(new Date())
  const t1 = Date.parse(`${targetKey}T00:00:00Z`)
  const t2 = Date.parse(`${todayKey}T00:00:00Z`)
  const diff = Math.round((t2 - t1) / 86400000)
  if (diff <= 0) return '今天'
  if (diff === 1) return '昨天'
  return `${diff} 天前`
}

function formatFetchedClock(unix: number): string {
  if (!Number.isFinite(unix) || unix <= 0) return ''
  return HM_FMT.format(new Date(unix * 1000))
}

function eventPrimaryTime(ev: AIHotEventView): string {
  return formatDisplayTime(ev.confirmed_at || ev.occurred_on || ev.updated_at)
}

function safeLink(url?: string): string | undefined {
  const trimmed = (url ?? '').trim()
  if (trimmed.startsWith('https://') || trimmed.startsWith('http://')) return trimmed
  return undefined
}

const activeHighlights = computed(() =>
  agents.value.flatMap((agent) =>
    agent.events.filter((ev) => isPendingStatus(ev.status)).map((event) => ({ agent, event })),
  ),
)

const activeOutages = computed(() =>
  agents.value
    .filter((agent) => Boolean(agent.outage))
    .map((agent) => ({ agent, outage: agent.outage! })),
)

const selectedAgent = computed<AIHotAgentSummary | null>(() => {
  if (selectedAgentId.value === 'all') return null
  return agents.value.find((ag) => ag.id === selectedAgentId.value) ?? null
})

function overviewRowBadge(ag: AIHotAgentSummary): { label: string; tone: string } {
  if (ag.outage && !ag.outage.recovered_at) return { label: '服务异常', tone: 'is-bad' }
  const pending = ag.events.find((ev) => isPendingStatus(ev.status))
  if (pending) return statusMeta(pending.status)
  const rel = formatRelativeDays(ag.latest_confirmed_at)
  if (rel) return { label: rel, tone: 'is-ok' }
  return { label: '暂无记录', tone: 'is-neutral' }
}

function overviewRowDetail(ag: AIHotAgentSummary): string {
  const pending = ag.events.find((ev) => isPendingStatus(ev.status))
  if (pending) return pending.estimate_label || pending.schedule_label || pending.title
  if (ag.latest_confirmed_at) {
    return `上次确认：${formatDisplayTime(ag.latest_confirmed_at)} · 累计 ${ag.total_count} 次`
  }
  return ag.error || `累计 ${ag.total_count} 次记录`
}

async function load(force = false): Promise<void> {
  if (loading.value) return
  loading.value = true
  error.value = ''
  try {
    snapshot.value = await fetchAIHotResets(force)
    if (force) emit('toast', '已同步 AIHOT 额度重置监控')
  } catch (err) {
    if (err instanceof ApiError && err.status === 401) {
      emit('unauthorized')
      return
    }
    error.value = err instanceof Error && err.message ? err.message : '读取 AIHOT 额度重置监控失败'
  } finally {
    loading.value = false
  }
}

onMounted(() => {
  void load(false)
})

defineExpose({ reload: () => load(true) })
</script>

<template>
  <div class="tools-panel">
    <section class="tools-card" aria-label="Agent 额度重置监控">
      <header class="tools-card-head">
        <div class="tools-card-title">
          <span
            class="tools-dot"
            :class="
              activeOutages.some((item) => !item.outage.recovered_at)
                ? 'is-bad'
                : activeHighlights.length > 0
                  ? 'is-warn'
                  : snapshot
                    ? 'is-ok'
                    : ''
            "
          ></span>
          <div>
            <h2>Agent 额度重置监控</h2>
            <p class="tools-sub">
              {{
                snapshot
                  ? `数据来自 AIHOT · 缓存更新于 ${formatFetchedClock(snapshot.fetched_at)}${snapshot.stale ? '（部分缓存）' : ''}`
                  : '同步 Codex / Antigravity / Claude / Grok Bot / MiniMax'
              }}
            </p>
          </div>
        </div>
        <button type="button" class="tools-mini-btn" :disabled="loading" @click="load(true)">
          {{ loading ? '刷新中' : '刷新' }}
        </button>
      </header>

      <div v-if="agents.length > 0" class="reset-filter-row" role="tablist" aria-label="选择 Agent">
        <button
          type="button"
          class="reset-chip"
          :class="{ active: selectedAgentId === 'all' }"
          @click="selectedAgentId = 'all'"
        >
          <span v-if="activeHighlights.length > 0 || activeOutages.length > 0" class="reset-chip-dot"></span>
          全部 ({{ agents.length }})
        </button>
        <button
          v-for="ag in agents"
          :key="ag.id"
          type="button"
          class="reset-chip"
          :class="{ active: selectedAgentId === ag.id }"
          @click="selectedAgentId = ag.id"
        >
          <span v-if="ag.pending_count > 0 || ag.outage" class="reset-chip-dot"></span>
          {{ ag.name }}
        </button>
      </div>

      <p v-if="error" class="tools-error" role="alert">{{ error }}</p>
      <p v-else-if="loading && !snapshot" class="tools-state">正在读取 AIHOT 额度重置监控…</p>

      <template v-else-if="selectedAgentId === 'all' && agents.length > 0">
        <div v-if="activeOutages.length > 0" class="reset-section">
          <h3 class="reset-section-title">近期服务异常提示</h3>
          <article
            v-for="item in activeOutages"
            :key="`${item.agent.id}-outage`"
            class="reset-event-card is-alert"
          >
            <div class="reset-event-head">
              <strong>{{ item.agent.name }}</strong>
              <span class="tools-badge" :class="item.outage.recovered_at ? 'is-ok' : 'is-bad'">
                {{ item.outage.recovered_at ? '故障已恢复' : '公开故障确认' }}
              </span>
              <span class="reset-time">{{ formatDisplayTime(item.outage.published_at) }}</span>
            </div>
            <p v-if="item.outage.text" class="reset-post-text">{{ item.outage.text }}</p>
            <a
              v-if="safeLink(item.outage.url)"
              :href="safeLink(item.outage.url)"
              target="_blank"
              rel="noopener noreferrer"
              class="reset-ext-link"
            >
              查看原帖 ↗
            </a>
          </article>
        </div>

        <div v-if="activeHighlights.length > 0" class="reset-section">
          <h3 class="reset-section-title">待落地预告</h3>
          <article
            v-for="pair in activeHighlights"
            :key="pair.event.id"
            class="reset-event-card is-pending"
          >
            <div class="reset-event-head">
              <button type="button" class="reset-agent-link" @click="selectedAgentId = pair.agent.id">
                {{ pair.agent.name }}
              </button>
              <span class="tools-badge" :class="statusMeta(pair.event.status).tone">
                {{ statusMeta(pair.event.status).label }}
              </span>
              <span v-if="pair.event.label" class="tools-badge is-neutral">{{ pair.event.label }}</span>
              <span class="reset-time">{{ eventPrimaryTime(pair.event) }}</span>
            </div>
            <h4 class="reset-event-title">{{ pair.event.title }}</h4>
            <p v-if="pair.event.scope" class="reset-meta-line">适用范围：{{ pair.event.scope }}</p>
            <p v-if="pair.event.schedule_label" class="reset-meta-line is-emphasis">
              <span>官方预计</span>
              <strong>{{ pair.event.schedule_label }}</strong>
            </p>
            <p v-if="pair.event.estimate_label" class="reset-meta-line is-emphasis">
              <span>AIHOT 推算</span>
              <strong>{{ pair.event.estimate_label }}</strong>
            </p>
            <p v-if="pair.event.estimate_reason" class="reset-reason">{{ pair.event.estimate_reason }}</p>
            <div v-if="pair.event.post_text" class="reset-quote">
              <div class="reset-quote-head">
                <span v-if="pair.event.post_author">@{{ pair.event.post_author }}</span>
                <span v-if="pair.event.post_stage">· {{ pair.event.post_stage }}</span>
                <a
                  v-if="safeLink(pair.event.post_url)"
                  :href="safeLink(pair.event.post_url)"
                  target="_blank"
                  rel="noopener noreferrer"
                  class="reset-ext-link"
                >
                  原帖 ↗
                </a>
              </div>
              <p class="reset-post-text">{{ pair.event.post_text }}</p>
            </div>
          </article>
        </div>

        <div class="reset-section">
          <h3 class="reset-section-title">全部 Agent 状态</h3>
          <div class="reset-agent-list">
            <button
              v-for="ag in agents"
              :key="ag.id"
              type="button"
              class="reset-agent-row"
              @click="selectedAgentId = ag.id"
            >
              <div class="reset-agent-main">
                <div class="reset-agent-title-line">
                  <strong>{{ ag.name }}</strong>
                  <span class="tools-badge" :class="overviewRowBadge(ag).tone">
                    {{ overviewRowBadge(ag).label }}
                  </span>
                </div>
                <p class="reset-agent-sub" :class="{ 'is-pending': ag.pending_count > 0 }">
                  {{ overviewRowDetail(ag) }}
                </p>
              </div>
              <span class="reset-chevron" aria-hidden="true">›</span>
            </button>
          </div>
        </div>
      </template>

      <template v-else-if="selectedAgent">
        <div class="reset-agent-banner">
          <div>
            <h3>{{ selectedAgent.name }}</h3>
            <p class="tools-sub">
              {{
                selectedAgent.latest_confirmed_at
                  ? `上次确认：${formatDisplayTime(selectedAgent.latest_confirmed_at)}（${formatRelativeDays(selectedAgent.latest_confirmed_at)}）· 累计 ${selectedAgent.total_count} 次`
                  : `历史累计 ${selectedAgent.total_count} 次`
              }}
            </p>
            <p v-if="selectedAgent.error" class="reset-warn-inline">刷新提示：{{ selectedAgent.error }}</p>
          </div>
          <a
            v-if="safeLink(selectedAgent.page_url)"
            :href="safeLink(selectedAgent.page_url)"
            target="_blank"
            rel="noopener noreferrer"
            class="tools-mini-btn"
          >
            AIHOT 原页 ↗
          </a>
        </div>

        <article v-if="selectedAgent.outage" class="reset-event-card is-alert">
          <div class="reset-event-head">
            <span class="tools-badge" :class="selectedAgent.outage.recovered_at ? 'is-ok' : 'is-bad'">
              {{ selectedAgent.outage.recovered_at ? '故障已恢复' : '公开故障确认' }}
            </span>
            <span class="reset-time">{{ formatDisplayTime(selectedAgent.outage.published_at) }}</span>
          </div>
          <p v-if="selectedAgent.outage.text" class="reset-post-text">{{ selectedAgent.outage.text }}</p>
          <a
            v-if="safeLink(selectedAgent.outage.url)"
            :href="safeLink(selectedAgent.outage.url)"
            target="_blank"
            rel="noopener noreferrer"
            class="reset-ext-link"
          >
            查看原帖 ↗
          </a>
        </article>

        <div class="reset-section">
          <h3 class="reset-section-title">近期重置记录</h3>
          <p v-if="selectedAgent.events.length === 0" class="tools-state">暂无公开重置记录</p>
          <article
            v-for="ev in selectedAgent.events"
            :key="ev.id"
            class="reset-event-card"
            :class="{ 'is-pending': isPendingStatus(ev.status) }"
          >
            <div class="reset-event-head">
              <span class="tools-badge" :class="statusMeta(ev.status).tone">
                {{ statusMeta(ev.status).label }}
              </span>
              <span v-if="ev.label" class="tools-badge is-neutral">{{ ev.label }}</span>
              <span class="reset-time">{{ eventPrimaryTime(ev) }}</span>
            </div>
            <h4 class="reset-event-title">{{ ev.title }}</h4>
            <p v-if="ev.scope" class="reset-meta-line">适用范围：{{ ev.scope }}</p>
            <p v-if="ev.schedule_label" class="reset-meta-line" :class="{ 'is-emphasis': isPendingStatus(ev.status) }">
              <span>官方预计</span>
              <strong>{{ ev.schedule_label }}</strong>
            </p>
            <p v-if="ev.estimate_label" class="reset-meta-line" :class="{ 'is-emphasis': isPendingStatus(ev.status) }">
              <span>AIHOT 推算</span>
              <strong>{{ ev.estimate_label }}</strong>
            </p>
            <p v-if="ev.estimate_reason" class="reset-reason">{{ ev.estimate_reason }}</p>
            <div v-if="ev.post_text" class="reset-quote">
              <div class="reset-quote-head">
                <span v-if="ev.post_author">@{{ ev.post_author }}</span>
                <span v-if="ev.post_stage">· {{ ev.post_stage }}</span>
                <a
                  v-if="safeLink(ev.post_url)"
                  :href="safeLink(ev.post_url)"
                  target="_blank"
                  rel="noopener noreferrer"
                  class="reset-ext-link"
                >
                  原帖 ↗
                </a>
              </div>
              <p class="reset-post-text">{{ ev.post_text }}</p>
            </div>
          </article>
        </div>
      </template>
    </section>
  </div>
</template>
