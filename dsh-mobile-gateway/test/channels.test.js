import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm, readFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  ChannelReports, computeChannelStatus, sanitizeChannelReport, sanitizeProbe, PHONE_REPORT_FRESH_MS,
} from '../src/channels.js'
import { classifyRequestChannel } from '../src/http.js'
import { boot } from './helpers.js'

const NOW = 1_800_000_000_000
const P = '/mobile-api/v1'

const LAN_READY = {
  state: 'ready', enabled: true, advertised: true,
  addresses: ['192.168.31.110'], origins: ['http://192.168.31.110:30800'],
  serviceType: '_dsh-mobile._tcp', serviceName: 'dsh-mobile-mac', error: null,
}
const LAN_DISABLED = { state: 'disabled', enabled: false, advertised: false, addresses: [], origins: [], error: null }
const TS_READY = {
  state: 'ready', mode: 'auto', publicOrigin: 'https://mac.tail123.ts.net/dsh-mobile', port: 443, path: '/dsh-mobile',
  reusedOpenPort: true, mountAdded: true, error: null,
  tailscale: { installed: true, backendState: 'Running', dnsName: 'mac.tail123.ts.net', selfOnline: true },
}
const TS_OFFLINE = {
  state: 'disconnected', mode: 'auto', publicOrigin: '', port: null, path: '', error: 'Tailscale 未连接（Stopped）',
  tailscale: { installed: true, backendState: 'Stopped', dnsName: '', selfOnline: false },
}
const TS_MISSING = {
  state: 'unavailable', mode: 'auto', publicOrigin: '', port: null, path: '', error: '未检测到可用的 Tailscale：ENOENT',
  tailscale: { installed: false, backendState: '', dnsName: '', selfOnline: false },
}

const DEVICES = [{ deviceId: 'dev_a', name: 'Audit iPhone' }]
const client = (via, over = {}) => ({ deviceId: 'dev_a', deviceName: 'Audit iPhone', via, connectedAt: NOW - 5000, lastSeenAt: NOW - 1000, ...over })
const report = (kind, ok, over = {}) => ({
  deviceId: 'dev_a', deviceName: 'Audit iPhone', current: 'tailscale', via: 'tailscale', at: NOW - 1000,
  probes: [{ kind, ok, origin: '', latencyMs: ok ? 23 : null, error: ok ? null : '连接超时', hint: ok ? null : '请确认同一 Wi‑Fi', checkedAt: NOW - 1000, ...over }],
})

// ------------------------------------------------------------------ pure helpers

test('classifyRequestChannel: loopback / lan / proxied tailscale / unknown', () => {
  assert.equal(classifyRequestChannel({ headers: {}, socket: { remoteAddress: '127.0.0.1' } }), 'loopback')
  assert.equal(classifyRequestChannel({ headers: {}, socket: { remoteAddress: '::ffff:127.0.0.1' } }), 'loopback')
  assert.equal(classifyRequestChannel({ headers: {}, socket: { remoteAddress: '::1' } }), 'loopback')
  assert.equal(classifyRequestChannel({ headers: {}, socket: { remoteAddress: '192.168.31.55' } }), 'lan')
  assert.equal(classifyRequestChannel({ headers: {}, socket: { remoteAddress: '100.64.0.9' } }), 'lan')
  assert.equal(classifyRequestChannel({ headers: { 'x-forwarded-for': '100.64.0.9' }, socket: { remoteAddress: '127.0.0.1' } }), 'tailscale')
  assert.equal(classifyRequestChannel({ headers: { 'x-forwarded-proto': 'https' }, socket: { remoteAddress: '127.0.0.1' } }), 'tailscale')
  assert.equal(classifyRequestChannel({ headers: { 'tailscale-user-login': 'a@b' }, socket: { remoteAddress: '127.0.0.1' } }), 'tailscale')
  assert.equal(classifyRequestChannel({ headers: { 'x-dsh-via': 'host' }, socket: { remoteAddress: '127.0.0.1' } }), 'tailscale')
  assert.equal(classifyRequestChannel({ headers: {}, socket: {} }), 'unknown')
  assert.equal(classifyRequestChannel(null), 'unknown')
})

test('sanitizeChannelReport: drops bad probes, coerces booleans, truncates text, falls back current', () => {
  assert.equal(sanitizeProbe({ kind: 'bogus', ok: true }), null)
  assert.equal(sanitizeProbe(null), null)
  const probe = sanitizeProbe({ kind: 'lan', ok: 1, origin: 'x'.repeat(400), latencyMs: 999999, error: 'e'.repeat(400), checkedAt: 'nope' }, 1234)
  assert.equal(probe.ok, false) // strict === true
  assert.equal(probe.origin.length, 300)
  assert.equal(probe.latencyMs, null)
  assert.equal(probe.error.length, 240)
  assert.equal(probe.checkedAt, 1234)

  const rep = sanitizeChannelReport({
    current: 'weird',
    appVersion: '0.4.1',
    platform: 'iOS',
    probes: [
      { kind: 'lan', ok: false, error: 'timeout', hint: 'same wifi' },
      { kind: 'lan', ok: true }, // duplicate kind ignored
      { kind: 'tailscale', ok: true, latencyMs: 42.6 },
      { kind: 'nope', ok: true },
    ],
  }, { device: { deviceId: 'dev_a', name: 'Audit iPhone' }, via: 'tailscale', now: NOW })
  assert.equal(rep.deviceId, 'dev_a')
  assert.equal(rep.current, 'tailscale')
  assert.equal(rep.via, 'tailscale')
  assert.equal(rep.probes.length, 2)
  assert.deepEqual(rep.probes.map(p => p.kind), ['lan', 'tailscale'])
  assert.equal(rep.probes[1].latencyMs, 43)
  assert.equal(rep.at, NOW)

  // 8-probe cap and non-array probes tolerated
  const many = sanitizeChannelReport({ probes: Array.from({ length: 20 }, () => ({ kind: 'lan', ok: true })), current: 'lan' }, { device: { deviceId: 'd' }, via: 'lan', now: NOW })
  assert.equal(many.probes.length, 1)
  const empty = sanitizeChannelReport('nope', { device: { deviceId: 'd' }, via: 'lan', now: NOW })
  assert.equal(empty.current, 'lan')
  assert.deepEqual(empty.probes, [])
})

test('ChannelReports: persists to stateDir and prunes removed devices', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-ch-reports-'))
  try {
    const a = new ChannelReports({ stateDir: dir })
    await a.init()
    await a.set(sanitizeChannelReport({ probes: [{ kind: 'lan', ok: true, latencyMs: 12 }] }, { device: { deviceId: 'dev_a', name: 'A' }, via: 'lan', now: NOW }))
    await a.set(sanitizeChannelReport({ probes: [{ kind: 'tailscale', ok: false, error: 'timeout' }] }, { device: { deviceId: 'dev_b', name: 'B' }, via: 'tailscale', now: NOW }))
    const raw = JSON.parse(await readFile(join(dir, 'channel-reports.json'), 'utf8'))
    assert.equal(raw.version, 1)
    assert.deepEqual(Object.keys(raw.reports).sort(), ['dev_a', 'dev_b'])

    const b = new ChannelReports({ stateDir: dir })
    await b.init()
    assert.equal(b.list().length, 2)
    assert.equal(b.get('dev_a').probes[0].kind, 'lan')
    assert.equal(b.prune(new Set(['dev_b'])), true)
    assert.equal(b.list().length, 1)
    assert.equal(b.get('dev_a'), null)
    await b._writeChain
    await a._writeChain
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

// ------------------------------------------------------------------ computeChannelStatus

test('channel status: LAN ready but no phone yet → ready + actionable LAN hint', () => {
  const s = computeChannelStatus({ lanSnap: LAN_READY, channelSnap: TS_READY, lanEnabled: true, devices: DEVICES, clients: [], reports: [], now: NOW })
  assert.equal(s.lan.status, 'ready')
  assert.equal(s.lan.ok, false)
  assert.equal(s.lan.localReady, true)
  assert.equal(s.lan.origin, 'http://192.168.31.110:30800')
  assert.ok(s.lan.hintCodes.includes('lan_waiting_phone'))
  assert.match(s.lan.hints[0], /同一 Wi‑Fi/)
  assert.equal(s.tailscale.status, 'ready')
  assert.ok(s.tailscale.hintCodes.includes('tailscale_waiting_phone'))
  assert.equal(s.current, null)
})

test('channel status: phone connected over LAN → ok, current lan, no phone hints', () => {
  const s = computeChannelStatus({ lanSnap: LAN_READY, channelSnap: TS_READY, lanEnabled: true, devices: DEVICES, clients: [client('lan')], reports: [], now: NOW })
  assert.equal(s.lan.status, 'ok')
  assert.equal(s.lan.ok, true)
  assert.equal(s.lan.phoneConnected, true)
  assert.equal(s.lan.devices.length, 1)
  assert.equal(s.lan.devices[0].deviceName, 'Audit iPhone')
  assert.deepEqual(s.lan.hintCodes, [])
  assert.equal(s.current, 'lan')
  assert.deepEqual(s.connections, { lan: 1, tailscale: 0, loopback: 0 })
  // Tailscale is ready but not in use → still hinting to connect over Tailscale
  assert.equal(s.tailscale.status, 'ready')
  assert.ok(s.tailscale.hintCodes.includes('tailscale_waiting_phone'))
})

test('channel status: phone connected over Tailscale → tailscale ok, LAN hint mentions failed probes', () => {
  const s = computeChannelStatus({
    lanSnap: LAN_READY, channelSnap: TS_READY, lanEnabled: true, devices: DEVICES,
    clients: [client('tailscale')], reports: [report('lan', false), report('tailscale', true)], now: NOW,
  })
  assert.equal(s.tailscale.status, 'ok')
  assert.equal(s.tailscale.ok, true)
  assert.equal(s.current, 'tailscale')
  assert.equal(s.lan.status, 'ready')
  assert.equal(s.lan.phoneReport.ok, false)
  assert.equal(s.lan.phoneReport.fresh, true)
  assert.ok(s.lan.hintCodes.includes('lan_phone_failed'))
  assert.match(s.lan.hints.join('\n'), /手机最近一次经局域网连接失败：连接超时/)
  assert.match(s.lan.hints.join('\n'), /手机端提示：请确认同一 Wi‑Fi/)
  assert.deepEqual(s.tailscale.hintCodes, [])
})

test('channel status: stale phone report stops counting as connected', () => {
  const old = NOW - PHONE_REPORT_FRESH_MS - 1000
  const staleReport = {
    deviceId: 'dev_a', deviceName: 'Audit iPhone', current: 'lan', via: 'lan', at: old,
    probes: [{ kind: 'lan', ok: true, origin: '', latencyMs: 12, error: null, hint: null, checkedAt: old }],
  }
  const s = computeChannelStatus({ lanSnap: LAN_READY, channelSnap: TS_OFFLINE, lanEnabled: true, devices: DEVICES, clients: [], reports: [staleReport], now: NOW })
  assert.equal(s.lan.phoneReport.fresh, false)
  assert.equal(s.lan.ok, false)
  assert.equal(s.lan.status, 'ready')
  assert.ok(s.lan.hintCodes.includes('lan_waiting_phone'))
})

test('channel status: LAN disabled / no address / bonjour error / self-check failure', () => {
  const disabled = computeChannelStatus({ lanSnap: LAN_DISABLED, channelSnap: TS_OFFLINE, lanEnabled: false, devices: DEVICES, now: NOW })
  assert.equal(disabled.lan.status, 'disabled')
  assert.deepEqual(disabled.lan.hintCodes, ['lan_disabled'])

  const noAddr = computeChannelStatus({
    lanSnap: { state: 'unavailable', enabled: true, addresses: [], origins: [], error: '未检测到局域网地址' },
    channelSnap: TS_OFFLINE, lanEnabled: true, devices: DEVICES, now: NOW,
  })
  assert.equal(noAddr.lan.status, 'failed')
  assert.ok(noAddr.lan.hintCodes.includes('lan_no_address'))
  assert.match(noAddr.lan.hints[0], /未检测到局域网 IP 地址/)

  const bonjourErr = computeChannelStatus({
    lanSnap: { state: 'error', enabled: true, addresses: [], origins: [], error: 'dns-sd exited 1' },
    channelSnap: TS_OFFLINE, lanEnabled: true, devices: DEVICES, now: NOW,
  })
  assert.equal(bonjourErr.lan.status, 'failed')
  assert.ok(bonjourErr.lan.hintCodes.includes('lan_local_error'))

  const selfFail = computeChannelStatus({
    lanSnap: LAN_READY, channelSnap: TS_OFFLINE, lanEnabled: true, devices: DEVICES, clients: [client('lan')],
    selfCheck: { at: NOW, lan: { ok: false, at: NOW, latencyMs: 1800, error: '超时（1800 ms 内无响应）', origin: 'http://192.168.31.110:30800' } },
    now: NOW,
  })
  assert.equal(selfFail.lan.status, 'failed')
  assert.equal(selfFail.lan.ok, false)
  assert.equal(selfFail.lan.reachable, false)
  assert.equal(selfFail.lan.selfCheck.ok, false)
  assert.ok(selfFail.lan.hintCodes.includes('lan_selfcheck_failed'))
  assert.match(selfFail.lan.hints[0], /防火墙/)
})

test('channel status: no paired device → LAN asks to pair instead of waiting for a phone', () => {
  const s = computeChannelStatus({ lanSnap: LAN_READY, channelSnap: TS_OFFLINE, lanEnabled: true, devices: [], now: NOW })
  assert.ok(s.lan.hintCodes.includes('lan_no_device'))
  assert.equal(s.tailscale.hintCodes.includes('tailscale_waiting_phone'), false)
})

test('channel status: Tailscale offline / missing / channel error / self-check failure', () => {
  const offline = computeChannelStatus({ lanSnap: LAN_READY, channelSnap: TS_OFFLINE, lanEnabled: true, devices: DEVICES, now: NOW })
  assert.equal(offline.tailscale.status, 'failed')
  assert.equal(offline.tailscale.localState, 'disconnected')
  assert.ok(offline.tailscale.hintCodes.includes('tailscale_offline'))
  assert.match(offline.tailscale.hints[0], /Stopped/)

  const missing = computeChannelStatus({ lanSnap: LAN_READY, channelSnap: TS_MISSING, lanEnabled: true, devices: DEVICES, now: NOW })
  assert.ok(missing.tailscale.hintCodes.includes('tailscale_not_installed'))

  const err = computeChannelStatus({
    lanSnap: LAN_READY,
    channelSnap: { state: 'error', mode: 'auto', publicOrigin: '', error: 'Tailscale 已开放端口 :443，但路径 /dsh-mobile 已被其它服务占用', tailscale: { installed: true, backendState: 'Running' } },
    lanEnabled: true, devices: DEVICES, now: NOW,
  })
  assert.equal(err.tailscale.status, 'failed')
  assert.ok(err.tailscale.hintCodes.includes('tailscale_channel_error'))
  assert.match(err.tailscale.hints[0], /已被其它服务占用/)

  const selfFail = computeChannelStatus({
    lanSnap: LAN_READY, channelSnap: TS_READY, lanEnabled: true, devices: DEVICES, clients: [client('tailscale')],
    selfCheck: { at: NOW, tailscale: { ok: false, at: NOW, latencyMs: 3000, error: '超时（3000 ms 内无响应）', origin: 'https://mac.tail123.ts.net/dsh-mobile' } },
    now: NOW,
  })
  assert.equal(selfFail.tailscale.status, 'failed')
  assert.equal(selfFail.tailscale.ok, false)
  assert.ok(selfFail.tailscale.hintCodes.includes('tailscale_selfcheck_failed'))
})

test('channel status: explicit publicUrl mode counts as Tailscale-ready', () => {
  const explicit = {
    state: 'ready', mode: 'explicit', publicOrigin: 'https://my-host.example/dsh-mobile', port: 443, path: '/dsh-mobile', error: null,
    tailscale: { installed: null, backendState: '', dnsName: '', selfOnline: false },
  }
  const s = computeChannelStatus({ lanSnap: LAN_DISABLED, channelSnap: explicit, lanEnabled: false, devices: DEVICES, clients: [client('tailscale')], now: NOW })
  assert.equal(s.tailscale.status, 'ok')
  assert.equal(s.tailscale.origin, 'https://my-host.example/dsh-mobile')
  assert.equal(s.current, 'tailscale')
})

// ------------------------------------------------------------------ HTTP integration

test('HTTP: /me + admin status expose channels; phone report drives phoneConnected / hints', async () => {
  const app = await boot({
    config: { publicUrl: 'http://127.0.0.1:1' },
  })
  try {
    const paired = await app.pair('Report iPhone')
    const token = paired.token
    assert.equal(paired.gatewayVersion, '0.4.17')
    assert.ok(paired.me.channels, 'pair/complete me includes channels')
    assert.equal(paired.me.channels.lan.status, 'disabled')

    // /me carries the same channels block
    const me = await app.api('GET', `${P}/me`, { token })
    assert.equal(me.status, 200)
    assert.equal(me.body.channels.lan.status, 'disabled')
    assert.equal(typeof me.body.channels.checkedAt, 'number')

    // admin status exposes channels + per-device channel presence
    const status = await app.api('GET', `${P}/admin/status`)
    assert.equal(status.status, 200)
    assert.equal(status.body.channels.lan.status, 'disabled')
    assert.equal(status.body.channels.current, null)
    assert.equal(status.body.connectedClients, 0)

    // unauthenticated report is rejected
    const anon = await app.api('POST', `${P}/channel/report`, { body: { probes: [] } })
    assert.equal(anon.status, 401)

    // phone uploads probe results: LAN failed (timeout), tailscale ok
    const rep = await app.api('POST', `${P}/channel/report`, {
      token,
      body: {
        current: 'tailscale',
        appVersion: '0.4.1',
        platform: 'iOS',
        probes: [
          { kind: 'lan', ok: false, origin: 'http://192.168.31.110:30800', error: '连接超时', hint: '请确认 iPhone 与 Mac 在同一 Wi‑Fi', checkedAt: Date.now() },
          { kind: 'tailscale', ok: true, origin: 'http://127.0.0.1:1', latencyMs: 31 },
        ],
      },
    })
    assert.equal(rep.status, 200)
    assert.equal(rep.body.ok, true)
    assert.equal(rep.body.channels.tailscale.ok, true)
    assert.equal(rep.body.channels.tailscale.status, 'ok')
    assert.equal(rep.body.channels.tailscale.phoneReport.ok, true)
    assert.equal(rep.body.channels.tailscale.phoneReport.latencyMs, 31)
    assert.equal(rep.body.channels.tailscale.phoneReport.deviceName, 'Report iPhone')
    assert.equal(rep.body.channels.tailscale.phoneReport.fresh, true)

    // status endpoint now reflects the uploaded report
    const after = await app.api('GET', `${P}/admin/status`)
    assert.equal(after.body.channels.tailscale.status, 'ok')
    assert.equal(after.body.channels.tailscale.phoneReport.ok, true)
    assert.match(after.body.channels.lan.hints.join('\n'), /局域网直连已关闭/)
    assert.deepEqual(after.body.channels.lan.hintCodes, ['lan_disabled'])

    // persisted to stateDir
    const raw = JSON.parse(await readFile(join(app.dir, 'channel-reports.json'), 'utf8'))
    assert.equal(raw.reports[paired.deviceId].appVersion, '0.4.1')

    // revoking the device drops its report
    const rev = await app.api('DELETE', `${P}/admin/devices/${paired.deviceId}`)
    assert.equal(rev.status, 200)
    const final = await app.api('GET', `${P}/admin/status`)
    assert.equal(final.body.channels.tailscale.phoneReport, null)
  } finally {
    await app.close()
  }
})

test('HTTP: websocket clients are tagged with their transport; device presence lists channel', async () => {
  const app = await boot()
  try {
    const paired = await app.pair('WS iPhone')
    const dev = app.connectWs(paired.token)
    await dev.open()
    await dev.waitFor(f => f.type === 'hello', { label: 'hello' })

    const status = await app.api('GET', `${P}/admin/status`)
    assert.equal(status.body.connectedClients, 1)
    assert.equal(status.body.channels.current, 'loopback')
    assert.deepEqual(status.body.channels.connections, { lan: 0, tailscale: 0, loopback: 1 })

    const devices = await app.api('GET', `${P}/admin/devices`)
    const d = devices.body.devices.find(x => x.deviceId === paired.deviceId)
    assert.equal(d.online, true)
    assert.equal(d.channel, 'loopback')
    assert.deepEqual(d.channels, { lan: 0, tailscale: 0, loopback: 1 })

    dev.close()
  } finally {
    await app.close()
  }
})

test('HTTP: admin channels/check runs the gateway self-check with an injectable fetch', async () => {
  const calls = []
  const fakeFetch = async (url, init) => {
    calls.push({ url, method: init?.method, selfCheck: init?.headers?.['x-dsh-selfcheck'] })
    if (String(url).includes('fail')) throw Object.assign(new Error('connect ECONNREFUSED'), { code: 'ECONNREFUSED' })
    return { ok: true, status: 200 }
  }
  const app = await boot({ fetchImpl: fakeFetch })
  try {
    const check = await app.api('POST', `${P}/admin/channels/check`)
    assert.equal(check.status, 200)
    assert.equal(check.body.ok, true)
    // default boot config: explicit publicUrl https://test-host.tailnet.ts.net:8443 → tailscale target only
    assert.equal(calls.length, 1)
    assert.equal(calls[0].url, 'https://test-host.tailnet.ts.net:8443/mobile-api/v1/health')
    assert.equal(calls[0].selfCheck, '1')
    assert.equal(check.body.selfCheck.tailscale.ok, true)
    assert.equal(typeof check.body.selfCheck.tailscale.latencyMs, 'number')
    assert.equal(check.body.channels.tailscale.selfCheck.ok, true)
    assert.equal(check.body.channels.tailscale.reachable, true)
    assert.equal(check.body.channels.tailscale.status, 'ready')

    // non-loopback callers are still rejected from admin routes
    const remote = await app.api('POST', `${P}/admin/channels/check`, { headers: { 'x-forwarded-for': '100.64.0.7' } })
    assert.equal(remote.status, 403)
  } finally {
    await app.close()
  }
})
