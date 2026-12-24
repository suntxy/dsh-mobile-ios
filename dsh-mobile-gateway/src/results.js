import { basename, extname } from 'node:path'
import { blocksToText, truncateText } from './util.js'
import { parseToolArguments, commandOfToolCall } from './bridge/normalize.js'
import { GatewayError, notFound } from './errors.js'
import { TEXT_PAGE_BYTES } from './version.js'

const IMAGE_EXT = new Set(['.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.svg', '.ico', '.heic'])
const MIME_BY_EXT = {
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.gif': 'image/gif',
  '.bmp': 'image/bmp', '.ico': 'image/x-icon', '.heic': 'image/heic',
  '.svg': 'image/svg+xml', '.pdf': 'application/pdf', '.md': 'text/markdown', '.json': 'application/json',
  '.csv': 'text/csv', '.tsv': 'text/tab-separated-values', '.html': 'text/html', '.htm': 'text/html',
  '.js': 'text/javascript', '.mjs': 'text/javascript', '.jsx': 'text/jsx', '.ts': 'text/typescript', '.tsx': 'text/tsx',
  '.py': 'text/x-python', '.go': 'text/x-go', '.rs': 'text/x-rust', '.swift': 'text/x-swift',
  '.java': 'text/x-java', '.kt': 'text/x-kotlin', '.c': 'text/x-c', '.h': 'text/x-c', '.cpp': 'text/x-c++',
  '.cc': 'text/x-c++', '.hpp': 'text/x-c++', '.cs': 'text/x-csharp', '.rb': 'text/x-ruby', '.php': 'text/x-php',
  '.sh': 'text/x-shellscript', '.bash': 'text/x-shellscript', '.zsh': 'text/x-shellscript',
  '.css': 'text/css', '.scss': 'text/x-scss', '.xml': 'application/xml', '.plist': 'application/xml',
  '.toml': 'text/x-toml', '.sql': 'text/x-sql', '.lua': 'text/x-lua', '.dart': 'text/x-dart', '.scala': 'text/x-scala',
  '.txt': 'text/plain', '.log': 'text/plain', '.yaml': 'text/yaml', '.yml': 'text/yaml',
  // Video / audio: AVPlayer on iOS relies on a correct content-type for progressive/Range playback.
  '.mp4': 'video/mp4', '.m4v': 'video/x-m4v', '.mov': 'video/quicktime', '.qt': 'video/quicktime',
  '.webm': 'video/webm', '.mkv': 'video/x-matroska', '.avi': 'video/x-msvideo', '.flv': 'video/x-flv',
  '.wmv': 'video/x-ms-wmv', '.3gp': 'video/3gpp', '.3g2': 'video/3gpp2', '.m2ts': 'video/mp2t',
  '.mp3': 'audio/mpeg', '.m4a': 'audio/mp4', '.m4b': 'audio/mp4', '.aac': 'audio/aac', '.wav': 'audio/wav',
  '.aif': 'audio/aiff', '.aiff': 'audio/aiff', '.caf': 'audio/x-caf', '.flac': 'audio/flac',
  '.ogg': 'audio/ogg', '.oga': 'audio/ogg', '.opus': 'audio/opus', '.weba': 'audio/webm', '.mid': 'audio/midi',
}

export function mimeOf(path) {
  return MIME_BY_EXT[extname(String(path)).toLowerCase()] ?? 'application/octet-stream'
}

export function isImagePath(path) {
  return IMAGE_EXT.has(extname(String(path)).toLowerCase())
}

/**
 * Build the derived results index for a session from raw durable events.
 * Pure function: same events -> same rids (r_<toolResultSeq>).
 */
export function buildResultsIndex(events) {
  const calls = new Map()
  const results = []
  for (const ev of events) {
    if (!ev || typeof ev !== 'object') continue
    if (ev.type === 'tool/call') {
      const d = ev.data ?? {}
      calls.set(d.callId, { name: d.name, args: parseToolArguments(d.arguments), seq: ev.seq, time: ev.time })
    } else if (ev.type === 'assistant/message') {
      const content = ev.data?.message?.content
      if (Array.isArray(content)) {
        for (const block of content) {
          if (block?.type === 'tool-call' && block.id && !calls.has(block.id)) {
            calls.set(block.id, { name: block.name, args: parseToolArguments(block.arguments), seq: ev.seq, time: ev.time })
          }
        }
      }
    } else if (ev.type === 'tool/result') {
      const d = ev.data ?? {}
      const msg = d.message ?? {}
      const callId = msg.toolCallId
      const call = calls.get(callId) ?? { name: 'tool', args: {}, seq: ev.seq, time: ev.time }
      let text = blocksToText(msg.content)
      if (!text && d.error?.reason) text = String(d.error.reason)
      const meta = d.meta && typeof d.meta === 'object' ? d.meta : {}
      const files = []
      if (Array.isArray(meta.files)) {
        for (const f of meta.files) if (typeof f === 'string') files.push(f)
      }
      const argPath = call.args?.path ?? call.args?.file_path ?? call.args?.target_file
      if (typeof argPath === 'string' && argPath && /write|edit|create|patch/i.test(String(call.name))) files.push(argPath)
      const command = commandOfToolCall(call.name, call.args)
      results.push({
        rid: `r_${ev.seq}`,
        seq: ev.seq,
        callId: callId ?? null,
        isError: Boolean(msg.isError || d.error),
        kind: 'tool',
        title: command ? `${call.name} · ${truncateText(command.split('\n')[0], 60)}` : String(call.name ?? 'tool'),
        tool: String(call.name ?? 'tool'),
        command,
        path: files[0],
        files,
        mime: 'text/plain',
        size: Buffer.byteLength(text, 'utf8'),
        exitCode: Number.isFinite(meta.exitCode) ? meta.exitCode : undefined,
        durationMs: Number.isFinite(meta.durationMs) ? meta.durationMs : undefined,
        createdSeq: ev.seq,
        time: ev.time,
      })
    }
  }
  return { results, calls }
}

export function resultsForSession(events) {
  return buildResultsIndex(events).results
}

export function publicResultSummary(r) {
  return {
    rid: r.rid,
    kind: r.kind,
    title: r.title,
    tool: r.tool,
    path: r.path,
    mime: r.mime,
    size: r.size,
    exitCode: r.exitCode,
    durationMs: r.durationMs,
    isError: r.isError,
    createdSeq: r.createdSeq,
  }
}

/**
 * Extract artifacts (files written by tools) from events. Deduped by path keeping the
 * latest event; the returned list is ordered by newest first.
 */
export function artifactsFromEvents(events) {
  const { results } = buildResultsIndex(events)
  const byPath = new Map()
  for (const r of results) {
    if (!Array.isArray(r.files)) continue
    for (const f of r.files) {
      if (typeof f !== 'string' || !f) continue
      const path = f.replace(/^\.\//, '')
      byPath.set(path, {
        rid: `f_${r.createdSeq}_${byPath.size}`,
        kind: isImagePath(path) ? 'image' : 'file',
        title: basename(path),
        path,
        tool: r.tool,
        mime: mimeOf(path),
        size: undefined,
        createdSeq: r.createdSeq,
        time: r.time,
      })
    }
  }
  return [...byPath.values()].sort((a, b) => b.createdSeq - a.createdSeq)
}

/**
 * Allocate the memory of raw events + result text for one session so that large tool
 * outputs remain fetchable even though WS frames carry truncated text.
 */
export class SessionCache {
  constructor({ maxEventsPerSession = 3000, maxSessions = 30 } = {}) {
    this.maxEventsPerSession = maxEventsPerSession
    this.maxSessions = maxSessions
    this.sessions = new Map() // sessionId -> Map(seq -> event)
  }

  _ensure(sessionId) {
    let map = this.sessions.get(sessionId)
    if (!map) {
      map = new Map()
      this.sessions.set(sessionId, map)
      while (this.sessions.size > this.maxSessions) {
        const first = this.sessions.keys().next().value
        this.sessions.delete(first)
      }
    } else {
      // refresh LRU order
      this.sessions.delete(sessionId)
      this.sessions.set(sessionId, map)
    }
    return map
  }

  put(sessionId, event) {
    if (!event || typeof event.seq !== 'number') return
    const map = this._ensure(sessionId)
    map.set(event.seq, event)
    while (map.size > this.maxEventsPerSession) {
      const first = map.keys().next().value
      map.delete(first)
    }
  }

  putMany(sessionId, events) {
    for (const ev of events ?? []) this.put(sessionId, ev)
  }

  list(sessionId) {
    const map = this.sessions.get(sessionId)
    if (!map) return []
    return [...map.values()].sort((a, b) => a.seq - b.seq)
  }

  has(sessionId) {
    return this.sessions.has(sessionId)
  }

  drop(sessionId) { this.sessions.delete(sessionId) }
}

/**
 * Paginate tool result text by lines (0-based offset, default max 400 lines / 64KB per page).
 */
export function paginateText(text, { offset = 0, limit = 400, maxBytes = TEXT_PAGE_BYTES } = {}) {
  const lines = String(text ?? '').split('\n')
  const totalLines = lines.length
  const start = Math.max(0, Math.min(Math.trunc(offset) || 0, Math.max(0, totalLines - 1)))
  const maxLines = Math.max(1, Math.min(String(limit) === '0' ? 400 : (Math.trunc(Number(limit)) || 400), 2000))
  const page = []
  let bytes = 0
  let i = start
  for (; i < totalLines && page.length < maxLines; i++) {
    const line = lines[i]
    const size = Buffer.byteLength(line, 'utf8') + 1
    if (page.length > 0 && bytes + size > maxBytes) break
    page.push({ n: i + 1, text: line })
    bytes += size
  }
  const eof = i >= totalLines
  return {
    lines: page,
    offset: start,
    nextOffset: i,
    totalLines,
    eof,
    totalBytes: Buffer.byteLength(String(text ?? ''), 'utf8'),
  }
}

export function resultContent(events, rid, options = {}) {
  const { results } = buildResultsIndex(events)
  const meta = results.find(r => r.rid === rid)
  if (!meta) throw notFound('RESULT_NOT_FOUND', `结果不存在: ${rid}`)
  // find raw text again
  const raw = textOfResult(events, meta.createdSeq)
  const page = paginateText(raw, options)
  return {
    rid,
    kind: meta.kind,
    title: meta.title,
    tool: meta.tool,
    command: meta.command ?? null,
    mime: meta.mime,
    exitCode: meta.exitCode ?? null,
    durationMs: meta.durationMs ?? null,
    isError: meta.isError,
    createdSeq: meta.createdSeq,
    size: Buffer.byteLength(raw, 'utf8'),
    truncated: Boolean(meta.size && false),
    page,
  }
}

function textOfResult(events, seq) {
  const ev = events.find(e => e.seq === seq && e.type === 'tool/result')
  if (!ev) return ''
  const msg = ev.data?.message ?? {}
  let text = blocksToText(msg.content)
  if (!text && ev.data?.error?.reason) text = String(ev.data.error.reason)
  return text
}

export function rawResultText(events, rid) {
  const { results } = buildResultsIndex(events)
  const meta = results.find(r => r.rid === rid)
  if (!meta) throw new GatewayError(404, 'RESULT_NOT_FOUND', `结果不存在: ${rid}`)
  return { meta, text: textOfResult(events, meta.createdSeq) }
}
