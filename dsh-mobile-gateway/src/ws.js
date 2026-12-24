import { createHash } from 'node:crypto'

const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
const MAX_PAYLOAD = 4 * 1024 * 1024

/**
 * Accept a WebSocket upgrade on a raw node:http socket (RFC 6455, server side).
 * Zero dependencies. Supports text frames, fragmentation, ping/pong, close.
 * Returns a small connection object; message/close handlers are attached by caller.
 */
export function acceptWebSocket(req, socket, head, options = {}) {
  const key = req.headers['sec-websocket-key']
  if (typeof key !== 'string' || !key) {
    socket.write('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n')
    socket.destroy()
    return null
  }
  const maxPayload = options.maxPayload ?? MAX_PAYLOAD
  const accept = createHash('sha1').update(key + WS_GUID).digest('base64')
  socket.setNoDelay?.(true)
  socket.setKeepAlive?.(true, 30_000)
  socket.write([
    'HTTP/1.1 101 Switching Protocols',
    'Upgrade: websocket',
    'Connection: Upgrade',
    `Sec-WebSocket-Accept: ${accept}`,
    '\r\n',
  ].join('\r\n'))

  let buffer = head && head.length ? Buffer.from(head) : Buffer.alloc(0)
  let closed = false
  let fragments = []
  let fragmentOpcode = 0
  let fragmentBytes = 0
  const listeners = { message: null, close: null, pong: null, ping: null }

  function frame(opcode, payload) {
    const len = payload.length
    let header
    if (len < 126) {
      header = Buffer.from([0x80 | opcode, len])
    } else if (len < 65536) {
      header = Buffer.alloc(4)
      header[0] = 0x80 | opcode
      header[1] = 126
      header.writeUInt16BE(len, 2)
    } else {
      header = Buffer.alloc(10)
      header[0] = 0x80 | opcode
      header[1] = 127
      header.writeBigUInt64BE(BigInt(len), 2)
    }
    return Buffer.concat([header, payload])
  }

  const conn = {
    readyState: 1,
    get bufferedAmount() { return socket.writableLength ?? 0 },
    send(text) {
      if (closed || socket.destroyed) return false
      try {
        socket.write(frame(0x1, Buffer.from(String(text), 'utf8')))
        return true
      } catch {
        conn.terminate()
        return false
      }
    },
    ping(data = Buffer.alloc(0)) {
      if (closed || socket.destroyed) return
      try { socket.write(frame(0x9, Buffer.isBuffer(data) ? data : Buffer.from(String(data)))) } catch { /* ignore */ }
    },
    pong(data = Buffer.alloc(0)) {
      if (closed || socket.destroyed) return
      try { socket.write(frame(0xA, Buffer.isBuffer(data) ? data : Buffer.from(String(data)))) } catch { /* ignore */ }
    },
    close(code = 1000, reason = '') {
      if (closed) return
      closed = true
      conn.readyState = 3
      try {
        const body = Buffer.alloc(2 + Buffer.byteLength(reason))
        body.writeUInt16BE(code, 0)
        body.write(reason, 2)
        socket.write(frame(0x8, body))
      } catch { /* ignore */ }
      socket.end()
      setTimeout(() => { try { socket.destroy() } catch { /* ignore */ } }, 500).unref?.()
    },
    terminate() {
      if (closed) return
      closed = true
      conn.readyState = 3
      try { socket.destroy() } catch { /* ignore */ }
    },
    onMessage(fn) { listeners.message = fn },
    onClose(fn) { listeners.close = fn },
    onPong(fn) { listeners.pong = fn },
    onPing(fn) { listeners.ping = fn },
  }

  function fail(code, reason) {
    try { conn.close(code, reason) } catch { /* ignore */ }
  }

  function emitClose() {
    if (closeEmitted) return
    closeEmitted = true
    try { listeners.close?.() } catch { /* ignore */ }
  }
  let closeEmitted = false

  function parseFrames() {
    while (!closed && buffer.length >= 2) {
      const b0 = buffer[0]
      const b1 = buffer[1]
      const fin = (b0 & 0x80) !== 0
      const opcode = b0 & 0x0f
      const masked = (b1 & 0x80) !== 0
      let len = b1 & 0x7f
      let offset = 2
      if (len === 126) {
        if (buffer.length < 4) return
        len = buffer.readUInt16BE(2)
        offset = 4
      } else if (len === 127) {
        if (buffer.length < 10) return
        const big = buffer.readBigUInt64BE(2)
        if (big > BigInt(maxPayload)) { fail(1009, 'message too big'); return }
        len = Number(big)
        offset = 10
      }
      if (len > maxPayload) { fail(1009, 'message too big'); return }
      const maskOffset = offset
      if (masked) offset += 4
      if (buffer.length < offset + len) return
      const payload = Buffer.allocUnsafe(len)
      buffer.copy(payload, 0, offset, offset + len)
      if (masked) {
        for (let i = 0; i < len; i++) payload[i] ^= buffer[maskOffset + (i & 3)]
      }
      buffer = buffer.subarray(offset + len)

      if (!masked) { fail(1002, 'client frames must be masked'); return }

      switch (opcode) {
        case 0x0: { // continuation
          if (!fragmentOpcode) { fail(1002, 'unexpected continuation'); return }
          fragmentBytes += len
          if (fragmentBytes > maxPayload) { fail(1009, 'message too big'); return }
          fragments.push(payload)
          if (fin) {
            const full = Buffer.concat(fragments)
            const op = fragmentOpcode
            fragments = []
            fragmentOpcode = 0
            fragmentBytes = 0
            if (op === 0x1) deliver(full.toString('utf8'))
          }
          break
        }
        case 0x1: { // text
          if (fragmentOpcode) { fail(1002, 'interleaved data frame'); return }
          if (fin) {
            deliver(payload.toString('utf8'))
          } else {
            fragmentOpcode = 0x1
            fragments = [payload]
            fragmentBytes = payload.length
          }
          break
        }
        case 0x2: // binary — unsupported, ignore payload
          if (!fin) { fragmentOpcode = 0x2; fragments = [payload]; fragmentBytes = len }
          break
        case 0x8: { // close
          if (!closed) {
            closed = true
            conn.readyState = 3
            try { socket.write(frame(0x8, payload.subarray(0, 2))) } catch { /* ignore */ }
            socket.end()
            emitClose()
          }
          return
        }
        case 0x9: // ping
          try { socket.write(frame(0xA, payload)) } catch { /* ignore */ }
          try { listeners.ping?.(payload) } catch { /* ignore */ }
          break
        case 0xA: // pong
          try { listeners.pong?.(payload) } catch { /* ignore */ }
          break
        default:
          fail(1002, 'unsupported opcode')
          return
      }
    }
  }

  function deliver(text) {
    try { listeners.message?.(text) } catch { /* handler errors must not kill the socket */ }
  }

  socket.on('data', chunk => {
    if (closed) return
    buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk
    parseFrames()
  })
  socket.on('error', () => { closed = true; conn.readyState = 3; emitClose() })
  socket.on('close', () => { closed = true; conn.readyState = 3; emitClose() })

  if (buffer.length) queueMicrotask(parseFrames)
  return conn
}
