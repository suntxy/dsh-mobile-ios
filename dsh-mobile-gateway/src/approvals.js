import { randomId, truncateText } from './util.js'
import { GatewayError, conflict, notFound } from './errors.js'

const DECISION_HISTORY_LIMIT = 500
const MAX_PENDING = 32

/**
 * Phone-side approval answerer.
 *
 * Real host: installed with ctx.on('approval/request', handler, { prepend: true }) so the
 * gateway sits in front of the desktop client answerer. Mock host: the mock runtime calls
 * `handle()` directly before "executing" a tool.
 *
 * Resolution paths for one pending approval:
 *  - phone decision (allow / deny / allow_session) -> resolves the host waterfall
 *  - request signal aborted / session cancelled   -> 'cancelled'
 *  - every approver socket disappeared            -> delegate to `next()` (desktop answers)
 */
export class ApprovalBroker {
  constructor({ bridge, hub, store, config, logger, onSessionChanged }) {
    this.bridge = bridge
    this.hub = hub
    this.store = store
    this.config = config
    this.logger = logger
    this.onSessionChanged = onSessionChanged ?? (() => {})
    this.pending = new Map()       // aid -> record
    this.pendingBySession = new Map() // sessionId -> Set(aid)
    this.decisions = new Map()     // aid -> decision record
    this.autoAllow = new Map()     // sessionId -> { at, by, source }
    if (this.hub) {
      this.hub.onClientRemoved = () => { this._onApproverTopologyChanged() }
    }
  }

  hasAutoAllow(sessionId) {
    return this.autoAllow.has(sessionId)
  }

  clearAutoAllow(sessionId) {
    this.autoAllow.delete(sessionId)
  }

  /** Snapshot of pending approvals for WS snapshot / REST. */
  listPending(sessionId) {
    const out = []
    for (const rec of this.pending.values()) {
      if (sessionId && rec.sessionId !== sessionId) continue
      out.push(this.publicApproval(rec))
    }
    return out
  }

  publicApproval(rec) {
    return {
      aid: rec.aid,
      sessionId: rec.sessionId,
      tool: rec.tool,
      callId: rec.callId ?? null,
      command: rec.command ?? null,
      risk: rec.risk ?? null,
      reason: rec.reason ?? null,
      policy: 'ask',
      createdAt: rec.createdAt,
      expiresAt: null,
    }
  }

  /**
   * Entry used by the real host hook. Returns a closed ApprovalOutcome or calls next().
   */
  async handleHostRequest(request, next) {
    const sessionId = request?.agent?.session?.id
    if (!sessionId) return next()
    const tool = request.toolName ?? 'tool'
    const callId = request.callId
    let command
    try { command = this.bridge.recentToolCommand?.(sessionId, callId) } catch { /* ignore */ }
    try {
      return await this.handle({
        sessionId: String(sessionId),
        tool,
        callId,
        command,
        reason: request.reason,
        signal: request.signal,
        next,
      })
    } catch (error) {
      this.logger?.warn?.(`approval bridge error: ${error?.message ?? error}`)
      return next()
    }
  }

  /**
   * Core approval handling. Returns one of:
   * 'allowed-once' | 'rejected' | 'cancelled' | 'unavailable' | (result of next()).
   */
  async handle(input) {
    const { sessionId, tool, callId, reason, signal } = input
    const command = input.command
    const next = typeof input.next === 'function' ? input.next : async () => 'unavailable'

    if (this.autoAllow.has(sessionId)) {
      const rec = this.autoAllow.get(sessionId)
      await this.audit({
        action: 'auto-allow', decision: 'auto-allow', source: rec.source ?? 'allow-session',
        sessionId, tool, command,
      })
      return 'allowed-once'
    }

    let session = null
    try { session = await this.bridge.getSession(sessionId) } catch { /* ignore */ }
    const hostAuto = session?.hostApprovalPolicy === 'auto'
    const approvers = this.hub ? this.hub.approverClients() : []

    if (hostAuto) {
      // Behind the host's auto mode the desktop answers any escalated approval; the phone
      // only takes over for devices that explicitly opted out of following the host.
      const askDevices = this.config.approvalFollowHost === false
        ? approvers
        : approvers.filter(c => c.device?.permissions && !c.device.permissions.readOnly && c.device.permissions.followHost === false)
      if (askDevices.length === 0) return next()
      return this._claim({ ...input, sessionId, tool, callId, reason, command, signal }, next, new Set(askDevices.map(c => c.id)))
    }
    if (approvers.length === 0) return next()
    return this._claim({ ...input, sessionId, tool, callId, reason, command, signal }, next)
  }

  async _claim(input, next, onlyClients) {
    const { sessionId, tool, callId, reason, signal } = input
    if (signal?.aborted) return 'cancelled'
    if (this.pending.size >= MAX_PENDING) {
      this.logger?.warn?.('approval queue full; delegating to next answerer')
      return next()
    }
    const aid = randomId('ap_', 8)
    const rec = {
      aid,
      sessionId,
      tool: String(tool ?? 'tool'),
      callId: callId ?? null,
      command: input.command ? truncateText(String(input.command), 500) : null,
      risk: input.risk ?? this.riskOf(tool, input.command),
      reason: reason ? truncateText(String(reason), 300) : null,
      createdAt: Date.now(),
      signal,
      resolve: null,
      onlyClients,
    }
    const wait = new Promise((resolve) => { rec.resolve = resolve })
    this.pending.set(aid, rec)
    if (!this.pendingBySession.has(sessionId)) this.pendingBySession.set(sessionId, new Set())
    this.pendingBySession.get(sessionId).add(aid)

    const cleanup = () => {
      this.pending.delete(aid)
      const set = this.pendingBySession.get(sessionId)
      if (set) {
        set.delete(aid)
        if (set.size === 0) this.pendingBySession.delete(sessionId)
      }
    }
    const onAbort = () => {
      if (!this.pending.has(aid)) return
      cleanup()
      this.decisions.set(aid, { aid, sessionId, decision: 'cancelled', outcome: 'cancelled', decidedAt: Date.now(), by: 'host' })
      this._trimDecisions()
      rec.resolve({ kind: 'abort' })
      this.hub?.publish('approval_resolved', {
        approval: { aid, sessionId, tool: rec.tool, callId: rec.callId },
        decision: 'cancelled', outcome: 'cancelled', by: 'host',
      }, { sessionId, scope: 'all' })
    }
    if (signal) {
      if (signal.aborted) return 'cancelled'
      signal.addEventListener('abort', onAbort, { once: true })
    }

    const only = onlyClients && onlyClients.size ? onlyClients : undefined
    this.hub?.publish('approval', { approval: this.publicApproval(rec) }, { sessionId, scope: 'all', onlyClients: only })
    this.logger?.info?.(`approval asked aid=${aid} tool=${rec.tool} session=${sessionId}`)

    const result = await wait
    signal?.removeEventListener('abort', onAbort)
    if (result.kind === 'decision') {
      if (result.decision === 'allow') return 'allowed-once'
      if (result.decision === 'allow_session') return 'allowed-once'
      return 'rejected'
    }
    if (result.kind === 'abort') return 'cancelled'
    // delegate: let the desktop answerer take over
    return next()
  }

  /**
   * Record a phone decision. Idempotent: repeating the same or a competing decision returns
   * the first recorded result with alreadyDecided=true and never re-executes anything.
   */
  async decide(aid, decision, { deviceId, source } = {}) {
    if (!['allow', 'deny', 'allow_session'].includes(decision)) {
      throw new GatewayError(400, 'BAD_REQUEST', 'decision 只能是 allow / deny / allow_session')
    }
    const existing = this.decisions.get(aid)
    if (existing) return { ...existing, alreadyDecided: true }
    const rec = this.pending.get(aid)
    if (!rec) throw notFound('APPROVAL_NOT_FOUND', '该确认请求不存在或已结束')
    const outcome = decision === 'deny' ? 'rejected' : 'allowed-once'
    const record = {
      aid, sessionId: rec.sessionId, tool: rec.tool, decision, outcome,
      decidedAt: Date.now(), by: deviceId ?? null,
    }
    // Mutate state synchronously before any await so concurrent requests are idempotent.
    this.pending.delete(aid)
    const set = this.pendingBySession.get(rec.sessionId)
    if (set) {
      set.delete(aid)
      if (set.size === 0) this.pendingBySession.delete(rec.sessionId)
    }
    this.decisions.set(aid, record)
    this._trimDecisions()

    if (decision === 'allow_session') {
      this.autoAllow.set(rec.sessionId, { at: Date.now(), by: deviceId ?? null, source: decision === 'allow_session' && (!source || source === 'phone') ? 'allow-session' : (source ?? 'allow-session') })
    }

    this.hub?.publish('approval_resolved', {
      approval: { aid, sessionId: rec.sessionId, tool: rec.tool, callId: rec.callId },
      decision, outcome, by: deviceId ?? null,
    }, { sessionId: rec.sessionId, scope: 'all' })

    await this.audit({
      action: decision === 'allow' ? 'allow' : decision === 'deny' ? 'deny' : 'allow-session',
      decision, sessionId: rec.sessionId, tool: rec.tool, command: rec.command ?? undefined,
      source: source ?? 'phone', deviceId: deviceId ?? undefined,
    })

    // Wake the host tool call.
    rec.resolve({ kind: 'decision', decision })

    // "本次会话允许" + device allowed to toggle -> also ask host to persist auto preset.
    if (decision === 'allow_session') {
      try {
        const device = deviceId ? this.store.getDevice(deviceId) : null
        if (device?.permissions?.allowToggleAuto && !device.permissions.readOnly && this.bridge.canSetMode()) {
          const session = await this.bridge.setMode(rec.sessionId, 'auto')
          this.onSessionChanged?.(session)
        } else {
          const session = await this.bridge.getSession(rec.sessionId)
          if (session) this.onSessionChanged?.(session)
        }
      } catch (error) {
        // Host refused to persist auto; gateway-level auto-allow still holds for this session.
        this.logger?.warn?.(`allow_session host persistence skipped: ${error?.message ?? error}`)
        try {
          const session = await this.bridge.getSession(rec.sessionId)
          if (session) this.onSessionChanged?.(session)
        } catch { /* ignore */ }
      }
    }
    return { ...record, alreadyDecided: false }
  }

  /** Resolve every pending approval of a session (used by POST /mode auto). */
  async autoApproveSession(sessionId, { deviceId, source = 'mode-toggle' } = {}) {
    this.autoAllow.set(sessionId, { at: Date.now(), by: deviceId ?? null, source })
    const set = this.pendingBySession.get(sessionId)
    const aids = set ? [...set] : []
    const results = []
    for (const aid of aids) {
      try {
        const res = await this.decide(aid, 'allow_session', { deviceId, source })
        results.push(res)
      } catch (error) {
        this.logger?.warn?.(`autoApproveSession ${aid}: ${error?.message ?? error}`)
      }
    }
    // audit a mode-toggle auto-allow line (decide already audits allow-session per item)
    await this.audit({ action: 'mode', decision: 'auto', source, sessionId, deviceId: deviceId ?? undefined, tool: undefined })
    return results
  }

  /** Cancel every pending approval of a session (session cancelled / turn ended abruptly). */
  cancelSession(sessionId) {
    const set = this.pendingBySession.get(sessionId)
    if (!set) return
    for (const aid of [...set]) {
      const rec = this.pending.get(aid)
      if (!rec) continue
      this.pending.delete(aid)
      this.decisions.set(aid, { aid, sessionId, decision: 'cancelled', outcome: 'cancelled', decidedAt: Date.now(), by: 'host' })
      this._trimDecisions()
      rec.resolve({ kind: 'abort' })
      this.hub?.publish('approval_resolved', {
        approval: { aid, sessionId, tool: rec.tool, callId: rec.callId },
        decision: 'cancelled', outcome: 'cancelled', by: 'host',
      }, { sessionId, scope: 'all' })
    }
    this.pendingBySession.delete(sessionId)
    this._trimDecisions()
  }

  async auditAutoAllow({ sessionId, tool, command, source = 'host-auto' }) {
    await this.audit({ action: 'auto-allow', decision: 'auto-allow', source, sessionId, tool, command })
  }

  _onApproverTopologyChanged() {
    if (!this.config.approvalDelegateOnDisconnect) return
    const approvers = this.hub ? this.hub.approverClients() : []
    const connectedIds = new Set(approvers.map(c => c.id))
    for (const rec of [...this.pending.values()]) {
      const targets = rec.onlyClients ?? connectedIds
      let anyLeft = false
      for (const id of targets) if (connectedIds.has(id)) { anyLeft = true; break }
      if (anyLeft) continue
      // No approver socket remains for this request -> delegate to desktop answerer.
      this.pending.delete(rec.aid)
      const set = this.pendingBySession.get(rec.sessionId)
      if (set) {
        set.delete(rec.aid)
        if (set.size === 0) this.pendingBySession.delete(rec.sessionId)
      }
      rec.resolve({ kind: 'delegate' })
      this.hub?.publish('approval_resolved', {
        approval: { aid: rec.aid, sessionId: rec.sessionId, tool: rec.tool, callId: rec.callId },
        decision: 'delegated', outcome: 'delegated', by: 'gateway',
      }, { sessionId: rec.sessionId, scope: 'all' })
    }
  }

  _trimDecisions() {
    while (this.decisions.size > DECISION_HISTORY_LIMIT) {
      const first = this.decisions.keys().next().value
      this.decisions.delete(first)
    }
  }

  riskOf(tool, command) {
    const name = String(tool ?? '').toLowerCase()
    const cmd = String(command ?? '')
    if (name === 'bash' || name === 'shell' || name === 'execute' || name === 'run_command') {
      if (/\brm\b|\bgit\s+reset|\bgit\s+clean|drop\s+table|\bkill\b|shutdown|\bmv\b/i.test(cmd)) return '写操作 · 不可逆'
      return '执行命令'
    }
    if (/write|edit|patch|delete|remove|move|rename/.test(name)) return '写文件'
    return '只读或外部操作'
  }

  async audit({ action, decision, source, sessionId, tool, command, deviceId }) {
    try {
      await this.store.appendActivity({
        action,
        decision,
        source,
        sessionId,
        ...(tool ? { tool: truncateText(String(tool), 48) } : {}),
        ...(command ? { command: truncateText(String(command), 160) } : {}),
        ...(deviceId ? { deviceId } : {}),
      })
    } catch { /* logging must never break approvals */ }
  }
}

export { conflict }
