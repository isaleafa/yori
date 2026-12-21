<script setup lang="ts">
import { computed, defineAsyncComponent, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import {
  ApiError,
  fetchAdGuardStatus,
  fetchHostStatus,
  fetchK40Battery,
  fetchK40Config,
  setAdGuardProtection,
  type AdGuardStatus,
  type HostStatusSnapshot,
  type K40BatteryResponse,
  type K40ConfigResponse,
} from './api'
import { TOOL_REGISTRY, type ToolRegistryItem } from './tools/registry'

const ToolsOverview = defineAsyncComponent(() => import('./components/tools/ToolsOverview.vue'))
const ToolsK40Status = defineAsyncComponent(() => import('./components/tools/ToolsK40Status.vue'))

const props = defineProps<{
  activeView?: string
  enabledToolIds?: string[]
}>()

const emit = defineEmits<{
  toast: [message: string]
  unauthorized: []
  'update:activeView': [view: string]
}>()

const visibleTools = computed<ToolRegistryItem[]>(() => {
  if (!props.enabledToolIds || props.enabledToolIds.length === 0) return TOOL_REGISTRY
  const allow = new Set(props.enabledToolIds)
  return TOOL_REGISTRY.filter((t) => allow.has(t.id))
})

const view = ref<string>(props.activeView ?? 'overview')
const dynamicToolRef = ref<{ reload?: () => Promise<void> | void } | null>(null)
const nowMs = ref(Date.now())
let clockTimer: number | undefined

const activeDynamicTool = computed(() =>
  visibleTools.value.find((item) => item.id === view.value && item.component),
)

function loadForView(next: string, force = false): void {
  if (next === 'overview') void loadOverview(force)
  else if (next === 'k40') loadK40(force)
  else if (force) void dynamicToolRef.value?.reload?.()
}

function selectView(next: string): void {
  view.value = next
  emit('update:activeView', next)
  loadForView(next, false)
}

watch(
  () => props.activeView,
  (next) => {
    if (next && next !== view.value) {
      view.value = next
      loadForView(next, false)
    }
  },
)

function consumeError(error: unknown, fallback: string): string | null {
  if (error instanceof ApiError && error.status === 401) {
    emit('unauthorized')
    return null
  }
  if (error instanceof ApiError && error.message) return error.message
  if (error instanceof Error && error.message) return error.message
  return fallback
}

function formatDurationShort(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds <= 0) return '—'
  if (seconds >= 3600) return `${Math.ceil(seconds / 3600)} 小时`
  if (seconds >= 60) return `${Math.ceil(seconds / 60)} 分钟`
  return `${Math.ceil(seconds)} 秒`
}

// ---------- 总览：AdGuard / 主机 / API 配额 ----------

const adguard = ref<AdGuardStatus | null>(null)
const adguardError = ref('')
const loadingAdguard = ref(false)
let adguardRefreshQueued = false
const adguardLoaded = ref(false)
const adguardBusy = ref(false)

const host = ref<HostStatusSnapshot | null>(null)
const hostError = ref('')
const loadingHost = ref(false)
let hostRefreshQueued = false
const hostLoaded = ref(false)

function loadOverview(force = false): void {
  void loadAdGuard(force)
  void loadHost(force)
}

async function loadAdGuard(force = false): Promise<void> {
  if (loadingAdguard.value) {
    if (force) adguardRefreshQueued = true
    return
  }
  if (!force && adguardLoaded.value) return
  loadingAdguard.value = true
  adguardError.value = ''
  try {
    adguard.value = await fetchAdGuardStatus()
    adguardLoaded.value = true
  } catch (error) {
    const message = consumeError(error, '读取 AdGuard 状态失败')
    if (message) adguardError.value = message
  } finally {
    loadingAdguard.value = false
    if (adguardRefreshQueued) {
      adguardRefreshQueued = false
      void loadAdGuard(true)
    }
  }
}

async function loadHost(force = false): Promise<void> {
  if (loadingHost.value) {
    if (force) hostRefreshQueued = true
    return
  }
  if (!force && hostLoaded.value) return
  loadingHost.value = true
  hostError.value = ''
  try {
    host.value = await fetchHostStatus()
    hostLoaded.value = true
  } catch (error) {
    const message = consumeError(error, '读取主机状态失败')
    if (message) hostError.value = message
  } finally {
    loadingHost.value = false
    if (hostRefreshQueued) {
      hostRefreshQueued = false
      void loadHost(true)
    }
  }
}

const adguardDisabledLabel = computed(() => {
  const status = adguard.value
  if (!status || status.protection_enabled) return ''
  if (status.protection_disabled_until) {
    const until = new Date(status.protection_disabled_until)
    if (!Number.isNaN(until.getTime())) {
      const seconds = Math.ceil((until.getTime() - nowMs.value) / 1000)
      if (seconds > 0) return `约 ${formatDurationShort(seconds)}后恢复`
    }
  }
  if (status.protection_disabled_duration > 0) {
    return `已暂停 ${formatDurationShort(Math.ceil(status.protection_disabled_duration / 1000))}`
  }
  return '手动暂停中'
})

async function toggleAdGuard(enabled: boolean, durationSec = 0): Promise<void> {
  if (adguardBusy.value) return
  adguardBusy.value = true
  try {
    adguard.value = await setAdGuardProtection(enabled, durationSec)
    adguardLoaded.value = true
    adguardError.value = ''
    emit(
      'toast',
      enabled ? '已恢复 AdGuard 防护' : `已暂停 AdGuard 防护 ${formatDurationShort(durationSec)}`,
    )
  } catch (error) {
    const message = consumeError(error, '切换 AdGuard 防护失败')
    if (message) emit('toast', message)
  } finally {
    adguardBusy.value = false
  }
}

const quotaRows = computed(() => host.value?.new_api_quotas ?? [])

// ---------- 备用机远控 ----------

const battery = ref<K40BatteryResponse | null>(null)
const batteryError = ref('')
const loadingK40Battery = ref(false)
const batteryLoaded = ref(false)
const k40Config = ref<K40ConfigResponse | null>(null)
const k40ConfigError = ref('')
const loadingK40Config = ref(false)
const k40ConfigLoaded = ref(false)

function loadK40(force = false): void {
  void loadK40Battery(force)
  void loadK40Config(force)
}

async function loadK40Battery(force = false): Promise<void> {
  if (loadingK40Battery.value) return
  if (!force && batteryLoaded.value) return
  loadingK40Battery.value = true
  batteryError.value = ''
  try {
    battery.value = await fetchK40Battery()
    batteryLoaded.value = true
  } catch (error) {
    const message = consumeError(error, '查询备用机电量失败')
    if (message) batteryError.value = message
  } finally {
    loadingK40Battery.value = false
  }
}

async function loadK40Config(force = false): Promise<void> {
  if (loadingK40Config.value) return
  if (!force && k40ConfigLoaded.value) return
  loadingK40Config.value = true
  k40ConfigError.value = ''
  try {
    k40Config.value = await fetchK40Config()
    k40ConfigLoaded.value = true
  } catch (error) {
    const message = consumeError(error, '读取 SmsForwarder 配置失败')
    if (message) k40ConfigError.value = message
  } finally {
    loadingK40Config.value = false
  }
}

onMounted(() => {
  clockTimer = window.setInterval(() => {
    nowMs.value = Date.now()
  }, 60_000)
  loadForView(view.value, false)
})

onBeforeUnmount(() => {
  if (clockTimer !== undefined) {
    window.clearInterval(clockTimer)
    clockTimer = undefined
  }
})

defineExpose({
  refreshActive: () => loadForView(view.value, true),
})
</script>

<template>
  <section class="tools-view" aria-label="工具">
    <nav class="tools-nav" role="tablist" aria-label="工具子页面">
      <button
        v-for="item in visibleTools"
        :key="item.id"
        type="button"
        role="tab"
        :aria-selected="view === item.id"
        :class="{ active: view === item.id }"
        @click="selectView(item.id)"
      >
        {{ item.label }}
      </button>
    </nav>

    <ToolsOverview
      v-if="view === 'overview'"
      :adguard="adguard"
      :adguard-error="adguardError"
      :loading-adguard="loadingAdguard"
      :adguard-loaded="adguardLoaded"
      :adguard-busy="adguardBusy"
      :adguard-disabled-label="adguardDisabledLabel"
      :host="host"
      :host-error="hostError"
      :loading-host="loadingHost"
      :quota-rows="quotaRows"
      @refresh-adguard="loadAdGuard(true)"
      @toggle-ad-guard="toggleAdGuard"
      @refresh-host="loadHost(true)"
    />
    <ToolsK40Status
      v-else-if="view === 'k40'"
      :battery="battery"
      :battery-error="batteryError"
      :loading-k40-battery="loadingK40Battery"
      :k40-config="k40Config"
      :k40-config-error="k40ConfigError"
      :loading-k40-config="loadingK40Config"
      @refresh-battery="loadK40Battery(true)"
      @refresh-config="loadK40Config(true)"
      @unauthorized="emit('unauthorized')"
      @toast="(msg) => emit('toast', msg)"
    />
    <component
      :is="activeDynamicTool.component"
      v-else-if="activeDynamicTool?.component"
      ref="dynamicToolRef"
      @unauthorized="emit('unauthorized')"
      @toast="(msg: string) => emit('toast', msg)"
    />
  </section>
</template>
