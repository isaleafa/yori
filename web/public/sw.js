const CACHE_PREFIX = 'sms-inbox-'
const CACHE_NAME = `${CACHE_PREFIX}v5`
const APP_SHELL = ['/', '/manifest.webmanifest', '/icons/icon-192.png', '/icons/icon-512.png']
const MAX_CACHE_ENTRIES = 80

function isBypassed(url) {
  return (
    url.origin !== self.location.origin ||
    url.pathname.startsWith('/api/') ||
    url.pathname === '/dns-query' ||
    url.pathname.startsWith('/dns-query/') ||
    url.pathname === '/app' ||
    url.pathname.startsWith('/app/')
  )
}

async function trimCache(cache) {
  const keys = await cache.keys()
  if (keys.length <= MAX_CACHE_ENTRIES) return
  await Promise.all(keys.slice(0, keys.length - MAX_CACHE_ENTRIES).map((request) => cache.delete(request)))
}

async function cacheResponse(request, response) {
  if (!response.ok) return response
  const cache = await caches.open(CACHE_NAME)
  await cache.put(request, response.clone())
  await trimCache(cache)
  return response
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then(async (cache) => {
      await Promise.all(APP_SHELL.map(async (path) => {
        try {
          const response = await fetch(path)
          if (response.ok) await cache.put(path, response)
        } catch {
          // An unavailable shell asset should not block installation.
        }
      }))
    })
      .then(() => self.skipWaiting()),
  )
})

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter((key) => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME)
            .map((key) => caches.delete(key)),
        ),
      )
      .then(() => self.clients.claim()),
  )
})

self.addEventListener('fetch', (event) => {
  const { request } = event
  if (request.method !== 'GET') return

  const url = new URL(request.url)
  if (isBypassed(url)) return

  if (request.mode === 'navigate') {
    event.respondWith(
      (async () => {
        try {
          const response = await fetch(request)
          if (response.ok) {
            await cacheResponse('/', response.clone())
            return response
          }
          return (await caches.match(request)) || (await caches.match('/')) || response
        } catch {
          return (await caches.match(request)) || (await caches.match('/')) || Response.error()
        }
      })(),
    )
    return
  }

  if (!url.pathname.startsWith('/assets/')) return

  event.respondWith(
    (async () => {
      const cached = await caches.match(request)
      if (cached) return cached

      try {
        return await cacheResponse(request, await fetch(request))
      } catch {
        return Response.error()
      }
    })(),
  )
})
