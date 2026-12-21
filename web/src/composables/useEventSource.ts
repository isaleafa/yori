import { onBeforeUnmount, onMounted } from 'vue'

interface UseEventSourceOptions {
  event?: string
  onMessage: (event: MessageEvent) => void
  enabled?: () => boolean
  onVisible?: () => void
  onUnauthorized?: () => void
}

export function useEventSource(url: string, options: UseEventSourceOptions) {
  let source: EventSource | null = null
  let retryTimer: number | undefined
  let stableTimer: number | undefined
  let retryDelay = 1000
  let consecutiveErrors = 0

  const clearRetry = () => {
    if (retryTimer !== undefined) {
      window.clearTimeout(retryTimer)
      retryTimer = undefined
    }
  }

  const clearStable = () => {
    if (stableTimer !== undefined) {
      window.clearTimeout(stableTimer)
      stableTimer = undefined
    }
  }

  const resetBackoff = () => {
    retryDelay = 1000
    consecutiveErrors = 0
  }

  const stop = () => {
    clearRetry()
    clearStable()
    source?.close()
    source = null
  }

  const probeSession = async () => {
    try {
      const response = await fetch('/api/messages', {
        method: 'GET',
        credentials: 'same-origin',
        cache: 'no-store',
        headers: { Accept: 'application/json' },
      })
      if (response.status === 401) options.onUnauthorized?.()
    } catch {
      // The retry timer continues to handle transient network failures.
    }
  }

  const scheduleRetry = () => {
    if (retryTimer !== undefined || document.visibilityState !== 'visible' || options.enabled?.() === false) return
    const delay = retryDelay
    retryDelay = Math.min(30000, retryDelay * 2)
    retryTimer = window.setTimeout(() => {
      retryTimer = undefined
      start()
    }, delay)
  }

  const start = () => {
    if (source || document.visibilityState !== 'visible' || options.enabled?.() === false || typeof EventSource === 'undefined') return
    source = new EventSource(url, { withCredentials: true })
    const current = source
    const eventName = options.event ?? 'message'
    current.addEventListener(eventName, (event) => {
      resetBackoff()
      options.onMessage(event)
    })
    current.onopen = () => {
      clearStable()
      stableTimer = window.setTimeout(() => {
        stableTimer = undefined
        if (source === current) resetBackoff()
      }, 5000)
    }
    current.onerror = () => {
      if (source !== current) return
      consecutiveErrors += 1
      stop()
      if (consecutiveErrors >= 3) void probeSession()
      scheduleRetry()
    }
  }

  const handleVisibility = () => {
    if (document.visibilityState === 'hidden') {
      stop()
      return
    }
    if (options.enabled?.() !== false) {
      options.onVisible?.()
      start()
    }
  }

  onMounted(() => {
    document.addEventListener('visibilitychange', handleVisibility)
    start()
  })

  onBeforeUnmount(() => {
    document.removeEventListener('visibilitychange', handleVisibility)
    stop()
  })

  return { start, stop }
}
