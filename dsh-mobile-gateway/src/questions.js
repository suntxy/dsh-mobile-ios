import { randomId, truncateText } from './util.js'
import { GatewayError, badRequest, notFound } from './errors.js'
import { effectivePermissions } from './store.js'

const MAX_PENDING = 32
const ANSWER_TIMEOUT_MS = 15 * 60 * 1000

/**
 * Phone-side `ask_user_question` / plan-review answerer.
 *
 * Real host: install the `user-questions/request` waterfall ahead of the desktop answerer.
 * The host expects an `AskUserQuestionAnswer`: `{ answers: [{ id, selected[], custom? }] }`
 * with exactly one entry per question id. Plan review is the same request with no separate
 * event: `questions[0].intent.kind === 'plan-review'` (detail = plan markdown).
 *
 * Mock host: `ask()` is called from the scripted turn; answering resolves the same promise.
 * If no eligible phone is connected we call next() so the desktop answers as before.
 */
export class QuestionBroker {
  constructor({ hub, logger }) {
    this.hub = hub
    this.logger = logger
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

  _eligibleClients() {
    if (!this.hub?.clients) return []
    const out = []
    for (const client of this.hub.clients.values()) {
      const perms = effectivePermissions(client.device?.permissions ?? {})
      if (perms.allowInput && !perms.readOnly) out.push(client)
    }
    return out
  }

  _onClientsChanged() {
    if (this._eligibleClients().length > 0) return
    // No phone is left to answer: hand the pending host requests to the desktop answerer.
    for (const rec of [...this.pending.values()]) {
      this._cleanup(rec.qid)
      rec.resolve({ kind: 'delegate' })
      this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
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
    const sessionId = request?.agent?.session?.id
    if (!sessionId) return next()
    if (this._eligibleClients().length === 0) return next()
    const questions = this._normalizeQuestions(request?.questions)
    if (!questions.length) return next()
    try {
      const result = await this.ask(String(sessionId), questions, {
        callId: request?.wait?.callId ?? null,
        // A live waterfall request is still `open` even when `wait` is present; only the
        // host projection's `continued` state (after the foreground wait ended) differs.
        state: 'open',
        signal: request?.signal,
      })
      if (result.kind === 'answer') return result.answer
      return next()
    } catch (error) {
      this.logger?.warn?.(`question bridge error: ${error?.message ?? error}`)
      return next()
    }
  }

  /** Ask the phone(s) and wait for an answer. `result.kind` is 'answer' or 'delegate'. */
  ask(sessionId, rawQuestions, { callId = null, state = 'open', signal } = {}) {
    const questions = this._normalizeQuestions(rawQuestions)
    if (!questions.length) return Promise.resolve({ kind: 'delegate' })
    if (this.pending.size >= MAX_PENDING) {
      this.logger?.warn?.('question queue full; delegating to next answerer')
      return Promise.resolve({ kind: 'delegate' })
    }
    const qid = randomId('uq_', 8)
    const rec = { qid, sessionId: String(sessionId), callId, questions, state, createdAt: Date.now(), resolve: null }
    const result = new Promise((resolve) => { rec.resolve = resolve })
    this.pending.set(qid, rec)
    if (!this.pendingBySession.has(rec.sessionId)) this.pendingBySession.set(rec.sessionId, new Set())
    this.pendingBySession.get(rec.sessionId).add(qid)

    const onAbort = () => {
      if (!this.pending.has(qid)) return
      this._cleanup(qid)
      rec.resolve({ kind: 'delegate' })
      this.hub?.publish('question_resolved', { question: { qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
    }
    if (signal) {
      if (signal.aborted) {
        this._cleanup(qid)
        rec.resolve({ kind: 'delegate' })
        return result
      }
      signal.addEventListener('abort', onAbort, { once: true })
      result.finally(() => signal.removeEventListener('abort', onAbort)).catch(() => {})
    }
    this.hub?.publish('question', { question: this.publicQuestion(rec) }, { sessionId: rec.sessionId, scope: 'all' })
    this.logger?.info?.(`question asked qid=${qid} session=${rec.sessionId} count=${questions.length}`)
    return result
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

  answer(qid, answers, sessionId) {
    const rec = this.pending.get(String(qid))
    if (!rec) throw notFound('QUESTION_NOT_FOUND', '该问题不存在或已回答')
    if (sessionId && rec.sessionId !== String(sessionId)) throw notFound('QUESTION_NOT_FOUND', '该问题不属于当前会话')
    if (!Array.isArray(answers)) throw badRequest('answers 必须是数组')
    const normalized = []
    for (const q of rec.questions) {
      const row = answers.find(a => a && String(a.id ?? '') === q.id)
      if (!row) throw badRequest(`缺少问题 ${q.id} 的回答`)
      const allowed = new Set((q.options ?? []).map(o => o.label))
      const raw = Array.isArray(row.selected) ? row.selected.map(s => String(s)) : []
      let selected = [...new Set(raw)]
      if (allowed.size > 0) selected = selected.filter(s => allowed.has(s))
      if (q.multiSelect !== true) selected = selected.slice(0, 1)
      if (selected.length === 0 && allowed.size === 0) selected = []
      const custom = typeof row.custom === 'string' && row.custom.trim() ? truncateText(row.custom.trim(), 4000) : undefined
      // DSH semantics: single-select custom overrides the selected label, and an explicit
      // empty answer (no selection, no custom) means "skip" — both are valid.
      if (q.multiSelect !== true && custom) selected = []
      const answer = { id: q.id, selected }
      if (custom) answer.custom = custom
      normalized.push(answer)
    }
    this._cleanup(rec.qid)
    rec.resolve({ kind: 'answer', answer: { answers: normalized } })
    this.hub?.publish('question_resolved', { question: { qid: rec.qid, sessionId: rec.sessionId } }, { sessionId: rec.sessionId, scope: 'all' })
    return { ok: true, answered: true, qid: rec.qid }
  }
}

export function normalizeQuestionAnswers(answers) {
  return Array.isArray(answers) ? answers.map(a => ({ id: String(a?.id ?? ''), selected: Array.isArray(a?.selected) ? a.selected.map(String) : [], ...(typeof a?.custom === 'string' && a.custom.trim() ? { custom: a.custom.trim() } : {}) })) : []
}
