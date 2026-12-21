<script setup lang="ts">
import { computed, onMounted, onBeforeUnmount, ref } from 'vue'
import { splitBodyWithLinks } from './format'

type ResizeCallback = () => void

const resizeCallbacks = new WeakMap<Element, ResizeCallback>()
const sharedResizeObserver = typeof ResizeObserver === 'undefined'
  ? null
  : new ResizeObserver((entries) => {
      const callbacks: ResizeCallback[] = []
      for (const entry of entries) {
        const callback = resizeCallbacks.get(entry.target)
        if (callback) callbacks.push(callback)
      }
      if (callbacks.length === 0) return
      requestAnimationFrame(() => callbacks.forEach((callback) => callback()))
    })

function observeElement(element: Element, callback: ResizeCallback): () => void {
  resizeCallbacks.set(element, callback)
  sharedResizeObserver?.observe(element)
  return () => {
    resizeCallbacks.delete(element)
    sharedResizeObserver?.unobserve(element)
  }
}

const props = defineProps<{ body: string; id: number; full?: boolean }>()
const segments = computed(() => splitBodyWithLinks(props.body))
const text = ref<HTMLParagraphElement>()
const expanded = ref(false)
const lengthy = ref(false)
function measureLength(): void {
  if (props.full || !text.value) {
    lengthy.value = false
    return
  }
  const lineHeight = parseFloat(getComputedStyle(text.value).lineHeight)
  lengthy.value = text.value.offsetHeight > 2 * lineHeight + 1
}
let stopObserving: () => void = () => undefined
onMounted(() => {
  if (text.value) stopObserving = observeElement(text.value, measureLength)
  measureLength()
})
onBeforeUnmount(() => stopObserving())
</script>

<template>
  <div class="body-wrap">
    <div :id="'body-' + id" :class="{ clipped: !full && lengthy && !expanded }">
      <p ref="text" class="message-body">
        <template v-for="(seg, idx) in segments" :key="idx">
          <a
            v-if="seg.href"
            class="message-inline-link"
            :href="seg.href"
            target="_blank"
            rel="noopener noreferrer"
            @click.stop
          >{{ seg.text }}</a>
          <template v-else>{{ seg.text }}</template>
        </template>
      </p>
    </div>
    <button v-if="!full && lengthy" class="copy-button toggle" type="button"
      :aria-controls="'body-' + id" :aria-expanded="expanded" @click="expanded = !expanded">
      {{ expanded ? '收起' : '展开' }}
    </button>
  </div>
</template>
