import http from 'node:http'
import { GatewayError, badRequest } from './errors.js'

/**
 * Best-effort reverse proxy to the official desktop web UI (/ui/*), plus a helper to
 * discover the desktop webServer's random loopback port. The desktop origin changes on
 * every launch, so the port is resolved lazily for each request.
 */
export class UpstreamProxy {
  constructor({ getCtx, config, logger }) {
    this.getCtx = getCtx
    this.config = config
    this.logger = logger
    this.cookieCache = { cookie: '', expiresAt: 0 }
    this.originCache = { origin: '', at: 0 }
  }

  webServer() {
    const ctx = this.getCtx?.()
    if (!ctx) return null
    try { return ctx.webServer ?? ctx.get?.('webServer') ?? null } catch { return null }
  }

  connection() {
    const ctx = this.getCtx?.()
    if (!ctx) return null
    try { return ctx.connection ?? ctx.get?.('connection') ?? null } catch { return null }
  }

  /** Resolve the official loopback origin, e.g. http://127.0.0.1:53689. */
  async origin() {
    const configured = this.config.upstream
    if (typeof configured === 'string' && /^https?:\/\//.test(configured)) return configured.replace(/\/+$/, '')
    const now = Date.now()
    if (this.originCache.origin && now - this.originCache.at < 5000) return this.originCache.origin
    let origin = ''
    const ws = this.webServer()
    const port = ws?.port ?? ws?.server?.address?.()?.port
    if (Number.isFinite(Number(port)) && Number(port) > 0) {
      origin = `http://127.0.0.1:${port}`
    } else {
      try {
        if (typeof ws?.getOrigin === 'function') origin = String(ws.getOrigin()).replace(/\/+$/, '')
      } catch { /* ignore */ }
    }
    this.originCache = { origin, at: now }
    return origin
  }

  /** Ask the host for an authenticated entry URL and trade it for a dsh-auth cookie. */
  async authCookie(force = false) {
    if (!force && this.cookieCache.cookie && Date.now() < this.cookieCache.expiresAt) return this.cookieCache.cookie
    const ctx = this.getCtx?.()
    const origin = await this.origin()
    if (!ctx || !origin) return ''
    const connection = this.connection()
    const ws = this.webServer()
    let entryUrl = ''
    try {
      if (typeof connection?.authenticatedUrl === 'function') {
        entryUrl = connection.authenticatedUrl(origin) ?? ''
      }
    } catch { /* ignore */ }
    if (!entryUrl) {
      const entries = []
      try { ctx.emit?.(ws, 'webserver/entry-url', origin, entries) } catch { /* ignore */ }
      if (entries.length === 0) { try { ctx.emit?.('webserver/entry-url', origin, entries) } catch { /* ignore */ } }
      const preferred = entries.find(e => typeof e?.url === 'string' && e.url && e.open !== false) ?? entries.find(e => typeof e?.url === 'string' && e.url)
      entryUrl = preferred?.url ?? ''
    }
    if (!entryUrl) return ''
    try {
      let url = new URL(entryUrl, origin).toString()
      let cookie = ''
      for (let i = 0; i < 4; i++) {
        const resp = await fetch(url, { redirect: 'manual', headers: cookie ? { cookie } : undefined })
        const setCookies = typeof resp.headers.getSetCookie === 'function' ? resp.headers.getSetCookie() : []
        if (setCookies.length) {
          const jar = new Map(cookie ? cookie.split('; ').filter(Boolean).map(p => { const idx = p.indexOf('='); return [p.slice(0, idx), p.slice(idx + 1)] }) : [])
          for (const sc of setCookies) {
            const pair = sc.split(';')[0]
            const idx = pair.indexOf('=')
            if (idx > 0) jar.set(pair.slice(0, idx), pair.slice(idx + 1))
          }
          cookie = [...jar].map(([k, v]) => `${k}=${v}`).join('; ')
        }
        const loc = resp.headers.get('location')
        if (resp.status >= 300 && resp.status < 400 && loc) {
          url = new URL(loc, url).toString()
          continue
        }
        break
      }
      if (cookie) {
        this.cookieCache = { cookie, expiresAt: Date.now() + 10 * 60 * 1000 }
        return cookie
      }
    } catch (error) {
      this.logger?.debug?.(`ui proxy auth: ${error?.message ?? error}`)
    }
    return ''
  }

  /**
   * Proxy one HTTP request to the official origin. `path` is the upstream path beginning
   * with '/'. WebSocket upgrades through /ui are not proxied.
   */
  async proxy(req, res, upstreamPath) {
    const origin = await this.origin()
    if (!origin) {
      res.writeHead(503, { 'content-type': 'application/json; charset=utf-8' })
      res.end(JSON.stringify({ error: { code: 'UPSTREAM_UNAVAILABLE', message: '桌面端官方服务尚未就绪' } }))
      return
    }
    const target = new URL(origin)
    const cookie = await this.authCookie()
    const headers = { ...req.headers }
    delete headers.host
    delete headers['x-mobile-token']
    delete headers.authorization
    delete headers.origin
    delete headers.referer
    headers.host = target.host
    headers.origin = target.origin
    headers.referer = `${target.origin}/`
    headers['x-dsh-original-host'] = req.headers.host ?? ''
    if (cookie) headers.cookie = cookie
    const options = {
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port || 80,
      method: req.method,
      path: upstreamPath,
      headers,
    }
    await new Promise((resolveDone) => {
      const up = http.request(options, (upRes) => {
        const outHeaders = { ...upRes.headers }
        delete outHeaders['content-security-policy']
        delete outHeaders['x-frame-options']
        if (typeof outHeaders.location === 'string' && outHeaders.location.startsWith('/')) outHeaders.location = `/ui${outHeaders.location}`
        res.writeHead(upRes.statusCode ?? 502, outHeaders)
        upRes.pipe(res)
        upRes.on('end', resolveDone)
        upRes.on('error', resolveDone)
      })
      up.on('error', (error) => {
        this.logger?.warn?.(`ui proxy error: ${error?.message ?? error}`)
        if (!res.headersSent) {
          res.writeHead(502, { 'content-type': 'application/json; charset=utf-8' })
          res.end(JSON.stringify({ error: { code: 'UPSTREAM_ERROR', message: '官方界面代理失败' } }))
        } else {
          try { res.destroy() } catch { /* ignore */ }
        }
        resolveDone()
      })
      req.pipe(up)
    })
  }
}

export { GatewayError, badRequest }
