import { blocksToText } from './util.js'
import { isUserAuthoredMessage, stripSystemReminders } from './bridge/normalize.js'
import { buildResultsIndex } from './results.js'

/** Render a session transcript as Markdown for copy/export. */
export function buildMarkdown(session, events) {
  const lines = []
  lines.push(`# ${session?.title || '会话'}`, '')
  lines.push(`- 会话 ID：\`${session?.sessionId ?? ''}\``)
  if (session?.cwd) lines.push(`- 工作目录：\`${session.cwd}\``)
  lines.push(`- 导出时间：${new Date().toISOString()}`, '')
  const { results } = buildResultsIndex(events)
  const resultBySeq = new Map(results.map(r => [r.createdSeq, r]))
  const calls = new Map()
  for (const ev of events) {
    if (!ev || typeof ev !== 'object') continue
    if (ev.type === 'user/message') {
      if (!isUserAuthoredMessage(ev.data)) continue
      const text = stripSystemReminders(blocksToText(ev.data?.content)).trim()
      if (text) lines.push('## 用户', '', text, '')
    } else if (ev.type === 'assistant/message') {
      const content = ev.data?.message?.content
      if (!Array.isArray(content)) continue
      const textParts = []
      const reasoning = []
      for (const block of content) {
        if (block?.type === 'text' && block.text) textParts.push(block.text)
        else if (block?.type === 'reasoning' && block.text) reasoning.push(block.text)
      }
      if (reasoning.length) lines.push('<details><summary>思考过程</summary>', '', reasoning.join('\n\n'), '', '</details>', '')
      if (textParts.length) lines.push('## 助手', '', textParts.join('\n\n'), '')
    } else if (ev.type === 'tool/call') {
      const d = ev.data ?? {}
      calls.set(d.callId, d)
      lines.push(`### 工具调用 \`${d.name}\``, '', '```', String(d.arguments ?? '').slice(0, 2000), '```', '')
    } else if (ev.type === 'tool/result') {
      const r = resultBySeq.get(ev.seq)
      const text = blocksToText(ev.data?.message?.content)
      lines.push(`#### 结果${r?.exitCode !== undefined ? `（exit ${r.exitCode}${r.durationMs !== undefined ? ` · ${r.durationMs}ms` : ''}）` : ''}`, '')
      lines.push('```', text.slice(0, 6000) + (text.length > 6000 ? '\n…[truncated]' : ''), '```', '')
    }
  }
  return lines.join('\n')
}
