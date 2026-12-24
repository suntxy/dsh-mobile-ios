import { GatewayError, badRequest, forbidden } from './errors.js'
import { HTTP_BODY_LIMIT } from './version.js'

/** Tiny path-pattern router supporting :params. */
export class Router {
  constructor() {
    this.routes = []
  }

  add(method, pattern, handler, meta = {}) {
    const keys = []
    const source = pattern
      .split('/')
      .map((seg) => {
        if (seg.startsWith(':')) {
          keys.push(seg.slice(1))
          return '([^/]+)'
        }
        return seg.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
      })
      .join('/')
    this.routes.push({ method, pattern, regex: new RegExp(`^${source}$`), keys, handler, meta })
    return this
  }

  get(p, h, m) { return this.add('GET', p, h, m) }
  post(p, h, m) { return this.add('POST', p, h, m) }
  patch(p, h, m) { return this.add('PATCH', p, h, m) }
  put(p, h, m) { return this.add('PUT', p, h, m) }
  delete(p, h, m) { return this.add('DELETE', p, h, m) }

  match(method, pathname) {
    let pathMatched = false
    for (const route of this.routes) {
      const m = route.regex.exec(pathname)
      if (!m) continue
      pathMatched = true
      if (route.method !== method) continue
      const params = {}
      route.keys.forEach((key, i) => { try { params[key] = decodeURIComponent(m[i + 1]) } catch { params[key] = m[i + 1] } })
      return { route, params }
    }
    return pathMatched ? { methodNotAllowed: true } : null
  }
}

export function sendJson(res, status, payload, headers = {}) {
  if (res.writableEnded) return
  const body = Buffer.from(JSON.stringify(payload))
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': String(body.length),
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    ...headers,
  })
  res.end(body)
}

export function sendText(res, status, text, contentType = 'text/plain; charset=utf-8', headers = {}) {
  if (res.writableEnded) return
  const body = Buffer.from(String(text))
  res.writeHead(status, { 'content-type': contentType, 'content-length': String(body.length), 'cache-control': 'no-store', ...headers })
  res.end(body)
}

export function sendError(res, error, headers = {}) {
  if (error instanceof GatewayError) {
    sendJson(res, error.status, {
      error: {
        code: error.code,
        message: error.message,
        ...(error.details !== undefined ? { details: error.details } : {}),
      },
    }, headers)
    return
  }
  const message = error?.message ? String(error.message) : 'internal error'
  sendJson(res, 500, { error: { code: 'INTERNAL_ERROR', message } }, headers)
}

export async function readBody(req, limit = HTTP_BODY_LIMIT) {
  return new Promise((resolve, reject) => {
    const chunks = []
    let size = 0
    let done = false
    req.on('data', (chunk) => {
      if (done) return
      size += chunk.length
      if (size > limit) {
        done = true
        reject(new GatewayError(413, 'PAYLOAD_TOO_LARGE', `请求体超过 ${limit} 字节上限`))
        req.resume()
        return
      }
      chunks.push(chunk)
    })
    req.on('end', () => {
      if (done) return
      done = true
      resolve(Buffer.concat(chunks))
    })
    req.on('error', (err) => {
      if (done) return
      done = true
      reject(err)
    })
  })
}

export async function readJson(req, limit = HTTP_BODY_LIMIT) {
  const raw = await readBody(req, limit)
  if (!raw.length) return {}
  let parsed
  try {
    parsed = JSON.parse(raw.toString('utf8'))
  } catch {
    throw badRequest('请求体不是合法的 JSON')
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw badRequest('请求体必须是 JSON 对象')
  }
  return parsed
}

/**
 * Extracts the device token from a request.
 * Query-string `?token=` is only honored when the caller explicitly allows it (`allowQuery`):
 * currently `GET /files/raw` (AVFoundation / system players that cannot attach headers on Range
 * requests) and the WebSocket handshake (browser WebSocket API cannot set headers).
 * Every other route requires `Authorization: Bearer` or `x-mobile-token`.
 */
export function getToken(req, url, { allowQuery = false } = {}) {
  const header = req.headers.authorization
  if (typeof header === 'string' && /^Bearer\s+/i.test(header)) return header.replace(/^Bearer\s+/i, '').trim()
  const custom = req.headers['x-mobile-token']
  if (typeof custom === 'string' && custom) return custom
  if (allowQuery && url && typeof url.searchParams.get('token') === 'string') return url.searchParams.get('token')
  return ''
}

/** Redacts credentials (`token=`, `code=`) from a request URL before it is written to logs. */
export function redactUrl(raw) {
  if (typeof raw !== 'string' || !raw) return ''
  return raw.replace(/([?&](?:token|access_token|pairing_token|code)=)[^&#]*/gi, '$1***')
}

export function clientIp(req) {
  return String(req.socket?.remoteAddress ?? '')
}

/** True only for a direct loopback connection with no proxy-forwarding headers. */
export function isDirectLoopback(req) {
  const addr = clientIp(req)
  const loop = /^(127\.|::1$|::ffff:127\.)/.test(addr)
  if (!loop) return false
  const h = req.headers
  if (h['x-forwarded-for'] || h['x-forwarded-proto'] || h['x-forwarded-host'] || h['tailscale-user-login'] || h['via'] || h['forwarded']) return false
  if (typeof h['x-dsh-via'] === 'string') return false
  return true
}

/**
 * Which transport an incoming request arrived through:
 *  - 'tailscale': proxied (tailscale serve / reverse proxy forwarding headers)
 *  - 'loopback' : direct 127.x / ::1 connection (desktop mount, simulator, local debugging)
 *  - 'lan'      : direct connection from another host on the local network
 *  - 'unknown'  : no socket address
 */
export function classifyRequestChannel(req) {
  const h = req?.headers ?? {}
  if (h['x-forwarded-for'] || h['x-forwarded-proto'] || h['x-forwarded-host'] || h['tailscale-user-login'] || h['via'] || h['forwarded'] || typeof h['x-dsh-via'] === 'string') {
    return 'tailscale'
  }
  const addr = String(req?.socket?.remoteAddress ?? '')
  if (!addr) return 'unknown'
  if (/^(127\.|::1$|::ffff:127\.)/.test(addr)) return 'loopback'
  return 'lan'
}

export function isLoopbackOrigin(origin) {
  if (!origin) return false
  try {
    const u = new URL(origin)
    return (u.protocol === 'http:' || u.protocol === 'https:') && (u.hostname === '127.0.0.1' || u.hostname === 'localhost' || u.hostname === '[::1]')
  } catch {
    return false
  }
}

/**
 * Admin endpoints are desktop-only. Allowed when:
 *  - the request came through the host webServer route (already authenticated by dsh)
 *  - or it is a direct loopback request with no Origin (curl / tests / desktop fetch from 127.0.0.1)
 *  - or it is a direct loopback request whose Origin is a loopback origin (panel fetch to :30800)
 */
export function assertAdminRequest(req, ctx = {}) {
  if (ctx.viaHost) return
  if (!isDirectLoopback(req)) throw forbidden('ADMIN_FORBIDDEN', '该接口仅允许本机桌面端访问')
  const origin = req.headers.origin
  if (origin && !isLoopbackOrigin(origin)) throw forbidden('ADMIN_FORBIDDEN', '该接口不接受来自远程页面的请求')
}

export function applyCors(req, res) {
  const origin = req.headers.origin
  if (isLoopbackOrigin(origin)) {
    res.setHeader('access-control-allow-origin', origin)
    res.setHeader('vary', 'Origin')
    res.setHeader('access-control-allow-headers', 'authorization, content-type, x-mobile-token, x-mobile-admin')
    res.setHeader('access-control-allow-methods', 'GET, POST, PATCH, PUT, DELETE, OPTIONS')
    res.setHeader('access-control-max-age', '600')
  }
}

export function parseUrl(req) {
  try {
    return new URL(req.url ?? '/', 'http://127.0.0.1')
  } catch {
    return new URL('http://127.0.0.1/')
  }
}
