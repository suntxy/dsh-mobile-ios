import { spawn as nodeSpawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { networkInterfaces as osNetworkInterfaces, hostname as osHostname } from 'node:os'
import { API_VERSION, GATEWAY_VERSION, HOST_ID } from './version.js'

export const SERVICE_TYPE = '_dsh-mobile._tcp'
export const SERVICE_DOMAIN = 'local'
export const DNS_SD_BINARIES = ['/usr/bin/dns-sd', '/usr/sbin/dns-sd', 'dns-sd']

const SKIP_IFACE = /^(utun|llw|awdl|anpi|bridge|gif|stf|vmenet|vmnet|docker|veth|podman)/i

function ipv4ToInt(ip) {
  const parts = String(ip).split('.')
  if (parts.length !== 4) return null
  let out = 0
  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part)) return null
    const n = Number(part)
    if (n < 0 || n > 255) return null
    out = (out * 256) + n
  }
  return out >>> 0
}

/**
 * True for an IPv4 address that is plausibly reachable from another device on the same LAN.
 * Excludes loopback, link-local, multicast/reserved and Tailscale's 100.64.0.0/10 CGNAT range.
 */
export function isLanIPv4(ip) {
  const n = ipv4ToInt(ip)
  if (n === null) return false
  const a = (n >>> 24) & 255
  const b = (n >>> 16) & 255
  if (a === 0 || a === 127 || a >= 224) return false
  if (a === 169 && b === 254) return false
  if (a === 100 && b >= 64 && b <= 127) return false // Tailscale / CGNAT
  return true
}

function ifaceRank(name) {
  const n = String(name || '').toLowerCase()
  if (n === 'en0') return 0
  if (n.startsWith('en')) return 1
  if (n.startsWith('eth') || n.startsWith('wl') || n.startsWith('wlan')) return 2
  return 3
}

/** Pick LAN-usable IPv4 addresses from os.networkInterfaces() output, Wi-Fi/Ethernet first. */
export function listLanAddresses(netIfaces) {
  const source = netIfaces && typeof netIfaces === 'object' ? netIfaces : {}
  const out = []
  for (const [iface, entries] of Object.entries(source)) {
    if (!Array.isArray(entries)) continue
    if (SKIP_IFACE.test(iface)) continue
    for (const entry of entries) {
      if (!entry || typeof entry !== 'object') continue
      const family = entry.family === 4 ? 'IPv4' : String(entry.family || '')
      if (family !== 'IPv4' || entry.internal) continue
      const address = String(entry.address || '')
      if (!isLanIPv4(address)) continue
      out.push({ iface, address, netmask: String(entry.netmask || '') })
    }
  }
  out.sort((a, b) => ifaceRank(a.iface) - ifaceRank(b.iface) || a.address.localeCompare(b.address))
  return out
}

function safeLabel(value, fallback = 'mac') {
  const cleaned = String(value ?? '').replace(/\.local$/i, '').trim().replace(/[^A-Za-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '')
  return (cleaned || fallback).slice(0, 60)
}

function safeTxtValue(value) {
  return String(value ?? '').replace(/[^A-Za-z0-9._:-]+/g, '-').slice(0, 120)
}

function shortError(error) {
  const msg = error?.message ?? String(error)
  return String(msg || 'unknown error').slice(0, 240)
}

export function buildTxtRecords({ hostName = '', port = 0, address = '' } = {}) {
  return [
    `name=${safeTxtValue(hostName)}`,
    `version=${safeTxtValue(GATEWAY_VERSION)}`,
    `api=${safeTxtValue(API_VERSION)}`,
    `hostId=${safeTxtValue(HOST_ID)}`,
    'scheme=http',
    'path=/',
    `port=${safeTxtValue(port)}`,
    ...(address ? [`ip=${safeTxtValue(address)}`] : []),
  ]
}

function emptySnapshot() {
  return {
    state: 'pending', // pending | ready | unavailable | disabled | error
    enabled: true,
    bind: '',
    port: null,
    addresses: [],
    ifaces: [],
    origins: [],
    serviceType: SERVICE_TYPE,
    serviceDomain: SERVICE_DOMAIN,
    serviceName: '',
    txt: [],
    advertised: false,
    pid: null,
    error: null,
    checkedAt: 0,
  }
}

/**
 * LanChannel — advertises the local gateway over Bonjour/mDNS on the current Wi-Fi / Ethernet
 * LAN so the iPhone app can discover nearby Macs with NWBrowser (no subnet scanning), and
 * exposes the resulting plaintext HTTP origins (`http://<lan-ip>:<port>`) as candidates.
 *
 * Advertisement uses the system `dns-sd -R` tool (mDNSResponder maintains records as the
 * interface / IP changes). A disabled config turns the whole channel off; no child is spawned.
 */
export class LanChannel {
  constructor({
    config,
    logger = null,
    getPort = () => config.port,
    getHostName = () => osHostname(),
    netInterfaces = () => osNetworkInterfaces(),
    spawn = null,
    now = () => Date.now(),
  } = {}) {
    if (!config) throw new Error('LanChannel requires a normalized config')
    this.config = config
    this.logger = logger
    this.getPort = getPort
    this.getHostName = getHostName
    this._netInterfaces = typeof netInterfaces === 'function' ? netInterfaces : () => osNetworkInterfaces()
    this._spawn = typeof spawn === 'function' ? spawn : null
    this.now = now
    this._snapshot = emptySnapshot()
    this._checkedAt = 0
    this._child = null
    this._signature = ''
  }

  get enabled() {
    if (this.config.lanEnabled === false) return false
    if (process.env.DSH_MOBILE_LAN === '0') return false
    return true
  }

  get serviceType() {
    return SERVICE_TYPE
  }

  get serviceDomain() {
    return SERVICE_DOMAIN
  }

  snapshot() {
    const snap = this._snapshot
    return {
      ...snap,
      addresses: [...snap.addresses],
      ifaces: snap.ifaces.map(i => ({ ...i })),
      origins: [...snap.origins],
      txt: [...snap.txt],
    }
  }

  /**
   * Effective listen address: when LAN direct is enabled and the configured bind is loopback,
   * listen on all interfaces (`lanBind`, default 0.0.0.0) so phones on the same LAN can connect.
   * Admin / pairing-code endpoints stay protected by the direct-loopback check in gateway.js.
   */
  resolveBind(bind) {
    if (!this.enabled) return bind
    const b = String(bind || '').trim()
    const isLoopback = !b || /^(127\.|localhost$|::1$|\[::1\]$)/.test(b)
    if (!isLoopback) return bind
    const lanBind = typeof this.config.lanBind === 'string' && this.config.lanBind.trim() ? this.config.lanBind.trim() : '0.0.0.0'
    return lanBind
  }

  _serviceName(hostName) {
    const configured = typeof this.config.lanServiceName === 'string' ? this.config.lanServiceName.trim() : ''
    if (configured) return configured
    return `dsh-mobile-${safeLabel(hostName)}`
  }

  ensure({ force = false } = {}) {
    const ttl = force ? 0 : 1500
    if (!force && this._snapshot.state !== 'pending' && this._checkedAt && this.now() - this._checkedAt < ttl) {
      return Promise.resolve(this.snapshot())
    }
    return Promise.resolve(this._reconcile(force))
  }

  refresh() {
    return this.ensure({ force: true })
  }

  _commit(next, prev) {
    const full = { ...emptySnapshot(), ...this._snapshot, ...next, checkedAt: this.now() }
    this._snapshot = full
    this._checkedAt = this.now()
    if (this.logger) {
      const prevState = prev?.state
      const prevOrigin = prev?.origins?.[0] || ''
      const nextOrigin = full.origins?.[0] || ''
      if (full.state === 'ready' && (prevState !== 'ready' || prevOrigin !== nextOrigin || prev?.serviceName !== full.serviceName)) {
        try {
          this.logger.info(`lan direct access ready: ${nextOrigin} (Bonjour ${full.serviceName} ${full.serviceType})`)
        } catch { /* ignore */ }
      } else if (full.state !== 'ready' && full.state !== 'pending' && full.state !== 'disabled' && prevState !== full.state) {
        try { (this.logger.warn ?? this.logger.info)?.call(this.logger, `lan discovery ${full.state}: ${full.error || full.state}`) } catch { /* ignore */ }
      }
    }
    return this.snapshot()
  }

  _reconcile(force) {
    const prev = this.snapshot()
    const port = Number(this.getPort()) || 0
    let hostName = ''
    try { hostName = String(this.getHostName() || osHostname()) } catch { hostName = 'mac' }
    let ifaces = []
    try { ifaces = listLanAddresses(this._netInterfaces()) } catch { ifaces = [] }
    const addresses = ifaces.map(i => i.address)
    const origins = port > 0 ? addresses.map(a => `http://${a}:${port}`) : []
    const serviceName = this._serviceName(hostName)
    const serviceType = SERVICE_TYPE
    const serviceDomain = SERVICE_DOMAIN

    if (!this.enabled) {
      this._stopChild()
      this._signature = ''
      return this._commit({
        state: 'disabled', enabled: false, bind: this.config.lanBind || '0.0.0.0', port: port || null,
        addresses: [], ifaces: [], origins: [], serviceType, serviceDomain, serviceName, txt: [],
        advertised: false, pid: null, error: null,
      }, prev)
    }

    const txt = buildTxtRecords({ hostName: safeLabel(hostName), port, address: addresses[0] || '' })
    const base = {
      enabled: true,
      bind: typeof this.config.lanBind === 'string' && this.config.lanBind.trim() ? this.config.lanBind.trim() : '0.0.0.0',
      port: port || null, addresses, ifaces, origins, serviceType, serviceDomain, serviceName, txt,
    }
    if (!addresses.length || port <= 0) {
      this._stopChild()
      this._signature = ''
      return this._commit({
        ...base, state: 'unavailable', advertised: false, pid: null,
        error: '未检测到局域网 IPv4 地址（请确认 Mac 已连接 Wi‑Fi 或有线网络）',
      }, prev)
    }

    const signature = JSON.stringify([port, serviceName, txt])
    if (!force && this._child && signature === this._signature) {
      return this._commit({ ...base, state: 'ready', advertised: true, pid: this._child.pid ?? null, error: null }, prev)
    }

    this._stopChild()
    let child
    try {
      child = this._spawnChild(['-R', serviceName, serviceType, serviceDomain, String(port), ...txt])
    } catch (error) {
      this._signature = ''
      return this._commit({
        ...base, state: 'error', advertised: false, pid: null,
        error: `Bonjour 广播启动失败：${shortError(error)}`,
      }, prev)
    }
    this._child = child
    this._signature = signature
    const fail = (reason) => {
      if (this._child !== child) return
      this._child = null
      this._signature = ''
      this._commit({
        ...base, state: 'error', advertised: false, pid: null,
        error: `Bonjour 广播中断：${reason}`,
      }, this.snapshot())
    }
    if (typeof child.on === 'function') {
      child.on('error', (error) => fail(shortError(error)))
      child.on('exit', (code, signal) => fail(signal ? `进程被终止（${signal}）` : `进程退出（${code}）`))
    }
    if (typeof child.unref === 'function') {
      try { child.unref() } catch { /* ignore */ }
    }
    return this._commit({ ...base, state: 'ready', advertised: true, pid: child.pid ?? null, error: null }, prev)
  }

  _spawnChild(args) {
    if (this._spawn) return this._spawn(args)
    let bin = ''
    for (const candidate of DNS_SD_BINARIES) {
      if (candidate === 'dns-sd') { bin = candidate; break }
      if (existsSync(candidate)) { bin = candidate; break }
    }
    if (!bin) throw new Error('未找到 dns-sd 命令')
    return nodeSpawn(bin, args, { stdio: 'ignore' })
  }

  _stopChild() {
    const child = this._child
    this._child = null
    this._signature = ''
    if (!child) return false
    try { child.kill('SIGTERM') } catch { /* already gone */ }
    return true
  }

  teardownSync() {
    const killed = this._stopChild()
    if (killed) {
      this._commit({ ...this._snapshot, state: this.enabled ? 'pending' : 'disabled', advertised: false, pid: null }, this._snapshot)
    }
    return killed
  }

  teardown() {
    return this.teardownSync()
  }
}

export function createLanChannel(options) {
  return new LanChannel(options)
}
