#!/usr/bin/env node
/**
 * Standalone mock host: runs the real MobileGateway on top of MockBridge.
 *
 *   npm run mock                 # http://127.0.0.1:30800 (or PORT / DSH_MOBILE_PORT)
 *   PORT=31800 npm run mock
 *
 * Prints a fresh pairing code (5 min TTL, single use) plus a ready-to-use pair link.
 * The state dir defaults to a temp dir so the mock never touches ~/.dsh/mobile.
 */
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { normalizeConfig } from '../src/config.js'
import { createLogger } from '../src/logger.js'
import { createGateway } from '../src/gateway.js'
import { readJson } from '../src/http.js'
import { createMockBridge } from './mock-bridge.js'

const port = Number(process.env.DSH_MOBILE_PORT ?? process.env.PORT ?? 30800)
const bind = process.env.DSH_MOBILE_BIND ?? process.env.BIND ?? '127.0.0.1'
const stateDir = process.env.DSH_MOBILE_STATE_DIR || join(tmpdir(), 'dsh-mobile-mock-state')
const publicUrl = process.env.DSH_MOBILE_PUBLIC_URL || `http://127.0.0.1:${port}`
const quiet = process.env.DSH_MOBILE_QUIET === '1'

const config = normalizeConfig({
  port,
  bind,
  stateDir,
  publicUrl,
  approvalFollowHost: process.env.DSH_MOBILE_APPROVAL_FOLLOW_HOST !== '0',
  lanEnabled: process.env.DSH_MOBILE_LAN !== '0',
})

const logger = quiet ? createLogger({ stateDir, sink: { info() {}, warn() {}, error() {} } }) : createLogger({ stateDir })
let qrSvg = null
try {
  const mod = await import('qrcode')
  const QR = mod.default ?? mod
  qrSvg = async (text) => QR.toString(String(text), { type: 'svg', margin: 1, width: 320, errorCorrectionLevel: 'M' })
} catch { /* qr optional */ }

const bridge = await createMockBridge({ hostName: 'mock-mac', hostId: 'mock-host-0001' })
const gw = createGateway({ ctx: null, config, bridge, logger, qrSvg })
// Verification hook (mock only): simulate the Mac / Tailscale dropping offline on demand,
// used by the iOS UI test for ⑪ (mode-toggle failure rolls back) and ⑮ (offline error state).
gw.router.post('/mobile-api/v1/admin/mock/fail-next-mode', async (req, res) => {
  bridge.failNextMode = true
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  res.end(JSON.stringify({ ok: true, failNextMode: true }))
}, { admin: true })
gw.router.post('/mobile-api/v1/admin/mock/shutdown', async (req, res) => {
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', connection: 'close' })
  res.end(JSON.stringify({ ok: true, shuttingDown: true }))
  setTimeout(() => shutdown(), 120)
}, { admin: true })
// Verification hook (mock only): create an independent session the way dsh does for a
// `cwd`-only session — it belongs to no workspace `sessionIds` ledger, so the app must
// list it under the single Ungrouped bucket (and not as its own cwd-named group).
gw.router.post('/mobile-api/v1/admin/mock/standalone-session', async (req, res) => {
  const body = await readJson(req)
  const cwd = typeof body.cwd === 'string' && body.cwd ? body.cwd : '/tmp/dsh-mock-standalone'
  const result = await gw.createSession(null, { cwd, title: body.title, text: body.text ?? '' })
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  res.end(JSON.stringify({ ok: true, ...result }))
}, { admin: true })
// Verification hook (mock only): attach an existing session to a workspace, exactly like
// dragging/moving it in dsh — updates the workspace ledger and pushes both broadcasts.
gw.router.post('/mobile-api/v1/admin/mock/workspace-attach', async (req, res) => {
  const body = await readJson(req)
  const ws = bridge.workspaceList.find(w => w.workspaceId === body.workspaceId) ?? bridge.workspaceList[0]
  const session = bridge.sessions.get(String(body.sessionId ?? ''))
  if (!ws || !session) {
    res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify({ ok: false, error: 'bad session/workspace' }))
    return
  }
  if (!Array.isArray(ws.sessionIds)) ws.sessionIds = []
  ws.sessionIds = [session.sessionId, ...ws.sessionIds.filter(id => id !== session.sessionId)]
  session.workspaceId = ws.workspaceId
  gw.scheduleSessionsBroadcast()
  gw.scheduleWorkspacesBroadcast()
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  res.end(JSON.stringify({ ok: true, workspaceId: ws.workspaceId, sessionIds: ws.sessionIds }))
}, { admin: true })

// Verification hook (mock only): seed a background job on a session, so the iOS UI test can
// cover the session panel's 后台任务 rows and cancel flow (the mock has no real job runner).
gw.router.post('/mobile-api/v1/admin/mock/session-job', async (req, res) => {
  const body = await readJson(req)
  const sessions = [...bridge.sessions.values()].sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
  const session = body.sessionId ? bridge.sessions.get(String(body.sessionId)) : sessions[0]
  if (!session) {
    res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify({ ok: false, error: 'no session' }))
    return
  }
  const jobId = typeof body.jobId === 'string' && body.jobId ? body.jobId : `job_mock_${Date.now()}`
  const job = {
    jobId,
    title: typeof body.title === 'string' ? body.title : '本地开发服务器',
    command: typeof body.command === 'string' ? body.command : 'npm run dev',
    status: typeof body.status === 'string' ? body.status : 'running',
    pid: Number(body.pid) || 4242,
    startedAt: Number(body.startedAt) || Date.now() - 30_000,
  }
  session.jobs = [...(session.jobs ?? []).filter(j => j.jobId !== jobId), job]
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  res.end(JSON.stringify({ ok: true, sessionId: session.sessionId, job }))
}, { admin: true })

// Verification hook (mock only): seed a finished multi-turn conversation with one tool-heavy
// latest turn. The iOS test uses it to prove history loads by whole user turns (the newest
// question must survive >200 raw events) and that "load older" adds real earlier rounds.
gw.router.get('/mobile-api/v1/admin/mock/schedules', async (req, res) => {
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  res.end(JSON.stringify({ ok: true, items: (bridge.scheduleItems ?? []).map(x => structuredClone(x)) }))
}, { admin: true })

gw.router.get('/mobile-api/v1/admin/mock/pins', async (req, res) => {
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  const sessions = [...bridge.sessions.values()]
    .map(s => ({ sessionId: s.sessionId, title: s.title, pinned: Boolean(s.pinned), archived: Boolean(s.archived), updatedAt: s.updatedAt }))
    .sort((a, b) => (Number(b.pinned) - Number(a.pinned)) || (b.updatedAt - a.updatedAt))
  res.end(JSON.stringify({ ok: true, pinnedSessionIds: sessions.filter(s => s.pinned).map(s => s.sessionId), sessions }))
}, { admin: true })

gw.router.get('/mobile-api/v1/admin/mock/plugins', async (req, res) => {
  res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
  res.end(JSON.stringify({ ok: true, plugins: (bridge._pluginBundles ?? []).map(x => ({ name: x.name, enabled: x.enabled, installed: x.installed })) }))
}, { admin: true })

gw.router.post('/mobile-api/v1/admin/mock/seed-turns', async (req, res) => {
  const body = await readJson(req)
  try {
    const seeded = await bridge.seedTurnsHistory({
      turns: body.turns,
      noise: body.noise,
      title: body.title,
    })
    gw.scheduleSessionsBroadcast?.()
    gw.scheduleWorkspacesBroadcast?.()
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify(seeded))
  } catch (error) {
    res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify({ ok: false, error: String(error?.message ?? error) }))
  }
}, { admin: true })

// Verification hook (mock only): act like the desktop changing a session's permission preset.
gw.router.post('/mobile-api/v1/admin/mock/session-preset', async (req, res) => {
  const body = await readJson(req)
  const sessions = [...bridge.sessions.values()].sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
  const session = body.sessionId ? bridge.sessions.get(String(body.sessionId)) : sessions[0]
  const preset = typeof body.preset === 'string' ? body.preset : ''
  if (!session || !preset) {
    res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify({ ok: false, error: 'bad session/preset' }))
    return
  }
  try {
    const result = await bridge.simulateHostPermissionPreset(session.sessionId, preset)
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify({ ok: true, sessionId: session.sessionId, permissionPreset: result.permissionPreset }))
  } catch (error) {
    res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify({ ok: false, error: String(error?.message ?? error) }))
  }
}, { admin: true })
await gw.listen(port, bind)

async function printPairing(reason) {
  try {
    const pair = await gw.beginPair()
    // eslint-disable-next-line no-console
    console.log(`\n[dsh-mobile-mock] ${reason}`)
    console.log(`  gateway     : ${gw.address().origin}`)
    console.log(`  public url  : ${pair.publicOrigin}`)
    console.log(`  pair code   : ${pair.code}   (valid ${Math.round(pair.ttlMs / 60000)} min, single use)`)
    console.log(`  pair link   : ${pair.pairUrl}`)
    console.log(`  manual      : host ${pair.publicOrigin}  code ${pair.code}\n`)
  } catch (error) {
    console.error(`[dsh-mobile-mock] pairing code failed: ${error?.message ?? error}`)
  }
}

await printPairing('ready')
const health = gw.healthPayload()
if (!quiet) {
  console.log(`[dsh-mobile-mock] health: gateway ${health.gatewayVersion} · api v${health.apiVersion} · features: ${health.featureList.join(', ')}`)
  console.log('[dsh-mobile-mock] tip: restart the mock (or POST /mobile-api/v1/admin/pair/begin on loopback) for a new pairing code.\n')
}

// Allow refreshing the pairing code from the terminal without restarting.
if (process.stdin.isTTY) {
  process.stdin.setEncoding('utf8')
  process.stdin.on('data', (chunk) => {
    const line = String(chunk).trim().toLowerCase()
    if (line === 'pair' || line === 'p') void printPairing('new pairing code')
    if (line === 'status' || line === 's') {
      console.log(`[dsh-mobile-mock] clients=${gw.hub.clients.size} devices=${gw.store.listDevices().length} sessions=${bridge.sessions.size}`)
    }
    if (line === 'quit' || line === 'q') shutdown()
  })
}

let shuttingDown = false
function shutdown() {
  if (shuttingDown) return
  shuttingDown = true
  try { gw.server?.closeAllConnections?.() } catch { /* ignore */ }
  try { gw.stop() } catch { /* ignore */ }
  process.exit(0)
}
process.on('SIGINT', shutdown)
process.on('SIGTERM', shutdown)
