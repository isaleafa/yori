<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import {
  ApiError,
  fetchUsageSchedule,
  saveUsageSchedule,
  sendK40Wol,
  type DailyUsageSchedule,
  type K40BatteryResponse,
  type K40ConfigResponse,
} from '../../api'

const props = defineProps<{
  battery: K40BatteryResponse | null
  batteryError: string
  loadingK40Battery: boolean
  k40Config: K40ConfigResponse | null
  k40ConfigError: string
  loadingK40Config: boolean
}>()

const emit = defineEmits<{
  'refresh-battery': []
  'refresh-config': []
  unauthorized: []
  toast: [message: string]
}>()

const CAPABILITY_LABELS: Record<string, string> = {
  battery_query: '电量查询', call_query: '通话查询', clone: '克隆', contact_add: '联系人添加',
  contact_query: '联系人查询', location: '定位', sms_query: '短信查询', sms_send: '发短信', wol: '网络唤醒',
}
const WOL_MAC_STORAGE_KEY = 'yori_k40_wol_mac'
const wolMac = ref('')
const wolIp = ref('')
const wolPort = ref('')
const wolSending = ref(false)
const wolError = ref('')
const wolResult = ref('')

const schedEnabled = ref(true)
const schedTime = ref('08:30')
const savedSched = ref<DailyUsageSchedule | null>(null)
const schedLoading = ref(false)
const schedSaving = ref(false)
const schedError = ref('')

function pad2(n: number): string {
  return String(Math.max(0, Math.floor(n))).padStart(2, '0')
}

async function loadUsageSchedule(): Promise<void> {
  if (schedLoading.value) return
  schedLoading.value = true
  schedError.value = ''
  try {
    const cfg = await fetchUsageSchedule()
    savedSched.value = cfg
    schedEnabled.value = cfg.enabled
    schedTime.value = `${pad2(cfg.hour)}:${pad2(cfg.minute)}`
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) { emit('unauthorized'); return }
    schedError.value = error instanceof Error && error.message ? error.message : '读取定时查询配置失败'
  } finally {
    schedLoading.value = false
  }
}

async function handleSaveSchedule(): Promise<void> {
  if (schedSaving.value) return
  schedError.value = ''
  const [hStr, mStr] = schedTime.value.split(':')
  const hour = Number(hStr)
  const minute = Number(mStr)
  if (!Number.isInteger(hour) || hour < 0 || hour > 23 || !Number.isInteger(minute) || minute < 0 || minute > 59) {
    schedError.value = '请选择有效的查询时间'
    return
  }
  schedSaving.value = true
  try {
    const updated = await saveUsageSchedule({ enabled: schedEnabled.value, hour, minute })
    savedSched.value = updated
    schedEnabled.value = updated.enabled
    schedTime.value = `${pad2(updated.hour)}:${pad2(updated.minute)}`
    emit('toast', updated.enabled ? `已设为每日 ${schedTime.value} 自动查话费与流量` : '已关闭每日自动查询')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) { emit('unauthorized'); return }
    schedError.value = error instanceof Error && error.message ? error.message : '保存定时查询失败'
  } finally {
    schedSaving.value = false
  }
}

onMounted(() => {
  void loadUsageSchedule()
})

const batteryInfo = computed<Record<string, unknown>>(() => {
  const data = props.battery?.data
  return data && typeof data === 'object' ? data : {}
})
function flexText(value: unknown): string {
  if (value === null || value === undefined) return ''
  if (typeof value === 'string') return value.trim()
  if (typeof value === 'number' && Number.isFinite(value)) return Number.isInteger(value) ? String(value) : String(Number(value.toFixed(2)))
  if (typeof value === 'boolean') return value ? 'true' : 'false'
  return String(value)
}
function batteryField(...keys: string[]): string {
  for (const key of keys) {
    const text = flexText(batteryInfo.value[key])
    if (text && text !== '未知') return text
  }
  return '—'
}
const batteryStateLabel = computed(() => {
  const current = props.battery
  if (!current) return '尚未查询'
  if (!current.configured) return '服务端未配置 K40 隧道'
  if (!current.online) return 'K40 未连上隧道'
  if (current.error) return current.error
  return 'K40 在线'
})
const k40CapabilityEntries = computed(() => Object.entries(props.k40Config?.capabilities ?? {}).map(([key, enabled]) => ({
  key, enabled: Boolean(enabled), label: CAPABILITY_LABELS[key] ?? key,
})))

async function handleWol(): Promise<void> {
  if (wolSending.value) return
  wolError.value = ''
  wolResult.value = ''
  const mac = wolMac.value.trim()
  if (!mac) { wolError.value = '请填写 MAC 地址'; return }
  let port: number | undefined
  if (wolPort.value.trim()) {
    port = Number(wolPort.value.trim())
    if (!Number.isInteger(port) || port < 1 || port > 65535) { wolError.value = '端口需为 1–65535 的整数'; return }
  }
  wolSending.value = true
  try {
    const result = await sendK40Wol(mac, wolIp.value, port)
    wolResult.value = result.msg || '已发送 WoL 魔术包'
    try { window.localStorage.setItem(WOL_MAC_STORAGE_KEY, mac.toUpperCase()) } catch { /* private mode */ }
    emit('toast', wolResult.value)
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) { emit('unauthorized'); return }
    wolError.value = error instanceof Error && error.message ? error.message : '发送 WoL 唤醒包失败'
  } finally {
    wolSending.value = false
  }
}

if (typeof window !== 'undefined') {
  try { wolMac.value = window.localStorage.getItem(WOL_MAC_STORAGE_KEY) || '' } catch { /* private mode */ }
}
</script>

<template>
<div class="tools-panel tools-k40-grid">
      <section class="tools-card" aria-label="红米 K40 电量">
        <header class="tools-card-head">
          <div class="tools-card-title">
            <span class="tools-dot" :class="battery ? (battery.online ? 'is-ok' : 'is-bad') : ''"></span>
            <div>
              <h2>红米 K40 电量</h2>
              <p class="tools-sub">{{ batteryStateLabel }}</p>
            </div>
          </div>
          <button type="button" class="tools-mini-btn" :disabled="loadingK40Battery" @click="$emit('refresh-battery')">
            {{ loadingK40Battery ? '查询中' : '刷新' }}
          </button>
        </header>

        <p v-if="batteryError" class="tools-error" role="alert">{{ batteryError }}</p>
        <p v-else-if="loadingK40Battery && !battery" class="tools-state">正在查询 K40 电量…</p>
        <template v-else-if="battery">
          <div class="tools-status-row">
            <span class="tools-badge" :class="battery.configured && battery.online ? 'is-ok' : 'is-bad'">
              {{ battery.configured ? (battery.online ? '在线' : '离线') : '未配置隧道' }}
            </span>
            <span v-if="battery.error" class="tools-meta">{{ battery.error }}</span>
          </div>
          <div v-if="battery.online" class="tools-metric-grid">
            <div class="tools-metric">
              <span>电量</span>
              <strong>{{ batteryField('level', 'scale') }}</strong>
            </div>
            <div class="tools-metric">
              <span>状态</span>
              <strong>{{ batteryField('status') }}</strong>
            </div>
            <div class="tools-metric">
              <span>供电</span>
              <strong>{{ batteryField('plugged') }}</strong>
            </div>
            <div class="tools-metric">
              <span>温度</span>
              <strong>{{ batteryField('temperature') }}</strong>
            </div>
            <div class="tools-metric">
              <span>电压</span>
              <strong>{{ batteryField('voltage') }}</strong>
            </div>
            <div class="tools-metric">
              <span>健康度</span>
              <strong>{{ batteryField('health', 'battery_health', 'health_status') }}</strong>
            </div>
          </div>
        </template>
        <p v-else class="tools-muted">尚未查询</p>
      </section>

      <section class="tools-card" aria-label="SmsForwarder 配置状态">
        <header class="tools-card-head">
          <div class="tools-card-title">
            <span class="tools-dot" :class="k40Config ? (k40Config.online ? 'is-ok' : 'is-bad') : ''"></span>
            <div>
              <h2>SmsForwarder 状态</h2>
              <p class="tools-sub">版本、SIM 卡与能力开关</p>
            </div>
          </div>
          <button type="button" class="tools-mini-btn" :disabled="loadingK40Config" @click="$emit('refresh-config')">
            {{ loadingK40Config ? '读取中' : '刷新' }}
          </button>
        </header>

        <p v-if="k40ConfigError" class="tools-error" role="alert">{{ k40ConfigError }}</p>
        <p v-else-if="loadingK40Config && !k40Config" class="tools-state">正在读取 SmsForwarder 配置…</p>
        <template v-else-if="k40Config">
          <div class="tools-status-row">
            <span class="tools-badge" :class="k40Config.online ? 'is-ok' : 'is-bad'">
              {{ k40Config.configured ? (k40Config.online ? '在线' : '离线') : '未配置隧道' }}
            </span>
            <span v-if="k40Config.version_name" class="tools-meta">
              {{ k40Config.version_name }}<template v-if="typeof k40Config.version_code === 'number'"> ({{ k40Config.version_code }})</template>
            </span>
          </div>
          <p v-if="k40Config.error" class="tools-note">{{ k40Config.error }}</p>

          <template v-if="k40Config.online">
            <div class="tools-section-label">SIM 卡</div>
            <div v-if="k40Config.sims && k40Config.sims.length > 0" class="tools-sim-list">
              <div v-for="sim in k40Config.sims" :key="sim.slot" class="tools-sim-row">
                <span class="tools-env-chip">卡 {{ sim.slot }}</span>
                <strong>{{ sim.carrier_name || '未知运营商' }}</strong>
                <span class="tools-meta">{{ sim.country_iso || '—' }}</span>
                <span class="tools-meta">subscription {{ sim.subscription_id }}</span>
              </div>
            </div>
            <p v-else class="tools-muted">未返回 SIM 卡信息</p>

            <div class="tools-section-label">能力开关</div>
            <div v-if="k40CapabilityEntries.length > 0" class="tools-cap-list">
              <span
                v-for="capability in k40CapabilityEntries"
                :key="capability.key"
                class="tools-cap-chip"
                :class="capability.enabled ? 'is-on' : 'is-off'"
              >
                {{ capability.label }} · {{ capability.enabled ? '开' : '关' }}
              </span>
            </div>
            <p v-else class="tools-muted">未返回能力列表</p>
          </template>
        </template>
        <p v-else class="tools-muted">尚未读取配置</p>
      </section>

      <section class="tools-card" aria-label="Wake-on-LAN">
        <header class="tools-card-head">
          <div class="tools-card-title">
            <div>
              <h2>Wake-on-LAN</h2>
              <p class="tools-sub">通过 K40 发送局域网唤醒魔术包</p>
            </div>
          </div>
        </header>

        <form class="tools-form" @submit.prevent="handleWol">
          <label>
            MAC 地址（必填）
            <input
              v-model="wolMac"
              type="text"
              placeholder="AA:BB:CC:DD:EE:FF"
              autocomplete="off"
              spellcheck="false"
            />
          </label>
          <div class="tools-form-grid">
            <label>
              广播地址 / IP（可选）
              <input v-model="wolIp" type="text" placeholder="如 192.168.1.255" autocomplete="off" spellcheck="false" />
            </label>
            <label>
              端口（可选）
              <input v-model="wolPort" type="text" inputmode="numeric" placeholder="9" autocomplete="off" />
            </label>
          </div>
          <p v-if="wolError" class="tools-error" role="alert">{{ wolError }}</p>
          <p v-if="wolResult" class="tools-ok" role="status">{{ wolResult }}</p>
          <button type="submit" class="tools-primary-btn" :disabled="wolSending">
            {{ wolSending ? '发送中…' : '发送唤醒包' }}
          </button>
        </form>
      </section>

      <section class="tools-card" aria-label="每日自动查话费与流量">
        <header class="tools-card-head">
          <div class="tools-card-title">
            <div>
              <h2>每日自动查话费与流量</h2>
              <p class="tools-sub">按北京时间定时向运营商发送查询短信</p>
            </div>
          </div>
          <button type="button" class="tools-mini-btn" :disabled="schedLoading" @click="loadUsageSchedule">
            {{ schedLoading ? '读取中' : '刷新' }}
          </button>
        </header>

        <form class="tools-form" @submit.prevent="handleSaveSchedule">
          <label class="tools-toggle-row">
            <input v-model="schedEnabled" type="checkbox" />
            <span>启用每日自动查询</span>
          </label>
          <label v-if="schedEnabled">
            查询时间（北京时间）
            <input v-model="schedTime" type="time" required />
          </label>
          <p v-if="schedError" class="tools-error" role="alert">{{ schedError }}</p>
          <button type="submit" class="tools-primary-btn" :disabled="schedSaving">
            {{ schedSaving ? '保存中…' : '保存定时设置' }}
          </button>
        </form>
      </section>
    </div>
</template>
