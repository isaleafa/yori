<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useEventSource } from './composables/useEventSource'
import {
  ApiError,
  askPboxAI,
  deletePboxItem,
  fetchPboxItems,
  markPboxRead,
  sendPboxItem,
  type PboxItem,
} from './api'
import { copyText } from './clipboard'
import { formatBytes, formatReceivedAt } from './format'

const emit = defineEmits<{
  toast: [message: string]
  unauthorized: []
}>()

const items = ref<PboxItem[]>([])
const loading = ref(false)
const sending = ref(false)
const errorText = ref('')
const draftText = ref('')
const selectedFile = ref<File | null>(null)
const fileInput = ref<HTMLInputElement | null>(null)
const searchQuery = ref('')
const busyItemId = ref<number | null>(null)
const isDraggingFile = ref(false)
let refreshQueued = false
let requestController: AbortController | null = null

function isImage(item: PboxItem): boolean {
  return Boolean(item.attachment?.mime?.startsWith('image/'))
}

async function load(): Promise<void> {
  if (loading.value) {
    refreshQueued = true
    return
  }
  requestController?.abort()
  const controller = new AbortController()
  requestController = controller
  loading.value = true
  errorText.value = ''
  try {
    const res = await fetchPboxItems(40, searchQuery.value, { signal: controller.signal })
    items.value = res.items || []
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    errorText.value = error instanceof ApiError ? error.message : '无法加载个人收件箱'
  } finally {
    loading.value = false
    if (refreshQueued) {
      refreshQueued = false
      void load()
    }
  }
}

function onFileChange(event: Event): void {
  const target = event.target as HTMLInputElement
  selectedFile.value = target.files?.[0] ?? null
}

function onComposerDragOver(event: DragEvent): void {
  if (event.dataTransfer?.types?.includes('Files')) {
    event.preventDefault()
    isDraggingFile.value = true
  }
}

function onComposerDragLeave(): void {
  isDraggingFile.value = false
}

function onComposerDrop(event: DragEvent): void {
  event.preventDefault()
  isDraggingFile.value = false
  const file = event.dataTransfer?.files?.[0]
  if (file) {
    selectedFile.value = file
    emit('toast', `已添加附件：${file.name}`)
  }
}

function onComposerPaste(event: ClipboardEvent): void {
  const items = event.clipboardData?.items
  if (!items) return
  for (const item of items) {
    if (item.kind === 'file') {
      const file = item.getAsFile()
      if (file) {
        selectedFile.value = file
        emit('toast', `已粘贴附件：${file.name || '剪贴板图片'}`)
        break
      }
    }
  }
}

function onComposerKeydown(event: KeyboardEvent): void {
  if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') {
    event.preventDefault()
    void submit()
  }
}

function clearFile(): void {
  selectedFile.value = null
  if (fileInput.value) fileInput.value.value = ''
}

async function submit(): Promise<void> {
  if (sending.value) return
  const text = draftText.value.trim()
  if (!text && !selectedFile.value) return
  sending.value = true
  try {
    await sendPboxItem(text, selectedFile.value)
    draftText.value = ''
    clearFile()
    emit('toast', '已发送到「发给自己」')
    await load()
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '发送失败')
  } finally {
    sending.value = false
  }
}

async function copyItem(text: string): Promise<void> {
  const ok = await copyText(text)
  emit('toast', ok ? '已复制' : '复制失败')
}

async function handleRead(item: PboxItem): Promise<void> {
  if (item.read_at || busyItemId.value !== null) return
  busyItemId.value = item.id
  try {
    await markPboxRead(item.id)
    item.read_at = Math.floor(Date.now() / 1000)
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) emit('unauthorized')
  } finally {
    busyItemId.value = null
  }
}

async function handleAskAI(item: PboxItem): Promise<void> {
  if (busyItemId.value !== null) return
  busyItemId.value = item.id
  try {
    await askPboxAI(item.id)
    item.ai_status = 'pending'
    emit('toast', '已交给 Mac mini AI 队列总结')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '提交 AI 总结失败')
  } finally {
    busyItemId.value = null
  }
}

async function handleDelete(item: PboxItem): Promise<void> {
  if (busyItemId.value !== null) return
  if (!window.confirm('确认删除这条收件箱记录？')) return
  busyItemId.value = item.id
  try {
    await deletePboxItem(item.id)
    items.value = items.value.filter((x) => x.id !== item.id)
    emit('toast', '已删除')
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      emit('unauthorized')
      return
    }
    emit('toast', error instanceof ApiError ? error.message : '删除失败')
  } finally {
    busyItemId.value = null
  }
}

useEventSource('/api/pbox/events', {
  onMessage: () => void load(),
  onVisible: () => void load(),
  onUnauthorized: () => emit('unauthorized'),
})

onMounted(() => {
  void load()
})

defineExpose({ reload: load })
</script>

<template>
  <section class="pbox-section" aria-label="发给自己">
    <div class="pbox-workspace">
      <div class="pbox-composer-col">
        <form
          class="pbox-composer"
          :class="{ 'is-dragging': isDraggingFile }"
          @submit.prevent="submit"
          @dragover="onComposerDragOver"
          @dragleave="onComposerDragLeave"
          @drop="onComposerDrop"
        >
          <textarea
            v-model="draftText"
            rows="4"
            placeholder="输入要发给自己（Mac / 小米 / iPhone）的文字或链接…支持拖拽文件或 Ctrl/⌘+V 粘贴截图"
            @paste="onComposerPaste"
            @keydown="onComposerKeydown"
          ></textarea>
          <div v-if="selectedFile" class="pbox-file-chip">
            <span>📎 {{ selectedFile.name }} ({{ formatBytes(selectedFile.size) }})</span>
            <button type="button" @click="clearFile">移除</button>
          </div>
          <div class="pbox-composer-actions">
            <input ref="fileInput" type="file" hidden @change="onFileChange" />
            <button type="button" class="text-button" :disabled="sending" @click="fileInput?.click()">
              选图片 / 文件
            </button>
            <button
              type="submit"
              class="pbox-send-btn"
              :disabled="sending || (!draftText.trim() && !selectedFile)"
            >
              {{ sending ? '发送中…' : '发给自己' }}
            </button>
          </div>
          <p class="pbox-composer-hint">支持拖拽上传、粘贴图片，<kbd>⌘/Ctrl</kbd> + <kbd>Enter</kbd> 发送</p>
        </form>
      </div>

      <div class="pbox-feed-col">
        <div class="pbox-toolbar">
          <input
            v-model="searchQuery"
            type="search"
            class="pbox-search"
            placeholder="搜索收件箱内容…"
            @keyup.enter="load"
          />
          <button type="button" class="text-button pbox-mobile-refresh" :disabled="loading" @click="load">
            {{ loading ? '加载中' : '刷新' }}
          </button>
        </div>

        <div v-if="errorText" class="inline-alert" role="alert">
          <span>{{ errorText }}</span>
          <button type="button" @click="load">重试</button>
        </div>

        <div v-if="items.length > 0" class="message-list pbox-card-grid">
          <article
            v-for="item in items"
            :key="item.id"
            class="message-card"
            :class="{ 'is-unread': !item.read_at }"
          >
            <header class="message-header">
              <div class="message-identity">
                <div class="message-sender-row">
                  <h3>#{{ item.id }} {{ item.source_label || '收件箱' }}</h3>
                  <span v-if="!item.read_at" class="source-pill source-mac">未读</span>
                  <span v-if="item.ai_status === 'pending'" class="source-pill source-k40">AI 总结中</span>
                </div>
                <time>{{ formatReceivedAt(item.created_at) }}</time>
              </div>
            </header>

            <p v-if="item.text" class="pbox-text">{{ item.text }}</p>

            <div v-if="item.attachment" class="pbox-attachment">
              <a
                v-if="isImage(item)"
                :href="`/api/pbox/items/${item.id}/file`"
                target="_blank"
                rel="noopener"
              >
                <img
                  :src="`/api/pbox/items/${item.id}/file`"
                  :alt="item.attachment.name"
                  class="pbox-preview-img"
                  loading="lazy"
                />
              </a>
              <a
                :href="`/api/pbox/items/${item.id}/file`"
                :download="item.attachment.name"
                class="pbox-file-link"
              >
                📎 {{ item.attachment.name }} · {{ formatBytes(item.attachment.size) }}
              </a>
            </div>

            <div v-if="item.ai_summary" class="pbox-ai-box">
              <strong>AI 总结</strong>
              <p>{{ item.ai_summary }}</p>
            </div>

            <footer class="message-footer">
              <div class="message-actions only-copy">
                <button v-if="item.text" type="button" class="copy-button primary-copy" @click="copyItem(item.text)">
                  复制
                </button>
                <button
                  v-if="item.ai_status !== 'pending'"
                  type="button"
                  class="copy-button"
                  :disabled="busyItemId === item.id"
                  @click="handleAskAI(item)"
                >
                  问 AI
                </button>
                <button
                  v-if="!item.read_at"
                  type="button"
                  class="copy-button"
                  :disabled="busyItemId === item.id"
                  @click="handleRead(item)"
                >
                  标已读
                </button>
                <button
                  type="button"
                  class="copy-button danger-copy"
                  :disabled="busyItemId === item.id"
                  @click="handleDelete(item)"
                >
                  删除
                </button>
              </div>
            </footer>
          </article>
        </div>

        <div v-else-if="!loading" class="empty-state">
          <p class="empty-kicker">发给自己</p>
          <h3>暂无记录</h3>
          <p>在左侧输入文字、粘贴截图或拖入文件即可跨设备同步。</p>
        </div>
      </div>
    </div>
  </section>
</template>
