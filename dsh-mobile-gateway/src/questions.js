import { randomId, truncateText } from './util.js'
import { GatewayError, badRequest, notFound } from './errors.js'
import { effectivePermissions } from './store.js'

const MAX_PENDING = 32
const DEFAULT_FALLBACK_GRACE_MS = 8000

/** Host canonical recommendation suffix: `(Recommended)` / `(推荐)` is display-only. */
const RECOMMENDED_SUFFIX = /\s*(?:\((?:recommended|推荐)\)|（(?:recommended|推荐)）)\s*$/i

export function canonicalOptionLabel(label) {
  const raw = String(label ?? '')
  const stripped = raw.replace(RECOMMENDED_SUFFIX, '').trim()
  return stripped || raw.trim()
}

function isQuestionTimeout(reason) {
  if (!reason || typeof reason !== 'object') return false
  if (reason.code === 'ASK_TIMED_OUT') return true
  return reason.name === 'UserQuestionError' && /timed out/i.test(String(reason.message ?? ''))
}

/**
 * Phone-side `ask_user_question` / plan-review answerer.
 *
 * Real host: install the `user-questions/request` waterfall ahead of the desktop answerer.
 * The host expects an `AskUserQuestionAnswer`: `{ answers: [{ id, selected[], custom? }] }`
 * with exactly one entry per question id. Plan review is the same request with no separate
 * event: `questions[0].intent.kind === 'plan-review'` (detail = plan markdown).
 *
 * Mobile durability:
 * - A paired, eligible phone is enough to claim the request even while its WebSocket is
 *   offline (backgrounded / temporarily disconnected). The pending question is then kept in
 *   the gateway and delivered in the next `snapshot.pendingQuestions` / REST list.
 * - For blocking (legacy) requests the desktop answerer runs as a fallback: immediately when
 *   no phone is online, or after a short grace period when a phone is online. Whichever surface
 *   answers first settles the question; the phone receives `question_resolved` if desktop won.
 * - For a timed `ask_user_question` (`wait.timed`), an expired foreground wait does not discard
 *   the question: it flips to `continued` and a late phone answer is steered into the Host via
 *   `ctx.userQuestions.answer(agent, callId, batch)`.
 * - Mock host: `ask()` is called from the scripted turn; answering resolves the same promise.
 */
export class QuestionBroker {
  constructor({ hub, logger, store, answerContinued, onChanged, fallbackGraceMs } = {}) {
    this.hub = hub
    this.logger = logger
    this.store = store
    this.answerContinued = typeof answerContinued === 'function' ? answerContinued : null
    this.onChanged = typeof onChanged === 'function' ? onChanged : null
    this.fallbackGraceMs = Number.isFinite(fallbackGraceMs) ? Math.max(0, fallbackGraceMs) : DEFAULT_FALLBACK_GRACE_MS
    this.pending = new Map() // qid -> record
    this.pendingBySession = new Map()
    if (this.hub) {
      const priorRemoved = this.hub.onClientRemoved
      this.hub.onClientRemoved = (...args) => {
        try { priorRemoved?.(...args) } catch { /* ignore */ }
        this._onClientsChanged()
      }
    }
  }

  _changed() {
    try { this.onChanged?.() } catch { /* ignore */ }
  }

  _eligibleClients() {
    if (!this.hub?.clients) return []
    const out = []
    for (const client of this.hub.clients.values()) {
      const perms = effectivePermissions(client.device?.permissions ?? {})
      if (perms.allowInput && !perms.readOnly) out.push(client)
    }
    return out
  }

  /** Paired devices allowed to answer, regardless of whether their socket is online right now. */
  _eligibleDevices() {
    if (!this.store || typeof this.store.listDevices !== 'function') return []
    try {
      return this.store.listDevices().filter((device) => {
        const perms = effectivePermissions(device?.permissions ?? {})
        return perms.allowInput && !perms.readOnly
      })
    } catch {
      return []
    }
  }

  _onClientsChanged() {
    if (this._eligibleClients().length > 0) return
    for (const rec of [...this.pending.values()]) {
      if (typeof rec.onClientsDown === 'function') {
        try { rec.onClientsDown() } catch { /* ignore */ }
        continue
      }
      // Mock / direct `ask()` records keep the historical behaviour: hand the ask back to
      // the caller when no phone is left to answer it.
      if (rec.direct) this._delegate(rec.qid)
    }
  }

  listPending(sessionId) {
    const out = []
    for (const rec of this.pending.values()) {
      if (sessionId && rec.sessionId !== String(sessionId)) continue
      out.push(this.publicQuestion(rec))
    }
    return out
  }

  publicQuestion(rec) {
    return {
      qid: rec.qid,
      sessionId: rec.sessionId,
      callId: rec.callId ?? null,
      questions: rec.questions,
      state: rec.state ?? 'open',
      createdAt: rec.createdAt,
    }
  }

  _normalizeQuestions(questions) {
    return (Array.isArray(questions) ? questions : []).slice(0, 12).map((q, i) => {
      const row = q && typeof q === 'object' ? q : {}
      const opts = (Array.isArray(row.options) ? row.options : []).slice(0, 20).map((o, j) => {
        const opt = o && typeof o === 'object' ? o : {}
        const out = { label: String(opt.label ?? `选项 ${j + 1}`).slice(0, 160) }
        if (opt.description !== undefined && opt.description !== null) out.description = truncateText(String(opt.description), 1200)
        return out
      })
      const out = {
        id: String(row.id ?? `q${i + 1}`),
        question: truncateText(String(row.question ?? ''), 4000),
      }
      if (row.header !== undefined && row.header !== null) out.header = String(row.header).slice(0, 120)
      if (row.detail !== undefined && row.detail !== null) out.detail = truncateText(String(row.detail), 30000)
      if (opts.length) out.options = opts
      if (row.multiSelect === true) out.multiSelect = true
      if (row.intent && typeof row.intent === 'object') out.intent = row.intent
      return out
    })
  }

  async handleHostRequest(request, next) {
    const sessionId = request?.agent?.session?.id ?? request?.agent?.id
    if (!sessionId) return next()
    const hasClients = this._eligibleClients().length > 0
    const hasDevices = hasClients || this._eligibleDevices().length > 0
    if (!hasDevices) return next()
    const questions = this._normalizeQuestions(request?.questions)
    if (!questions.length) return next()
    const timed = request?.wait?.timed === true && Boolean(request?.wait?.callId)
    // A timed foreground wait needs a live phone to hold the card. Without one the desktop
    // keeps its normal live handling; the question still becomes answerable later through
    // the Host projection on desktop.
    if ((timed || request?.timeout !== undefined) && !hasClients) return next()
    const callId = request?.wait?.callId ?? null
    const signal = request?.signal

    const started = this._beginAsk(String(sessionId), questions, {
      callId,
      state: 'open',
      signal,
      keepOnTimeout: timed,
      direct: false,
    })
    if (!started) return next()
    const { rec, result } = started

    let desktopTimer = null
    let desktopAttempted = false
    let desktopPromise = null

    const triggerFallback = () => {
      if (desktopAttempted || !this.pending.has(rec.qid) || rec.state !== 'open') return desktopPromise
      desktopAttempted = true
      if (desktopTimer) { clearTimeout(desktopTimer); desktopTimer = null }
      desktopPromise = Promise.resolve().then(() => next()).then(
        (answer) => {
          // Desktop answered: settle any still-open phone record with that same answer and
          // let connected phones dismiss their card. If the phone won meanwhile this is a no-op.
          if (this.pending.has(rec.qid) && rec.state === 'open') this._deliverDesktop(rec.qid, answer)
          return { kind: 'desktop', answer }
        },
        (error) => ({ kind: 'desktop-error', error }),
      )
      return desktopPromise
    }

    if (timed) {
      // While the live timed wait is open the phone owns the request. If it drops, release
      // to the desktop answerer; the Host's own timeout still converts it to `pending`.
      rec.onClientsDown = () => {
        if (this.pending.get(rec.qid)?.state === 'open') this._delegate(rec.qid)
      }
    } else {
      // Blocking question: always keep a desktop path alive. A connected phone gets the
      // full grace period; an offline phone has already fallen through to the desktop card,
      // while remaining answerable from the phone as soon as it reconnects.
      rec.onClientsDown = () => { void triggerFallback() }
      if (hasClients) {
        desktopTimer = setTimeout(() => { void triggerFallback() }, this.fallbackGraceMs)
        desktopTimer.unref?.()
      } else {
        void triggerFallback()
      }
    }

    try {
      const res = await result
      if (desktopTimer) { clearTimeout(desktopTimer); desktopTimer = null }
      if (res.kind === 'answer') return res.answer
      if (res.kind === 'continued') {
        // Let the Host waterfall finish its cancellation/NO_PROVIDER path; askTimed turns the
        // expired wait into `{ pending: true }`, while our record stays answerable.
        return next()
      }
      if (signal?.aborted) throw signal.reason ?? new Error('question cancelled')
      if (timed) return next()
      if (desktopAttempted && desktopPromise) {
        const outcome = await desktopPromise
        if (outcome.kind === 'desktop') return outcome.answer
        throw outcome.error ?? new Error('question cancelled')
      }
      return next()
    } finally {
      if (desktopTimer) { clearTimeout(desktopTimer); desktopTimer = null }
    }
  }

  /** Ask the phone(s) and wait for an answer. Used by the mock host plus host integration. */
  ask(sessionId, rawQuestions, { callId = null, state = 'open', signal, keepOnTimeout = false } = {}) {
    const questions = this._normalizeQuestions(rawQuestions)
    if (!questions.length) return Promise.resolve({ kind: 'delegate' })
    const started = this._beginAsk(sessionId, questions, { callId, state, signal, keepOnTimeout, direct: true })
    if (!started) return Promise.resolve({ kind: 'delegate' })
    return started.result
  }

  _beginAsk(sessionId, questions, { callId = null, state = 'open', signal, keepOnTimeout = false, direct = false } = {}) {
    if (this.pending.size >= MAX_PENDING) {
      this.logger?.warn?.('question queue full; delegating to next answerer')
      return null
    }
    const qid = randomId('uq_', 8)
    const rec = {
      qid,
      sessionId: String(sessionId),
      callId,
      questions,
      state,
      createdAt: Date.now(),
      resolve: null,
      direct,
      onClientsDown: null,
    }
    const result = new Promise((resolve) => { rec.resolve = resolve })
    this.pending.set(qid, rec)
    if (!this.pendingBySession.has(rec.sessionId)) this.pendingBySession.set(rec.sessionId, new Set())
    this.pendingBySession.get(rec.sessionId).add(qid)

    const onAbort = () => {
      if (!this.pending.has(qid)) return
      if (keepOnTimeout && rec.callId && isQuestionTimeout(signal?.reason)) {
        rec.state = 'continued'
        this.logger?.info?.(`question continued qid=${qid} session=${rec.sessionId} call=${rec.callId}`)
        rec.resolve({ kind: 'continued' })
        this.hub?.publish('question', { question: this.publicQuestion(rec) }, { sessionId: rec.sessionId, scope: 'all' })
        this._changed()
        return
      }
      this._delegate(qid)
    }
    if (signal) {
      if (signal.aborted) {
        onAbort()
        if (rec.state === 'continued') {
          result.finally(() => signal.removeEventListener('abort', onAbort)).catch(() => {})
        } else {
          return { qid, rec, result }
        }
      } else {
        signal.addEventListener('abort', onAbort, { once: true })
        result.finally(() => signal.removeEventListener('abort', onAbort)).catch(() => {})
      }
    }
    this.hub?.publish('question', { question: this.publicQuestion(rec) }, { sessionId: rec.sessionId, scope: 'all' })
    this.logger?.info?.(`question asked qid=${qid} session=${rec.sessionId} count=${questions.length}`)
    this._changed()
    return { qid, rec, result }
  }

  _cleanup(qid) {
    const rec = this.pending.get(qid)
    if (!rec) return
    this.pending.delete(qid)
    const set = this.pendingBySession.get(rec.sessionId)
    if (set) {
      set.delete(qid)
      if (set.size === 0) this.pendingBySession.delete(rec.sessionId)
    }
  }

  _delegate(qid) {
    const rec = this.pending.get(qid)
    if (!rec) return
    this._cleanup(qid)
    rec.resolve({ kind: 'delegate' })
    this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
    this._changed()
  }

  _deliverDesktop(qid, answer) {
    const rec = this.pending.get(qid)
    if (!rec || rec.state !== 'open') return false
    this._cleanup(qid)
    rec.resolve({ kind: 'answer', answer })
    this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
    this.logger?.info?.(`question answered on desktop qid=${qid} session=${rec.sessionId}`)
    this._changed()
    return true
  }

  _normalizeAnswers(questions, answers) {
    const normalized = []
    for (const q of questions) {
      const row = answers.find(a => a && String(a.id ?? '') === q.id)
      if (!row) throw badRequest(`缺少问题 ${q.id} 的回答`)
      const optionLabels = (q.options ?? []).map(o => o.label)
      const allowed = new Set()
      const rawToCanonical = new Map()
      for (const label of optionLabels) {
        const canonical = canonicalOptionLabel(label)
        allowed.add(canonical)
        rawToCanonical.set(label, canonical)
      }
      const raw = Array.isArray(row.selected) ? row.selected.map(s => String(s)) : []
      let selected = raw.map((s) => {
        if (rawToCanonical.has(s)) return rawToCanonical.get(s)
        if (allowed.has(s)) return s
        return optionLabels.length > 0 ? null : s
      }).filter(s => s !== null && s !== undefined)
      selected = [...new Set(selected)]
      if (optionLabels.length > 0) selected = selected.filter(s => allowed.has(s))
      if (q.multiSelect !== true) selected = selected.slice(0, 1)
      const custom = typeof row.custom === 'string' && row.custom.trim() ? truncateText(row.custom.trim(), 4000) : undefined
      // DSH semantics: single-select custom overrides the selected label, and an explicit
      // empty answer (no selection, no custom) means "skip" — both are valid.
      if (q.multiSelect !== true && custom) selected = []
      const answer = { id: q.id, selected }
      if (custom) answer.custom = custom
      normalized.push(answer)
    }
    return normalized
  }

  async answer(qid, answers, sessionId) {
    const rec = this.pending.get(String(qid))
    if (!rec) throw notFound('QUESTION_NOT_FOUND', '该问题不存在或已回答')
    if (sessionId && rec.sessionId !== String(sessionId)) throw notFound('QUESTION_NOT_FOUND', '该问题不属于当前会话')
    if (!Array.isArray(answers)) throw badRequest('answers 必须是数组')
    const normalized = this._normalizeAnswers(rec.questions, answers)

    if (rec.state === 'continued') {
      if (!rec.callId || typeof this.answerContinued !== 'function') {
        this._cleanup(rec.qid)
        this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
        this._changed()
        throw notFound('QUESTION_NOT_FOUND', '该问题已失效或已回答')
      }
      let ok = false
      try {
        ok = Boolean(await this.answerContinued(rec.sessionId, rec.callId, { answers: normalized }))
      } catch (error) {
        this.logger?.warn?.(`continued question answer failed qid=${rec.qid}: ${error?.message ?? error}`)
        throw error instanceof GatewayError ? error
          : new GatewayError(502, 'QUESTION_ANSWER_FAILED', `回答问题失败：${error?.message ?? error}`)
      }
      this._cleanup(rec.qid)
      this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
      this._changed()
      if (!ok) throw notFound('QUESTION_NOT_FOUND', '该问题已失效或已回答')
      this.logger?.info?.(`continued question answered qid=${rec.qid} session=${rec.sessionId} call=${rec.callId}`)
      return { ok: true, answered: true, qid: rec.qid, continued: true }
    }

    this._cleanup(rec.qid)
    rec.resolve({ kind: 'answer', answer: { answers: normalized } })
    this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
    this._changed()
    return { ok: true, answered: true, qid: rec.qid }
  }
}

export function normalizeQuestionAnswers(answers) {
  return Array.isArray(answers) ? answers.map(a => ({ id: String(a?.id ?? ''), selected: Array.isArray(a?.selected) ? a.selected.map(String) : [], ...(typeof a?.custom === 'string' && a.custom.trim() ? { custom: a.custom.trim() } : {}) })) : []
}
