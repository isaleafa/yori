export interface InlineToken {
  type: 'text' | 'code' | 'link'
  text: string
  href?: string
  bold?: boolean
}

export interface MarkdownBlock {
  kind: 'h1' | 'h2' | 'h3' | 'p' | 'blockquote' | 'ul' | 'ol' | 'hr'
  tokens: InlineToken[]
  items: InlineToken[][]
}

export interface HealthService {
  name: string
  statusSummary: string
  hasError: boolean
  hasWarn: boolean
  recentTimes: string[]
  details: string[]
}

export interface HealthDoc {
  kind: 'health'
  windowText: string
  errorCount: number
  warnCount: number
  fiveXXCount: number | null
  gatewaySummary?: string
  activeServices: HealthService[]
  quietServices: string[]
  footnotes: string[]
}

export interface EditorialStory {
  index: string
  topic?: string
  title: string
  titleUrl?: string
  summary: string
  takeaway?: string
  sourceName?: string
  originLabel?: string
  originUrl?: string
}

export interface EditorialDoc {
  kind: 'editorial'
  eyebrow?: string
  stories: EditorialStory[]
  attribution?: string
}

export interface PaperHighlight {
  label: string
  text: string
}

export interface PaperCard {
  index: string
  title: string
  arxivUrl?: string
  authors?: string
  published?: string
  highlights: PaperHighlight[]
  extraBullets: string[]
}

export interface PaperDoc {
  kind: 'paper'
  candidateCount?: string
  selectedCount?: string
  conclusion?: string
  metaBullets: string[]
  backgroundSections: { heading: string; blocks: MarkdownBlock[] }[]
  papers: PaperCard[]
}

export interface MailEntry {
  subject: string
  mailbox?: string
  summary: string
  action?: string
  deadline?: string
}

export interface MailGroup {
  title: string
  tone: 'danger' | 'warn' | 'muted' | 'indigo'
  items: MailEntry[]
}

export interface MailDoc {
  kind: 'mail'
  windowText?: string
  emptyMessage?: string
  groups: MailGroup[]
  footnotes: string[]
}

export interface AlertDoc {
  kind: 'alert'
  sourceRule?: string
  blocks: MarkdownBlock[]
}

export interface GenericDoc {
  kind: 'markdown'
  blocks: MarkdownBlock[]
}

export type RichFeedDoc = HealthDoc | EditorialDoc | PaperDoc | MailDoc | AlertDoc | GenericDoc

export interface FeedParseInput {
  channel: string
  level: string
  source?: string
  body_md: string
}

export function isSafeHttpUrl(raw: string): boolean {
  const url = raw.trim()
  if (!/^https?:\/\//i.test(url)) return false
  if (url.length <= 'https://'.length - 1) return false
  if (/[\s<>"'`]/.test(url)) return false
  for (let i = 0; i < url.length; i += 1) {
    const code = url.charCodeAt(i)
    if (code < 0x20 || code === 0x7f) return false
  }
  return true
}

function matchMarkdownLink(source: string, start: number): { label: string; url: string; end: number } | null {
  if (source[start] !== '[') return null
  const labelEnd = source.indexOf(']', start + 1)
  if (labelEnd < 0 || source[labelEnd + 1] !== '(') return null
  const urlEnd = source.indexOf(')', labelEnd + 2)
  if (urlEnd < 0) return null
  const url = source.slice(labelEnd + 2, urlEnd).trim()
  if (!isSafeHttpUrl(url)) return null
  const label = source.slice(start + 1, labelEnd).trim()
  return { label, url, end: urlEnd + 1 }
}

export function parseInline(source: string, bold = false): InlineToken[] {
  const tokens: InlineToken[] = []
  let buffer = ''
  let i = 0

  const flush = (): void => {
    if (!buffer) return
    tokens.push({ type: 'text', text: buffer, bold: bold || undefined })
    buffer = ''
  }

  while (i < source.length) {
    const ch = source[i]

    if (ch === '`') {
      const end = source.indexOf('`', i + 1)
      if (end > i) {
        flush()
        tokens.push({ type: 'code', text: source.slice(i + 1, end), bold: bold || undefined })
        i = end + 1
        continue
      }
    }

    const marker = source.slice(i, i + 2)
    if (marker === '**' || marker === '__') {
      const end = source.indexOf(marker, i + 2)
      if (end > i + 2) {
        flush()
        const inner = parseInline(source.slice(i + 2, end), true)
        tokens.push(...inner)
        i = end + 2
        continue
      }
    }

    if (ch === '[') {
      const link = matchMarkdownLink(source, i)
      if (link) {
        flush()
        tokens.push({
          type: 'link',
          text: link.label || link.url,
          href: link.url,
          bold: bold || undefined,
        })
        i = link.end
        continue
      }
    }

    if ((ch === 'h' || ch === 'H') && /^https?:\/\//i.test(source.slice(i, i + 8))) {
      let j = i
      while (j < source.length && !/[\s<>"'`，。；！？、）】]/.test(source[j])) j += 1
      let url = source.slice(i, j)
      const trailing = url.match(/[.,;:!?)\]}]+$/)
      if (trailing) {
        url = url.slice(0, -trailing[0].length)
        j = i + url.length
      }
      if (url && isSafeHttpUrl(url)) {
        flush()
        tokens.push({ type: 'link', text: url, href: url, bold: bold || undefined })
        i = j
        continue
      }
    }

    buffer += ch
    i += 1
  }

  flush()
  return tokens
}

const HEADING_RE = /^\s*(#{1,3})\s+(.*)$/
const HR_RE = /^\s*(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$/
const QUOTE_RE = /^\s*>\s?(.*)$/
const UL_RE = /^\s*[-*+]\s+(.*)$/
const OL_RE = /^\s*\d+[.)]\s+(.*)$/

function isBlockStart(line: string): boolean {
  return (
    HEADING_RE.test(line) ||
    HR_RE.test(line) ||
    QUOTE_RE.test(line) ||
    UL_RE.test(line) ||
    OL_RE.test(line)
  )
}

export function parseMarkdown(body: string): MarkdownBlock[] {
  const lines = body.replace(/\r\n?/g, '\n').split('\n')
  const blocks: MarkdownBlock[] = []
  let i = 0

  while (i < lines.length) {
    const line = lines[i]
    if (!line.trim()) {
      i += 1
      continue
    }

    const heading = line.match(HEADING_RE)
    if (heading) {
      const level = heading[1].length
      const content = heading[2].replace(/\s+#+\s*$/, '').trim()
      blocks.push({
        kind: level === 1 ? 'h1' : level === 2 ? 'h2' : 'h3',
        tokens: parseInline(content),
        items: [],
      })
      i += 1
      continue
    }

    if (HR_RE.test(line)) {
      blocks.push({ kind: 'hr', tokens: [], items: [] })
      i += 1
      continue
    }

    if (QUOTE_RE.test(line)) {
      const quoteLines: string[] = []
      while (i < lines.length) {
        const match = lines[i].match(QUOTE_RE)
        if (!match) break
        quoteLines.push(match[1])
        i += 1
      }
      blocks.push({ kind: 'blockquote', tokens: parseInline(quoteLines.join('\n').trim()), items: [] })
      continue
    }

    if (UL_RE.test(line) || OL_RE.test(line)) {
      const ordered = OL_RE.test(line)
      const itemRe = ordered ? OL_RE : UL_RE
      const listItems: InlineToken[][] = []
      while (i < lines.length) {
        const match = lines[i].match(itemRe)
        if (!match) break
        listItems.push(parseInline(match[1].trim()))
        i += 1
      }
      blocks.push({ kind: ordered ? 'ol' : 'ul', tokens: [], items: listItems })
      continue
    }

    const paragraphLines: string[] = []
    while (i < lines.length && lines[i].trim() && !isBlockStart(lines[i])) {
      paragraphLines.push(lines[i].trim())
      i += 1
    }
    if (paragraphLines.length === 0) {
      paragraphLines.push(line.trim())
      i += 1
    }
    blocks.push({ kind: 'p', tokens: parseInline(paragraphLines.join('\n')), items: [] })
  }

  return blocks
}

function stripEmphasis(text: string): string {
  return text.replace(/\*\*/g, '').replace(/__/g, '').trim()
}

function splitParagraphs(body: string): string[] {
  return body
    .replace(/\r\n?/g, '\n')
    .split(/\n\n+/)
    .map((b) => b.trim())
    .filter(Boolean)
}

const GLOBAL_HEALTH_STAT_RE = /^错误\s*(\d+)\s*条\s*[·・,，]\s*告警\s*(\d+)\s*条(?:\s*[·・,，]\s*(?:容器访问日志\s*)?5xx\s*(\d+)\s*条)?$/

function parseHealthDoc(body: string): HealthDoc | null {
  let errorCount: number | null = null
  let warnCount: number | null = null
  let fiveXXCount: number | null = null
  let windowText = ''
  let gatewaySummary: string | undefined
  const activeServices: HealthService[] = []
  const quietServices: string[] = []
  const footnotes: string[] = []

  for (const block of splitParagraphs(body)) {
    const lines = block.split('\n').map(stripEmphasis).filter(Boolean)
    if (lines.length === 0) continue
    const first = lines[0]

    // Strictly match ONLY the global summary block (never a service heading with both error & warn).
    if (errorCount === null && (first.startsWith('近 24 小时日志') || GLOBAL_HEALTH_STAT_RE.test(first))) {
      let matched = false
      for (const l of lines) {
        if (l.startsWith('近 24 小时日志')) {
          windowText = l.replace('近 24 小时日志', '').replace(/^[ ·・:：]+|[ ·・:：]+$/g, '')
        } else {
          const sm = l.match(GLOBAL_HEALTH_STAT_RE)
          if (sm) {
            errorCount = Number(sm[1]) || 0
            warnCount = Number(sm[2]) || 0
            fiveXXCount = sm[3] !== undefined ? Number(sm[3]) : null
            matched = true
          }
        }
      }
      if (matched) continue
    }
    if (first.startsWith('生产入口转发记录') || first.startsWith('测试入口转发记录')) {
      gatewaySummary = first
      continue
    }
    if (first.startsWith('按日志条目计数') || first.includes('HTTP 5xx 取自')) {
      footnotes.push(lines.join(' '))
      continue
    }
    if (lines.length === 1 && (first.includes('统计窗口内未读到日志记录') || first.includes('容器创建时间晚于统计窗口'))) {
      const name = (first.split('·')[0] || first).replace(/日志/g, '').trim()
      if (name && !quietServices.includes(name)) quietServices.push(name)
      continue
    }
    const parts = first.split('·').map((s) => s.trim())
    const name = (parts[0] || first).replace(/日志/g, '').trim() || first
    const statusSummary = parts.slice(1).join(' · ')
    const recentTimes: string[] = []
    const details: string[] = []
    for (const extra of lines.slice(1)) {
      if (extra.startsWith('最近告警') || extra.startsWith('最近错误')) recentTimes.push(extra)
      else details.push(extra)
    }
    const hasError =
      /错误\s*[1-9]\d*\s*条/.test(statusSummary) ||
      (!/错误\s*0\s*条/.test(statusSummary) && recentTimes.some((t) => t.startsWith('最近错误')))
    const hasWarn =
      /告警\s*[1-9]\d*\s*条/.test(statusSummary) ||
      (!/告警\s*0\s*条/.test(statusSummary) && recentTimes.some((t) => t.startsWith('最近告警')))
    activeServices.push({ name, statusSummary, hasError, hasWarn, recentTimes, details })
  }

  if (errorCount === null || warnCount === null || (activeServices.length === 0 && quietServices.length === 0)) {
    return null
  }
  return { kind: 'health', windowText, errorCount, warnCount, fiveXXCount, gatewaySummary, activeServices, quietServices, footnotes }
}

function parseEditorialDoc(body: string): EditorialDoc | null {
  const blocks = splitParagraphs(body)
  let eyebrow: string | undefined
  let attribution: string | undefined
  const stories: EditorialStory[] = []

  for (const block of blocks) {
    const lines = block.split('\n').map((l) => l.trim()).filter(Boolean)
    if (lines.length === 0) continue
    const first = lines[0]
    const numMatch = first.match(/^(?:\*\*)?(\d+)\.(?:\*\*)?\s+(.+)$/)
    if (numMatch) {
      const index = String(Number(numMatch[1]) || stories.length + 1).padStart(2, '0')
      const rawHeader = numMatch[2].trim()
      let topic: string | undefined
      let title = stripEmphasis(rawHeader)
      let titleUrl: string | undefined

      const linkMatch = rawHeader.match(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/)
      if (linkMatch && isSafeHttpUrl(linkMatch[2])) {
        const startIdx = linkMatch.index ?? 0
        const endIdx = startIdx + linkMatch[0].length
        const suffix = stripEmphasis(rawHeader.slice(endIdx))
        if (suffix) {
          // Do not discard trailing content after link; fall back to Markdown.
          return null
        }
        title = stripEmphasis(linkMatch[1])
        titleUrl = linkMatch[2].trim()
        const prefix = stripEmphasis(rawHeader.slice(0, startIdx)).replace(/^[ ·・\-—:：]+|[ ·・\-—:：]+$/g, '')
        if (prefix) {
          if (prefix.length <= 16) topic = prefix
          else return null
        }
      } else {
        const headerText = stripEmphasis(rawHeader)
        const segs = headerText.split(' · ')
        if (segs.length >= 2 && segs[0].length <= 16) {
          topic = segs[0].trim()
          title = segs.slice(1).join(' · ').trim()
        }
      }

      const bodyLines: string[] = []
      let sourceName: string | undefined
      let originLabel: string | undefined
      let originUrl: string | undefined

      for (const extra of lines.slice(1)) {
        const cleanExtra = stripEmphasis(extra)
        if (cleanExtra.startsWith('来源：') || cleanExtra.startsWith('来源:')) {
          sourceName = cleanExtra.slice(3).trim()
          continue
        }
        let lineText = extra
        const tailMatch = lineText.match(/\s*[·・]\s*\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)\s*$/)
        if (tailMatch && isSafeHttpUrl(tailMatch[2])) {
          originLabel = tailMatch[1].trim()
          originUrl = tailMatch[2].trim()
          lineText = lineText.slice(0, tailMatch.index ?? lineText.length).trim()
        }
        if (lineText) bodyLines.push(lineText)
      }

      let summary = bodyLines.join('\n')
      let takeaway: string | undefined
      const tkIdx = summary.search(/可带走[：:]/)
      if (tkIdx >= 0) {
        takeaway = summary.slice(tkIdx + 4).trim()
        summary = summary.slice(0, tkIdx).trim()
      }
      stories.push({ index, topic, title, titleUrl, summary, takeaway, sourceName, originLabel, originUrl })
    } else if (stories.length === 0 && !eyebrow && lines.length === 1 && first.length <= 60) {
      eyebrow = stripEmphasis(first)
    } else if (
      stories.length > 0 &&
      (first.startsWith('数据来源') || first.startsWith('来源：') || first.startsWith('共 ') || first.startsWith('本轮采集'))
    ) {
      attribution = attribution ? `${attribution}\n${block}` : block
    } else {
      return null
    }
  }

  if (stories.length < 2) return null
  return { kind: 'editorial', eyebrow, stories, attribution }
}

function parsePaperDoc(body: string, item: FeedParseInput): PaperDoc | null {
  if (item.channel !== 'paper' && !(body.includes('arXiv') && body.includes('## 1.'))) return null
  const lines = body.replace(/\r\n?/g, '\n').split('\n')
  let candidateCount: string | undefined
  let selectedCount: string | undefined
  let conclusion: string | undefined
  const metaBullets: string[] = []
  const backgroundSections: { heading: string; blocks: MarkdownBlock[] }[] = []
  const papers: PaperCard[] = []

  let mode: 'meta' | 'bg' | 'paper' = 'meta'
  let bgHeading = ''
  let bgLines: string[] = []
  let pIndex = ''
  let pTitle = ''
  let pLines: string[] = []

  const flushBg = (): void => {
    const content = bgLines.join('\n').trim()
    if (bgHeading && content) backgroundSections.push({ heading: bgHeading, blocks: parseMarkdown(content) })
    bgHeading = ''
    bgLines = []
  }

  const flushPaper = (): void => {
    if (!pTitle) return
    let arxivUrl: string | undefined
    let authors: string | undefined
    let published: string | undefined
    const highlights: PaperHighlight[] = []
    const extraBullets: string[] = []
    for (const raw of pLines) {
      const t = raw.trim()
      if (!t) continue
      const stripped = t.startsWith('- ') ? t.slice(2) : t
      const clean = stripEmphasis(stripped)
      const arxivMatch = stripped.match(
        /^(?:\*\*|__)?arxiv(?:\*\*|__)?[：:\s]*(?:\*\*|__)?\s*(?:\[[^\]]+\]\((https?:\/\/[^\s)\u3000-\u9fff\uff00-\uffef]+)\)|(https?:\/\/[^\s)\u3000-\u9fff\uff00-\uffef]+))\s*$/i,
      )
      const matchedArxivUrl = arxivMatch ? (arxivMatch[1] || arxivMatch[2]) : undefined
      if (!arxivUrl && matchedArxivUrl && isSafeHttpUrl(matchedArxivUrl)) {
        arxivUrl = matchedArxivUrl
      } else if (/^作者[：:]/.test(clean)) {
        authors = clean.slice(3).trim()
      } else if (/^发布[：:]/.test(clean)) {
        published = clean.slice(3).trim()
      } else if (/^实验价值[：:]/.test(clean)) {
        const val = clean.slice(5).trim()
        if (val) highlights.push({ label: '实验价值', text: val })
      } else if (/^我建议下一步做的实验[：:]/.test(clean)) {
        const val = clean.slice(11).trim()
        if (val) highlights.push({ label: '建议实验', text: val })
      } else {
        extraBullets.push(stripped)
      }
    }
    papers.push({ index: pIndex, title: pTitle, arxivUrl, authors, published, highlights, extraBullets })
    pIndex = ''
    pTitle = ''
    pLines = []
  }

  for (const raw of lines) {
    const trimmed = raw.trim()
    const pm = trimmed.match(/^##\s+(\d+)\.\s+(.+)$/)
    if (pm) {
      flushBg()
      flushPaper()
      mode = 'paper'
      pIndex = String(Number(pm[1]) || papers.length + 1).padStart(2, '0')
      pTitle = stripEmphasis(pm[2])
      continue
    }
    if (trimmed.startsWith('### ') || trimmed.startsWith('## ')) {
      flushBg()
      flushPaper()
      mode = 'bg'
      bgHeading = stripEmphasis(trimmed.replace(/^#+\s+/, ''))
      continue
    }
    if (mode === 'meta') {
      if (!trimmed) continue
      const clean = stripEmphasis(trimmed.startsWith('- ') ? trimmed.slice(2) : trimmed)
      if (/^结论[：:]/.test(clean)) {
        conclusion = clean.slice(3).trim()
      } else if (/批次候选总数[：:]|精选数量[：:]/.test(clean)) {
        const segments = clean.split(/\s*[·・]\s*/).filter(Boolean)
        for (const seg of segments) {
          const cm = seg.match(/^批次候选总数[：:]\s*([\d,]+\s*篇?)(?:\s*[（(](.+)[）)])?$/)
          const sm = seg.match(/^精选数量[：:]\s*([\d,]+\s*篇?)(?:\s*[（(](.+)[）)])?$/)
          if (cm && !candidateCount) {
            candidateCount = cm[1].trim()
            if (cm[2]?.trim()) metaBullets.push(`候选说明：${cm[2].trim()}`)
          } else if (sm && !selectedCount) {
            selectedCount = sm[1].trim()
            if (sm[2]?.trim()) metaBullets.push(`精选说明：${sm[2].trim()}`)
          } else {
            metaBullets.push(seg)
          }
        }
      } else {
        metaBullets.push(clean)
      }
    } else if (mode === 'bg') {
      bgLines.push(raw)
    } else {
      pLines.push(raw)
    }
  }
  flushBg()
  flushPaper()
  if (papers.length === 0) return null
  return { kind: 'paper', candidateCount, selectedCount, conclusion, metaBullets, backgroundSections, papers }
}

const KNOWN_MAIL_HEADINGS = new Set([
  '需要处理',
  '需处理',
  '待处理',
  '值得一看',
  '待关注',
  '重点关注',
  '可略过',
  '巡检异常',
  '验证码',
  '账单与通知',
  '其他',
])

function parseMailDoc(body: string, item: FeedParseInput): MailDoc | null {
  if (item.channel !== 'mail' && !body.startsWith('收件时段')) return null
  let windowText: string | undefined
  let emptyMessage: string | undefined
  const groups: MailGroup[] = []
  const footnotes: string[] = []
  let currentTitle = '邮件列表'
  let currentItems: MailEntry[] = []

  const toneFor = (title: string): MailGroup['tone'] => {
    if (title.includes('需要处理') || title.includes('需处理') || title.includes('待处理') || title.includes('紧急') || title.includes('异常')) return 'danger'
    if (title.includes('值得一看') || title.includes('待关注') || title.includes('重点关注') || title.includes('重要') || title.includes('提醒')) return 'warn'
    if (title.includes('可略过') || title.includes('推广')) return 'muted'
    return 'indigo'
  }
  const flush = (): void => {
    if (currentItems.length === 0) return
    groups.push({ title: currentTitle, tone: toneFor(currentTitle), items: currentItems })
    currentItems = []
  }

  for (const block of splitParagraphs(body)) {
    const lines = block.split('\n').map(stripEmphasis).filter(Boolean)
    if (lines.length === 0) continue

    while (lines.length > 0 && lines[0].startsWith('收件时段')) {
      windowText = lines.shift()!.replace('收件时段', '').replace(/^[ ·・:：]+|[ ·・:：]+$/g, '')
    }
    if (lines.length === 0) continue

    if (KNOWN_MAIL_HEADINGS.has(lines[0])) {
      flush()
      currentTitle = lines.shift()!
      if (lines.length === 0) continue
    }

    const first = lines[0]
    if (lines.length === 1 && (first.includes('没有符合播报条件') || first.includes('暂无新邮件'))) {
      emptyMessage = first
      continue
    }
    if (lines.length === 1 && first.startsWith('本期优先摘要了')) {
      footnotes.push(first)
      continue
    }
    const headParts = first.split(' · ')
    let subject = first
    let mailbox: string | undefined
    const tail = headParts.length >= 2 ? headParts[headParts.length - 1].trim() : ''
    const looksLikeMailbox =
      tail.length > 0 &&
      tail.length <= 72 &&
      (tail.length <= 14 || tail.includes('@') || /邮箱|公邮|gmail/i.test(tail))
    if (looksLikeMailbox) {
      mailbox = tail
      subject = headParts.slice(0, -1).join(' · ')
    }
    const summaryLines: string[] = []
    let action: string | undefined
    let deadline: string | undefined
    for (const extra of lines.slice(1)) {
      if (!action && /^要做[：:]/.test(extra)) {
        const val = extra.slice(3).trim()
        if (val) action = val
        else summaryLines.push(extra)
      } else if (!deadline && /^时间[：:]/.test(extra)) {
        const val = extra.slice(3).trim()
        if (val) deadline = val
        else summaryLines.push(extra)
      } else {
        summaryLines.push(extra)
      }
    }
    currentItems.push({ subject, mailbox, summary: summaryLines.join('\n'), action, deadline })
  }
  flush()
  if (groups.length === 0 && !emptyMessage && footnotes.length === 0) return null
  return { kind: 'mail', windowText, emptyMessage, groups, footnotes }
}

export function parseRichFeedDoc(item: FeedParseInput): RichFeedDoc {
  const body = (item.body_md || '').trim()
  const isAlertOrWarn = item.level === 'alert' || item.level === 'error' || item.level === 'warn'
  const health = parseHealthDoc(body)
  if (health) return health

  const paper = parsePaperDoc(body, item)
  if (paper) return paper

  if (!isAlertOrWarn && (item.channel === 'brief' || item.source === 'daily-brief' || item.source === 'night-picks')) {
    const editorial = parseEditorialDoc(body)
    if (editorial) return editorial
  }

  const mail = parseMailDoc(body, item)
  if (mail) return mail

  if (isAlertOrWarn) {
    const ls = body.split('\n')
    let sourceRule: string | undefined
    if (ls[0]?.trim().startsWith('> 来源规则：')) {
      sourceRule = ls[0].trim().slice(7).trim()
      ls.shift()
    }
    return { kind: 'alert', sourceRule, blocks: parseMarkdown(ls.join('\n').trim()) }
  }

  return { kind: 'markdown', blocks: parseMarkdown(body) }
}

export function summarizeRichFeedDoc(doc: RichFeedDoc, fallback: string): string {
  if (doc.kind === 'mail') {
    if (doc.emptyMessage && doc.groups.length === 0) return doc.emptyMessage
    const counts = doc.groups.map((g) => `${g.title} ${g.items.length}`).join(' · ')
    const first = doc.groups[0]?.items[0]?.subject
    if (counts && first) return `${counts} — ${first}`
    return counts || fallback
  }
  if (doc.kind === 'health') {
    const parts = [`错误 ${doc.errorCount}`, `告警 ${doc.warnCount}`]
    if (doc.fiveXXCount !== null) parts.push(`5xx ${doc.fiveXXCount}`)
    const attentionCount = doc.activeServices.filter((s) => s.hasError || s.hasWarn).length
    if (attentionCount > 0) parts.push(`${attentionCount} 项需关注`)
    return parts.join(' · ')
  }
  if (doc.kind === 'editorial') {
    const head = `共 ${doc.stories.length} 条`
    const first = doc.stories[0]?.title
    return first ? `${head} · ${first}` : head
  }
  if (doc.kind === 'paper') {
    const selected = doc.selectedCount || `${doc.papers.length} 篇`
    const head = doc.candidateCount ? `精选 ${selected} / 候选 ${doc.candidateCount}` : `精选 ${selected}`
    const first = doc.papers[0]?.title
    return first ? `${head} · ${first}` : head
  }
  return fallback
}
