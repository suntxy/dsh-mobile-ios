import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { normalizeConfig } from '../src/config.js'
import { createGateway } from '../src/gateway.js'
import { createMockBridge } from '../mock/mock-bridge.js'

export const silentLogger = { info() {}, warn() {}, error() {}, debug() {}, logFile: '' }

export async function boot(options = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-gw-test-'))
  const config = normalizeConfig({
    port: 0,
    bind: '127.0.0.1',
    stateDir: dir,
    publicUrl: 'https://test-host.tailnet.ts.net:8443',
    heartbeatMs: 5000,
    deadAfterMs: 15000,
    lanEnabled: false,

    ...(options.config ?? {}),
  })
  const bridge = await createMockBridge({ stepDelayMs: options.stepDelayMs ?? 2, ...(options.bridge ?? {}) })
  const gateway = createGateway({ ctx: null, config, bridge, logger: silentLogger, ...(options.tailscale ? { tailscale: options.tailscale } : {}), ...(options.lan ? { lan: options.lan } : {}), ...(options.fetchImpl ? { fetchImpl: options.fetchImpl } : {}) })
  const addr = await gateway.listen(0, '127.0.0.1')
  const base = `http://127.0.0.1:${addr.port}`
  const wsBase = `ws://127.0.0.1:${addr.port}`
  const port = addr.port

  async function api(method, path, { token, body, headers = {}, raw = false } = {}) {
    const init = { method, headers: { ...headers } }
    if (token) init.headers.authorization = `Bearer ${token}`
    if (body !== undefined) {
      init.headers['content-type'] = 'application/json'
      init.body = JSON.stringify(body)
    }
    const res = await fetch(`${base}${path}`, init)
    if (raw) return res
    const text = await res.text()
    let json = null
    try { json = text ? JSON.parse(text) : null } catch { json = { _raw: text } }
    return { status: res.status, body: json, headers: res.headers }
  }

  async function pair(deviceName = 'Test iPhone') {
    const begin = await api('POST', '/mobile-api/v1/pair/begin')
    if (begin.status !== 200) throw new Error(`pair/begin failed: ${begin.status} ${JSON.stringify(begin.body)}`)
    const complete = await api('POST', '/mobile-api/v1/pair/complete', { body: { code: begin.body.code, deviceName } })
    if (complete.status !== 200) throw new Error(`pair/complete failed: ${complete.status} ${JSON.stringify(complete.body)}`)
    return { ...complete.body, code: begin.body.code }
  }

  function connectWs(token, { since } = {}) {
    const qs = new URLSearchParams({ token })
    if (since !== undefined) qs.set('since', String(since))
    const ws = new WebSocket(`${wsBase}/mobile-api/v1/stream?${qs}`)
    const frames = []
    const waiters = []
    ws.addEventListener('message', (ev) => {
      let frame
      try { frame = JSON.parse(String(ev.data)) } catch { return }
      frames.push(frame)
      for (const w of [...waiters]) {
        if (w.predicate(frame)) {
          waiters.splice(waiters.indexOf(w), 1)
          clearTimeout(w.timer)
          w.resolve(frame)
        }
      }
    })
    const client = {
      ws,
      frames,
      send(obj) { ws.send(JSON.stringify(obj)) },
      close() { try { ws.close() } catch { /* ignore */ } },
      waitFor(predicate, { timeout = 6000, label = 'frame' } = {}) {
        const hit = frames.find(predicate)
        if (hit) return Promise.resolve(hit)
        return new Promise((resolve, reject) => {
          const waiter = { predicate, resolve, timer: null }
          waiter.timer = setTimeout(() => {
            const i = waiters.indexOf(waiter)
            if (i >= 0) waiters.splice(i, 1)
            reject(new Error(`timeout waiting for ${label}; got ${frames.length} frames: ${frames.slice(-6).map(f => f.type).join(',')}`))
          }, timeout)
          waiters.push(waiter)
        })
      },
      async open() {
        if (ws.readyState === 1) return client
        await new Promise((resolve, reject) => {
          ws.addEventListener('open', resolve, { once: true })
          ws.addEventListener('error', () => reject(new Error('ws connect failed')), { once: true })
        })
        return client
      },
    }
    return client
  }

  return {
    port, base, wsBase, gateway, bridge, dir, config, api, pair, connectWs,
    async close() {
      try { gateway.stop() } catch { /* ignore */ }
      await new Promise(r => setTimeout(r, 30))
      await rm(dir, { recursive: true, force: true }).catch(() => {})
    },
  }
}

export async function waitUntil(fn, { timeout = 5000, interval = 25, label = 'condition' } = {}) {
  const end = Date.now() + timeout
  let last
  while (Date.now() < end) {
    try {
      const value = await fn()
      if (value) return value
    } catch (error) { last = error }
    await new Promise(r => setTimeout(r, interval))
  }
  throw new Error(`timeout waiting for ${label}${last ? `: ${last.message}` : ''}`)
}
