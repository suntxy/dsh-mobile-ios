import { execFile, execFileSync } from 'node:child_process'
import { promisify } from 'node:util'
import { readFileSync, writeFileSync, unlinkSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'

const execFileAsync = promisify(execFile)

export const DEFAULT_SERVE_PATH = '/dsh-mobile'
export const TAILSCALE_BINARIES = [
  '/usr/local/bin/tailscale',
  '/opt/homebrew/bin/tailscale',
  '/Applications/Tailscale.app/Contents/MacOS/Tailscale',
  'tailscale',
]

/** Normalize a serve mount path: leading slash, no duplicate/trailing slash. */
export function normalizeServePath(raw) {
  let p = String(raw ?? '').trim()
  if (!p) return DEFAULT_SERVE_PATH
  if (!p.startsWith('/')) p = `/${p}`
  p = p.replace(/\/+/g, '/')
  if (p.length > 1) p = p.replace(/\/+$/, '')
  return p
}

function trimSlash(s) {
  return String(s ?? '').trim().replace(/\/+$/, '')
}

function normalizeTarget(raw) {
  return trimSlash(raw).toLowerCase()
}

/** Compare a proxy target such as "http://127.0.0.1:30800/" with the gateway loopback target. */
export function targetMatches(proxy, target) {
  if (!proxy || !target) return false
  const a = normalizeTarget(proxy)
  const b = normalizeTarget(target)
  if (a === b) return true
  try {
    const ua = new URL(a)
    const ub = new URL(b)
    const local = new Set(['127.0.0.1', 'localhost', '[::1]', '::1'])
    if (!local.has(ua.hostname) || !local.has(ub.hostname)) return false
    const pa = ua.port || (ua.protocol === 'https:' ? '443' : '80')
    const pb = ub.port || (ub.protocol === 'https:' ? '443' : '80')
    return ua.protocol === ub.protocol && pa === pb && trimSlash(ua.pathname) === trimSlash(ub.pathname)
  } catch {
    return false
  }
}

/**
 * Parse `tailscale serve status --json` output.
 * Returns HTTPS listeners sorted with :443 first, each with normalized handlers:
 *   [{ host, port, handlers: { "/path": "http://127.0.0.1:port" } }]
 */
export function parseServeStatus(input) {
  let data = input
  if (typeof input === 'string') {
    try { data = input.trim() ? JSON.parse(input) : {} } catch { data = {} }
  }
  data = data && typeof data === 'object' ? data : {}
  const tcp = data.TCP && typeof data.TCP === 'object' ? data.TCP : {}
  const web = data.Web && typeof data.Web === 'object' ? data.Web : {}
  const listeners = []
  for (const [key, entry] of Object.entries(web)) {
    const idx = key.lastIndexOf(':')
    if (idx <= 0) continue
    const host = key.slice(0, idx)
    const port = Number(key.slice(idx + 1))
    if (!Number.isFinite(port) || port <= 0) continue
    const handlers = {}
    const raw = entry && typeof entry === 'object' && entry.Handlers && typeof entry.Handlers === 'object' ? entry.Handlers : {}
    for (const [rawPath, cfg] of Object.entries(raw)) {
      if (cfg && typeof cfg.Proxy === 'string' && cfg.Proxy.trim()) {
        handlers[normalizeServePath(rawPath)] = trimSlash(cfg.Proxy)
      }
    }
    // Web entries are tailscale serve (HTTPS) listeners. Older CLIs omit the TCP block.
    const https = tcp[String(port)]?.HTTPS === undefined ? true : Boolean(tcp[String(port)]?.HTTPS)
    listeners.push({ key, host, port, https, handlers })
  }
  listeners.sort((a, b) => {
    const ra = a.port === 443 ? 0 : 1
    const rb = b.port === 443 ? 0 : 1
    return ra - rb || a.port - b.port
  })
  return { listeners, raw: data }
}

function shortError(error) {
  const msg = error?.stderr ? String(error.stderr).trim().split('\n')[0] : (error?.message ?? String(error))
  return String(msg || 'unknown error').slice(0, 240)
}

export async function runTailscale(args, timeout = 3000) {
  let last
  for (const bin of TAILSCALE_BINARIES) {
    try {
      return await execFileAsync(bin, args, { timeout, maxBuffer: 1024 * 1024 })
    } catch (error) {
      last = error
      if (error?.code === 'ENOENT' || error?.code === 2) continue
      throw error
    }
  }
  throw last ?? Object.assign(new Error('未找到 tailscale 命令'), { code: 'ENOENT' })
}

export function runTailscaleSync(args, timeout = 2500) {
  let last
  for (const bin of TAILSCALE_BINARIES) {
    try {
      return execFileSync(bin, args, { timeout, maxBuffer: 1024 * 1024, encoding: 'utf8' })
    } catch (error) {
      last = error
      if (error?.code === 'ENOENT' || error?.code === 2) continue
      throw error
    }
  }
  throw last ?? Object.assign(new Error('未找到 tailscale 命令'), { code: 'ENOENT' })
}

function emptyTailscale() {
  return { installed: null, backendState: '', dnsName: '', selfOnline: false }
}

function emptySnapshot() {
  return {
    state: 'pending', // pending | ready | disconnected | unavailable | error | disabled
    mode: '', // explicit | auto | manual
    publicOrigin: '',
    host: '',
    port: null,
    path: '',
    target: '',
    reusedOpenPort: false,
    openedNewPort: false,
    mountAdded: false,
    mountAlreadyPresent: false,
    error: null,
    checkedAt: 0,
    tailscale: emptyTailscale(),
  }
}

/**
 * TailscaleChannel — automatically exposes the local gateway on the tailnet WITHOUT
 * requiring the user to run `tailscale serve` manually and WITHOUT opening a new custom port.
 *
 * Strategy:
 *  1. Explicit `publicUrl` / DSH_MOBILE_PUBLIC_URL wins (no tailscale CLI involved).
 *  2. Otherwise detect Tailscale (`tailscale status --json`) and the listeners already opened
 *     for `tailscale serve` (`tailscale serve status --json`).
 *  3. Reuse the already-open HTTPS listener (443 preferred, else the lowest open HTTPS port).
 *     Mount our loopback gateway under a sub-path (`/dsh-mobile` by default) using
 *     `tailscale serve --bg --https=<existingPort> --set-path=<path> http://127.0.0.1:<port>`.
 *     Existing handlers (e.g. "/" → another app) are never touched and `reset` is never used.
 *  4. If no listener exists yet, mount on standard HTTPS :443 — still no custom port.
 *  5. On stop, only the mount this plugin created is removed (`--set-path ... off`).
 */
export class TailscaleChannel {
  constructor({
    config,
    logger = null,
    getPort = () => config.port,
    getLoopbackHost = () => '127.0.0.1',
    run = null,
    runSync = null,
    now = () => Date.now(),
  } = {}) {
    if (!config) throw new Error('TailscaleChannel requires a normalized config')
    this.config = config
    this.logger = logger
    this.getPort = getPort
    this.getLoopbackHost = getLoopbackHost
    this._run = run || ((args) => runTailscale(args))
    this._runSync = runSync || null
    this.now = now
    this._snapshot = emptySnapshot()
    this._checkedAt = 0
    this._inflight = null
    this._owned = null
    this._markerFile = config.stateDir ? join(config.stateDir, 'tailscale.json') : ''
    this._loadMarker()
  }

  get servePath() {
    return normalizeServePath(process.env.DSH_MOBILE_SERVE_PATH || this.config.servePath)
  }

  get autoEnabled() {
    if (this.config.autoTailscale === false) return false
    if (process.env.DSH_MOBILE_AUTO_TAILSCALE === '0') return false
    return true
  }

  _explicitOrigin() {
    const fromCfg = this.config.publicUrl ? trimSlash(this.config.publicUrl) : ''
    if (fromCfg) return fromCfg
    if (process.env.DSH_MOBILE_PUBLIC_URL) return trimSlash(process.env.DSH_MOBILE_PUBLIC_URL)
    return ''
  }

  _loadMarker() {
    if (!this._markerFile) return
    try {
      const parsed = JSON.parse(readFileSync(this._markerFile, 'utf8'))
      if (parsed && typeof parsed.port === 'number' && typeof parsed.path === 'string' && typeof parsed.target === 'string') {
        this._marker = parsed
      }
    } catch { /* no marker yet */ }
  }

  _markerMatches(port, path, target) {
    const m = this._marker
    return Boolean(m && m.port === port && normalizeServePath(m.path) === path && targetMatches(m.target, target))
  }

  _writeMarker(owned) {
    if (!this._markerFile) return
    try {
      mkdirSync(dirname(this._markerFile), { recursive: true })
      writeFileSync(this._markerFile, JSON.stringify({ port: owned.port, path: owned.path, target: owned.target, addedAt: this.now() }), { mode: 0o600 })
      this._marker = { ...owned }
    } catch { /* best effort */ }
  }

  _clearMarker() {
    if (!this._markerFile) return
    try { unlinkSync(this._markerFile) } catch { /* already gone */ }
    this._marker = null
  }

  snapshot() {
    return { ...this._snapshot, tailscale: { ...this._snapshot.tailscale } }
  }

  _commit(next, prev) {
    const full = { ...emptySnapshot(), ...this._snapshot, ...next, checkedAt: this.now(), tailscale: { ...emptyTailscale(), ...(next.tailscale ?? this._snapshot.tailscale) } }
    this._snapshot = full
    this._checkedAt = this.now()
    const prevKey = prev ? JSON.stringify([prev.state, prev.mode, prev.publicOrigin, prev.error, prev.port, prev.path]) : ''
    const nextKey = JSON.stringify([full.state, full.mode, full.publicOrigin, full.error, full.port, full.path])
    if (prevKey !== nextKey && this.logger) {
      if (full.state === 'ready') {
        const how = full.mode === 'explicit'
          ? 'explicit public URL'
          : full.mountAdded
            ? `auto-mounted ${full.path} on existing Tailscale HTTPS :${full.port}`
            : `reusing existing Tailscale mount ${full.path} on :${full.port}`
        this.logger.info(`phone access channel ready: ${full.publicOrigin} (${how})`)
      } else if (full.state !== 'pending') {
        const msg = full.error || full.state
        try { (this.logger.warn ?? this.logger.info)?.call(this.logger, `phone access channel ${full.state}: ${msg}`) } catch { /* ignore */ }
      }
    }
    return this.snapshot()
  }

  async ensure({ force = false } = {}) {
    const explicit = this._explicitOrigin()
    if (explicit) {
      const meta = this._describeOrigin(explicit)
      return this._commit({
        state: 'ready', mode: 'explicit', publicOrigin: explicit, host: meta.host, port: meta.port, path: meta.path,
        target: '', reusedOpenPort: false, openedNewPort: false, mountAdded: false, mountAlreadyPresent: false, error: null,
        tailscale: emptyTailscale(),
      }, this._snapshot)
    }
    const ttl = force ? 0 : (this._snapshot.state === 'ready' ? 20_000 : 6_000)
    if (!force && this._snapshot.state !== 'pending' && this._checkedAt && this.now() - this._checkedAt < ttl) {
      return this.snapshot()
    }
    if (this._inflight) return this._inflight
    this._inflight = this._ensure().finally(() => { this._inflight = null })
    return this._inflight
  }

  _describeOrigin(origin) {
    try {
      const u = new URL(origin)
      const port = u.port ? Number(u.port) : (u.protocol === 'https:' ? 443 : 80)
      const pathname = u.pathname && u.pathname !== '/' ? normalizeServePath(u.pathname) : ''
      return { host: u.hostname, port, path: pathname }
    } catch {
      return { host: '', port: null, path: '' }
    }
  }

  async _ensure() {
    const prev = this.snapshot()
    let meta = emptyTailscale()
    try {
      if (!this.autoEnabled) {
        // Legacy/manual mode: best-effort detection of the DNS name, no CLI mutation.
        let dns = ''
        try {
          const status = await this._tailscaleStatus()
          dns = String(status?.Self?.DNSName ?? '').replace(/\.$/, '').toLowerCase()
        } catch { /* no tailscale */ }
        const httpsPort = Number(this.config.publicHttpsPort) > 0 ? Number(this.config.publicHttpsPort) : 8443
        const origin = dns ? `https://${dns}${httpsPort === 443 ? '' : `:${httpsPort}`}` : ''
        return this._commit({
          state: origin ? 'ready' : 'disabled', mode: 'manual', publicOrigin: origin, host: dns, port: dns ? httpsPort : null, path: '',
          reusedOpenPort: false, openedNewPort: false, mountAdded: false, mountAlreadyPresent: false, error: null, tailscale: meta,
        }, prev)
      }

      let status
      try {
        status = await this._tailscaleStatus()
      } catch (error) {
        meta = { installed: false, backendState: '', dnsName: '', selfOnline: false }
        return this._commit({ state: 'unavailable', mode: 'auto', publicOrigin: '', host: '', port: null, path: '', error: `未检测到可用的 Tailscale：${shortError(error)}`, tailscale: meta }, prev)
      }
      const dns = String(status?.Self?.DNSName ?? '').replace(/\.$/, '').toLowerCase()
      const backendState = String(status?.BackendState ?? '')
      const selfOnline = Boolean(status?.Self?.Online)
      meta = { installed: true, backendState, dnsName: dns, selfOnline }
      if (backendState !== 'Running' || !dns) {
        return this._commit({
          state: 'disconnected', mode: 'auto', publicOrigin: '', host: dns, port: null, path: '',
          error: backendState && backendState !== 'Running' ? `Tailscale 未连接（${backendState}）` : 'Tailscale 已安装但未登录或未获取到 MagicDNS 名称',
          tailscale: meta,
        }, prev)
      }

      let serve = { listeners: [] }
      try {
        const out = await this._run(['serve', 'status', '--json'])
        serve = parseServeStatus(out?.stdout ?? '')
      } catch { serve = { listeners: [] } }

      const httpsListeners = serve.listeners.filter(l => l.https)
      const existing = httpsListeners.find(l => l.port === 443) || httpsListeners[0] || null
      const port = existing ? existing.port : 443
      const reusedOpenPort = Boolean(existing)
      const actualPort = this.getPort()
      const target = `http://${this.getLoopbackHost()}:${actualPort}`
      const handlers = existing ? existing.handlers : {}
      const basePath = this.servePath
      const candidates = [...new Set([basePath, `${basePath}-${actualPort}`, `${basePath}-gw`])]

      let chosen = ''
      let existingProxy = ''
      for (const candidate of candidates) {
        if (Object.prototype.hasOwnProperty.call(handlers, candidate)) {
          if (targetMatches(handlers[candidate], target)) { chosen = candidate; existingProxy = handlers[candidate]; break }
          continue // belongs to another service — leave it alone
        }
        chosen = candidate
        break
      }
      if (!chosen) {
        return this._commit({
          state: 'error', mode: 'auto', publicOrigin: '', host: dns, port, path: basePath,
          error: `Tailscale 已开放端口 :${port}，但路径 ${basePath} 已被其它服务占用`, tailscale: meta,
        }, prev)
      }

      let added = false
      if (existingProxy) {
        // Mount already exists (previous run or crash). Claim ownership only when our marker matches.
        this._owned = this._markerMatches(port, chosen, target) ? { port, path: chosen, target } : null
      } else {
        await this._run(['serve', '--bg', `--https=${port}`, `--set-path=${chosen}`, target])
        added = true
        this._owned = { port, path: chosen, target }
        this._writeMarker(this._owned)
        // Verify the mount landed; never trust the command exit code alone.
        try {
          const out2 = await this._run(['serve', 'status', '--json'])
          const parsed2 = parseServeStatus(out2?.stdout ?? '')
          const listener2 = parsed2.listeners.find(l => l.port === port && l.https)
          const got = listener2?.handlers?.[chosen]
          if (!got || !targetMatches(got, target)) throw new Error(`挂载校验失败（${chosen} → ${got || '未生效'}）`)
        } catch (error) {
          this._owned = null
          this._clearMarker()
          throw error
        }
      }

      const origin = `https://${dns}${port === 443 ? '' : `:${port}`}${chosen}`
      return this._commit({
        state: 'ready', mode: 'auto', publicOrigin: origin, host: dns, port, path: chosen, target,
        reusedOpenPort, openedNewPort: added && !reusedOpenPort, mountAdded: added, mountAlreadyPresent: !added,
        error: null, tailscale: meta,
      }, prev)
    } catch (error) {
      return this._commit({
        state: 'error', mode: 'auto', publicOrigin: '', host: meta.dnsName || '', port: null, path: '',
        error: shortError(error), tailscale: meta,
      }, prev)
    }
  }

  async _tailscaleStatus() {
    const out = await this._run(['status', '--json'])
    const text = out?.stdout ?? ''
    if (!text || !String(text).trim()) throw new Error('tailscale status 无输出')
    return JSON.parse(String(text))
  }

  /** Force a re-check of Tailscale state and existing serve listeners. */
  refresh() {
    return this.ensure({ force: true })
  }

  /** Remove only the mount this plugin added; never touches other handlers or uses reset. */
  async teardown() {
    const owned = this._owned
    this._owned = null
    if (!owned) return false
    try {
      await this._run(['serve', `--https=${owned.port}`, `--set-path=${owned.path}`, 'off'])
    } catch { /* best effort */ }
    this._clearMarker()
    if (this.logger) {
      try { this.logger.info(`phone access channel removed auto-mounted ${owned.path} from Tailscale HTTPS :${owned.port}`) } catch { /* ignore */ }
    }
    return true
  }

  /** Synchronous variant used on process exit so cleanup finishes before the host quits. */
  teardownSync() {
    const owned = this._owned
    this._owned = null
    if (!owned) return false
    const args = ['serve', `--https=${owned.port}`, `--set-path=${owned.path}`, 'off']
    try {
      if (this._runSync) this._runSync(args)
      else runTailscaleSync(args)
    } catch { /* best effort */ }
    this._clearMarker()
    if (this.logger) {
      try { this.logger.info(`phone access channel removed auto-mounted ${owned.path} from Tailscale HTTPS :${owned.port}`) } catch { /* ignore */ }
    }
    return true
  }
}

export function createTailscaleChannel(options) {
  return new TailscaleChannel(options)
}
