/**
 * Pure normalizers shared by the real host bridge and the mock bridge.
 * Everything the gateway hands to phones uses these shapes.
 */
import { blocksToText, firstLine, jsonSafe, truncateText } from '../util.js'

export const EVENT_TEXT_LIMIT = 32 * 1024

/**
 * Normalized session row (host-facing part). The gateway adds per-device
 * `approvalPolicy` / `policySource` fields on top.
 */
export function normalizeSession(input) {
  const now = Date.now()
  const id = String(input.sessionId ?? input.id ?? '')
  const updatedAt = Number(input.updatedAt ?? input.createdAt ?? now)
  return {
    sessionId: id,
    title: typeof input.title === 'string' && input.title.trim() ? input.title.trim() : '未命名会话',
    updatedAt: Number.isFinite(updatedAt) ? updatedAt : now,
    createdAt: Number(input.createdAt ?? updatedAt) || now,
    running: Boolean(input.running),
    blank: Boolean(input.blank),
    cwd: typeof input.cwd === 'string' ? input.cwd : undefined,
    workspaceId: input.workspaceId ?? undefined,
    parentSessionId: input.parentSessionId ?? undefined,
    origin: input.origin ?? undefined,
    permissionPreset: typeof input.permissionPreset === 'string' ? input.permissionPreset : undefined,
    hostApprovalPolicy: input.hostApprovalPolicy === 'auto' ? 'auto' : 'ask',
    model: input.model ?? undefined,
    archived: Boolean(input.archived),
    pinned: Boolean(input.pinned),
    lastMessagePreview: typeof input.lastMessagePreview === 'string' ? truncateText(input.lastMessagePreview, 160) : undefined,
  }
}

/**
 * Resolve the session's recorded model selection from the host's projection hints.
 * The real host stores `modelSelection` as `{ next, lastUsed }` (older builds: `{ pending, lastUsed }`),
 * where `next` is the model the next step will use; a bare `{ provider, model }` is also accepted.
 */
export function modelSelectionFromHints(hints) {
  const ms = hints?.modelSelection
  if (!ms || typeof ms !== 'object') return undefined
  for (const sel of [ms.next, ms.pending, ms.lastUsed, ms]) {
    if (sel && typeof sel === 'object' && typeof sel.provider === 'string' && sel.provider && typeof sel.model === 'string' && sel.model) {
      return {
        provider: sel.provider,
        model: sel.model,
        ...(typeof sel.reasoningEffort === 'string' && sel.reasoningEffort ? { reasoningEffort: sel.reasoningEffort } : {}),
      }
    }
  }
  return undefined
}

/**
 * Return a copy of a host session summary whose `modelSelection` projection points `next`
 * at the freshly selected model. The host's cached projection can lag right after
 * `sessionController.selectModel`, so the bridge locally patches its summary cache.
 */
export function withModelSelection(summary, selected) {
  if (!summary || typeof summary !== 'object') return summary
  if (!selected || typeof selected.provider !== 'string' || !selected.provider || typeof selected.model !== 'string' || !selected.model) return summary
  const values = { ...(summary.projections?.values ?? {}) }
  const prev = values.modelSelection && typeof values.modelSelection === 'object' ? values.modelSelection : {}
  values.modelSelection = {
    ...prev,
    next: {
      provider: selected.provider,
      model: selected.model,
      ...(typeof selected.reasoningEffort === 'string' && selected.reasoningEffort ? { reasoningEffort: selected.reasoningEffort } : {}),
    },
  }
  return { ...summary, projections: { ...(summary.projections ?? {}), values } }
}

/**
 * `user/message` events come from several host sources (`data.source.kind`). Only kinds
 * produced by a person talking to the agent should surface as chat bubbles in the phone
 * transcript; everything else (time/runtime context, skill catalog, PTC mode resets, model
 * switches, background job or subagent notices, goal rounds, compaction checkpoints, CUA
 * activity...) is model-facing context injected by the harness. See the host's
 * `MessageSourceMap` (`@deepseek-ai/dsh-message` types).
 */
export const USER_MESSAGE_SOURCE_KINDS = new Set(['user', 'user-rpc', 'user-question-reply'])

const SYSTEM_REMINDER_RE = /<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder>/gi

/** True when a `user/message` came from the user (missing/blank source is assumed legacy user input). */
export function isUserAuthoredMessage(eventOrData) {
  const data = eventOrData && typeof eventOrData === 'object' && eventOrData.type === 'user/message'
    ? eventOrData.data
    : eventOrData
  if (!data || typeof data !== 'object') return true
  const source = data.source
  if (!source || typeof source !== 'object') return true
  const kind = typeof source.kind === 'string' ? source.kind.trim() : ''
  if (!kind) return true
  return USER_MESSAGE_SOURCE_KINDS.has(kind)
}

/** Remove harness-injected `<system-reminder>` blocks embedded in user-visible text. */
export function stripSystemReminders(text) {
  const s = typeof text === 'string' ? text : ''
  if (!s || !s.includes('system-reminder')) return s
  return s.replace(SYSTEM_REMINDER_RE, '').replace(/\n{3,}/g, '\n\n').trim()
}

function stripSystemReminderBlocks(content) {
  if (typeof content === 'string') {
    const text = stripSystemReminders(content)
    return text === content ? content : text
  }
  if (!Array.isArray(content)) return content
  let changed = false
  const out = content.map((block) => {
    if (block && typeof block === 'object' && typeof block.text === 'string' && block.text.includes('system-reminder')) {
      const text = stripSystemReminders(block.text)
      if (text !== block.text) { changed = true; return { ...block, text } }
    }
    return block
  })
  return changed ? out : content
}

/**
 * True when a `user/message` event is harness-injected context the phone transcript must not
 * show: a non-user `source.kind`, or text that is only `<system-reminder>` blocks.
 */
export function isSystemInjectedUserMessage(event) {
  if (!event || event.type !== 'user/message') return false
  if (!isUserAuthoredMessage(event)) return true
  const data = event.data && typeof event.data === 'object' ? event.data : {}
  const text = blocksToText(data.content).trim()
  if (!text) return false
  return stripSystemReminders(text) === ''
}

/** Keep event data JSON-safe and bounded on the wire (full tool text lives in results). */
export function sanitizeEvent(event) {
  const type = String(event?.type ?? 'unknown')
  const seq = Number(event?.seq ?? 0)
  const time = Number(event?.time ?? Date.now())
  let data = event?.data && typeof event.data === 'object' ? event.data : {}
  if (type === 'tool/result' || type === 'assistant/message' || type === 'user/message') {
    data = truncateEventPayload(type, data)
  } else if (type === 'tool/call' && typeof data.arguments === 'string' && data.arguments.length > EVENT_TEXT_LIMIT) {
    data = { ...data, arguments: `${data.arguments.slice(0, EVENT_TEXT_LIMIT)}\n…[truncated]`, truncated: true }
  }
  return { seq, type, time, data: jsonSafe(data) ?? {} }
}

function truncateBlocks(content, limit) {
  if (!Array.isArray(content)) return content
  let changed = false
  const out = content.map((block) => {
    if (block && typeof block === 'object' && typeof block.text === 'string' && block.text.length > limit) {
      changed = true
      return { ...block, text: `${block.text.slice(0, limit)}\n…[truncated]`, truncated: true }
    }
    return block
  })
  return changed ? out : content
}

function truncateEventPayload(type, data) {
  try {
    if (type === 'tool/result') {
      const message = data.message
      if (message && typeof message === 'object' && Array.isArray(message.content)) {
        const content = truncateBlocks(message.content, EVENT_TEXT_LIMIT)
        if (content !== message.content) return { ...data, message: { ...message, content } }
      }
      return data
    }
    if (type === 'assistant/message') {
      const message = data.message
      if (message && typeof message === 'object' && Array.isArray(message.content)) {
        const content = truncateBlocks(message.content, EVENT_TEXT_LIMIT)
        // `stream` duplicates the content and is only needed by the official web client.
        const { stream: _stream, ...rest } = data
        if (content !== message.content) return { ...rest, message: { ...message, content } }
        return rest
      }
      return data
    }
    if (type === 'user/message') {
      let next = data
      if (Array.isArray(next.content)) {
        const content = truncateBlocks(next.content, EVENT_TEXT_LIMIT)
        if (content !== next.content) next = { ...next, content }
      }
      if (isUserAuthoredMessage(next)) {
        const content = stripSystemReminderBlocks(next.content)
        if (content !== next.content) next = { ...next, content }
      }
      return next
    }
  } catch { /* fall through */ }
  return data
}

export function eventPreviewText(event) {
  try {
    if (event.type === 'user/message') {
      if (!isUserAuthoredMessage(event.data)) return ''
      return stripSystemReminders(blocksToText(event.data?.content))
    }
    if (event.type === 'assistant/message') return blocksToText(event.data?.message?.content)
    if (event.type === 'tool/result') return blocksToText(event.data?.message?.content)
  } catch { /* ignore */ }
  return ''
}

/** Best-effort title from the first user-authored message or session/title event. */
export function deriveTitle(events, fallback = '未命名会话') {
  for (let i = events.length - 1; i >= 0; i--) {
    const ev = events[i]
    if (ev.type === 'session/title' && ev.data?.title) return String(ev.data.title)
    if (ev.type === 'session/renamed' && ev.data?.title) return String(ev.data.title)
  }
  for (const ev of events) {
    if (ev.type === 'user/message' && isUserAuthoredMessage(ev.data)) {
      const text = stripSystemReminders(blocksToText(ev.data?.content))
      if (text.trim()) return firstLine(text, 48)
    }
  }
  return fallback
}

export function normalizeToolName(name) {
  return typeof name === 'string' && name ? name : 'tool'
}

/** Parse JSON arguments defensively. */
export function parseToolArguments(raw) {
  if (raw && typeof raw === 'object') return raw
  if (typeof raw !== 'string' || !raw.trim()) return {}
  try {
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' ? parsed : {}
  } catch {
    return { _raw: raw }
  }
}

/** Best-effort shell command string from tool arguments for display. */
export function commandOfToolCall(name, args) {
  if (!args || typeof args !== 'object') return undefined
  const keys = ['command', 'cmd', 'script', 'file_path', 'path', 'pattern', 'query', 'url']
  for (const key of keys) {
    if (typeof args[key] === 'string' && args[key]) return truncateText(args[key], 500)
  }
  if (Array.isArray(args.command) && args.command.length) return truncateText(args.command.map(String).join(' '), 500)
  return undefined
}
