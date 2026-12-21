<script setup lang="ts">
import { computed, ref } from 'vue'
import { ApiError, sendK40Sms } from './api'
import { formatFullDate } from './format'
import type { Message } from './types'
import { usageByLine, type LineTail } from './usage'

const props = defineProps<{
  messages: Message[]
  activeLine?: 'all' | LineTail
}>()

const emit = defineEmits<{
  toast: [message: string]
  unauthorized: []
}>()

const queryingKey = ref<string | null>(null)

const allReports = computed(() => usageByLine(props.messages, Date.now()))
const visibleReports = computed(() => {
  if (!props.activeLine || props.activeLine === 'all') return allReports.value
  return allReports.value.filter((r) => r.tail === props.activeLine)
})

async function sendQuery(tail: LineTail, kind: 'data' | 'bill'): Promise<void> {
  const key = `${tail}-${kind}`
  if (queryingKey.value) return
  queryingKey.value = key
  try {
    if (tail === '1001') {
      const cmd = kind === 'data' ? 'CXLL' : 'YE'
      await sendK40Sms('10086', cmd, 1)
      emit('toast', `已通过尾号 1001 向 10086 发送 ${cmd}，几秒后自动更新`)
    } else if (tail === '2002') {
      const cmd = kind === 'data' ? '108' : '102'
      await sendK40Sms('10001', cmd, 2)
      emit('toast', `已通过尾号 2002 向 10001 发送 ${cmd}，几秒后自动更新`)
    }
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '发送查询失败，请确认 K40 在线')
  } finally {
    queryingKey.value = null
  }
}

function usedPercent(used: string, total: string): number {
  const u = Number(used)
  const t = Number(total)
  if (!Number.isFinite(u) || !Number.isFinite(t) || t <= 0) return 0
  return Math.max(0, Math.min(100, Math.round((u / t) * 100)))
}
</script>

<template>
  <div v-if="visibleReports.length > 0" class="usage-stack">
    <section v-for="item in visibleReports" :key="item.tail" class="usage usage-card">
      <div class="usage-card-top">
        <div class="usage-headline">
          <span class="usage-tail-chip">{{ item.label }}</span>
          <span class="usage-carrier-name">{{ item.carrier }}</span>
        </div>
        <div class="usage-metrics">
          <span v-if="item.data">余 <strong>{{ item.data.left }}</strong> GB</span>
          <span v-if="item.bill">余额 <strong>{{ item.bill.balance }}</strong> 元</span>
        </div>
      </div>

      <div v-if="item.data" class="usage-block">
        <div class="usage-bar-track" aria-hidden="true">
          <div class="usage-bar-fill" :style="{ width: `${usedPercent(item.data.used, item.data.total)}%` }"></div>
        </div>
        <div class="usage-block-meta">
          <span>国内通用流量已用 {{ item.data.used }} / {{ item.data.total }} GB</span>
          <small>{{ item.data.carrierSender }} · {{ formatFullDate(item.data.date) }}</small>
        </div>
      </div>

      <div v-if="item.bill" class="usage-block">
        <div class="usage-block-meta">
          <span v-if="item.bill.spent">本月产生话费 {{ item.bill.spent }} 元 · 余额 {{ item.bill.balance }} 元</span>
          <span v-else>当前账户余额 {{ item.bill.balance }} 元</span>
          <small>{{ item.bill.carrierSender }} · {{ formatFullDate(item.bill.date) }}</small>
        </div>
      </div>

      <div v-if="item.k40Slot" class="usage-footer usage-footer-grid">
        <button
          type="button"
          class="usage-refresh-btn"
          :disabled="queryingKey !== null"
          @click="sendQuery(item.tail, 'data')"
        >
          {{ queryingKey === `${item.tail}-data` ? '查询中…' : '查流量' }}
        </button>
        <button
          type="button"
          class="usage-refresh-btn"
          :disabled="queryingKey !== null"
          @click="sendQuery(item.tail, 'bill')"
        >
          {{ queryingKey === `${item.tail}-bill` ? '查询中…' : '查话费' }}
        </button>
      </div>
    </section>
  </div>
  <div v-else class="empty-state">
    <p class="empty-kicker">话费流量</p>
    <h3>本月暂无运营商查询记录</h3>
    <p>可在 K40 面板向 10086 或 10001 发送查询短信后刷新查看。</p>
  </div>
</template>
