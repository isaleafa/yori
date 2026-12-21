<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import {
  ApiError,
  fetchK40Battery,
  fetchK40Setup,
  sendK40Sms,
  type K40BatteryResponse,
  type K40SetupConfig,
} from './api'
import { copyText } from './clipboard'

const emit = defineEmits<{
  (e: 'toast', message: string): void
  (e: 'unauthorized'): void
}>()

const expanded = ref(false)
const showSetup = ref(false)
const loadingBattery = ref(false)
const loadingSetup = ref(false)
const sending = ref(false)

const battery = ref<K40BatteryResponse | null>(null)
const setup = ref<K40SetupConfig | null>(null)
const phone = ref('')
const content = ref('')
const selectedTail = ref<'1001' | '2002'>('1001')
const swappedSlots = ref(false)
const sendStatus = ref('')
const sendError = ref('')

const simSlot = computed<1 | 2>(() => {
  if (selectedTail.value === '1001') return swappedSlots.value ? 2 : 1
  return swappedSlots.value ? 1 : 2
})

const batteryLabel = computed(() => {
  if (loadingBattery.value && !battery.value) return '检测中…'
  if (!battery.value) return '未检测'
  if (!battery.value.configured) return '未启用'
  if (!battery.value.online) return '未连上隧道'
  const d = battery.value.data ?? {}
  const level = String(d.level ?? d.scale ?? '').trim()
  const status = String(d.status ?? '').trim()
  const plugged = String(d.plugged ?? '').trim()
  const parts = [level, status, plugged && plugged !== '未充电' ? plugged : ''].filter(Boolean)
  return parts.length > 0 ? `在线 · ${parts.join(' ')}` : '在线'
})

async function refreshBattery(): Promise<void> {
  if (loadingBattery.value) return
  loadingBattery.value = true
  try {
    battery.value = await fetchK40Battery()
  } catch (err) {
    if (err instanceof ApiError && err.status === 401) {
      emit('unauthorized')
      return
    }
    battery.value = { configured: true, online: false, error: '查询失败，请稍后重试' }
  } finally {
    loadingBattery.value = false
  }
}

async function toggleSetup(): Promise<void> {
  showSetup.value = !showSetup.value
  if (showSetup.value && !setup.value) {
    loadingSetup.value = true
    try {
      setup.value = await fetchK40Setup()
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) {
        emit('unauthorized')
        return
      }
      emit('toast', '读取 K40 配置失败')
    } finally {
      loadingSetup.value = false
    }
  }
}

async function copyField(value: string, label: string): Promise<void> {
  if (!value) return
  const ok = await copyText(value)
  emit('toast', ok ? `已复制 ${label}` : '复制失败，请手动选中复制')
}

function applyPreset(target: string, text: string): void {
  phone.value = target
  content.value = text
  sendError.value = ''
  sendStatus.value = ''
}

async function handleSend(): Promise<void> {
  if (sending.value) return
  sendError.value = ''
  sendStatus.value = ''
  const target = phone.value.trim()
  const body = content.value.trim()
  if (!target || !body) {
    sendError.value = '请填写收件号码和短信内容'
    return
  }
  sending.value = true
  try {
    const msg = await sendK40Sms(target, body, simSlot.value)
    sendStatus.value = `已通过尾号 ${selectedTail.value}（卡 ${simSlot.value} → ${target}）发出：${msg}`
    content.value = ''
    emit('toast', `已通过尾号 ${selectedTail.value} 发送短信`)
  } catch (err) {
    if (err instanceof ApiError && err.status === 401) {
      emit('unauthorized')
      return
    }
    sendError.value = err instanceof Error ? err.message : '发送失败，请稍后重试'
  } finally {
    sending.value = false
  }
}

onMounted(() => {
  void refreshBattery()
})
</script>

<template>
  <section class="k40-card" aria-label="红米 K40 远程控制">
    <div class="k40-head">
      <div class="k40-title-wrap">
        <span class="k40-dot" :class="{ online: battery?.online }" aria-hidden="true"></span>
        <div>
          <h2 class="k40-title">备用机终端</h2>
          <p class="k40-sub">{{ batteryLabel }}</p>
        </div>
      </div>
      <div class="k40-head-actions">
        <button type="button" class="k40-chip" :disabled="loadingBattery" @click="refreshBattery">
          {{ loadingBattery ? '查询中' : '查电量' }}
        </button>
        <button type="button" class="k40-chip" @click="expanded = !expanded">
          {{ expanded ? '收起' : '发短信 / 配置' }}
        </button>
      </div>
    </div>

    <div v-if="expanded" class="k40-body">
      <p v-if="battery && !battery.online && battery.error" class="k40-hint">
        {{ battery.error }}
      </p>

      <div class="k40-presets">
        <div class="k40-slot-toggle" role="group" aria-label="选择发信尾号" style="margin-left: 0">
          <button type="button" :class="{ active: selectedTail === '1001' }" @click="selectedTail = '1001'">
            1001 移动 (卡{{ swappedSlots ? 2 : 1 }})
          </button>
          <button type="button" :class="{ active: selectedTail === '2002' }" @click="selectedTail = '2002'">
            2002 电信 (卡{{ swappedSlots ? 1 : 2 }})
          </button>
        </div>
        <button type="button" class="k40-preset" @click="swappedSlots = !swappedSlots">
          对调卡槽
        </button>
      </div>

      <div class="k40-presets">
        <template v-if="selectedTail === '1001'">
          <button type="button" class="k40-preset" @click="applyPreset('10086', 'CXLL')">
            10086 · 查流量
          </button>
          <button type="button" class="k40-preset" @click="applyPreset('10086', 'YE')">
            10086 · 查余额
          </button>
        </template>
        <template v-else>
          <button type="button" class="k40-preset" @click="applyPreset('10001', '108')">
            10001 · 查流量
          </button>
          <button type="button" class="k40-preset" @click="applyPreset('10001', '102')">
            10001 · 查余额
          </button>
        </template>
      </div>

      <form class="k40-form" @submit.prevent="handleSend">
        <input
          v-model="phone"
          type="text"
          inputmode="tel"
          placeholder="收件号码（如 10086 或 11 位手机号）"
          autocomplete="off"
        />
        <textarea
          v-model="content"
          rows="2"
          placeholder="短信内容（如 CXLL）"
        ></textarea>
        <div class="k40-form-foot">
          <button type="button" class="k40-link" @click="toggleSetup">
            {{ showSetup ? '隐藏 SmsForwarder 配置' : '一键复制 SmsForwarder 配置' }}
          </button>
          <button type="submit" class="k40-send" :disabled="sending">
            {{ sending ? '发送中…' : `用尾号 ${selectedTail} 发送` }}
          </button>
        </div>
      </form>

      <p v-if="sendError" class="k40-error" role="alert">{{ sendError }}</p>
      <p v-if="sendStatus" class="k40-ok">{{ sendStatus }}</p>

      <div v-if="showSetup" class="k40-setup">
        <p v-if="loadingSetup" class="k40-hint">正在读取服务端配置…</p>
        <template v-else-if="setup">
          <div class="k40-step">
            <div class="k40-step-head">
              <strong>1. 发送通道 → Webhook（收短信/来电入库 + Bark 推送）</strong>
            </div>
            <div class="k40-kv">
              <span>Webhook Server (POST)</span>
              <button type="button" @click="copyField(setup.webhook_url, 'Webhook 地址')">复制</button>
            </div>
            <pre class="k40-code">{{ setup.webhook_url }}</pre>

            <div class="k40-kv">
              <span>Header：Authorization</span>
              <button type="button" @click="copyField(setup.webhook_header_value, 'Authorization 头')">复制</button>
            </div>
            <pre class="k40-code">{{ setup.webhook_header_value }}</pre>

            <div class="k40-kv">
              <span>自定义模板 (webParams)</span>
              <button type="button" @click="copyField(setup.webhook_template, 'Webhook 模板')">复制</button>
            </div>
            <pre class="k40-code">{{ setup.webhook_template }}</pre>
          </div>

          <div class="k40-step">
            <div class="k40-step-head">
              <strong>2. 主动控制 → 服务端 (HttpServer)</strong>
            </div>
            <p class="k40-hint">端口填 5000，安全措施选「签名校验」，勾选「发送短信 / 查询电量 / 查询通话」。</p>
            <div class="k40-kv">
              <span>签名校验密钥</span>
              <button type="button" @click="copyField(setup.http_sign_secret, '签名密钥')">复制</button>
            </div>
            <pre class="k40-code">{{ setup.http_sign_secret }}</pre>
          </div>

          <div class="k40-step">
            <div class="k40-step-head">
              <strong>3. 内网穿透 → Frpc 客户端（复用 19443 WSS）</strong>
            </div>
            <div class="k40-kv">
              <span>frpc.toml 配置</span>
              <button type="button" @click="copyField(setup.frpc_toml, 'frpc.toml')">复制全部</button>
            </div>
            <pre class="k40-code">{{ setup.frpc_toml }}</pre>
          </div>
        </template>
      </div>
    </div>
  </section>
</template>

<style scoped>
.k40-card {
  margin-bottom: 14px;
  padding: 14px 16px;
  border-radius: 18px;
  background: var(--surface);
  border: 1px solid var(--line);
}
.k40-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
}
.k40-title-wrap {
  display: flex;
  align-items: center;
  gap: 10px;
  min-width: 0;
}
.k40-dot {
  width: 9px;
  height: 9px;
  border-radius: 50%;
  background: #b5b8b1;
  flex-shrink: 0;
}
.k40-dot.online {
  background: #2f855a;
  box-shadow: 0 0 0 3px rgba(47, 133, 90, 0.16);
}
.k40-title {
  margin: 0;
  font-size: 14.5px;
  font-weight: 700;
  color: var(--ink);
}
.k40-sub {
  margin: 2px 0 0;
  font-size: 12px;
  color: var(--muted);
}
.k40-head-actions {
  display: flex;
  gap: 6px;
  flex-shrink: 0;
}
.k40-chip {
  padding: 5px 10px;
  border-radius: 999px;
  border: 1px solid var(--line);
  background: var(--surface-secondary);
  color: var(--ink);
  font-size: 12px;
  font-weight: 600;
}
.k40-body {
  margin-top: 12px;
  padding-top: 12px;
  border-top: 1px solid var(--line);
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.k40-hint {
  margin: 0;
  font-size: 12px;
  color: var(--muted);
  line-height: 1.5;
}
.k40-presets {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
}
.k40-preset {
  padding: 5px 10px;
  border-radius: 999px;
  border: 1px solid var(--line);
  background: var(--accent-soft);
  color: var(--accent);
  font-size: 12px;
  font-weight: 600;
}
.k40-slot-toggle {
  margin-left: auto;
  display: inline-flex;
  border: 1px solid var(--line);
  border-radius: 999px;
  overflow: hidden;
}
.k40-slot-toggle button {
  padding: 4px 10px;
  border: 0;
  background: transparent;
  color: var(--muted);
  font-size: 12px;
  font-weight: 600;
}
.k40-slot-toggle button.active {
  background: var(--accent);
  color: var(--accent-contrast);
}
.k40-form {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.k40-form input,
.k40-form textarea {
  width: 100%;
  padding: 9px 12px;
  border-radius: 12px;
  border: 1px solid var(--line);
  background: var(--input-bg);
  color: var(--ink);
  font: inherit;
  font-size: 14px;
  resize: vertical;
}
.k40-form-foot {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
}
.k40-link {
  border: 0;
  background: transparent;
  color: var(--accent);
  font-size: 12.5px;
  font-weight: 600;
  padding: 4px 0;
  text-decoration: underline;
  text-underline-offset: 3px;
}
.k40-send {
  padding: 8px 16px;
  border: 0;
  border-radius: 999px;
  background: var(--accent);
  color: var(--accent-contrast);
  font-size: 13px;
  font-weight: 600;
}
.k40-send:disabled {
  opacity: 0.55;
}
.k40-error {
  margin: 0;
  font-size: 12.5px;
  color: var(--danger);
}
.k40-ok {
  margin: 0;
  font-size: 12.5px;
  color: var(--success);
}
.k40-setup {
  display: flex;
  flex-direction: column;
  gap: 12px;
  padding-top: 8px;
  border-top: 1px dashed var(--line);
}
.k40-step {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.k40-step-head {
  font-size: 12.5px;
  color: var(--ink);
}
.k40-kv {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-size: 12px;
  color: var(--muted);
}
.k40-kv button {
  padding: 3px 9px;
  border-radius: 8px;
  border: 1px solid var(--line);
  background: var(--accent-soft);
  color: var(--accent);
  font-size: 11.5px;
  font-weight: 600;
}
.k40-code {
  margin: 0;
  padding: 8px 10px;
  border-radius: 10px;
  background: var(--code-bg);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 11.5px;
  line-height: 1.45;
  overflow-x: auto;
  white-space: pre-wrap;
  word-break: break-all;
  color: var(--ink);
}
</style>
