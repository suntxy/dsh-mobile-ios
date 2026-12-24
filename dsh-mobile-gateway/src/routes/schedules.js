import { readJson, sendJson } from '../http.js'
import { badRequest } from '../errors.js'

const P = '/mobile-api/v1'

export function registerSchedules(router, g) {
  // Host-wide timed tasks (backed by @deepseek-ai/dsh-schedule on the real host).
  router.get(`${P}/schedules`, async (req, res, ctx) => {
    const activeRaw = ctx.query.get('active')
    const active = activeRaw === null ? undefined : (activeRaw === '1' || activeRaw === 'true')
    const limit = ctx.query.get('limit') !== null ? Number(ctx.query.get('limit')) : undefined
    const offset = ctx.query.get('offset') !== null ? Number(ctx.query.get('offset')) : undefined
    sendJson(res, 200, await g.listSchedules({ active, limit, offset }))
  }, { auth: true })

  // Historical deliveries across all tasks (Results tab). Each record links to the
  // target session where the scheduled prompt actually ran.
  router.get(`${P}/schedules/results`, async (req, res, ctx) => {
    const limit = ctx.query.get('limit') !== null ? Number(ctx.query.get('limit')) : 100
    sendJson(res, 200, await g.scheduleResults({ limit }))
  }, { auth: true })

  router.post(`${P}/schedules`, async (req, res, ctx) => {
    const body = await readJson(req)
    const title = String(body.title ?? '').trim()
    const prompt = String(body.prompt ?? '').trim()
    if (!title) throw badRequest('任务标题不能为空')
    if (!prompt) throw badRequest('任务指令不能为空')
    if (!body.timing || typeof body.timing !== 'object' || !body.timing.kind) throw badRequest('缺少定时规则')
    sendJson(res, 200, await g.createSchedule({ title, prompt, timing: body.timing, ...(body.target !== undefined ? { target: body.target } : {}) }))
  }, { auth: true, perm: 'allowInput' })

  router.patch(`${P}/schedules/:id`, async (req, res, ctx) => {
    const body = await readJson(req)
    const patch = {}
    for (const key of ['title', 'prompt', 'timing', 'target', 'active']) {
      if (body[key] !== undefined) patch[key] = body[key]
    }
    if (Object.keys(patch).length === 0) throw badRequest('没有可更新的字段')
    if (patch.title !== undefined && !String(patch.title).trim()) throw badRequest('任务标题不能为空')
    if (patch.prompt !== undefined && !String(patch.prompt).trim()) throw badRequest('任务指令不能为空')
    if (patch.timing !== undefined && (!patch.timing || typeof patch.timing !== 'object' || !patch.timing.kind)) throw badRequest('定时规则不合法')
    sendJson(res, 200, await g.updateSchedule(ctx.params.id, patch, body.expectedUpdatedAt))
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/schedules/:id/run`, async (req, res, ctx) => {
    sendJson(res, 200, await g.runSchedule(ctx.params.id))
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/schedules/:id/active`, async (req, res, ctx) => {
    const body = await readJson(req).catch(() => ({}))
    if (typeof body.active !== 'boolean') throw badRequest('active 必须是布尔值')
    sendJson(res, 200, await g.setScheduleActive(ctx.params.id, body.active))
  }, { auth: true, perm: 'allowInput' })

  router.delete(`${P}/schedules/:id`, async (req, res, ctx) => {
    sendJson(res, 200, await g.deleteSchedule(ctx.params.id))
  }, { auth: true, perm: 'allowInput' })
}
