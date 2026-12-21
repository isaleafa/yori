import test from 'node:test'
import assert from 'node:assert/strict'
import { parseRichFeedDoc, summarizeRichFeedDoc } from '../src/feedRich.ts'

test('health snapshot keeps services that contain both error and warn counts and leaves missing 5xx as null', () => {
  const doc = parseRichFeedDoc({
    channel: 'ops',
    level: 'info',
    source: 'dev-health-snapshot',
    body_md: [
      '错误 3 条 · 告警 1 条',
      '',
      'API · 错误 3 条 · 告警 1 条',
      '最近错误 11:00',
      '数据库超时',
      '',
      'worker · 统计窗口内未读到日志记录',
    ].join('\n'),
  })
  assert.equal(doc.kind, 'health')
  assert.equal(doc.errorCount, 3)
  assert.equal(doc.warnCount, 1)
  assert.equal(doc.fiveXXCount, null)
  assert.equal(doc.activeServices.length, 1)
  assert.equal(doc.activeServices[0].name, 'API')
  assert.equal(doc.activeServices[0].hasError, true)
  assert.equal(doc.activeServices[0].hasWarn, true)
  assert.deepEqual(doc.activeServices[0].details, ['数据库超时'])
  assert.deepEqual(doc.quietServices, ['worker'])
})

test('alert/warn items with numbered links are never misclassified as editorial and never lose trailing text', () => {
  const warnDoc = parseRichFeedDoc({
    channel: 'ops',
    level: 'warn',
    source: 'agent-autoloop',
    body_md: '1. [生产库](https://example.org) 禁止写入\n\n2. [测试库](https://example.org/test) 允许写入',
  })
  assert.equal(warnDoc.kind, 'alert')
  const flatWarn = warnDoc.blocks.flatMap((b) => [...b.tokens, ...b.items.flat()]).map((t) => t.text).join('')
  assert.match(flatWarn, /禁止写入/)
  assert.match(flatWarn, /允许写入/)

  // Even inside brief channel, trailing text after link falls back to markdown instead of dropping it
  const briefTrailing = parseRichFeedDoc({
    channel: 'brief',
    level: 'info',
    source: 'daily-brief',
    body_md: '1. [生产库](https://example.org) 禁止写入\n\n2. [测试库](https://example.org/test) 允许写入',
  })
  assert.equal(briefTrailing.kind, 'markdown')
})

test('mail digest preserves short 1-line subjects and does not treat them as empty headings', () => {
  const doc = parseRichFeedDoc({
    channel: 'mail',
    level: 'info',
    source: 'mail-patrol',
    body_md: '收件时段 · 09-10\n\n需处理\n\n付款逾期',
  })
  assert.equal(doc.kind, 'mail')
  assert.equal(doc.windowText, '09-10')
  assert.equal(doc.groups.length, 1)
  assert.equal(doc.groups[0].title, '需处理')
  assert.equal(doc.groups[0].items.length, 1)
  assert.equal(doc.groups[0].items[0].subject, '付款逾期')
})

test('paper digest preserves preamble bullets and both experiment value & next-step experiment fields', () => {
  const doc = parseRichFeedDoc({
    channel: 'paper',
    level: 'info',
    source: 'tsfm-paper-watch',
    body_md: [
      '注意：已撤稿',
      '',
      '## 1. ABC',
      '- 实验价值：减少显存',
      '- 我建议下一步做的实验：复测',
    ].join('\n'),
  })
  assert.equal(doc.kind, 'paper')
  assert.deepEqual(doc.metaBullets, ['注意：已撤稿'])
  assert.equal(doc.papers.length, 1)
  assert.deepEqual(doc.papers[0].highlights, [
    { label: '实验价值', text: '减少显存' },
    { label: '建议实验', text: '复测' },
  ])
})

test('editorial digest parses real AIHOT & night-picks stories cleanly with takeaway and origin links', () => {
  const doc = parseRichFeedDoc({
    channel: 'brief',
    level: 'info',
    source: 'night-picks',
    body_md: [
      '收集窗口 · 12-19 00:00–09:00',
      '',
      '1. 提示词与验收 · [Show HN: Formal Verification](https://news.ycombinator.com/item?id=1)',
      '模型检查简介。可带走：现成验证工具。 · [原文](https://example.com/post)',
      '来源：Show HN',
      '',
      '2. 工具与配置 · [Local 30B](https://example.com/2)',
      '本地运行方案。',
      '来源：AI情报局',
    ].join('\n'),
  })
  assert.equal(doc.kind, 'editorial')
  assert.equal(doc.eyebrow, '收集窗口 · 12-19 00:00–09:00')
  assert.equal(doc.stories.length, 2)
  assert.equal(doc.stories[0].topic, '提示词与验收')
  assert.equal(doc.stories[0].takeaway, '现成验证工具。')
  assert.equal(doc.stories[0].originUrl, 'https://example.com/post')
  assert.equal(doc.stories[0].sourceName, 'Show HN')
})

test('editorial digest preserves raw URLs containing double underscores and strips emphasis only from labels', () => {
  const doc = parseRichFeedDoc({
    channel: 'brief',
    level: 'info',
    source: 'daily-brief',
    body_md: '1. **[A__Title](https://example.org/a__b)**\n\n2. B',
  })
  assert.equal(doc.kind, 'editorial')
  assert.equal(doc.stories[0].title, 'ATitle')
  assert.equal(doc.stories[0].titleUrl, 'https://example.org/a__b')
})

test('paper digest parses comma-formatted candidate counts, combined stats line, and preserves non-URL arXiv notes', () => {
  const doc = parseRichFeedDoc({
    channel: 'paper',
    level: 'info',
    source: 'tsfm-paper-watch',
    body_md: [
      '批次候选总数：1,234 篇 · 精选数量：5 篇',
      '- 抓取时间：北京时间 2026-12-19 07:30',
      '',
      '## 1. A',
      '- arXiv：已撤稿',
    ].join('\n'),
  })
  assert.equal(doc.kind, 'paper')
  assert.equal(doc.candidateCount, '1,234 篇')
  assert.equal(doc.selectedCount, '5 篇')
  assert.deepEqual(doc.metaBullets, ['抓取时间：北京时间 2026-12-19 07:30'])
  assert.equal(doc.papers[0].arxivUrl, undefined)
  assert.deepEqual(doc.papers[0].extraBullets, ['arXiv：已撤稿'])
})

test('mail digest preserves first entry when separated from 收件时段 by a single newline', () => {
  const doc = parseRichFeedDoc({
    channel: 'mail',
    level: 'info',
    source: 'mail-patrol',
    body_md: '收件时段 · 今天\n付款逾期\n\n其他\n\n例行通知',
  })
  assert.equal(doc.kind, 'mail')
  assert.equal(doc.windowText, '今天')
  assert.equal(doc.groups.length, 2)
  assert.equal(doc.groups[0].items[0].subject, '付款逾期')
  assert.equal(doc.groups[1].title, '其他')
  assert.equal(doc.groups[1].items[0].subject, '例行通知')
})

test('health snapshot preserves both recent error and recent warn timestamps and scopes tone to summary/timestamps', () => {
  const doc = parseRichFeedDoc({
    channel: 'ops',
    level: 'info',
    source: 'dev-health-snapshot',
    body_md: [
      '错误 1 条 · 告警 1 条',
      '',
      'API · 错误 1 条 · 告警 1 条',
      '最近错误 11:00',
      '最近告警 12:00',
      '',
      'Worker · 告警 1 条',
      '日志文本包含 错误 0 条 提示',
    ].join('\n'),
  })
  assert.equal(doc.kind, 'health')
  assert.equal(doc.activeServices.length, 2)
  assert.deepEqual(doc.activeServices[0].recentTimes, ['最近错误 11:00', '最近告警 12:00'])
  assert.equal(doc.activeServices[0].hasError, true)
  assert.equal(doc.activeServices[0].hasWarn, true)
  assert.equal(doc.activeServices[1].hasError, false)
  assert.equal(doc.activeServices[1].hasWarn, true)
})

test('mail digest recognizes 需要处理 / 值得一看 / 可略过 headings, extracts 要做 & 时间, and keeps summary footnote', () => {
  const doc = parseRichFeedDoc({
    channel: 'mail',
    level: 'info',
    source: 'mail-patrol',
    body_md: [
      '收件时段 · 12-18 17:00 至 12-19 09:00',
      '',
      '**需要处理**',
      '',
      '**Apple 账户信息已更新** · 网易邮箱',
      '更新了电话号码。',
      '**要做：**若未做过此更改请尽快改密',
      '**时间：**2026-12-18 22:17',
      '',
      '**值得一看**',
      '',
      '**Security alert** · Gmail',
      '新设备登录。',
      '',
      '**可略过**',
      '',
      '**Coursera 推广** · Gmail',
      '课程推荐。',
      '',
      '本期优先摘要了 16 封，另外 4 封未展开。',
    ].join('\n'),
  })
  assert.equal(doc.kind, 'mail')
  assert.deepEqual(
    doc.groups.map((g) => [g.title, g.tone, g.items.length]),
    [
      ['需要处理', 'danger', 1],
      ['值得一看', 'warn', 1],
      ['可略过', 'muted', 1],
    ],
  )
  assert.equal(doc.groups[0].items[0].action, '若未做过此更改请尽快改密')
  assert.equal(doc.groups[0].items[0].deadline, '2026-12-18 22:17')
  assert.deepEqual(doc.footnotes, ['本期优先摘要了 16 封，另外 4 封未展开。'])
})

test('editorial digest accepts 本轮采集受影响 trailing footnote and paper digest handles parenthetical counts', () => {
  const night = parseRichFeedDoc({
    channel: 'brief',
    level: 'info',
    source: 'night-picks',
    body_md: [
      '收集窗口 · 12-19 00:00–09:00（北京时间）',
      '',
      '1. 提示词与验收 · [Formal Verification](https://example.org/1)',
      '摘要 1。',
      '来源：Show HN',
      '',
      '2. 工具与配置 · [Local 30B](https://example.org/2)',
      '摘要 2。',
      '来源：AI情报局',
      '',
      '本轮采集受影响：AI观潮',
    ].join('\n'),
  })
  assert.equal(night.kind, 'editorial')
  assert.equal(night.stories.length, 2)
  assert.equal(night.attribution, '本轮采集受影响：AI观潮')

  const paper = parseRichFeedDoc({
    channel: 'paper',
    level: 'info',
    source: 'tsfm-paper-watch',
    body_md: [
      '- 批次候选总数：6 篇（`candidate_count` = 6，与 `papers` 实际条数一致）',
      '- 精选数量：4 篇（按相关度从高到低排列）',
      '',
      '## 1. MirageBench',
      '- arXiv：https://arxiv.org/abs/2612.29138v1',
    ].join('\n'),
  })
  assert.equal(paper.kind, 'paper')
  assert.equal(paper.candidateCount, '6 篇')
  assert.equal(paper.selectedCount, '4 篇')
  assert.equal(paper.metaBullets.length, 2)
})

test('summarizeRichFeedDoc produces concise structured list previews and mail parser preserves duplicate/empty fields', () => {
  const mail = parseRichFeedDoc({
    channel: 'mail',
    level: 'info',
    source: 'mail-patrol',
    body_md: [
      '收件时段 · 今天',
      '',
      '需要处理',
      '',
      '账号提醒 · Gmail',
      '正文',
      '要做：立即改密',
      '要做：二次核验',
      '时间：',
      '',
      '可略过',
      '',
      '推广邮件 · Gmail',
    ].join('\n'),
  })
  assert.equal(mail.kind, 'mail')
  assert.equal(mail.groups[0].items[0].action, '立即改密')
  assert.match(mail.groups[0].items[0].summary, /要做：二次核验/)
  assert.match(mail.groups[0].items[0].summary, /时间：/)
  assert.equal(summarizeRichFeedDoc(mail, 'fallback'), '需要处理 1 · 可略过 1 — 账号提醒')

  const health = parseRichFeedDoc({
    channel: 'ops',
    level: 'info',
    source: 'dev-health-snapshot',
    body_md: '错误 0 条 · 告警 4 条 · 容器访问日志 5xx 0 条\n\nAPI · 告警 4 条',
  })
  assert.equal(summarizeRichFeedDoc(health, 'fallback'), '错误 0 · 告警 4 · 5xx 0 · 1 项需关注')

  // Zero-anomaly service must not be counted as needing attention
  const zeroHealth = parseRichFeedDoc({
    channel: 'ops',
    level: 'info',
    source: 'dev-health-snapshot',
    body_md: '错误 0 条 · 告警 0 条\n\nAPI · 错误 0 条、告警 0 条\n\nDB · 统计窗口内未读到日志记录',
  })
  assert.equal(summarizeRichFeedDoc(zeroHealth, 'fallback'), '错误 0 · 告警 0')

  // Paper summary keeps explicit selectedCount even when candidateCount is absent
  const partialPaper = parseRichFeedDoc({
    channel: 'paper',
    level: 'info',
    source: 'tsfm-paper-watch',
    body_md: '精选数量：8 篇\n\n## 1. Sample\n- arXiv：https://arxiv.org/abs/1234.5678',
  })
  assert.equal(summarizeRichFeedDoc(partialPaper, 'fallback'), '精选 8 篇 · Sample')
})

test('mail digest parses full named email account addresses without truncation', () => {
  const body = [
    '收件时段：12-19 17:00 至 12-20 09:00',
    '',
    '**值得一看**',
    '',
    '**Reminder: Cloud account 100020003000 will be permanently closed** · 个人邮箱 (alice@example.com)',
    'AWS 提醒账户将在 30 天后永久关闭。',
    '',
    '**【账户安全】异地登录提醒** · 个人教育 (bob@university.edu)',
    '检测到通过 iOS 客户端异地登录成功。',
  ].join('\n')
  const doc = parseRichFeedDoc({ channel: 'mail', level: 'info', source: 'mail-patrol', body_md: body })
  assert.equal(doc.kind, 'mail')
  assert.equal(doc.groups.length, 1)
  assert.equal(doc.groups[0].items[0].mailbox, '个人邮箱 (alice@example.com)')
  assert.equal(doc.groups[0].items[0].subject, 'Reminder: Cloud account 100020003000 will be permanently closed')
  assert.equal(doc.groups[0].items[1].mailbox, '个人教育 (bob@university.edu)')
})
