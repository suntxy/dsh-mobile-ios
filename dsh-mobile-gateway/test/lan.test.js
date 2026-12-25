import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { normalizeConfig } from '../src/config.js'
import { LanChannel, isLanIPv4, listLanAddresses, buildTxtRecords, SERVICE_TYPE } from '../src/lan.js'
import { assertAdminRequest, isDirectLoopback } from '../src/http.js'
import { boot } from './helpers.js'

const IFACES = {
  lo0: [{ family: 'IPv4', internal: true, address: '127.0.0.1', netmask: '255.0.0.0' }],
  en0: [{ family: 'IPv4', internal: false, address: '192.168.31.110', netmask: '255.255.255.0' }],
  utun10: [{ family: 'IPv4', internal: false, address: '100.74.109.58', netmask: '255.255.255.255' }],
  llw0: [{ family: 'IPv4', internal: false, address: '169.254.10.20', netmask: '255.255.0.0' }],
}

function makeFakeChild(pid) {
  const listeners = new Map()
  const child = {
    pid,
    alive: true,
    signals: [],
    on(event, cb) {
      if (!listeners.has(event)) listeners.set(event, [])
      listeners.get(event).push(cb)
      return child
    },
    emit(event, ...args) {
      for (const cb of listeners.get(event) ?? []) cb(...args)
    },
    kill(signal) {
      child.alive = false
      child.signals.push(signal)
      return true
    },
    unref() {},
  }
  return child
}

function makeFakeSpawn() {
  const calls = []
  const children = []
  const spawn = (args) => {
    const child = makeFakeChild(7000 + children.length)
    child.args = args
    children.push(child)
    calls.push(args)
    return child
  }
  return { spawn, calls, children }
}

async function channelWith({ config = {}, fake = makeFakeSpawn(), netIfaces = IFACES } = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-lan-test-'))
  const cfg = normalizeConfig({ port: 30800, bind: '127.0.0.1', stateDir: dir, ...config })
  const logs = []
  const logger = { info: (m) => logs.push(['info', m]), warn: (m) => logs.push(['warn', m]), error: (m) => logs.push(['error', m]) }
  const ch = new LanChannel({
    config: cfg, logger,
    getPort: () => cfg._actualPort ?? 30800,
    getHostName: () => 'Adrians-MacBook-Pro.local',
    netInterfaces: () => netIfaces,
    spawn: fake.spawn,
  })
  return { ch, cfg, fake, logs, cleanup: async () => { ch.teardownSync(); await rm(dir, { recursive: true, force: true }) } }
}

test('LAN address helpers pick a real Wi-Fi/Ethernet IPv4 and skip loopback, tailscale and link-local', () => {
  assert.equal(isLanIPv4('192.168.31.110'), true)
  assert.equal(isLanIPv4('10.0.0.5'), true)
  assert.equal(isLanIPv4('172.20.1.2'), true)
  assert.equal(isLanIPv4('127.0.0.1'), false)
  assert.equal(isLanIPv4('169.254.1.2'), false)
  assert.equal(isLanIPv4('100.74.109.58'), false)
  assert.equal(isLanIPv4('not-an-ip'), false)

  const list = listLanAddresses(IFACES)
  assert.equal(list.length, 1)
  assert.equal(list[0].iface, 'en0')
  assert.equal(list[0].address, '192.168.31.110')
  assert.deepEqual(listLanAddresses({}), [])
  assert.deepEqual(listLanAddresses(null), [])
})

test('LAN channel advertises _dsh-mobile._tcp via dns-sd with txt records and full origin', async () => {
  const fake = makeFakeSpawn()
  const { ch, logs, cleanup } = await channelWith({ fake })
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'ready')
    assert.equal(snap.advertised, true)
    assert.deepEqual(snap.addresses, ['192.168.31.110'])
    assert.deepEqual(snap.origins, ['http://192.168.31.110:30800'])
    assert.equal(snap.serviceType, SERVICE_TYPE)
    assert.equal(snap.serviceName, 'dsh-mobile-Adrians-MacBook-Pro')
    assert.equal(snap.pid, 7000)
    assert.equal(fake.calls.length, 1)
    const args = fake.calls[0]
    assert.deepEqual(args.slice(0, 6), ['-R', 'dsh-mobile-Adrians-MacBook-Pro', '_dsh-mobile._tcp', 'local', '30800', 'name=Adrians-MacBook-Pro'])
    assert.ok(args.includes('version=0.4.20'))
    assert.ok(args.includes('api=1'))
    assert.ok(args.includes('path=/'))
    assert.ok(args.includes('ip=192.168.31.110'))
    assert.deepEqual(buildTxtRecords({ hostName: 'x', port: 1 }).includes('port=1'), true)
    assert.ok(logs.some(([lv, m]) => lv === 'info' && m.includes('lan direct access ready') && m.includes('192.168.31.110:30800')))

    // Second ensure within TTL reuses the same registration.
    await ch.ensure()
    assert.equal(fake.calls.length, 1)

    // Force refresh restarts the advertisement (kills old child first).
    const refreshed = await ch.refresh()
    assert.equal(refreshed.state, 'ready')
    assert.equal(fake.calls.length, 2)
    assert.equal(fake.children[0].alive, false)
    assert.equal(fake.children[1].alive, true)
    assert.equal(fake.children[1].pid, refreshed.pid)

    // Unexpected exit is reported as error and drops advertised flag/origins.
    fake.children[1].emit('exit', 1, null)
    const after = ch.snapshot()
    assert.equal(after.state, 'error')
    assert.equal(after.advertised, false)
    assert.match(after.error, /Bonjour 广播中断/)
  } finally {
    await cleanup()
  }
})

test('LAN channel stays quiet when disabled or when no LAN IPv4 is present', async () => {
  const fake = makeFakeSpawn()
  const disabled = await channelWith({ fake, config: { lanEnabled: false } })
  try {
    const snap = await disabled.ch.ensure()
    assert.equal(snap.state, 'disabled')
    assert.equal(snap.advertised, false)
    assert.deepEqual(snap.origins, [])
    assert.equal(fake.calls.length, 0)
    assert.equal(disabled.ch.resolveBind('127.0.0.1'), '127.0.0.1')
  } finally { await disabled.cleanup() }

  const fake2 = makeFakeSpawn()
  const noNet = await channelWith({ fake: fake2, netIfaces: { lo0: IFACES.lo0 } })
  try {
    const snap = await noNet.ch.ensure()
    assert.equal(snap.state, 'unavailable')
    assert.equal(snap.advertised, false)
    assert.match(snap.error, /未检测到局域网 IPv4 地址/)
    assert.equal(fake2.calls.length, 0)
  } finally { await noNet.cleanup() }
})

test('resolveBind listens on all interfaces when LAN is enabled and bind is loopback', async () => {
  const fake = makeFakeSpawn()
  const { ch, cleanup } = await channelWith({ fake })
  try {
    assert.equal(ch.resolveBind('127.0.0.1'), '0.0.0.0')
    assert.equal(ch.resolveBind('192.168.31.110'), '192.168.31.110')
    assert.equal(ch.resolveBind(''), '0.0.0.0')
  } finally { await cleanup() }
})

test('lan origins are unreachable from admin/pair-begin: direct loopback check rejects LAN clients', () => {
  const lanReq = { socket: { remoteAddress: '192.168.31.50' }, headers: {} }
  assert.equal(isDirectLoopback(lanReq), false)
  assert.throws(() => assertAdminRequest(lanReq, {}), (err) => err.code === 'ADMIN_FORBIDDEN' && err.status === 403)
  const loopReq = { socket: { remoteAddress: '127.0.0.1' }, headers: {} }
  assert.equal(isDirectLoopback(loopReq), true)
  assert.doesNotThrow(() => assertAdminRequest(loopReq, {}))
  // proxied loopback (tailscale serve / reverse proxy) is still not a direct loopback
  assert.equal(isDirectLoopback({ socket: { remoteAddress: '127.0.0.1' }, headers: { 'x-forwarded-for': '100.64.0.9' } }), false)
})

test('gateway exposes LAN endpoint first, builds pair link with candidates, and completes pairing with endpoints', async () => {
  const fake = makeFakeSpawn()
  const tailscale = { run: async (args) => { if (args[0] === 'status') return { stdout: JSON.stringify({ BackendState: 'NeedsLogin', Self: { DNSName: '', Online: false } }) }; throw new Error('unexpected') }, runSync: () => {} }
  const app = await boot({
    config: { publicUrl: '', autoTailscale: true, lanEnabled: true, lanBind: '127.0.0.1' },
    tailscale,
    lan: {
      getHostName: () => 'Adrians-MacBook-Pro.local',
      netInterfaces: () => IFACES,
      spawn: fake.spawn,
    },
  })
  try {
    const lanOrigin = `http://192.168.31.110:${app.port}`
    const loopback = `http://127.0.0.1:${app.port}`

    const status = await app.api('GET', '/mobile-api/v1/admin/status')
    assert.equal(status.status, 200)
    assert.equal(status.body.lan.state, 'ready')
    assert.equal(status.body.lan.advertised, true)
    assert.deepEqual(status.body.lan.addresses, ['192.168.31.110'])
    assert.equal(status.body.lanOrigin, lanOrigin)
    assert.equal(status.body.primaryOrigin, lanOrigin)
    assert.equal(status.body.publicOrigin, '')
    assert.deepEqual(status.body.endpoints.map(e => e.kind), ['lan', 'loopback'])
    assert.equal(status.body.endpoints[0].origin, lanOrigin)

    const begin = await app.api('POST', '/mobile-api/v1/pair/begin')
    assert.equal(begin.status, 200)
    assert.equal(begin.body.primaryOrigin, lanOrigin)
    assert.equal(begin.body.lanOrigin, lanOrigin)
    assert.equal(begin.body.publicOrigin, '')
    assert.match(begin.body.instructions, /局域网/)
    const expectedPrefix = 'dshmobile://pair?host=' + encodeURIComponent(lanOrigin) + '&code=' + begin.body.code + '&endpoints='
    assert.ok(begin.body.pairUrl.startsWith(expectedPrefix), begin.body.pairUrl)
    const link = new URL(begin.body.pairUrl)
    assert.equal(link.protocol, 'dshmobile:')
    assert.equal(link.searchParams.get('host'), lanOrigin)
    assert.deepEqual(link.searchParams.get('endpoints').split(','), [lanOrigin, loopback])
    assert.deepEqual(begin.body.candidates, [lanOrigin, loopback])

    const complete = await app.api('POST', '/mobile-api/v1/pair/complete', { body: { code: begin.body.code, deviceName: 'LAN iPhone' } })
    assert.equal(complete.status, 200)
    assert.equal(complete.body.primaryOrigin, lanOrigin)
    assert.deepEqual(complete.body.endpoints.map(e => e.origin), [lanOrigin, loopback])
    assert.equal(fake.calls.length, 1)

    const refreshed = await app.api('POST', '/mobile-api/v1/admin/lan/refresh')
    assert.equal(refreshed.status, 200)
    assert.equal(refreshed.body.ok, true)
    assert.equal(refreshed.body.lan.state, 'ready')
    assert.equal(fake.calls.length, 2)
  } finally {
    await app.close()
  }
  // gateway.stop() tears down the Bonjour advertisement
  assert.equal(fake.children[fake.children.length - 1].alive, false)
})

test('gateway prefers LAN over Tailscale and keeps both candidates for fallback', async () => {
  const fake = makeFakeSpawn()
  const web = { 'my-mac.tail123.ts.net:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3091' } } } }
  const tailscale = { run: async (args) => {
    if (args[0] === 'status') return { stdout: JSON.stringify({ BackendState: 'Running', Self: { DNSName: 'my-mac.tail123.ts.net.', Online: true } }) }
    if (args[0] === 'serve' && args[1] === 'status') return { stdout: JSON.stringify({ TCP: { '443': { HTTPS: true } }, Web: web }) }
    if (args[0] === 'serve' && args.includes('--bg')) {
      const path = args.find(a => a.startsWith('--set-path='))?.split('=')[1]
      web['my-mac.tail123.ts.net:443'].Handlers[path] = { Proxy: args[args.length - 1] }
      return { stdout: '' }
    }
    if (args[0] === 'serve' && args.includes('off')) return { stdout: '' }
    throw new Error(`unexpected tailscale args: ${args.join(' ')}`)
  }, runSync: () => {} }
  const app = await boot({
    config: { publicUrl: '', autoTailscale: true, lanEnabled: true, lanBind: '127.0.0.1' },
    tailscale,
    lan: { getHostName: () => 'Adrians-MacBook-Pro.local', netInterfaces: () => IFACES, spawn: fake.spawn },
  })
  try {
    const lanOrigin = `http://192.168.31.110:${app.port}`
    const tsOrigin = 'https://my-mac.tail123.ts.net/dsh-mobile'
    const begin = await app.api('POST', '/mobile-api/v1/pair/begin')
    assert.equal(begin.body.publicOrigin, tsOrigin)
    assert.equal(begin.body.primaryOrigin, lanOrigin)
    assert.equal(begin.body.lanOrigin, lanOrigin)
    assert.deepEqual(begin.body.endpoints.map(e => e.kind), ['lan', 'tailscale', 'loopback'])
    assert.deepEqual(begin.body.endpoints.map(e => e.origin), [lanOrigin, tsOrigin, `http://127.0.0.1:${app.port}`])
    assert.equal(new URL(begin.body.pairUrl).searchParams.get('host'), lanOrigin)
  } finally {
    await app.close()
  }
})

test('gateway with LAN unavailable and Tailscale disconnected yields empty pair link with clear guidance', async () => {
  const fake = makeFakeSpawn()
  const tailscale = { run: async (args) => { if (args[0] === 'status') return { stdout: JSON.stringify({ BackendState: 'NeedsLogin', Self: { DNSName: '', Online: false } }) }; throw new Error('unexpected') }, runSync: () => {} }
  const app = await boot({
    config: { publicUrl: '', autoTailscale: true, lanEnabled: true, lanBind: '127.0.0.1' },
    tailscale,
    lan: { getHostName: () => 'mac', netInterfaces: () => ({ lo0: IFACES.lo0 }), spawn: fake.spawn },
  })
  try {
    const begin = await app.api('POST', '/mobile-api/v1/pair/begin')
    assert.equal(begin.status, 200)
    assert.equal(begin.body.primaryOrigin, '')
    assert.equal(begin.body.pairUrl, '')
    assert.equal(begin.body.lan.state, 'unavailable')
    assert.match(begin.body.instructions, /自动通道尚未就绪/)
    assert.match(begin.body.instructions, /NeedsLogin/)
    assert.equal(fake.calls.length, 0)
  } finally {
    await app.close()
  }
})
