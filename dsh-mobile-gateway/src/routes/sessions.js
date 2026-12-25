import { readJson, sendJson, sendText } from '../http.js'
import { clampInt } from '../util.js'
import { buildMarkdown } from '../export.js'
import { badRequest } from '../errors.js'

const P = '/mobile-api/v1'
const IMAGE_MIME = new Set(['image/png', 'image/jpeg', 'image/webp', 'image/gif'])
const MAX_INPUT_ATTACHMENTS = 8
const MAX_INPUT_ATTACHMENT_BYTES = 8 * 1024 * 1024
const MAX_INPUT_ATTACHMENTS_TOTAL = 20 * 1024 * 1024
// 20 MB raw attachments become ~26.7 MB of base64 JSON; leave room for the text + envelope.
const MAX_INPUT_BODY = 32 * 1024 * 1024

/** Validate inline composer attachments (base64) before they reach the host prompt. */
function normalizeInputAttachments(raw) {
  if (raw === undefined || raw === null) return []
  if (!Array.isArray(raw)) throw badRequest('attachments 必须是数组')
  if (raw.length > MAX_INPUT_ATTACHMENTS) throw badRequest(`一次最多附带 ${MAX_INPUT_ATTACHMENTS} 个附件`)
  let total = 0
  const out = []
  for (const item of raw) {
    if (!item || typeof item !== 'object') throw badRequest('附件格式不正确')
    let data = String(item.data ?? '')
    const comma = data.indexOf(',')
    if (data.startsWith('data:') && comma > 0) data = data.slice(comma + 1)
    data = data.replace(/\s+/g, '')
    if (!data) throw badRequest('附件缺少数据')
    const bytes = Buffer.from(data, 'base64')
    if (!bytes.length) throw badRequest('附件内容为空')
    if (bytes.length > MAX_INPUT_ATTACHMENT_BYTES) throw badRequest('单个附件不能超过 8 MB')
    total += bytes.length
    if (total > MAX_INPUT_ATTACHMENTS_TOTAL) throw badRequest('本次附件总大小不能超过 20 MB')
    const mimeType = String(item.mimeType ?? 'application/octet-stream').slice(0, 120)
    const kind = item.kind === 'image' || IMAGE_MIME.has(mimeType) ? 'image' : 'file'
    if (kind === 'image' && !IMAGE_MIME.has(mimeType)) throw badRequest('图片仅支持 png / jpeg / webp / gif')
    const rawName = String(item.name ?? (kind === 'image' ? 'image.jpg' : 'file')).replace(/[\\/\u0000-\u001f]/g, '_').trim().slice(0, 180)
    out.push({ kind, name: rawName || (kind === 'image' ? 'image.jpg' : 'file'), mimeType, data, size: bytes.length })
  }
  return out
}

export function registerSessions(router, g) {
  // ---------- session collection ----------
  router.get(`${P}/sessions`, async (req, res, ctx) => {
    sendJson(res, 200, await g.listSessionsFor(ctx.device, { q: ctx.query.get('q') ?? '', includeArchived: ctx.query.get('archived') === '1' }))
  }, { auth: true })

  router.post(`${P}/sessions`, async (req, res, ctx) => {
    const body = await readJson(req)
    sendJson(res, 201, await g.createSession(ctx.device, body))
  }, { auth: true, perm: 'allowInput' })

  router.get(`${P}/sessions/:id`, async (req, res, ctx) => {
    const session = await g.requireSession(ctx.params.id)
    sendJson(res, 200, {
      session: g.publicSession(session, ctx.device),
      pendingApprovals: g.broker.listPending(session.sessionId),
      pendingQuestions: g.questions.listPending(session.sessionId),
    })
  }, { auth: true })

  router.patch(`${P}/sessions/:id`, async (req, res, ctx) => {
    const body = await readJson(req)
    const title = String(body.title ?? '').trim()
    if (!title) throw badRequest('标题不能为空')
    const session = await g.bridge.renameSession(ctx.params.id, title)
    g.cacheSession(session)
    g.broadcastSession(session)
    sendJson(res, 200, { session: g.publicSession(session, ctx.device) })
  }, { auth: true, perm: 'allowInput' })

  router.delete(`${P}/sessions/:id`, async (req, res, ctx) => {
    const result = await g.bridge.archiveSession(ctx.params.id, true)
    g.scheduleSessionsBroadcast()
    sendJson(res, 200, { ok: true, archived: Boolean(result?.archived ?? true) })
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/sessions/:id/archive`, async (req, res, ctx) => {
    const body = await readJson(req).catch(() => ({}))
    const archived = body.archived !== false
    const result = await g.bridge.archiveSession(ctx.params.id, archived)
    g.scheduleSessionsBroadcast()
    sendJson(res, 200, { ok: true, archived: Boolean(result?.archived ?? archived) })
  }, { auth: true, perm: 'allowInput' })

  // Pin/unpin → dsh's persisted registry-global pin set. Pinned sessions lead their
  // workspace group and the recent list; archived sessions can't be pinned on the host.
  router.post(`${P}/sessions/:id/pin`, async (req, res, ctx) => {
    const body = await readJson(req).catch(() => ({}))
    const pinned = body.pinned !== false
    const result = await g.bridge.pinSession(ctx.params.id, pinned)
    g.scheduleSessionsBroadcast()
    sendJson(res, 200, { ok: true, pinned: Boolean(result?.pinned ?? pinned) })
  }, { auth: true, perm: 'allowInput' })

  // ---------- conversation control ----------
  router.post(`${P}/sessions/:id/input`, async (req, res, ctx) => {
    const body = await readJson(req, MAX_INPUT_BODY)
    const text = String(body.text ?? '')
    const attachments = normalizeInputAttachments(body.attachments)
    if (!text.trim() && attachments.length === 0) throw badRequest('指令内容不能为空')
    const mode = body.mode === 'steer' ? 'steer' : 'queue'
    // Keep attachment names in the visible user message text: the phone transcript then
    // shows what was sent even when the host stores image/file blocks separately.
    const notes = attachments.map(a => `📎 ${a.kind === 'image' ? '图片' : '文件'}：${a.name}`).join('\n')
    const promptText = text.trim() ? (notes ? `${text}\n\n${notes}` : text) : notes
    const result = await g.bridge.input(ctx.params.id, {
      text: promptText,
      mode,
      requestId: body.requestId,
      attachments: attachments.map(a => ({ kind: a.kind, name: a.name, mimeType: a.mimeType, data: a.data })),
    })
    await g.store.appendActivity({ action: 'input', source: 'phone', sessionId: ctx.params.id, deviceId: ctx.device.deviceId, mode })
    let session = await g.bridge.getSession(ctx.params.id).catch(() => null)
    if (session) { g.cacheSession(session); g.broadcastSession(session) }
    sendJson(res, 200, { accepted: Boolean(result?.accepted ?? true), session: session ? g.publicSession(session, ctx.device) : null })
  }, { auth: true, perm: 'allowInput' })

  // ---------- interactive user questions / plan review ----------
  router.get(`${P}/sessions/:id/questions`, async (req, res, ctx) => {
    const session = await g.requireSession(ctx.params.id)
    sendJson(res, 200, { questions: g.questions.listPending(session.sessionId) })
  }, { auth: true })

  router.post(`${P}/sessions/:id/questions/:qid/answer`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const body = await readJson(req)
    const result = await g.questions.answer(ctx.params.qid, body.answers, ctx.params.id)
    await g.store.appendActivity({ action: 'answer-question', source: 'phone', sessionId: ctx.params.id, deviceId: ctx.device.deviceId })
    sendJson(res, 200, result)
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/sessions/:id/cancel`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const result = await g.bridge.cancel(ctx.params.id)
    g.broker.cancelSession(ctx.params.id)
    await g.store.appendActivity({ action: 'cancel', source: 'phone', sessionId: ctx.params.id, deviceId: ctx.device.deviceId })
    sendJson(res, 200, { accepted: Boolean(result?.accepted ?? true) })
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/sessions/:id/model`, async (req, res, ctx) => {
    const body = await readJson(req)
    if (!body.provider || !body.model) throw badRequest('缺少 provider / model')
    await g.requireSession(ctx.params.id)
    const result = await g.bridge.selectModel(ctx.params.id, { provider: String(body.provider), model: String(body.model), reasoningEffort: body.reasoningEffort })
    const selected = result?.selected ?? { provider: String(body.provider), model: String(body.model), ...(body.reasoningEffort ? { reasoningEffort: String(body.reasoningEffort) } : {}) }
    const session = await g.bridge.getSession(ctx.params.id)
    // getSession may serve a cached summary that predates this selection; reflect the chosen model right away.
    if (session) session.model = selected
    if (session) { g.cacheSession(session); g.broadcastSession(session) }
    sendJson(res, 200, { selected, session: session ? g.publicSession(session, ctx.device) : null })
  }, { auth: true, perm: 'allowInput' })

  // ---------- approval mode (v3) ----------
  router.post(`${P}/sessions/:id/mode`, async (req, res, ctx) => {
    const body = await readJson(req)
    const result = await g.setSessionMode(ctx.device, ctx.params.id, String(body.policy ?? ''))
    sendJson(res, 200, result)
  }, { auth: true })

  // dsh permission presets: same process-level options as the desktop composer.
  router.get(`${P}/permission-presets`, async (req, res) => {
    sendJson(res, 200, g.permissionCatalogFor())
  }, { auth: true })

  router.post(`${P}/sessions/:id/permission`, async (req, res, ctx) => {
    const body = await readJson(req)
    const result = await g.setSessionPermissionPreset(ctx.device, ctx.params.id, String(body.preset ?? ''))
    sendJson(res, 200, result)
  }, { auth: true })

  // ---------- approvals ----------
  router.get(`${P}/sessions/:id/approvals`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    sendJson(res, 200, { approvals: g.broker.listPending(ctx.params.id) })
  }, { auth: true })

  router.post(`${P}/sessions/:id/approvals/:aid`, async (req, res, ctx) => {
    const body = await readJson(req)
    const decision = String(body.decision ?? '')
    const result = await g.decideApproval(ctx.device, ctx.params.id, ctx.params.aid, decision)
    sendJson(res, 200, result)
  }, { auth: true, perm: 'allowApprove' })

  // ---------- history / results / artifacts / diffs / export ----------
  router.get(`${P}/sessions/:id/events`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const beforeSeq = ctx.query.get('beforeSeq') !== null ? Number(ctx.query.get('beforeSeq')) : undefined
    const limit = clampInt(ctx.query.get('limit'), 120, 1, 500)
    const turnsRaw = ctx.query.get('turns')
    const page = turnsRaw !== null
      ? await g.eventsPageByTurns(ctx.params.id, { beforeSeq, turns: clampInt(turnsRaw, 8, 1, 20) })
      : await g.eventsPage(ctx.params.id, { beforeSeq, limit })
    sendJson(res, 200, page)
  }, { auth: true })

  router.get(`${P}/sessions/:id/results`, async (req, res, ctx) => {
    const events = await g.rawEventsFor(ctx.params.id)
    const list = g.resultsList(events)
    sendJson(res, 200, { results: list })
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/sessions/:id/results/:rid`, async (req, res, ctx) => {
    const events = await g.rawEventsFor(ctx.params.id)
    const format = ctx.query.get('format') ?? 'auto'
    const rid = ctx.params.rid
    if (format === 'raw') {
      const { text, meta } = g.rawResult(events, rid)
      sendText(res, 200, text, 'text/plain; charset=utf-8', {
        'content-disposition': `inline; filename="${encodeURIComponent(meta.tool || 'result')}-${rid}.txt"`,
        'x-result-exit-code': meta.exitCode !== undefined ? String(meta.exitCode) : '',
      })
      return
    }
    const offset = clampInt(ctx.query.get('offset'), 0, 0, 10_000_000)
    const limit = clampInt(ctx.query.get('limit'), 400, 1, 2000)
    sendJson(res, 200, g.resultPage(events, rid, { offset, limit }))
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/sessions/:id/artifacts`, async (req, res, ctx) => {
    const session = await g.requireSession(ctx.params.id)
    const events = await g.rawEventsFor(ctx.params.id)
    const artifacts = g.artifactsList(events, session)
    sendJson(res, 200, { artifacts })
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/sessions/:id/diffs`, async (req, res, ctx) => {
    const session = await g.requireSession(ctx.params.id)
    const diff = await g.files.diffs({ sessionId: session.sessionId })
    sendJson(res, 200, diff)
  }, { auth: true, perm: 'allowFiles' })

  // dsh's per-turn changed-file summaries (workspace/changes) and their per-file diff.
  router.get(`${P}/sessions/:id/changes`, async (req, res, ctx) => {
    sendJson(res, 200, await g.changesFor(ctx.params.id))
  }, { auth: true })

  router.get(`${P}/sessions/:id/changes/:seq/file/:index`, async (req, res, ctx) => {
    sendJson(res, 200, await g.changeDiffFor(ctx.params.id, ctx.params.seq, ctx.params.index))
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/sessions/:id/export`, async (req, res, ctx) => {
    const session = await g.requireSession(ctx.params.id)
    const events = await g.rawEventsFor(ctx.params.id)
    const md = buildMarkdown(session, events)
    const name = `${(session.title || 'session').replace(/[^\w\u4e00-\u9fa5-]+/g, '_').slice(0, 40)}.md`
    sendText(res, 200, md, 'text/markdown; charset=utf-8', { 'content-disposition': `attachment; filename*=UTF-8''${encodeURIComponent(name)}` })
  }, { auth: true, perm: 'allowFiles' })

  // ---------- commands / skills / jobs / terminals ----------
  router.get(`${P}/sessions/:id/commands`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const commands = await g.bridge.commands(ctx.params.id).catch(() => [])
    sendJson(res, 200, { commands, skills: await g.bridge.skills(ctx.params.id).catch(() => []) })
  }, { auth: true })

  router.get(`${P}/sessions/:id/skills`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    sendJson(res, 200, { skills: await g.bridge.skills(ctx.params.id).catch(() => []) })
  }, { auth: true })

  router.get(`${P}/sessions/:id/jobs`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    sendJson(res, 200, { jobs: await g.bridge.jobs(ctx.params.id).catch(() => []) })
  }, { auth: true, perm: 'allowTerminal' })

  router.post(`${P}/sessions/:id/jobs/:jobId/cancel`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const result = await g.bridge.cancelJob(ctx.params.id, ctx.params.jobId)
    await g.store.appendActivity({ action: 'job-cancel', source: 'phone', sessionId: ctx.params.id, deviceId: ctx.device.deviceId })
    sendJson(res, 200, { outcome: result?.outcome ?? 'requested' })
  }, { auth: true, perm: 'allowInput' })

  router.get(`${P}/sessions/:id/terminals`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    sendJson(res, 200, { terminals: await g.bridge.terminals(ctx.params.id).catch(() => []) })
  }, { auth: true, perm: 'allowTerminal' })

  router.get(`${P}/sessions/:id/terminals/:tid/output`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const out = await g.bridge.terminalOutput(ctx.params.id, ctx.params.tid)
    sendJson(res, 200, out)
  }, { auth: true, perm: 'allowTerminal' })
}
