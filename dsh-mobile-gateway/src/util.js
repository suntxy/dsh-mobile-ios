import { createHash, randomBytes, randomInt, timingSafeEqual } from 'node:crypto'

export function randomId(prefix = '', bytes = 8) {
  return `${prefix}${randomBytes(bytes).toString('hex')}`
}

export function randomToken(bytes = 32) {
  return randomBytes(bytes).toString('base64url')
}

export function randomCode(digits = 6) {
  let out = ''
  for (let i = 0; i < digits; i++) out += String(randomInt(0, 10))
  return out
}

export function sha256Hex(value) {
  return createHash('sha256').update(String(value)).digest('hex')
}

export function safeEqualHex(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false
  try {
    return timingSafeEqual(Buffer.from(a, 'hex'), Buffer.from(b, 'hex'))
  } catch {
    return false
  }
}

export function nowMs() {
  return Date.now()
}

export function nowSec() {
  return Math.floor(Date.now() / 1000)
}

export function clampInt(value, fallback, min, max) {
  const n = Number(value)
  if (!Number.isFinite(n)) return fallback
  const i = Math.trunc(n)
  if (i < min) return min
  if (i > max) return max
  return i
}

export function truncateText(text, max = 200) {
  const s = typeof text === 'string' ? text : String(text ?? '')
  if (s.length <= max) return s
  return `${s.slice(0, Math.max(0, max - 1))}…`
}

/** JSON-safe deep clone that drops undefined and circular references. */
export function jsonSafe(value) {
  try {
    return JSON.parse(JSON.stringify(value))
  } catch {
    return null
  }
}

export function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

/** Content blocks -> plain text (used for previews/search and title fallback). */
export function blocksToText(content) {
  if (typeof content === 'string') return content
  if (!Array.isArray(content)) return ''
  const out = []
  for (const block of content) {
    if (!block || typeof block !== 'object') continue
    if (block.type === 'text' && typeof block.text === 'string') out.push(block.text)
    else if (block.type === 'reasoning' && typeof block.text === 'string') continue
    else if (block.type === 'tool-call') out.push(`[tool ${block.name ?? ''}]`)
  }
  return out.join('\n')
}

export function firstLine(text, max = 60) {
  const line = String(text ?? '').split('\n').map(s => s.trim()).find(Boolean) ?? ''
  return truncateText(line, max)
}

export function sleep(ms) {
  return new Promise(resolve => setTimeout(resolve, ms))
}

/** Run an async mapper over items with bounded concurrency, preserving order. */
export async function mapLimit(items, limit, mapper) {
  const results = new Array(items.length)
  let next = 0
  async function worker() {
    while (true) {
      const index = next++
      if (index >= items.length) return
      results[index] = await mapper(items[index], index)
    }
  }
  const workers = Array.from({ length: Math.min(limit, items.length) }, () => worker())
  await Promise.all(workers)
  return results
}
