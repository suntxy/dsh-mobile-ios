import { readJson, sendJson } from '../http.js'
import { GatewayError, badRequest, forbidden } from '../errors.js'
import { normalizePermissions } from '../store.js'

function deviceParam(ctx) {
  const id = ctx.params.id
  if (!id) throw badRequest('缺少设备 id')
  return id
}

export function registerAdmin(router, g) {
  router.get('/mobile-api/v1/admin/status', async (req, res) => {
    sendJson(res, 200, await g.adminStatus())
  }, { admin: true })

  router.post('/mobile-api/v1/admin/pair/begin', async (req, res) => {
    sendJson(res, 200, await g.beginPair())
  }, { admin: true })

  router.post('/mobile-api/v1/admin/tailscale/refresh', async (req, res) => {
    await g.refreshChannel()
    sendJson(res, 200, { ok: true, channel: g.channelSnapshot(), channels: g.channelStatus() })
  }, { admin: true })

  router.post('/mobile-api/v1/admin/lan/refresh', async (req, res) => {
    await g.refreshLan()
    sendJson(res, 200, { ok: true, lan: g.lanSnapshot(), channels: g.channelStatus() })
  }, { admin: true })

  // Active connectivity self-check (LAN origin + Tailscale public origin) + combined status.
  router.post('/mobile-api/v1/admin/channels/check', async (req, res) => {
    const selfCheck = await g.checkChannels().catch(() => null)
    sendJson(res, 200, { ok: true, selfCheck, channels: g.channelStatus() })
  }, { admin: true })

  router.get('/mobile-api/v1/admin/devices', async (req, res) => {
    sendJson(res, 200, { devices: g.listDevicesWithPresence() })
  }, { admin: true })

  router.patch('/mobile-api/v1/admin/devices/:id', async (req, res, ctx) => {
    const id = deviceParam(ctx)
    const body = await readJson(req)
    const existing = g.store.getDevice(id)
    if (!existing) throw new GatewayError(404, 'DEVICE_NOT_FOUND', '设备不存在')
    if (body.name !== undefined) await g.store.renameDevice(id, body.name)
    if (body.permissions !== undefined) {
      if (typeof body.permissions !== 'object' || body.permissions === null) throw badRequest('permissions 必须是对象')
      await g.store.updatePermissions(id, normalizePermissions(body.permissions, { ...existing.permissions }))
    }
    await g.store.appendActivity({ action: 'device-update', source: 'desktop', deviceId: id })
    await g.pushSnapshotToDevice(id)
    sendJson(res, 200, { device: g.publicDeviceWithPresence(g.store.getDevice(id)) })
  }, { admin: true })

  router.delete('/mobile-api/v1/admin/devices/:id', async (req, res, ctx) => {
    const id = deviceParam(ctx)
    const removed = await g.store.removeDevice(id)
    if (!removed) throw new GatewayError(404, 'DEVICE_NOT_FOUND', '设备不存在')
    g.hub.kickDevice(id)
    await g.channelReports.remove(id)
    await g.store.appendActivity({ action: 'revoked', source: 'desktop', deviceId: id })
    sendJson(res, 200, { ok: true, deviceId: id })
  }, { admin: true })

  router.post('/mobile-api/v1/admin/devices/revoke-all', async (req, res) => {
    const ids = g.store.listDevices().map(d => d.deviceId)
    await g.store.removeAllDevices()
    for (const id of ids) g.hub.kickDevice(id)
    for (const id of ids) await g.channelReports.remove(id)
    await g.store.appendActivity({ action: 'revoked-all', source: 'desktop', count: ids.length })
    sendJson(res, 200, { ok: true, revoked: ids.length })
  }, { admin: true })

  router.get('/mobile-api/v1/admin/activity', async (req, res, ctx) => {
    const limit = Number(ctx.query.get('limit') ?? 50)
    const since = ctx.query.get('since') ?? undefined
    sendJson(res, 200, { items: g.store.listActivity({ since, limit: Number.isFinite(limit) ? limit : 50 }) })
  }, { admin: true })

  // Optional QR image endpoint; client panel and /m use it when available.
  router.get('/mobile-api/v1/admin/qr.svg', async (req, res, ctx) => {
    const text = ctx.query.get('text') ?? ''
    if (!text) throw badRequest('缺少 text')
    if (typeof g.qrSvg !== 'function') throw forbidden('QR_UNAVAILABLE', '二维码生成不可用')
    const svg = await g.qrSvg(text)
    res.writeHead(200, { 'content-type': 'image/svg+xml; charset=utf-8', 'cache-control': 'no-store', 'content-length': String(Buffer.byteLength(svg)) })
    res.end(svg)
  }, { admin: true })
}
