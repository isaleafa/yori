import type { Message, MessageStatus, MessagesResponse } from './types.ts'

export const MESSAGE_STATUS_LABELS: Record<MessageStatus, string> = {
  sent: '已推送',
  pending: '推送中',
  failed: '推送失败',
  disabled: '未推送',
}

export function barkConfigLabel(enabled: boolean): string {
  return enabled ? 'Bark 已配置' : 'Bark 未配置'
}

export function sortMessagesByIdDesc(messages: readonly Message[]): Message[] {
  return [...messages].sort((left, right) => right.id - left.id)
}

export function oldestMessageId(messages: readonly Message[]): number | null {
  if (messages.length === 0) return null
  return messages.reduce((oldest, message) => Math.min(oldest, message.id), messages[0].id)
}

export interface OlderPageMerge {
  messages: Message[]
  addedCount: number
  progressed: boolean
}

export interface FreshPageMerge {
  messages: Message[]
  addedCount: number
}

export function mergeFreshMessages(
  current: readonly Message[],
  incoming: readonly Message[],
  pickedUpIds: ReadonlySet<number> = new Set(),
): FreshPageMerge {
  const merged = new Map(current.map((message) => [message.id, message]))
  let addedCount = 0

  for (const incomingMessage of incoming) {
    const existing = merged.get(incomingMessage.id)
    const resolvedPickedUp =
      typeof incomingMessage.picked_up === 'boolean'
        ? incomingMessage.picked_up
        : Boolean(existing?.picked_up) || pickedUpIds.has(incomingMessage.id)
    if (existing) {
      merged.set(incomingMessage.id, {
        ...existing,
        ...incomingMessage,
        read: existing.read || incomingMessage.read,
        picked_up: resolvedPickedUp,
      })
      continue
    }
    merged.set(incomingMessage.id, {
      ...incomingMessage,
      picked_up: resolvedPickedUp,
    })
    addedCount += 1
  }

  return { messages: sortMessagesByIdDesc([...merged.values()]), addedCount }
}

export function mergeOlderMessages(
  current: readonly Message[],
  incoming: readonly Message[],
  cursor: number,
): OlderPageMerge {
  const merged = new Map(current.map((message) => [message.id, message]))
  let addedCount = 0

  for (const message of incoming) {
    if (merged.has(message.id)) continue
    merged.set(message.id, message)
    addedCount += 1
  }

  const messages = sortMessagesByIdDesc([...merged.values()])
  const oldest = oldestMessageId(messages)
  return {
    messages,
    addedCount,
    progressed: oldest !== null && oldest < cursor,
  }
}

export function unreadMessageIds(messages: readonly Message[]): number[] {
  return [...new Set(messages.filter((message) => !message.read).map((message) => message.id))]
}

export function applyReadReceipt(messages: readonly Message[], ids: Iterable<number>): Message[] {
  const marked = new Set(ids)
  return messages.map((message) =>
    marked.has(message.id) && !message.read ? { ...message, read: true } : message,
  )
}

export function initialPageState(payload: MessagesResponse): {
  messages: Message[]
  hasMore: boolean
} {
  const messages = sortMessagesByIdDesc(payload.messages)
  return {
    messages,
    hasMore: payload.has_more && messages.length > 0,
  }
}
