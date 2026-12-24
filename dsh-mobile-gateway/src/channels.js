/**
 * Channel connectivity intelligence for the desktop panel + phone settings page.
 *
 * Two independent sources are combined per transport (lan / tailscale):
 *  1. Host readiness — the gateway's own LanChannel / TailscaleChannel snapshots and an active
 *     self-check (GET <origin>/mobile-api/v1/health from the Mac itself).
 *  2. Phone connectivity — live WebSocket connections tagged with the transport they arrived
 *     through (`client.via`) plus the latest probe report uploaded by paired phones
 *     (POST /mobile-api/v1/channel/report).
 *
 * `computeChannelStatus()` turns both into a small JSON contract:
 *   { checkedAt, current, connections, selfCheck, lan: ChannelInfo, tailscale: ChannelInfo }
 * Each ChannelInfo carries `status` ('ok' | 'ready' | 'failed' | 'disabled'), `ok`, local
 * readiness, phone connectivity, `hintCodes` (stable machine codes) and `hints` (zh default
 * texts). The desktop panel localizes `hintCodes`; other clients can show `hints` directly.
 */
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

export const PHONE_REPORT_FRESH_MS = 15 * 60 * 1000
const PROBE_KINDS = new Set(['lan', 'tailscale', 'loopback'])
const REPORT_KINDS = new Set(['lan', 'tailscale', 'loopback', 'other'])

function clampText(value, max) {
  if (typeof value !== 'string') return ''
  const s = value.replace(/\s+/g, ' ').trim()
  return s.length > max ? `${s.slice(0, max - 1)}…` : s
}

function safeNumber(value, min, max) {
  const n = Number(value)
  if (!Number.isFinite(n)) return null
  return Math.min(max, Math.max(min, Math.round(n)))
}

/** Sanitize a single probe entry uploaded by a phone. Returns null for unknown kinds. */
export function sanitizeProbe(raw, fallbackAt = Date.now()) {
  if (!raw || typeof raw !== 'object') return null
  const kind = String(raw.kind ?? '')
  if (!PROBE_KINDS.has(kind)) return null
  const ok = raw.ok === true
  return {
    kind,
    ok,
    origin: clampText(raw.origin, 300),
    latencyMs: ok ? safeNumber(raw.latencyMs, 0, 60_000) : null,
    error: clampText(raw.error, 240) || null,
    hint: clampText(raw.hint, 400) || null,
    checkedAt: safeNumber(raw.checkedAt, 0, Number.MAX_SAFE_INTEGER) ?? fallbackAt,
  }
}

/** Normalize the body of POST /mobile-api/v1/channel/report for one device. */
export function sanitizeChannelReport(body, { device = null, via = 'unknown', now = Date.now() } = {}) {
  const input = body && typeof body === 'object' && !Array.isArray(body) ? body : {}
  const probes = []
  const seen = new Set()
  if (Array.isArray(input.probes)) {
    for (const raw of input.probes.slice(0, 8)) {
      const probe = sanitizeProbe(raw, now)
      if (!probe || seen.has(probe.kind)) continue
      seen.add(probe.kind)
      probes.push(probe)
    }
  }
  let current = String(input.current ?? '')
  if (!REPORT_KINDS.has(current)) current = ''
  if (!current && (via === 'lan' || via === 'tailscale' || via === 'loopback')) current = via
  return {
    deviceId: device?.deviceId ?? '',
    deviceName: clampText(device?.name ?? '', 80),
    current,
    via,
    probes,
    appVersion: clampText(input.appVersion, 40),
    platform: clampText(input.platform, 40),
    at: now,
  }
}

/** Per-device phone channel probe reports, persisted to <stateDir>/channel-reports.json. */
export class ChannelReports {
  constructor({ stateDir = '', logger = null, freshMs = PHONE_REPORT_FRESH_MS } = {}) {
    this.stateDir = stateDir
    this.file = stateDir ? join(stateDir, 'channel-reports.json') : ''
    this.logger = logger
    this.freshMs = freshMs
    this.reports = new Map()
    this._writeChain = Promise.resolve()
  }

  async init() {
    if (!this.file) return
    try {
      const parsed = JSON.parse(await readFile(this.file, 'utf8'))
      const entries = parsed && typeof parsed === 'object' && parsed.reports && typeof parsed.reports === 'object' ? parsed.reports : {}
      for (const [id, report] of Object.entries(entries)) {
        if (id && report && typeof report === 'object' && Array.isArray(report.probes)) this.reports.set(id, report)
      }
    } catch (error) {
      if (error?.code !== 'ENOENT') {
        try { this.logger?.warn?.(`channel reports load skipped: ${error?.message ?? error}`) } catch { /* ignore */ }
      }
    }
  }

  _save() {
    if (!this.file) return Promise.resolve()
    const payload = JSON.stringify({ version: 1, reports: Object.fromEntries(this.reports) }, null, 2)
    this._writeChain = this._writeChain.then(async () => {
      await mkdir(this.stateDir, { recursive: true, mode: 0o700 })
      const tmp = `${this.file}.${process.pid}.tmp`
      await writeFile(tmp, payload, { mode: 0o600 })
      await rename(tmp, this.file)
    }).catch(() => {})
    return this._writeChain
  }

  set(report) {
    if (!report?.deviceId) return Promise.resolve()
    this.reports.set(report.deviceId, report)
    return this._save()
  }

  remove(deviceId) {
    if (!this.reports.delete(deviceId)) return Promise.resolve()
    return this._save()
  }

  get(deviceId) {
    return this.reports.get(deviceId) ?? null
  }

  list() {
    return [...this.reports.values()]
  }

  /** Drop reports for devices that no longer exist (revoked / removed). */
  prune(validIds) {
    let changed = false
    for (const id of [...this.reports.keys()]) {
      if (!validIds.has(id)) {
        this.reports.delete(id)
        changed = true
      }
    }
    if (changed) this._save()
    return changed
  }
}

function normalizeSelfCheck(entry) {
  if (!entry || typeof entry !== 'object') return null
  return {
    ok: entry.ok === true,
    at: entry.at ?? 0,
    latencyMs: entry.latencyMs ?? null,
    error: entry.error ?? null,
    origin: entry.origin ?? '',
  }
}

/**
 * Compute the combined channel status from snapshots + live clients + phone reports.
 * Pure function (no I/O) so it is easy to unit test.
 */
export function computeChannelStatus({
  lanSnap = {},
  channelSnap = {},
  lanEnabled = true,
  clients = [],
  devices = [],
  reports = [],
  selfCheck = null,
  now = Date.now(),
  freshMs = PHONE_REPORT_FRESH_MS,
} = {}) {
  const validIds = new Set((devices ?? []).map(d => d?.deviceId).filter(Boolean))
  const deviceNameOf = (id) => (devices ?? []).find(d => d?.deviceId === id)?.name || ''
  const clientList = (clients ?? [])
    .filter(c => c && c.deviceId)
    .map(c => ({
      deviceId: c.deviceId,
      deviceName: c.deviceName || deviceNameOf(c.deviceId) || 'iPhone',
      via: c.via === 'lan' || c.via === 'tailscale' ? c.via : (c.via === 'unknown' ? 'unknown' : 'loopback'),
      connectedAt: c.connectedAt ?? null,
      lastSeenAt: c.lastSeenAt ?? null,
    }))
  const reportList = (reports ?? []).filter(r => r && r.deviceId && (validIds.size === 0 || validIds.has(r.deviceId)))

  function latestProbe(kind) {
    let best = null
    for (const report of reportList) {
      const probe = (report.probes ?? []).find(p => p && p.kind === kind)
      if (!probe) continue
      const at = Number(probe.checkedAt ?? report.at) || 0
      if (!best || at > best.at) best = { at, probe, report }
    }
    if (!best) return null
    return {
      deviceId: best.report.deviceId,
      deviceName: best.report.deviceName || deviceNameOf(best.report.deviceId) || '',
      ok: best.probe.ok === true,
      origin: best.probe.origin || '',
      latencyMs: best.probe.ok ? (best.probe.latencyMs ?? null) : null,
      error: best.probe.error || null,
      hint: best.probe.hint || null,
      at: best.at,
      fresh: now - best.at <= freshMs,
    }
  }

  const connectedDevices = (via) => clientList
    .filter(c => c.via === via)
    .sort((a, b) => (a.connectedAt ?? 0) - (b.connectedAt ?? 0))
    .map(c => ({ deviceId: c.deviceId, deviceName: c.deviceName, connectedAt: c.connectedAt, lastSeenAt: c.lastSeenAt }))

  const selfCheckOut = selfCheck && typeof selfCheck === 'object'
    ? { at: selfCheck.at ?? now, lan: normalizeSelfCheck(selfCheck.lan), tailscale: normalizeSelfCheck(selfCheck.tailscale) }
    : null

  // ---------------- LAN ----------------
  const lanAddresses = Array.isArray(lanSnap.addresses) ? lanSnap.addresses : []
  const lanOrigins = Array.isArray(lanSnap.origins) ? lanSnap.origins : []
  const lanOrigin = lanOrigins[0] || ''
  const lanState = lanSnap.state || 'pending'
  const lanDisabled = lanEnabled === false || lanState === 'disabled'
  const lanLocalReady = !lanDisabled && lanState === 'ready' && lanAddresses.length > 0 && lanOrigins.length > 0
  const lanClients = connectedDevices('lan')
  const lanReport = latestProbe('lan')
  const lanSelf = selfCheckOut?.lan ?? null
  const lanReachable = lanSelf ? lanSelf.ok !== false : null
  const lanPhoneOk = lanClients.length > 0 || Boolean(lanReport?.fresh && lanReport.ok)
  const lanOK = lanLocalReady && lanReachable !== false && lanPhoneOk
  const lanStatus = lanDisabled ? 'disabled' : (!lanLocalReady || lanReachable === false ? 'failed' : (lanOK ? 'ok' : 'ready'))

  const lanHints = []
  const lanCodes = []
  const addLanHint = (code, text) => { lanCodes.push(code); lanHints.push(text) }
  if (lanDisabled) {
    addLanHint('lan_disabled', '局域网直连已关闭（配置 lanEnabled: false）。在插件配置中开启并重启网关后可用。')
  } else if (lanState === 'pending') {
    addLanHint('lan_detecting', '正在检测局域网地址与 Bonjour 广播，请稍后点「重新检测通道」。')
  } else if (!lanLocalReady) {
    if (lanState === 'error') {
      addLanHint('lan_local_error', `Bonjour 广播异常：${lanSnap.error || '未知原因'}。可点「重新检测通道」重试；按 IP 直连通常仍然可用。`)
    } else {
      addLanHint('lan_no_address', `未检测到局域网 IP 地址${lanSnap.error ? `：${lanSnap.error}` : ''}。请确认 Mac 已连接 Wi‑Fi 或以太网，然后点「重新检测通道」。`)
    }
  } else {
    if (lanReachable === false) {
      addLanHint('lan_selfcheck_failed', `网关自检无法访问局域网地址 ${lanSelf.origin || lanOrigin}：${lanSelf.error || '请求失败'}。请检查 macOS 防火墙是否允许传入连接，或更换 Wi‑Fi。`)
    }
    if (lanClients.length === 0) {
      if (lanReport && !lanReport.ok && lanReport.fresh) {
        addLanHint('lan_phone_failed', `手机最近一次经局域网连接失败：${lanReport.error || '未知原因'}${lanReport.hint ? `（手机端提示：${lanReport.hint}）` : ''}。请确认 iPhone 与 Mac 在同一 Wi‑Fi、路由器未开启 AP 隔离，并允许 App 的本地网络权限。`)
      } else if (validIds.size === 0) {
        addLanHint('lan_no_device', '还没有配对的手机：点「生成配对码」并在 iPhone 上完成配对。')
      } else if (!(lanReport?.fresh && lanReport.ok)) {
        addLanHint('lan_waiting_phone', '本机局域网通道已就绪，但还没有手机通过局域网连上：请确认 iPhone 与 Mac 处于同一 Wi‑Fi（非访客网络、未开启 AP 隔离），并在 iPhone 设置中允许 dsh mobile 的「本地网络」权限。')
      }
    }
  }

  const lan = {
    kind: 'lan',
    label: '局域网直连',
    labelEn: 'LAN direct',
    status: lanStatus,
    ok: lanOK,
    localReady: lanLocalReady,
    localState: lanDisabled ? 'disabled' : lanState,
    localError: lanDisabled ? null : (lanSnap.error || null),
    enabled: !lanDisabled,
    origin: lanOrigin,
    origins: lanOrigins,
    addresses: lanAddresses,
    serviceType: lanSnap.serviceType || '_dsh-mobile._tcp',
    serviceName: lanSnap.serviceName || '',
    advertised: Boolean(lanSnap.advertised),
    reachable: lanReachable,
    selfCheck: lanSelf,
    phoneConnected: lanClients.length > 0,
    connections: lanClients.length,
    devices: lanClients,
    phoneReport: lanReport,
    phoneOk: lanPhoneOk,
    hintCodes: lanCodes,
    hints: lanHints,
  }

  // ---------------- Tailscale ----------------
  const tsMeta = channelSnap.tailscale && typeof channelSnap.tailscale === 'object' ? channelSnap.tailscale : {}
  const tsState = channelSnap.state || 'pending'
  const tsOrigin = channelSnap.publicOrigin || ''
  const tsMode = channelSnap.mode || ''
  const tsDisabled = tsState === 'disabled'
  const tsLocalReady = tsState === 'ready' && Boolean(tsOrigin)
  const tsClients = connectedDevices('tailscale')
  const tsReport = latestProbe('tailscale')
  const tsSelf = selfCheckOut?.tailscale ?? null
  const tsReachable = tsSelf ? tsSelf.ok !== false : null
  const tsPhoneOk = tsClients.length > 0 || Boolean(tsReport?.fresh && tsReport.ok)
  const tsOK = tsLocalReady && tsReachable !== false && tsPhoneOk
  const tsStatus = tsDisabled ? 'disabled' : (!tsLocalReady || tsReachable === false ? 'failed' : (tsOK ? 'ok' : 'ready'))

  const tsHints = []
  const tsCodes = []
  const addTsHint = (code, text) => { tsCodes.push(code); tsHints.push(text) }
  if (tsDisabled) {
    addTsHint('tailscale_disabled', 'Tailscale 自动通道已关闭（autoTailscale: false 且未配置 publicUrl）。')
  } else if (tsState === 'pending') {
    addTsHint('tailscale_detecting', '正在检测 Tailscale 状态与已开放的 HTTPS 端口，请稍后点「重新检测通道」。')
  } else if (tsState === 'unavailable' && tsMeta.installed === false) {
    addTsHint('tailscale_not_installed', '未检测到 Tailscale（或命令不可用）。请安装并登录 Tailscale，或仅使用局域网直连。')
  } else if (tsState === 'disconnected') {
    addTsHint('tailscale_offline', `Mac 上的 Tailscale 未连接${tsMeta.backendState ? `（${tsMeta.backendState}）` : ''}${channelSnap.error ? `：${channelSnap.error}` : ''}。请打开 Tailscale 并确认已登录。`)
  } else if (!tsLocalReady) {
    addTsHint('tailscale_channel_error', `Tailscale 通道未就绪：${channelSnap.error || tsState || '未知原因'}。请确认 tailscale serve 正常后点「重新检测通道」。`)
  } else {
    if (tsReachable === false) {
      addTsHint('tailscale_selfcheck_failed', `网关自检无法经 Tailscale 访问 ${tsOrigin}：${tsSelf.error || '请求失败'}。请确认 Tailscale 在线，并点「重新检测通道」。`)
    }
    if (tsClients.length === 0) {
      if (tsReport && !tsReport.ok && tsReport.fresh) {
        addTsHint('tailscale_phone_failed', `手机最近一次经 Tailscale 连接失败：${tsReport.error || '未知原因'}${tsReport.hint ? `（手机端提示：${tsReport.hint}）` : ''}。请打开 iPhone 上的 Tailscale 并确认已连接、与 Mac 登录同一 tailnet。`)
      } else if (validIds.size > 0 && !(tsReport?.fresh && tsReport.ok)) {
        addTsHint('tailscale_waiting_phone', `本机 Tailscale 通道已就绪（${tsOrigin}），但还没有手机经 Tailscale 连上：请在 iPhone 上打开 Tailscale 并登录同一 tailnet。`)
      }
    }
  }

  const tailscale = {
    kind: 'tailscale',
    label: 'Tailscale 远程',
    labelEn: 'Tailscale remote',
    status: tsStatus,
    ok: tsOK,
    localReady: tsLocalReady,
    localState: tsState,
    localError: channelSnap.error || null,
    enabled: !tsDisabled,
    mode: tsMode,
    origin: tsOrigin,
    publicOrigin: tsOrigin,
    port: channelSnap.port ?? null,
    path: channelSnap.path || '',
    reusedOpenPort: Boolean(channelSnap.reusedOpenPort),
    mountAdded: Boolean(channelSnap.mountAdded),
    tailscale: {
      installed: tsMeta.installed ?? null,
      backendState: tsMeta.backendState || '',
      dnsName: tsMeta.dnsName || '',
      selfOnline: Boolean(tsMeta.selfOnline),
    },
    reachable: tsReachable,
    selfCheck: tsSelf,
    phoneConnected: tsClients.length > 0,
    connections: tsClients.length,
    devices: tsClients,
    phoneReport: tsReport,
    phoneOk: tsPhoneOk,
    hintCodes: tsCodes,
    hints: tsHints,
  }

  // ---------------- aggregate ----------------
  let latestClient = null
  for (const c of clientList) {
    if (!latestClient || (c.lastSeenAt ?? 0) > (latestClient.lastSeenAt ?? 0)) latestClient = c
  }
  const current = latestClient ? (latestClient.via === 'unknown' ? 'loopback' : latestClient.via) : null
  const connections = {
    lan: clientList.filter(c => c.via === 'lan').length,
    tailscale: clientList.filter(c => c.via === 'tailscale').length,
    loopback: clientList.filter(c => c.via === 'loopback' || c.via === 'unknown').length,
  }

  return {
    checkedAt: now,
    current,
    connections,
    selfCheck: selfCheckOut,
    lan,
    tailscale,
  }
}
