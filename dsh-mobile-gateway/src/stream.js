import { randomId } from './util.js'
import { getToken, classifyRequestChannel } from './http.js'
import { acceptWebSocket } from './ws.js'
import { API_VERSION, WS_PATH } from './version.js'
import { effectivePermissions } from './store.js'

const BACKPRESSURE_BYTES = 1024 * 1024
const MAX_SUBSCRIPTIONS = 8

/**
 * WebSocket hub for /mobile-api/v1/stream.
 * Frame envelope: { seq, type, ts, sessionId?, ...payload }
 *  - seq: monotonic server frame counter. Buffered in a ring (default 2000) for replay.
 *  - scoped frames (event/chunk/approval/approval_resolved/history) go only to sockets
 *    subscribed to that session; global frames (hello/snapshot/session/resync) go to all.
 */
export class StreamHub {
  constructor({ store, config, logger, snapshotProvider }) {
    this.store = store
    this.config = config
    this.logger = logger
    this.snapshotProvider = snapshotProvider ?? (async () => ({}))
    this.seq = 0
    this.ring = []
    this.ringLimit = config.ringBufferFrames
    this.clients = new Map()
    this.handlers = { subscribe: null, unsubscribe: null }
    this.heartbeatTimer = null
    this.server = null
    this._upgradeListener = null
    this.closed = false
  }

  bindHandlers(handlers) {
    if (handlers.subscribe) this.handlers.subscribe = handlers.subscribe
    if (handlers.unsubscribe) this.handlers.unsubscribe = handlers.unsubscribe
  }

  attach(server) {
    this.server = server
    this._upgradeListener = (req, socket, head) => { void this._onUpgrade(req, socket, head) }
    server.on('upgrade', this._upgradeListener)
    this.heartbeatTimer = setInterval(() => this._heartbeat(), this.config.heartbeatMs)
    this.heartbeatTimer.unref?.()
  }

  detach() {
    if (this.server && this._upgradeListener) this.server.off('upgrade', this._upgradeListener)
    if (this.heartbeatTimer) clearInterval(this.heartbeatTimer)
    this.heartbeatTimer = null
  }

  close() {
    this.closed = true
    this.detach()
    for (const client of [...this.clients.values()]) {
      try { client.ws.close(1001, 'gateway closing') } catch { /* ignore */ }
    }
    this.clients.clear()
  }

  async _onUpgrade(req, socket, head) {
    let url
    try { url = new URL(req.url ?? '/', 'http://127.0.0.1') } catch { socket.destroy(); return }
    if (url.pathname !== WS_PATH) {
      socket.write('HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n')
      socket.destroy()
      return
    }
    let device
    try {
      // WebSocket handshake keeps `?token=`: the browser WebSocket API (mobile web fallback) and
      // URLSessionWebSocketTask handshake cannot reliably carry custom headers.
      device = this.store.authenticate(getToken(req, url, { allowQuery: true }))
    } catch (error) {
      const body = JSON.stringify({ error: { code: error.code ?? 'UNAUTHORIZED', message: error.message ?? 'unauthorized' } })
      socket.write(`HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: ${Buffer.byteLength(body)}\r\nConnection: close\r\n\r\n${body}`)
      socket.destroy()
      return
    }
    const ws = acceptWebSocket(req, socket, head)
    if (!ws) return
    const client = {
      id: randomId('ws_', 4),
      deviceId: device.deviceId,
      device,
      ws,
      subscribed: new Map(),
      connectedAt: Date.now(),
      lastSeenAt: Date.now(),
      needsResync: false,
      // Transport this socket arrived through: lan | tailscale | loopback | unknown
      via: classifyRequestChannel(req),
    }
    this.clients.set(client.id, client)

    ws.onMessage(text => { void this._onMessage(client, text) })
    ws.onPong(() => { client.lastSeenAt = Date.now() })
    ws.onPing(() => { client.lastSeenAt = Date.now() })
    ws.onClose(() => { this._removeClient(client, 'closed') })

    const sinceRaw = url.searchParams.get('since')
    const since = sinceRaw !== null && sinceRaw !== '' ? Number(sinceRaw) : null
    this._sendRaw(client, { type: 'hello', apiVersion: API_VERSION, serverTime: Date.now(), heartbeatMs: this.config.heartbeatMs, host: await this._hostInfo(), seq: this.seq })
    try {
      const snapshot = await this.snapshotProvider(client)
      this.send(client, 'snapshot', snapshot)
    } catch (error) {
      this.logger?.warn?.(`ws snapshot failed: ${error?.message ?? error}`)
    }
    if (Number.isFinite(since)) this._replay(client, since)
  }

  async _hostInfo() {
    try {
      const snap = await this.snapshotProvider(null)
      return snap?.host ?? { name: 'dsh host' }
    } catch {
      return { name: 'dsh host' }
    }
  }

  _removeClient(client, reason) {
    if (!this.clients.has(client.id)) return
    this.clients.delete(client.id)
    for (const [sessionId, sub] of client.subscribed) {
      try { this.handlers.unsubscribe?.(client, { sessionId, reason }) } catch { /* ignore */ }
      sub.cleaned = true
    }
    client.subscribed.clear()
    try { this.onClientRemoved?.(client, reason) } catch { /* ignore */ }
  }

  _sendRaw(client, frame) {
    return client.ws.send(JSON.stringify(frame))
  }

  _sendFrame(client, frame) {
    if (client.ws.bufferedAmount > BACKPRESSURE_BYTES) {
      if (!client.needsResync) {
        client.needsResync = true
        this._sendRaw(client, { type: 'resync', reason: 'backpressure' })
      }
      return false
    }
    client.needsResync = false
    return client.ws.send(JSON.stringify(frame))
  }

  nextFrame(type, payload, sessionId) {
    this.seq += 1
    const frame = { seq: this.seq, type, ts: Date.now(), ...(sessionId ? { sessionId } : {}), data: payload }
    return frame
  }

  _remember(frame) {
    this.ring.push(frame)
    if (this.ring.length > this.ringLimit) this.ring.splice(0, this.ring.length - this.ringLimit)
  }

  /** Broadcast a global or session-scoped frame (buffered for replay). */
  publish(type, payload, { sessionId, scope = sessionId ? 'session' : 'all', onlyClients } = {}) {
    const frame = this.nextFrame(type, payload, sessionId)
    if (type !== 'ping' && type !== 'pong') this._remember(frame)
    const text = JSON.stringify(frame)
    for (const client of this.clients.values()) {
      if (onlyClients && !onlyClients.has(client.id)) continue
      if (scope === 'session' && onlyClients === undefined && !client.subscribed.has(sessionId)) continue
      if (client.ws.bufferedAmount > BACKPRESSURE_BYTES) {
        if (!client.needsResync) {
          client.needsResync = true
          this._sendRaw(client, { type: 'resync', reason: 'backpressure' })
        }
        continue
      }
      client.needsResync = false
      client.ws.send(text)
    }
    return frame
  }

  /** Direct frame to one client (not buffered in the ring, does not broadcast). */
  send(client, type, payload, sessionId) {
    const frame = this.nextFrame(type, payload, sessionId)
    this._sendFrame(client, frame)
    return frame
  }

  _replay(client, since) {
    if (since < 0 || since > this.seq) return
    const oldest = this.ring.length ? this.ring[0].seq : this.seq + 1
    if (since < oldest - 1) {
      this.send(client, 'resync', { reason: 'gap', since, oldest })
      return
    }
    for (const frame of this.ring) {
      if (frame.seq <= since) continue
      // Session-scoped frames are only replayed for subscribed sessions.
      if (frame.sessionId && !client.subscribed.has(frame.sessionId)) continue
      this._sendFrame(client, frame)
    }
  }

  async _onMessage(client, text) {
    client.lastSeenAt = Date.now()
    let msg
    try { msg = JSON.parse(text) } catch {
      this._sendRaw(client, { type: 'error', code: 'BAD_FRAME', message: '帧不是合法 JSON' })
      return
    }
    if (!msg || typeof msg !== 'object') return
    switch (msg.type) {
      case 'ping':
        this._sendRaw(client, { type: 'pong', ts: Date.now(), echo: msg.ts })
        return
      case 'pong':
        return
      case 'resume': {
        const since = Number(msg.sinceSeq)
        if (Number.isFinite(since)) this._replay(client, since)
        return
      }
      case 'subscribe': {
        const sessionId = String(msg.sessionId ?? '')
        if (!sessionId) { this._sendRaw(client, { type: 'error', code: 'BAD_FRAME', message: '缺少 sessionId' }); return }
        if (!client.subscribed.has(sessionId) && client.subscribed.size >= MAX_SUBSCRIPTIONS) {
          this._sendRaw(client, { type: 'error', code: 'TOO_MANY_SUBSCRIPTIONS', message: `最多同时订阅 ${MAX_SUBSCRIPTIONS} 个会话` })
          return
        }
        const since = msg.since !== undefined && msg.since !== null && Number.isFinite(Number(msg.since)) ? Number(msg.since) : undefined
        // Replay buffered frames first when the client resumes from a cursor.
        let replayed = false
        if (since !== undefined) {
          const oldest = this.ring.length ? this.ring[0].seq : this.seq + 1
          if (since < oldest - 1) {
            // Gap: tell the client to resync, then let the gateway handler reload history.
            client.subscribed.set(sessionId, { since, needsHistory: true })
            this.send(client, 'resync', { reason: 'gap', since, oldest }, sessionId)
            try { await this.handlers.subscribe?.(client, { sessionId, since, resync: true }) } catch (error) {
              this.send(client, 'error', { code: error?.code ?? 'INTERNAL_ERROR', message: String(error?.message ?? error) }, sessionId)
            }
            return
          }
          for (const frame of this.ring) {
            if (frame.seq <= since || frame.sessionId !== sessionId) continue
            this._sendFrame(client, frame)
            replayed = true
          }
        }
        client.subscribed.set(sessionId, { since: since ?? null, needsHistory: false })
        try { await this.handlers.subscribe?.(client, { sessionId, since, replayOnly: replayed && since !== undefined, resync: false }) } catch (error) {
          this.send(client, 'error', { code: error?.code ?? 'INTERNAL_ERROR', message: String(error?.message ?? error) }, sessionId)
        }
        return
      }
      case 'unsubscribe': {
        const sessionId = String(msg.sessionId ?? '')
        client.subscribed.delete(sessionId)
        try { this.handlers.unsubscribe?.(client, { sessionId, reason: 'unsubscribe' }) } catch { /* ignore */ }
        return
      }
      default:
        this._sendRaw(client, { type: 'error', code: 'UNKNOWN_FRAME', message: `未知帧类型: ${String(msg.type)}` })
    }
  }

  _heartbeat() {
    const now = Date.now()
    for (const client of [...this.clients.values()]) {
      if (now - client.lastSeenAt > this.config.deadAfterMs) {
        try { client.ws.terminate() } catch { /* ignore */ }
        this._removeClient(client, 'timeout')
        continue
      }
      try { client.ws.ping() } catch { /* ignore */ }
      this._sendRaw(client, { type: 'ping', ts: now })
    }
  }

  /** Close sockets belonging to a device (used on revoke). */
  kickDevice(deviceId) {
    for (const client of [...this.clients.values()]) {
      if (client.deviceId !== deviceId) continue
      try { client.ws.close(4001, 'device revoked') } catch { /* ignore */ }
      this._removeClient(client, 'revoked')
    }
  }

  listClients() {
    return [...this.clients.values()].map(c => ({
      clientId: c.id,
      deviceId: c.deviceId,
      connectedAt: c.connectedAt,
      lastSeenAt: c.lastSeenAt,
      via: c.via ?? 'unknown',
      subscribed: [...c.subscribed.keys()],
      permissions: effectivePermissions(c.device.permissions),
    }))
  }

  /** Connected sockets whose device may approve (checks live device permissions). */
  approverClients() {
    const out = []
    for (const client of this.clients.values()) {
      const perms = effectivePermissions(client.device.permissions ?? {})
      if (perms.allowApprove) out.push(client)
    }
    return out
  }
}
