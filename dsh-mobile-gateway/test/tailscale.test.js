import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm, readFile } from 'node:fs/promises'
import { existsSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { normalizeConfig } from '../src/config.js'
import {
  TailscaleChannel, parseServeStatus, targetMatches, normalizeServePath,
} from '../src/tailscale.js'
import { boot } from './helpers.js'

/** In-memory fake of the tailscale CLI (status + serve status/add/remove). */
function makeFakeTailscale({ backendState = 'Running', dns = 'my-mac.tail123.ts.net.', online = true, web = null, failAdd = false } = {}) {
  const calls = []
  const state = { web: web ? JSON.parse(JSON.stringify(web)) : {} }
  async function run(args) {
    calls.push(args)
    if (args[0] === 'status' && args[1] === '--json') {
      return { stdout: JSON.stringify({ BackendState: backendState, Self: { DNSName: dns, Online: online } }) }
    }
    if (args[0] === 'serve' && args[1] === 'status') {
      const TCP = {}
      for (const key of Object.keys(state.web)) {
        const port = key.slice(key.lastIndexOf(':') + 1)
        TCP[port] = { HTTPS: true }
      }
      return { stdout: JSON.stringify({ TCP, Web: state.web }) }
    }
    if (args[0] === 'serve' && args[1] === '--bg') {
      if (failAdd) throw new Error('tailscale serve failed: permission denied')
      const port = args.find(a => a.startsWith('--https='))?.split('=')[1]
      const path = args.find(a => a.startsWith('--set-path='))?.split('=')[1]
      const target = args[args.length - 1]
      const host = String(dns || 'my-mac.tail123.ts.net.').replace(/\.$/, '')
      const key = `${host}:${port}`
      state.web[key] = state.web[key] || { Handlers: {} }
      state.web[key].Handlers[path] = { Proxy: target }
      return { stdout: '' }
    }
    if (args[0] === 'serve' && args.includes('off')) {
      const port = args.find(a => a.startsWith('--https='))?.split('=')[1]
      const path = args.find(a => a.startsWith('--set-path='))?.split('=')[1]
      const host = String(dns || 'my-mac.tail123.ts.net.').replace(/\.$/, '')
      const entry = state.web[`${host}:${port}`]
      if (entry) delete entry.Handlers[path]
      return { stdout: '' }
    }
    throw new Error(`unexpected tailscale args: ${args.join(' ')}`)
  }
  return { calls, state, run, runSync: (args) => { calls.push(['sync', ...args]); return run(args) } }
}

async function channelWith(fake, overrides = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-ts-test-'))
  const config = normalizeConfig({ port: 30800, bind: '127.0.0.1', stateDir: dir, ...overrides })
  const logs = []
  const logger = { info: (m) => logs.push(['info', m]), warn: (m) => logs.push(['warn', m]), error: (m) => logs.push(['error', m]) }
  const ch = new TailscaleChannel({
    config, logger, getPort: () => overrides._actualPort ?? 30800, run: fake.run, runSync: fake.runSync,
  })
  return { ch, dir, logs, config, cleanup: () => rm(dir, { recursive: true, force: true }) }
}

const EXISTING_443 = {
  'my-mac.tail123.ts.net:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3091' } } },
}

test('parseServeStatus + path/target helpers', () => {
  const parsed = parseServeStatus(JSON.stringify({
    TCP: { '443': { HTTPS: true } },
    Web: { 'host.ts.net:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3091/' }, '/dsh-mobile/': { Proxy: 'http://127.0.0.1:30800' } } } },
  }))
  assert.equal(parsed.listeners.length, 1)
  assert.equal(parsed.listeners[0].port, 443)
  assert.equal(parsed.listeners[0].handlers['/'], 'http://127.0.0.1:3091')
  assert.equal(parsed.listeners[0].handlers['/dsh-mobile'], 'http://127.0.0.1:30800')
  assert.deepEqual(parseServeStatus('').listeners, [])
  assert.deepEqual(parseServeStatus('not json').listeners, [])
  assert.equal(normalizeServePath('dsh-mobile/'), '/dsh-mobile')
  assert.equal(normalizeServePath('/a//b/'), '/a/b')
  assert.equal(normalizeServePath(''), '/dsh-mobile')
  assert.equal(targetMatches('http://127.0.0.1:30800/', 'http://127.0.0.1:30800'), true)
  assert.equal(targetMatches('http://localhost:30800', 'http://127.0.0.1:30800'), true)
  assert.equal(targetMatches('http://127.0.0.1:3091', 'http://127.0.0.1:30800'), false)
})

test('auto channel reuses the already-open HTTPS :443 and mounts a sub-path (no 8443, never reset)', async () => {
  const fake = makeFakeTailscale({ web: EXISTING_443 })
  const { ch, cleanup, logs } = await channelWith(fake)
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'ready')
    assert.equal(snap.mode, 'auto')
    assert.equal(snap.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile')
    assert.ok(!snap.publicOrigin.includes('8443'))
    assert.equal(snap.port, 443)
    assert.equal(snap.path, '/dsh-mobile')
    assert.equal(snap.reusedOpenPort, true)
    assert.equal(snap.openedNewPort, false)
    assert.equal(snap.mountAdded, true)
    assert.equal(snap.error, null)
    // add command used the existing port + sub-path, existing "/" handler untouched
    const addCall = fake.calls.find(c => c[0] === 'serve' && c.includes('--bg'))
    assert.deepEqual(addCall, ['serve', '--bg', '--https=443', '--set-path=/dsh-mobile', 'http://127.0.0.1:30800'])
    assert.ok(fake.calls.every(c => !c.includes('reset')), 'never calls tailscale serve reset')
    assert.equal(fake.state.web['my-mac.tail123.ts.net:443'].Handlers['/'].Proxy, 'http://127.0.0.1:3091')
    assert.deepEqual(fake.state.web['my-mac.tail123.ts.net:443'].Handlers['/dsh-mobile'], { Proxy: 'http://127.0.0.1:30800' })
    assert.ok(logs.some(([lv, m]) => lv === 'info' && m.includes('phone access channel ready')))
  } finally { await cleanup() }
})

test('second ensure is idempotent, teardown removes only our mount', async () => {
  const fake = makeFakeTailscale({ web: EXISTING_443 })
  const { ch, cleanup } = await channelWith(fake)
  try {
    await ch.ensure()
    const snap2 = await ch.ensure({ force: true })
    assert.equal(snap2.state, 'ready')
    assert.equal(snap2.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile')
    assert.equal(snap2.mountAdded, false)
    assert.equal(snap2.mountAlreadyPresent, true)
    assert.equal(fake.calls.filter(c => c[0] === 'serve' && c.includes('--bg')).length, 1)

    const removed = ch.teardownSync()
    assert.equal(removed, true)
    const offCall = fake.calls.find(c => c[0] === 'sync')
    assert.deepEqual(offCall, ['sync', 'serve', '--https=443', '--set-path=/dsh-mobile', 'off'])
    assert.equal(fake.state.web['my-mac.tail123.ts.net:443'].Handlers['/'].Proxy, 'http://127.0.0.1:3091')
    assert.equal(fake.state.web['my-mac.tail123.ts.net:443'].Handlers['/dsh-mobile'], undefined)
  } finally { await cleanup() }
})

test('reuses another already-open HTTPS port (not 443) instead of opening 8443', async () => {
  const fake = makeFakeTailscale({
    web: {
      'my-mac.tail123.ts.net:8444': { Handlers: { '/app': { Proxy: 'http://127.0.0.1:4000' } } },
      'my-mac.tail123.ts.net:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3091' } } },
    },
  })
  // Even when :443 exists we prefer :443; now test only non-443 exists:
  const fake2 = makeFakeTailscale({ web: { 'my-mac.tail123.ts.net:8444': { Handlers: { '/app': { Proxy: 'http://127.0.0.1:4000' } } } } })
  const a = await channelWith(fake); const b = await channelWith(fake2)
  try {
    assert.equal((await a.ch.ensure()).port, 443)
    const snap = await b.ch.ensure()
    assert.equal(snap.state, 'ready')
    assert.equal(snap.port, 8444)
    assert.equal(snap.publicOrigin, 'https://my-mac.tail123.ts.net:8444/dsh-mobile')
    assert.equal(snap.reusedOpenPort, true)
    assert.deepEqual(fake2.calls.find(c => c[0] === 'serve' && c.includes('--bg')), ['serve', '--bg', '--https=8444', '--set-path=/dsh-mobile', 'http://127.0.0.1:30800'])
    assert.equal(fake2.state.web['my-mac.tail123.ts.net:8444'].Handlers['/app'].Proxy, 'http://127.0.0.1:4000')
  } finally { await a.cleanup(); await b.cleanup() }
})

test('no existing serve listener: mounts on standard HTTPS :443, still no custom port', async () => {
  const fake = makeFakeTailscale({ web: {} })
  const { ch, cleanup } = await channelWith(fake)
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'ready')
    assert.equal(snap.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile')
    assert.equal(snap.reusedOpenPort, false)
    assert.equal(snap.openedNewPort, true)
    assert.equal(snap.mountAdded, true)
    assert.deepEqual(fake.calls.find(c => c[0] === 'serve' && c.includes('--bg')), ['serve', '--bg', '--https=443', '--set-path=/dsh-mobile', 'http://127.0.0.1:30800'])
  } finally { await cleanup() }
})

test('foreign handler at default path is preserved; picks a free alternative sub-path', async () => {
  const fake = makeFakeTailscale({ web: { 'my-mac.tail123.ts.net:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:3091' }, '/dsh-mobile': { Proxy: 'http://127.0.0.1:9999' } } } } })
  const { ch, cleanup } = await channelWith(fake)
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'ready')
    assert.equal(snap.path, '/dsh-mobile-30800')
    assert.equal(snap.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile-30800')
    assert.equal(fake.state.web['my-mac.tail123.ts.net:443'].Handlers['/dsh-mobile'].Proxy, 'http://127.0.0.1:9999')
    assert.equal(fake.state.web['my-mac.tail123.ts.net:443'].Handlers['/dsh-mobile-30800'].Proxy, 'http://127.0.0.1:30800')
  } finally { await cleanup() }
})

test('Tailscale disconnected: reports disconnected state, runs no serve mutation', async () => {
  const fake = makeFakeTailscale({ backendState: 'Stopped' })
  const { ch, cleanup } = await channelWith(fake)
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'disconnected')
    assert.equal(snap.publicOrigin, '')
    assert.match(snap.error, /Tailscale 未连接（Stopped）/)
    assert.equal(snap.tailscale.backendState, 'Stopped')
    assert.ok(fake.calls.every(c => !(c[0] === 'serve' && c.includes('--bg'))))
  } finally { await cleanup() }
})

test('Tailscale CLI missing: unavailable state with readable error', async () => {
  const runner = async () => { throw Object.assign(new Error('spawn tailscale ENOENT'), { code: 'ENOENT' }) }
  const dir = await mkdtemp(join(tmpdir(), 'dsh-ts-test-'))
  const config = normalizeConfig({ port: 30800, stateDir: dir })
  const ch = new TailscaleChannel({ config, getPort: () => 30800, run: runner, runSync: () => {} })
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'unavailable')
    assert.equal(snap.publicOrigin, '')
    assert.match(snap.error, /未检测到可用的 Tailscale/)
  } finally { await rm(dir, { recursive: true, force: true }) }
})

test('explicit publicUrl short-circuits tailscale detection', async () => {
  const fake = makeFakeTailscale()
  const { ch, cleanup } = await channelWith(fake, { publicUrl: 'https://test-host.tailnet.ts.net:8443/' })
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'ready')
    assert.equal(snap.mode, 'explicit')
    assert.equal(snap.publicOrigin, 'https://test-host.tailnet.ts.net:8443')
    assert.equal(fake.calls.length, 0)
  } finally { await cleanup() }
})

test('failed serve add never reports ready and does not leave ownership', async () => {
  const fake = makeFakeTailscale({ web: EXISTING_443, failAdd: true })
  const { ch, cleanup } = await channelWith(fake)
  try {
    const snap = await ch.ensure()
    assert.equal(snap.state, 'error')
    assert.equal(snap.publicOrigin, '')
    assert.match(snap.error, /permission denied/)
    assert.equal(ch.teardownSync(), false)
  } finally { await cleanup() }
})

test('gateway auto mode: admin status + pair begin expose the sub-path public origin', async () => {
  const fake = makeFakeTailscale({ web: EXISTING_443 })
  const app = await boot({
    config: { publicUrl: '', autoTailscale: true, servePath: '/dsh-mobile' },
    tailscale: { run: fake.run, runSync: fake.runSync },
  })
  try {
    const status = await app.api('GET', '/mobile-api/v1/admin/status')
    assert.equal(status.status, 200)
    assert.equal(status.body.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile')
    assert.equal(status.body.channel.state, 'ready')
    assert.equal(status.body.channel.port, 443)
    assert.equal(status.body.channel.path, '/dsh-mobile')
    assert.equal(status.body.channel.reusedOpenPort, true)
    assert.equal(status.body.channel.mountAdded, true)
    assert.equal(status.body.loopbackOrigin, `http://127.0.0.1:${app.port}`)

    const begin = await app.api('POST', '/mobile-api/v1/pair/begin')
    assert.equal(begin.status, 200)
    assert.equal(begin.body.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile')
    assert.ok(begin.body.pairUrl.startsWith('dshmobile://pair?host=' + encodeURIComponent('https://my-mac.tail123.ts.net/dsh-mobile') + '&code='))
    assert.equal(begin.body.channel.state, 'ready')

    const refreshed = await app.api('POST', '/mobile-api/v1/admin/tailscale/refresh')
    assert.equal(refreshed.status, 200)
    assert.equal(refreshed.body.ok, true)
    assert.equal(refreshed.body.channel.publicOrigin, 'https://my-mac.tail123.ts.net/dsh-mobile')
    // refresh re-checks but reuses the existing mount without adding a duplicate
    assert.equal(fake.calls.filter(c => c[0] === 'serve' && c.includes('--bg')).length, 1)
  } finally {
    await app.close()
  }
})

test('gateway auto mode: pair begin without tailscale gives guidance and empty link', async () => {
  const fake = makeFakeTailscale({ backendState: 'NeedsLogin' })
  const app = await boot({
    config: { publicUrl: '', autoTailscale: true },
    tailscale: { run: fake.run, runSync: fake.runSync },
  })
  try {
    const begin = await app.api('POST', '/mobile-api/v1/pair/begin')
    assert.equal(begin.status, 200)
    assert.equal(begin.body.publicOrigin, '')
    assert.equal(begin.body.pairUrl, '')
    assert.equal(begin.body.channel.state, 'disconnected')
    assert.match(begin.body.instructions, /自动通道尚未就绪/)
    assert.match(begin.body.instructions, /NeedsLogin/)
  } finally {
    await app.close()
  }
})
