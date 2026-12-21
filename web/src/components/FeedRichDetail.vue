<script setup lang="ts">
import { defineComponent, h, type PropType } from 'vue'
import type { FeedItem } from '../api'
import { parseInline, type InlineToken, type MarkdownBlock, type RichFeedDoc } from '../feedRich'

defineProps<{
  item: FeedItem
  doc: RichFeedDoc
  busyStar?: boolean
  busyTransfer?: boolean
  busyDelete?: boolean
}>()

defineEmits<{
  'toggle-star': [item: FeedItem]
  transfer: [item: FeedItem]
  copy: [item: FeedItem]
  delete: [item: FeedItem]
}>()

const inlineCache = new Map<string, InlineToken[]>()

function inlineTokens(value: string): InlineToken[] {
  const key = value || ''
  const cached = inlineCache.get(key)
  if (cached) return cached
  const tokens = parseInline(key)
  if (inlineCache.size > 500) {
    const oldest = inlineCache.keys().next().value
    if (oldest !== undefined) inlineCache.delete(oldest)
  }
  inlineCache.set(key, tokens)
  return tokens
}

function renderInlineToken(token: InlineToken): ReturnType<typeof h> | string {
  if (token.type === 'link') {
    const link = h(
      'a',
      { class: 'feed-md-link', href: token.href, target: '_blank', rel: 'noopener noreferrer' },
      token.text,
    )
    return token.bold ? h('strong', null, [link]) : link
  }
  if (token.type === 'code') {
    const code = h('code', { class: 'feed-md-code' }, token.text)
    return token.bold ? h('strong', null, [code]) : code
  }
  return token.bold ? h('strong', null, token.text) : token.text
}

const FeedInline = defineComponent({
  name: 'FeedInline',
  props: {
    tokens: { type: Array as PropType<InlineToken[]>, required: true },
  },
  setup(props) {
    return () => props.tokens.map((token) => renderInlineToken(token))
  },
})

const FeedMarkdownBlocks = defineComponent({
  name: 'FeedMarkdownBlocks',
  props: {
    blocks: { type: Array as PropType<MarkdownBlock[]>, required: true },
  },
  setup(props) {
    return () =>
      h(
        'div',
        { class: 'feed-markdown' },
        props.blocks.map((block, index) => {
          if (block.kind === 'h1') return h('h1', { key: index, class: 'feed-md-h1' }, block.tokens.map(renderInlineToken))
          if (block.kind === 'h2') return h('h2', { key: index, class: 'feed-md-h2' }, block.tokens.map(renderInlineToken))
          if (block.kind === 'h3') return h('h3', { key: index, class: 'feed-md-h3' }, block.tokens.map(renderInlineToken))
          if (block.kind === 'p') return h('p', { key: index, class: 'feed-md-p' }, block.tokens.map(renderInlineToken))
          if (block.kind === 'blockquote') {
            return h('blockquote', { key: index, class: 'feed-md-quote' }, block.tokens.map(renderInlineToken))
          }
          if (block.kind === 'hr') return h('hr', { key: index, class: 'feed-md-hr' })
          const tag = block.kind === 'ol' ? 'ol' : 'ul'
          return h(
            tag,
            { key: index, class: 'feed-md-list' },
            block.items.map((itemTokens, itemIndex) => h('li', { key: itemIndex }, itemTokens.map(renderInlineToken))),
          )
        }),
      )
  },
})
</script>

<template>
  <div class="feed-detail-body">
    <!-- 1. Health Snapshot Telemetry -->
    <div v-if="doc.kind === 'health'" class="feed-rich-stack">
      <div v-if="doc.windowText || doc.gatewaySummary" class="feed-meta-inline">
        <div v-if="doc.windowText">{{ doc.windowText }}</div>
        <div v-if="doc.gatewaySummary">{{ doc.gatewaySummary }}</div>
      </div>

      <div class="feed-kpi-grid">
        <div class="feed-kpi-tile" :class="doc.errorCount > 0 ? 'tone-danger' : 'tone-neutral'">
          <span class="feed-kpi-label">错误</span>
          <strong class="feed-kpi-val">{{ doc.errorCount }}<span>条</span></strong>
        </div>
        <div class="feed-kpi-tile" :class="doc.warnCount > 0 ? 'tone-warn' : 'tone-neutral'">
          <span class="feed-kpi-label">告警</span>
          <strong class="feed-kpi-val">{{ doc.warnCount }}<span>条</span></strong>
        </div>
        <div v-if="doc.fiveXXCount !== null" class="feed-kpi-tile" :class="doc.fiveXXCount > 0 ? 'tone-danger' : 'tone-neutral'">
          <span class="feed-kpi-label">5xx</span>
          <strong class="feed-kpi-val">{{ doc.fiveXXCount }}<span>条</span></strong>
        </div>
      </div>

      <div v-if="doc.activeServices.length > 0" class="feed-sub-group">
        <div class="feed-sub-head">
          <span>{{ doc.activeServices.some((s) => s.hasError || s.hasWarn) ? '需关注服务' : '服务明细' }}</span>
          <span>
            {{
              doc.activeServices.some((s) => s.hasError || s.hasWarn) &&
              doc.activeServices.some((s) => !s.hasError && !s.hasWarn)
                ? `${doc.activeServices.filter((s) => s.hasError || s.hasWarn).length} 项异常 / 共 ${doc.activeServices.length} 项`
                : `${doc.activeServices.length} 项`
            }}
          </span>
        </div>
        <div class="feed-inset-group">
          <div
            v-for="(svc, sIdx) in doc.activeServices"
            :key="sIdx"
            class="feed-inset-row feed-svc-row"
            :class="svc.hasError ? 'tone-danger' : (svc.hasWarn ? 'tone-warn' : 'tone-ok')"
          >
            <div class="feed-svc-head">
              <span class="feed-svc-name"><i class="feed-dot"></i>{{ svc.name }}</span>
              <span v-if="svc.statusSummary" class="feed-svc-stat">{{ svc.statusSummary }}</span>
            </div>
            <div v-for="(rt, rIdx) in svc.recentTimes" :key="rIdx" class="feed-svc-time">{{ rt }}</div>
            <code v-for="(d, dIdx) in svc.details" :key="dIdx" class="feed-svc-log">{{ d }}</code>
          </div>
        </div>
      </div>

      <div v-if="doc.quietServices.length > 0" class="feed-sub-group">
        <div class="feed-sub-head">
          <span>无日志 / 静默服务</span>
          <span>{{ doc.quietServices.length }} 项</span>
        </div>
        <div class="feed-inset-group">
          <div class="feed-inset-row feed-quiet-row">
            {{ doc.quietServices.join(' · ') }}
          </div>
        </div>
      </div>

      <div v-if="doc.footnotes.length > 0" class="feed-note-card">
        <div class="feed-note-title">统计口径</div>
        <p v-for="(note, nIdx) in doc.footnotes" :key="nIdx" class="feed-note-body">{{ note }}</p>
      </div>
    </div>

    <!-- 2. Editorial Digest -->
    <div v-else-if="doc.kind === 'editorial'" class="feed-rich-stack">
      <div v-if="doc.eyebrow" class="feed-meta-inline">
        {{ doc.eyebrow }} · 共 {{ doc.stories.length }} 条
      </div>
      <div class="feed-inset-group">
        <article v-for="story in doc.stories" :key="story.index" class="feed-inset-row feed-story-row">
          <div class="feed-story-top">
            <span class="feed-index-num">{{ story.index }}</span>
            <span v-if="story.topic" class="feed-topic-text">· {{ story.topic }}</span>
            <span v-if="story.sourceName" class="feed-story-src">{{ story.sourceName }}</span>
          </div>
          <a
            v-if="story.titleUrl"
            class="feed-story-title-link"
            :href="story.titleUrl"
            target="_blank"
            rel="noopener noreferrer"
          >
            <span>{{ story.title }}</span>
            <span class="feed-arrow" aria-hidden="true">↗</span>
          </a>
          <h4 v-else class="feed-story-title">{{ story.title }}</h4>
          <p v-if="story.summary" class="feed-story-body">
            <FeedInline :tokens="inlineTokens(story.summary)" />
          </p>
          <div v-if="story.takeaway" class="feed-quote-bar">
            <strong>可带走：</strong>{{ story.takeaway }}
          </div>
          <div v-if="story.originUrl" class="feed-story-foot">
            <a
              class="feed-origin-link"
              :href="story.originUrl"
              target="_blank"
              rel="noopener noreferrer"
            >
              {{ story.originLabel || '原文' }} ↗
            </a>
          </div>
        </article>
      </div>
      <div
        v-if="doc.attribution"
        :class="
          /受影响|失败|未展开/.test(doc.attribution)
            ? 'feed-notice-banner'
            : 'feed-source-line'
        "
      >
        <p class="feed-note-body"><FeedInline :tokens="inlineTokens(doc.attribution)" /></p>
      </div>
    </div>

    <!-- 3. Academic Paper Digest -->
    <div v-else-if="doc.kind === 'paper'" class="feed-rich-stack">
      <div v-if="doc.candidateCount || doc.selectedCount" class="feed-meta-inline">
        <template v-if="doc.candidateCount">候选 {{ doc.candidateCount }} · </template>
        精选 {{ doc.selectedCount || `${doc.papers.length} 篇` }}
      </div>
      <div v-if="doc.conclusion || doc.metaBullets.length > 0" class="feed-paper-intro">
        <p v-if="doc.conclusion" class="feed-story-body">{{ doc.conclusion }}</p>
        <ul v-if="doc.metaBullets.length > 0" class="feed-md-list">
          <li v-for="(line, mIdx) in doc.metaBullets" :key="mIdx">{{ line }}</li>
        </ul>
      </div>

      <details v-if="doc.backgroundSections.length > 0" class="feed-paper-bg">
        <summary>筛选口径与项目相关性说明（{{ doc.backgroundSections.length }} 节）</summary>
        <div v-for="(sec, sIdx) in doc.backgroundSections" :key="sIdx" class="feed-paper-bg-sec">
          <h5>{{ sec.heading }}</h5>
          <FeedMarkdownBlocks :blocks="sec.blocks" />
        </div>
      </details>

      <div class="feed-inset-group">
        <article v-for="paper in doc.papers" :key="paper.index" class="feed-inset-row feed-paper-row">
          <div class="feed-story-top">
            <span class="feed-index-num paper">{{ paper.index }}</span>
            <span v-if="paper.published" class="feed-paper-date">· {{ paper.published }}</span>
            <a
              v-if="paper.arxivUrl"
              class="feed-origin-link paper"
              :href="paper.arxivUrl"
              target="_blank"
              rel="noopener noreferrer"
            >
              arXiv ↗
            </a>
          </div>
          <h4 class="feed-story-title">{{ paper.title }}</h4>
          <p v-if="paper.authors" class="feed-paper-authors">{{ paper.authors }}</p>
          <div v-for="(hl, hIdx) in paper.highlights" :key="hIdx" class="feed-quote-bar paper">
            <span class="feed-paper-value-label">{{ hl.label }}</span>
            <p><FeedInline :tokens="inlineTokens(hl.text)" /></p>
          </div>
          <ul v-if="paper.extraBullets.length > 0" class="feed-md-list">
            <li v-for="(line, lIdx) in paper.extraBullets" :key="lIdx">
              <FeedInline :tokens="inlineTokens(line)" />
            </li>
          </ul>
        </article>
      </div>
    </div>

    <!-- 4. Mail Digest -->
    <div v-else-if="doc.kind === 'mail'" class="feed-rich-stack">
      <div v-if="doc.windowText" class="feed-meta-inline">收件时段 · {{ doc.windowText }}</div>
      <div v-if="doc.emptyMessage" class="feed-meta-inline">{{ doc.emptyMessage }}</div>
      <template v-for="(grp, gIdx) in doc.groups" :key="gIdx">
        <details v-if="grp.tone === 'muted' && doc.groups.length > 1" class="feed-mail-collapsed">
          <summary>{{ grp.title }} · {{ grp.items.length }} 封</summary>
          <div class="feed-inset-group">
            <div v-for="(entry, eIdx) in grp.items" :key="eIdx" class="feed-inset-row feed-mail-row">
              <div class="feed-mail-head">
                <strong>{{ entry.subject }}</strong>
                <span v-if="entry.mailbox" class="feed-mailbox-text">{{ entry.mailbox }}</span>
              </div>
              <p v-if="entry.summary" class="feed-story-body">
                <FeedInline :tokens="inlineTokens(entry.summary)" />
              </p>
              <div v-if="entry.action" class="feed-quote-bar">
                <strong>要做：</strong><FeedInline :tokens="inlineTokens(entry.action)" />
              </div>
              <div v-if="entry.deadline" class="feed-mail-deadline">时间 · {{ entry.deadline }}</div>
            </div>
          </div>
        </details>

        <div v-else class="feed-sub-group">
          <div class="feed-sub-head" :class="`tone-${grp.tone}`">
            <span><i class="feed-dot"></i>{{ grp.title }}</span>
            <span>{{ grp.items.length }} 封</span>
          </div>
          <div class="feed-inset-group" :class="`tone-${grp.tone}`">
            <div v-for="(entry, eIdx) in grp.items" :key="eIdx" class="feed-inset-row feed-mail-row">
              <div class="feed-mail-head">
                <strong>{{ entry.subject }}</strong>
                <span v-if="entry.mailbox" class="feed-mailbox-text">{{ entry.mailbox }}</span>
              </div>
              <p v-if="entry.summary" class="feed-story-body">
                <FeedInline :tokens="inlineTokens(entry.summary)" />
              </p>
              <div v-if="entry.action" class="feed-quote-bar" :class="`tone-${grp.tone}`">
                <strong>要做：</strong><FeedInline :tokens="inlineTokens(entry.action)" />
              </div>
              <div v-if="entry.deadline" class="feed-mail-deadline">时间 · {{ entry.deadline }}</div>
            </div>
          </div>
        </div>
      </template>
      <div v-if="doc.footnotes.length > 0" class="feed-notice-banner">
        <p v-for="(note, nIdx) in doc.footnotes" :key="nIdx" class="feed-note-body">{{ note }}</p>
      </div>
    </div>

    <!-- 5. Alert / Warn Notice -->
    <div v-else-if="doc.kind === 'alert'" class="feed-alert-box" :class="`tone-${item.level}`">
      <div class="feed-alert-head">
        {{ doc.sourceRule ? `来源规则：${doc.sourceRule}` : (item.level === 'warn' ? '提醒详情' : '异常详情') }}
      </div>
      <FeedMarkdownBlocks :blocks="doc.blocks" />
    </div>

    <!-- 6. Generic Markdown Fallback -->
    <FeedMarkdownBlocks v-else-if="doc.blocks.length > 0" :blocks="doc.blocks" />
    <p v-else class="feed-md-empty">（无正文）</p>

    <footer class="feed-actions">
      <button
        type="button"
        class="feed-action-btn"
        :class="{ active: item.starred }"
        :disabled="busyStar"
        :aria-pressed="item.starred"
        @click.stop="$emit('toggle-star', item)"
      >
        {{ item.starred ? '★ 已星标' : '☆ 星标收藏' }}
      </button>
      <button
        type="button"
        class="feed-action-btn"
        :disabled="busyTransfer"
        @click.stop="$emit('transfer', item)"
      >
        {{ busyTransfer ? '转存中…' : '转存到「发给自己」' }}
      </button>
      <button type="button" class="feed-action-btn" @click.stop="$emit('copy', item)">
        复制原文
      </button>
      <button
        type="button"
        class="feed-action-btn danger"
        :disabled="busyDelete"
        @click.stop="$emit('delete', item)"
      >
        {{ busyDelete ? '删除中…' : '删除' }}
      </button>
    </footer>
  </div>
</template>
