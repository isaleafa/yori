<script setup lang="ts">
import { computed } from 'vue'
import type { AdGuardStatus, HostStatusSnapshot } from '../../api'
import { formatReceivedAt } from '../../format'

const props = defineProps<{
  adguard: AdGuardStatus | null
  adguardError: string
  loadingAdguard: boolean
  adguardLoaded: boolean
  adguardBusy: boolean
  adguardDisabledLabel: string
  host: HostStatusSnapshot | null
  hostError: string
  loadingHost: boolean
  quotaRows: HostStatusSnapshot['new_api_quotas']
}>()

const ADGUARD_PRESETS = [
  { seconds: 300, label: '暂停 5 分钟' },
  { seconds: 900, label: '暂停 15 分钟' },
  { seconds: 3600, label: '暂停 1 小时' },
]

const quotaRows = computed(() => props.quotaRows ?? [])
const adguardBlockRate = computed(() => {
  const status = props.adguard
  if (!status || status.num_dns_queries <= 0) return '0.0'
  return ((status.num_blocked_filtering / status.num_dns_queries) * 100).toFixed(1)
})

const COUNT_FORMATTER = new Intl.NumberFormat('zh-CN')
function formatCount(value: number): string { return Number.isFinite(value) ? COUNT_FORMATTER.format(Math.round(value)) : '0' }
function formatMs(value: number): string { return Number.isFinite(value) ? `${value.toFixed(1)} ms` : '—' }
function formatGb(mb: number): string { return Number.isFinite(mb) ? (mb / 1024).toFixed(1) : '0.0' }
function formatUptime(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) return '—'
  const total = Math.floor(seconds)
  const days = Math.floor(total / 86400)
  const hours = Math.floor((total % 86400) / 3600)
  if (days > 0) return `${days} 天 ${hours} 小时`
  return `${hours} 小时 ${Math.floor((total % 3600) / 60)} 分`
}
function formatSnapshotTime(unixSeconds: number): string { return unixSeconds > 0 ? formatReceivedAt(unixSeconds) : '时间未知' }
function formatQuotaUsd(value: number): string { return Number.isFinite(value) ? value.toFixed(2) : '0.00' }
function percentRatio(part: number, total: number): number { return Number.isFinite(part) && Number.isFinite(total) && total > 0 ? Math.max(0, Math.min(1, part / total)) : 0 }
function ratioWidth(ratio: number): string { return `${(Math.max(0, Math.min(1, ratio)) * 100).toFixed(1)}%` }
function ratioClass(ratio: number): string { return ratio >= 0.85 ? 'is-bad' : ratio >= 0.65 ? 'is-warn' : '' }
function statusClass(status: string | undefined): string {
  const value = (status ?? '').trim().toLowerCase()
  if (['healthy', 'ok', 'running', 'done', 'confirmed', 'success'].includes(value)) return 'is-ok'
  if (['refilled', 'pending', 'open', 'warn', 'warning', 'idle'].includes(value)) return 'is-warn'
  if (['error', 'failed', 'fail', 'unavailable', 'unhealthy'].includes(value)) return 'is-bad'
  return 'is-neutral'
}
</script>

<template>
<div class="tools-panel tools-overview-grid">
      <section class="tools-card tools-overview-adguard" aria-label="AdGuard Home">
        <header class="tools-card-head">
          <div class="tools-card-title">
            <span
              class="tools-dot"
              :class="
                adguard
                  ? adguard.running && adguard.protection_enabled
                    ? 'is-ok'
                    : adguard.running
                      ? 'is-warn'
                      : 'is-bad'
                  : ''
              "
            ></span>
            <div>
              <h2>AdGuard Home</h2>
              <p class="tools-sub">
                {{
                  adguard
                    ? adguard.running
                      ? adguard.protection_enabled
                        ? 'DNS 防护运行中'
                        : 'DNS 防护已暂停'
                      : 'AdGuard 未运行'
                    : '正在读取状态…'
                }}
              </p>
            </div>
          </div>
          <button type="button" class="tools-mini-btn" :disabled="loadingAdguard" @click="$emit('refreshAdguard')">
            {{ loadingAdguard ? '刷新中' : '刷新' }}
          </button>
        </header>

        <p v-if="adguardError" class="tools-error" role="alert">{{ adguardError }}</p>
        <p v-else-if="loadingAdguard && !adguard" class="tools-state">正在读取 AdGuard 状态…</p>
        <template v-else-if="adguard">
          <div class="tools-metric-grid">
            <div class="tools-metric">
              <span>总查询</span>
              <strong>{{ formatCount(adguard.num_dns_queries) }}</strong>
            </div>
            <div class="tools-metric">
              <span>已拦截</span>
              <strong>{{ formatCount(adguard.num_blocked_filtering) }}</strong>
            </div>
            <div class="tools-metric">
              <span>拦截率</span>
              <strong>{{ adguardBlockRate }}%</strong>
            </div>
            <div class="tools-metric">
              <span>平均处理</span>
              <strong>{{ formatMs(adguard.avg_processing_ms) }}</strong>
            </div>
          </div>

          <div class="tools-status-row">
            <span class="tools-badge" :class="adguard.protection_enabled ? 'is-ok' : 'is-warn'">
              {{ adguard.protection_enabled ? '防护已启用' : '防护已暂停' }}
            </span>
            <span v-if="adguard.version" class="tools-meta">v{{ adguard.version }}</span>
            <span v-if="!adguard.protection_enabled && adguardDisabledLabel" class="tools-meta">
              {{ adguardDisabledLabel }}
            </span>
          </div>

          <div class="tools-action-row">
            <button
              v-for="preset in ADGUARD_PRESETS"
              :key="preset.seconds"
              type="button"
              class="tools-pill-btn"
              :disabled="adguardBusy || !adguard.running"
              @click="$emit('toggleAdGuard', false, preset.seconds)"
            >
              {{ preset.label }}
            </button>
            <button
              type="button"
              class="tools-pill-btn is-primary"
              :disabled="adguardBusy || !adguard.running || adguard.protection_enabled"
              @click="$emit('toggleAdGuard', true)"
            >
              恢复防护
            </button>
          </div>
        </template>
        <p v-else class="tools-muted">暂无 AdGuard 状态</p>
      </section>

      <section class="tools-card tools-overview-host" aria-label="主机状态与 API 配额">
        <header class="tools-card-head">
          <div class="tools-card-title">
            <span class="tools-dot" :class="host ? (host.alerts.length > 0 ? 'is-bad' : 'is-ok') : ''"></span>
            <div>
              <h2>主机监控 &amp; API 配额</h2>
              <p class="tools-sub">
                {{
                  host
                    ? `${host.hostname} · 快照 ${formatSnapshotTime(host.updated_at)}`
                    : '正在读取主机与配额状态…'
                }}
              </p>
            </div>
          </div>
          <button type="button" class="tools-mini-btn" :disabled="loadingHost" @click="$emit('refreshHost')">
            {{ loadingHost ? '刷新中' : '刷新' }}
          </button>
        </header>

        <p v-if="hostError" class="tools-error" role="alert">{{ hostError }}</p>
        <p v-else-if="loadingHost && !host" class="tools-state">正在读取主机状态快照…</p>
        <template v-else-if="host">
          <div class="tools-status-row">
            <span class="tools-meta">运行 {{ formatUptime(host.uptime_sec) }}</span>
            <span class="tools-meta">{{ host.containers_running }} 个容器运行中</span>
            <span class="tools-meta">{{ host.cpu_count }} 核 CPU</span>
          </div>

          <div class="tools-host-meters">
            <div class="tools-meter">
              <div class="tools-meter-head">
                <span>CPU 负载</span>
                <span>{{ host.load_1.toFixed(2) }} / {{ host.load_5.toFixed(2) }} / {{ host.load_15.toFixed(2) }}</span>
              </div>
              <div class="tools-bar">
                <span
                  :class="ratioClass(percentRatio(host.load_1, host.cpu_count))"
                  :style="{ width: ratioWidth(percentRatio(host.load_1, host.cpu_count)) }"
                ></span>
              </div>
            </div>

            <div class="tools-meter">
              <div class="tools-meter-head">
                <span>内存</span>
                <span>{{ formatGb(host.mem_used_mb) }} / {{ formatGb(host.mem_total_mb) }} GB</span>
              </div>
              <div class="tools-bar">
                <span
                  :class="ratioClass(percentRatio(host.mem_used_mb, host.mem_total_mb))"
                  :style="{ width: ratioWidth(percentRatio(host.mem_used_mb, host.mem_total_mb)) }"
                ></span>
              </div>
            </div>

            <div class="tools-meter">
              <div class="tools-meter-head">
                <span>磁盘</span>
                <span>{{ host.disk_used_gb.toFixed(0) }} / {{ host.disk_total_gb.toFixed(0) }} GB（余 {{ host.disk_free_gb.toFixed(0) }} GB · {{ host.disk_pct.toFixed(0) }}%）</span>
              </div>
              <div class="tools-bar">
                <span
                  :class="ratioClass(host.disk_pct / 100)"
                  :style="{ width: ratioWidth(host.disk_pct / 100) }"
                ></span>
              </div>
            </div>
          </div>

          <div v-if="host.alerts.length > 0" class="tools-alert-box" role="alert">
            <strong>异常容器（{{ host.alerts.length }}）</strong>
            <ul>
              <li v-for="alert in host.alerts" :key="alert.name">
                <span>{{ alert.name }}</span>
                <small>{{ alert.status }}</small>
              </li>
            </ul>
          </div>
          <p v-else class="tools-note tools-note-ok">当前无异常容器</p>

          <div class="tools-section-label">GPU（{{ host.gpus.length }}×）</div>
          <div v-if="host.gpus.length > 0" class="tools-gpu-grid">
            <div v-for="gpu in host.gpus" :key="gpu.index" class="tools-gpu-card">
              <div class="tools-gpu-top">
                <strong>GPU {{ gpu.index }}</strong>
                <span>{{ gpu.name }}</span>
              </div>
              <div class="tools-meter-head">
                <span>显存 {{ formatGb(gpu.mem_used_mb) }} / {{ formatGb(gpu.mem_total_mb) }} GB</span>
                <span>{{ gpu.util_pct }}%</span>
              </div>
              <div class="tools-bar">
                <span
                  :class="ratioClass(percentRatio(gpu.mem_used_mb, gpu.mem_total_mb))"
                  :style="{ width: ratioWidth(percentRatio(gpu.mem_used_mb, gpu.mem_total_mb)) }"
                ></span>
              </div>
              <div class="tools-gpu-meta">
                <span>利用率 {{ gpu.util_pct }}%</span>
                <span>{{ gpu.temp_c }}°C</span>
                <span>{{ Math.round(gpu.power_w) }} W</span>
              </div>
            </div>
          </div>
          <p v-else class="tools-muted">未检测到 GPU</p>

          <div class="tools-section-label">New API 配额（{{ quotaRows.length }} 个环境）</div>
          <div v-if="quotaRows.length > 0" class="tools-quota-list">
            <div v-for="quota in quotaRows" :key="quota.env" class="tools-quota-row">
              <div class="tools-quota-head">
                <span class="tools-env-chip" :class="`env-${quota.env}`">{{ quota.env }}</span>
                <strong>{{ quota.account || '未配置账号' }}</strong>
                <span class="tools-badge" :class="statusClass(quota.status)">{{ quota.status }}</span>
              </div>
              <div class="tools-quota-meta">
                <span class="tools-quota-usd">美元估值 ${{ formatQuotaUsd(quota.quota_usd) }}</span>
                <span class="tools-meta">{{ quota.updated_at || '时间未知' }}</span>
              </div>
              <p v-if="quota.message" class="tools-quota-msg">{{ quota.message }}</p>
            </div>
          </div>
          <p v-else class="tools-muted">暂无配额数据</p>

          <details class="tools-details" open>
            <summary>关键服务（{{ host.services.length }}）</summary>
            <div class="tools-service-grid">
              <div v-for="svc in host.services" :key="svc.name" class="tools-service-row">
                <span class="tools-dot" :class="svc.healthy ? 'is-ok' : svc.running ? 'is-warn' : 'is-bad'"></span>
                <div>
                  <strong>{{ svc.label }}</strong>
                  <small>{{ svc.status }}</small>
                </div>
              </div>
            </div>
          </details>
        </template>
        <p v-else class="tools-muted">暂无主机状态快照</p>
      </section>
    </div>
</template>
