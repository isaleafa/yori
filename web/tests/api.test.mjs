import assert from 'node:assert/strict'
import test from 'node:test'
import {
  ApiError,
  fetchMessages,
  markMessagesRead,
  messagesUrl,
  parseMessagesResponse,
} from '../src/api.ts'

function message(overrides = {}) {
  return {
    id: 7,
    sender: '10086',
    body: '测试短信',
    received_at: 1765936800,
    status: 'sent',
    ...overrides,
  }
}

test('旧服务缺少分页和已读字段时保持收件箱可用并禁用不存在的同步能力', () => {
  const response = parseMessagesResponse({
    bark: true,
    messages: [message(), message({ id: 6, status: 'disabled' })],
  })

  assert.equal(response.bark, true)
  assert.equal(response.has_more, false)
  assert.equal(response.readSyncSupported, false)
  assert.deepEqual(
    response.messages.map(({ id, read }) => ({ id, read })),
    [
      { id: 7, read: false },
      { id: 6, read: false },
    ],
  )
})

test('新服务解析 has_more 和逐条 read，旧服务空响应不会被误判为支持已读', () => {
  const page = parseMessagesResponse({
    bark: false,
    has_more: true,
    messages: [message({ read: true }), message({ id: 6, read: false })],
  })
  assert.equal(page.has_more, true)
  assert.equal(page.readSyncSupported, true)
  assert.deepEqual(page.messages.map(({ read }) => read), [true, false])

  const emptyNew = parseMessagesResponse({ bark: false, has_more: false, messages: [] })
  assert.equal(emptyNew.readSyncSupported, true)
  const emptyLegacy = parseMessagesResponse({ bark: false, messages: [] })
  assert.equal(emptyLegacy.readSyncSupported, false)
})

test('部分消息带 read 而其他缺失时拒绝不一致数据', () => {
  assert.throws(
    () =>
      parseMessagesResponse({
        bark: true,
        has_more: false,
        messages: [message({ read: true }), message({ id: 6 })],
      }),
    (error) => error instanceof ApiError && error.status === 0,
  )
})

test('分页 URL 只在有游标时带 before，并按游标请求', async (t) => {
  assert.equal(messagesUrl(), '/api/messages')
  assert.equal(messagesUrl(42), '/api/messages?before=42')
  assert.throws(() => messagesUrl(0), ApiError)

  const originalFetch = globalThis.fetch
  t.after(() => {
    globalThis.fetch = originalFetch
  })
  const calls = []
  globalThis.fetch = async (input, init) => {
    calls.push({ input, init })
    return new Response(
      JSON.stringify({ bark: true, has_more: true, messages: [message({ id: 41, read: true })] }),
      { status: 200, headers: { 'Content-Type': 'application/json' } },
    )
  }

  const page = await fetchMessages(42)
  assert.equal(calls.length, 1)
  assert.equal(calls[0].input, '/api/messages?before=42')
  assert.equal(calls[0].init.method, 'GET')
  assert.equal(calls[0].init.credentials, 'same-origin')
  assert.equal(calls[0].init.cache, 'no-store')
  assert.equal(page.has_more, true)
  assert.equal(page.messages[0].read, true)
})

test('已读请求使用 POST /api/read、去重 ids，并只把 204 当作已同步', async (t) => {
  const originalFetch = globalThis.fetch
  t.after(() => {
    globalThis.fetch = originalFetch
  })
  const calls = []
  globalThis.fetch = async (input, init) => {
    calls.push({ input, init })
    return new Response(null, { status: 204 })
  }

  assert.equal(await markMessagesRead([9, 3, 9, 1]), 'updated')
  assert.equal(calls.length, 1)
  assert.equal(calls[0].input, '/api/read')
  assert.equal(calls[0].init.method, 'POST')
  assert.equal(calls[0].init.credentials, 'same-origin')
  assert.equal(calls[0].init.headers['Content-Type'], 'application/json')
  assert.deepEqual(JSON.parse(calls[0].init.body), { ids: [9, 3, 1] })
})

test('旧服务没有 /api/read 时降级为 unsupported，401 和 500 仍明确报错', async (t) => {
  const originalFetch = globalThis.fetch
  t.after(() => {
    globalThis.fetch = originalFetch
  })

  for (const status of [404, 405, 501]) {
    globalThis.fetch = async () => new Response(null, { status })
    assert.equal(await markMessagesRead([2]), 'unsupported')
  }

  globalThis.fetch = async () => new Response(null, { status: 401 })
  await assert.rejects(
    () => markMessagesRead([2]),
    (error) => error instanceof ApiError && error.status === 401,
  )

  globalThis.fetch = async () => new Response(null, { status: 500 })
  await assert.rejects(
    () => markMessagesRead([2]),
    (error) => error instanceof ApiError && error.status === 500,
  )
})

test('消息请求透传 AbortSignal，并保留 AbortError 语义', async (t) => {
  const originalFetch = globalThis.fetch
  t.after(() => {
    globalThis.fetch = originalFetch
  })
  const controller = new AbortController()
  let receivedSignal
  globalThis.fetch = async (_input, init) => {
    receivedSignal = init.signal
    throw new DOMException('aborted', 'AbortError')
  }
  await assert.rejects(() => fetchMessages(undefined, { signal: controller.signal }), (error) => error.name === 'AbortError')
  assert.equal(receivedSignal, controller.signal)
})
