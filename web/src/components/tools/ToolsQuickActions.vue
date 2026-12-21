<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { ApiError, fetchQuickActions, runQuickAction, type QuickActionItem } from '../../api'

const emit = defineEmits<{
  toast: [message: string]
  unauthorized: []
}>()

const actions = ref<QuickActionItem[]>([])
const demoMode = ref(false)
const loading = ref(false)
const errorText = ref('')
const runningId = ref<string | null>(null)
const lastOutput = ref('')

async function load(): Promise<void> {
  if (loading.value) return
  loading.value = true
  errorText.value = ''
  try {
    const res = await fetchQuickActions()
    actions.value = res.actions ?? []
    demoMode.value = Boolean(res.demo)
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    errorText.value = error instanceof Error ? error.message : '加载快捷动作失败'
  } finally {
    loading.value = false
  }
}

async function trigger(action: QuickActionItem): Promise<void> {
  if (runningId.value) return
  runningId.value = action.id
  try {
    const res = await runQuickAction(action.id)
    lastOutput.value = res.message
    emit('toast', res.message)
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof Error ? error.message : '触发动作失败')
  } finally {
    runningId.value = null
  }
}

onMounted(() => {
  void load()
})

defineExpose({ reload: load })
</script>

<template>
  <div class="tools-panel">
    <section class="tools-card" aria-label="快捷动作 DIY 示例">
      <header class="tools-card-head">
        <div class="tools-card-title">
          <div>
            <h2>快捷动作（DIY 工具示例）</h2>
            <p class="tools-sub">
              {{
                demoMode
                  ? '当前为演示模式 · 在 config/quick_actions.json 填入 Webhook URL 即可接管真实自动化'
                  : '在 config/quick_actions.json 配置任意 Webhook，或参考 docs/DIY_TOOLS.md 编写专属插件'
              }}
            </p>
          </div>
        </div>
        <button type="button" class="tools-mini-btn" :disabled="loading" @click="load">
          {{ loading ? '刷新中' : '刷新' }}
        </button>
      </header>

      <p v-if="errorText" class="tools-error" role="alert">{{ errorText }}</p>
      <p v-else-if="loading && actions.length === 0" class="tools-state">正在读取快捷动作…</p>

      <div v-else class="tools-list">
        <div v-for="action in actions" :key="action.id" class="tools-row-card">
          <div class="tools-row-main">
            <div class="tools-row-title">
              <strong>{{ action.title }}</strong>
              <span v-if="action.category" class="tools-badge is-neutral">{{ action.category }}</span>
            </div>
            <button
              type="button"
              class="tools-mini-btn"
              :disabled="runningId !== null"
              @click="trigger(action)"
            >
              {{ runningId === action.id ? '执行中…' : '执行' }}
            </button>
          </div>
          <p class="tools-row-note">{{ action.description }}</p>
        </div>
      </div>

      <p v-if="lastOutput" class="tools-ok" role="status" style="margin-top: 12px">{{ lastOutput }}</p>
    </section>
  </div>
</template>
