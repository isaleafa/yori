import { createApp } from 'vue'
import App from './App.vue'
import './style.css'

createApp(App).mount('#app')

if (import.meta.env.PROD && 'serviceWorker' in navigator) {
  const hadController = navigator.serviceWorker.controller !== null
  let reloadingForWorker = false

  const hasActiveDraft = (): boolean => {
    return Array.from(document.querySelectorAll('input, textarea')).some((element) => {
      if (element instanceof HTMLInputElement) {
        return element.type === 'password' || element.value.trim().length > 0
      }
      return element instanceof HTMLTextAreaElement && element.value.trim().length > 0
    })
  }

  const reloadForWorker = () => {
    if (reloadingForWorker || hasActiveDraft()) {
      window.dispatchEvent(new CustomEvent('yori:sw-update-ready'))
      if (!document.querySelector('[data-yori-sw-update]')) {
        const banner = document.createElement('div')
        banner.dataset.yoriSwUpdate = 'true'
        banner.setAttribute('role', 'status')
        banner.textContent = 'Yori 已更新。'
        const button = document.createElement('button')
        button.type = 'button'
        button.textContent = '立即更新'
        button.addEventListener('click', () => {
          banner.remove()
          reloadingForWorker = true
          window.location.reload()
        })
        banner.append(button)
        Object.assign(banner.style, {
          position: 'fixed', top: '12px', left: '50%', transform: 'translateX(-50%)', zIndex: '9999',
          padding: '10px 14px', borderRadius: '999px', background: '#1e3328', color: '#f7f7f2',
          display: 'flex', gap: '10px', alignItems: 'center', boxShadow: '0 8px 24px rgba(0,0,0,.2)',
        })
        document.body.append(banner)
      }
      return
    }
    reloadingForWorker = true
    window.location.reload()
  }

  navigator.serviceWorker.addEventListener('controllerchange', () => {
    if (!hadController) return
    reloadForWorker()
  })

  window.addEventListener('yori:sw-update-apply', reloadForWorker)

  window.addEventListener('load', () => {
    void navigator.serviceWorker
      .register('/sw.js', { updateViaCache: 'none' })
      .then((registration) => {
        const checkForUpdate = () => {
          if (navigator.onLine) void registration.update().catch(() => undefined)
        }

        document.addEventListener('visibilitychange', () => {
          if (document.visibilityState === 'visible') checkForUpdate()
        })
        window.addEventListener('online', checkForUpdate)
        checkForUpdate()
      })
      .catch(() => undefined)
  })
}
