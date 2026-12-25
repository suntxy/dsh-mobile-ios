import http from 'node:http'
import { hostname } from 'node:os'
import { readFileSync } from 'node:fs'
import { GatewayError, badRequest, forbidden, notFound, conflict } from './errors.js'
import {
  Router, sendJson, sendText, sendError, getToken, redactUrl, isDirectLoopback,
  assertAdminRequest, applyCors, parseUrl, classifyRequestChannel,
} from './http.js'
import { ChannelReports, computeChannelStatus, sanitizeChannelReport } from './channels.js'
import { StreamHub } from './stream.js'
import { TailscaleChannel } from './tailscale.js'
import { LanChannel } from './lan.js'
import { DeviceStore, effectivePermissions, PERMISSION_DEFAULTS } from './store.js'
import { ApprovalBroker } from './approvals.js'
import { QuestionBroker } from './questions.js'
import { FileService } from './files.js'
import {
  SessionCache, resultsForSession, publicResultSummary, resultContent, rawResultText, artifactsFromEvents,
} from './results.js'
import { UpstreamProxy } from './upstream.js'
import { createLogger } from './logger.js'
import { normalizeSession, sanitizeEvent, parseToolArguments, commandOfToolCall, isSystemInjectedUserMessage } from './bridge/normalize.js'
import { registerPublic } from './routes/public.js'
import { registerAdmin } from './routes/admin.js'
import { registerSessions } from './routes/sessions.js'
import { registerFiles } from './routes/files.js'
import { registerSchedules } from './routes/schedules.js'
import { registerPlugins } from './routes/plugins.js'
import { registerSettings } from './routes/settings.js'
import { API_VERSION, API_PREFIX, GATEWAY_VERSION, HOST_ID, WS_TOOL_RESULT_TRUNCATE } from './version.js'

function hostnameSafe() {
  try { return hostname() } catch { return 'mac' }
}

/**
 * MobileGateway: the single orchestration object behind every route.
 *
 * It owns the device store, WebSocket hub, approval broker, file service, session cache and
 * the REST router, and adapts a "bridge" (real host or mock) into the phone-facing contract.
 */
export class MobileGateway {
  constructor({ ctx = null, config, bridge, logger = null, qrSvg = null, tailscale = null, lan = null, fetchImpl = null } = {}) {
    if (!config) throw new Error('MobileGateway requires a normalized config')
    if (!bridge) throw new Error('MobileGateway requires a bridge')
    this.ctx = ctx
    this.config = config
    this.bridge = bridge
    this.logger = logger ?? createLogger({ stateDir: config.stateDir })
    this.qrSvg = typeof qrSvg === 'function' ? qrSvg : null

    this.started = false
    this.stopped = false
    this.server = null
    this.actualPort = null
    this.startedAt = Date.now()

    this.store = new DeviceStore({ stateDir: config.stateDir, tokenTtlDays: config.tokenTtlDays })
    this.cache = new SessionCache({ maxEventsPerSession: 3000, maxSessions: 30 })
    this._sessionMeta = new Map()
    this._recentCalls = new Map()
    this._sessionsTimer = null
    this._hostInfoCache = null
    this._publicOrigin = ''
    this._publicOriginAt = 0
    this._workspacesTimer = null
    this._scheduleDeliveries = new Map()
    this._scheduleDeliveryBaselineReady = false
    this._scheduleBaselinePromise = null
    this._scheduleDeliveryBusy = false
    this._scheduleDeliveryAgain = false

    this.hub = new StreamHub({
      store: this.store,
      config,
      logger: this.logger,
      snapshotProvider: client => this.snapshotFor(client),
    })
    this.files = new FileService({ bridge, config, logger: this.logger })
    this.upstream = new UpstreamProxy({ getCtx: () => this.ctx, config, logger: this.logger })
    const loopbackHost = ['0.0.0.0', '::', '[::]'].includes(config.bind) ? '127.0.0.1' : config.bind
    this.channel = new TailscaleChannel({
      config,
      logger: this.logger,
      getPort: () => this.actualPort ?? this.config.port,
      getLoopbackHost: () => loopbackHost,
      ...(tailscale && typeof tailscale === 'object' ? tailscale : {}),
    })
    this.lan = new LanChannel({
      config,
      logger: this.logger,
      getPort: () => this.actualPort ?? this.config.port,
      getHostName: () => this.hostInfo().name,
      ...(lan && typeof lan === 'object' ? lan : {}),
    })
    this._lanTimer = null
    // Channel connectivity: per-device phone probe reports + periodic gateway self-check.
    this.channelReports = new ChannelReports({ stateDir: config.stateDir, logger: this.logger })
    this._selfCheck = null
    this._selfCheckTimer = null
    this._selfCheckKick = null
    this._checkAborts = new Set()
    this._selfCheckFetch = typeof fetchImpl === 'function'
      ? fetchImpl
      : (typeof globalThis.fetch === 'function' ? globalThis.fetch.bind(globalThis) : null)
    this.broker = new ApprovalBroker({
      bridge,
      hub: this.hub,
      store: this.store,
      config,
      logger: this.logger,
      onSessionChanged: session => this._handleBridgeSessionChange(session),
    })
    this.questions = new QuestionBroker({
      hub: this.hub,
      logger: this.logger,
      store: this.store,
      onChanged: () => this.scheduleSessionsBroadcast(),
      answerContinued: (sessionId, callId, answer) => this.bridge.answerContinuedQuestion(sessionId, callId, answer),
    })

    this.router = new Router()
    registerPublic(this.router, this)
    registerFiles(this.router, this)
    registerSessions(this.router, this)
    registerSchedules(this.router, this)
    registerPlugins(this.router, this)
    registerSettings(this.router, this)
    registerAdmin(this.router, this)

    this._wireBridge()
  }

  // ------------------------------------------------------------------ lifecycle

  async start() {
    if (this.started) return this
    this.started = true
    this.stopped = false
    await this.store.init()
    await this.channelReports.init().catch(() => {})
    try { await this.bridge.init?.() } catch (error) {
      this.logger.warn(`bridge init failed: ${error?.message ?? error}`)
    }
    if (typeof this.bridge.onReady === 'function') {
      try { await this.bridge.onReady(this) } catch (error) { this.logger.warn(`bridge onReady: ${error?.message ?? error}`) }
    }
    // Remember the already-delivered schedules once at startup so the first new
    // `lastDelivery` after a schedule/changed event (or mock run) becomes one notice.
    if (typeof this.bridge.schedules === 'function') {
      this._scheduleBaselinePromise = this._seedScheduleDeliveries()
    }
    this.hub.bindHandlers({
      subscribe: (client, info) => {
        if (!info?.sessionId) return
        try { this.bridge.ensureFollow?.(info.sessionId) } catch { /* optional */ }
      },
    })
    return this
  }

  /** Start the gateway HTTP server on config.bind:config.port (or an ephemeral port when port=0). */
  async listen(port = this.config.port, bind = this.config.bind) {
    await this.start()
    if (this.server) return this.address()
    const resolvedBind = this.lan.resolveBind(bind)
    const server = http.createServer((req, res) => { void this.handle(req, res) })
    server.on('clientError', (error, socket) => {
      try { socket.end('HTTP/1.1 400 Bad Request\r\n\r\n') } catch { /* ignore */ }
    })
    this.hub.attach(server)
    await new Promise((resolve, reject) => {
      const onError = (error) => reject(error)
      server.once('error', onError)
      server.listen(port, resolvedBind, () => {
        server.off('error', onError)
        resolve()
      })
    })
    this.server = server
    this.actualPort = server.address()?.port ?? port
    this.actualBind = resolvedBind
    this.logger.info(`listening on http://${resolvedBind === '0.0.0.0' ? '127.0.0.1' : resolvedBind}:${this.actualPort}${this.lan.enabled ? ` (LAN ${resolvedBind}:${this.actualPort})` : ''}`)
    // Warm up the Tailscale channel in the background: detect the tailnet + already-open
    // `tailscale serve` port and auto-mount under a sub-path. Failure never blocks listening.
    void this.channel.ensure().catch(() => {})
    // Advertise on the LAN via Bonjour and keep addresses fresh (Wi-Fi / DHCP changes).
    void this.lan.ensure().catch(() => {})
    if (this.lan.enabled && !this._lanTimer) {
      this._lanTimer = setInterval(() => { void this.lan.ensure().catch(() => {}) }, 20_000)
      this._lanTimer.unref?.()
    }
    // Keep the gateway self-check warm on real hosts (mock bridges skip it to stay deterministic).
    if (!this.hostInfo().mock && !this._selfCheckTimer) {
      this._selfCheckKick = setTimeout(() => { void this.checkChannels().catch(() => {}) }, 800)
      this._selfCheckKick.unref?.()
      this._selfCheckTimer = setInterval(() => { void this.checkChannels().catch(() => {}) }, 45_000)
      this._selfCheckTimer.unref?.()
    }
    return this.address()
  }

  address() {
    return { host: this.actualBind ?? this.config.bind, port: this.actualPort ?? this.config.port, origin: `http://127.0.0.1:${this.actualPort ?? this.config.port}` }
  }

  stop() {
    this.stopped = true
    if (this._sessionsTimer) { clearTimeout(this._sessionsTimer); this._sessionsTimer = null }
    if (this._workspacesTimer) { clearTimeout(this._workspacesTimer); this._workspacesTimer = null }
    if (this._lanTimer) { clearInterval(this._lanTimer); this._lanTimer = null }
    if (this._selfCheckTimer) { clearInterval(this._selfCheckTimer); this._selfCheckTimer = null }
    if (this._selfCheckKick) { clearTimeout(this._selfCheckKick); this._selfCheckKick = null }
    for (const ac of [...this._checkAborts]) { try { ac.abort() } catch { /* ignore */ } }
    this._checkAborts.clear()
    try { this.lan?.teardownSync?.() } catch { /* ignore */ }
    try { this.channel?.teardownSync?.() } catch { /* ignore */ }
    try { this.hub.close() } catch { /* ignore */ }
    try { this.server?.close() } catch { /* ignore */ }
    try { this.bridge.stop?.() } catch { /* ignore */ }
    this.server = null
  }

  // ------------------------------------------------------------------ HTTP entry

  async handle(req, res, options = {}) {
    const viaHost = Boolean(options.viaHost)
    // Host-mounted routes (/dsh-mobile-gateway/...) arrive with the prefix still attached.
    const strip = typeof options.stripPrefix === 'string' ? options.stripPrefix : ''
    if (strip && typeof req.url === 'string') {
      const qi = req.url.indexOf('?')
      const pathPart = qi >= 0 ? req.url.slice(0, qi) : req.url
      const queryPart = qi >= 0 ? req.url.slice(qi) : ''
      if (pathPart === strip || pathPart.startsWith(`${strip}/`)) {
        req.url = `${pathPart.slice(strip.length) || '/'}${queryPart}`
      }
    }
    try {
      applyCors(req, res)
      if (req.method === 'OPTIONS') {
        res.writeHead(204, { 'access-control-max-age': '600' })
        res.end()
        return
      }
      const url = parseUrl(req)
      const pathname = url.pathname

      if (this.config.uiProxy && (pathname === '/ui' || pathname.startsWith('/ui/'))) {
        const rest = pathname.replace(/^\/ui/, '') || '/'
        await this.upstream.proxy(req, res, `${rest}${url.search}`)
        return
      }
      if (this.config.mobileWeb && (pathname === '/m' || pathname === '/m/' || pathname === '/m/index.html')) {
        this.serveMobileWeb(req, res)
        return
      }
      if (pathname === '/favicon.ico') {
        res.writeHead(204)
        res.end()
        return
      }

      const matched = this.router.match(req.method, pathname)
      if (!matched) {
        if (pathname.startsWith('/mobile-api/')) {
          sendJson(res, 404, { error: { code: 'FEATURE_UNAVAILABLE', message: '接口不存在或宿主版本不支持' } })
        } else {
          sendJson(res, 404, { error: { code: 'NOT_FOUND', message: 'Not found' } })
        }
        return
      }
      if (matched.methodNotAllowed) {
        sendJson(res, 405, { error: { code: 'METHOD_NOT_ALLOWED', message: '方法不允许' } })
        return
      }
      const { route, params } = matched
      const meta = route.meta ?? {}
      if (meta.admin) assertAdminRequest(req, { viaHost })
      if (meta.loopback && !viaHost && !isDirectLoopback(req)) {
        throw forbidden('LOOPBACK_ONLY', '该接口仅允许本机回环访问')
      }
      let device = null
      if (meta.auth) {
        // Query-string tokens are accepted only on GET /files/raw (AVFoundation Range streaming).
        const allowQueryToken = req.method === 'GET' && pathname === `${API_PREFIX}/files/raw`
        device = this.store.authenticate(getToken(req, url, { allowQuery: allowQueryToken }))
        this.store.touch(device)
        if (meta.perm) {
          const eff = effectivePermissions(device.permissions)
          if (!eff[meta.perm]) {
            if (device.permissions?.readOnly) throw forbidden('READ_ONLY', '设备处于只读模式，仅可查看')
            throw forbidden('PERMISSION_DENIED', '设备权限不足，请让桌面端放开对应开关')
          }
        }
      }
      const ctx = { params, query: url.searchParams, device, url, req, viaHost }
      await route.handler(req, res, ctx)
    } catch (error) {
      if (!(error instanceof GatewayError) && !res.headersSent) {
        this.logger.error(`request failed ${req.method} ${redactUrl(req.url)}: ${error?.stack ?? error}`)
      }
      if (!res.headersSent) {
        sendError(res, error)
      } else {
        try { res.end() } catch { /* ignore */ }
      }
    }
  }

  serveMobileWeb(req, res) {
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      sendJson(res, 405, { error: { code: 'METHOD_NOT_ALLOWED', message: '方法不允许' } })
      return
    }
    try {
      const html = readFileSync(new URL('./assets/mobile.html', import.meta.url), 'utf8')
        .replaceAll('__GATEWAY_VERSION__', GATEWAY_VERSION)
        .replaceAll('__API_VERSION__', String(API_VERSION))
      const body = Buffer.from(html)
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'content-length': String(body.length), 'cache-control': 'no-store' })
      res.end(req.method === 'HEAD' ? undefined : body)
    } catch (error) {
      this.logger.warn(`mobile web unavailable: ${error?.message ?? error}`)
      sendJson(res, 404, { error: { code: 'FEATURE_UNAVAILABLE', message: '移动网页兜底页不可用' } })
    }
  }

  // ------------------------------------------------------------------ host & features

  hostInfo() {
    if (this._hostInfoCache) return this._hostInfoCache
    let info = {}
    try { info = this.bridge.info?.() ?? {} } catch { info = {} }
    const host = {
      name: info.hostName || hostnameSafe(),
      hostId: info.hostId || `host_${hostnameSafe()}`,
      dshVersion: info.dshVersion || 'unknown',
      platform: info.platform || process.platform,
      mock: Boolean(info.mock),
    }
    this._hostInfoCache = host
    return host
  }

  canToggleAutoFor(device) {
    if (!device) return false
    const eff = effectivePermissions(device.permissions)
    if (!eff.allowToggleAuto) return false
    try {
      // 0.4.10+: the gate covers the full dsh permission preset catalog, not only "auto".
      return Boolean(this.bridge.hasPermissionPresets?.() ?? this.bridge.canSetMode?.())
    } catch { return false }
  }

  features() {
    let modeToggle = false
    try { modeToggle = Boolean(this.bridge.canSetMode?.()) } catch { modeToggle = false }
    return {
      stream: true,
      approvals: true,
      approvalMode: true,
      modeToggle,
      results: true,
      files: true,
      diffs: true,
      export: true,
      commands: true,
      skills: true,
      search: true,
      rename: true,
      archive: true,
      workspaces: true,
      models: true,
      jobs: true,
      terminals: true,
      schedules: typeof this.bridge.schedules === 'function',
      scheduleHistory: typeof this.bridge.scheduleHistory === 'function',
      plugins: typeof this.bridge.pluginBundles === 'function',
      questions: true,
      permissionPresets: Boolean(this.bridge.hasPermissionPresets?.()),
      uiProxy: Boolean(this.config.uiProxy),
      mobileWeb: Boolean(this.config.mobileWeb),
      qr: typeof this.qrSvg === 'function',
    }
  }

  featureList() {
    return Object.entries(this.features()).filter(([, v]) => v === true).map(([k]) => k)
  }

  healthPayload() {
    const host = this.hostInfo()
    return {
      ok: true,
      name: 'dsh-mobile-gateway',
      gatewayVersion: GATEWAY_VERSION,
      apiVersion: API_VERSION,
      hostId: HOST_ID,
      serverTime: Date.now(),
      uptimeSec: Math.floor((Date.now() - this.startedAt) / 1000),
      host,
      features: this.features(),
      featureList: this.featureList(),
    }
  }

  /** Public origin phones should use (auto Tailscale channel, or explicit publicUrl). */
  async publicOrigin() {
    const snap = await this.channel.ensure()
    return snap.publicOrigin || ''
  }

  /** Force a re-check of Tailscale state / open serve ports (desktop panel "re-detect"). */
  async refreshChannel() {
    return this.channel.refresh()
  }

  /** Full auto-channel snapshot for the desktop settings panel. */
  channelSnapshot() {
    return this.channel.snapshot()
  }

  /** Force a re-read of LAN interfaces / re-register Bonjour (desktop "refresh"). */
  async refreshLan() {
    return this.lan.refresh()
  }

  /** Current LAN discovery snapshot. */
  lanSnapshot() {
    return this.lan.snapshot()
  }

  /**
   * Combined LAN + Tailscale connectivity for the desktop panel and phone settings:
   * host readiness (snapshots + gateway self-check) joined with live phone sockets and the
   * latest phone probe reports. Synchronous — reads cached snapshots only.
   */
  channelStatus({ lan = null, channel = null } = {}) {
    const lanSnap = lan ?? this.lan.snapshot()
    const channelSnap = channel ?? this.channel.snapshot()
    const devices = this.store.state.devices.map(d => ({ deviceId: d.deviceId, name: d.name, lastSeenAt: d.lastSeenAt ?? null }))
    const clients = [...this.hub.clients.values()].map(c => ({
      deviceId: c.deviceId,
      deviceName: c.device?.name ?? this.store.getDevice(c.deviceId)?.name ?? 'iPhone',
      via: c.via ?? 'unknown',
      connectedAt: c.connectedAt,
      lastSeenAt: c.lastSeenAt,
    }))
    return computeChannelStatus({
      lanSnap,
      channelSnap,
      lanEnabled: this.lan.enabled !== false && this.config.lanEnabled !== false,
      clients,
      devices,
      reports: this.channelReports.list(),
      selfCheck: this._selfCheck,
      now: Date.now(),
    })
  }

  /**
   * Active gateway self-check: GET <lanOrigin>/health and <publicOrigin>/health from the Mac
   * itself to prove the listener / Tailscale mount actually answers. Never throws.
   */
  async checkChannels() {
    const lan = await this.lan.ensure().catch(() => this.lan.snapshot())
    const channel = await this.channel.ensure().catch(() => this.channel.snapshot())
    const targets = []
    if (lan?.state === 'ready' && lan.origins?.[0]) {
      const origin = String(lan.origins[0]).replace(/\/+$/, '')
      targets.push({ kind: 'lan', origin, url: `${origin}/mobile-api/v1/health`, timeoutMs: 1800 })
    }
    if (channel?.state === 'ready' && channel.publicOrigin) {
      const origin = String(channel.publicOrigin).replace(/\/+$/, '')
      targets.push({ kind: 'tailscale', origin, url: `${origin}/mobile-api/v1/health`, timeoutMs: 3000 })
    }
    const result = { at: Date.now() }
    await Promise.all(targets.map(async (target) => {
      const started = Date.now()
      const entry = { ok: false, at: 0, latencyMs: null, error: null, origin: target.origin }
      if (typeof this._selfCheckFetch !== 'function') {
        entry.error = '运行时缺少 fetch'
        entry.at = Date.now()
        result[target.kind] = entry
        return
      }
      const ac = new AbortController()
      this._checkAborts.add(ac)
      const timer = setTimeout(() => { try { ac.abort() } catch { /* ignore */ } }, target.timeoutMs)
      timer.unref?.()
      try {
        const res = await this._selfCheckFetch(target.url, { method: 'GET', signal: ac.signal, headers: { 'x-dsh-selfcheck': '1' } })
        entry.ok = Boolean(res?.ok)
        entry.error = entry.ok ? null : `HTTP ${res?.status ?? '?'}`
      } catch (error) {
        entry.error = error?.name === 'AbortError'
          ? `超时（${target.timeoutMs} ms 内无响应）`
          : String(error?.cause?.code || error?.code || error?.message || error).slice(0, 200)
        entry.error = entry.error || '请求失败'
      } finally {
        clearTimeout(timer)
        this._checkAborts.delete(ac)
        entry.at = Date.now()
        entry.latencyMs = entry.at - started
        result[target.kind] = entry
      }
    }))
    this._selfCheck = result
    return result
  }

  /** Store the phone's latest channel probe report and return the recomputed status. */
  async reportChannels(device, body, req = null) {
    const via = req ? classifyRequestChannel(req) : 'unknown'
    const report = sanitizeChannelReport(body, { device, via, now: Date.now() })
    await this.channelReports.set(report)
    // Drop reports of devices that were revoked / removed since.
    this.channelReports.prune(new Set(this.store.state.devices.map(d => d.deviceId)))
    return this.channelStatus()
  }

  /**
   * Ordered connection candidates for the phone: LAN direct first, Tailscale second, loopback
   * (simulator / local debugging) last. Each entry carries the full origin including any sub-path.
   */
  async endpoints({ channel = null } = {}) {
    const ch = channel ?? await this.channel.ensure().catch(() => this.channel.snapshot())
    const lanSnap = await this.lan.ensure().catch(() => this.lan.snapshot())
    const port = this.actualPort ?? this.config.port
    const list = []
    const seen = new Set()
    const push = (entry) => {
      if (!entry.origin || seen.has(entry.origin)) return
      seen.add(entry.origin)
      list.push(entry)
    }
    for (const origin of lanSnap.origins ?? []) {
      push({ kind: 'lan', origin, priority: 10, label: '局域网直连', plaintext: true })
    }
    if (ch?.publicOrigin) {
      push({ kind: 'tailscale', origin: ch.publicOrigin, priority: 20, label: 'Tailscale 远程', plaintext: false })
    }
    push({ kind: 'loopback', origin: `http://127.0.0.1:${port}`, priority: 90, label: '本机回环（模拟器 / 本机调试）', plaintext: true, simulatorOnly: true })
    return list
  }

  async _discoveryState() {
    const channel = await this.channel.ensure()
    const lan = await this.lan.ensure().catch(() => this.lan.snapshot())
    const endpoints = await this.endpoints({ channel })
    return {
      channel,
      lan,
      endpoints,
      lanOrigin: endpoints.find(e => e.kind === 'lan')?.origin || '',
      publicOrigin: channel.publicOrigin || '',
      primaryOrigin: endpoints.find(e => e.kind !== 'loopback')?.origin || '',
    }
  }

  // ------------------------------------------------------------------ pairing / devices (admin)

  async beginPair() {
    const pairing = await this.store.beginPairing()
    const { channel, lan, endpoints, lanOrigin, publicOrigin, primaryOrigin } = await this._discoveryState()
    const host = this.hostInfo()
    const loopbackOrigin = this.address().origin
    const candidates = endpoints.map(e => e.origin)
    const pairUrl = primaryOrigin
      ? `dshmobile://pair?host=${encodeURIComponent(primaryOrigin)}&code=${pairing.code}&endpoints=${encodeURIComponent(candidates.join(','))}`
      : ''
    let instructions
    if (primaryOrigin) {
      const where = lanOrigin
        ? '同一 Wi‑Fi 下 iPhone 会自动发现这台 Mac 并通过局域网直连'
        : '已通过 Tailscale 自动通道暴露，手机需在同一 tailnet'
      instructions = `在 iPhone 上打开 dsh mobile → 配对 → 扫描二维码或粘贴配对链接，或手动输入主机 ${primaryOrigin} 与配对码 ${pairing.code}（${where}；5 分钟内有效，仅可使用一次）`
    } else {
      const why = channel.error || lan.error || 'Tailscale 未连接或未登录，且未检测到局域网地址'
      instructions = `自动通道尚未就绪：${why}。请将 Mac 连接 Wi‑Fi（与 iPhone 同一局域网），或打开 Tailscale 并登录，然后在桌面端「手机连接」点「重新检测通道」后再生成配对码；本机模拟器调试可直接使用 ${loopbackOrigin}。`
    }
    try { await this.store.appendActivity({ action: 'pair-begin', source: 'desktop' }) } catch { /* ignore */ }
    return {
      code: pairing.code,
      expiresAt: pairing.expiresAt,
      ttlMs: pairing.ttlMs,
      host: { name: host.name, hostId: host.hostId, dshVersion: host.dshVersion },
      publicOrigin,
      lanOrigin,
      loopbackOrigin,
      primaryOrigin,
      endpoints,
      candidates,
      pairUrl,
      channel,
      lan,
      instructions,
    }
  }

  async completePair(req, body) {
    const code = String(body.code ?? '').trim()
    const deviceName = body.deviceName ?? body.name ?? ''
    if (!code) throw badRequest('缺少配对码')
    const result = await this.store.completePairing({ code, deviceName, permissions: PERMISSION_DEFAULTS })
    const { device, token } = result
    await this.store.appendActivity({ action: 'pair', source: 'phone', deviceId: device.deviceId, deviceName: device.name })
    this.logger.info(`paired new device ${device.deviceId} (${device.name})`)
    this.scheduleSessionsBroadcast()
    const { endpoints, primaryOrigin } = await this._discoveryState().catch(() => ({ endpoints: [], primaryOrigin: '' }))
    return {
      deviceId: device.deviceId,
      deviceName: device.name,
      token,
      endpoints,
      primaryOrigin,
      device: this.publicDeviceWithPresence(this.store.getDevice(device.deviceId) ?? device),
      host: this.hostInfo(),
      apiVersion: API_VERSION,
      gatewayVersion: GATEWAY_VERSION,
      me: this.meFor(device),
      features: this.features(),
    }
  }

  _presenceMap() {
    const map = new Map()
    for (const client of this.hub.clients.values()) {
      const entry = map.get(client.deviceId) ?? { online: true, connections: 0 }
      entry.connections += 1
      map.set(client.deviceId, entry)
    }
    return map
  }

  publicDeviceWithPresence(device) {
    if (!device) return null
    const pub = this.store.publicDevice(device)
    const clients = [...this.hub.clients.values()].filter(c => c.deviceId === pub.deviceId)
    const channels = { lan: 0, tailscale: 0, loopback: 0 }
    let latest = null
    for (const c of clients) {
      const via = c.via === 'lan' || c.via === 'tailscale' ? c.via : 'loopback'
      channels[via] += 1
      if (!latest || (c.lastSeenAt ?? 0) > (latest.lastSeenAt ?? 0)) latest = c
    }
    const latestVia = latest ? (latest.via === 'lan' || latest.via === 'tailscale' ? latest.via : 'loopback') : null
    return {
      ...pub,
      online: clients.length > 0,
      connections: clients.length,
      channel: latestVia,
      channels,
      effectivePermissions: effectivePermissions(pub.permissions),
    }
  }

  listDevicesWithPresence() {
    return this.store.listDevices().map((d) => {
      const raw = this.store.getDevice(d.deviceId)
      return this.publicDeviceWithPresence(raw ?? d)
    })
  }

  async pushSnapshotToDevice(deviceId) {
    for (const client of [...this.hub.clients.values()]) {
      if (client.deviceId !== deviceId) continue
      try {
        const snapshot = await this.snapshotFor(client)
        this.hub.send(client, 'snapshot', snapshot)
      } catch (error) {
        this.logger.warn(`push snapshot failed: ${error?.message ?? error}`)
      }
    }
  }

  async adminStatus() {
    const host = this.hostInfo()
    const port = this.actualPort ?? this.config.port
    const loopbackHost = ['0.0.0.0', '::', '[::]'].includes(this.config.bind) ? '127.0.0.1' : this.config.bind
    const channel = await this.channel.ensure()
    const lan = await this.lan.ensure().catch(() => this.lan.snapshot())
    const endpoints = await this.endpoints({ channel })
    const lanOrigin = endpoints.find(e => e.kind === 'lan')?.origin || ''
    const primaryOrigin = endpoints.find(e => e.kind !== 'loopback')?.origin || ''
    return {
      host,
      gateway: {
        id: HOST_ID,
        version: GATEWAY_VERSION,
        apiVersion: API_VERSION,
        port,
        bind: this.config.bind,
        listening: Boolean(this.server?.listening || this.started),
        stateDir: this.config.stateDir,
        logFile: this.logger.logFile ?? null,
      },
      origin: await this.upstream.origin().catch(() => ''),
      loopbackOrigin: `http://${loopbackHost}:${port}`,
      publicOrigin: channel.publicOrigin || '',
      channel,
      lan,
      lanOrigin,
      primaryOrigin,
      endpoints,
      channels: this.channelStatus({ lan, channel }),
      pairedDevices: this.store.state.devices.length,
      connectedClients: this.hub.clients.size,
      pairing: this.store.pairingStatus(),
      approvalFollowHost: this.config.approvalFollowHost,
      features: this.features(),
      mock: Boolean(host.mock),
    }
  }

  // ------------------------------------------------------------------ me / overview

  meFor(device) {
    const perms = effectivePermissions(device.permissions)
    const stored = { ...PERMISSION_DEFAULTS, ...device.permissions }
    const followHost = stored.followHost !== false
    return {
      deviceId: device.deviceId,
      deviceName: device.name,
      name: device.name,
      permissions: perms,
      storedPermissions: stored,
      readOnly: Boolean(stored.readOnly),
      followHost,
      allowToggleAuto: Boolean(stored.allowToggleAuto),
      canToggleAuto: this.canToggleAutoFor(device),
      pairedAt: device.createdAt,
      lastSeenAt: device.lastSeenAt ?? null,
      host: this.hostInfo(),
      gatewayVersion: GATEWAY_VERSION,
      apiVersion: API_VERSION,
      features: this.features(),
      featureList: this.featureList(),
      channels: this.channelStatus(),
    }
  }

  async overview() {
    let upstream = {}
    try { upstream = (await this.bridge.overview?.()) ?? {} } catch { upstream = {} }
    const host = this.hostInfo()
    return {
      host,
      hostName: upstream.hostName ?? host.name,
      dshVersion: upstream.dshVersion ?? host.dshVersion,
      gatewayVersion: GATEWAY_VERSION,
      apiVersion: API_VERSION,
      pluginsCount: upstream.pluginsCount ?? null,
      connectors: Array.isArray(upstream.connectors) ? upstream.connectors : [],
      model: upstream.model ?? null,
      features: this.features(),
      featureList: this.featureList(),
      stateDir: undefined,
    }
  }

  /**
   * The phone-facing Workspace view. `sessionIds` is dsh's authoritative membership
   * ledger (the same field the desktop groups by) — clients must not guess membership
   * from `cwd`. Everything outside every ledger belongs to the single Ungrouped bucket.
   */
  workspaceView(w) {
    return {
      workspaceId: w?.workspaceId,
      path: w?.path,
      title: w?.title || String(w?.path ?? '').split('/').filter(Boolean).pop() || '工作区',
      updatedAt: typeof w?.updatedAt === 'number' ? w.updatedAt : Date.parse(w?.updatedAt ?? '') || Date.now(),
      sessionIds: Array.isArray(w?.sessionIds) ? w.sessionIds.map(String) : [],
    }
  }

  async listWorkspaces() {
    const list = await this.bridge.workspaces().catch(() => [])
    const workspaces = (list ?? []).map(w => this.workspaceView(w))
    return {
      workspaces,
      recent: [...workspaces].sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0)).slice(0, 8),
    }
  }

  async models() {
    const catalog = (await this.bridge.models?.().catch(() => null)) ?? { groups: [] }
    const groups = (catalog.groups ?? []).map((g) => ({
      id: g.id,
      name: g.name || g.id,
      models: (g.models ?? []).map((m) => ({
        id: m.id,
        name: m.name || m.id,
        description: m.description ?? undefined,
        reasoning: m.reasoning ?? undefined,
        badge: m.badge ?? undefined,
      })),
    }))
    let fallback = catalog.default ?? null
    if (!fallback) {
      for (const g of groups) if (g.models.length) { fallback = { provider: g.id, model: g.models[0].id }; break }
    }
    return { groups, default: fallback, failures: catalog.failures ?? [] }
  }

  // ------------------------------------------------------------------ schedules

  async listSchedules({ active, limit, offset } = {}) {
    if (typeof this.bridge.schedules !== 'function') return { items: [], shown: 0, total: 0, available: false }
    try {
      const res = await this.bridge.schedules({ active, limit, offset })
      return {
        items: Array.isArray(res?.items) ? res.items : [],
        shown: typeof res?.shown === 'number' ? res.shown : (res?.items?.length ?? 0),
        total: typeof res?.total === 'number' ? res.total : (res?.items?.length ?? 0),
        available: res?.available !== false,
      }
    } catch (error) {
      if (error instanceof GatewayError) throw error
      throw new GatewayError(502, 'UPSTREAM_ERROR', error?.message ?? '读取定时任务失败')
    }
  }

  /** Aggregated saved deliveries across all tasks, newest first (Results page). */
  async scheduleResults({ limit = 100 } = {}) {
    const cap = Math.max(1, Math.min(200, Number(limit) || 100))
    if (typeof this.bridge.schedules !== 'function') return { items: [], total: 0, shown: 0, available: false, truncated: false }
    const list = await this.listSchedules({ limit: 200 })
    const available = typeof this.bridge.scheduleHistory === 'function'
    if (!available) return { items: [], total: 0, shown: 0, available: false, truncated: false }
    const perTask = await Promise.all(list.items.map(async (s) => {
      try {
        const h = await this.bridge.scheduleHistory(s.id, { limit: 50 })
        if (!h || !Array.isArray(h.records)) return []
        return h.records.map(r => ({
          scheduleId: String(s.id),
          title: String(s.title ?? ''),
          kind: String(s.kind ?? ''),
          status: String(s.status ?? ''),
          prompt: String(r.prompt ?? s.prompt ?? ''),
          scheduledAt: r.scheduledAt ?? null,
          deliveredAt: r.deliveredAt ?? null,
          targetSessionId: r.targetSessionId ?? null,
          messageId: r.messageId ?? null,
        }))
      } catch { return [] }
    }))
    const items = perTask.flat().sort((a, b) => Date.parse(String(b.deliveredAt ?? '')) - Date.parse(String(a.deliveredAt ?? '')))
    const slice = items.slice(0, cap)
    return { items: slice, total: items.length, shown: slice.length, available: true, truncated: items.length > cap }
  }

  _scheduleDeliveryKey(lastDelivery) {
    if (!lastDelivery || typeof lastDelivery !== 'object') return ''
    return `${String(lastDelivery.deliveredAt ?? '')}|${String(lastDelivery.messageId ?? '')}|${String(lastDelivery.targetSessionId ?? '')}`
  }

  /** Seed the seen-delivery map without emitting notifications. */
  async _seedScheduleDeliveries() {
    try {
      if (typeof this.bridge.schedules !== 'function') return
      const res = await this.bridge.schedules({ limit: 200 })
      this._recordScheduleDeliveries(Array.isArray(res?.items) ? res.items : [], true)
    } catch (error) {
      this.logger.debug?.(`schedule baseline: ${error?.message ?? error}`)
    } finally {
      this._scheduleDeliveryBaselineReady = true
    }
  }

  /** Diff `lastDelivery` and broadcast a `scheduled_task` frame for every new delivery. */
  _recordScheduleDeliveries(items, baselineOnly = false) {
    const liveIds = new Set()
    for (const s of items) {
      if (!s || !s.id) continue
      const id = String(s.id)
      liveIds.add(id)
      const key = this._scheduleDeliveryKey(s.lastDelivery)
      const prev = this._scheduleDeliveries.get(id)
      if (key) {
        const isNew = prev !== undefined ? prev !== key : !baselineOnly
        if (isNew && !baselineOnly && s.lastDelivery) {
          const d = s.lastDelivery
          const target = String(d.targetSessionId ?? s.target?.sessionId ?? '')
          if (target) {
            try {
              this.hub.publish('scheduled_task', {
                scheduleId: id,
                title: String(s.title ?? ''),
                kind: String(s.kind ?? ''),
                sessionId: target,
                deliveredAt: String(d.deliveredAt ?? ''),
                messageId: d.messageId ? String(d.messageId) : null,
              }, { sessionId: target, scope: 'all' })
            } catch (error) { this.logger.debug?.(`scheduled_task publish: ${error?.message ?? error}`) }
          }
        }
        this._scheduleDeliveries.set(id, key)
      } else {
        this._scheduleDeliveries.set(id, '')
      }
    }
    for (const id of [...this._scheduleDeliveries.keys()]) {
      if (!liveIds.has(id)) this._scheduleDeliveries.delete(id)
    }
  }

  async _scheduleDeliveriesChanged() {
    if (this._scheduleDeliveryBusy) { this._scheduleDeliveryAgain = true; return }
    this._scheduleDeliveryBusy = true
    try {
      do {
        this._scheduleDeliveryAgain = false
        if (this._scheduleBaselinePromise) {
          try { await this._scheduleBaselinePromise } catch { /* baseline best effort */ }
        } else if (!this._scheduleDeliveryBaselineReady) {
          await this._seedScheduleDeliveries()
        }
        if (typeof this.bridge.schedules !== 'function') return
        let res
        try { res = await this.bridge.schedules({ limit: 200 }) } catch { break }
        this._recordScheduleDeliveries(Array.isArray(res?.items) ? res.items : [], false)
      } while (this._scheduleDeliveryAgain)
    } finally {
      this._scheduleDeliveryBusy = false
    }
  }

  async runSchedule(id) {
    if (typeof this.bridge.runSchedule !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '当前宿主不支持定时任务')
    return this.bridge.runSchedule(String(id))
  }

  async setScheduleActive(id, active) {
    if (typeof this.bridge.setScheduleActive !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '当前宿主不支持定时任务')
    return this.bridge.setScheduleActive(String(id), active)
  }

  async deleteSchedule(id) {
    if (typeof this.bridge.deleteSchedule !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '当前宿主不支持定时任务')
    return this.bridge.deleteSchedule(String(id))
  }

  async createSchedule(input) {
    if (typeof this.bridge.createSchedule !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '当前宿主不支持新建定时任务')
    return this.bridge.createSchedule(input)
  }

  async updateSchedule(id, patch, expectedUpdatedAt) {
    if (typeof this.bridge.updateSchedule !== 'function') throw new GatewayError(409, 'SCHEDULE_UNSUPPORTED', '当前宿主不支持编辑定时任务')
    return this.bridge.updateSchedule(String(id), patch, expectedUpdatedAt)
  }

  async pluginBundles() {
    if (typeof this.bridge.pluginBundles !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '当前宿主不支持插件管理')
    return this.bridge.pluginBundles()
  }

  async setPluginEnabled(name, enabled) {
    if (typeof this.bridge.setPluginEnabled !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '当前宿主不支持插件开关')
    return this.bridge.setPluginEnabled(name, enabled)
  }

  async inspectPlugin(spec) {
    if (typeof this.bridge.inspectPlugin !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '当前宿主不支持插件安装检查')
    return this.bridge.inspectPlugin(spec)
  }

  async installPlugin(spec) {
    if (typeof this.bridge.installPlugin !== 'function') throw new GatewayError(409, 'PLUGINS_UNSUPPORTED', '当前宿主不支持插件安装')
    return this.bridge.installPlugin(spec)
  }

  // ------------------------------------------------------------------ sessions

  async requireSession(sessionId) {
    const id = String(sessionId ?? '')
    if (!id) throw badRequest('缺少会话 ID')
    let session = null
    try { session = await this.bridge.getSession(id) } catch (error) {
      if (error instanceof GatewayError) throw error
      throw new GatewayError(502, 'UPSTREAM_ERROR', error?.message ?? '读取会话失败')
    }
    if (!session) throw notFound('SESSION_NOT_FOUND', `会话不存在: ${id}`)
    return normalizeSession(session)
  }

  cacheSession(session) {
    if (!session?.sessionId) return
    this._sessionMeta.set(session.sessionId, session)
    if (this._sessionMeta.size > 200) {
      const first = this._sessionMeta.keys().next().value
      this._sessionMeta.delete(first)
    }
  }

  /**
   * Compose the phone-facing session view for one device (or the host view when device is null).
   * Policy matrix (v3 §4.8.3): followHost off (or readOnly) -> forced ask; otherwise mirror host
   * auto/ask, with a gateway-level auto-allow (allow_session) surfaced as policySource 'mobile'.
   */
  publicSession(session, device) {
    const base = normalizeSession(session)
    const hostPolicy = base.hostApprovalPolicy === 'auto' ? 'auto' : 'ask'
    let approvalPolicy = hostPolicy
    let policySource = 'host'
    if (device) {
      const stored = { ...PERMISSION_DEFAULTS, ...device.permissions }
      const eff = effectivePermissions(stored)
      if (stored.followHost === false || eff.readOnly) {
        approvalPolicy = 'ask'
        policySource = 'forced-ask'
      } else if (this.broker.hasAutoAllow(base.sessionId) && hostPolicy !== 'auto') {
        approvalPolicy = 'auto'
        policySource = 'mobile'
      }
    } else if (this.broker.hasAutoAllow(base.sessionId) && hostPolicy !== 'auto') {
      approvalPolicy = 'auto'
      policySource = 'mobile'
    }
    const pendingSet = this.broker.pendingBySession.get(base.sessionId)
    const out = {
      ...base,
      hostApprovalPolicy: hostPolicy,
      approvalPolicy,
      policySource,
      pendingApprovalCount: pendingSet ? pendingSet.size : 0,
      pendingQuestionCount: this.questions.pendingBySession.get(base.sessionId)?.size ?? 0,
      workspaceId: base.workspaceId,
    }
    if (device) out.canToggleAuto = this.canToggleAutoFor(device)
    return out
  }

  broadcastSession(session) {
    const normalized = normalizeSession(session)
    this.hub.publish('session', { session: this.publicSession(normalized, null) }, { sessionId: normalized.sessionId, scope: 'all' })
  }

  scheduleSessionsBroadcast() {
    if (this.stopped) return
    if (this._sessionsTimer) return
    this._sessionsTimer = setTimeout(() => {
      this._sessionsTimer = null
      void this._broadcastSessions()
    }, 80)
    this._sessionsTimer.unref?.()
  }

  async _broadcastSessions() {
    if (this.hub.clients.size === 0) return
    let sessions
    try { sessions = await this.bridge.listSessions() } catch { return }
    if (this.hub.clients.size === 0) return
    const list = (sessions ?? [])
      .filter(s => !s.archived)
      .sort((a, b) => (Number(Boolean(b.pinned)) - Number(Boolean(a.pinned))) || ((b.updatedAt ?? 0) - (a.updatedAt ?? 0)))
      .map(s => this.publicSession(s, null))
    this.hub.publish('sessions', { sessions: list, host: this.hostInfo() }, { scope: 'all' })
  }

  /**
   * Workspace membership/order changes (attach, detach, reorder, create, delete) keep
   * the phone's left drawer identical to dsh without waiting for a manual refresh.
   */
  scheduleWorkspacesBroadcast() {
    if (this.stopped) return
    if (this._workspacesTimer) return
    this._workspacesTimer = setTimeout(() => {
      this._workspacesTimer = null
      void this._broadcastWorkspaces()
    }, 80)
    this._workspacesTimer.unref?.()
  }

  async _broadcastWorkspaces() {
    if (this.hub.clients.size === 0) return
    const { workspaces } = await this.listWorkspaces().catch(() => ({ workspaces: [] }))
    if (this.hub.clients.size === 0) return
    this.hub.publish('workspaces', { workspaces }, { scope: 'all' })
  }

  async _refreshSession(sessionId) {
    const session = await this.bridge.getSession(sessionId).catch(() => null)
    if (!session) return null
    const normalized = normalizeSession(session)
    this.cacheSession(normalized)
    this.broadcastSession(normalized)
    this.scheduleSessionsBroadcast()
    return normalized
  }

  async listSessionsFor(device, { q = '', includeArchived = false } = {}) {
    const query = String(q ?? '').trim()
    let rows = []
    let snippets = new Map()
    if (query) {
      let result = { items: [] }
      try { result = (await this.bridge.searchSessions(query)) ?? { items: [] } } catch (error) {
        this.logger.warn(`search failed: ${error?.message ?? error}`)
      }
      for (const item of result.items ?? []) {
        if (item?.snippet) snippets.set(item.sessionId, item.snippet)
        const s = await this.bridge.getSession(item.sessionId).catch(() => null)
        if (s) rows.push(s)
      }
      if (rows.length === 0) rows = []
    } else {
      rows = (await this.bridge.listSessions()) ?? []
      if (!includeArchived) rows = rows.filter(s => !s.archived)
    }
    rows = rows.filter(s => includeArchived || !s.archived || Boolean(query))
    const sessions = rows
      .map((s) => {
        const pub = this.publicSession(s, device)
        if (query && snippets.has(pub.sessionId)) pub.snippet = snippets.get(pub.sessionId)
        return pub
      })
      .sort((a, b) => (Number(Boolean(b.pinned)) - Number(Boolean(a.pinned))) || ((b.updatedAt ?? 0) - (a.updatedAt ?? 0)))
    return { sessions, query, count: sessions.length, host: this.hostInfo() }
  }

  async createSession(device, body = {}) {
    const text = String(body.text ?? '')
    let workspaceId = typeof body.workspaceId === 'string' && body.workspaceId ? body.workspaceId : undefined
    const cwd = typeof body.cwd === 'string' && body.cwd ? body.cwd : undefined
    if (!workspaceId && !cwd) {
      const workspaces = await this.bridge.workspaces().catch(() => [])
      const sorted = [...(workspaces ?? [])].sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
      workspaceId = sorted[0]?.workspaceId
      if (!workspaceId) throw conflict('NO_WORKSPACE', '宿主没有可用工作区')
    }
    const created = await this.bridge.createSession({ workspaceId, cwd, title: typeof body.title === 'string' ? body.title : undefined })
    const sessionId = created?.sessionId ?? created?.session?.sessionId
    if (!sessionId) throw new GatewayError(502, 'UPSTREAM_ERROR', '宿主未返回新会话 ID')
    let chosenModel
    if (body.model && (body.model.provider || body.model.model)) {
      const provider = String(body.model.provider ?? '')
      const model = String(body.model.model ?? '')
      if (!provider || !model) throw badRequest('模型选择需要同时提供 provider 和 model')
      const res = await this.bridge.selectModel(sessionId, { provider, model, reasoningEffort: body.model.reasoningEffort })
      chosenModel = res?.selected ?? { provider, model, ...(body.model.reasoningEffort ? { reasoningEffort: body.model.reasoningEffort } : {}) }
    }
    let accepted = false
    if (text.trim()) {
      try {
        await this.bridge.input(sessionId, { text, mode: 'queue', requestId: body.requestId })
        accepted = true
      } catch (error) {
        this.logger.warn(`createSession input failed: ${error?.message ?? error}`)
        throw error
      }
    }
    try { this.bridge.ensureFollow?.(sessionId) } catch { /* optional */ }
    await this.store.appendActivity({ action: 'session-create', source: 'phone', sessionId, deviceId: device?.deviceId })
    const session = (await this.bridge.getSession(sessionId).catch(() => null)) ?? created?.session ?? { sessionId, title: '新会话', updatedAt: Date.now(), running: false, blank: true }
    // The host summary cache may still predate the selectModel call; keep the chosen model explicit.
    if (chosenModel) session.model = chosenModel
    this.cacheSession(session)
    this.broadcastSession(session)
    this.scheduleSessionsBroadcast()
    return { session: this.publicSession(session, device), created: true, accepted }
  }

  async setSessionMode(device, sessionId, policy) {
    if (policy !== 'ask' && policy !== 'auto') throw badRequest('policy 只能是 ask 或 auto')
    if (!this.canToggleAutoFor(device)) {
      throw forbidden('MODE_TOGGLE_FORBIDDEN', '桌面端未允许这台手机切换免确认模式')
    }
    await this.requireSession(sessionId)
    if (!this.bridge.canSetMode?.()) throw conflict('MODE_UNSUPPORTED', '当前宿主不支持切换免确认模式')
    let updated
    try {
      updated = await this.bridge.setMode(sessionId, policy)
    } catch (error) {
      if (error instanceof GatewayError) throw error
      if (/unsupported|只读|passive|not live|未激活/i.test(String(error?.message ?? ''))) {
        throw conflict('MODE_UNSUPPORTED', '宿主拒绝了模式切换（会话未激活或策略不可用）')
      }
      throw conflict('MODE_UNSUPPORTED', String(error?.message ?? '宿主拒绝切换免确认模式'))
    }
    if (policy === 'auto') {
      await this.broker.autoApproveSession(sessionId, { deviceId: device.deviceId, source: 'mode-toggle' })
    } else {
      this.broker.clearAutoAllow(sessionId)
      await this.store.appendActivity({ action: 'mode', decision: 'ask', source: 'phone', sessionId, deviceId: device.deviceId })
    }
    const session = (await this.bridge.getSession(sessionId).catch(() => null)) ?? updated
    const normalized = normalizeSession(session)
    this.cacheSession(normalized)
    this.broadcastSession(normalized)
    this.scheduleSessionsBroadcast()
    const pub = this.publicSession(normalized, device)
    return { session: pub, policy: pub.approvalPolicy, policySource: pub.policySource, ok: true }
  }

  // ------------------------------------------------------------------ permission presets (dsh /permission)

  permissionCatalogFor() {
    let cat = null
    try { cat = this.bridge.permissionCatalog?.() ?? null } catch { cat = null }
    if (!cat || !Array.isArray(cat.options)) return { options: [], defaultOptions: [], defaultPreset: '' }
    const options = cat.options
      .filter(o => o && typeof o.value === 'string' && o.value)
      .map(o => ({
        value: o.value,
        name: typeof o.name === 'string' && o.name ? o.name : o.value,
        ...(typeof o.description === 'string' && o.description ? { description: o.description } : {}),
      }))
    return {
      options,
      defaultOptions: Array.isArray(cat.defaultOptions) ? cat.defaultOptions : [],
      defaultPreset: typeof cat.defaultPreset === 'string' ? cat.defaultPreset : '',
    }
  }

  async setSessionPermissionPreset(device, sessionId, preset) {
    if (typeof preset !== 'string' || !preset) throw badRequest('缺少 preset')
    if (!this.canToggleAutoFor(device)) {
      throw forbidden('PERMISSION_PRESET_FORBIDDEN', '桌面端未允许这台手机切换权限预设')
    }
    await this.requireSession(sessionId)
    if (typeof this.bridge.setPermissionPreset !== 'function') {
      throw conflict('PERMISSION_UNSUPPORTED', '当前宿主不支持切换权限预设')
    }
    const cat = this.permissionCatalogFor()
    if (!cat.options.some(o => o.value === preset)) {
      throw new GatewayError(400, 'PERMISSION_PRESET_UNKNOWN', `宿主没有名为「${preset}」的权限预设`)
    }
    let currentValue = preset
    try {
      currentValue = await this.bridge.setPermissionPreset(sessionId, preset)
    } catch (error) {
      if (error instanceof GatewayError) throw error
      if (/unsupported|只读|passive|not live|未激活/i.test(String(error?.message ?? ''))) {
        throw conflict('PERMISSION_UNSUPPORTED', '宿主拒绝了权限切换（会话未激活或权限预设不可用）')
      }
      throw conflict('PERMISSION_UNSUPPORTED', String(error?.message ?? '宿主拒绝切换权限预设'))
    }
    // A previous "allow for this session" must not silently override a more restrictive
    // preset: the preset itself is the authority on the phone-facing approval policy.
    this.broker.clearAutoAllow(sessionId)
    await this.store.appendActivity({
      action: 'permission-preset', preset: String(currentValue ?? preset),
      source: 'phone', sessionId, deviceId: device.deviceId,
    })
    const session = (await this.bridge.getSession(sessionId).catch(() => null)) ?? null
    if (!session) throw conflict('PERMISSION_UNSUPPORTED', '会话不存在')
    const normalized = normalizeSession(session)
    this.cacheSession(normalized)
    this.broadcastSession(normalized)
    this.scheduleSessionsBroadcast()
    const pub = this.publicSession(normalized, device)
    return {
      ok: true,
      preset: pub.permissionPreset ?? currentValue,
      currentValue: pub.permissionPreset ?? currentValue,
      session: pub,
    }
  }

  // ------------------------------------------------------------------ default settings for future sessions

  /**
   * Write the host default permission preset for future sessions. This is host-wide and
   * only affects sessions created afterwards; existing sessions keep their own preset.
   * Gated by the same desktop grant that allows switching presets from the phone, and
   * restricted to `defaultOptions` (experimental auto review is never a default).
   */
  async setDefaultPermissionPreset(device, preset) {
    if (typeof preset !== 'string' || !preset.trim()) throw badRequest('缺少 preset')
    if (!this.canToggleAutoFor(device)) {
      throw forbidden('PERMISSION_PRESET_FORBIDDEN', '桌面端未允许这台手机修改默认权限')
    }
    if (typeof this.bridge.setDefaultPermissionPreset !== 'function') {
      throw conflict('SETTINGS_UNSUPPORTED', '当前宿主不支持修改默认权限')
    }
    const cat = this.permissionCatalogFor()
    if (!cat.defaultOptions.some(o => o && o.value === preset)) {
      throw new GatewayError(400, 'SETTINGS_INVALID', '该权限预设不能设为新会话默认')
    }
    let saved
    try {
      saved = await this.bridge.setDefaultPermissionPreset(preset)
    } catch (error) {
      if (error instanceof GatewayError) throw error
      throw conflict('SETTINGS_REJECTED', String(error?.message ?? '宿主拒绝了默认权限设置'))
    }
    await this.store.appendActivity({
      action: 'default-permission', preset,
      source: 'phone', deviceId: device.deviceId,
    })
    return { ok: true, defaultPreset: saved?.defaultPreset ?? preset }
  }

  /**
   * Write the host default model for future sessions. Validation of the model route and
   * any reasoning effort happens in the bridge against the live host catalog.
   */
  async setDefaultModel(device, body = {}) {
    const provider = String(body?.provider ?? '').trim()
    const model = String(body?.model ?? '').trim()
    if (!provider || !model) throw badRequest('缺少 provider/model')
    if (typeof this.bridge.setDefaultModel !== 'function') {
      throw conflict('SETTINGS_UNSUPPORTED', '当前宿主不支持修改默认模型')
    }
    let saved
    try {
      saved = await this.bridge.setDefaultModel({
        provider, model,
        ...(body?.reasoningEffort !== undefined && body?.reasoningEffort !== null && String(body.reasoningEffort).trim()
          ? { reasoningEffort: String(body.reasoningEffort).trim() } : {}),
      })
    } catch (error) {
      if (error instanceof GatewayError) throw error
      throw conflict('SETTINGS_REJECTED', String(error?.message ?? '宿主拒绝了默认模型设置'))
    }
    const selected = saved?.model ?? saved ?? { provider, model }
    await this.store.appendActivity({
      action: 'default-model', provider: selected.provider ?? provider, model: selected.model ?? model,
      source: 'phone', deviceId: device.deviceId,
    })
    return { ok: true, model: selected }
  }

  async decideApproval(device, sessionId, aid, decision) {
    if (!['allow', 'deny', 'allow_session'].includes(decision)) {
      throw badRequest('decision 只能是 allow / deny / allow_session')
    }
    await this.requireSession(sessionId)
    const pending = this.broker.pending.get(aid)
    const decided = this.broker.decisions.get(aid)
    if ((pending && pending.sessionId !== sessionId) || (decided && decided.sessionId !== sessionId)) {
      throw notFound('APPROVAL_NOT_FOUND', '该确认请求不属于当前会话')
    }
    const result = await this.broker.decide(aid, decision, { deviceId: device.deviceId, source: 'phone' })
    const session = await this._refreshSession(sessionId)
    return {
      aid,
      sessionId,
      decision: result.decision,
      outcome: result.outcome,
      by: result.by ?? device.deviceId,
      alreadyDecided: Boolean(result.alreadyDecided),
      session: session ? this.publicSession(session, device) : null,
    }
  }

  // ------------------------------------------------------------------ history / results

  async rawEventsFor(sessionId) {
    await this.requireSession(sessionId)
    let fetched = null
    if (typeof this.bridge.history === 'function') {
      try {
        const hist = await this.bridge.history(sessionId, { maxMessages: 5000 })
        if (hist?.events?.length) fetched = hist.events
      } catch (error) {
        this.logger.warn(`history(${sessionId}) failed: ${error?.message ?? error}`)
      }
    }
    if (fetched) {
      // Host-injected context (system reminders, time/runtime context, job/subagent notices…)
      // is stored as `user/message` events too; keep it out of everything the phone sees.
      const visible = fetched.filter(e => !isSystemInjectedUserMessage(e))
      this.cache.putMany(sessionId, visible.map((e, i) => ({ seq: i + 1, ...e })))
    }
    return this.cache.list(sessionId).filter(e => !isSystemInjectedUserMessage(e))
  }

  async eventsPage(sessionId, { beforeSeq, limit = 120 } = {}) {
    const all = await this.rawEventsFor(sessionId)
    const cut = Number.isFinite(beforeSeq) ? all.filter(e => e.seq < beforeSeq) : all
    const slice = cut.slice(-Math.max(1, limit))
    const lastSeq = all.length ? all[all.length - 1].seq : 0
    return {
      sessionId,
      events: slice.map(e => this._wireEvent(e)),
      hasMore: cut.length > slice.length,
      nextBeforeSeq: slice.length ? slice[0].seq : null,
      cursor: lastSeq,
      total: all.length,
    }
  }

  /**
   * Conversation-aware history page.
   *
   * Raw `limit` paging is wrong for transcripts dominated by tool events: 200 events can be
   * a tail of one long turn with no user question, and another 200-event page may only add
   * hidden process details. When `turns` is requested we ask the host (DSH `turnWindow`) for
   * complete turns, always starting at a `turn/start`, so each page (and each load-more tap)
   * yields real user/assistant rounds. Hosts without turn windows fall back to grouping the
   * cached visible events on the same user-message boundaries.
   */
  async eventsPageByTurns(sessionId, { beforeSeq, turns = 8 } = {}) {
    await this.requireSession(sessionId)
    const n = Math.max(1, Math.min(Math.trunc(Number(turns)) || 8, 20))
    const before = Number.isFinite(Number(beforeSeq)) ? Math.max(0, Math.trunc(Number(beforeSeq))) : undefined
    let page = null
    if (typeof this.bridge.history === 'function') {
      try {
        const hist = await this.bridge.history(sessionId, {
          // Large message budget: turnWindow (not a mid-turn message cut) decides the page edge.
          maxMessages: 5000,
          ...(before !== undefined ? { beforeSeq: before } : {}),
          turnWindow: { minMessages: 1, minTurns: n },
        })
        if (hist && !hist.failed) {
          const raw = (Array.isArray(hist.events) ? hist.events : [])
            .filter(e => e && Number.isFinite(Number(e.seq)) && typeof e.type === 'string' && !isSystemInjectedUserMessage(e))
            .map(e => ({ ...e, seq: Number(e.seq) }))
            .sort((a, b) => a.seq - b.seq)
          // The host may return many thousands of events when a session has fewer than
          // `turns` turns or when one turn contains hundreds of tool calls. Keep whole
          // turns only: take a suffix that starts at a turn/start and fits the soft event
          // budget (always at least the latest complete turn). Loading older walks those
          // boundaries backwards, so every page still has a user question and final answer.
          const startIdx = this._turnPageStartIndex(raw, 1500)
          const visible = raw.slice(startIdx)
          const hostMore = Boolean(hist.hasMore)
          const prefixHasUser = startIdx > 0 && raw.slice(0, startIdx).some(e => e.type === 'user/message')
          const hasMore = startIdx > 0 ? (hostMore || prefixHasUser) : hostMore
          const rawNext = Number(hist.nextBeforeSeq)
          const next = startIdx > 0
            ? (visible[0]?.seq ?? raw[startIdx]?.seq ?? null)
            : (hostMore ? (Number.isFinite(rawNext) ? rawNext : (raw[0]?.seq ?? null)) : null)
          page = {
            sessionId,
            events: visible.map(e => this._wireEvent(e)),
            hasMore,
            nextBeforeSeq: hasMore ? next : null,
            cursor: Number.isFinite(Number(hist.cursor)) ? Number(hist.cursor) : (visible.length ? visible[visible.length - 1].seq : 0),
          }
        }
      } catch (error) {
        this.logger.warn(`turn history(${sessionId}) failed: ${error?.message ?? error}`)
      }
    }
    if (!page) {
      const all = await this.rawEventsFor(sessionId)
      page = this._eventsPageByTurnsFromEvents(sessionId, all, { beforeSeq: before, turns: n })
    }
    return page
  }

  /** Start index of the latest suffix of whole turns that fits the page event budget. */
  _turnPageStartIndex(raw, budget = 1500) {
    if (!Array.isArray(raw) || raw.length === 0) return 0
    const boundaries = []
    for (let i = 0; i < raw.length; i++) {
      if (raw[i]?.type === 'turn/start') boundaries.push(i)
    }
    if (boundaries.length === 0) return 0
    if (boundaries[0] !== 0) boundaries.unshift(0) // oldest page also carries the small prelude
    let start = boundaries[boundaries.length - 1]
    for (let k = boundaries.length - 2; k >= 0; k--) {
      if (raw.length - boundaries[k] <= budget) start = boundaries[k]
      else break
    }
    return start
  }

  _eventsPageByTurnsFromEvents(sessionId, all, { beforeSeq, turns }) {
    const visible = (all ?? [])
      .filter(e => e && Number.isFinite(Number(e.seq)) && typeof e.type === 'string' && !isSystemInjectedUserMessage(e))
      .map(e => ({ ...e, seq: Number(e.seq) }))
      .sort((a, b) => a.seq - b.seq)
    const cut = beforeSeq !== undefined ? visible.filter(e => e.seq < beforeSeq) : visible
    if (cut.length === 0) {
      return { sessionId, events: [], hasMore: false, nextBeforeSeq: null, cursor: visible.length ? visible[visible.length - 1].seq : 0 }
    }
    const userIdx = []
    for (let i = 0; i < cut.length; i++) {
      if (cut[i].type === 'user/message' && !isSystemInjectedUserMessage(cut[i])) userIdx.push(i)
    }
    if (userIdx.length === 0) {
      // No user-question boundary to align to: only an initial page may expose the raw tail.
      const events = beforeSeq === undefined ? cut : []
      return {
        sessionId,
        events: events.map(e => this._wireEvent(e)),
        hasMore: false,
        nextBeforeSeq: null,
        cursor: visible[visible.length - 1].seq,
      }
    }
    const pos = Math.max(0, userIdx.length - turns)
    const start = pos === 0 ? 0 : userIdx[pos]
    const selected = cut.slice(start)
    return {
      sessionId,
      events: selected.map(e => this._wireEvent(e)),
      hasMore: pos > 0,
      nextBeforeSeq: pos > 0 ? selected[0].seq : null,
      cursor: visible[visible.length - 1].seq,
    }
  }

  resultsList(events) {
    return resultsForSession(events).map(publicResultSummary)
  }

  rawResult(events, rid) {
    return rawResultText(events, rid)
  }

  resultPage(events, rid, options = {}) {
    return resultContent(events, rid, options)
  }

  artifactsList(events, _session) {
    return artifactsFromEvents(events)
  }

  // ------------------------------------------------------------------ workspace changes (per-turn deliverables)

  /**
   * Relay dsh's per-turn changed-file summaries. `workspace/changes` events only carry a turn;
   * the host-side summary lives in `ctx.workspaceChanges` and is addressed by the event's seq.
   * Keep the latest announcement per turn, like dsh's deliverables fold does.
   */
  async changesFor(sessionId) {
    const events = await this.rawEventsFor(sessionId)
    const latestByTurn = new Map()
    for (const ev of events) {
      if (ev?.type !== 'workspace/changes') continue
      let summary = null
      if (typeof this.bridge.workspaceChangeSummary === 'function') {
        try { summary = await this.bridge.workspaceChangeSummary(sessionId, ev.seq) } catch { summary = null }
      }
      if (!summary || !Array.isArray(summary.files)) continue
      const turn = Number(summary.turn ?? ev.data?.turn)
      const files = summary.files
        .filter(f => f && typeof f.path === 'string' && f.path)
        .map(f => ({
          path: f.path,
          display: typeof f.display === 'string' && f.display ? f.display : f.path,
          added: Number(f.added) || 0,
          deleted: Number(f.deleted) || 0,
          ...(f.binary === true ? { binary: true } : {}),
          ...(f.oversized === true ? { oversized: true } : {}),
        }))
      const added = Number.isFinite(Number(summary.added)) ? Number(summary.added) : files.reduce((sum, f) => sum + f.added, 0)
      const deleted = Number.isFinite(Number(summary.deleted)) ? Number(summary.deleted) : files.reduce((sum, f) => sum + f.deleted, 0)
      const total = Number.isFinite(Number(summary.total)) ? Number(summary.total) : files.length
      const item = {
        seq: ev.seq,
        turn: Number.isFinite(turn) ? turn : undefined,
        cwd: typeof summary.cwd === 'string' ? summary.cwd : undefined,
        files,
        total,
        added,
        deleted,
        ...(summary.snapshot && typeof summary.snapshot === 'object' ? { snapshot: summary.snapshot } : {}),
      }
      latestByTurn.set(Number.isFinite(turn) ? `t:${turn}` : `s:${ev.seq}`, item)
    }
    const changes = [...latestByTurn.values()].sort((a, b) => a.seq - b.seq)
    return { changes }
  }

  async changeDiffFor(sessionId, seq, index) {
    const s = Number(seq)
    const i = Number(index)
    if (!Number.isFinite(s) || !Number.isFinite(i) || i < 0) throw badRequest('无效的改动对比参数')
    if (typeof this.bridge.workspaceChangeDiff !== 'function') {
      throw notFound('CHANGES_NOT_FOUND', '该宿主不支持本轮改动对比')
    }
    let diff = null
    try { diff = await this.bridge.workspaceChangeDiff(sessionId, s, i) } catch (error) {
      if (error instanceof GatewayError) throw error
      throw new GatewayError(502, 'UPSTREAM_ERROR', error?.message ?? '读取本轮改动对比失败')
    }
    if (!diff) throw notFound('CHANGES_NOT_FOUND', '本轮改动对比不存在或已过期')
    return diff
  }

  async commandsFor(sessionId = null) {
    let id = sessionId
    if (!id) {
      const sessions = (await this.bridge.listSessions().catch(() => [])) ?? []
      const first = [...sessions].filter(s => !s.archived).sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))[0]
      id = first?.sessionId ?? null
    }
    if (!id) return { commands: [], skills: [], sessionId: null }
    const [commands, skills] = await Promise.all([
      this.bridge.commands(id).catch(() => []),
      this.bridge.skills(id).catch(() => []),
    ])
    return { commands: commands ?? [], skills: skills ?? [], sessionId: id }
  }

  // ------------------------------------------------------------------ WS snapshot

  async snapshotFor(client) {
    const device = client?.device ?? null
    let sessions = []
    try { sessions = (await this.bridge.listSessions()) ?? [] } catch { sessions = [] }
    const workspaces = await this.bridge.workspaces().catch(() => [])
    const pending = client ? this.broker.listPending() : []
    const host = this.hostInfo()
    return {
      apiVersion: API_VERSION,
      serverTime: Date.now(),
      host,
      gateway: { id: HOST_ID, version: GATEWAY_VERSION },
      me: device ? this.meFor(device) : null,
      sessions: sessions
        .filter(s => !s.archived)
        .sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
        .map(s => this.publicSession(s, device)),
      workspaces: (workspaces ?? []).map(w => this.workspaceView(w)),
      pendingApprovals: pending,
      pendingQuestions: client ? this.questions.listPending() : [],
      features: this.features(),
    }
  }

  // ------------------------------------------------------------------ bridge wiring

  _wireBridge() {
    const bridge = this.bridge
    if (typeof bridge.setCallbacks === 'function') {
      bridge.setCallbacks({
        onEvent: (sessionId, event) => this._handleBridgeEvent(sessionId, event),
        onChunk: (sessionId, frame) => this._handleBridgeChunk(sessionId, frame),
        onSessionChange: (session) => this._handleBridgeSessionChange(session),
        onSessionsChanged: () => this.scheduleSessionsBroadcast(),
        onSchedulesChanged: () => { void this._scheduleDeliveriesChanged() },
        onWorkspacesChanged: () => {
          this.scheduleSessionsBroadcast()
          this.scheduleWorkspacesBroadcast()
        },
        onQuestion: async (sessionId, questions) => {
          const result = await this.questions.ask(sessionId, questions)
          return result.kind === 'answer' ? result.answer : null
        },
      })
    }
    bridge.recentToolCommand = (sessionId, callId) => this._recentToolCommand(sessionId, callId)
    if (typeof bridge.attachBroker === 'function') bridge.attachBroker(this.broker)
  }

  _handleBridgeSessionChange(session) {
    if (!session?.sessionId) return
    try {
      const normalized = normalizeSession(session)
      this.cacheSession(normalized)
      this.broadcastSession(normalized)
      this.scheduleSessionsBroadcast()
    } catch (error) {
      this.logger.warn(`session change broadcast: ${error?.message ?? error}`)
    }
  }

  _handleBridgeChunk(sessionId, frame) {
    if (!frame || typeof frame !== 'object') return
    try {
      this.hub.publish('chunk', { frame }, { sessionId: String(sessionId) })
    } catch (error) {
      this.logger.warn(`chunk broadcast: ${error?.message ?? error}`)
    }
  }

  _handleBridgeEvent(sessionId, rawEvent) {
    if (!rawEvent || typeof rawEvent !== 'object') return
    const sid = String(sessionId ?? '')
    try {
      const event = typeof rawEvent.seq === 'number' ? rawEvent : { ...rawEvent, seq: Number(rawEvent.seq ?? 0) }
      if (isSystemInjectedUserMessage(event)) return
      this.cache.put(sid, event)
      if (event.type === 'tool/call') this._rememberCall(sid, event)
      this.hub.publish('event', { event: this._wireEvent(event) }, { sessionId: sid })
      if (event.type === 'turn/end') {
        try { this.broker.cancelSession(sid) } catch { /* ignore */ }
      }
      if (
        event.type === 'permission/preset' || event.type === 'approval/policy' || event.type === 'sandbox/mode'
        || event.type === 'session/title' || event.type === 'session/renamed'
        || event.type === 'turn/start' || event.type === 'turn/end' || event.type === 'turn/error'
      ) {
        void this._refreshSession(sid)
      }
    } catch (error) {
      this.logger.warn(`event fan-out: ${error?.message ?? error}`)
    }
  }

  /** Sanitize one raw event for the wire: bounded text + derived convenience fields. */
  _wireEvent(rawEvent) {
    const ev = sanitizeEvent(rawEvent)
    const data = ev.data ?? {}
    if (ev.type === 'tool/call') {
      const command = commandOfToolCall(data.name, parseToolArguments(data.arguments))
      if (command) ev.data = { ...data, command }
    }
    if (ev.type === 'tool/result') {
      const message = data.message
      let changed = false
      let next = data
      if (message && Array.isArray(message.content)) {
        const content = message.content.map((block) => {
          if (block && typeof block.text === 'string' && block.text.length > WS_TOOL_RESULT_TRUNCATE) {
            changed = true
            return { ...block, text: `${block.text.slice(0, WS_TOOL_RESULT_TRUNCATE)}\n…[已截断，完整内容见结果查看器]`, truncated: true }
          }
          return block
        })
        if (changed) next = { ...data, message: { ...message, content }, wsTruncated: true }
      }
      ev.data = { ...next, resultId: `r_${ev.seq}` }
    }
    if (ev.type === 'assistant/message' && data && typeof data === 'object') {
      // `stream` is already stripped by sanitizeEvent; keep payload compact.
    }
    return ev
  }

  _rememberCall(sessionId, event) {
    const data = event?.data ?? {}
    const callId = data.callId ?? data.id
    if (!callId) return
    const name = data.name ?? 'tool'
    const command = commandOfToolCall(name, parseToolArguments(data.arguments))
    const key = `${sessionId}\u0000${callId}`
    this._recentCalls.set(key, { name, command, at: Date.now() })
    while (this._recentCalls.size > 1000) {
      const first = this._recentCalls.keys().next().value
      this._recentCalls.delete(first)
    }
  }

  _recentToolCommand(sessionId, callId) {
    if (!sessionId || !callId) return undefined
    const hit = this._recentCalls.get(`${sessionId}\u0000${callId}`)
    if (hit?.command) return hit.command
    const events = this.cache.list(sessionId)
    for (let i = events.length - 1; i >= 0; i--) {
      const ev = events[i]
      if (ev.type !== 'tool/call') continue
      const d = ev.data ?? {}
      if ((d.callId ?? d.id) !== callId) continue
      return commandOfToolCall(d.name, parseToolArguments(d.arguments))
    }
    return undefined
  }

  // ------------------------------------------------------------------ host hook (real dsh)

  /**
   * Install the approval waterfall hook ahead of the desktop client answerer.
   * Returns a disposer.
   */
  installHostHook(ctx) {
    if (!ctx || typeof ctx.on !== 'function') return () => {}
    const handler = async (request, next) => {
      if (!this.config.approvalsEnabled) return next()
      return this.broker.handleHostRequest(request, next)
    }
    let dispose
    try {
      dispose = ctx.on('approval/request', handler, { prepend: true })
    } catch (error) {
      this.logger.warn(`installHostHook failed: ${error?.message ?? error}`)
      return () => {}
    }
    let disposeQuestions
    try {
      disposeQuestions = ctx.on('user-questions/request', async (request, next) => {
        return this.questions.handleHostRequest(request, next)
      }, { prepend: true })
    } catch (error) {
      this.logger.debug?.(`user-questions hook unavailable: ${error?.message ?? error}`)
    }
    return () => {
      try { if (typeof dispose === 'function') dispose() } catch { /* ignore */ }
      try { if (typeof disposeQuestions === 'function') disposeQuestions() } catch { /* ignore */ }
    }
  }
}

export function createGateway(options) {
  return new MobileGateway(options)
}

export { sendText }
