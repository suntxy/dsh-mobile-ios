/**
 * In-memory mock host used by `mock/server.js` (standalone gateway demo / iOS offline dev)
 * and by the node:test contract tests. Implements the same bridge interface as
 * `src/bridge/host.js` without touching any real dsh service.
 */
import { cp, mkdir, writeFile, readFile, readdir, stat, rm } from 'node:fs/promises'
import { existsSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { randomId, sleep, truncateText } from '../src/util.js'
import { normalizeSession, parseToolArguments, commandOfToolCall, deriveTitle, isSystemInjectedUserMessage } from '../src/bridge/normalize.js'
import { GatewayError } from '../src/errors.js'

const BIG_OUTPUT_LINES = 1800

export class MockBridge {
  constructor(options = {}) {
    this.hostName = options.hostName ?? 'mock-mac'
    this.hostId = options.hostId ?? 'mock-host-0001'
    this.dshVersion = options.dshVersion ?? '0.3.0-rc.3-mock'
    this.stepDelayMs = options.stepDelayMs ?? 15
    this.firstChunkDelayMs = options.firstChunkDelayMs ?? 5
    this.modeSupported = options.modeSupported !== false
    this.failNextMode = false
    this.failNextSetting = false
    this.workspaceRoot = options.workspaceRoot ?? ''
    this.sessions = new Map()
    this.workspaceList = []
    // Mock of dsh-workspace-changes: summaries/diffs keyed by session:seq (and :index).
    this.workspaceChangeSummaries = new Map()
    this.workspaceChangeDiffs = new Map()
    this.callbacks = {}
    this.broker = null
    this.runs = new Map() // sessionId -> AbortController-ish {cancelled}
    // `reasoning` / `badge` mirror the real host catalog shape (objects, not primitives) so the
    // iOS decoder regression is exercised end-to-end.
    this.providers = options.providers ?? [
      {
        id: 'deepseek', name: 'DeepSeek', models: [
          { id: 'deepseek-chat', name: 'DeepSeek Chat', badge: { text: '1214', tone: 'info' } },
          {
            id: 'deepseek-reasoner', name: 'DeepSeek Reasoner',
            reasoning: {
              efforts: [
                { id: 'low', name: 'Low', description: 'Prefer for routine or latency-sensitive tasks.' },
                { id: 'high', name: 'High', description: 'The default balance for most tasks.' },
              ],
              defaultEffort: 'high',
            },
          },
        ],
      },
      { id: 'openai', name: 'OpenAI', models: [{ id: 'gpt-5', name: 'GPT-5' }] },
    ]
    this.defaultModel = options.defaultModel ?? { provider: 'deepseek', model: 'deepseek-chat' }
    this.defaultPermissionPreset = options.defaultPermissionPreset ?? 'workspace-write'
    this._seeded = false
  }

  async init() {
    if (this._seeded) return this
    this._seeded = true
    if (!this.workspaceRoot) {
      const { tmpdir } = await import('node:os')
      this.workspaceRoot = join(tmpdir(), `dsh-mobile-mock-${process.pid}-${Date.now().toString(36)}`)
    }
    await mkdir(join(this.workspaceRoot, 'src'), { recursive: true })
    await writeFile(join(this.workspaceRoot, 'README.md'), '# dsh mobile mock workspace\n\n这是 `dsh-mobile-mock` 的示例工作区。\n\n- 在主页输入一句话即可开始\n- 输入含「报告」会生成 report.md\n', 'utf8').catch(() => {})
    await writeFile(join(this.workspaceRoot, 'src', 'app.js'), "export function hello(name) {\n  return `hello ${name}`\n}\n", 'utf8').catch(() => {})
    // Rich media/code samples for the file viewer (video, audio, large image, highlighted code).
    const fixtures = join(dirname(fileURLToPath(import.meta.url)), 'fixtures', 'samples')
    await cp(fixtures, join(this.workspaceRoot, 'samples'), { recursive: true }).catch(() => {})
    // Mirror dsh's Workspace ledger: membership is `sessionIds`, not a per-session guess.
    this.workspaceList = [{ workspaceId: 'ws_mock', path: this.workspaceRoot, title: basename(this.workspaceRoot) || 'mock', updatedAt: Date.now(), sessionIds: [] }]
    const now = Date.now()
    const iso = (ms) => new Date(ms).toISOString()
    this.scheduleItems = [
      {
        id: 'sch_daily_digest', kind: 'daily', title: '每日进度摘要',
        prompt: '汇总今天的工作进展、待办事项和风险点，输出一份简短摘要。',
        scheduledAt: iso(now + 45 * 60 * 1000),
        time: '09:00:00', timeZone: 'Asia/Shanghai',
        target: { kind: 'new' }, involvedSessionIds: [],
        status: 'active', createdAt: iso(now - 2 * 86400e3), updatedAt: iso(now - 86400e3),
      },
      {
        id: 'sch_health_check', kind: 'cron', title: '工作区健康检查',
        prompt: '检查工作区 git 状态、未提交变更和失败的构建任务。',
        scheduledAt: iso(now + 6 * 3600e3),
        expression: '0 */6 * * *', timeZone: 'Asia/Shanghai',
        target: { kind: 'new_once', sessionId: 's_mock_scheduled' }, involvedSessionIds: [],
        status: 'paused', createdAt: iso(now - 5 * 86400e3), updatedAt: iso(now - 2 * 86400e3),
      },
      {
        id: 'sch_weekly_review', kind: 'weekly', title: '每周代码审查',
        prompt: '回顾本周所有代码改动，列出高风险问题和改进建议。',
        scheduledAt: iso(now + 3 * 86400e3),
        time: '18:00:00', timeZone: 'Asia/Shanghai', weekdays: [5],
        target: { kind: 'new' }, involvedSessionIds: [],
        status: 'ended', createdAt: iso(now - 14 * 86400e3), updatedAt: iso(now - 3 * 86400e3),
      },
    ]
    this._scheduleHistory = {
      sch_daily_digest: [
        { scheduledAt: iso(now - 86400e3), deliveredAt: iso(now - 86400e3 + 4200), messageId: 'msg_daily_2', targetSessionId: null, prompt: '汇总今天的工作进展、待办事项和风险点，输出一份简短摘要。' },
        { scheduledAt: iso(now - 2 * 86400e3), deliveredAt: iso(now - 2 * 86400e3 + 5100), messageId: 'msg_daily_1', targetSessionId: null, prompt: '汇总今天的工作进展、待办事项和风险点，输出一份简短摘要。' },
      ],
      sch_health_check: [
        { scheduledAt: iso(now - 6 * 3600e3), deliveredAt: iso(now - 6 * 3600e3 + 2300), messageId: 'msg_health_1', targetSessionId: null, prompt: '检查工作区 git 状态、未提交变更和失败的构建任务。' },
      ],
      sch_weekly_review: [
        { scheduledAt: iso(now - 6 * 86400e3), deliveredAt: iso(now - 6 * 86400e3 + 6800), messageId: 'msg_weekly_1', targetSessionId: null, prompt: '回顾本周所有代码改动，列出高风险问题和改进建议。' },
      ],
    }
    this._historySessionId = null
    this._pluginBundles = [
      {
        name: 'dsh-mobile-gateway', version: '0.4.14', enabled: true, installed: true, official: false, optional: false, removable: true, availability: 'profile', listedByDefault: true,
        meta: {
          title: { en: 'dsh mobile gateway', 'zh-cn': 'dsh mobile gateway' },
          description: { en: 'Brings desktop dsh sessions and schedules to your phone.', 'zh-cn': '把桌面端 dsh 会话与定时任务安全地带到手机。' },
        },
        rows: [{ rowId: 'mobile-gateway', moduleName: 'dsh-mobile-gateway', entryId: 'mobile-gateway' }],
        overrides: [],
      },
      {
        name: '@local/baidu-search', version: '1.2.0', enabled: true, installed: true, official: false, optional: false, removable: true, availability: 'profile', listedByDefault: true,
        meta: {
          title: { en: 'Baidu Search', 'zh-cn': '百度搜索' },
          description: { en: 'Web search tool for Chinese-language results.', 'zh-cn': '为模型提供中文网页搜索能力。' },
        },
        rows: [{ rowId: 'baidu-search', moduleName: '@local/baidu-search' }],
        overrides: [],
      },
      {
        name: 'mock-plugin-notes', version: '0.1.0', enabled: false, installed: true, official: false, optional: false, removable: true, availability: 'profile', listedByDefault: true,
        meta: {
          title: { en: 'Example Notes', 'zh-cn': '示例笔记插件' },
          description: { en: 'A sample plugin used to demonstrate switching a bundle on and off.', 'zh-cn': '用于演示插件启用/停用的示例插件。' },
        },
        rows: [{ rowId: 'notes', moduleName: 'mock-plugin-notes' }],
        overrides: [],
      },
      {
        name: '@deepseek-ai/dsh-experimental-ralph-bundle', version: '0.3.0-rc.3', enabled: false, installed: false, official: true, optional: true, removable: false, availability: 'installation', listedByDefault: true,
        installTarget: { spec: '@deepseek-ai/dsh-experimental-ralph-bundle@0.3.0-rc.3', version: '0.3.0-rc.3' },
        meta: {
          title: { en: 'Ralph loop (experimental)', 'zh-cn': 'Ralph 循环（实验）' },
          description: { en: 'Keep working through a task in repeated rounds.', 'zh-cn': '按轮次持续推进同一项任务。' },
        },
        rows: [{ rowId: 'ralph', moduleName: '@deepseek-ai/dsh-experimental-ralph-bundle' }],
        overrides: [],
      },
    ]
    return this
  }

  attachBroker(broker) { this.broker = broker }
  setCallbacks(cb) { this.callbacks = cb || {} }

  info() {
    return { hostName: this.hostName, hostId: this.hostId, dshVersion: this.dshVersion, platform: process.platform, mock: true }
  }

  // ---------------- sessions ----------------

  _view(session) {
    const normalized = normalizeSession(session)
    return normalized
  }

  async listSessions() {
    const out = []
    for (const s of this.sessions.values()) {
      // Archived rows are included here; the gateway filters them for normal lists and
      // keeps them for `?archived=1`.
      out.push(this._view(s))
    }
    return out.sort((a, b) => b.updatedAt - a.updatedAt)
  }

  async getSession(sessionId) {
    const s = this.sessions.get(sessionId)
    return s ? this._view(s) : null
  }

  async searchSessions(query) {
    const q = String(query ?? '').trim().toLowerCase()
    if (!q) return { items: [], hasMore: false }
    const items = []
    for (const s of this.sessions.values()) {
      if (s.archived) continue
      let snippet = ''
      if (s.title.toLowerCase().includes(q)) snippet = s.title
      else {
        for (const ev of s.events) {
          if (ev.type === 'user/message' && isSystemInjectedUserMessage(ev)) continue
          const text = ev.type === 'user/message' ? JSON.stringify(ev.data?.content ?? '') : ev.type === 'assistant/message' ? JSON.stringify(ev.data?.message?.content ?? '') : ''
          if (text.toLowerCase().includes(q)) { snippet = truncateText(text, 200); break }
        }
      }
      if (snippet) items.push({ sessionId: s.sessionId, snippet })
    }
    return { items: items.slice(0, 20), hasMore: items.length > 20 }
  }

  async createSession({ workspaceId, cwd, title } = {}) {
    // A cwd-only creation is an independent session in dsh (no workspace ledger entry);
    // with a workspaceId the new session is prepended to that workspace's sessionIds.
    let ws = this.workspaceList.find(w => w.workspaceId === workspaceId)
    if (!ws && !cwd) ws = this.workspaceList[0]
    if (!ws && workspaceId) ws = this.workspaceList[0]
    if (!ws && !cwd) throw new GatewayError(400, 'BAD_REQUEST', '没有可用工作区')
    const id = randomId('s_', 6)
    const now = Date.now()
    const defaultPreset = this.defaultPermissionPreset ?? 'workspace-write'
    const session = {
      sessionId: id,
      title: title || '新会话',
      createdAt: now,
      updatedAt: now,
      running: false,
      blank: true,
      cwd: cwd || ws?.path,
      workspaceId: ws?.workspaceId,
      permissionPreset: defaultPreset,
      hostApprovalPolicy: defaultPreset === 'danger-full-access' ? 'auto' : 'ask',
      model: { ...this.defaultModel },
      events: [],
      seq: 0,
      archived: false,
      pinned: false,
      titleLocked: Boolean(title),
    }
    this.sessions.set(id, session)
    if (ws) {
      if (!Array.isArray(ws.sessionIds)) ws.sessionIds = []
      ws.sessionIds.unshift(id)
    }
    this._emitSessionsChanged()
    this._emitSessionChange(session)
    return { sessionId: id, session: this._view(session) }
  }

  /**
   * Verification-only fixture: a finished multi-turn conversation with one tool-heavy
   * latest turn. Used by the mock admin seed hook and the history pagination tests.
   */
  async seedTurnsHistory({ turns = 12, noise = 0, title } = {}) {
    const count = Math.max(1, Math.min(Math.trunc(Number(turns)) || 12, 20))
    const noisy = Math.max(0, Math.min(Math.trunc(Number(noise)) || 0, 300))
    const resolvedTitle = typeof title === 'string' && title.trim() ? title.trim() : `历史分页 · ${count} 轮`
    const created = await this.createSession({ title: resolvedTitle })
    const sid = created.sessionId
    // Seeded delivery history points at this fixture session so Results can open it.
    this._historySessionId = sid
    const session = this._require(sid)
    const events = []
    let seq = 0
    const base = Date.now() - count * 2000
    const add = (type, data) => {
      events.push({ seq: seq++, type, time: base + seq * 5, data })
      return seq - 1
    }
    for (let i = 1; i <= count; i++) {
      const isLatest = i === count
      add('turn/start', { turn: i })
      add('user/message', {
        role: 'user',
        content: [{ type: 'text', text: `第 ${i} 轮问题：请说明第 ${i} 步的安排。` }],
        source: { kind: 'time-context' },
      })
      add('user/message', {
        role: 'user',
        content: [{ type: 'text', text: `第 ${i} 轮问题：请说明第 ${i} 步的安排。` }],
        source: { kind: 'user' },
      })
      add('step/start', { turn: i, step: 1 })
      const callId = `seed_call_${i}`
      add('assistant/message', {
        turn: i,
        step: 1,
        message: {
          role: 'assistant',
          content: [
            { type: 'text', text: `第 ${i} 轮先检查一下当前材料。` },
            { type: 'tool-call', id: callId, name: 'bash', arguments: JSON.stringify({ command: `echo round-${i}` }) },
          ],
        },
      })
      add('tool/call', { turn: i, step: 1, callId, name: 'bash', arguments: JSON.stringify({ command: `echo round-${i}` }) })
      if (isLatest) {
        for (let n = 1; n <= noisy; n++) {
          const nc = `${callId}_n${n}`
          add('tool/call', { turn: i, step: 1, callId: nc, name: 'bash', arguments: JSON.stringify({ command: `echo detail-${n}` }) })
          add('tool/result', {
            turn: i,
            step: 1,
            message: { role: 'tool', toolCallId: nc, content: [{ type: 'text', text: `detail ${n} ok` }] },
            meta: { exitCode: 0, durationMs: 12 },
          })
        }
      }
      add('tool/result', {
        turn: i,
        step: 1,
        message: { role: 'tool', toolCallId: callId, content: [{ type: 'text', text: `round-${i}` }] },
        meta: { exitCode: 0, durationMs: 20 },
      })
      add('step/end', { turn: i, step: 1, reason: { kind: 'completed' } })
      add('assistant/message', {
        turn: i,
        step: 1,
        message: {
          role: 'assistant',
          content: [{ type: 'text', text: `## 第 ${i} 轮回答\n\n这是第 ${i} 轮模型答复正文，用于检查左侧排版。\n\n| 项目 | 状态 |\n| --- | --- |\n| 第 ${i} 轮 | ✅ 完成 |\n\n- 第 ${i} 轮要点一\n- 第 ${i} 轮要点二\n\n- [x] 已渲染 Markdown\n\n\`\`\`swift\nlet round = ${i}\n\`\`\`` }],
        },
      })
      add('turn/end', { turn: i, reason: { kind: 'completed' } })
    }
    session.events = events
    session.seq = events.length
    session.turnCount = count
    session.blank = false
    session.running = false
    session.updatedAt = Date.now() + 1000
    this._emitSessionsChanged()
    this._emitSessionChange(session)
    return { ok: true, sessionId: sid, title: resolvedTitle, turns: count, noise: noisy, events: events.length }
  }

  async renameSession(sessionId, title) {
    const s = this._require(sessionId)
    const clean = String(title ?? '').trim().slice(0, 80)
    if (!clean) throw new GatewayError(400, 'BAD_REQUEST', '标题不能为空')
    s.title = clean
    s.titleLocked = true
    s.updatedAt = Date.now()
    this._append(s, 'session/title', { title: clean })
    this._emitSessionChange(s)
    this._emitSessionsChanged()
    return this._view(s)
  }

  async archiveSession(sessionId, archived = true) {
    const s = this._require(sessionId)
    s.archived = Boolean(archived)
    if (s.archived) s.pinned = false
    s.updatedAt = Date.now()
    this._emitSessionsChanged()
    return { archived: s.archived }
  }

  async pinSession(sessionId, pinned = true) {
    const s = this._require(sessionId)
    if (pinned && s.archived) throw new GatewayError(409, 'SESSION_ARCHIVED', '已归档的会话不能置顶')
    s.pinned = Boolean(pinned)
    this._emitSessionsChanged()
    this._emitSessionChange(s)
    return { pinned: s.pinned }
  }

  _require(sessionId) {
    const s = this.sessions.get(sessionId)
    if (!s) throw new GatewayError(404, 'SESSION_NOT_FOUND', `会话不存在: ${sessionId}`)
    return s
  }

  // ---------------- input / runs ----------------

  async input(sessionId, { text, mode = 'queue', requestId } = {}) {
    const s = this._require(sessionId)
    const content = String(text ?? '').trim()
    if (!content) throw new GatewayError(400, 'BAD_REQUEST', '指令内容不能为空')
    if (s.running) {
      // Live steering: mark the active run and let it continue to completion.
      const active = this.runs.get(sessionId)
      if (active) active.steered = true
    }
    // The real host persists user input as `source.kind === 'user'` (rpc input keeps its rpcId).
    this._append(s, 'user/message', { role: 'user', content: [{ type: 'text', text: content }], source: { kind: 'user', rpcId: requestId, mode } })
    s.blank = false
    s.updatedAt = Date.now()
    if (!s.titleLocked && (s.title === '新会话' || !s.title)) {
      s.title = truncateText(content.split('\n')[0].trim(), 28) || '新会话'
    }
    if (!s.running) {
      void this._runTurn(s, content)
    } else {
      this._emitSessionsChanged()
    }
    return { accepted: true }
  }

  async cancel(sessionId) {
    const s = this._require(sessionId)
    const run = this.runs.get(sessionId)
    if (run) run.cancelled = true
    return { accepted: true }
  }

  async selectModel(sessionId, selection = {}) {
    const s = this._require(sessionId)
    const provider = String(selection.provider ?? '')
    const model = String(selection.model ?? '')
    const providerEntry = this.providers.find(p => p.id === provider)
    if (!providerEntry || !providerEntry.models.some(m => m.id === model)) {
      throw new GatewayError(400, 'MODEL_UNAVAILABLE', `模型不可用: ${provider}/${model}`)
    }
    const prev = s.model
    s.model = { provider, model, ...(selection.reasoningEffort ? { reasoningEffort: selection.reasoningEffort } : {}) }
    s.updatedAt = Date.now()
    if (!prev || prev.provider !== provider || prev.model !== model) {
      // Mirror the real host: model switches are recorded as `model-selection` user/message context.
      this._append(s, 'user/message', {
        role: 'user',
        content: [{ type: 'text', text: `[model changed: assistant turns above this point were generated by ${prev?.provider}/${prev?.model}; subsequent turns use ${provider}/${model}]` }],
        source: { kind: 'model-selection' },
      })
    }
    this._emitSessionChange(s)
    return { selected: s.model }
  }

  async models() {
    return { groups: this.providers, default: this.defaultModel }
  }

  async workspaces() {
    return this.workspaceList.map(w => ({ ...w, sessionIds: [...(w.sessionIds ?? [])] }))
  }

  async workspaceChangeSummary(sessionId, seq) {
    return this.workspaceChangeSummaries.get(`${sessionId}:${seq}`) ?? null
  }

  async workspaceChangeDiff(sessionId, seq, index) {
    return this.workspaceChangeDiffs.get(`${sessionId}:${seq}:${index}`) ?? null
  }

  async commands() {
    return [
      { name: 'compact', description: '压缩当前会话上下文', argHint: '', source: 'builtin' },
      { name: 'clear', description: '清空会话记录', argHint: '', source: 'builtin' },
      { name: 'review', description: '审查当前工作区改动', argHint: '[路径]', source: 'builtin' },
      { name: 'model', description: '切换模型', argHint: '<provider>/<model>', source: 'builtin' },
    ]
  }

  async skills() {
    return [
      { name: 'frontend-design', description: '高保真前端界面设计与实现' },
      { name: 'code-review', description: '代码审查与风险清单' },
    ]
  }

  async jobs(sessionId) {
    const s = this._require(sessionId)
    return s.jobs ?? []
  }

  async cancelJob(sessionId, jobId) {
    const s = this._require(sessionId)
    const job = (s.jobs ?? []).find(j => j.jobId === jobId)
    if (!job) throw new GatewayError(404, 'JOB_NOT_FOUND', '后台任务不存在')
    if (job.status === 'running') {
      job.status = 'cancelled'
      job.endedAt = Date.now()
      return { outcome: 'requested' }
    }
    return { outcome: 'already-finished' }
  }

  async terminals(sessionId) {
    this._require(sessionId)
    return []
  }

  async terminalOutput(sessionId, terminalId) {
    this._require(sessionId)
    throw new GatewayError(404, 'TERMINAL_NOT_FOUND', `终端不存在: ${terminalId}`)
  }

  async overview() {
    return {
      gatewayVersion: null,
      dshVersion: this.dshVersion,
      hostName: this.hostName,
      pluginsCount: 12,
      connectors: [{ id: 'feishu', name: '飞书', status: 'connected' }, { id: 'tencent-docs', name: '腾讯文档', status: 'connected' }],
      model: this.defaultModel,
    }
  }

  // ---------------- schedules ----------------

  _requireSchedule(id) {
    const s = (this.scheduleItems ?? []).find(x => x.id === id)
    if (!s) throw new GatewayError(404, 'SCHEDULE_NOT_FOUND', `定时任务不存在: ${id}`)
    return s
  }

  _scheduleView(s) {
    return { ...s, target: s.target ? { ...s.target } : undefined }
  }

  async schedules() {
    const items = (this.scheduleItems ?? []).map(s => this._scheduleView(s))
    return { items, shown: items.length, total: items.length, available: true }
  }

  async runSchedule(id) {
    const s = this._requireSchedule(id)
    if (s.status === 'ended') throw new GatewayError(409, 'SCHEDULE_CONFLICT', '已结束的定时任务不能立即运行')
    const now = new Date()
    const targetSessionId = await this._historySession()
    const messageId = randomId('msg_', 5)
    s.lastDelivery = { scheduledAt: now.toISOString(), deliveredAt: now.toISOString(), targetSessionId, messageId }
    s.updatedAt = now.toISOString()
    if (!Array.isArray(this._scheduleHistory[s.id])) this._scheduleHistory[s.id] = []
    this._scheduleHistory[s.id].unshift({
      scheduledAt: now.toISOString(), deliveredAt: now.toISOString(), messageId,
      targetSessionId, prompt: s.prompt,
    })
    this._emitSessionsChanged()
    this.callbacks?.onSchedulesChanged?.()
    return { ok: true, schedule: this._scheduleView(s) }
  }

  async _historySession() {
    const current = this._historySessionId ? this.sessions.get(this._historySessionId) : null
    if (current && !current.archived) return this._historySessionId
    for (const s of this.sessions.values()) {
      if (!s.archived) { this._historySessionId = s.sessionId; return s.sessionId }
    }
    const created = await this.createSession({ title: '定时任务运行结果' })
    this._historySessionId = created.sessionId
    return created.sessionId
  }

  async scheduleHistory(id, { limit = 50, before } = {}) {
    const s = this._requireSchedule(id)
    const sessionId = await this._historySession()
    let list = [...(this._scheduleHistory[s.id] ?? [])]
    if (before) {
      const idx = list.findIndex(r => r.messageId === before)
      list = idx >= 0 ? list.slice(idx + 1) : []
    }
    const max = Math.max(1, Math.min(100, Number(limit) || 50))
    const page = list.slice(0, max)
    const nextBefore = list.length > max ? page[page.length - 1]?.messageId : undefined
    return {
      id: s.id,
      records: page.map(r => ({ ...r, targetSessionId: r.targetSessionId ?? sessionId })),
      earlierRecordsUnavailable: false,
      earlierRecordsPruned: false,
      retention: { days: 30, records: 200 },
      ...(nextBefore ? { nextBefore } : {}),
    }
  }

  async setScheduleActive(id, active) {
    const s = this._requireSchedule(id)
    if (s.status === 'ended') throw new GatewayError(409, 'SCHEDULE_CONFLICT', '已结束的定时任务不能暂停或恢复')
    s.status = active ? 'active' : 'paused'
    s.updatedAt = new Date().toISOString()
    return { ok: true, schedule: this._scheduleView(s) }
  }

  async deleteSchedule(id) {
    const s = this._requireSchedule(id)
    this.scheduleItems = this.scheduleItems.filter(x => x.id !== s.id)
    return { ok: true, deleted: true }
  }

  _timingFields(timing) {
    const t = timing && typeof timing === 'object' ? timing : {}
    if (!['cron', 'at', 'after', 'every', 'daily', 'weekly', 'rrule'].includes(t.kind)) {
      throw new GatewayError(400, 'BAD_REQUEST', '不支持的定时规则类型')
    }
    const iso = ms => new Date(ms).toISOString()
    const future = Date.now() + 3600e3
    const out = { kind: t.kind }
    if (t.kind === 'daily') {
      const d = t.daily ?? {}
      out.time = String(d.time ?? '09:00:00'); out.timeZone = String(d.time_zone ?? d.timeZone ?? 'Asia/Shanghai'); out.scheduledAt = iso(future)
    } else if (t.kind === 'weekly') {
      const w = t.weekly ?? {}
      out.time = String(w.time ?? '09:00:00'); out.timeZone = String(w.time_zone ?? w.timeZone ?? 'Asia/Shanghai')
      out.weekdays = Array.isArray(w.weekdays) ? w.weekdays.map(Number).filter(n => n >= 1 && n <= 7) : [1]
      if (!out.weekdays.length) throw new GatewayError(400, 'BAD_REQUEST', '每周任务至少选择一天'); out.scheduledAt = iso(future)
    } else if (t.kind === 'every') {
      const sec = Number(t.every_seconds ?? t.everySeconds)
      if (!Number.isFinite(sec) || sec < 60) throw new GatewayError(400, 'BAD_REQUEST', '固定间隔至少 60 秒')
      out.everySeconds = Math.trunc(sec); out.scheduledAt = iso(Date.now() + sec * 1000)
    } else if (t.kind === 'cron') {
      const c = t.cron ?? {}
      const expr = String(c.expression ?? '').trim()
      if (expr.split(/\s+/).filter(Boolean).length !== 5) throw new GatewayError(400, 'BAD_REQUEST', 'Cron 需要 5 段表达式（分 时 日 月 周）')
      out.expression = expr; out.timeZone = String(c.time_zone ?? c.timeZone ?? 'Asia/Shanghai'); out.scheduledAt = iso(future)
    } else if (t.kind === 'after') {
      const sec = Number(t.after_seconds ?? t.afterSeconds)
      if (!Number.isFinite(sec) || sec < 1) throw new GatewayError(400, 'BAD_REQUEST', '延时秒数必须大于 0')
      out.afterSeconds = Math.trunc(sec); out.scheduledAt = iso(Date.now() + sec * 1000)
    } else if (t.kind === 'at') {
      const at = t.at
      const when = typeof at === 'string' ? at : (at && typeof at === 'object' && at.date && at.time ? `${at.date}T${at.time}` : iso(future))
      const ms = Date.parse(when)
      if (!Number.isFinite(ms)) throw new GatewayError(400, 'BAD_REQUEST', '指定时间格式不正确')
      out.scheduledAt = iso(ms)
    } else if (t.kind === 'rrule') {
      if (typeof t.rrule !== 'string' || !t.rrule.trim()) throw new GatewayError(400, 'BAD_REQUEST', '缺少 rrule')
      out.rrule = t.rrule.trim(); out.scheduledAt = iso(future)
    }
    return out
  }

  async createSchedule(input = {}) {
    const title = String(input.title ?? '').trim().slice(0, 120)
    const prompt = String(input.prompt ?? '').trim()
    if (!title || !prompt) throw new GatewayError(400, 'BAD_REQUEST', '任务标题与指令不能为空')
    const fields = this._timingFields(input.timing)
    const now = new Date().toISOString()
    const target = input.target && typeof input.target === 'object' ? structuredClone(input.target) : { kind: 'new', create: {} }
    const s = {
      id: `sch_${randomId('', 6)}`,
      title, prompt, ...fields, target,
      involvedSessionIds: [], status: 'active', createdAt: now, updatedAt: now,
      ...(target.kind === 'new_once' ? { status: 'active' } : {}),
    }
    this.scheduleItems = [...(this.scheduleItems ?? []), s]
    return { ok: true, schedule: this._scheduleView(s) }
  }

  async updateSchedule(id, patch = {}, expectedUpdatedAt) {
    const s = this._requireSchedule(id)
    if (expectedUpdatedAt !== undefined && expectedUpdatedAt !== null && s.updatedAt !== expectedUpdatedAt) {
      throw new GatewayError(409, 'SCHEDULE_CONFLICT', '定时任务已被修改，请刷新后重试')
    }
    if (patch.title !== undefined) s.title = String(patch.title).trim().slice(0, 120)
    if (patch.prompt !== undefined) s.prompt = String(patch.prompt).trim()
    if (patch.timing !== undefined) {
      const fields = this._timingFields(patch.timing)
      for (const k of ['kind', 'time', 'timeZone', 'weekdays', 'expression', 'everySeconds', 'afterSeconds', 'scheduledAt', 'rrule']) delete s[k]
      Object.assign(s, fields)
    }
    if (patch.target !== undefined) s.target = structuredClone(patch.target)
    if (patch.active !== undefined) s.status = patch.active ? 'active' : 'paused'
    s.updatedAt = new Date().toISOString()
    return { ok: true, schedule: this._scheduleView(s) }
  }

  // ---------------- plugins (mock of dsh-plugin-manager bundles) ----------------
  async pluginBundles() {
    return structuredClone(this._pluginBundles ?? [])
  }

  _pluginNameFromSpec(spec) {
    const raw = String(spec ?? '').trim()
    if (!raw) return ''
    if (raw.startsWith('@')) {
      const slash = raw.indexOf('/')
      if (slash < 0) return raw
      const at = raw.indexOf('@', slash)
      return at > 0 ? raw.slice(0, at) : raw
    }
    const at = raw.indexOf('@')
    return at > 0 ? raw.slice(0, at) : raw
  }

  async inspectPlugin(spec) {
    const raw = String(spec ?? '').trim()
    if (!raw || raw.startsWith('-') || /\s/.test(raw)) return { status: 'refused', problem: 'invalid-spec', reason: '插件地址格式不正确', registries: [] }
    const name = this._pluginNameFromSpec(raw)
    if (/bad|missing|notfound/i.test(name)) return { status: 'refused', problem: 'not-found', reason: '未找到该插件包：' + name, registries: ['https://registry.npmjs.org/'] }
    if ((this._pluginBundles ?? []).some(p => p.name === name && p.installed)) return { status: 'refused', problem: 'already-installed', reason: name + ' 已经安装', registries: [] }
    return {
      status: 'accepted', kind: 'registry', name, version: '1.0.0',
      description: 'mock 插件：' + name, bundle: true, registry: 'https://registry.npmjs.org/',
    }
  }

  async installPlugin(spec) {
    const raw = String(spec ?? '').trim()
    const inspected = await this.inspectPlugin(raw)
    if (inspected.status !== 'accepted') {
      return { changed: false, application: 'failed', stage: 'install', target: raw, error: { code: inspected.problem === 'not-found' ? 'operation-error' : inspected.problem, diagnostic: inspected.reason } }
    }
    const name = inspected.name
    const bundle = {
      name, version: '1.0.0', enabled: true, installed: true, official: false, optional: false, removable: true,
      availability: 'profile', listedByDefault: true,
      meta: {
        title: { en: name, 'zh-cn': name },
        description: { en: 'Installed from the phone (mock)', 'zh-cn': '从手机安装的新插件（mock）' },
      },
      rows: [{ rowId: name, moduleName: name, entryId: name }], overrides: [],
    }
    this._pluginBundles = [...(this._pluginBundles ?? []), bundle]
    return { changed: true, application: 'applied', stage: 'install', target: raw, bundle: name, version: '1.0.0', enabled: true }
  }

  async setPluginEnabled(name, enabled) {
    const bundle = (this._pluginBundles ?? []).find(p => p.name === name)
    if (!bundle) return { changed: false, application: 'failed', stage: 'enable', target: name, enabled, error: { code: 'unknown-plugin', diagnostic: '未找到插件：' + name } }
    if (!bundle.installed && enabled) {
      if (bundle.installTarget?.spec) return this.installPlugin(bundle.installTarget.spec)
      return { changed: false, application: 'failed', stage: 'enable', target: name, enabled, error: { code: 'not-removable', diagnostic: '该插件尚未安装' } }
    }
    const changed = bundle.enabled !== enabled
    bundle.enabled = enabled
    return { changed, application: 'applied', stage: 'enable', target: name, enabled }
  }

  // ---------------- mode ----------------

  /** Mock of dsh's permission preset catalog (same values as the desktop profile). */
  permissionCatalog() {
    const defaultOptions = [
      { value: 'read-only', name: 'read-only' },
      { value: 'workspace-write', name: 'workspace-write' },
      { value: 'danger-full-access', name: 'danger-full-access' },
    ]
    // The live desktop profile also surfaces the experimental `auto` review preset
    // (from the bundled auto-review integration); its defaultOptions stay the base three.
    const options = [...defaultOptions, { value: 'auto', name: 'auto' }]
    return {
      options: options.map(x => ({ ...x })),
      defaultOptions: defaultOptions.map(x => ({ ...x })),
      defaultPreset: this.defaultPermissionPreset,
    }
  }

  async setDefaultPermissionPreset(preset) {
    if (this.failNextSetting) {
      this.failNextSetting = false
      throw new GatewayError(409, 'SETTINGS_REJECTED', 'mock 注入：宿主拒绝默认设置写入')
    }
    const cat = this.permissionCatalog()
    if (!cat.defaultOptions.some(o => o.value === preset)) {
      throw new GatewayError(400, 'SETTINGS_INVALID', `该权限预设不能设为新会话默认: ${preset}`)
    }
    this.defaultPermissionPreset = preset
    return { defaultPreset: preset }
  }

  async setDefaultModel({ provider, model, reasoningEffort } = {}) {
    if (this.failNextSetting) {
      this.failNextSetting = false
      throw new GatewayError(409, 'SETTINGS_REJECTED', 'mock 注入：宿主拒绝默认设置写入')
    }
    const group = this.providers.find(g => g.id === provider)
    const found = group?.models?.find(m => m.id === model)
    if (!found) throw new GatewayError(400, 'MODEL_UNKNOWN', `模型目录中不存在 ${provider}/${model}`)
    const effort = reasoningEffort === undefined || reasoningEffort === null ? '' : String(reasoningEffort)
    if (effort) {
      const allowed = (found.reasoning?.efforts ?? []).map(e => typeof e === 'string' ? e : e.id)
      if (allowed.length && !allowed.includes(effort)) {
        throw new GatewayError(400, 'MODEL_EFFORT_UNKNOWN', `模型 ${model} 不支持推理强度 ${effort}`)
      }
    }
    this.defaultModel = { provider, model, ...(effort ? { reasoningEffort: effort } : {}) }
    return { model: this.defaultModel }
  }

  hasPermissionPresets() { return this.modeSupported }

  async setPermissionPreset(sessionId, preset) {
    const s = this._require(sessionId)
    if (this.failNextMode) {
      this.failNextMode = false
      throw new GatewayError(500, 'MOCK_MODE_FAILED', 'mock 注入：宿主忙碌，权限切换失败')
    }
    if (!this.permissionCatalog().options.some(o => o.value === preset)) {
      throw new GatewayError(400, 'PERMISSION_PRESET_UNKNOWN', `未知的权限预设: ${preset}`)
    }
    s.permissionPreset = preset
    s.hostApprovalPolicy = preset === 'danger-full-access' ? 'auto' : 'ask'
    s.updatedAt = Date.now()
    this._append(s, 'permission/preset', { preset })
    this._emitSessionChange(s)
    return preset
  }

  async simulateHostPermissionPreset(sessionId, preset) {
    const s = this._require(sessionId)
    s.permissionPreset = preset
    s.hostApprovalPolicy = preset === 'danger-full-access' ? 'auto' : 'ask'
    s.updatedAt = Date.now()
    this._append(s, 'permission/preset', { preset })
    this._emitSessionChange(s)
    return this._view(s)
  }

  canSetMode() { return this.modeSupported }

  async setMode(sessionId, policy) {
    const s = this._require(sessionId)
    if (this.failNextMode) {
      this.failNextMode = false
      throw new GatewayError(500, 'MOCK_MODE_FAILED', 'mock 注入：宿主忙碌，模式切换失败')
    }
    if (!this.modeSupported) throw new GatewayError(409, 'MODE_UNSUPPORTED', '当前宿主不支持切换免确认模式')
    if (policy !== 'ask' && policy !== 'auto') throw new GatewayError(400, 'BAD_REQUEST', 'policy 只能是 ask 或 auto')
    s.permissionPreset = policy === 'auto' ? 'auto' : 'workspace-write'
    s.hostApprovalPolicy = policy === 'auto' ? 'auto' : 'ask'
    s.updatedAt = Date.now()
    this._append(s, 'permission/preset', { preset: s.permissionPreset })
    this._append(s, 'approval/policy', { policy: 'ask' })
    this._emitSessionChange(s)
    return this._view(s)
  }

  /** Simulation helper: desktop switches the session's mode. */
  async simulateHostModeChange(sessionId, policy) {
    const s = this._require(sessionId)
    s.permissionPreset = policy === 'auto' ? 'auto' : 'workspace-write'
    s.hostApprovalPolicy = policy === 'auto' ? 'auto' : 'ask'
    s.updatedAt = Date.now()
    this._append(s, 'permission/preset', { preset: s.permissionPreset })
    this._emitSessionChange(s)
    return this._view(s)
  }

  // ---------------- history / live ----------------

  async history(sessionId, { maxMessages = 200, beforeSeq, turnWindow } = {}) {
    const s = this._require(sessionId)
    const all = s.events.slice().sort((a, b) => a.seq - b.seq)
    if (!turnWindow || typeof turnWindow !== 'object') {
      const cut = Math.max(0, all.length - maxMessages)
      return {
        sessionId,
        cursor: s.seq,
        events: all.slice(cut).map(e => structuredClone(e)),
        hasMore: cut > 0,
      }
    }
    // Mirror DSH's message/turn-aligned backwards page used by host `events`.
    const end = Number.isFinite(Number(beforeSeq)) ? all.filter(e => e.seq < Number(beforeSeq)) : all
    const max = Math.max(1, Math.min(Number(maxMessages) || 200, 20000))
    const minMessages = Math.max(1, Math.min(Number(turnWindow.minMessages) || 1, max))
    const minTurns = Math.max(1, Math.min(Number(turnWindow.minTurns) || 1, 50))
    let count = 0
    let turns = 0
    let cut = 0
    for (let i = end.length - 1; i >= 0; i--) {
      const event = end[i]
      if (event.type === 'turn/start') {
        turns++
        if (count >= minMessages && turns >= minTurns) { cut = i; break }
      }
      if (!['user/message', 'assistant/message'].includes(event.type)) continue
      count++
      if (count >= max) { cut = i; break }
    }
    const pageEvents = end.slice(cut)
    return {
      sessionId,
      cursor: s.seq,
      events: pageEvents.map(e => structuredClone(e)),
      hasMore: cut > 0,
      nextBeforeSeq: pageEvents.length ? pageEvents[0].seq : null,
    }
  }

  _emitSessionsChanged() {
    try { this.callbacks.onSessionsChanged?.() } catch { /* ignore */ }
  }

  _emitSessionChange(session) {
    try { this.callbacks.onSessionChange?.(this._view(session)) } catch { /* ignore */ }
  }

  _append(session, type, data) {
    session.seq += 1
    const event = { seq: session.seq, type, time: Date.now(), data }
    session.events.push(event)
    if (session.events.length > 4000) session.events.splice(0, session.events.length - 4000)
    session.updatedAt = event.time
    try { this.callbacks.onEvent?.(session.sessionId, structuredClone(event)) } catch { /* ignore */ }
    return event
  }

  // ---------------- scripted turn ----------------

  async _runTurn(s, text) {
    const run = { cancelled: false }
    this.runs.set(s.sessionId, run)
    s.running = true
    s.updatedAt = Date.now()
    this._emitSessionChange(s)
    this._emitSessionsChanged()
    const attemptId = randomId('att_', 4)
    let revision = 0
    let changeFiles = []
    let changeDiffs = []
    const emitChunk = (index, chunk) => {
      const frame = { type: 'chunk', attemptId, revision, index, time: Date.now(), chunk }
      try { this.callbacks.onChunk?.(s.sessionId, frame) } catch { /* ignore */ }
    }
    const emitStart = (turn, step) => {
      const frame = { type: 'start', attemptId, revision, startedAfterSeq: s.seq, turn, step }
      try { this.callbacks.onChunk?.(s.sessionId, frame) } catch { /* ignore */ }
    }
    const emitEnd = (outcome) => {
      const frame = { type: 'end', attemptId, revision, index: 0, outcome }
      try { this.callbacks.onChunk?.(s.sessionId, frame) } catch { /* ignore */ }
    }
    const wait = async (ms) => {
      if (this.stepDelayMs <= 0) return
      const end = Date.now() + ms
      while (Date.now() < end) {
        if (run.cancelled) return
        await sleep(Math.min(10, Math.max(1, end - Date.now())))
      }
    }
    const chunk = async (index, c, delay = this.stepDelayMs) => { emitChunk(index, c); await wait(delay) }

    let turn = 1
    try {
      turn = ((s.turnCount ?? 0) + 1)
      s.turnCount = turn
      this._append(s, 'turn/start', { turn })
      // Mirror the real host: every turn carries harness-injected context stored as
      // `user/message` events (`source.kind` != user). The app must never show these.
      this._append(s, 'user/message', {
        role: 'user',
        content: [{
          type: 'text',
          text: `<system-reminder>\nTime sampled while preparing turn ${turn}, step 1: ${new Date().toISOString()}[Asia/Shanghai]\nElapsed since the preceding model-visible message: 12s.\n</system-reminder>`,
        }],
        source: { kind: 'time-context', form: 'snapshot', sections: [{ name: 'time-context' }] },
      })
      let step = 1
      this._append(s, 'step/start', { turn, step })

      // Interactive ask_user_question / plan review: wait for the phone's answer before
      // continuing the same turn (answers arrive via QuestionBroker / WS frame).
      if (/先问我|提问测试|ask_ui_question/i.test(text) && typeof this.callbacks?.onQuestion === 'function') {
        const askCallId = randomId('ask_', 6)
        const askText = '我需要先确认一下你的偏好，再继续执行。'
        const questions = [{
          id: 'scope',
          header: '确认范围',
          question: '先处理哪一项？',
          detail: '请选择一个选项，我会按你的选择继续完成这一轮。',
          options: [
            { label: '核心修复 (Recommended)', description: '先修最重要的问题' },
            { label: '全部整理', description: '统一梳理全部内容' },
          ],
          multiSelect: false,
        }]
        const askArgs = JSON.stringify({ questions })
        emitStart(turn, step)
        await chunk(0, { type: 'block-start', index: 0, blockType: 'text' })
        await chunk(0, { type: 'text-delta', index: 0, text: askText })
        await chunk(0, { type: 'block-end', index: 0, block: { type: 'text', text: askText } })
        await chunk(1, { type: 'block-start', index: 1, blockType: 'tool-call' })
        await chunk(1, { type: 'tool-call-delta', index: 1, id: askCallId, name: 'ask_user_question', argumentsDelta: askArgs })
        await chunk(1, { type: 'block-end', index: 1, block: { type: 'tool-call', id: askCallId, name: 'ask_user_question', arguments: askArgs } })
        const askEvent = this._append(s, 'assistant/message', {
          turn, step,
          message: {
            role: 'assistant',
            content: [
              { type: 'text', text: askText },
              { type: 'tool-call', id: askCallId, name: 'ask_user_question', arguments: askArgs },
            ],
          },
        })
        emitEnd({ kind: 'committed', eventType: 'assistant/message', seq: askEvent.seq })
        const answer = await this.callbacks.onQuestion(s.sessionId, questions)
        if (run.cancelled) return await this._finishCancelled(s, turn, step, attemptId, emitEnd)
        const picked = (answer?.answers ?? []).flatMap(a => a.selected ?? [])
        const custom = (answer?.answers ?? []).map(a => a.custom).filter(Boolean).join('、')
        const answerText = [...picked, ...(custom ? [custom] : [])].join('、') || '略过'
        this._append(s, 'user/message', {
          role: 'user',
          content: [{ type: 'text', text: `我的回答：${answerText}` }],
          source: { kind: 'user-question-reply' },
        })
        step = 2
        this._append(s, 'step/start', { turn, step })
        const finalText = `收到你的选择：**${answerText}**。我先按这个方向继续处理。`
        revision = 1
        emitStart(turn, step)
        await chunk(0, { type: 'block-start', index: 0, blockType: 'text' })
        await chunk(0, { type: 'text-delta', index: 0, text: finalText })
        await chunk(0, { type: 'block-end', index: 0, block: { type: 'text', text: finalText } })
        await chunk(0, { type: 'finish', reason: 'stop' })
        const finalAskEvent = this._append(s, 'assistant/message', {
          turn, step,
          message: { role: 'assistant', content: [{ type: 'text', text: finalText }] },
          stream: [],
        })
        emitEnd({ kind: 'committed', eventType: 'assistant/message', seq: finalAskEvent.seq })
        this._append(s, 'step/end', { turn, step })
        this._append(s, 'turn/end', { turn, reason: { kind: 'completed' } })
        return
      }

      // Decide the scripted action.
      const wantsReport = /报告|写文件|report|write/i.test(text)
      const wantsFail = /失败|fail|error/i.test(text)
      const wantsBig = /长输出|big|large|大量/i.test(text)
      const wantsSlow = /慢|slow/i.test(text)
      const wantsAttachments = /📎/.test(text)
      const isQuestion = /^(你好|hi|hello|在吗)/i.test(text)

      const reasoning = wantsReport ? '用户希望生成报告文件，先写入工作区再确认结果。' : '用户发来一条指令，先查看当前工作区，再给出结论。'
      const toolCall = wantsReport
        ? { id: randomId('call_', 5), name: 'write_file', args: { path: 'report.md', content: `# 任务报告\n\n- 指令：${truncateText(text, 80)}\n- 生成时间：${new Date().toISOString()}\n\n## 结论\n\n由 dsh-mobile-mock 生成，用于演示结果文件查看。\n` } }
        : { id: randomId('call_', 5), name: 'bash', args: { command: isQuestion ? 'pwd && ls' : wantsBig ? 'npm run build -- --verbose' : wantsFail ? 'npm test' : 'ls -la' } }
      const callArgsJson = JSON.stringify(toolCall.args)
      const displayCommand = commandOfToolCall(toolCall.name, toolCall.args)

      const intro = wantsReport ? '好的，我来整理一份报告并写入工作区。' : wantsAttachments ? '已收到你发来的附件，我来检查一下。' : isQuestion ? '你好，我先看一下当前工作区。' : '收到，我来执行这条指令。'

      // ---- assistant step with tool call ----
      emitStart(turn, step)
      let idx = 0
      await chunk(idx, { type: 'block-start', index: idx, blockType: 'reasoning' })
      await chunk(idx, { type: 'reasoning-delta', index: idx, text: reasoning })
      await chunk(idx, { type: 'block-end', index: idx, block: { type: 'reasoning', text: reasoning } })
      idx += 1
      await chunk(idx, { type: 'block-start', index: idx, blockType: 'text' })
      await chunk(idx, { type: 'text-delta', index: idx, text: intro })
      await chunk(idx, { type: 'block-end', index: idx, block: { type: 'text', text: intro } })
      idx += 1
      await chunk(idx, { type: 'block-start', index: idx, blockType: 'tool-call' })
      await chunk(idx, { type: 'tool-call-delta', index: idx, id: toolCall.id, name: toolCall.name, argumentsDelta: callArgsJson })
      await chunk(idx, { type: 'block-end', index: idx, block: { type: 'tool-call', id: toolCall.id, name: toolCall.name, arguments: callArgsJson } })

      if (run.cancelled) return await this._finishCancelled(s, turn, step, attemptId, emitEnd)
      const assistantSeqHolder = { seq: 0 }
      const assistantEvent = this._append(s, 'assistant/message', {
        turn, step,
        message: {
          role: 'assistant',
          content: [
            { type: 'reasoning', text: reasoning },
            { type: 'text', text: intro },
            { type: 'tool-call', id: toolCall.id, name: toolCall.name, arguments: callArgsJson },
          ],
        },
        stream: [],
        usage: { inputTokens: 120, outputTokens: 64 },
      })
      assistantSeqHolder.seq = assistantEvent.seq
      emitEnd({ kind: 'committed', eventType: 'assistant/message', seq: assistantEvent.seq })

      this._append(s, 'tool/call', { turn, step, callId: toolCall.id, name: toolCall.name, arguments: callArgsJson })
      // Long enough for UI tests (and manual demos) to observe the live compact process bar
      // and exercise steer/queue sends before the turn completes.
      await wait(wantsSlow ? 4800 : this.stepDelayMs)

      // ---- approval ----
      let approved = true
      if (s.hostApprovalPolicy === 'auto') {
        this.broker?.auditAutoAllow?.({ sessionId: s.sessionId, tool: toolCall.name, command: displayCommand, source: 'host-auto' })
      } else if (this.broker) {
        const outcome = await this.broker.handle({
          sessionId: s.sessionId,
          tool: toolCall.name,
          callId: toolCall.id,
          command: displayCommand,
          reason: toolCall.name === 'bash' ? '需要在工作区执行 shell 命令' : '需要写入工作区文件',
          risk: toolCall.name === 'bash' ? '写操作 · 不可逆' : '写文件',
        })
        if (run.cancelled) return await this._finishCancelled(s, turn, step, attemptId, emitEnd)
        if (outcome !== 'allowed-once') approved = false
      }

      if (!approved) {
        this._append(s, 'tool/result', {
          turn, step,
          message: { role: 'tool', toolCallId: toolCall.id, content: [{ type: 'text', text: '操作被用户拒绝，未执行。' }], isError: true },
          error: { name: 'ApprovalDenied', code: 'DENIED', reason: '用户拒绝了该操作' },
        })
      } else if (toolCall.name === 'write_file') {
        const rel = String(toolCall.args.path || 'report.md')
        const abs = join(s.cwd, rel)
        await mkdir(join(abs, '..'), { recursive: true })
        const content = String(toolCall.args.content || '')
        await writeFile(abs, content, 'utf8')
        const body = content.endsWith('\n') ? content.slice(0, -1) : content
        const contentLines = body ? body.split('\n') : []
        changeFiles = [{ path: rel, display: rel, added: contentLines.length, deleted: 0 }]
        changeDiffs = [{
          kind: 'text', path: rel, display: rel, before: false, after: true, coarse: false,
          hunks: [{
            oldStart: 1, oldLines: 0, newStart: 1, newLines: contentLines.length,
            lines: contentLines.map(line => `+${line}`),
          }],
        }]
        this._append(s, 'tool/result', {
          turn, step,
          message: { role: 'tool', toolCallId: toolCall.id, content: [{ type: 'text', text: `已写入 ${rel}（${Buffer.byteLength(String(toolCall.args.content || ''))} 字节）` }] },
          meta: { exitCode: 0, durationMs: Math.max(1, this.stepDelayMs), files: [rel] },
        })
      } else {
        let output = 'total 24\ndrwxr-xr-x  4 mock  staff  128 .\n-rw-r--r--  1 mock  staff  120 README.md\ndrwxr-xr-x  2 mock  staff   64 src\n'
        let exitCode = 0
        let isError = false
        if (wantsFail) {
          output = 'FAIL src/app.test.js\n✗ hello() returns greeting\n  Expected: "hello world"\n  Received: "hello undefined"\n\nTests: 1 failed, 2 passed\n'
          exitCode = 1
          isError = true
        } else if (wantsBig) {
          const lines = []
          for (let i = 1; i <= BIG_OUTPUT_LINES; i++) lines.push(`[build] ${String(i).padStart(4, '0')} compiling module src/module-${i}.ts ........................................ ok`)
          output = lines.join('\n')
        } else if (wantsSlow) {
          output = './src\n./README.md\n'
        }
        this._append(s, 'tool/result', {
          turn, step,
          message: { role: 'tool', toolCallId: toolCall.id, content: [{ type: 'text', text: output }], ...(isError ? { isError: true } : {}) },
          ...(isError ? { error: { name: 'ToolError', code: 'EXIT_NONZERO', reason: '命令以非零状态退出' } } : {}),
          meta: { exitCode, durationMs: wantsSlow ? 4800 : 42 + (wantsBig ? 800 : 0) },
        })
      }
      this._append(s, 'step/end', { turn, step })
      if (run.cancelled) return await this._finishCancelled(s, turn, step, attemptId, emitEnd)

      // ---- final assistant step ----
      step = 2
      this._append(s, 'step/start', { turn, step })
      const finalText = approved
        ? wantsReport
          ? '报告已写入 `report.md`。你可以在结果文件卡片里直接打开查看或分享。'
          : wantsFail
            ? '命令执行失败了（exit code 1）。我已经把完整输出放进结果查看器，可以点开查看。'
            : wantsBig
              ? '构建输出较长，已整理到结果查看器，点开即可分段查看。'
              : wantsSlow
                ? '执行完成。' + (run.steered ? '也收到了你的插话。' : '')
                : wantsAttachments
                  ? '已收到附件并完成处理，结果已保存在工具卡片里。'
                : '执行完成。结果已保存在工具卡片里，点开可查看完整输出。'
        : '好的，已拒绝这次操作，没有对工作区做任何改动。'
      revision = 1
      emitStart(turn, step)
      await chunk(0, { type: 'block-start', index: 0, blockType: 'text' })
      const pieces = finalText.match(/.{1,6}/gu) ?? [finalText]
      for (const piece of pieces) {
        if (run.cancelled) break
        await chunk(0, { type: 'text-delta', index: 0, text: piece }, Math.max(4, Math.floor(this.stepDelayMs / 3)))
      }
      await chunk(0, { type: 'block-end', index: 0, block: { type: 'text', text: finalText } })
      await chunk(0, { type: 'usage', usage: { inputTokens: 240, outputTokens: 48 } })
      await chunk(0, { type: 'finish', reason: 'stop' })
      const finalEvent = this._append(s, 'assistant/message', {
        turn, step,
        message: { role: 'assistant', content: [{ type: 'text', text: finalText }] },
        stream: [],
        usage: { inputTokens: 240, outputTokens: 48 },
      })
      emitEnd({ kind: 'committed', eventType: 'assistant/message', seq: finalEvent.seq })
      this._append(s, 'step/end', { turn, step })
      if (changeFiles.length > 0) {
        // dsh's workspace/changes announcement: the event carries only the turn; the host
        // keeps the summary/diff and serves them by this event's seq.
        const changeSeq = this._append(s, 'workspace/changes', { turn }).seq
        this.workspaceChangeSummaries.set(`${s.sessionId}:${changeSeq}`, {
          turn, cwd: s.cwd, files: changeFiles, total: changeFiles.length,
          added: changeFiles.reduce((sum, f) => sum + f.added, 0),
          deleted: changeFiles.reduce((sum, f) => sum + f.deleted, 0),
        })
        changeDiffs.forEach((diff, index) => {
          this.workspaceChangeDiffs.set(`${s.sessionId}:${changeSeq}:${index}`, diff)
        })
      }
      this._append(s, 'turn/end', { turn, reason: { kind: 'completed' } })
    } catch (error) {
      try {
        this._append(s, 'turn/end', { turn, reason: { kind: 'error', message: String(error?.message ?? error) } })
      } catch { /* ignore */ }
    } finally {
      s.running = false
      s.updatedAt = Date.now()
      this.runs.delete(s.sessionId)
      this._emitSessionChange(s)
      this._emitSessionsChanged()
    }
  }

  async _finishCancelled(s, turn, step, attemptId, emitEnd) {
    try {
      this._append(s, 'step/end', { turn, step })
      this._append(s, 'turn/end', { turn, reason: { kind: 'cancelled' } })
      emitEnd({ kind: 'abandoned' })
    } catch { /* ignore */ }
  }
}

export async function createMockBridge(options = {}) {
  const bridge = new MockBridge(options)
  await bridge.init()
  return bridge
}
