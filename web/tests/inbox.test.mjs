import assert from 'node:assert/strict'
import test from 'node:test'
import {
  MESSAGE_STATUS_LABELS,
  applyReadReceipt,
  barkConfigLabel,
  initialPageState,
  mergeOlderMessages,
  mergeFreshMessages,
  oldestMessageId,
  sortMessagesByIdDesc,
  unreadMessageIds,
} from '../src/inbox.ts'

function message(id, overrides = {}) {
  return {
    id,
    sender: '10086',
    body: `短信 ${id}`,
    received_at: 1765936800 + id,
    status: 'sent',
    read: false,
    ...overrides,
  }
}

test('推送状态文案描述 Bark 推送结果，配置标签不冒充成功', () => {
  assert.deepEqual(MESSAGE_STATUS_LABELS, {
    sent: '已推送',
    pending: '推送中',
    failed: '推送失败',
    disabled: '未推送',
  })
  assert.equal(barkConfigLabel(true), 'Bark 已配置')
  assert.equal(barkConfigLabel(false), 'Bark 未配置')
})

test('首屏按 id 降序，空列表不会被错误地允许继续分页', () => {
  const page = initialPageState({
    messages: [message(10), message(12), message(11)],
    bark: true,
    has_more: true,
    readSyncSupported: true,
  })
  assert.deepEqual(page.messages.map(({ id }) => id), [12, 11, 10])
  assert.equal(page.hasMore, true)
  assert.equal(oldestMessageId(page.messages), 10)

  const emptyPage = initialPageState({
    messages: [],
    bark: false,
    has_more: true,
    readSyncSupported: true,
  })
  assert.equal(emptyPage.hasMore, false)
})

test('加载历史时去重、保留现有已读状态并按游标确认真正向更早推进', () => {
  const current = [message(102, { read: true }), message(101), message(100, { read: true })]
  const incoming = [message(100, { read: false }), message(99), message(98)]
  const merged = mergeOlderMessages(current, incoming, 100)

  assert.deepEqual(merged.messages.map(({ id }) => id), [102, 101, 100, 99, 98])
  assert.equal(merged.addedCount, 2)
  assert.equal(merged.progressed, true)
  assert.equal(merged.messages.find(({ id }) => id === 100).read, true)
})

test('重复页或只返回更新的 id 不算历史推进，防止加载按钮死循环', () => {
  const merged = mergeOlderMessages(
    [message(100), message(99)],
    [message(101), message(100), message(99)],
    99,
  )
  assert.equal(merged.progressed, false)
  assert.equal(oldestMessageId(merged.messages), 99)

  const sorted = sortMessagesByIdDesc([message(1), message(3), message(2)])
  assert.deepEqual(sorted.map(({ id }) => id), [3, 2, 1])
})

test('已读回执只更新指定未读消息，重复 id 只同步一次', () => {
  const items = [message(3), message(2, { read: true }), message(1)]
  assert.deepEqual(unreadMessageIds(items), [3, 1])
  assert.deepEqual(unreadMessageIds([...items, message(3)]), [3, 1])

  const updated = applyReadReceipt(items, [3, 3, 1])
  assert.deepEqual(updated.map(({ id, read }) => ({ id, read })), [
    { id: 3, read: true },
    { id: 2, read: true },
    { id: 1, read: true },
  ])
  assert.equal(items[0].read, false)
})

test('刷新首页只合并新消息，保留历史、已读，并优先信任服务端显式取件状态', () => {
  const current = [
    message(10, { read: true }),
    message(9, { picked_up: false }),
    message(8),
    message(7, { picked_up: true }),
  ]
  const merged = mergeFreshMessages(
    current,
    [
      message(11),
      message(10, { read: false }),
      message(9), // 旧接口缺省 picked_up，回退本地兼容状态
      message(7, { picked_up: false }), // 服务端明确恢复为待取件，覆盖本地缓存
    ],
    new Set([9, 7]),
  )
  assert.deepEqual(merged.messages.map(({ id }) => id), [11, 10, 9, 8, 7])
  assert.equal(merged.messages.find(({ id }) => id === 10)?.read, true)
  assert.equal(merged.messages.find(({ id }) => id === 9)?.picked_up, true)
  assert.equal(merged.messages.find(({ id }) => id === 7)?.picked_up, false)
  assert.equal(merged.addedCount, 1)
})
