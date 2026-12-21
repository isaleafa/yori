import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import vm from 'node:vm'

const root = new URL('../', import.meta.url)

function createWorkerHarness(fetchImpl) {
  const listeners = new Map()
  const stores = new Map()
  const lifecycle = { skipWaiting: 0, claim: 0 }
  const networkCalls = []

  function store(name) {
    if (!stores.has(name)) stores.set(name, new Map())
    const entries = stores.get(name)
    return {
      async addAll(paths) {
        for (const path of paths) entries.set(path, new Response('shell'))
      },
      async put(request, response) {
        entries.set(typeof request === 'string' ? request : request.url, response)
      },
      async keys() {
        return [...entries.keys()]
      },
      async delete(request) {
        return entries.delete(typeof request === 'string' ? request : request.url)
      },
    }
  }

  const caches = {
    async open(name) {
      return store(name)
    },
    async keys() {
      return [...stores.keys()]
    },
    async delete(name) {
      return stores.delete(name)
    },
    async match(request) {
      const key = typeof request === 'string' ? request : request.url
      for (const entries of stores.values()) {
        if (entries.has(key)) return entries.get(key)
      }
      return undefined
    },
  }

  const self = {
    location: { origin: 'https://yori.example' },
    addEventListener(type, listener) {
      listeners.set(type, listener)
    },
    async skipWaiting() {
      lifecycle.skipWaiting += 1
    },
    clients: {
      async claim() {
        lifecycle.claim += 1
      },
    },
  }

  const workerSource = readFileSync(new URL('public/sw.js', root), 'utf8')
  vm.runInNewContext(workerSource, {
    self,
    caches,
    fetch: fetchImpl ?? (async (request) => {
      networkCalls.push(typeof request === 'string' ? request : request.url)
      return new Response('network')
    }),
    URL,
    Response,
    Promise,
  })

  async function dispatchLifecycle(type) {
    let pending
    listeners.get(type)({ waitUntil: (promise) => (pending = promise) })
    await pending
  }

  async function dispatchFetch(request) {
    let responsePromise
    listeners.get('fetch')({
      request,
      respondWith: (promise) => {
        responsePromise = promise
      },
    })
    return responsePromise ? await responsePromise : null
  }

  return { stores, lifecycle, networkCalls, dispatchLifecycle, dispatchFetch }
}

test('Service Worker 升级会清理旧缓存、立即接管，并且不拦截 API 和 DNS', async () => {
  const worker = createWorkerHarness()
  worker.stores.set('sms-inbox-v1', new Map())

  await worker.dispatchLifecycle('install')
  assert.equal(worker.lifecycle.skipWaiting, 1)
  assert.equal(worker.stores.has('sms-inbox-v5'), true)

  await worker.dispatchLifecycle('activate')
  worker.networkCalls.length = 0
  assert.equal(worker.lifecycle.claim, 1)
  assert.equal(worker.stores.has('sms-inbox-v1'), false)
  assert.equal(worker.stores.has('sms-inbox-v5'), true)

  // 使用默认可缓存的 destination，确认放行来自路径守卫而非分支碰巧跳过
  const apiRequest = {
    method: 'GET',
    url: 'https://yori.example/api/messages?before=20',
    mode: 'cors',
    destination: 'script',
  }
  const dnsRequest = {
    method: 'GET',
    url: 'https://yori.example/dns-query?name=example.com',
    mode: 'cors',
    destination: 'script',
  }
  const dnsSubpathRequest = { ...dnsRequest, url: 'https://yori.example/dns-query/example' }
  const appRequest = { ...dnsRequest, url: 'https://yori.example/app/settings' }
  assert.equal(await worker.dispatchFetch(apiRequest), null)
  assert.equal(await worker.dispatchFetch(dnsRequest), null)
  assert.equal(await worker.dispatchFetch(dnsSubpathRequest), null)
  assert.equal(await worker.dispatchFetch(appRequest), null)
  assert.deepEqual(worker.networkCalls, [])
})

test('Service Worker 对 hash 静态资源使用 Cache-First，并让入口更新绕过 HTTP 缓存', async () => {
  const worker = createWorkerHarness()
  await worker.dispatchLifecycle('install')
  await worker.dispatchLifecycle('activate')
  worker.networkCalls.length = 0

  const assetRequest = {
    method: 'GET',
    url: 'https://yori.example/assets/index-new.js',
    mode: 'cors',
    destination: 'script',
  }
  const response = await worker.dispatchFetch(assetRequest)
  assert.equal(await response.text(), 'network')
  assert.deepEqual(worker.networkCalls, [assetRequest.url])
  assert.equal(worker.stores.get('sms-inbox-v5').has(assetRequest.url), true)

  const mainSource = readFileSync(new URL('src/main.ts', root), 'utf8')
  assert.match(mainSource, /updateViaCache:\s*'none'/)
  assert.match(mainSource, /registration\.update\(\)/)
  assert.match(mainSource, /controllerchange/)
  assert.match(mainSource, /hasActiveDraft/)
  assert.match(mainSource, /yori:sw-update-ready/)
})

test('Service Worker 导航请求遇到非 2xx 时回退入口缓存', async () => {
  const calls = []
  let shouldFail = false
  const worker = createWorkerHarness(async (request) => {
    calls.push(typeof request === 'string' ? request : request.url)
    if (shouldFail) {
      return new Response('server error', { status: 503 })
    }
    return new Response('cached shell')
  })
  await worker.dispatchLifecycle('install')
  await worker.dispatchLifecycle('activate')
  calls.length = 0
  shouldFail = true

  const response = await worker.dispatchFetch({
    method: 'GET',
    url: 'https://yori.example/account',
    mode: 'navigate',
    destination: 'document',
  })
  assert.equal(await response.text(), 'cached shell')
  assert.deepEqual(calls, ['https://yori.example/account'])
})
