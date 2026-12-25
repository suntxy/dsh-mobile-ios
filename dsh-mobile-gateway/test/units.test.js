import test from 'node:test'
import assert from 'node:assert/strict'
import { AsyncLocalStorage } from 'node:async_hooks'
import { buildResultsIndex, resultsForSession, publicResultSummary, artifactsFromEvents, paginateText, resultContent, rawResultText, SessionCache } from '../src/results.js'
import { normalizeSession, sanitizeEvent, parseToolArguments, commandOfToolCall, deriveTitle, eventPreviewText, modelSelectionFromHints, withModelSelection, isUserAuthoredMessage, isSystemInjectedUserMessage, stripSystemReminders } from '../src/bridge/normalize.js'
import { normalizeConfig, DEFAULT_CONFIG } from '../src/config.js'
import { normalizePermissions, effectivePermissions, PERMISSION_DEFAULTS } from '../src/store.js'
import { buildMarkdown } from '../src/export.js'
import { clampInt, truncateText, randomCode, randomId, jsonSafe } from '../src/util.js'
import { getToken, redactUrl } from '../src/http.js'

test('config normalization tolerates junk and clamps values', () => {
  const cfg = normalizeConfig(null)
  assert.equal(cfg.port, DEFAULT_CONFIG.port)
  assert.equal(cfg.bind, '127.0.0.1')
  assert.equal(cfg.heartbeatMs, 15000)
  assert.ok(cfg.stateDir.endsWith('/.dsh/mobile'))
  assert.equal(cfg.approvalFollowHost, true)
  assert.equal(cfg.publicHttpsPort, 8443)

  const custom = normalizeConfig({ port: '99999', bind: '', heartbeatMs: 1, deadAfterMs: 10, ringBufferFrames: 1, tokenTtlDays: -5, publicUrl: ' https://x.ts.net:8443/ ', publicHttpsPort: 'bad', approvalFollowHost: false })
  assert.equal(custom.port, DEFAULT_CONFIG.port)
  assert.equal(custom.bind, '127.0.0.1')
  assert.equal(custom.heartbeatMs, 2000)
  assert.equal(custom.deadAfterMs, 4000)
  assert.equal(custom.ringBufferFrames, 10)
  assert.equal(custom.tokenTtlDays, 0)
  assert.equal(custom.publicUrl, 'https://x.ts.net:8443/')
  assert.equal(custom.publicHttpsPort, 8443)
  assert.equal(custom.approvalFollowHost, false)
})

test('permissions: readOnly is a master switch; partial patch keeps other bits', () => {
  const base = { ...PERMISSION_DEFAULTS }
  assert.deepEqual(effectivePermissions(base), base)
  const ro = effectivePermissions({ ...base, readOnly: true, allowToggleAuto: true })
  assert.equal(ro.allowInput, false)
  assert.equal(ro.allowApprove, false)
  assert.equal(ro.allowToggleAuto, false)
  assert.equal(ro.allowFiles, true)
  const merged = normalizePermissions({ allowToggleAuto: true }, { ...base, allowFiles: false })
  assert.equal(merged.allowToggleAuto, true)
  assert.equal(merged.allowFiles, false)
  // junk ignored
  assert.equal(normalizePermissions({ allowInput: 'no' }).allowInput, true)
})

test('normalizeSession fills defaults', () => {
  const s = normalizeSession({ sessionId: 123, title: '  ', updatedAt: 'bad', hostApprovalPolicy: 'auto' })
  assert.equal(s.sessionId, '123')
  assert.equal(s.title, '未命名会话')
  assert.equal(typeof s.updatedAt, 'number')
  assert.equal(s.hostApprovalPolicy, 'auto')
  assert.equal(normalizeSession({ hostApprovalPolicy: 'yolo' }).hostApprovalPolicy, 'ask')
  assert.equal(sanitizeEvent({ seq: 3, type: 'assistant/message', data: { message: { content: [] }, stream: [{ a: 1 }] } }).data.stream, undefined)
})

test('tool call helpers: parse args and derive command', () => {
  assert.deepEqual(parseToolArguments('{"command":"ls -la"}'), { command: 'ls -la' })
  assert.deepEqual(parseToolArguments('not json'), { _raw: 'not json' })
  assert.deepEqual(parseToolArguments({ a: 1 }), { a: 1 })
  assert.equal(commandOfToolCall('bash', { command: 'npm test' }), 'npm test')
  assert.equal(commandOfToolCall('bash', { command: ['git', 'status'] }), 'git status')
  assert.equal(commandOfToolCall('write_file', { path: 'a/b.md' }), 'a/b.md')
  assert.equal(commandOfToolCall('bash', { command: 'x'.repeat(900) }).length, 500)
  assert.equal(commandOfToolCall('bash', {}), undefined)
})

test('results index: rid, tool call correlation, files, summary, artifacts dedupe', () => {
  const events = [
    { seq: 1, type: 'user/message', time: 1, data: { content: [{ type: 'text', text: '写报告并测试' }] } },
    { seq: 2, type: 'tool/call', time: 2, data: { callId: 'c1', name: 'write_file', arguments: JSON.stringify({ path: 'docs/report.md', content: 'hi' }) } },
    { seq: 3, type: 'tool/result', time: 3, data: { message: { toolCallId: 'c1', content: [{ type: 'text', text: '已写入' }] }, meta: { exitCode: 0, durationMs: 12, files: ['docs/report.md'] } } },
    { seq: 4, type: 'tool/call', time: 4, data: { callId: 'c2', name: 'bash', arguments: '{"command":"npm test"}' } },
    { seq: 5, type: 'tool/result', time: 5, data: { message: { toolCallId: 'c2', isError: true, content: [{ type: 'text', text: 'line1\nline2\nline3' }] }, error: { reason: 'exit 1' }, meta: { exitCode: 1, durationMs: 40 } } },
    { seq: 6, type: 'tool/call', time: 6, data: { callId: 'c3', name: 'write_file', arguments: '{"path":"docs/report.md"}' } },
    { seq: 7, type: 'tool/result', time: 7, data: { message: { toolCallId: 'c3', content: [{ type: 'text', text: 'again' }] }, meta: { files: ['docs/report.md'], exitCode: 0 } } },
  ]
  const results = resultsForSession(events)
  assert.equal(results.length, 3)
  assert.equal(results[0].rid, 'r_3')
  assert.equal(results[0].tool, 'write_file')
  assert.equal(results[0].path, 'docs/report.md')
  assert.equal(results[0].title, 'write_file · docs/report.md')
  assert.equal(results[1].rid, 'r_5')
  assert.equal(results[1].isError, true)
  assert.equal(results[1].exitCode, 1)
  assert.equal(results[1].title, 'bash · npm test')
  assert.equal(results[1].size, Buffer.byteLength('line1\nline2\nline3'))

  const summary = publicResultSummary(results[1])
  assert.deepEqual(Object.keys(summary).sort(), ['createdSeq', 'durationMs', 'exitCode', 'isError', 'kind', 'mime', 'path', 'rid', 'size', 'title', 'tool'])

  const artifacts = artifactsFromEvents(events)
  // same path written twice -> deduped, newest first
  assert.equal(artifacts.length, 1)
  assert.equal(artifacts[0].path, 'docs/report.md')
  assert.equal(artifacts[0].title, 'report.md')
  assert.equal(artifacts[0].createdSeq, 7)
  assert.equal(artifacts[0].kind, 'file')
  assert.equal(artifacts[0].mime, 'text/markdown')
})

test('paginateText: offsets, limits, byte cap, eof, line numbers', () => {
  const text = Array.from({ length: 10 }, (_, i) => `line-${i + 1}`).join('\n')
  const p1 = paginateText(text, { offset: 0, limit: 4 })
  assert.equal(p1.lines.length, 4)
  assert.equal(p1.lines[0].n, 1)
  assert.equal(p1.lines[3].text, 'line-4')
  assert.equal(p1.nextOffset, 4)
  assert.equal(p1.totalLines, 10)
  assert.equal(p1.eof, false)
  assert.equal(p1.totalBytes, Buffer.byteLength(text))
  const p2 = paginateText(text, { offset: 8, limit: 10 })
  assert.equal(p2.lines.length, 2)
  assert.equal(p2.lines[0].n, 9)
  assert.equal(p2.eof, true)
  const p3 = paginateText(text, { offset: 999, limit: 3 })
  assert.equal(p3.lines.length, 1)
  assert.equal(p3.lines[0].n, 10)
  assert.equal(p3.eof, true)
  // byte cap forces fewer lines on huge content
  const huge = `${'x'.repeat(40_000)}\n${'y'.repeat(40_000)}`
  const p4 = paginateText(huge, { offset: 0, limit: 10 })
  assert.equal(p4.lines.length, 1)
  assert.equal(p4.eof, false)
  // empty text still yields one (empty) line
  const p5 = paginateText('', {})
  assert.equal(p5.totalLines, 1)
  assert.equal(p5.lines.length, 1)
  assert.equal(p5.eof, true)
})

test('resultContent + rawResultText', () => {
  const events = [
    { seq: 1, type: 'tool/call', time: 1, data: { callId: 'c', name: 'bash', arguments: '{"command":"echo"}' } },
    { seq: 2, type: 'tool/result', time: 2, data: { message: { toolCallId: 'c', content: [{ type: 'text', text: 'a\nb\nc' }] }, meta: { exitCode: 0, durationMs: 5 } } },
  ]
  const c = resultContent(events, 'r_2', { offset: 1, limit: 1 })
  assert.equal(c.rid, 'r_2')
  assert.equal(c.command, 'echo')
  assert.equal(c.page.lines[0].text, 'b')
  assert.equal(c.page.lines[0].n, 2)
  assert.throws(() => resultContent(events, 'r_404'), (e) => e.code === 'RESULT_NOT_FOUND' && e.status === 404)
  const raw = rawResultText(events, 'r_2')
  assert.equal(raw.text, 'a\nb\nc')
  assert.equal(raw.meta.tool, 'bash')
})

test('SessionCache: LRU bounds, putMany, sorted list', () => {
  const cache = new SessionCache({ maxEventsPerSession: 3, maxSessions: 2 })
  cache.put('a', { seq: 2, type: 'x' })
  cache.put('a', { seq: 1, type: 'x' })
  cache.put('a', { seq: 4, type: 'x' })
  cache.put('a', { seq: 3, type: 'x' })
  assert.deepEqual(cache.list('a').map(e => e.seq), [1, 3, 4])
  cache.putMany('b', [{ seq: 1 }, { seq: 2 }])
  cache.list('a')
  cache.put('c', { seq: 1 }) // evicts the least recently inserted session ('a')
  assert.equal(cache.has('a'), false)
  assert.equal(cache.has('b'), true)
  assert.equal(cache.has('c'), true)
})

test('deriveTitle + eventPreviewText + buildMarkdown', () => {
  const events = [
    { seq: 1, type: 'user/message', time: 1, data: { content: [{ type: 'text', text: '第一条消息\n第二行' }] } },
    { seq: 2, type: 'assistant/message', time: 2, data: { message: { content: [{ type: 'text', text: '回答内容' }, { type: 'tool-call', id: 'c1', name: 'bash', arguments: '{"command":"ls"}' }] } } },
    { seq: 3, type: 'tool/call', time: 3, data: { callId: 'c1', name: 'bash', arguments: '{"command":"ls -la"}' } },
    { seq: 4, type: 'tool/result', time: 4, data: { message: { toolCallId: 'c1', content: [{ type: 'text', text: 'file1\nfile2' }] }, meta: { exitCode: 0, durationMs: 8 } } },
  ]
  assert.equal(deriveTitle(events), '第一条消息')
  assert.equal(eventPreviewText(events[0]), '第一条消息\n第二行')
  const md = buildMarkdown(normalizeSession({ sessionId: 's1', title: '测试会话' }), events)
  assert.match(md, /# 测试会话/)
  assert.match(md, /第一条消息/)
  assert.match(md, /回答内容/)
  assert.match(md, /bash/)
  assert.match(md, /file1/)
})

test('util: clampInt, truncateText, random helpers', () => {
  assert.equal(clampInt('5', 1, 0, 10), 5)
  assert.equal(clampInt('50', 1, 0, 10), 10)
  assert.equal(clampInt('x', 3, 0, 10), 3)
  assert.equal(clampInt(undefined, 7, 0, 10), 7)
  assert.equal(truncateText('abcdef', 3), 'ab…')
  assert.equal(truncateText('abc', 3), 'abc')
  assert.match(randomCode(6), /^\d{6}$/)
  assert.ok(randomId('p_', 4).startsWith('p_'))
  assert.deepEqual(jsonSafe({ a: undefined, b: 2, c: () => 1, d: [undefined, 1] }), { b: 2, d: [null, 1] })
})

test('host bridge module loads (syntax/import sanity)', async () => {
  const mod = await import('../src/bridge/host.js')
  assert.equal(typeof mod.HostBridge, 'function')
  assert.equal(typeof mod.wrapHostError, 'function')
  const err = mod.wrapHostError({ code: 'session/agent-busy', message: 'busy' })
  assert.equal(err.status, 409)
  assert.equal(err.code, 'SESSION_BUSY')
  assert.equal(mod.wrapHostError(new Error('boom')).code, 'UPSTREAM_ERROR')
  const bridge = new mod.HostBridge({}, {})
  // no ctx: info still works, listSessions fails gracefully or returns empty
  assert.equal(bridge.info().mock, false)
  await bridge.stop?.()
})

test('host bridge exits an inherited HMR transaction before config-editor writes', async () => {
  const mod = await import('../src/bridge/host.js')
  const executing = new AsyncLocalStorage()
  const bridge = new mod.HostBridge({ hmr: { executing } }, {})
  let inside
  const outer = executing.run(true, async () => {
    // HTTP handlers launched by a plugin mounted inside HMR inherit `true`; configEditor.edit
    // would reject its own runExclusive as nested unless the bridge exits that context first.
    const result = await bridge._outsideInheritedHmr(async () => {
      inside = executing.getStore()
      await Promise.resolve()
      return 42
    })
    assert.equal(result, 42)
    return executing.getStore()
  })
  assert.equal(await outer, true, 'the caller HMR context is restored after the write')
  assert.equal(inside, undefined, 'the config write runs outside the inherited HMR transaction')

  const noHmr = new mod.HostBridge({}, {})
  assert.equal(await noHmr._outsideInheritedHmr(async () => 'ok'), 'ok')
})

test('host bridge sends history budget/cursor/turnWindow at the top level (DSH SessionPageRequest)', async () => {
  const mod = await import('../src/bridge/host.js')
  const requests = []
  const records = [
    { type: 'event', event: { seq: 200, type: 'turn/start', time: 1, data: { turn: 2 } } },
    { type: 'event', event: { seq: 207, type: 'user/message', time: 2, data: { role: 'user', content: [{ type: 'text', text: 'q' }] } } },
  ]
  const ctx = {
    sessionController: {
      async events(request, signal) {
        assert.equal(signal instanceof AbortSignal, true)
        requests.push(request)
        return { cursor: 210, hasMore: true, records }
      },
    },
  }
  const bridge = new mod.HostBridge(ctx, {})
  const hist = await bridge.history('sess-1', {
    maxMessages: 5000,
    beforeSeq: 210,
    turnWindow: { minMessages: 1, minTurns: 8 },
  })
  assert.deepEqual(requests[0], {
    address: { kind: 'session', sessionId: 'sess-1' },
    maxMessages: 5000,
    beforeSeq: 210,
    turnWindow: { minMessages: 1, minTurns: 8 },
  })
  assert.equal('maxMessages' in requests[0].address, false, 'budget must not be nested inside the address')
  assert.equal(hist.cursor, 210)
  assert.equal(hist.hasMore, true)
  assert.equal(hist.nextBeforeSeq, 200)
  assert.deepEqual(hist.events.map(e => e.seq), [200, 207])

  // Ordinary index/export reads stay bounded even though the gateway asks for maxMessages 5000.
  await bridge.history('sess-1', { maxMessages: 5000 })
  assert.equal(requests[1].maxMessages, 120)
  assert.equal(requests[1].turnWindow, undefined)
  assert.equal(requests[1].beforeSeq, undefined)
})


test('host bridge passes an AbortSignal to every signal-taking sessionController method', async () => {
  const mod = await import('../src/bridge/host.js')
  const seen = {}
  const requireSignal = (name) => (value) => {
    assert.equal(typeof value, 'object', `${name} must receive an AbortSignal`)
    assert.notEqual(value, null, `${name} signal must not be null`)
    assert.equal(typeof value.throwIfAborted, 'function', `${name} signal must be an AbortSignal`)
    seen[name] = value.aborted
  }
  const ctx = {
    sessionController: {
      // Mirrors the real host: `signal.throwIfAborted()` unguarded on entry.
      async prompt(request, signal) {
        requireSignal('prompt')(signal)
        signal.throwIfAborted()
        assert.equal(request.sessionId, 'sess-1')
        assert.deepEqual(request.content, [{ type: 'text', text: 'hi' }])
        assert.equal(request.mode, 'queue')
        return { accepted: true }
      },
      async list(request, signal) {
        requireSignal('list')(signal)
        return { items: [] }
      },
      async search(request, signal) {
        requireSignal('search')(signal)
        return { items: [], hasMore: false }
      },
      async events(request, signal) {
        requireSignal('events')(signal)
        return { records: [], hasMore: false }
      },
    },
  }
  const bridge = new mod.HostBridge(ctx, {})
  const res = await bridge.input('sess-1', { text: 'hi', requestId: 'req_1' })
  assert.deepEqual(res, { accepted: true })
  await bridge._loadSummaries()
  await bridge.searchSessions('x')
  await bridge.history('sess-1')
  assert.deepEqual(Object.keys(seen).sort(), ['events', 'list', 'prompt', 'search'])
  assert.ok(Object.values(seen).every(aborted => aborted === false))
})

test('host bridge resolves a live agent from sessionController.resolveAgent direct or wrapped', async () => {
  const mod = await import('../src/bridge/host.js')
  const agent = { session: { id: 'sess-1' }, inbox: {} }
  const commands = { list: () => [{ name: 'compact', description: 'compact context' }] }
  const direct = new mod.HostBridge({ sessionController: { resolveAgent: async () => agent }, commands }, {})
  assert.equal(await direct._agentFor('sess-1'), agent)
  assert.deepEqual(await direct.commands('sess-1'), [
    { name: 'compact', description: 'compact context', argHint: undefined, source: 'builtin' },
  ])
  const wrapped = new mod.HostBridge({ sessionController: { resolveAgent: async () => ({ agent }) }, commands }, {})
  assert.equal(await wrapped._agentFor('sess-1'), agent)
  const missing = new mod.HostBridge({ sessionController: { resolveAgent: async () => { throw new Error('session/not-found') } } }, {})
  assert.equal(await missing._agentFor('sess-x'), null)
})

test('getToken only honors query token when allowQuery is set', () => {
  const url = new URL('http://127.0.0.1/mobile-api/v1/files/stat?path=a&token=secret')
  assert.equal(getToken({ headers: {} }, url), '')
  assert.equal(getToken({ headers: {} }, url, { allowQuery: true }), 'secret')
  assert.equal(getToken({ headers: { authorization: 'Bearer abc' } }, url), 'abc')
  assert.equal(getToken({ headers: { 'x-mobile-token': 'xyz' } }, url), 'xyz')
  // header wins over query
  assert.equal(getToken({ headers: { authorization: 'Bearer abc' } }, url, { allowQuery: true }), 'abc')
})

test('redactUrl strips token and code query parameters', () => {
  assert.equal(redactUrl('/mobile-api/v1/files/raw?path=a%2Fb&token=secret123'), '/mobile-api/v1/files/raw?path=a%2Fb&token=***')
  assert.equal(redactUrl('/mobile-api/v1/pair/complete?code=ABCD&x=1'), '/mobile-api/v1/pair/complete?code=***&x=1')
  assert.equal(redactUrl('/mobile-api/v1/sessions'), '/mobile-api/v1/sessions')
  assert.equal(redactUrl(undefined), '')
})

test('modelSelectionFromHints reads the host projection {next,lastUsed} shapes', () => {
  // Real host projection: `next` wins (selection the next model step uses), then lastUsed.
  const next = { provider: 'opencodego', model: 'deepseek-v4.1-flash', reasoningEffort: 'high' }
  const lastUsed = { provider: 'deepseek-official', model: 'deepseek-flash' }
  assert.deepEqual(
    modelSelectionFromHints({ modelSelection: { next, lastUsed } }),
    { provider: 'opencodego', model: 'deepseek-v4.1-flash', reasoningEffort: 'high' },
  )
  assert.deepEqual(
    modelSelectionFromHints({ modelSelection: { next: null, lastUsed } }),
    { provider: 'deepseek-official', model: 'deepseek-flash' },
  )
  // Older shape {pending,lastUsed} and bare {provider,model} remain supported.
  assert.deepEqual(
    modelSelectionFromHints({ modelSelection: { pending: next, lastUsed: null } }),
    { provider: 'opencodego', model: 'deepseek-v4.1-flash', reasoningEffort: 'high' },
  )
  assert.deepEqual(modelSelectionFromHints({ modelSelection: next }), next)
  assert.equal(modelSelectionFromHints({}), undefined)
  assert.equal(modelSelectionFromHints({ modelSelection: { next: null, lastUsed: null } }), undefined)
  assert.equal(modelSelectionFromHints({ modelSelection: { next: { provider: '', model: 'x' } } }), undefined)
  assert.equal(modelSelectionFromHints(null), undefined)
})

test('withModelSelection patches the cached summary projection for GET /sessions/:id', () => {
  const summary = { sessionId: 's1', projections: { kind: 'sequenced', values: { modelSelection: { next: null, lastUsed: { provider: 'p1', model: 'old' } } } } }
  const patched = withModelSelection(summary, { provider: 'p2', model: 'new', reasoningEffort: 'high' })
  assert.notEqual(patched, summary)
  assert.equal(summary.projections.values.modelSelection.next, null)
  assert.deepEqual(patched.projections.values.modelSelection, { next: { provider: 'p2', model: 'new', reasoningEffort: 'high' }, lastUsed: { provider: 'p1', model: 'old' } })
  assert.deepEqual(patched.projections.values.modelSelection.next, modelSelectionFromHints(patched.projections.values))
  assert.deepEqual(withModelSelection({ sessionId: 's2' }, { provider: 'p2', model: 'new' }).projections.values.modelSelection.next, { provider: 'p2', model: 'new' })
  const bad = { sessionId: 's3' }
  assert.equal(withModelSelection(bad, null), bad)
  assert.equal(withModelSelection(bad, { provider: '', model: 'x' }), bad)
})

test('harness-injected user/message context is identified and stripped', () => {
  const reminder = {
    seq: 1, type: 'user/message', time: 1,
    data: {
      content: [{ type: 'text', text: '<system-reminder>\nTime sampled while preparing turn 22, step 1: 2026-12-17T14:57:55+08:00[Asia/Shanghai]\nElapsed since the preceding model-visible message: 3h 33m 38s.\n</system-reminder>' }],
      source: { kind: 'time-context', form: 'snapshot', sections: [{ name: 'time-context' }] },
    },
  }
  const real = { seq: 2, type: 'user/message', time: 2, data: { content: [{ type: 'text', text: '帮我写一份报告' }], source: { kind: 'user' } } }
  const legacy = { seq: 3, type: 'user/message', time: 3, data: { content: [{ type: 'text', text: '旧格式消息' }] } }
  const mixed = { seq: 4, type: 'user/message', time: 4, data: { content: [{ type: 'text', text: '真正的问题\n<system-reminder>\nskills…\n</system-reminder>' }], source: { kind: 'user' } } }
  const reply = { seq: 5, type: 'user/message', time: 5, data: { content: [{ type: 'text', text: '选择 A' }], source: { kind: 'user-question-reply', callId: 'c1', outcome: 'answered' } } }

  // Every non-user source kind from the host's MessageSourceMap is model-facing context.
  const systemKinds = ['time-context', 'runtime-context', 'skill-catalog', 'ptc-mode', 'model-selection', 'tool-jobs', 'subagent-settled', 'compact-checkpoint', 'goal', 'tool-goal', 'cua-activity', 'agent-instructions', 'agent-message', 'retry', 'user-approval', 'schedule', 'im', 'webhook', 'todo-reminder', 'plan-mode']
  for (const kind of systemKinds) {
    const ev = { seq: 9, type: 'user/message', data: { content: [{ type: 'text', text: 'context payload' }], source: { kind } } }
    assert.equal(isUserAuthoredMessage(ev), false, `${kind} is not user-authored`)
    assert.equal(isSystemInjectedUserMessage(ev), true, `${kind} is injected context`)
    assert.equal(eventPreviewText(ev), '')
  }
  assert.equal(isUserAuthoredMessage(real), true)
  assert.equal(isSystemInjectedUserMessage(real), false)
  assert.equal(isUserAuthoredMessage(reply), true)
  assert.equal(isSystemInjectedUserMessage(reply), false)
  // Events without source info (older hosts / fixtures) stay visible as user messages.
  assert.equal(isUserAuthoredMessage(legacy), true)
  assert.equal(isSystemInjectedUserMessage(legacy), false)
  // A reminder wrapper is hidden even when no source is present.
  assert.equal(isSystemInjectedUserMessage({ seq: 6, type: 'user/message', data: { content: [{ type: 'text', text: '<system-reminder>only context</system-reminder>' }] } }), true)
  // Mixed text keeps the user's words and strips the reminder block.
  assert.equal(stripSystemReminders('<system-reminder>ctx</system-reminder>\n真正输入\n<system-reminder>more</system-reminder>'), '真正输入')
  assert.equal(sanitizeEvent(mixed).data.content[0].text, '真正的问题')

  // Titles, previews and Markdown export only use real user input.
  const events = [reminder, real, mixed]
  assert.equal(deriveTitle(events), '帮我写一份报告')
  assert.equal(eventPreviewText(real), '帮我写一份报告')
  const md = buildMarkdown(normalizeSession({ sessionId: 's1', title: '测试会话' }), events)
  assert.ok(!md.includes('system-reminder'))
  assert.ok(!md.includes('Time sampled'))
  assert.equal((md.match(/## 用户/g) || []).length, 2)
  assert.match(md, /真正的问题/)
})

test('host bridge: registry fallback keeps workspace ids/membership, late workspaceController attaches follow', async () => {
  const mod = await import('../src/bridge/host.js')
  const handlers = new Map()
  const ctx = {
    on(name, cb) {
      if (!handlers.has(name)) handlers.set(name, [])
      handlers.get(name).push(cb)
    },
    workspaceRegistry: {
      list: () => [{
        id: 'ws-entity', path: '/repo/a', title: 'a',
        updatedAt: '2026-12-20T10:00:00.000Z', sessionIds: ['s1'],
      }],
    },
  }
  const bridge = new mod.HostBridge(ctx, {})
  let changes = 0
  bridge.setCallbacks({ onWorkspacesChanged: () => { changes += 1 } })
  await bridge.init()
  try {
    // The registry entity exposes `id` (not `workspaceId`): it must be normalized, not dropped.
    const before = await bridge.workspaces()
    assert.equal(before.length, 1)
    assert.equal(before[0].workspaceId, 'ws-entity')
    assert.deepEqual(before[0].sessionIds, ['s1'])
    assert.equal(typeof before[0].updatedAt, 'number')
    assert.equal(bridge._workspaceIdOf('s1'), 'ws-entity')

    // workspaceController mounts after init: the internal/service event starts follow.
    let followCalls = 0
    ctx.workspaceController = {
      async *follow(signal) {
        followCalls += 1
        yield {
          type: 'baseline',
          value: {
            items: [{ workspaceId: 'ws-view', path: '/repo/b', title: 'b', updatedAt: '2026-12-20T11:00:00.000Z', sessionIds: ['s2'] }],
            archivedSessionIds: [], pinnedSessionIds: [],
          },
        }
        yield { type: 'upsert', workspace: { id: 'ws-upsert', path: '/repo/c', title: 'c', updatedAt: '2026-12-20T12:00:00.000Z', sessionIds: ['s3'] } }
        await new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }))
      },
    }
    for (const cb of handlers.get('internal/service') ?? []) cb('workspaceController')
    const deadline = Date.now() + 2000
    while (changes < 2 && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 5))
    assert.ok(followCalls >= 1, 'follow stream must start when the service mounts late')
    assert.ok(changes >= 2, 'baseline + upsert must notify the gateway for broadcasting')
    const after = await bridge.workspaces()
    assert.deepEqual(after.map(w => w.workspaceId), ['ws-view', 'ws-upsert'])
    assert.deepEqual(after[1].sessionIds, ['s3'], 'id-based upsert views are normalized too')
    assert.equal(bridge._workspaceIdOf('s3'), 'ws-upsert')
  } finally {
    bridge.stop()
  }
})

test('host bridge relays workspaceChanges summary/diff by event seq and file index', async () => {
  const mod = await import('../src/bridge/host.js')
  const calls = []
  const ctx = {
    workspaceChanges: {
      summary(sessionId, seq) { calls.push(['summary', sessionId, seq]); return { turn: 2, cwd: '/repo', files: [{ path: 'a.ts', display: 'a.ts', added: 3, deleted: 1 }], total: 1, added: 3, deleted: 1 } },
      async diff(sessionId, seq, index, signal) { calls.push(['diff', sessionId, seq, index, typeof signal?.throwIfAborted]); return { kind: 'text', path: 'a.ts', display: 'a.ts', before: true, after: true, hunks: [], coarse: false } },
    },
  }
  const bridge = new mod.HostBridge(ctx, {})
  const summary = await bridge.workspaceChangeSummary('sess-1', 77)
  assert.equal(summary.turn, 2)
  assert.equal(summary.files[0].path, 'a.ts')
  const diff = await bridge.workspaceChangeDiff('sess-1', 77, 0)
  assert.equal(diff.kind, 'text')
  assert.deepEqual(calls, [['summary', 'sess-1', 77], ['diff', 'sess-1', 77, 0, 'function']])

  const missing = new mod.HostBridge({}, {})
  assert.equal(await missing.workspaceChangeSummary('sess-1', 77), null)
  assert.equal(await missing.workspaceChangeDiff('sess-1', 77, 0), null)
})

test('host bridge prompt carries inline image + uploaded file receipt; schedule create/edit use host request shapes', async () => {
  const mod = await import('../src/bridge/host.js')
  let promptRequest = null
  let uploaded = null
  let scheduleReq = null
  let editReq = null
  const agent = { session: { id: 'sess-1' } }
  const ctx = {
    agents: { get: id => (id === 'sess-1' ? agent : undefined) },
    fileUploads: {
      async upload(a, payload) {
        assert.equal(a, agent)
        uploaded = payload
        return { receiptId: 'rcpt_1' }
      },
    },
    sessionController: {
      async prompt(request, signal) {
        assert.equal(signal instanceof AbortSignal, true)
        promptRequest = request
        return { accepted: true }
      },
    },
    schedule: {
      async create(req, actor, signal) {
        assert.equal(actor, undefined)
        assert.equal(signal instanceof AbortSignal, true)
        scheduleReq = req
        return { id: 'sch_1', ...req, status: 'active' }
      },
      async edit(req, actor, signal) {
        assert.equal(signal instanceof AbortSignal, true)
        editReq = req
        return { id: 'sch_1', title: 'edited', status: 'paused' }
      },
    },
  }
  const bridge = new mod.HostBridge(ctx, {})
  const png = Buffer.from('iVBORw0KGgo=', 'base64').toString('base64')
  await bridge.input('sess-1', {
    text: '看看附件',
    mode: 'queue',
    requestId: 'req_1',
    attachments: [
      { kind: 'image', name: 'a.png', mimeType: 'image/png', data: png },
      { kind: 'file', name: 'b.txt', mimeType: 'text/plain', data: Buffer.from('hello').toString('base64') },
    ],
  })
  assert.deepEqual(promptRequest.content.map(c => c.type), ['text', 'image', 'file'])
  assert.equal(promptRequest.content[1].mediaType, 'image/png')
  assert.equal(promptRequest.content[1].data, png)
  assert.equal(promptRequest.content[1].name, 'a.png')
  assert.equal(promptRequest.content[2].receiptId, 'rcpt_1')
  assert.equal(uploaded.name, 'b.txt')
  assert.equal(Buffer.from(uploaded.data, 'base64').toString(), 'hello')

  const created = await bridge.createSchedule({
    title: '每日总结',
    prompt: '总结今天',
    timing: { kind: 'daily', daily: { time: '09:00:00', time_zone: 'Asia/Shanghai' } },
    target: { kind: 'new', create: { cwd: '/tmp/x' } },
  })
  assert.equal(created.ok, true)
  assert.equal(scheduleReq.title, '每日总结')
  assert.equal(scheduleReq.timing.daily.time, '09:00:00')
  assert.deepEqual(scheduleReq.target, { kind: 'new', create: { cwd: '/tmp/x' } })
  const patched = await bridge.updateSchedule('sch_1', {
    title: 'edited', prompt: '每五分钟', timing: { kind: 'every', every_seconds: 300 }, active: false, expectedUpdatedAt: '2026-01-01T00:00:00Z',
  }, '2026-01-01T00:00:00Z')
  assert.equal(patched.schedule.title, 'edited')
  assert.deepEqual(editReq, {
    id: 'sch_1', action: 'update',
    patch: { title: 'edited', prompt: '每五分钟', timing: { kind: 'every', every_seconds: 300 }, active: false },
    expectedUpdatedAt: '2026-01-01T00:00:00Z',
  })
})

test('question broker: recommended suffix is display-only and normalized on submit; recommended-only labels are accepted', async () => {
  const { QuestionBroker, canonicalOptionLabel } = await import('../src/questions.js')
  assert.equal(canonicalOptionLabel('A 稳健方案 (Recommended)'), 'A 稳健方案')
  assert.equal(canonicalOptionLabel('B 快速方案（推荐）'), 'B 快速方案')
  assert.equal(canonicalOptionLabel('C 普通方案'), 'C 普通方案')
  const broker = new QuestionBroker({ hub: null, logger: null })
  const questions = [{
    id: 'pick', question: '选哪个？', multiSelect: false,
    options: [{ label: 'A 稳健方案 (Recommended)' }, { label: 'B 快速方案' }],
  }]
  // Older clients may submit the raw label; canonical clients submit the stripped label.
  const p1 = broker.ask('sess-suffix', questions)
  const q1 = broker.listPending('sess-suffix')[0]
  await broker.answer(q1.qid, [{ id: 'pick', selected: ['A 稳健方案 (Recommended)'] }], 'sess-suffix')
  assert.deepEqual((await p1).answer, { answers: [{ id: 'pick', selected: ['A 稳健方案'] }] })
  const p2 = broker.ask('sess-suffix', questions)
  const q2 = broker.listPending('sess-suffix')[0]
  await broker.answer(q2.qid, [{ id: 'pick', selected: ['A 稳健方案'] }], 'sess-suffix')
  assert.deepEqual((await p2).answer, { answers: [{ id: 'pick', selected: ['A 稳健方案'] }] })
  // A multi-select keeps selections alongside custom text; single-select custom overrides.
  const multi = [{ id: 'm', question: '多选', multiSelect: true, options: [{ label: '甲 (Recommended)' }, { label: '乙' }] }]
  const p3 = broker.ask('sess-suffix', multi)
  const q3 = broker.listPending('sess-suffix')[0]
  await broker.answer(q3.qid, [{ id: 'm', selected: ['甲 (Recommended)', '乙'], custom: '补充' }], 'sess-suffix')
  assert.deepEqual((await p3).answer, { answers: [{ id: 'm', selected: ['甲', '乙'], custom: '补充' }] })
})

test('question broker: single-select custom overrides selection, empty answer skips, schedule validation maps to 400', async () => {
  const { QuestionBroker } = await import('../src/questions.js')
  const { wrapHostError } = await import('../src/bridge/host.js')
  const broker = new QuestionBroker({ hub: null, logger: null })

  // Single-select with custom: DSH semantics say custom replaces selected.
  const p1 = broker.ask('sess-1', [{ id: 'q', question: 'q?', options: [{ label: 'A' }, { label: 'B' }], multiSelect: false }])
  const q1 = broker.listPending('sess-1')[0]
  broker.answer(q1.qid, [{ id: 'q', selected: ['A'], custom: ' 说说修改建议 ' }], 'sess-1')
  const a1 = await p1
  assert.deepEqual(a1.answer, { answers: [{ id: 'q', selected: [], custom: '说说修改建议' }] })

  // Explicit skip (selected [] and no custom) is a valid answer, not a 400.
  const p2 = broker.ask('sess-1', [{ id: 'q', question: 'q?', options: [{ label: 'A' }], multiSelect: false }])
  const q2 = broker.listPending('sess-1')[0]
  broker.answer(q2.qid, [{ id: 'q', selected: [] }], 'sess-1')
  const a2 = await p2
  assert.deepEqual(a2.answer, { answers: [{ id: 'q', selected: [] }] })

  const err = wrapHostError(Object.assign(new Error('bad cron'), { code: 'invalid_rule' }))
  assert.equal(err.status, 400)
  assert.equal(err.code, 'SCHEDULE_INPUT_INVALID')
  assert.deepEqual(err.details, { reason: 'invalid_rule' })
  const att = wrapHostError(Object.assign(new Error('model cannot see images'), { code: 'session/attachment-invalid' }))
  assert.equal(att.status, 400)
  assert.equal(att.code, 'ATTACHMENT_INVALID')
})
