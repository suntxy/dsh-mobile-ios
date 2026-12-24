import { readJson, sendJson } from '../http.js'
import { badRequest, forbidden, notFound } from '../errors.js'
import { clampInt } from '../util.js'

const P = '/mobile-api/v1'

function fileScope(ctx) {
  return {
    sessionId: ctx.query.get('session') || ctx.query.get('sessionId') || undefined,
    workspaceId: ctx.query.get('workspace') || ctx.query.get('workspaceId') || undefined,
  }
}

/** Global routes: identity, devices (phone-side view), overview, models, workspaces, files, commands. */
export function registerFiles(router, g) {
  // ---------- me / devices ----------
  router.get(`${P}/me`, async (req, res, ctx) => {
    sendJson(res, 200, g.meFor(ctx.device))
  }, { auth: true })

  router.patch(`${P}/me`, async (req, res, ctx) => {
    const body = await readJson(req)
    if (body.name !== undefined) {
      await g.store.renameDevice(ctx.device.deviceId, body.name)
      await g.store.appendActivity({ action: 'device-rename', source: 'phone', deviceId: ctx.device.deviceId })
      await g.pushSnapshotToDevice(ctx.device.deviceId)
    }
    sendJson(res, 200, { me: g.meFor(ctx.device) })
  }, { auth: true })

  router.get(`${P}/devices`, async (req, res, ctx) => {
    const devices = g.listDevicesWithPresence().map(d => ({ ...d, self: d.deviceId === ctx.device.deviceId }))
    sendJson(res, 200, { devices, selfDeviceId: ctx.device.deviceId })
  }, { auth: true })

  router.post(`${P}/devices/revoke`, async (req, res, ctx) => {
    const body = await readJson(req)
    const deviceId = String(body.deviceId ?? '').trim()
    if (!deviceId) throw badRequest('缺少 deviceId')
    if (deviceId === ctx.device.deviceId) throw forbidden('CANNOT_REVOKE_SELF', '不能吊销当前设备，请在设置中解除配对')
    const removed = await g.store.removeDevice(deviceId)
    if (!removed) throw notFound('DEVICE_NOT_FOUND', '设备不存在')
    g.hub.kickDevice(deviceId)
    await g.channelReports.remove(deviceId)
    await g.store.appendActivity({ action: 'revoked', source: 'phone', deviceId, byDeviceId: ctx.device.deviceId })
    sendJson(res, 200, { ok: true, deviceId })
  }, { auth: true })

  // ---------- channel connectivity report (LAN / Tailscale probes from the phone) ----------
  router.post(`${P}/channel/report`, async (req, res, ctx) => {
    const body = await readJson(req)
    const channels = await g.reportChannels(ctx.device, body, ctx.req)
    sendJson(res, 200, { ok: true, channels })
  }, { auth: true })

  // ---------- overview / models / workspaces ----------
  router.get(`${P}/overview`, async (req, res, ctx) => {
    sendJson(res, 200, await g.overview())
  }, { auth: true })

  router.get(`${P}/models`, async (req, res, ctx) => {
    sendJson(res, 200, await g.models())
  }, { auth: true })

  router.get(`${P}/workspaces`, async (req, res, ctx) => {
    sendJson(res, 200, await g.listWorkspaces())
  }, { auth: true })

  router.get(`${P}/workspaces/recent`, async (req, res, ctx) => {
    const result = await g.listWorkspaces()
    sendJson(res, 200, { workspaces: result.recent })
  }, { auth: true })

  // ---------- commands / skills (global convenience) ----------
  router.get(`${P}/commands`, async (req, res, ctx) => {
    const sessionId = ctx.query.get('session') || ctx.query.get('sessionId') || null
    sendJson(res, 200, await g.commandsFor(sessionId))
  }, { auth: true })

  router.get(`${P}/skills`, async (req, res, ctx) => {
    const sessionId = ctx.query.get('session') || ctx.query.get('sessionId') || null
    const result = await g.commandsFor(sessionId)
    sendJson(res, 200, { skills: result.skills, sessionId: result.sessionId })
  }, { auth: true })

  // ---------- workspace files (read-only, fenced) ----------
  router.get(`${P}/files/tree`, async (req, res, ctx) => {
    const { sessionId, workspaceId } = fileScope(ctx)
    const path = ctx.query.get('path') ?? ''
    sendJson(res, 200, await g.files.tree({ sessionId, workspaceId, path }))
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/files/content`, async (req, res, ctx) => {
    const { sessionId, workspaceId } = fileScope(ctx)
    const path = ctx.query.get('path') ?? ''
    if (!path) throw badRequest('缺少 path')
    const offset = clampInt(ctx.query.get('offset'), 0, 0, 10_000_000)
    const limit = clampInt(ctx.query.get('limit'), 400, 1, 2000)
    sendJson(res, 200, await g.files.readText({ sessionId, workspaceId, path, offset, limit }))
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/files/stat`, async (req, res, ctx) => {
    const { sessionId, workspaceId } = fileScope(ctx)
    const path = ctx.query.get('path') ?? ''
    if (!path) throw badRequest('缺少 path')
    const info = await g.files.rawInfo({ sessionId, workspaceId, path })
    sendJson(res, 200, { file: info })
  }, { auth: true, perm: 'allowFiles' })

  router.get(`${P}/files/raw`, async (req, res, ctx) => {
    const { sessionId, workspaceId } = fileScope(ctx)
    const path = ctx.query.get('path') ?? ''
    if (!path) throw badRequest('缺少 path')
    const info = await g.files.rawInfo({ sessionId, workspaceId, path })
    await g.files.streamRaw(res, info, req)
  }, { auth: true, perm: 'allowFiles' })

  // ---------- single-file diff ----------
  router.get(`${P}/sessions/:id/diffs/file`, async (req, res, ctx) => {
    await g.requireSession(ctx.params.id)
    const path = ctx.query.get('path') ?? ''
    if (!path) throw badRequest('缺少 path')
    sendJson(res, 200, await g.files.diffFile({ sessionId: ctx.params.id, path }))
  }, { auth: true, perm: 'allowFiles' })
}
