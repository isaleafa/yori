<script setup lang="ts">
import { computed, onBeforeUnmount, ref } from 'vue'
import { formatBytes } from '../../format'

const emit = defineEmits<{
  toast: [message: string]
}>()

interface CleanerResult {
  beforeUrl: string
  afterUrl: string
  beforeSize: number
  afterSize: number
  filename: string
  width: number
  height: number
}

interface DecodedImage {
  source: CanvasImageSource
  width: number
  height: number
  release: () => void
}

const cleanerResult = ref<CleanerResult | null>(null)
const cleanerProcessing = ref(false)
const cleanerError = ref('')
const cleanerInput = ref<HTMLInputElement | null>(null)
const isDragging = ref(false)
let unmounted = false
let runToken = 0

function revokeCleanerUrls(result: CleanerResult | null): void {
  if (!result) return
  URL.revokeObjectURL(result.beforeUrl)
  URL.revokeObjectURL(result.afterUrl)
}

async function decodeImageFile(file: File): Promise<DecodedImage> {
  if (typeof createImageBitmap === 'function') {
    try {
      const bitmap = await createImageBitmap(file, { imageOrientation: 'from-image' })
      return {
        source: bitmap,
        width: bitmap.width,
        height: bitmap.height,
        release: () => bitmap.close(),
      }
    } catch {
      // Fall through to HTMLImageElement decoding
    }
  }

  const url = URL.createObjectURL(file)
  try {
    const image = await new Promise<HTMLImageElement>((resolve, reject) => {
      const element = new Image()
      element.onload = () => resolve(element)
      element.onerror = () => reject(new Error('浏览器无法解码这张图片'))
      element.src = url
    })
    return {
      source: image,
      width: image.naturalWidth || image.width,
      height: image.naturalHeight || image.height,
      release: () => URL.revokeObjectURL(url),
    }
  } catch (error) {
    URL.revokeObjectURL(url)
    throw error
  }
}

function canvasToBlob(canvas: HTMLCanvasElement, type: string, quality?: number): Promise<Blob> {
  return new Promise<Blob>((resolve, reject) => {
    canvas.toBlob(
      (blob) => {
        if (blob) resolve(blob)
        else reject(new Error('图片重编码失败'))
      },
      type,
      quality,
    )
  })
}

async function processCleanerFile(file: File): Promise<void> {
  const token = ++runToken
  revokeCleanerUrls(cleanerResult.value)
  cleanerResult.value = null
  cleanerError.value = ''
  if (!file.type.startsWith('image/')) {
    cleanerError.value = '请选择图片文件'
    return
  }

  cleanerProcessing.value = true
  try {
    const decoded = await decodeImageFile(file)
    try {
      if (unmounted || token !== runToken) return
      if (decoded.width <= 0 || decoded.height <= 0) throw new Error('图片尺寸异常')
      const canvas = document.createElement('canvas')
      canvas.width = decoded.width
      canvas.height = decoded.height
      const context = canvas.getContext('2d')
      if (!context) throw new Error('当前浏览器不支持 Canvas')
      const outputType = file.type === 'image/png' ? 'image/png' : 'image/jpeg'
      if (outputType === 'image/jpeg') {
        context.fillStyle = '#ffffff'
        context.fillRect(0, 0, canvas.width, canvas.height)
      }
      context.drawImage(decoded.source, 0, 0, canvas.width, canvas.height)
      const blob = await canvasToBlob(canvas, outputType, outputType === 'image/jpeg' ? 0.92 : undefined)
      if (unmounted || token !== runToken) return
      const extension = outputType === 'image/png' ? 'png' : 'jpg'
      const baseName = file.name.replace(/\.[^.]+$/, '') || 'image'
      const nextResult: CleanerResult = {
        beforeUrl: URL.createObjectURL(file),
        afterUrl: URL.createObjectURL(blob),
        beforeSize: file.size,
        afterSize: blob.size,
        filename: `${baseName}.cleaned.${extension}`,
        width: canvas.width,
        height: canvas.height,
      }
      if (unmounted || token !== runToken) {
        revokeCleanerUrls(nextResult)
        return
      }
      cleanerResult.value = nextResult
      emit('toast', '已在本地移除图片元数据')
    } finally {
      decoded.release()
    }
  } catch (error) {
    if (!unmounted && token === runToken) {
      cleanerError.value = error instanceof Error ? error.message : '处理图片失败'
    }
  } finally {
    if (!unmounted && token === runToken) {
      cleanerProcessing.value = false
    }
  }
}

function onCleanerFileChange(event: Event): void {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0]
  if (!file) return
  void processCleanerFile(file).finally(() => {
    input.value = ''
  })
}

function onCleanerDragOver(event: DragEvent): void {
  if (event.dataTransfer?.types?.includes('Files')) {
    event.preventDefault()
    isDragging.value = true
  }
}

function onCleanerDragLeave(): void {
  isDragging.value = false
}

function onCleanerDrop(event: DragEvent): void {
  event.preventDefault()
  isDragging.value = false
  const file = event.dataTransfer?.files?.[0]
  if (file) void processCleanerFile(file)
}

const cleanerDelta = computed(() => {
  const result = cleanerResult.value
  if (!result || result.beforeSize <= 0) return ''
  const diff = result.afterSize - result.beforeSize
  const percent = Math.abs((diff / result.beforeSize) * 100).toFixed(1)
  if (diff <= 0) return `体积减少 ${percent}%`
  return `体积增加 ${percent}%`
})

onBeforeUnmount(() => {
  unmounted = true
  runToken += 1
  revokeCleanerUrls(cleanerResult.value)
  cleanerResult.value = null
})
</script>

<template>
  <div class="tools-panel">
    <section class="tools-card" aria-label="一键洗图">
      <header class="tools-card-head">
        <div class="tools-card-title">
          <div>
            <h2>一键洗图</h2>
            <p class="tools-sub">纯浏览器本地处理，不上传任何服务器</p>
          </div>
        </div>
      </header>

      <label
        class="tools-file-label"
        :class="{ 'is-dragging': isDragging }"
        @dragover="onCleanerDragOver"
        @dragleave="onCleanerDragLeave"
        @drop="onCleanerDrop"
      >
        <span>选择或拖拽图片到此处</span>
        <input
          ref="cleanerInput"
          type="file"
          accept="image/*"
          class="tools-file-input"
          :disabled="cleanerProcessing"
          @change="onCleanerFileChange"
        />
      </label>

      <p v-if="cleanerProcessing" class="tools-state">正在本地重编码…</p>
      <p v-if="cleanerError" class="tools-error" role="alert">{{ cleanerError }}</p>

      <div v-if="cleanerResult" class="tools-clean-result">
        <div class="tools-clean-grid">
          <figure class="tools-clean-figure">
            <img :src="cleanerResult.beforeUrl" alt="原图预览" />
            <figcaption>原图 · {{ formatBytes(cleanerResult.beforeSize) }}</figcaption>
          </figure>
          <figure class="tools-clean-figure">
            <img :src="cleanerResult.afterUrl" alt="处理后预览" />
            <figcaption>处理后 · {{ formatBytes(cleanerResult.afterSize) }}</figcaption>
          </figure>
        </div>
        <p class="tools-clean-meta">
          {{ cleanerResult.width }} × {{ cleanerResult.height }}
          <template v-if="cleanerDelta"> · {{ cleanerDelta }}</template>
        </p>
        <div class="tools-clean-actions">
          <a class="tools-primary-btn" :href="cleanerResult.afterUrl" :download="cleanerResult.filename">
            一键下载处理后图片
          </a>
        </div>
      </div>
    </section>
  </div>
</template>
