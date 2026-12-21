export type MessageStatus = 'sent' | 'pending' | 'failed' | 'disabled'

export type MessageSource = 'f50' | 'k40'

export interface Message {
  id: number
  sender: string
  body: string
  received_at: number
  status: MessageStatus
  read: boolean
  picked_up?: boolean
  source?: MessageSource
  sim_slot?: string
}

export interface MessagesResponse {
  messages: Message[]
  bark: boolean
  has_more: boolean
  readSyncSupported: boolean
}
