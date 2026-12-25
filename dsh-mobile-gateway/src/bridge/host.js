/**
 * HostBridge: adapts the real dsh desktop host services (0.3.0-rc.3) to the bridge
 * interface consumed by MobileGateway. This is the ONLY module that touches ctx.* names;
 * every call is resolved lazily through `svc()` so plugin mount order never matters.
 */
import { hostname } from 'node:os'
import { GatewayError, badRequest, conflict, notFound } from '../errors.js'
import { normalizeSession, modelSelectionFromHints, withModelSelection } from './normalize.js'
import { randomId } from '../util.js'

function svc(ctx, name) {
  if (!ctx) return undefined
  try {
    const direct = ctx[name]
    if (direct !== undefined && direct !== null) return direct
  } catch { /* not mounted */ }
  try {
    if (typeof ctx.get === 'function') {
      const viaGet = ctx.get(name)
      if (viaGet !== undefined && viaGet !== null) return viaGet
    }
  } catch { /* not mounted */ }
  return undefined
}

/**
 * Accept both shapes this bridge sees for a workspace:
 * - `workspaceController.follow` projects `WorkspaceView` with `workspaceId`;
 * - `workspaceRegistry.list()` exposes the entity with its branded `id`.
 * The fallback path used to store the entity verbatim, which silently lost the id
 * (the phone got workspaces without `workspaceId` and every session had no workspace).
 */
function normalizeWorkspaceItem(w) {
  if (!w || typeof w !== 'object') return null
  const workspaceId = w.workspaceId ?? w.id
  if (workspaceId === undefined || workspaceId === null || workspaceId === '') return null
  return {
    ...w,
    workspaceId: String(workspaceId),
    path: typeof w.path === 'string' ? w.path : '',
    title: typeof w.title === 'string' ? w.title : '',
    sessionIds: Array.isArray(w.sessionIds) ? w.sessionIds.map(String) : [],
  }
}

/** Workspace timestamps arrive as ISO strings from the host and as epoch ms from mocks. */
function workspaceUpdatedAt(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value
  return Date.parse(value ?? '') || Date.now()
}

/** Upper bound for host prompt admission (not the model turn itself). */
const PROMPT_ADMISSION_TIMEOUT_MS = 30_000

const REMOTE_ERROR_MAP = [
  [/^session\/attachment-invalid$/, 400, 'ATTACHMENT_INVALID'],
  [/^session\/conflict$/, 409, 'SESSION_CONFLICT'],
  [/^session\/agent-busy$/, 409, 'SESSION_BUSY'],
  [/^session\/writer-held$/, 409, 'SESSION_BUSY'],
  [/^session\/model-unavailable$/, 400, 'MODEL_UNAVAILABLE'],
  [/^session\/title-invalid$/, 400, 'BAD_REQUEST'],
  [/^session\/fork-unavailable$/, 409, 'SESSION_FORK_UNAVAILABLE'],
  [/^session\/queue-item-not-found$/, 404, 'QUEUE_ITEM_NOT_FOUND'],
  [/^session\/not-found$/, 404, 'SESSION_NOT_FOUND'],
  [/^session\//, 409, 'SESSION_ERROR'],
  [/^gateway\/bad-request$/, 400, 'BAD_REQUEST'],
  [/^gateway\/not-found$/, 404, 'NOT_FOUND'],
  [/^gateway\/forbidden$/, 403, 'FORBIDDEN'],
  [/^gateway\/unauthorized$/, 401, 'UNAUTHORIZED'],
  [/^gateway\/cancelled$/, 409, 'CANCELLED'],
  [/^models\//, 400, 'MODEL_UNAVAILABLE'],
  [/^workspace\/session-active$/, 409, 'SESSION_ACTIVE'],
  [/^workspace\/name-conflict$/, 409, 'WORKSPACE_CONFLICT'],
  [/^workspace\/invalid-path$/, 400, 'BAD_REQUEST'],
  [/^workspace\/not-found$/, 404, 'WORKSPACE_NOT_FOUND'],
  [/^workspace\//, 409, 'WORKSPACE_ERROR'],
  [/^job\/not-found$/, 404, 'JOB_NOT_FOUND'],
  [/^terminal\/unavailable$/, 404, 'TERMINAL_NOT_FOUND'],
  [/^terminal\//, 409, 'TERMINAL_ERROR'],
  [/^schedule\/not-found$/, 404, 'SCHEDULE_NOT_FOUND'],
  [/^schedule\/conflict$/, 409, 'SCHEDULE_CONFLICT'],
  [/^schedule\/execution-pending$/, 409, 'SCHEDULE_EXECUTION_PENDING'],
  [/^schedule\/target-archived$/, 409, 'SCHEDULE_TARGET_ARCHIVED'],
  [/^schedule\/input-invalid$/, 400, 'BAD_REQUEST'],
  [/^schedule\//, 409, 'SCHEDULE_ERROR'],
  [/^plugin-manager\//, 409, 'PLUGIN_MANAGER_ERROR'],
]

function publicSchedule(entry) {
  const e = entry ?? {}
  return {
    id: String(e.id ?? ''),
    kind: e.kind,
    title: e.title,
    prompt: e.prompt,
    scheduledAt: e.scheduledAt,
    status: e.status,
    target: e.target,
    involvedSessionIds: e.involvedSessionIds,
    createdAt: e.createdAt,
    updatedAt: e.updatedAt,
    executionActive: e.executionActive,
    deliveryFloorEndsAt: e.deliveryFloorEndsAt,
    lastDelivery: e.lastDelivery,
    time: e.time,
    timeZone: e.timeZone ?? e.time_zone,
    weekdays: e.weekdays,
    expression: e.expression,
    everySeconds: e.everySeconds,
    afterSeconds: e.afterSeconds,
    rrule: e.rrule,
  }
}

export function wrapHostError(error) {
  if (error instanceof GatewayError) return error
  const code = String(error?.code ?? '')
  const message = String(error?.message ?? error ?? 'host call failed')
  // Native `schedule.create/edit` throws ScheduleInputError with bare codes
  // (invalid_rule / invalid_prompt / not_future / …), not the `schedule/*` RemoteError
  // prefix. Map them as validation errors instead of a misleading 502.
  if (['invalid_prompt', 'invalid_selector', 'invalid_rule', 'invalid_time_zone', 'not_future', 'time_out_of_range', 'frequency_too_high', 'subagent_session'].includes(code)) {
    return new GatewayError(400, 'SCHEDULE_INPUT_INVALID', message, { reason: code })
  }
  for (const [pattern, status, mapped] of REMOTE_ERROR_MAP) {
    if (pattern.test(code)) return new GatewayError(status, mapped, message)
  }
  return new GatewayError(502, 'UPSTREAM_ERROR', message)
}

function publicJob(job) {
  const j = job ?? {}
  const id = j.jobId ?? j.id ?? j.key ?? ''
  return {
    jobId: String(id),
    title: String(j.title ?? j.command ?? j.name ?? j.label ?? j.kind ?? '后台任务'),
    command: typeof j.command === 'string' ? j.command : undefined,
    kind: j.kind ?? j.type ?? undefined,
    status: String(j.status ?? j.state ?? (j.endedAt || j.finishedAt ? 'finished' : 'running')),
    startedAt: j.startedAt ?? j.createdAt ?? j.started ?? undefined,
    endedAt: j.endedAt ?? j.finishedAt ?? j.ended ?? undefined,
    exitCode: j.exitCode ?? j.exit ?? null,
  }
}

export class HostBridge {
  constructor(ctx, { logger = null } = {}) {
    this.ctx = ctx
    this.logger = logger
    this.callbacks = {}
    this.broker = null

    this._summary = new Map()
    this._overrides = new Map()
    this._archived = new Set()
    this._pinned = []
    this._wsItems = []
    this._wsReady = false
    this._wsWaiters = []
    this._wsAc = null
    this._wsRetryTimer = null
    this._stopped = false
    this._follows = new Map()
    this._eventsBound = false
    this._started = false
    this._tz = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone } catch { return undefined } })()
    this._dshVersion = '0.3.0-rc.3'
    this._hostName = (() => { try { return hostname() } catch { return 'mac' } })()
  }

  // ---------------------------------------------------------------- lifecycle

  async init() {
    if (this._started) return this
    this._started = true
    try { this._dshVersion = svc(this.ctx, 'version')?.dsh ?? this._dshVersion } catch { /* ignore */ }
    this._wireEvents()
    this._startWorkspaceFollow()
    try { await this._loadSummaries() } catch (error) { this.logger?.warn?.(`host bridge initial list failed: ${error?.message ?? error}`) }
    return this
  }

  stop() {
    this._stopped = true
    if (this._wsRetryTimer) { clearTimeout(this._wsRetryTimer); this._wsRetryTimer = null }
    try { this._wsAc?.abort() } catch { /* ignore */ }
    this._wsAc = null
    for (const ac of this._follows.values()) { try { ac.abort() } catch { /* ignore */ } }
    this._follows.clear()
  }

  setCallbacks(cb) { this.callbacks = cb || {} }
  attachBroker(broker) { this.broker = broker }

  info() {
    return {
      hostName: this._hostName,
      hostId: `host_${this._hostName}`,
      dshVersion: this._dshVersion,
      platform: process.platform,
      mock: false,
    }
  }

  // ---------------------------------------------------------------- host events

  _wireEvents() {
    if (this._eventsBound) return
    const ctx = this.ctx
    if (!ctx || typeof ctx.on !== 'function') return
    this._eventsBound = true

    ctx.on('session/event', (session, event) => {
      try {
        const sid = String(session?.id ?? session?.header?.id ?? '')
        if (!sid || !event) return
        if (event.type === 'session/title' && event.data?.title) {
          this._override(sid, { title: String(event.data.title) })
        }
        if (event.type === 'permission/preset' && event.data?.preset) {
          this._override(sid, { preset: String(event.data.preset) })
        }
        const summary = this._summary.get(sid)
        if (summary && typeof event.time === 'number' && event.time > (summary.updatedAt ?? 0)) {
          summary.updatedAt = event.time
        }
        this.callbacks.onEvent?.(sid, event)
      } catch (error) { this.logger?.debug?.(`session/event: ${error?.message ?? error}`) }
    })

    ctx.on('api-session/added', (summary) => {
      try {
        if (!summary?.sessionId) return
        this._summary.set(String(summary.sessionId), summary)
        this._emitSessionChange(String(summary.sessionId))
        this.callbacks.onSessionsChanged?.()
      } catch { /* ignore */ }
    })

    ctx.on('api-session/removed', (sessionId) => {
      try {
        const sid = String(sessionId)
        this._summary.delete(sid)
        this._stopFollow(sid)
        this.callbacks.onSessionsChanged?.()
      } catch { /* ignore */ }
    })

    ctx.on('api-session/status', (agentId, running) => {
      try {
        const sid = String(agentId)
        this._override(sid, { running: Boolean(running) })
        this._emitSessionChange(sid)
        this.callbacks.onSessionsChanged?.()
      } catch { /* ignore */ }
    })

    ctx.on('api-session/activity', (sessionId, time) => {
      try {
        const sid = String(sessionId)
        const summary = this._summary.get(sid)
        if (summary && Number(time) > (summary.updatedAt ?? 0)) summary.updatedAt = Number(time)
      } catch { /* ignore */ }
    })

    // Fired by dsh-schedule after a delivery commits (lastDelivery updated) and after
    // management edits; the gateway diffs lastDelivery to raise scheduled-task notices.
    try {
      ctx.on('schedule/changed', () => {
        try { this.callbacks.onSchedulesChanged?.() } catch (error) { this.logger?.debug?.(`schedule/changed: ${error?.message ?? error}`) }
      })
    } catch (error) { this.logger?.debug?.(`schedule/changed unavailable: ${error?.message ?? error}`) }

    // dsh services mount independently of this plugin (which only injects webServer).
    // workspaceController may therefore appear after HostBridge.init() ran: attach the
    // follow stream as soon as it is published instead of staying on the stale snapshot.
    ctx.on('internal/service', (name) => {
      if (name !== 'workspaceController' || this._wsAc || this._stopped) return
      try { this._startWorkspaceFollow() } catch (error) { this.logger?.debug?.(`workspace follow attach: ${error?.message ?? error}`) }
    })
  }

  _override(sessionId, patch) {
    const id = String(sessionId)
    this._overrides.set(id, { ...(this._overrides.get(id) ?? {}), ...patch })
    while (this._overrides.size > 500) {
      const first = this._overrides.keys().next().value
      this._overrides.delete(first)
    }
  }

  _emitSessionChange(sessionId) {
    try {
      const summary = this._summary.get(String(sessionId))
      const session = summary ? this._toSession(summary) : null
      if (session) this.callbacks.onSessionChange?.(session)
    } catch (error) { this.logger?.debug?.(`emit session change: ${error?.message ?? error}`) }
  }

  // ---------------------------------------------------------------- workspaces follow

  /** Try to move off the registry fallback whenever a request (or service event) arrives. */
  _ensureWorkspaceFollow() {
    if (this._wsAc || this._stopped) return
    this._startWorkspaceFollow()
  }

  _startWorkspaceFollow() {
    if (this._wsAc || this._stopped) return true
    const wc = svc(this.ctx, 'workspaceController')
    if (!wc || typeof wc.follow !== 'function') {
      this._fallbackWorkspaces()
      this._markWorkspacesReady()
      this._scheduleWorkspaceFollowRetry()
      return false
    }
    const ac = new AbortController()
    this._wsAc = ac
    this._wsReady = false
    let changed = false
    const apply = (frame) => {
      if (!frame || typeof frame !== 'object') return
      if (frame.type === 'baseline' || frame.type === 'replace') {
        const value = frame.value ?? frame
        this._wsItems = (Array.isArray(value.items) ? value.items : [])
          .map(normalizeWorkspaceItem).filter(Boolean)
        this._archived = new Set((value.archivedSessionIds ?? []).map(String))
        this._pinned = Array.isArray(value.pinnedSessionIds) ? value.pinnedSessionIds.map(String) : []
        changed = true
        this._markWorkspacesReady()
      } else if (frame.type === 'upsert' && frame.workspace) {
        const w = normalizeWorkspaceItem(frame.workspace)
        if (!w) return
        const idx = this._wsItems.findIndex(x => x.workspaceId === w.workspaceId)
        if (idx >= 0) this._wsItems[idx] = w
        else this._wsItems.push(w)
        changed = true
      } else if (frame.type === 'remove') {
        this._wsItems = this._wsItems.filter(w => w.workspaceId !== frame.workspaceId)
        changed = true
      } else if (frame.type === 'order') {
        const map = new Map(this._wsItems.map(w => [w.workspaceId, w]))
        this._wsItems = (frame.workspaceIds ?? []).map(id => map.get(id)).filter(Boolean)
        changed = true
      } else if (frame.type === 'archived') {
        this._archived = new Set((frame.archivedSessionIds ?? []).map(String))
        changed = true
      } else if (frame.type === 'pinned') {
        // Registry-global pin set, most recently pinned first. Sessions read
        // `this._pinned` in _toSession; a `pinned` increment is a complete snapshot.
        this._pinned = Array.isArray(frame.pinnedSessionIds) ? frame.pinnedSessionIds.map(String) : []
        changed = true
      }
    }
    const run = async () => {
      try {
        for await (const frame of wc.follow(ac.signal)) {
          if (ac.signal.aborted) break
          changed = false
          apply(frame)
          if (changed) this.callbacks.onWorkspacesChanged?.()
        }
      } catch (error) {
        if (!ac.signal.aborted) this.logger?.debug?.(`workspace follow ended: ${error?.message ?? error}`)
      } finally {
        // The stream can end when the host reloads services; keep the last projection
        // usable and let the retry loop re-subscribe instead of going permanently stale.
        if (this._wsAc === ac) {
          this._wsAc = null
          if (!this._stopped) this._scheduleWorkspaceFollowRetry()
        }
      }
    }
    void run()
    return true
  }

  _scheduleWorkspaceFollowRetry() {
    if (this._stopped || this._wsAc || this._wsRetryTimer) return
    this._wsRetryTimer = setTimeout(() => {
      this._wsRetryTimer = null
      if (this._stopped || this._wsAc) return
      this._startWorkspaceFollow()
    }, 1000)
    this._wsRetryTimer.unref?.()
  }

  _fallbackWorkspaces() {
    try {
      const reg = svc(this.ctx, 'workspaceRegistry')
      const list = (typeof reg?.list === 'function' ? reg.list() : reg?.items) ?? []
      this._wsItems = (Array.isArray(list) ? list : []).map(normalizeWorkspaceItem).filter(Boolean)
      if (Array.isArray(reg?.pinnedSessionIds)) this._pinned = reg.pinnedSessionIds.map(String)
    } catch { this._wsItems = [] }
  }

  _markWorkspacesReady() {
    this._wsReady = true
    const waiters = this._wsWaiters
    this._wsWaiters = []
    for (const resolve of waiters) { try { resolve() } catch { /* ignore */ } }
  }

  _waitWorkspaces(timeoutMs = 1200) {
    if (this._wsReady) return Promise.resolve()
    return new Promise((resolve) => {
      const timer = setTimeout(resolve, timeoutMs)
      this._wsWaiters.push(() => { clearTimeout(timer); resolve() })
    })
  }

  _workspaceIdOf(sessionId) {
    for (const w of this._wsItems) {
      if (Array.isArray(w.sessionIds) && w.sessionIds.includes(sessionId)) return w.workspaceId
    }
    return undefined
  }

  async workspaces() {
    this._ensureWorkspaceFollow()
    await this._waitWorkspaces()
    if (this._wsItems.length === 0) this._fallbackWorkspaces()
    return this._wsItems.map(normalizeWorkspaceItem).filter(Boolean).map(w => ({
      workspaceId: w.workspaceId,
      path: w.path,
      title: w.title,
      updatedAt: workspaceUpdatedAt(w.updatedAt),
      sessionIds: [...w.sessionIds],
    }))
  }

  // ---------------------------------------------------------------- sessions

  async _loadSummaries() {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.list !== 'function') return []
    const res = await sc.list({}, AbortSignal.timeout(8000))
    const items = res?.items ?? []
    const map = new Map()
    for (const item of items) {
      if (!item?.sessionId) continue
      map.set(String(item.sessionId), item)
    }
    this._summary = map
    return items
  }

  _liveInfo(sessionId) {
    let session = null
    try { session = svc(this.ctx, 'sessions')?.get?.(sessionId) ?? null } catch { session = null }
    let preset
    let approval
    if (session) {
      try {
        const pp = svc(this.ctx, 'permissionPresets')
        if (pp && typeof pp.current === 'function') {
          preset = pp.current(session)
          // `hostApprovalPolicy` is the gateway's legacy 'ask'/'auto' view of the host's
          // approval knob. A permission preset bundles it with the sandbox mode: e.g.
          // danger-full-access pairs sandbox=danger-full-access with approval=never.
          if (typeof preset === 'string' && typeof pp.resolve === 'function') {
            try {
              const spec = pp.resolve(preset)
              if (spec?.approval === 'ask' || spec?.approval === 'never') approval = spec.approval
            } catch { /* custom/removed preset: fall back to ask */ }
          }
        }
      } catch { /* ignore */ }
    }
    return {
      cwd: session?.header?.cwd,
      createdAt: session?.header?.createdAt,
      preset: typeof preset === 'string' ? preset : undefined,
      approval: approval === 'never' ? 'auto' : 'ask',
    }
  }

  _toSession(summary) {
    const id = String(summary.sessionId)
    const hints = summary.projections?.values ?? {}
    const ov = this._overrides.get(id) ?? {}
    const live = this._liveInfo(id)
    const meta = hints.sessionListMetadata
    const updatedAt = Math.max(Number(summary.updatedAt ?? 0) || 0, Number(meta?.lastPromptAt ?? 0) || 0)
    const title = (typeof hints.title === 'string' && hints.title) || ov.title || undefined
    const preset = live.preset ?? (typeof hints.permissions?.currentValue === 'string' ? hints.permissions.currentValue : undefined) ?? ov.preset
    const model = modelSelectionFromHints(hints)
    return normalizeSession({
      sessionId: id,
      title: title || (summary.blank ? '新会话' : '未命名会话'),
      updatedAt,
      createdAt: live.createdAt ?? updatedAt,
      running: ov.running !== undefined && !summary.running ? ov.running : Boolean(summary.running),
      blank: Boolean(summary.blank),
      cwd: live.cwd ?? summary.cwd,
      workspaceId: this._workspaceIdOf(id),
      parentSessionId: summary.parentSessionId,
      origin: summary.origin,
      permissionPreset: preset,
      hostApprovalPolicy: live.approval,
      model,
      archived: this._archived.has(id),
      pinned: this._pinned.includes(id),
    })
  }

  async listSessions() {
    await this._waitWorkspaces()
    let items
    try { items = await this._loadSummaries() } catch (error) { throw wrapHostError(error) }
    return items
      .filter(item => item && item.origin !== 'subagent' && item.origin !== 'side')
      .map(item => this._toSession(item))
      .sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
  }

  async getSession(sessionId) {
    const id = String(sessionId ?? '')
    if (!id) return null
    let summary = this._summary.get(id)
    if (!summary) {
      try { await this._loadSummaries() } catch { /* ignore */ }
      summary = this._summary.get(id)
    }
    if (summary) {
      const s = this._toSession(summary)
      if (s.archived) return s
      return s
    }
    const live = this.ctx ? svc(this.ctx, 'sessions')?.get?.(id) : null
    if (live) {
      const info = this._liveInfo(id)
      return normalizeSession({
        sessionId: id,
        title: this._overrides.get(id)?.title || '新会话',
        updatedAt: live.header?.createdAt ?? Date.now(),
        createdAt: live.header?.createdAt ?? Date.now(),
        running: Boolean(this._overrides.get(id)?.running),
        blank: true,
        cwd: live.header?.cwd ?? info.cwd,
        workspaceId: this._workspaceIdOf(id),
        permissionPreset: info.preset,
        hostApprovalPolicy: info.approval,
        archived: this._archived.has(id),
        pinned: this._pinned.includes(id),
      })
    }
    return null
  }

  async searchSessions(query) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.search !== 'function') return { items: [], hasMore: false }
    let res
    try { res = await sc.search({ query }, AbortSignal.timeout(8000)) } catch (error) { throw wrapHostError(error) }
    const items = []
    for (const item of res?.items ?? []) {
      const sid = String(item.sessionId)
      const summary = this._summary.get(sid)
      if (summary && (summary.origin === 'subagent' || summary.origin === 'side')) continue
      items.push({ sessionId: sid, snippet: String(item.snippet ?? '') })
    }
    return { items, hasMore: Boolean(res?.hasMore) }
  }

  async createSession({ workspaceId, cwd, title } = {}) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.create !== 'function') throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主 sessionController 不可用')
    let wsId = workspaceId
    if (!wsId && !cwd) {
      const list = await this.workspaces()
      wsId = list[0]?.workspaceId
    }
    let value
    try {
      value = await sc.create({ ...(wsId ? { workspaceId: wsId } : {}), ...(cwd && !wsId ? { cwd } : {}) })
    } catch (error) { throw wrapHostError(error) }
    const id = String(value?.sessionId ?? '')
    if (!id) throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主未返回会话 ID')
    if (title) this._override(id, { title: String(title) })
    // Give the list state a moment to register the new session; fall back to a live stub.
    await new Promise(resolve => setTimeout(resolve, 30))
    try { await this._loadSummaries() } catch { /* ignore */ }
    const session = await this.getSession(id)
    if (session) return { sessionId: id, session }
    const stub = normalizeSession({
      sessionId: id, title: title || '新会话', updatedAt: Date.now(), running: false, blank: true,
      cwd: cwd ?? this._wsItems.find(w => w.workspaceId === wsId)?.path, workspaceId: wsId,
      permissionPreset: 'workspace-write', hostApprovalPolicy: 'ask',
    })
    this._summary.set(id, { sessionId: id, updatedAt: stub.updatedAt, running: false, blank: true, cwd: stub.cwd, projections: { kind: 'sequenced', asOfSeq: 0, values: {} } })
    this._emitSessionChange(id)
    this.callbacks.onSessionsChanged?.()
    return { sessionId: id, session: stub }
  }

  async renameSession(sessionId, title) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.rename !== 'function') throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主 sessionController 不可用')
    let res
    try { res = await sc.rename({ sessionId: String(sessionId), title: String(title) }) } catch (error) { throw wrapHostError(error) }
    const nextTitle = res?.title ?? String(title)
    this._override(String(sessionId), { title: nextTitle })
    const summary = this._summary.get(String(sessionId))
    if (summary?.projections?.values) summary.projections.values.title = nextTitle
    const session = (await this.getSession(sessionId)) ?? normalizeSession({ sessionId, title: nextTitle, updatedAt: Date.now() })
    this._emitSessionChange(sessionId)
    this.callbacks.onSessionsChanged?.()
    return session
  }

  async archiveSession(sessionId, archived = true) {
    const wc = svc(this.ctx, 'workspaceController')
    if (!wc) throw conflict('ARCHIVE_UNSUPPORTED', '当前宿主不支持归档会话')
    const id = String(sessionId)
    try {
      if (archived) {
        await wc.archiveSession({ sessionId: id, stopActivity: false })
        this._archived.add(id)
        this._pinned = this._pinned.filter(x => x !== id)
      } else {
        await wc.unarchiveSession({ sessionId: id })
        this._archived.delete(id)
      }
    } catch (error) { throw wrapHostError(error) }
    this._emitSessionChange(id)
    this.callbacks.onSessionsChanged?.()
    return { archived: Boolean(archived) }
  }

  /** Pin or unpin a session through dsh's registry-global pin set (persisted on host). */
  async pinSession(sessionId, pinned = true) {
    const wc = svc(this.ctx, 'workspaceController')
    if (!wc || typeof wc.pinSession !== 'function' || typeof wc.unpinSession !== 'function') {
      throw conflict('PIN_UNSUPPORTED', '当前宿主不支持置顶会话')
    }
    const id = String(sessionId)
    try {
      if (pinned) {
        await wc.pinSession({ sessionId: id })
        if (!this._pinned.includes(id)) this._pinned = [id, ...this._pinned]
      } else {
        await wc.unpinSession({ sessionId: id })
        this._pinned = this._pinned.filter(x => x !== id)
      }
    } catch (error) { throw wrapHostError(error) }
    this._emitSessionChange(id)
    this.callbacks.onSessionsChanged?.()
    this.callbacks.onWorkspacesChanged?.()
    return { pinned: Boolean(pinned) }
  }

  // ---------------------------------------------------------------- input / control

  async input(sessionId, { text, mode = 'queue', requestId, attachments } = {}) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.prompt !== 'function') throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主 sessionController 不可用')
    const id = String(sessionId)
    const reqId = requestId ? String(requestId) : randomId('req_', 12)
    try {
      // DSH prompt content: text + inline base64 images + uploaded file receipts. Images
      // are admitted by the host (attachments service), files must be uploaded first via
      // the host's fileUploads service to get a receipt bound to this session's live Agent.
      const content = [{ type: 'text', text: String(text ?? '') }]
      for (const a of Array.isArray(attachments) ? attachments : []) {
        if (!a || typeof a !== 'object') continue
        if (a.kind === 'image' || /^image\//.test(String(a.mimeType ?? ''))) {
          content.push({
            type: 'image',
            mediaType: String(a.mimeType ?? 'image/jpeg'),
            data: String(a.data ?? ''),
            ...(a.name ? { name: String(a.name) } : {}),
          })
          continue
        }
        const uploads = svc(this.ctx, 'fileUploads')
        if (!uploads || typeof uploads.upload !== 'function') {
          throw new GatewayError(409, 'ATTACHMENT_UNSUPPORTED', '当前宿主不支持文件附件上传，请升级 dsh 或只发送图片')
        }
        const agent = await this._agentFor(id)
        if (!agent) throw new GatewayError(404, 'SESSION_NOT_FOUND', '会话不存在或尚未激活，无法上传文件附件')
        const uploaded = await uploads.upload(agent, { data: String(a.data ?? ''), name: String(a.name ?? 'file') }, AbortSignal.timeout(30000))
        const receiptId = uploaded?.receiptId ?? uploaded?.receipt?.receiptId ?? uploaded?.id
        if (!receiptId) throw new GatewayError(502, 'ATTACHMENT_UPLOAD_FAILED', '文件上传失败：宿主未返回上传凭证')
        content.push({ type: 'file', receiptId: String(receiptId) })
      }
      // Host `sessionController.prompt(request, signal)` requires an AbortSignal:
      // it calls `signal.throwIfAborted()` before admission. Omitting it throws
      // "Cannot read properties of undefined (reading 'throwIfAborted')".
      await sc.prompt({
        requestId: reqId,
        sessionId: id,
        mode: mode === 'steer' ? 'steer' : 'queue',
        content,
        ...(this._tz ? { clientTimeZone: this._tz } : {}),
      }, AbortSignal.timeout(PROMPT_ADMISSION_TIMEOUT_MS))
    } catch (error) { throw wrapHostError(error) }
    this.ensureFollow(id)
    this._override(id, { running: true })
    return { accepted: true }
  }

  async cancel(sessionId) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.cancel !== 'function') throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主 sessionController 不可用')
    try {
      const res = await sc.cancel({ sessionId: String(sessionId) })
      return { accepted: res?.accepted !== false }
    } catch (error) { throw wrapHostError(error) }
  }

  async selectModel(sessionId, { provider, model, reasoningEffort } = {}) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.selectModel !== 'function') throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主 sessionController 不可用')
    try {
      const res = await sc.selectModel({
        sessionId: String(sessionId), provider: String(provider), model: String(model),
        ...(reasoningEffort ? { reasoningEffort } : {}),
      })
      const selected = res?.selected ?? { provider, model, ...(reasoningEffort ? { reasoningEffort } : {}) }
      const sid = String(sessionId)
      const summary = this._summary.get(sid)
      if (summary) this._summary.set(sid, withModelSelection(summary, selected))
      return { selected }
    } catch (error) { throw wrapHostError(error) }
  }

  /**
   * Read one host history window.
   *
   * DSH's `sessionController.events` takes the page budget and cursor at the top
   * level of the request (`beforeSeq`, `maxMessages`, `turnWindow`), not inside the
   * address. `turnWindow` lets a phone page by whole user turns instead of a raw
   * event count, so a turn with hundreds of tool events never hides its user
   * message behind an "load older" page full of internal steps.
   */
  async history(sessionId, { maxMessages = 200, beforeSeq, turnWindow } = {}) {
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.events !== 'function') return { sessionId, cursor: 0, events: [], hasMore: false }
    const id = String(sessionId)
    try {
      const windowed = turnWindow && typeof turnWindow === 'object'
      const requested = Number(maxMessages)
      // Ordinary history reads (results / artifacts / export) keep their bounded
      // cost; turn windows are sized by the requested number of complete turns.
      const cap = windowed ? 20000 : 120
      const request = {
        address: { kind: 'session', sessionId: id },
        maxMessages: Math.max(1, Math.min(Number.isFinite(requested) && requested > 0 ? Math.trunc(requested) : 200, cap)),
      }
      if (Number.isFinite(Number(beforeSeq))) request.beforeSeq = Math.max(0, Math.trunc(Number(beforeSeq)))
      if (windowed) {
        request.turnWindow = {
          minMessages: Math.max(1, Math.min(Number(turnWindow.minMessages) || 1, request.maxMessages)),
          minTurns: Math.max(1, Math.min(Number(turnWindow.minTurns) || 1, 50)),
        }
      }
      const page = await sc.events(
        request,
        AbortSignal.timeout(20000),
      )
      const records = Array.isArray(page?.records) ? page.records : []
      let events = records
        .map(r => (r && r.type === 'event' ? r.event : r))
        .filter(e => e && typeof e === 'object' && typeof e.type === 'string' && typeof e.seq === 'number')
        .map(e => ({ seq: e.seq, type: e.type, time: e.time, data: e.data }))
      events.sort((a, b) => a.seq - b.seq)
      if (!windowed && events.length > 4000) events = events.slice(-4000)
      return {
        sessionId: id,
        cursor: Number.isFinite(Number(page?.cursor)) ? Number(page.cursor) : (events.length ? events[events.length - 1].seq : 0),
        events,
        hasMore: Boolean(page?.hasMore),
        nextBeforeSeq: events.length ? events[0].seq : null,
      }
    } catch (error) {
      this.logger?.debug?.(`history(${id}) failed: ${error?.message ?? error}`)
      return { sessionId: id, cursor: 0, events: [], hasMore: false, failed: true }
    }
  }

  // ---------------------------------------------------------------- live follow (chunks)

  // ---------------------------------------------------------------- workspace changes (per-turn deliverables)

  /**
   * The `workspace/changes` event only carries its turn; the changed-file summary stays on
   * the host (`ctx.workspaceChanges`, dsh-workspace-changes) until the session is disposed.
   * Relay it by the announcing event's seq — never synthesise it from transcript text.
   */
  async workspaceChangeSummary(sessionId, seq) {
    const wc = svc(this.ctx, 'workspaceChanges')
    if (!wc || typeof wc.summary !== 'function') return null
    try {
      const summary = wc.summary(String(sessionId), Number(seq))
      return summary && typeof summary === 'object' ? summary : null
    } catch (error) {
      this.logger?.debug?.(`workspaceChanges.summary failed: ${error?.message ?? error}`)
      return null
    }
  }

  async workspaceChangeDiff(sessionId, seq, index) {
    const wc = svc(this.ctx, 'workspaceChanges')
    if (!wc || typeof wc.diff !== 'function') return null
    try {
      const diff = await wc.diff(String(sessionId), Number(seq), Number(index), AbortSignal.timeout(15000))
      return diff ?? null
    } catch (error) {
      throw wrapHostError(error)
    }
  }

  ensureFollow(sessionId) {
    const id = String(sessionId ?? '')
    if (!id || this._follows.has(id)) return
    const sc = svc(this.ctx, 'sessionController')
    if (!sc || typeof sc.follow !== 'function') return
    const ac = new AbortController()
    this._follows.set(id, ac)
    const run = async () => {
      try {
        const stream = sc.follow(
          { address: { kind: 'session', sessionId: id }, assistantStream: true, maxMessages: 1 },
          ac.signal,
        )
        for await (const frame of stream) {
          if (ac.signal.aborted) break
          if (frame && frame.type === 'assistant-stream' && frame.frame) {
            this.callbacks.onChunk?.(id, frame.frame)
          }
        }
      } catch (error) {
        if (!ac.signal.aborted) this.logger?.debug?.(`follow(${id}) ended: ${error?.message ?? error}`)
      } finally {
        if (this._follows.get(id) === ac) this._follows.delete(id)
      }
    }
    void run()
  }

  _stopFollow(sessionId) {
    const ac = this._follows.get(String(sessionId))
    if (!ac) return
    try { ac.abort() } catch { /* ignore */ }
    this._follows.delete(String(sessionId))
  }

  // ---------------------------------------------------------------- catalogs

  async models() {
    const mc = svc(this.ctx, 'modelController')
    if (!mc || typeof mc.catalog !== 'function') return { groups: [], default: null, failures: [] }
    try {
      const cat = await mc.catalog()
      return {
        groups: (cat?.groups ?? []).map(g => ({
          id: g.id, name: g.name ?? g.id,
          models: (g.models ?? []).map(m => ({ id: m.id, name: m.name ?? m.id, description: m.description, reasoning: m.reasoning, badge: m.badge })),
        })),
        default: cat?.default ?? null,
        failures: cat?.failures ?? [],
      }
    } catch (error) {
      this.logger?.warn?.(`model catalog failed: ${error?.message ?? error}`)
      return { groups: [], default: null, failures: [] }
    }
  }

  // ---------------------------------------------------------------- schedules (@deepseek-ai/dsh-schedule)

  async schedules({ active, limit, offset } = {}) {
    const s = svc(this.ctx, 'schedule')
    if (!s) return { items: [], shown: 0, total: 0, available: false }
    try {
      let res
      if (typeof s.list === 'function') {
        const req = {}
        if (typeof active === 'boolean') req.active = active
        if (Number.isFinite(Number(limit))) req.limit = Math.max(1, Math.min(Number(limit), 500))
        if (Number.isFinite(Number(offset))) req.offset = Math.max(0, Number(offset))
        res = await s.list(req)
      } else if (typeof s.catalog === 'function') {
        res = { items: await s.catalog() }
      } else {
        return { items: [], shown: 0, total: 0, available: false }
      }
      const items = (res?.items ?? []).map(publicSchedule).filter(e => e.id)
      return {
        items,
        shown: typeof res?.shown === 'number' ? res.shown : items.length,
        total: typeof res?.total === 'number' ? res.total : items.length,
        available: true,
      }
    } catch (error) { throw wrapHostError(error) }
  }

  async runSchedule(id) {
    const s = svc(this.ctx, 'schedule')
    if (!s || typeof s.run !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '宿主未提供定时任务服务')
    try {
      const res = await s.run({ id: String(id) }, AbortSignal.timeout(15000))
      if (res?.code === 'schedule_not_found') throw new GatewayError(404, 'SCHEDULE_NOT_FOUND', '定时任务不存在')
      if (res?.code === 'schedule_execution_pending') throw new GatewayError(409, 'SCHEDULE_EXECUTION_PENDING', '该定时任务正在执行中')
      return { ok: true, schedule: publicSchedule(res) }
    } catch (error) { throw wrapHostError(error) }
  }

  async setScheduleActive(id, active) {
    const s = svc(this.ctx, 'schedule')
    if (!s || typeof s.edit !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '宿主未提供定时任务服务')
    try {
      const res = await s.edit({ id: String(id), action: 'update', patch: { active: Boolean(active) } }, undefined, AbortSignal.timeout(8000))
      if (res?.code === 'schedule_not_found') throw new GatewayError(404, 'SCHEDULE_NOT_FOUND', '定时任务不存在')
      if (res?.code === 'schedule_conflict') throw new GatewayError(409, 'SCHEDULE_CONFLICT', '定时任务已被修改，请刷新后重试')
      return { ok: true, schedule: publicSchedule(res) }
    } catch (error) { throw wrapHostError(error) }
  }

  async deleteSchedule(id) {
    const s = svc(this.ctx, 'schedule')
    if (!s || typeof s.edit !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '宿主未提供定时任务服务')
    try {
      const res = await s.edit({ id: String(id), action: 'delete' }, undefined, AbortSignal.timeout(8000))
      if (res?.code === 'schedule_not_found') throw new GatewayError(404, 'SCHEDULE_NOT_FOUND', '定时任务不存在')
      return { ok: true, deleted: Boolean(res?.deleted ?? true) }
    } catch (error) { throw wrapHostError(error) }
  }

  /** Create a host schedule from the phone form (dsh `ScheduleCreateRequest`). */
  async createSchedule(input = {}) {
    const s = svc(this.ctx, 'schedule')
    if (!s || typeof s.create !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '宿主未提供定时任务创建能力')
    const req = {
      title: String(input.title ?? '').trim(),
      prompt: String(input.prompt ?? '').trim(),
      timing: input.timing,
      ...(input.target !== undefined ? { target: input.target } : {}),
    }
    try {
      const res = await s.create(req, undefined, AbortSignal.timeout(12000))
      if (res?.code === 'schedule_input_invalid') throw new GatewayError(400, 'BAD_REQUEST', '定时任务参数不合法')
      if (res?.code === 'schedule_conflict') throw new GatewayError(409, 'SCHEDULE_CONFLICT', '定时任务已被修改，请刷新后重试')
      return { ok: true, schedule: publicSchedule(res) }
    } catch (error) { throw wrapHostError(error) }
  }

  /** Edit an existing schedule (`ScheduleEditRequest` action:'update', optimistic lock). */
  async updateSchedule(id, patch = {}, expectedUpdatedAt) {
    const s = svc(this.ctx, 'schedule')
    if (!s || typeof s.edit !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '宿主未提供定时任务编辑能力')
    if (expectedUpdatedAt === undefined && patch.expectedUpdatedAt !== undefined) expectedUpdatedAt = patch.expectedUpdatedAt
    const clean = {}
    for (const key of ['title', 'prompt', 'timing', 'target', 'active']) {
      if (patch[key] !== undefined) clean[key] = patch[key]
    }
    const req = { id: String(id), action: 'update', patch: clean }
    if (expectedUpdatedAt !== undefined && expectedUpdatedAt !== null) req.expectedUpdatedAt = expectedUpdatedAt
    try {
      const res = await s.edit(req, undefined, AbortSignal.timeout(10000))
      if (res?.code === 'schedule_not_found') throw new GatewayError(404, 'SCHEDULE_NOT_FOUND', '定时任务不存在')
      if (res?.code === 'schedule_conflict') throw new GatewayError(409, 'SCHEDULE_CONFLICT', '定时任务已被修改，请刷新后重试')
      if (res?.code === 'schedule_input_invalid') throw new GatewayError(400, 'BAD_REQUEST', '定时任务参数不合法')
      return { ok: true, schedule: publicSchedule(res) }
    } catch (error) { throw wrapHostError(error) }
  }

  /** Saved deliveries for one task (newest first), read without activating its target session. */
  async scheduleHistory(id, { limit = 50, before } = {}) {
    const s = svc(this.ctx, 'schedule')
    if (!s || typeof s.history !== 'function') return { id: String(id), records: [], earlierRecordsUnavailable: false, earlierRecordsPruned: false }
    const request = { id: String(id), limit: Math.max(1, Math.min(100, Number(limit) || 50)) }
    if (before !== undefined && before !== null && before !== '') request.before = String(before)
    try {
      return await s.history(request)
    } catch (error) { throw wrapHostError(error) }
  }

  // ---------------------------------------------------------------- plugins (@deepseek-ai/dsh-plugin-manager)
  _pluginManager() {
    const pm = svc(this.ctx, 'pluginManager')
    if (!pm || typeof pm.listBundles !== 'function') {
      throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '当前宿主不支持插件管理（需要 dsh-plugin-manager）')
    }
    return pm
  }

  /**
   * The gateway's HTTP server is mounted by the host's HMR loader, so its request
   * callbacks inherit HMR's AsyncLocalStorage transaction marker. plugin-manager's
   * writes call `hmr.runExclusive()` internally and reject with "HMR transactions
   * cannot be nested" if that marker is still set. Leave the inherited store for the
   * plugin-manager call (the same `executing.exit` HMR itself uses for watcher tasks).
   */
  _outsideHmr(fn) {
    const hmr = svc(this.ctx, 'hmr')
    const als = hmr?.executing
    if (als && typeof als.exit === 'function' && typeof als.getStore === 'function' && als.getStore()) {
      return als.exit(fn)
    }
    return fn()
  }

  /** List profile/installation bundles and their live enablement. */
  async pluginBundles() {
    const pm = this._pluginManager()
    try {
      const bundles = await pm.listBundles({})
      return Array.isArray(bundles) ? bundles : []
    } catch (error) { throw wrapHostError(error) }
  }

  /** Enable/disable one bundle layer (persists in the profile, HMR applies it live). */
  async setPluginEnabled(name, enabled) {
    const pm = this._pluginManager()
    if (typeof pm.setBundleEnabled !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '宿主插件管理不支持开关')
    try {
      return await this._outsideHmr(() => pm.setBundleEnabled(String(name), Boolean(enabled)))
    } catch (error) { throw wrapHostError(error) }
  }

  /** Inspect an install spec (package name/version, git address, tarball, local path) before installing. */
  async inspectPlugin(spec) {
    const pm = this._pluginManager()
    if (typeof pm.inspect !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '宿主插件管理不支持安装前检查')
    try {
      return await pm.inspect(String(spec), {})
    } catch (error) { throw wrapHostError(error) }
  }

  /** Install a bundle via the host's pnpm-backed plugin manager and enable it by default. */
  async installPlugin(spec) {
    const pm = this._pluginManager()
    if (typeof pm.installBundle !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '宿主插件管理不支持安装')
    try {
      return await this._outsideHmr(() => pm.installBundle(String(spec), { enabled: true }))
    } catch (error) { throw wrapHostError(error) }
  }

  /**
   * Answer a timed/continued user question through the Host's authenticated owner path.
   * Legacy blocking questions are answered by QuestionBroker resolving the waterfall; only
   * questions that outlived their live wait (`userQuestions` projection `continued`) take
   * this RPC branch.
   */
  async answerContinuedQuestion(sessionId, callId, answer) {
    const uq = svc(this.ctx, 'userQuestions')
    if (!uq || typeof uq.answer !== 'function') {
      throw new GatewayError(409, 'QUESTIONS_UNAVAILABLE', '当前宿主不支持继续回答已超时的问题')
    }
    const agent = await this._agentFor(sessionId)
    if (!agent) return false
    try {
      return Boolean(await uq.answer(agent, callId, answer))
    } catch (error) {
      const code = String(error?.code ?? '')
      if (code === 'BAD_ANSWER') throw badRequest(String(error.message ?? '回答格式不正确'))
      if (code === 'REPLY_QUEUED') throw conflict('QUESTION_REPLY_QUEUED', '已有一条回答正在等待处理')
      throw wrapHostError(error)
    }
  }

  async _agentFor(sessionId) {
    try {
      const agents = svc(this.ctx, 'agents')
      const live = agents?.get?.(sessionId)
      if (live) return live
      const sc = svc(this.ctx, 'sessionController')
      if (sc && typeof sc.resolveAgent === 'function') {
        // Host `sessionController.resolveAgent(sessionId)` resolves the live Agent directly
        // (and throws session/not-found when it cannot be revived); tolerate a `{agent}`
        // wrapper as well so older/newer host builds both work.
        const result = await sc.resolveAgent(String(sessionId))
        if (result && typeof result === 'object') {
          if (result.agent && typeof result.agent === 'object') return result.agent
          if (result.session || result.inbox) return result
        }
      }
      return null
    } catch { return null }
  }

  async commands(sessionId) {
    const cmds = svc(this.ctx, 'commands')
    if (!cmds || typeof cmds.list !== 'function') return []
    const agent = await this._agentFor(sessionId)
    if (!agent) return []
    try {
      const list = cmds.list(agent) ?? []
      return list.map(c => ({
        name: String(c.name ?? ''),
        description: String(c.description ?? ''),
        argHint: c.input?.hint ?? c.input?.placeholder ?? c.input?.usage ?? (typeof c.input === 'string' ? c.input : undefined),
        source: c.definitionId ? 'plugin' : 'builtin',
      })).filter(c => c.name)
    } catch (error) {
      this.logger?.debug?.(`commands failed: ${error?.message ?? error}`)
      return []
    }
  }

  async skills(sessionId) {
    const catalog = svc(this.ctx, 'sessionSkillCatalog')
    if (!catalog || typeof catalog.list !== 'function') return []
    try {
      const res = await catalog.list({ sessionId: String(sessionId) }, AbortSignal.timeout(5000))
      const list = Array.isArray(res) ? res : (res?.skills ?? [])
      return (Array.isArray(list) ? list : []).map(s => ({
        name: String(s.name ?? s.id ?? ''),
        description: String(s.description ?? s.summary ?? ''),
      })).filter(s => s.name)
    } catch (error) {
      this.logger?.debug?.(`skills failed: ${error?.message ?? error}`)
      return []
    }
  }

  async jobs(sessionId) {
    const jc = svc(this.ctx, 'jobController')
    if (!jc || typeof jc.list !== 'function') return []
    const ac = new AbortController()
    const timer = setTimeout(() => ac.abort(), 3000)
    try {
      for await (const frame of jc.list({ sessionId: String(sessionId) }, ac.signal)) {
        if (frame && frame.type === 'rows') return (frame.jobs ?? []).map(publicJob)
      }
      return []
    } catch (error) {
      if (!ac.signal.aborted) this.logger?.debug?.(`jobs failed: ${error?.message ?? error}`)
      return []
    } finally {
      clearTimeout(timer)
    }
  }

  async cancelJob(sessionId, jobId) {
    const jc = svc(this.ctx, 'jobController')
    if (!jc || typeof jc.kill !== 'function') throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主 jobController 不可用')
    try {
      const res = await jc.kill({ sessionId: String(sessionId), jobId: String(jobId) })
      return { outcome: res?.outcome ?? 'requested' }
    } catch (error) { throw wrapHostError(error) }
  }

  async terminals(sessionId) {
    const tc = svc(this.ctx, 'terminalController')
    if (!tc || typeof tc.list !== 'function') return []
    try {
      const list = (await Promise.resolve(tc.list(String(sessionId)))) ?? []
      return (Array.isArray(list) ? list : []).map(t => ({
        id: String(t.id),
        title: String(t.title ?? '终端'),
        state: String(t.state ?? 'running'),
        exitCode: t.exitCode ?? null,
        cwd: t.cwd ?? undefined,
        cols: t.cols ?? undefined,
        rows: t.rows ?? undefined,
        origin: t.origin ?? undefined,
        shell: t.shell?.name ?? undefined,
      }))
    } catch { return [] }
  }

  async terminalOutput(sessionId, terminalId) {
    const tc = svc(this.ctx, 'terminalController')
    if (!tc || typeof tc.readScreen !== 'function') throw notFound('TERMINAL_NOT_FOUND', '当前宿主不支持读取终端输出')
    const agent = await this._agentFor(sessionId)
    if (!agent) throw notFound('TERMINAL_NOT_FOUND', '会话未激活，无法读取终端输出')
    try {
      const page = await tc.readScreen(agent, String(terminalId), { offset: 0, count: 400, maxBytes: 65536 })
      return {
        terminalId: String(terminalId),
        terminal: String(terminalId),
        output: String(page?.text ?? ''),
        totalLines: page?.totalLines ?? null,
        truncated: Boolean(page?.truncated),
      }
    } catch (error) {
      throw notFound('TERMINAL_NOT_FOUND', error?.message ? String(error.message) : '终端不存在或已关闭')
    }
  }

  async overview() {
    let model = null
    try {
      const adm = svc(this.ctx, 'agentDefaultModel')
      const sel = typeof adm?.currentSelection === 'function' ? adm.currentSelection() : null
      if (sel?.provider && sel?.model) model = { provider: sel.provider, model: sel.model }
    } catch { /* ignore */ }
    return {
      hostName: this._hostName,
      dshVersion: this._dshVersion,
      pluginsCount: null,
      connectors: [],
      model,
    }
  }

  // ---------------------------------------------------------------- approval mode (v3)

  // ---------------------------------------------------------------- phone settings (whitelisted writes)

  /**
   * Resolve one whitelisted settings namespace through the host's own settings remote.
   * Only the two namespaces this bridge writes (`permission`, `agent-default-model`) can
   * ever pass through here; provider credentials and arbitrary settings stay unreachable.
   */
  async _writableSettingsNamespace(ns) {
    const sc = svc(this.ctx, 'settingsController')
    if (!sc || typeof sc.describe !== 'function' || typeof sc.mutate !== 'function') {
      throw conflict('SETTINGS_UNSUPPORTED', '当前宿主不支持写入设置')
    }
    const snapshot = await sc.describe()
    if (snapshot?.writable === false) throw conflict('SETTINGS_READONLY', '当前宿主设置为只读')
    const entry = (snapshot?.namespaces ?? []).find(n => n && n.ns === ns)
    if (!entry) throw conflict('SETTINGS_UNSUPPORTED', `当前宿主未加载 ${ns} 设置`)
    return { controller: sc, entry }
  }

  _settingsWriteError(error, fallback) {
    if (error instanceof GatewayError) return error
    const code = String(error?.code ?? '')
    const message = String(error?.message ?? fallback)
    if (/conflict/i.test(code)) {
      return new GatewayError(409, 'SETTINGS_CONFLICT', '设置已被其它端修改，请刷新后重试')
    }
    if (/readonly|read-only|writable/i.test(code) || /只读|readonly/i.test(message)) {
      return new GatewayError(409, 'SETTINGS_READONLY', '当前宿主设置为只读')
    }
    if (/rejected|invalid|schema|bad-request/i.test(code)) {
      return new GatewayError(400, 'SETTINGS_REJECTED', message || fallback)
    }
    const mapped = wrapHostError(error)
    if (mapped.status >= 500) return new GatewayError(409, 'SETTINGS_REJECTED', message || fallback)
    return mapped
  }

  /**
   * Run a config-editor write outside any inherited HMR AsyncLocalStorage context.
   *
   * The gateway plugin's HTTP server can be created from inside an HMR transaction (for
   * example while the profile is reloading); Node then propagates that "executing=true"
   * context into request handlers. ConfigEditor.edit enters `hmr.runExclusive`, which
   * rejects nested transactions. Exiting the inherited context first lets the real
   * settings write open its own HMR transaction, exactly like the desktop settings UI.
   */
  async _outsideInheritedHmr(fn) {
    const hmr = svc(this.ctx, 'hmr')
    const store = hmr?.executing
    if (store && typeof store.getStore === 'function' && typeof store.exit === 'function' && store.getStore()) {
      return store.exit(fn)
    }
    return fn()
  }

  /**
   * Change the host's default permission preset for future sessions (`permission.defaultPreset`).
   * This is the same settings mutation dsh's own General → Session preferences row performs;
   * it never touches existing sessions. `auto` is intentionally not a legal default.
   */
  async setDefaultPermissionPreset(preset) {
    if (typeof preset !== 'string' || !preset) throw badRequest('缺少 preset')
    const catalog = this.permissionCatalog()
    if (!catalog || !catalog.defaultOptions.some(o => o.value === preset)) {
      throw new GatewayError(400, 'SETTINGS_INVALID', '该权限预设不能设为新会话默认')
    }
    const { controller, entry } = await this._writableSettingsNamespace('permission')
    try {
      await this._outsideInheritedHmr(() => controller.mutate(
        'permission', [{ op: 'set', path: ['defaultPreset'], value: preset }], entry.revision))
    } catch (error) {
      throw this._settingsWriteError(error, '宿主拒绝了默认权限设置')
    }
    // The volatile config field may publish through a live/HMR update; give the catalog a
    // short chance to reflect the write before reporting. The requested value is authoritative.
    let next = this.permissionCatalog()
    for (let i = 0; i < 12 && next?.defaultPreset !== preset; i += 1) {
      await new Promise(resolve => setTimeout(resolve, 100))
      next = this.permissionCatalog()
    }
    return { defaultPreset: preset, hostDefaultPreset: next?.defaultPreset ?? preset }
  }

  /**
   * Change the host default model for future sessions through `agentDefaultModel.saveSelection`.
   * Only models present in the live model catalog are accepted, so the phone cannot write an
   * arbitrary provider/model string. Existing sessions keep their own selected model.
   */
  async setDefaultModel({ provider, model, reasoningEffort } = {}) {
    const p = String(provider ?? '').trim()
    const m = String(model ?? '').trim()
    if (!p || !m) throw badRequest('缺少 provider/model')
    const effort = reasoningEffort === undefined || reasoningEffort === null ? '' : String(reasoningEffort).trim()
    const mc = svc(this.ctx, 'modelController')
    if (!mc || typeof mc.catalog !== 'function') {
      throw conflict('SETTINGS_UNSUPPORTED', '当前宿主模型目录不可用')
    }
    let found = null
    let groupName = ''
    try {
      const cat = await mc.catalog()
      for (const g of cat?.groups ?? []) {
        for (const item of g.models ?? []) {
          if (g.id === p && item.id === m) { found = item; groupName = g.name ?? g.id; break }
        }
        if (found) break
      }
    } catch (error) {
      throw wrapHostError(error)
    }
    if (!found) throw new GatewayError(400, 'MODEL_UNKNOWN', `模型目录中不存在 ${p}/${m}`)
    if (effort) {
      const raw = found.reasoning?.efforts
      const allowed = Array.isArray(raw)
        ? raw.map(e => typeof e === 'string' ? e : String(e?.id ?? e?.value ?? ''))
        : []
      if (allowed.length > 0 && !allowed.includes(effort)) {
        throw new GatewayError(400, 'MODEL_EFFORT_UNKNOWN', `模型 ${m} 不支持推理强度 ${effort}`)
      }
    }
    const adm = svc(this.ctx, 'agentDefaultModel')
    if (!adm || typeof adm.saveSelection !== 'function') {
      throw conflict('SETTINGS_UNSUPPORTED', '当前宿主不支持修改默认模型')
    }
    const selection = { provider: p, model: m, ...(effort ? { reasoningEffort: effort } : {}) }
    try {
      await this._outsideInheritedHmr(() => adm.saveSelection(selection))
    } catch (error) {
      throw this._settingsWriteError(error, '宿主拒绝了默认模型设置')
    }
    return { model: selection, providerName: groupName }
  }

  /** The host's live permission-preset catalog, exactly as dsh's own composer reads it. */
  permissionCatalog() {
    const pp = svc(this.ctx, 'permissionPresets')
    if (!pp || typeof pp.catalog !== 'function') return null
    let cat
    try { cat = pp.catalog() } catch { return null }
    const norm = (o) => {
      const value = this._optionValue(o)
      if (typeof value !== 'string' || !value) return null
      return {
        value,
        name: typeof o?.name === 'string' && o.name ? o.name : value,
        ...(typeof o?.description === 'string' && o.description ? { description: o.description } : {}),
      }
    }
    const options = (Array.isArray(cat?.options) ? cat.options : []).map(norm).filter(Boolean)
    const defaultOptions = (Array.isArray(cat?.defaultOptions) ? cat.defaultOptions : []).map(norm).filter(Boolean)
    return {
      options,
      defaultOptions,
      defaultPreset: typeof cat?.defaultPreset === 'string' ? cat.defaultPreset : '',
    }
  }

  hasPermissionPresets() {
    return Boolean(this.permissionCatalog()?.options?.length)
  }

  async setPermissionPreset(sessionId, preset) {
    const pp = svc(this.ctx, 'permissionPresets')
    if (!pp || typeof pp.setPreset !== 'function') throw conflict('PERMISSION_UNSUPPORTED', '当前宿主不支持切换权限预设')
    const id = String(sessionId)
    const cat = this.permissionCatalog()
    if (!cat || !cat.options.some(o => o.value === preset)) {
      throw new GatewayError(400, 'PERMISSION_PRESET_UNKNOWN', `未知的权限预设: ${preset}`)
    }
    // setPreset only accepts a live Session: resolve/resume a cold one first (same as setMode).
    const agent = await this._agentFor(id)
    if (!agent) throw conflict('PERMISSION_UNSUPPORTED', '会话尚未激活，暂时无法切换权限（先发一条消息即可）')
    try {
      const result = await pp.setPreset({ sessionId: id, preset })
      this._override(id, { preset })
      return typeof result?.currentValue === 'string' ? result.currentValue : preset
    } catch (error) {
      if (error?.code === 'gateway/bad-request') throw conflict('PERMISSION_UNSUPPORTED', String(error.message ?? '宿主拒绝切换'))
      throw wrapHostError(error)
    }
  }

  canSetMode() {
    const pp = svc(this.ctx, 'permissionPresets')
    if (!pp || typeof pp.setPreset !== 'function' || typeof pp.catalog !== 'function') return false
    try {
      const cat = pp.catalog()
      const options = Array.isArray(cat?.options) ? cat.options : []
      return options.some(o => (o?.value ?? o?.id ?? o?.name) === 'auto')
    } catch { return false }
  }

  _optionValue(option) {
    return option?.value ?? option?.id ?? option?.name
  }

  async setMode(sessionId, policy) {
    if (policy !== 'ask' && policy !== 'auto') throw badRequest('policy 只能是 ask 或 auto')
    const pp = svc(this.ctx, 'permissionPresets')
    if (!pp || typeof pp.setPreset !== 'function') throw conflict('MODE_UNSUPPORTED', '当前宿主不支持切换免确认模式')
    const id = String(sessionId)
    // setPreset requires a live Session: resolve/resume a cold one first.
    const agent = await this._agentFor(id)
    if (!agent) throw conflict('MODE_UNSUPPORTED', '会话尚未激活，暂时无法切换免确认模式（先发一条消息即可）')
    let preset = 'auto'
    if (policy === 'ask') {
      let cat = null
      try { cat = pp.catalog() } catch { /* ignore */ }
      const options = (cat?.options ?? []).map(o => this._optionValue(o)).filter(v => typeof v === 'string')
      const preferred = typeof cat?.defaultPreset === 'string' && cat.defaultPreset !== 'auto' ? cat.defaultPreset : null
      preset = preferred ?? options.find(v => v !== 'auto') ?? 'workspace-write'
    }
    try {
      await pp.setPreset({ sessionId: id, preset })
    } catch (error) {
      if (error?.code === 'gateway/bad-request') throw conflict('MODE_UNSUPPORTED', String(error.message ?? '宿主拒绝切换'))
      throw wrapHostError(error)
    }
    this._override(id, { preset })
    const session = await this.getSession(id)
    this._emitSessionChange(id)
    this.callbacks.onSessionsChanged?.()
    if (session) return session
    throw conflict('MODE_UNSUPPORTED', '会话不存在')
  }
}
