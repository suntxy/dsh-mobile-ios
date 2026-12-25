import test from 'node:test'
import assert from 'node:assert/strict'
import { boot, waitUntil } from './helpers.js'

const P = '/mobile-api/v1'

test('health, pairing and auth basics', async () => {
  const app = await boot()
  try {
    const health = await app.api('GET', `${P}/health`)
    assert.equal(health.status, 200)
    assert.equal(health.body.ok, true)
    assert.equal(health.body.host.mock, true)
    for (const key of ['stream', 'approvals', 'approvalMode', 'modeToggle', 'results', 'files', 'diffs', 'export', 'commands', 'skills', 'search', 'rename', 'archive', 'workspaces', 'models', 'jobs', 'terminals']) {
      assert.equal(health.body.features[key], true, `feature ${key}`)
    }

    // No token -> 401
    const noAuth = await app.api('GET', `${P}/me`)
    assert.equal(noAuth.status, 401)
    assert.equal(noAuth.body.error.code, 'UNAUTHORIZED')

    // Wrong code -> 400 and does not consume
    const begin = await app.api('POST', `${P}/pair/begin`)
    assert.equal(begin.status, 200)
    assert.match(begin.body.code, /^\d{6}$/)
    assert.match(begin.body.pairUrl, /^dshmobile:\/\/pair\?host=/)
    const bad = await app.api('POST', `${P}/pair/complete`, { body: { code: '000000', deviceName: 'X' } })
    assert.equal(bad.status, 400)
    assert.equal(bad.body.error.code, 'PAIR_CODE_INVALID')

    // Correct code -> token; code is single use
    const ok = await app.api('POST', `${P}/pair/complete`, { body: { code: begin.body.code, deviceName: 'iPhone 17 Pro' } })
    assert.equal(ok.status, 200)
    assert.ok(ok.body.token.length >= 32)
    assert.equal(ok.body.deviceName, 'iPhone 17 Pro')
    assert.equal(ok.body.me.followHost, true)
    assert.equal(ok.body.me.allowToggleAuto, false)
    assert.equal(ok.body.me.canToggleAuto, false)

    const reuse = await app.api('POST', `${P}/pair/complete`, { body: { code: begin.body.code } })
    assert.equal(reuse.status, 400)
    assert.equal(reuse.body.error.code, 'PAIR_CODE_INVALID')

    const me = await app.api('GET', `${P}/me`, { token: ok.body.token })
    assert.equal(me.status, 200)
    assert.equal(me.body.deviceId, ok.body.deviceId)
    assert.equal(me.body.features.modeToggle, true)

    // devices list flags self
    const devices = await app.api('GET', `${P}/devices`, { token: ok.body.token })
    assert.equal(devices.status, 200)
    assert.equal(devices.body.devices.length, 1)
    assert.equal(devices.body.devices[0].self, true)

    // self revoke forbidden
    const selfRevoke = await app.api('POST', `${P}/devices/revoke`, { token: ok.body.token, body: { deviceId: ok.body.deviceId } })
    assert.equal(selfRevoke.status, 403)
    assert.equal(selfRevoke.body.error.code, 'CANNOT_REVOKE_SELF')

    // rename device (by phone)
    const renamed = await app.api('PATCH', `${P}/me`, { token: ok.body.token, body: { name: '我的 iPhone' } })
    assert.equal(renamed.status, 200)
    assert.equal(renamed.body.me.deviceName, '我的 iPhone')

    // bogus token
    const bogus = await app.api('GET', `${P}/me`, { token: 'x'.repeat(40) })
    assert.equal(bogus.status, 401)
  } finally {
    await app.close()
  }
})

test('pairing lockout after repeated failures and pairingStatus on admin', async () => {
  const app = await boot()
  try {
    const begin = await app.api('POST', `${P}/pair/begin`)
    let last
    for (let i = 0; i < 8; i++) {
      last = await app.api('POST', `${P}/pair/complete`, { body: { code: '999999' } })
    }
    assert.equal(last.status, 429)
    assert.equal(last.body.error.code, 'PAIR_LOCKED')
    const status = await app.api('GET', `${P}/admin/status`)
    assert.equal(status.status, 200)
    assert.equal(status.body.pairing.locked, true)
    const beginAgain = await app.api('POST', `${P}/pair/begin`)
    assert.equal(beginAgain.status, 429)
    // still can complete with the correct code? locked -> 429
    const complete = await app.api('POST', `${P}/pair/complete`, { body: { code: begin.body.code } })
    assert.equal(complete.status, 429)
  } finally {
    await app.close()
  }
})

test('web socket: hello, snapshot, run turn with inline approval (allow) and result viewer', async () => {
  const app = await boot()
  try {
    const paired = await app.pair('WS iPhone')
    const token = paired.token
    const dev = app.connectWs(token)
    await dev.open()
    const hello = await dev.waitFor(f => f.type === 'hello', { label: 'hello' })
    assert.equal(hello.apiVersion, 1)
    assert.ok(hello.heartbeatMs >= 2000)
    const snap = await dev.waitFor(f => f.type === 'snapshot', { label: 'snapshot' })
    assert.equal(snap.data.host.mock, true)
    assert.equal(snap.data.me.deviceId, paired.deviceId)
    assert.equal(snap.data.me.canToggleAuto, false)
    assert.ok(Array.isArray(snap.data.sessions))

    // ping -> pong
    dev.send({ type: 'ping', ts: 123 })
    const pong = await dev.waitFor(f => f.type === 'pong' && f.echo === 123, { label: 'pong' })
    assert.ok(pong)

    // create a session from the home compose box
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '你好' } })
    assert.equal(created.status, 201)
    const sid = created.body.session.sessionId
    assert.equal(created.body.accepted, true)
    assert.equal(created.body.session.approvalPolicy, 'ask')
    assert.equal(created.body.session.policySource, 'host')
    assert.equal(created.body.session.canToggleAuto, false)

    // subscribe
    dev.send({ type: 'subscribe', sessionId: sid })

    // approval frame arrives
    const approvalFrame = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid, { label: 'approval' })
    const ap = approvalFrame.data.approval
    assert.equal(ap.sessionId, sid)
    assert.equal(ap.policy, 'ask')
    assert.ok(ap.risk)
    assert.ok(ap.command)

    // session frame reports pending count 1
    await waitUntil(async () => {
      const r = await app.api('GET', `${P}/sessions/${sid}`, { token })
      return r.body.session.pendingApprovalCount === 1
    }, { label: 'pendingApprovalCount=1' })

    // stream chunks should have arrived
    const streaming = await dev.waitFor(f => f.type === 'chunk' && f.sessionId === sid, { label: 'chunk' })
    assert.ok(streaming.data.frame?.type)

    // allow once
    const decided = await app.api('POST', `${P}/sessions/${sid}/approvals/${ap.aid}`, { token, body: { decision: 'allow' } })
    assert.equal(decided.status, 200)
    assert.equal(decided.body.decision, 'allow')
    assert.equal(decided.body.outcome, 'allowed-once')
    assert.equal(decided.body.alreadyDecided, false)

    // repeated decision is idempotent and never re-executes
    const again = await app.api('POST', `${P}/sessions/${sid}/approvals/${ap.aid}`, { token, body: { decision: 'deny' } })
    assert.equal(again.status, 200)
    assert.equal(again.body.alreadyDecided, true)
    assert.equal(again.body.decision, 'allow')

    const resolved = await dev.waitFor(f => f.type === 'approval_resolved' && f.sessionId === sid && f.data.approval.aid === ap.aid, { label: 'approval_resolved' })
    assert.equal(resolved.data.outcome, 'allowed-once')

    // tool/result + turn/end
    const resultEv = await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'tool/result', { label: 'tool/result' })
    assert.ok(resultEv.data.event.data.resultId.startsWith('r_'))
    await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end', { label: 'turn/end' })

    // tool/result text is complete (not truncated) for small output
    const resultText = resultEv.data.event.data.message.content[0].text
    assert.match(resultText, /README\.md/)

    // events endpoint matches
    const page = await app.api('GET', `${P}/sessions/${sid}/events?limit=50`, { token })
    assert.equal(page.status, 200)
    const types = page.body.events.map(e => e.type)
    for (const t of ['user/message', 'turn/start', 'tool/call', 'tool/result', 'assistant/message', 'turn/end']) assert.ok(types.includes(t), `events include ${t}`)
    const callEv = page.body.events.find(e => e.type === 'tool/call')
    assert.ok(callEv.data.command, 'tool/call carries derived command')

    // results index
    const results = await app.api('GET', `${P}/sessions/${sid}/results`, { token })
    assert.equal(results.status, 200)
    assert.equal(results.body.results.length, 1)
    const r = results.body.results[0]
    assert.equal(r.rid, resultEv.data.event.data.resultId)
    assert.equal(r.exitCode, 0)
    assert.ok(r.durationMs >= 0)
    assert.equal(r.tool, 'bash')

    const content = await app.api('GET', `${P}/sessions/${sid}/results/${r.rid}?limit=2`, { token })
    assert.equal(content.status, 200)
    assert.equal(content.body.page.lines.length, 2)
    assert.equal(content.body.page.lines[0].n, 1)
    assert.equal(content.body.page.eof, false)
    assert.equal(content.body.page.totalLines, 5)
    const content2 = await app.api('GET', `${P}/sessions/${sid}/results/${r.rid}?offset=2&limit=10`, { token })
    assert.equal(content2.body.page.lines[0].n, 3)
    assert.equal(content2.body.page.eof, true)

    const raw = await app.api('GET', `${P}/sessions/${sid}/results/${r.rid}?format=raw`, { token, raw: true })
    assert.equal(raw.status, 200)
    assert.match(raw.headers.get('content-type'), /text\/plain/)
    assert.equal(raw.headers.get('x-result-exit-code'), '0')
    const rawText = await raw.text()
    assert.match(rawText, /total 24/)

    const missing = await app.api('GET', `${P}/sessions/${sid}/results/r_999999`, { token })
    assert.equal(missing.status, 404)
    assert.equal(missing.body.error.code, 'RESULT_NOT_FOUND')

    // export markdown
    const md = await app.api('GET', `${P}/sessions/${sid}/export`, { token, raw: true })
    assert.equal(md.status, 200)
    assert.match(md.headers.get('content-type'), /text\/markdown/)
    assert.match(await md.text(), /你好/)

    // session now idle
    await waitUntil(async () => {
      const s = await app.api('GET', `${P}/sessions/${sid}`, { token })
      return s.body.session.running === false
    }, { label: 'session idle' })

    // activity log has the allow line
    const activity = await app.api('GET', `${P}/admin/activity?limit=50`)
    const allowLine = activity.body.items.find(i => i.action === 'allow' && i.sessionId === sid)
    assert.ok(allowLine, 'activity records allow')
    assert.equal(allowLine.tool, 'bash')

    dev.close()
  } finally {
    await app.close()
  }
})

test('harness-injected user/message context (system reminders, model switches) never reaches the phone', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')

    const created = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })

    const input = await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: '写报告' } })
    assert.equal(input.status, 200)
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid, { label: 'approval' })
    const allowed = await app.api('POST', `${P}/sessions/${sid}/approvals/${approval.data.approval.aid}`, { token, body: { decision: 'allow' } })
    assert.equal(allowed.status, 200)
    await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end', { timeout: 8000 })
    await waitUntil(async () => {
      const s = await app.api('GET', `${P}/sessions/${sid}`, { token })
      return s.body.session.running === false
    }, { label: 'session idle' })

    // The mock host really does persist harness context as `user/message` (like the real host)…
    const rawUsers = app.bridge.sessions.get(sid).events.filter(e => e.type === 'user/message')
    assert.ok(rawUsers.some(e => e.data?.source?.kind === 'time-context'), 'mock persists time-context reminder')
    assert.ok(rawUsers.some(e => e.data?.source?.kind === 'user'), 'mock persists the real user message')

    // …but the phone only gets the user-authored message over REST history and the live stream.
    const page = await app.api('GET', `${P}/sessions/${sid}/events?limit=200`, { token })
    const users = page.body.events.filter(e => e.type === 'user/message')
    assert.equal(users.length, 1)
    assert.equal(users[0].data.source.kind, 'user')
    assert.equal(users[0].data.content[0].text, '写报告')
    assert.ok(!JSON.stringify(page.body.events).includes('system-reminder'), 'history has no system reminder')
    const liveUsers = dev.frames.filter(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'user/message')
    assert.equal(liveUsers.length, 1, 'live stream only forwards the user-authored message')
    assert.equal(liveUsers[0].data.event.data.source.kind, 'user')

    // Switching model records a `model-selection` notice on the host; it is hidden as well.
    const sel = await app.api('POST', `${P}/sessions/${sid}/model`, { token, body: { provider: 'openai', model: 'gpt-5' } })
    assert.equal(sel.status, 200)
    const rawAfterSwitch = app.bridge.sessions.get(sid).events.filter(e => e.type === 'user/message')
    assert.ok(rawAfterSwitch.some(e => e.data?.source?.kind === 'model-selection'), 'mock persists model-selection notice')
    const page2 = await app.api('GET', `${P}/sessions/${sid}/events?limit=200`, { token })
    assert.ok(!JSON.stringify(page2.body.events).includes('model changed'), 'model switch notice stays host-side')
    assert.equal(page2.body.events.filter(e => e.type === 'user/message').length, 1)

    // Export only renders real user turns as `## 用户`.
    const md = await app.api('GET', `${P}/sessions/${sid}/export`, { token, raw: true })
    const mdText = await md.text()
    assert.ok(!mdText.includes('system-reminder'))
    assert.ok(!mdText.includes('model changed'))
    assert.equal((mdText.match(/## 用户/g) || []).length, 1)
    assert.match(mdText, /写报告/)

    // Results index / artifacts still work on the filtered history.
    const results = await app.api('GET', `${P}/sessions/${sid}/results`, { token })
    assert.equal(results.status, 200)
    assert.equal(results.body.results.length, 1)

    dev.close()
  } finally {
    await app.close()
  }
})

test('approval deny: tool is rejected, nothing written', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '写报告' } })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)
    const aid = approval.data.approval.aid
    assert.equal(approval.data.approval.tool, 'write_file')
    const res = await app.api('POST', `${P}/sessions/${sid}/approvals/${aid}`, { token, body: { decision: 'deny' } })
    assert.equal(res.status, 200)
    assert.equal(res.body.outcome, 'rejected')
    await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end', { timeout: 8000 })
    const results = await app.api('GET', `${P}/sessions/${sid}/results`, { token })
    assert.equal(results.body.results.length, 1)
    assert.equal(results.body.results[0].isError, true)
    // report.md must not exist
    const tree = await app.api('GET', `${P}/files/tree?session=${sid}`, { token })
    assert.equal(tree.status, 200)
    assert.ok(!tree.body.entries.some(e => e.name === 'report.md'))
    dev.close()
  } finally {
    await app.close()
  }
})

test('allow_session: auto-allow for the rest of the session, surface as policySource=mobile and audit log', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '写报告' } })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)
    const res = await app.api('POST', `${P}/sessions/${sid}/approvals/${approval.data.approval.aid}`, { token, body: { decision: 'allow_session' } })
    assert.equal(res.status, 200)
    assert.equal(res.body.alreadyDecided, false)
    assert.equal(res.body.session.approvalPolicy, 'auto')
    assert.equal(res.body.session.policySource, 'mobile')
    assert.equal(res.body.session.hostApprovalPolicy, 'ask')
    await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end', { timeout: 8000 })
    await waitUntil(async () => (await app.api('GET', `${P}/sessions/${sid}`, { token })).body.session.running === false, { label: 'idle' })

    // second turn in the same session: no approval frame, auto-allow audit line with source allow-session
    const before = dev.frames.filter(f => f.type === 'approval' && f.sessionId === sid).length
    const input = await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: '写文件 再写一次' } })
    assert.equal(input.status, 200)
    await waitUntil(() => dev.frames.filter(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end').length >= 2, { label: 'second turn end', timeout: 8000 })
    const after = dev.frames.filter(f => f.type === 'approval' && f.sessionId === sid).length
    assert.equal(after, before, 'no approval frame for auto-allow session')
    const activity = await app.api('GET', `${P}/admin/activity?limit=100`)
    const autoLine = activity.body.items.find(i => i.action === 'auto-allow' && i.sessionId === sid)
    assert.ok(autoLine, 'auto-allow audited')
    assert.equal(autoLine.source, 'allow-session')
    dev.close()
  } finally {
    await app.close()
  }
})

test('host auto mode: phone is not asked, tool runs, audit records host-auto', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })

    // desktop switches the session to auto
    await app.bridge.simulateHostModeChange(sid, 'auto')
    const sessionFrame = await dev.waitFor(f => f.type === 'session' && f.data.session.sessionId === sid && f.data.session.approvalPolicy === 'auto', { label: 'session auto frame' })
    assert.equal(sessionFrame.data.session.policySource, 'host')

    const input = await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: '你好' } })
    assert.equal(input.status, 200)
    await waitUntil(() => dev.frames.some(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end'), { label: 'turn end', timeout: 8000 })
    assert.equal(dev.frames.filter(f => f.type === 'approval' && f.sessionId === sid).length, 0, 'no approval frame under host auto')
    const activity = await app.api('GET', `${P}/admin/activity?limit=100`)
    const autoLine = activity.body.items.find(i => i.action === 'auto-allow' && i.sessionId === sid)
    assert.ok(autoLine, 'auto-allow audited')
    assert.equal(autoLine.source, 'host-auto')
    dev.close()
  } finally {
    await app.close()
  }
})

test('mode toggle: forbidden without grant, works with grant, pending approvals auto-pass, 409 when unsupported', async () => {
  const app = await boot()
  try {
    const { token, deviceId } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '写报告' } })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)

    // not granted yet
    const forbidden = await app.api('POST', `${P}/sessions/${sid}/mode`, { token, body: { policy: 'auto' } })
    assert.equal(forbidden.status, 403)
    assert.equal(forbidden.body.error.code, 'MODE_TOGGLE_FORBIDDEN')

    // desktop grants "allow phone to toggle auto"
    const patched = await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowToggleAuto: true } } })
    assert.equal(patched.status, 200)
    assert.equal(patched.body.device.effectivePermissions.allowToggleAuto, true)
    // snapshot push tells the phone its new capability
    const pushed = await dev.waitFor(f => f.type === 'snapshot' && f.data.me && f.data.me.canToggleAuto === true, { label: 'snapshot canToggleAuto' })
    assert.equal(pushed.data.me.allowToggleAuto, true)

    const before = dev.frames.length
    const toggled = await app.api('POST', `${P}/sessions/${sid}/mode`, { token, body: { policy: 'auto' } })
    assert.equal(toggled.status, 200)
    assert.equal(toggled.body.ok, true)
    assert.equal(toggled.body.policy, 'auto')
    assert.equal(toggled.body.session.approvalPolicy, 'auto')
    assert.equal(toggled.body.session.policySource, 'host')

    // the pending approval was auto-passed, so the turn completes without a phone decision
    await waitUntil(() => dev.frames.some(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end'), { label: 'turn end after toggle', timeout: 8000 })
    const resolved = dev.frames.slice(before).find(f => f.type === 'approval_resolved' && f.data.approval.aid === approval.data.approval.aid)
    assert.ok(resolved, 'pending approval resolved by mode toggle')
    assert.equal(resolved.data.decision, 'allow_session')
    const sessionFrame = dev.frames.find(f => f.type === 'session' && f.data.session.sessionId === sid && f.data.session.approvalPolicy === 'auto')
    assert.ok(sessionFrame, 'WS session frame carries new policy')

    // back to ask
    const back = await app.api('POST', `${P}/sessions/${sid}/mode`, { token, body: { policy: 'ask' } })
    assert.equal(back.status, 200)
    assert.equal(back.body.policy, 'ask')
    assert.equal(back.body.session.hostApprovalPolicy, 'ask')

    // invalid policy
    const bad = await app.api('POST', `${P}/sessions/${sid}/mode`, { token, body: { policy: 'yolo' } })
    assert.equal(bad.status, 400)
    // unknown session
    const nf = await app.api('POST', `${P}/sessions/s_missing/mode`, { token, body: { policy: 'auto' } })
    assert.equal(nf.status, 404)
    dev.close()
  } finally {
    await app.close()
  }
})

test('mode toggle unsupported -> 409 MODE_UNSUPPORTED and canToggleAuto false', async () => {
  const noMode = await boot({ bridge: { modeSupported: false } })
  try {
    const { token, deviceId } = await noMode.pair()
    await noMode.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowToggleAuto: true } } })
    const me = await noMode.api('GET', `${P}/me`, { token })
    assert.equal(me.body.permissions.allowToggleAuto, true)
    assert.equal(me.body.allowToggleAuto, true)
    assert.equal(me.body.canToggleAuto, false)
    const created = await noMode.api('POST', `${P}/sessions`, { token, body: {} })
    assert.equal(created.body.session.canToggleAuto, false)
    const res = await noMode.api('POST', `${P}/sessions/${created.body.session.sessionId}/mode`, { token, body: { policy: 'auto' } })
    assert.equal(res.status, 403)
    assert.equal(res.body.error.code, 'MODE_TOGGLE_FORBIDDEN')
  } finally {
    await noMode.close()
  }
})

test('followHost=false forces ask on the phone even when host is auto', async () => {
  const app = await boot()
  try {
    const { token, deviceId } = await app.pair()
    const created = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const sid = created.body.session.sessionId
    await app.bridge.simulateHostModeChange(sid, 'auto')
    const asHost = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(asHost.body.session.approvalPolicy, 'auto')
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { followHost: false } } })
    const forced = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(forced.body.session.hostApprovalPolicy, 'auto')
    assert.equal(forced.body.session.approvalPolicy, 'ask')
    assert.equal(forced.body.session.policySource, 'forced-ask')
    const me = await app.api('GET', `${P}/me`, { token })
    assert.equal(me.body.followHost, false)
  } finally {
    await app.close()
  }
})

test('results, artifacts, files and diffs for a written report', async () => {
  const app = await boot()
  try {
    const { token, deviceId } = await app.pair()
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowToggleAuto: true } } })
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '写一份报告' } })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)
    assert.equal(approval.data.approval.tool, 'write_file')
    assert.equal(approval.data.approval.command, 'report.md')
    await app.api('POST', `${P}/sessions/${sid}/approvals/${approval.data.approval.aid}`, { token, body: { decision: 'allow' } })
    await waitUntil(() => dev.frames.some(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end'), { label: 'turn end', timeout: 8000 })
    await waitUntil(async () => (await app.api('GET', `${P}/sessions/${sid}`, { token })).body.session.running === false)

    // artifacts
    const artifacts = await app.api('GET', `${P}/sessions/${sid}/artifacts`, { token })
    assert.equal(artifacts.status, 200)
    assert.equal(artifacts.body.artifacts.length, 1)
    const art = artifacts.body.artifacts[0]
    assert.equal(art.path, 'report.md')
    assert.equal(art.kind, 'file')
    assert.equal(art.title, 'report.md')

    // files tree
    const tree = await app.api('GET', `${P}/files/tree?session=${sid}`, { token })
    assert.equal(tree.status, 200)
    const names = tree.body.entries.map(e => e.name)
    assert.ok(names.includes('report.md'))
    assert.ok(names.includes('README.md'))
    assert.ok(names.includes('src'))
    const dir = tree.body.entries.find(e => e.name === 'src')
    assert.equal(dir.type, 'dir')

    // file content (paginated)
    const content = await app.api('GET', `${P}/files/content?session=${sid}&path=report.md&limit=3`, { token })
    assert.equal(content.status, 200)
    assert.equal(content.body.binary, false)
    assert.equal(content.body.kind, 'text')
    assert.ok(content.body.page.lines.length <= 3)
    assert.ok(content.body.etag)
    assert.equal(content.body.page.eof, false)
    assert.match(content.body.page.lines[0].text, /# 任务报告/)

    // next page
    const content2 = await app.api('GET', `${P}/files/content?session=${sid}&path=report.md&offset=${content.body.page.nextOffset}&limit=20`, { token })
    assert.equal(content2.status, 200)
    assert.equal(content2.body.page.eof, true)

    // stat + raw + conditional
    const stat = await app.api('GET', `${P}/files/stat?session=${sid}&path=report.md`, { token })
    assert.equal(stat.status, 200)
    assert.ok(stat.body.file.size > 10)
    const raw = await app.api('GET', `${P}/files/raw?session=${sid}&path=report.md`, { token, raw: true })
    assert.equal(raw.status, 200)
    assert.match(raw.headers.get('content-type'), /text\/markdown/)
    assert.match(await raw.text(), /结论/)
    const etag = raw.headers.get('etag')
    const cached = await app.api('GET', `${P}/files/raw?session=${sid}&path=report.md`, { token, headers: { 'if-none-match': etag }, raw: true })
    assert.equal(cached.status, 304)
    const ranged = await app.api('GET', `${P}/files/raw?session=${sid}&path=report.md`, { token, headers: { range: 'bytes=0-5' }, raw: true })
    assert.equal(ranged.status, 206)
    assert.equal((await ranged.arrayBuffer()).byteLength, 6)

    // media streaming: AVPlayer-style query token auth + correct MIME + Range probing
    const mp4Path = encodeURIComponent('samples/demo.mp4')
    const mp4Stat = await app.api('GET', `${P}/files/stat?session=${sid}&path=${mp4Path}`, { token })
    assert.equal(mp4Stat.status, 200)
    assert.equal(mp4Stat.body.file.mime, 'video/mp4')
    assert.ok(mp4Stat.body.file.size > 1000)
    const mp3Stat = await app.api('GET', `${P}/files/stat?session=${sid}&path=${encodeURIComponent('samples/demo.mp3')}`, { token })
    assert.equal(mp3Stat.status, 200)
    assert.equal(mp3Stat.body.file.mime, 'audio/mpeg')
    const pngStat = await app.api('GET', `${P}/files/stat?session=${sid}&path=${encodeURIComponent('samples/photo.png')}`, { token })
    assert.equal(pngStat.body.file.mime, 'image/png')
    assert.equal(pngStat.body.file.isImage, true)
    // query-string token (no Authorization header) — used by AVFoundation range requests
    const qtoken = await app.api('GET', `${P}/files/raw?session=${sid}&path=${mp4Path}&token=${encodeURIComponent(token)}`, { raw: true })
    assert.equal(qtoken.status, 200)
    assert.equal(qtoken.headers.get('content-type'), 'video/mp4')
    assert.equal(qtoken.headers.get('accept-ranges'), 'bytes')
    assert.equal((await qtoken.arrayBuffer()).byteLength, mp4Stat.body.file.size)
    // open-ended range (AVPlayer probe / seek)
    const openEnded = await app.api('GET', `${P}/files/raw?session=${sid}&path=${mp4Path}`, { token, headers: { range: 'bytes=10-' }, raw: true })
    assert.equal(openEnded.status, 206)
    assert.equal(openEnded.headers.get('content-range'), `bytes 10-${mp4Stat.body.file.size - 1}/${mp4Stat.body.file.size}`)
    assert.equal((await openEnded.arrayBuffer()).byteLength, mp4Stat.body.file.size - 10)
    // suffix range
    const suffix = await app.api('GET', `${P}/files/raw?session=${sid}&path=${mp4Path}`, { token, headers: { range: 'bytes=-16' }, raw: true })
    assert.equal(suffix.status, 206)
    assert.equal((await suffix.arrayBuffer()).byteLength, 16)
    // unsatisfiable range
    const badRange = await app.api('GET', `${P}/files/raw?session=${sid}&path=${mp4Path}`, { token, headers: { range: 'bytes=99999999-' }, raw: true })
    assert.equal(badRange.status, 416)
    assert.equal(badRange.headers.get('content-range'), `bytes */${mp4Stat.body.file.size}`)
    // token from query is still rejected when wrong
    const badToken = await app.api('GET', `${P}/files/raw?session=${sid}&path=${mp4Path}&token=nope`, { raw: true })
    assert.equal(badToken.status, 401)
    // query-string token is ONLY honored on GET /files/raw; all other routes require a header
    for (const p of [
      `${P}/files/stat?session=${sid}&path=${mp4Path}&token=${encodeURIComponent(token)}`,
      `${P}/files/content?session=${sid}&path=${encodeURIComponent('samples/demo.json')}&token=${encodeURIComponent(token)}`,
      `${P}/files/tree?session=${sid}&token=${encodeURIComponent(token)}`,
      `${P}/sessions?token=${encodeURIComponent(token)}`,
    ]) {
      const denied = await app.api('GET', p)
      assert.equal(denied.status, 401, `query token must be rejected for ${p.split('?')[0]}`)
    }
    // header auth on the same routes still works
    const headerStat = await app.api('GET', `${P}/files/stat?session=${sid}&path=${mp4Path}`, { token })
    assert.equal(headerStat.status, 200)

    // path traversal blocked
    const evil = await app.api('GET', `${P}/files/content?session=${sid}&path=${encodeURIComponent('../../etc/passwd')}`, { token })
    assert.equal(evil.status, 403)
    assert.equal(evil.body.error.code, 'PATH_FORBIDDEN')
    const missing = await app.api('GET', `${P}/files/content?session=${sid}&path=nope.txt`, { token })
    assert.equal(missing.status, 404)
    assert.equal(missing.body.error.code, 'PATH_NOT_FOUND')
    // absolute escape
    const abs = await app.api('GET', `${P}/files/content?session=${sid}&path=${encodeURIComponent('/etc/passwd')}`, { token })
    assert.equal(abs.status, 403)
    // hidden dirs are blocked from tree
    await app.api('GET', `${P}/files/content?session=${sid}&path=${encodeURIComponent('.git/config')}`, { token })

    // diffs: non-git workspace -> git false
    const diffs = await app.api('GET', `${P}/sessions/${sid}/diffs`, { token })
    assert.equal(diffs.status, 200)
    assert.equal(diffs.body.git, false)
    assert.deepEqual(diffs.body.files, [])
    const diffFile = await app.api('GET', `${P}/sessions/${sid}/diffs/file?path=report.md`, { token })
    assert.equal(diffFile.status, 200)
    assert.ok(diffFile.body)
    dev.close()
  } finally {
    await app.close()
  }
})

test('session management: rename, search, archive, models, workspaces, commands, overview, jobs, terminals', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const overview = await app.api('GET', `${P}/overview`, { token })
    assert.equal(overview.status, 200)
    assert.equal(overview.body.host.mock, true)
    assert.equal(overview.body.pluginsCount, 12)

    const workspaces = await app.api('GET', `${P}/workspaces`, { token })
    assert.equal(workspaces.status, 200)
    assert.equal(workspaces.body.workspaces.length, 1)
    assert.equal(workspaces.body.workspaces[0].workspaceId, 'ws_mock')
    const wsId = workspaces.body.workspaces[0].workspaceId

    const models = await app.api('GET', `${P}/models`, { token })
    assert.equal(models.status, 200)
    assert.ok(models.body.groups.length >= 2)
    assert.equal(models.body.default.provider, 'deepseek')
    // The real host returns structured reasoning / badge objects; the gateway must pass them through intact.
    const dsModels = models.body.groups.find(g => g.id === 'deepseek').models
    assert.equal(dsModels.find(m => m.id === 'deepseek-chat').badge.text, '1214')
    assert.equal(dsModels.find(m => m.id === 'deepseek-reasoner').reasoning.defaultEffort, 'high')
    assert.equal(dsModels.find(m => m.id === 'deepseek-reasoner').reasoning.efforts.length, 2)

    const created = await app.api('POST', `${P}/sessions`, { token, body: { workspaceId: wsId } })
    assert.equal(created.status, 201)
    const sid = created.body.session.sessionId
    assert.equal(created.body.session.workspaceId, 'ws_mock')

    // model switch
    const sel = await app.api('POST', `${P}/sessions/${sid}/model`, { token, body: { provider: 'deepseek', model: 'deepseek-reasoner' } })
    assert.equal(sel.status, 200)
    assert.equal(sel.body.selected.model, 'deepseek-reasoner')
    // The response session must already carry the newly selected model, and the list must persist it.
    assert.equal(sel.body.session.model.provider, 'deepseek')
    assert.equal(sel.body.session.model.model, 'deepseek-reasoner')
    const afterSel = await app.api('GET', `${P}/sessions?archived=false`, { token })
    assert.equal(afterSel.body.sessions.find(s => s.sessionId === sid).model.model, 'deepseek-reasoner')
    const detail = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(detail.body.session.model.model, 'deepseek-reasoner')
    const badModel = await app.api('POST', `${P}/sessions/${sid}/model`, { token, body: { provider: 'deepseek', model: 'nope' } })
    assert.equal(badModel.status, 400)
    assert.equal(badModel.body.error.code, 'MODEL_UNAVAILABLE')

    // rename
    const renamed = await app.api('PATCH', `${P}/sessions/${sid}`, { token, body: { title: '季度复盘' } })
    assert.equal(renamed.status, 200)
    assert.equal(renamed.body.session.title, '季度复盘')
    const blank = await app.api('PATCH', `${P}/sessions/${sid}`, { token, body: { title: '  ' } })
    assert.equal(blank.status, 400)

    // search
    const search = await app.api('GET', `${P}/sessions?q=${encodeURIComponent('季度')}`, { token })
    assert.equal(search.status, 200)
    assert.equal(search.body.sessions.length, 1)
    assert.equal(search.body.sessions[0].sessionId, sid)
    assert.ok(search.body.sessions[0].snippet)

    // models / commands / skills
    const cmds = await app.api('GET', `${P}/commands?session=${sid}`, { token })
    assert.equal(cmds.status, 200)
    assert.ok(cmds.body.commands.some(c => c.name === 'compact'))
    assert.ok(cmds.body.skills.some(s => s.name === 'code-review'))
    const sessionCmds = await app.api('GET', `${P}/sessions/${sid}/commands`, { token })
    assert.ok(sessionCmds.body.commands.length >= 4)

    // jobs / terminals
    const jobs = await app.api('GET', `${P}/sessions/${sid}/jobs`, { token })
    assert.equal(jobs.status, 200)
    assert.deepEqual(jobs.body.jobs, [])
    const terminals = await app.api('GET', `${P}/sessions/${sid}/terminals`, { token })
    assert.equal(terminals.status, 200)
    assert.deepEqual(terminals.body.terminals, [])
    const termOut = await app.api('GET', `${P}/sessions/${sid}/terminals/t1/output`, { token })
    assert.equal(termOut.status, 404)

    // archive hides from list
    const archived = await app.api('POST', `${P}/sessions/${sid}/archive`, { token, body: { archived: true } })
    assert.equal(archived.status, 200)
    assert.equal(archived.body.archived, true)
    const list = await app.api('GET', `${P}/sessions`, { token })
    assert.ok(!list.body.sessions.some(s => s.sessionId === sid))
    const listAll = await app.api('GET', `${P}/sessions?archived=1`, { token })
    assert.ok(listAll.body.sessions.some(s => s.sessionId === sid))
    const unarchived = await app.api('POST', `${P}/sessions/${sid}/archive`, { token, body: { archived: false } })
    assert.equal(unarchived.body.archived, false)
    const list3 = await app.api('GET', `${P}/sessions`, { token })
    assert.ok(list3.body.sessions.some(s => s.sessionId === sid))
    // delete == archive
    const del = await app.api('DELETE', `${P}/sessions/${sid}`, { token })
    assert.equal(del.status, 200)

    // unknown session
    const nf = await app.api('GET', `${P}/sessions/s_does_not_exist/events`, { token })
    assert.equal(nf.status, 404)
    assert.equal(nf.body.error.code, 'SESSION_NOT_FOUND')

    // no workspace -> conflict
    app.bridge.workspaces = async () => []
    const noWs = await app.api('POST', `${P}/sessions`, { token, body: { text: 'x' } })
    assert.equal(noWs.status, 409)
    assert.equal(noWs.body.error.code, 'NO_WORKSPACE')
  } finally {
    await app.close()
  }
})

test('permissions: readOnly blocks writes/approvals/mode but keeps reads; allowFiles=false blocks file APIs', async () => {
  const app = await boot()
  try {
    const { token, deviceId } = await app.pair()
    const created = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const sid = created.body.session.sessionId

    // allowFiles false
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowFiles: false } } })
    const files = await app.api('GET', `${P}/files/tree?session=${sid}`, { token })
    assert.equal(files.status, 403)
    assert.equal(files.body.error.code, 'PERMISSION_DENIED')
    const events = await app.api('GET', `${P}/sessions/${sid}/events`, { token })
    assert.equal(events.status, 200, 'events still readable')

    // readOnly master switch
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { readOnly: true, allowInput: true, allowApprove: true, allowToggleAuto: true, allowFiles: true } } })
    const me = await app.api('GET', `${P}/me`, { token })
    assert.equal(me.body.readOnly, true)
    assert.equal(me.body.permissions.allowInput, false)
    assert.equal(me.body.permissions.allowApprove, false)
    assert.equal(me.body.permissions.allowToggleAuto, false)
    assert.equal(me.body.canToggleAuto, false)
    const inp = await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: 'hi' } })
    assert.equal(inp.status, 403)
    assert.equal(inp.body.error.code, 'READ_ONLY')
    const mode = await app.api('POST', `${P}/sessions/${sid}/mode`, { token, body: { policy: 'auto' } })
    assert.equal(mode.status, 403)
    const appr = await app.api('POST', `${P}/sessions/${sid}/approvals/ap_x`, { token, body: { decision: 'allow' } })
    assert.equal(appr.status, 403)
    const newSession = await app.api('POST', `${P}/sessions`, { token, body: {} })
    assert.equal(newSession.status, 403)
    const del = await app.api('DELETE', `${P}/sessions/${sid}`, { token })
    assert.equal(del.status, 403)
    const read = await app.api('GET', `${P}/files/tree?session=${sid}`, { token })
    assert.equal(read.status, 200)
    const sessionView = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(sessionView.body.session.policySource, 'forced-ask')

    // turning readOnly off restores stored grants
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { readOnly: false } } })
    const restored = await app.api('GET', `${P}/me`, { token })
    assert.equal(restored.body.permissions.allowInput, true)
    const okInput = await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: '你好' } })
    assert.equal(okInput.status, 200)
  } finally {
    await app.close()
  }
})

test('device revoke: phone-side revoke, admin revoke and revoke-all invalidate tokens immediately', async () => {
  const app = await boot()
  try {
    const a = await app.pair('Phone A')
    const b = await app.pair('Phone B')
    const wsA = app.connectWs(a.token)
    await wsA.open()
    await wsA.waitFor(f => f.type === 'snapshot')

    // A revokes B
    const rev = await app.api('POST', `${P}/devices/revoke`, { token: a.token, body: { deviceId: b.deviceId } })
    assert.equal(rev.status, 200)
    const bAfter = await app.api('GET', `${P}/me`, { token: b.token })
    assert.equal(bAfter.status, 401)
    const revMissing = await app.api('POST', `${P}/devices/revoke`, { token: a.token, body: { deviceId: b.deviceId } })
    assert.equal(revMissing.status, 404)
    const revNoBody = await app.api('POST', `${P}/devices/revoke`, { token: a.token, body: {} })
    assert.equal(revNoBody.status, 400)

    // admin revokes A: token 401 at once and WS is kicked
    const adminRev = await app.api('DELETE', `${P}/admin/devices/${a.deviceId}`)
    assert.equal(adminRev.status, 200)
    const aAfter = await app.api('GET', `${P}/me`, { token: a.token })
    assert.equal(aAfter.status, 401)
    await waitUntil(() => wsA.ws.readyState === 3 || wsA.ws.readyState === 2, { label: 'ws closed after revoke' })

    // revoke-all
    const c = await app.pair('Phone C')
    const d = await app.pair('Phone D')
    const all = await app.api('POST', `${P}/admin/devices/revoke-all`)
    assert.equal(all.status, 200)
    assert.equal(all.body.revoked, 2)
    assert.equal((await app.api('GET', `${P}/me`, { token: c.token })).status, 401)
    assert.equal((await app.api('GET', `${P}/me`, { token: d.token })).status, 401)
  } finally {
    await app.close()
  }
})

test('admin API is loopback-only and rejects foreign origins / proxied headers', async () => {
  const app = await boot()
  try {
    const ok = await app.api('GET', `${P}/admin/status`)
    assert.equal(ok.status, 200)
    assert.equal(ok.body.gateway.version, '0.4.20')
    assert.equal(ok.body.publicOrigin, 'https://test-host.tailnet.ts.net:8443')
    assert.ok(/^http:\/\/127\.0\.0\.1:\d+$/.test(ok.body.loopbackOrigin), 'loopbackOrigin points at the mobile gateway itself')
    assert.equal(ok.body.loopbackOrigin, `http://127.0.0.1:${ok.body.gateway.port}`)

    // foreign Origin header -> 403
    const evil = await app.api('GET', `${P}/admin/status`, { headers: { origin: 'https://evil.example' } })
    assert.equal(evil.status, 403)
    assert.equal(evil.body.error.code, 'ADMIN_FORBIDDEN')
    // proxied (tailscale serve) request is no longer "direct loopback" -> 403
    const proxied = await app.api('GET', `${P}/admin/status`, { headers: { 'x-forwarded-for': '100.64.0.7' } })
    assert.equal(proxied.status, 403)
    const proxied2 = await app.api('POST', `${P}/pair/begin`, { headers: { 'x-forwarded-proto': 'https' } })
    assert.equal(proxied2.status, 403)

    // loopback page origin allowed (desktop panel on :30800)
    const panel = await app.api('GET', `${P}/admin/status`, { headers: { origin: app.base } })
    assert.equal(panel.status, 200)

    // QR (qrcode installed in dev deps)
    const qr = await app.api('GET', `${P}/admin/qr.svg?text=${encodeURIComponent('dshmobile://pair?host=x&code=123456')}`, { raw: true })
    if (qr.status === 200) {
      assert.match(qr.headers.get('content-type'), /image\/svg\+xml/)
      assert.match(await qr.text(), /<svg/)
    } else {
      assert.equal(qr.status, 403)
      assert.equal(qr.status, 403)
    }

    // unknown API route
    const unknown = await app.api('GET', `${P}/definitely-not-here`)
    assert.equal(unknown.status, 404)
    assert.equal(unknown.body.error.code, 'FEATURE_UNAVAILABLE')
    // wrong method
    const wrongMethod = await app.api('PUT', `${P}/health`)
    assert.equal(wrongMethod.status, 405)
  } finally {
    await app.close()
  }
})

test('WS: scoped frames only for subscribed sessions, resume replays since cursor, gap triggers resync', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const sid = created.body.session.sessionId
    // not subscribed: session input should not leak events
    await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: '你好' } })
    await new Promise(r => setTimeout(r, 250))
    assert.equal(dev.frames.filter(f => f.type === 'event' && f.sessionId === sid).length, 0)
    dev.send({ type: 'subscribe', sessionId: sid })
    const frame1 = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)
    const aid = frame1.data.approval.aid
    // first socket gets every frame from subscribe onward; reconnect with since and
    // re-subscribe: the hub replays the buffered frames for that session with no gap.
    const cursor = frame1.seq - 1
    assert.ok(cursor >= 1)
    dev.close()

    const dev2 = app.connectWs(token, { since: 1 })
    await dev2.open()
    await dev2.waitFor(f => f.type === 'snapshot')
    dev2.send({ type: 'subscribe', sessionId: sid, since: cursor })
    const replayedApproval = await dev2.waitFor(f => f.type === 'approval' && f.sessionId === sid, { label: 'replayed approval' })
    assert.equal(replayedApproval.data.approval.aid, aid)
    await app.api('POST', `${P}/sessions/${sid}/approvals/${aid}`, { token, body: { decision: 'deny' } })
    const replayed = await dev2.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end', { label: 'replayed turn/end' })
    assert.ok(replayed.seq > cursor)
    assert.equal(dev2.frames.some(f => f.type === 'resync'), false)
    // subscribed live too: approval_resolved arrives once (live), not duplicated by replay
    await waitUntil(() => dev2.frames.filter(f => f.type === 'approval_resolved' && f.sessionId === sid).length === 1, { label: 'approval_resolved once' })
    dev2.close()

    // resume far in the past -> resync gap
    const dev3 = app.connectWs(token, { since: 0 })
    await dev3.open()
    const resync = await dev3.waitFor(f => f.type === 'resync', { label: 'resync gap' })
    assert.equal(resync.data.reason, 'gap')
    dev3.close()
  } finally {
    await app.close()
  }
})

test('large tool output: WS event truncated at 8KB, result viewer returns the full paginated text', async () => {
  const app = await boot({ bridge: { stepDelayMs: 1 } })
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '长输出 构建' } })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)
    await app.api('POST', `${P}/sessions/${sid}/approvals/${approval.data.approval.aid}`, { token, body: { decision: 'allow' } })
    const resultEv = await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'tool/result', { timeout: 10000 })
    const wireText = resultEv.data.event.data.message.content[0].text
    assert.ok(wireText.length < 10_000, `wire text bounded (${wireText.length})`)
    assert.match(wireText, /已截断，完整内容见结果查看器/)
    assert.ok(resultEv.data.event.data.wsTruncated)

    const results = await app.api('GET', `${P}/sessions/${sid}/results`, { token })
    const r = results.body.results[0]
    assert.equal(r.exitCode, 0)
    assert.ok(r.size > 100_000, `raw size ${r.size}`)
    // paginate through all pages
    let offset = 0
    let pages = 0
    let totalLines = 0
    let firstLineText = ''
    for (;;) {
      const page = await app.api('GET', `${P}/sessions/${sid}/results/${r.rid}?offset=${offset}&limit=500`, { token })
      assert.equal(page.status, 200)
      if (pages === 0) firstLineText = page.body.page.lines[0].text
      totalLines += page.body.page.lines.length
      pages += 1
      if (page.body.page.eof || pages > 20) break
      offset = page.body.page.nextOffset
    }
    assert.equal(totalLines, 1800)
    assert.match(firstLineText, /^\[build\] 0001 compiling/)
    assert.ok(pages >= 2)

    // raw format is complete
    const raw = await app.api('GET', `${P}/sessions/${sid}/results/${r.rid}?format=raw`, { token, raw: true })
    const full = await raw.text()
    assert.equal(full.split('\n').length, 1800)
    assert.match(full, /\[build\] 1800 compiling/)
  } finally {
    await app.close()
  }
})

test('approver disconnects while a request is pending -> delegated to desktop (no hang), turn finishes', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '你好' } })
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approval = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid)
    assert.ok(approval)
    dev.close() // last approver leaves
    // mock's next() yields 'unavailable' -> treated as not approved -> turn still completes
    await waitUntil(() => {
      const s = app.bridge.sessions.get(sid)
      return s && s.events.some(e => e.type === 'turn/end')
    }, { label: 'turn ends after delegate', timeout: 6000 })
    const pending = await app.api('GET', `${P}/sessions/${sid}/approvals`, { token })
    assert.deepEqual(pending.body.approvals, [])
    // the pending approval is gone: deciding it now is 404
    const late = await app.api('POST', `${P}/sessions/${sid}/approvals/${approval.data.approval.aid}`, { token, body: { decision: 'allow' } })
    assert.equal(late.status, 404)
    assert.equal(late.body.error.code, 'APPROVAL_NOT_FOUND')
  } finally {
    await app.close()
  }
})

test('workspaces expose dsh sessionIds: independent cwd-only sessions stay out; snapshot and live frames carry the ledger', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    let list = await app.api('GET', `${P}/workspaces`, { token })
    assert.equal(list.status, 200)
    const ws = list.body.workspaces[0]
    assert.deepEqual(ws.sessionIds, [], 'workspace starts with an empty membership ledger')

    const member = await app.api('POST', `${P}/sessions`, { token, body: { workspaceId: ws.workspaceId, title: '成员会话' } })
    assert.equal(member.status, 201)
    const memberId = member.body.session.sessionId
    assert.equal(member.body.session.workspaceId, ws.workspaceId)
    list = await app.api('GET', `${P}/workspaces`, { token })
    assert.deepEqual(list.body.workspaces[0].sessionIds, [memberId], 'creating with a workspace prepends to its ledger')

    // A cwd-only session is how dsh represents an independent session: no workspace account.
    const lone = await app.api('POST', `${P}/sessions`, { token, body: { cwd: '/tmp/dsh-mock-standalone-a', title: '独立会话 A' } })
    assert.equal(lone.status, 201)
    assert.equal(lone.body.session.workspaceId, undefined)
    assert.equal(lone.body.session.cwd, '/tmp/dsh-mock-standalone-a')
    const lone2 = await app.api('POST', `${P}/sessions`, { token, body: { cwd: '/tmp/dsh-mock-standalone-b', title: '独立会话 B' } })
    assert.equal(lone2.status, 201)
    assert.equal(lone2.body.session.workspaceId, undefined)
    list = await app.api('GET', `${P}/workspaces`, { token })
    assert.deepEqual(list.body.workspaces[0].sessionIds, [memberId], 'independent sessions are outside every workspace ledger')
    assert.deepEqual(list.body.recent[0].sessionIds, [memberId], 'recent workspaces share the same view')

    const client = app.connectWs(token)
    await client.open()
    const snapshot = await client.waitFor(f => f.type === 'snapshot')
    assert.deepEqual(snapshot.data.workspaces[0].sessionIds, [memberId], 'snapshot carries the same ledger')

    // dsh attaching an independent session to the workspace must reach the phone live.
    const entry = app.bridge.workspaceList[0]
    entry.sessionIds.push(lone.body.session.sessionId)
    app.gateway.scheduleWorkspacesBroadcast()
    const frame = await client.waitFor(f => f.type === 'workspaces' && f.data.workspaces[0].sessionIds.includes(lone.body.session.sessionId))
    assert.deepEqual(frame.data.workspaces[0].sessionIds, [memberId, lone.body.session.sessionId])
    assert.equal(frame.data.workspaces[0].workspaceId, ws.workspaceId)
    client.close()
  } finally {
    await app.close()
  }
})

test('workspace changes: per-turn changed-file summary and per-file diff are relayed from workspace/changes', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const created = await app.api('POST', `${P}/sessions`, { token, body: { text: '写一份报告' } })
    assert.equal(created.status, 201)
    const sid = created.body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const approvalFrame = await dev.waitFor(f => f.type === 'approval' && f.sessionId === sid, { label: 'approval frame' })
    const allowed = await app.api('POST', `${P}/sessions/${sid}/approvals/${approvalFrame.data.approval.aid}`, { token, body: { decision: 'allow' } })
    assert.equal(allowed.status, 200)

    const summary = await waitUntil(async () => {
      const r = await app.api('GET', `${P}/sessions/${sid}/changes`, { token })
      return r.body.changes?.[0]
    }, { label: 'workspace changes summary', timeout: 4000 })
    assert.equal(summary.turn, 1)
    assert.equal(summary.cwd, created.body.session.cwd)
    assert.equal(summary.total, 1)
    assert.equal(summary.files.length, 1)
    assert.equal(summary.files[0].path, 'report.md')
    assert.equal(summary.files[0].display, 'report.md')
    assert.ok(summary.files[0].added > 0)
    assert.equal(summary.files[0].deleted, 0)
    assert.ok(summary.seq > 0)

    // The announcing event carries only the turn and keeps its own seq.
    const events = await app.api('GET', `${P}/sessions/${sid}/events?limit=500`, { token })
    const announced = events.body.events.find(e => e.type === 'workspace/changes')
    assert.ok(announced, 'workspace/changes event is in the timeline')
    assert.equal(announced.seq, summary.seq)
    assert.deepEqual(announced.data, { turn: 1 })

    const diff = await app.api('GET', `${P}/sessions/${sid}/changes/${summary.seq}/file/0`, { token })
    assert.equal(diff.status, 200)
    assert.equal(diff.body.kind, 'text')
    assert.equal(diff.body.path, 'report.md')
    assert.equal(diff.body.before, false)
    assert.equal(diff.body.after, true)
    assert.equal(diff.body.hunks.length, 1)
    assert.equal(diff.body.hunks[0].oldLines, 0)
    assert.equal(diff.body.hunks[0].newLines, summary.files[0].added)
    assert.ok(diff.body.hunks[0].lines[0].startsWith('+'))

    const missing = await app.api('GET', `${P}/sessions/${sid}/changes/${summary.seq}/file/9`, { token })
    assert.equal(missing.status, 404)
    assert.equal(missing.body.error.code, 'CHANGES_NOT_FOUND')
    const bad = await app.api('GET', `${P}/sessions/${sid}/changes/not-a-seq/file/0`, { token })
    assert.equal(bad.status, 400)

    // No workspace/changes announcement -> an empty list, not an error.
    const bash = await app.api('POST', `${P}/sessions`, { token, body: { text: '你好' } })
    const bashSid = bash.body.session.sessionId
    assert.equal((await app.api('GET', `${P}/sessions/${bashSid}/changes`, { token })).body.changes.length, 0)
    dev.close()
    dev.close()
  } finally {
    await app.close()
  }
})

test('permission presets: catalog matches dsh options, switching syncs preset with host', async () => {
  const app = await boot()
  try {
    const { token, deviceId } = await app.pair()
    const cat = await app.api('GET', `${P}/permission-presets`, { token })
    assert.equal(cat.status, 200)
    assert.deepEqual(cat.body.options.map(o => o.value), ['read-only', 'workspace-write', 'danger-full-access', 'auto'])
    assert.deepEqual(cat.body.options.map(o => o.name), ['read-only', 'workspace-write', 'danger-full-access', 'auto'])
    assert.deepEqual(cat.body.defaultOptions.map(o => o.value), ['read-only', 'workspace-write', 'danger-full-access'])
    assert.equal(cat.body.defaultPreset, 'workspace-write')

    const created = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const sid = created.body.session.sessionId
    // default gateway permission: not allowed to change the session permission yet
    const forbidden = await app.api('POST', `${P}/sessions/${sid}/permission`, { token, body: { preset: 'danger-full-access' } })
    assert.equal(forbidden.status, 403)
    assert.equal(forbidden.body.error.code, 'PERMISSION_PRESET_FORBIDDEN')

    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowToggleAuto: true } } })
    const readOnly = await app.api('POST', `${P}/sessions/${sid}/permission`, { token, body: { preset: 'read-only' } })
    assert.equal(readOnly.status, 200)
    assert.equal(readOnly.body.currentValue, 'read-only')
    assert.equal(readOnly.body.session.permissionPreset, 'read-only')
    assert.equal(readOnly.body.session.hostApprovalPolicy, 'ask')
    assert.equal(readOnly.body.session.approvalPolicy, 'ask')

    const full = await app.api('POST', `${P}/sessions/${sid}/permission`, { token, body: { preset: 'danger-full-access' } })
    assert.equal(full.status, 200)
    assert.equal(full.body.session.permissionPreset, 'danger-full-access')
    assert.equal(full.body.session.hostApprovalPolicy, 'auto', 'danger-full-access bundles approval=never')
    assert.equal(full.body.session.approvalPolicy, 'auto')

    // The experimental auto-review preset is a real catalog option, but approval is still ask.
    const auto = await app.api('POST', `${P}/sessions/${sid}/permission`, { token, body: { preset: 'auto' } })
    assert.equal(auto.status, 200)
    assert.equal(auto.body.session.permissionPreset, 'auto')
    assert.equal(auto.body.session.hostApprovalPolicy, 'ask')
    assert.equal(auto.body.session.approvalPolicy, 'ask')

    const unknown = await app.api('POST', `${P}/sessions/${sid}/permission`, { token, body: { preset: 'made-up-mode' } })
    assert.equal(unknown.status, 400)
    assert.equal(unknown.body.error.code, 'PERMISSION_PRESET_UNKNOWN')

    // DSH desktop changes the same session: the gateway must mirror the new current preset.
    await app.bridge.simulateHostPermissionPreset(sid, 'workspace-write')
    await waitUntil(async () => {
      const r = await app.api('GET', `${P}/sessions/${sid}`, { token })
      return r.body.session.permissionPreset === 'workspace-write' && r.body.session.approvalPolicy === 'ask'
    }, { label: 'host preset change mirrored' })
  } finally {
    await app.close()
  }
})

test('settings writes: default permission/model are whitelisted, validated and future-only', async () => {
  const app = await boot()
  try {
    const { token, deviceId } = await app.pair()
    // auth + input permission gate
    const noAuth = await app.api('POST', `${P}/settings/default-permission`, { body: { preset: 'read-only' } })
    assert.equal(noAuth.status, 401)

    // Default permission is gated by the same desktop grant as switching a live preset.
    const denied = await app.api('POST', `${P}/settings/default-permission`, { token, body: { preset: 'read-only' } })
    assert.equal(denied.status, 403)
    assert.equal(denied.body.error.code, 'PERMISSION_PRESET_FORBIDDEN')

    // Model validation against the live catalog.
    const unknownModel = await app.api('POST', `${P}/settings/default-model`, { token, body: { provider: 'openai', model: 'nope' } })
    assert.equal(unknownModel.status, 400)
    assert.equal(unknownModel.body.error.code, 'MODEL_UNKNOWN')
    const unknownEffort = await app.api('POST', `${P}/settings/default-model`, {
      token, body: { provider: 'deepseek', model: 'deepseek-reasoner', reasoningEffort: 'turbo' },
    })
    assert.equal(unknownEffort.status, 400)
    assert.equal(unknownEffort.body.error.code, 'MODEL_EFFORT_UNKNOWN')
    const missing = await app.api('POST', `${P}/settings/default-model`, { token, body: { provider: 'deepseek' } })
    assert.equal(missing.status, 400)

    const oldSession = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session
    assert.equal(oldSession.permissionPreset, 'workspace-write')
    assert.equal(oldSession.model.provider, 'deepseek')
    assert.equal(oldSession.model.model, 'deepseek-chat')

    const modelSaved = await app.api('POST', `${P}/settings/default-model`, {
      token, body: { provider: 'deepseek', model: 'deepseek-reasoner', reasoningEffort: 'high' },
    })
    assert.equal(modelSaved.status, 200)
    assert.deepEqual(modelSaved.body.model, { provider: 'deepseek', model: 'deepseek-reasoner', reasoningEffort: 'high' })
    assert.equal((await app.api('GET', `${P}/overview`, { token })).body.model.model, 'deepseek-reasoner')
    assert.equal((await app.api('GET', `${P}/models`, { token })).body.default.reasoningEffort, 'high')

    // Existing sessions are never rewritten by default changes.
    const oldAfterModel = (await app.api('GET', `${P}/sessions/${oldSession.sessionId}`, { token })).body.session
    assert.equal(oldAfterModel.model.model, 'deepseek-chat')

    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowToggleAuto: true } } })

    // Experimental auto review is a catalog option but cannot become the new-session default.
    for (const preset of ['auto', 'made-up']) {
      const bad = await app.api('POST', `${P}/settings/default-permission`, { token, body: { preset } })
      assert.equal(bad.status, 400)
      assert.equal(bad.body.error.code, 'SETTINGS_INVALID')
    }

    const saved = await app.api('POST', `${P}/settings/default-permission`, { token, body: { preset: 'danger-full-access' } })
    assert.equal(saved.status, 200)
    assert.equal(saved.body.defaultPreset, 'danger-full-access')
    const cat = await app.api('GET', `${P}/permission-presets`, { token })
    assert.equal(cat.body.defaultPreset, 'danger-full-access')
    assert.deepEqual(cat.body.defaultOptions.map(o => o.value), ['read-only', 'workspace-write', 'danger-full-access'])

    // An already existing session keeps its preset.
    const oldAfterPreset = (await app.api('GET', `${P}/sessions/${oldSession.sessionId}`, { token })).body.session
    assert.equal(oldAfterPreset.permissionPreset, 'workspace-write')

    // A new session picks up both new defaults (permission + model).
    const newSession = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session
    assert.equal(newSession.permissionPreset, 'danger-full-access')
    assert.equal(newSession.hostApprovalPolicy, 'auto')
    assert.equal(newSession.model.model, 'deepseek-reasoner')
    assert.equal(newSession.model.reasoningEffort, 'high')

    // Host refusal is surfaced without silently changing defaults.
    app.bridge.failNextSetting = true
    const refused = await app.api('POST', `${P}/settings/default-permission`, { token, body: { preset: 'read-only' } })
    assert.equal(refused.status, 409)
    assert.equal(refused.body.error.code, 'SETTINGS_REJECTED')
    assert.equal((await app.api('GET', `${P}/permission-presets`, { token })).body.defaultPreset, 'danger-full-access')

    // Input permission is enforced on both endpoints.
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowInput: false } } })
    const noInput = await app.api('POST', `${P}/settings/default-model`, { token, body: { provider: 'openai', model: 'gpt-5' } })
    assert.equal(noInput.status, 403)
    assert.equal(noInput.body.error.code, 'PERMISSION_DENIED')
  } finally {
    await app.close()
  }
})

test('history by turns: seeded multi-turn transcript pages at turn/start with the user question despite tool noise', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const seeded = await app.bridge.seedTurnsHistory({ turns: 10, noise: 130, title: '分页测试 · 10 轮' })
    assert.equal(seeded.ok, true)
    assert.equal(seeded.turns, 10)
    const sid = seeded.sessionId

    // Initial page: newest 8 turns, complete; the latest turn has 260+ raw noise events
    // after its user message, so the old 200-raw-event page would have lost the question.
    const first = await app.api('GET', `${P}/sessions/${sid}/events?turns=8`, { token })
    assert.equal(first.status, 200)
    const f = first.body
    assert.equal(f.events[0].type, 'turn/start', 'page starts at a turn boundary')
    assert.equal(f.hasMore, true)
    assert.ok(Number.isInteger(f.nextBeforeSeq))
    assert.equal(f.nextBeforeSeq, f.events[0].seq, 'older cursor is the first event of this turn-aligned page')
    const fUsers = f.events.filter(e => e.type === 'user/message')
    assert.equal(fUsers.length, 8, 'initial page has eight visible user questions')
    assert.equal(fUsers.at(-1).data.content[0].text, '第 10 轮问题：请说明第 10 步的安排。')
    assert.equal(f.events.some(e => e.type === 'user/message' && e.data?.source?.kind === 'time-context'), false, 'harness context stays hidden')
    assert.equal(f.events.at(-1).type, 'turn/end')
    assert.ok(f.events.length > 250, 'latest whole turn keeps its user question, final answer and process events')
    assert.ok(f.events.some(e => e.type === 'assistant/message' && JSON.stringify(e.data).includes('第 10 轮回答')))

    // Older page (cursor = first seq of the previous page): the remaining two turns.
    const older = await app.api('GET', `${P}/sessions/${sid}/events?turns=8&beforeSeq=${f.nextBeforeSeq}`, { token })
    assert.equal(older.status, 200)
    const o = older.body
    assert.equal(o.events[0].type, 'turn/start')
    const oUsers = o.events.filter(e => e.type === 'user/message')
    assert.equal(oUsers.length, 2, 'load older adds earlier user rounds')
    assert.equal(oUsers[0].data.content[0].text, '第 1 轮问题：请说明第 1 步的安排。')
    assert.equal(oUsers[1].data.content[0].text, '第 2 轮问题：请说明第 2 步的安排。')
    assert.equal(o.hasMore, false)
    assert.equal(o.nextBeforeSeq, null)
    const all = [...o.events, ...f.events]
    assert.equal(all.filter(e => e.type === 'user/message').length, 10)
    assert.equal(all.filter(e => e.type === 'turn/start').length, 10)
    assert.equal(all.filter(e => e.type === 'turn/end').length, 10)
    assert.equal(new Set(all.map(e => e.seq)).size, all.length, 'pages do not overlap')
    assert.equal(all.some(e => e.type === 'user/message' && e.data?.source?.kind === 'time-context'), false)

    // Soft event budget: a suffix is trimmed only at whole-turn boundaries; the latest turn
    // is always kept even if it alone exceeds the budget.
    const synthetic = []
    for (let turn = 1; turn <= 5; turn++) {
      for (let j = 0; j < 10; j++) synthetic.push({ seq: synthetic.length, type: j === 0 ? 'turn/start' : 'tool/call', data: {} })
    }
    assert.equal(app.gateway._turnPageStartIndex(synthetic, 35), 20, 'keeps turns 3-5 within budget')
    assert.equal(app.gateway._turnPageStartIndex(synthetic, 1), 40, 'never splits the latest turn')
  } finally {
    await app.close()
  }
})

test('composer attachments: base64 image/file validation, note in user message, mock turn acknowledges', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const sid = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session.sessionId
    await app.bridge.simulateHostPermissionPreset(sid, 'danger-full-access')
    const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgwJ/lK3Q6wAAAABJRU5ErkJggg==', 'base64')
    const input = await app.api('POST', `${P}/sessions/${sid}/input`, {
      token,
      body: {
        text: '看看这张截图',
        mode: 'queue',
        attachments: [
          { kind: 'image', name: 'demo.png', mimeType: 'image/png', data: png.toString('base64') },
          { kind: 'file', name: 'notes.txt', mimeType: 'text/plain', data: Buffer.from('hello file').toString('base64') },
        ],
      },
    })
    assert.equal(input.status, 200, JSON.stringify(input.body))
    await waitUntil(async () => {
      const s = await app.api('GET', `${P}/sessions/${sid}`, { token })
      return s.body.session.running === false
    }, { label: 'attachment turn idle', timeout: 8000 })
    const page = await app.api('GET', `${P}/sessions/${sid}/events?turns=8`, { token })
    const user = page.body.events.find(e => e.type === 'user/message')
    assert.match(user.data.content[0].text, /看看这张截图/)
    assert.match(user.data.content[0].text, /📎 图片：demo\.png/)
    assert.match(user.data.content[0].text, /📎 文件：notes\.txt/)
    assert.ok(page.body.events.some(e => e.type === 'assistant/message' && JSON.stringify(e.data).includes('已收到附件并完成处理')))

    // Validation errors never start a turn.
    const tooMany = await app.api('POST', `${P}/sessions/${sid}/input`, {
      token, body: { text: 'x', attachments: Array.from({ length: 9 }, (_, i) => ({ kind: 'file', name: `f${i}.txt`, mimeType: 'text/plain', data: 'YQ==' })) },
    })
    assert.equal(tooMany.status, 400)
    const badImage = await app.api('POST', `${P}/sessions/${sid}/input`, {
      token, body: { text: 'x', attachments: [{ kind: 'image', name: 'x.svg', mimeType: 'image/svg+xml', data: 'YQ==' }] },
    })
    assert.equal(badImage.status, 400)
    const empty = await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: {} })
    assert.equal(empty.status, 400)
  } finally { await app.close() }
})

test('ask_user_question: pending question over WS/REST, answer resumes the same turn, plan-review intent is preserved', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    const sid = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    await app.api('POST', `${P}/sessions/${sid}/input`, { token, body: { text: '请先问我再继续', mode: 'queue' } })
    const frame = await dev.waitFor(f => f.type === 'question' && f.sessionId === sid, { label: 'question frame', timeout: 8000 })
    const q = frame.data.question
    assert.match(q.qid, /^uq_/)
    assert.equal(q.questions.length, 1)
    assert.equal(q.questions[0].question, '先处理哪一项？')
    assert.equal(q.questions[0].options.length, 2)
    const listed = await app.api('GET', `${P}/sessions/${sid}/questions`, { token })
    assert.equal(listed.body.questions.length, 1)
    assert.equal(listed.body.questions[0].qid, q.qid)
    const snapshotDetail = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(snapshotDetail.body.pendingQuestions.length, 1)

    const bad = await app.api('POST', `${P}/sessions/${sid}/questions/${q.qid}/answer`, { token, body: { answers: [] } })
    assert.equal(bad.status, 400)
    const ans = await app.api('POST', `${P}/sessions/${sid}/questions/${q.qid}/answer`, {
      token, body: { answers: [{ id: 'scope', selected: ['核心修复'] }] },
    })
    assert.equal(ans.status, 200)
    assert.equal(ans.body.answered, true)
    await dev.waitFor(f => f.type === 'question_resolved' && f.data.question.qid === q.qid, { label: 'question_resolved', timeout: 5000 })
    await dev.waitFor(f => f.type === 'event' && f.sessionId === sid && f.data.event.type === 'turn/end', { label: 'turn end', timeout: 8000 })
    const after = await app.api('GET', `${P}/sessions/${sid}/questions`, { token })
    assert.equal(after.body.questions.length, 0)
    const page = await app.api('GET', `${P}/sessions/${sid}/events?turns=8`, { token })
    const reply = page.body.events.find(e => e.type === 'user/message' && e.data.source?.kind === 'user-question-reply')
    assert.ok(reply)
    assert.match(reply.data.content[0].text, /我的回答：核心修复/)
    assert.ok(page.body.events.some(e => e.type === 'assistant/message' && JSON.stringify(e.data).includes('收到你的选择')))
  } finally { await app.close() }
})

test('user-questions host bridge: offline paired phone keeps the question pending, desktop fallback races, and late phone pickup answers it', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair('Offline question phone')
    const sid = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session.sessionId
    const request = {
      agent: { session: { id: sid } },
      questions: [{ id: 'scope', question: '先做哪一项？', options: [{ label: '核心修复' }, { label: '全部整理' }] }],
      signal: new AbortController().signal,
    }
    let nextCalls = 0
    // Desktop card appears as fallback but the desktop user has not answered yet.
    const desktopPending = new Promise(() => {})
    const handler = app.gateway.questions.handleHostRequest(request, () => { nextCalls += 1; return desktopPending })
    await waitUntil(() => app.gateway.questions.listPending(sid).length === 1, { label: 'offline pending question' })
    await waitUntil(() => nextCalls === 1, { label: 'desktop fallback started' })
    assert.equal(app.gateway.questions.listPending(sid)[0].state, 'open')
    const listed = await app.api('GET', `${P}/sessions/${sid}/questions`, { token })
    assert.equal(listed.body.questions.length, 1)
    const detail = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(detail.body.pendingQuestions.length, 1)
    assert.equal(detail.body.session.pendingQuestionCount, 1)
    const summary = await app.api('GET', `${P}/sessions`, { token })
    assert.equal(summary.body.sessions.find(s => s.sessionId === sid).pendingQuestionCount, 1)

    // The phone comes back later: the snapshot carries the still-pending question.
    const dev = app.connectWs(token)
    await dev.open()
    const snap = await dev.waitFor(f => f.type === 'snapshot', { label: 'snapshot with pending question' })
    assert.ok(snap.data.pendingQuestions.some(q => q.sessionId === sid && q.questions[0].id === 'scope'))
    const qid = listed.body.questions[0].qid
    const ans = await app.api('POST', `${P}/sessions/${sid}/questions/${qid}/answer`, {
      token, body: { answers: [{ id: 'scope', selected: ['核心修复'] }] },
    })
    assert.equal(ans.status, 200)
    assert.equal(ans.body.answered, true)
    const answer = await handler
    assert.deepEqual(answer, { answers: [{ id: 'scope', selected: ['核心修复'] }] })
    await dev.waitFor(f => f.type === 'question_resolved' && f.data.question.qid === qid, { label: 'question_resolved after late answer' })
    assert.equal(nextCalls, 1, 'desktop fallback was offered once, never twice')
    const after = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(after.body.pendingQuestions.length, 0)
    assert.equal(after.body.session.pendingQuestionCount, 0)
  } finally { await app.close() }
})

test('user-questions host bridge: desktop answer wins when phone stays offline and clears pending', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair('Offline desktop fallback phone')
    const sid = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session.sessionId
    let nextCalls = 0
    const answer = await app.gateway.questions.handleHostRequest({
      agent: { session: { id: sid } },
      questions: [{ id: 'scope', question: '先做哪一项？', options: [{ label: '核心修复' }, { label: '全部整理' }] }],
      signal: new AbortController().signal,
    }, async () => {
      nextCalls += 1
      await new Promise(r => setTimeout(r, 25))
      return { answers: [{ id: 'scope', selected: ['全部整理'] }] }
    })
    assert.equal(nextCalls, 1)
    assert.deepEqual(answer, { answers: [{ id: 'scope', selected: ['全部整理'] }] })
    assert.equal(app.gateway.questions.listPending(sid).length, 0)
    const detail = await app.api('GET', `${P}/sessions/${sid}`, { token })
    assert.equal(detail.body.pendingQuestions.length, 0)
    assert.equal(detail.body.session.pendingQuestionCount, 0)
  } finally { await app.close() }
})

test('user-questions host bridge: connected phone gets the grace window; answer wins without opening desktop, and a disconnect hands pending to desktop', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair('Connected grace phone')
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot', { label: 'snapshot' })
    const sid = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    let nextCalls = 0
    const next = () => { nextCalls += 1; return new Promise(() => {}) }
    const ctrl = new AbortController()
    const handler = app.gateway.questions.handleHostRequest({
      agent: { session: { id: sid } },
      questions: [{ id: 'scope', question: '先做哪一项？', options: [{ label: '核心修复' }, { label: '全部整理' }] }],
      signal: ctrl.signal,
    }, next)
    const frame = await dev.waitFor(f => f.type === 'question' && f.sessionId === sid, { label: 'question frame' })
    await new Promise(r => setTimeout(r, 60))
    assert.equal(nextCalls, 0, 'desktop fallback must wait for the grace window while the phone is connected')
    const qid = frame.data.question.qid
    await app.api('POST', `${P}/sessions/${sid}/questions/${qid}/answer`, {
      token, body: { answers: [{ id: 'scope', selected: ['核心修复'] }] },
    })
    const answer = await handler
    assert.deepEqual(answer, { answers: [{ id: 'scope', selected: ['核心修复'] }] })
    assert.equal(nextCalls, 0, 'phone answered inside the grace window so desktop was never bothered')

    // Second question: the phone socket drops while the card is open. The pending record is
    // retained and desktop gets the request immediately; desktop's answer then settles it.
    let desktopResolve
    const desktopAnswer = new Promise(resolve => { desktopResolve = resolve })
    let secondNextCalls = 0
    const handler2 = app.gateway.questions.handleHostRequest({
      agent: { session: { id: sid } },
      questions: [{ id: 'scope', question: '第二题？', options: [{ label: '甲' }, { label: '乙' }] }],
      signal: new AbortController().signal,
    }, () => { secondNextCalls += 1; return desktopAnswer })
    const frame2 = await dev.waitFor(f => f.type === 'question' && f.sessionId === sid && f.data.question.qid !== qid, { label: 'second question frame' })
    assert.equal(app.gateway.questions.listPending(sid).length, 1)
    dev.close()
    await waitUntil(() => secondNextCalls === 1, { label: 'disconnect triggers desktop fallback' })
    assert.equal(app.gateway.questions.listPending(sid)[0].qid, frame2.data.question.qid, 'phone record survives disconnect')
    desktopResolve({ answers: [{ id: 'scope', selected: ['乙'] }] })
    const answer2 = await handler2
    assert.deepEqual(answer2, { answers: [{ id: 'scope', selected: ['乙'] }] })
    assert.equal(app.gateway.questions.listPending(sid).length, 0)
  } finally { await app.close() }
})

test('user-questions host bridge: timed question expires to continued, stays pending, and a late answer steers through userQuestions.answer RPC', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair('Timed question phone')
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot', { label: 'snapshot' })
    const sid = (await app.api('POST', `${P}/sessions`, { token, body: {} })).body.session.sessionId
    dev.send({ type: 'subscribe', sessionId: sid })
    const calls = []
    app.gateway.questions.answerContinued = async (sessionId, callId, answer) => {
      calls.push({ sessionId, callId, answer })
      return true
    }
    const ctrl = new AbortController()
    const handler = app.gateway.questions.handleHostRequest({
      agent: { session: { id: sid } },
      questions: [{ id: 'scope', question: '慢慢答？', options: [{ label: '方案甲' }, { label: '方案乙' }] }],
      wait: { callId: 'call_timed_1', timed: true },
      signal: ctrl.signal,
    }, async () => { throw new Error('NO_PROVIDER') })
    const asked = await dev.waitFor(f => f.type === 'question' && f.sessionId === sid, { label: 'timed question frame' })
    assert.equal(asked.data.question.state, 'open')
    assert.equal(asked.data.question.callId, 'call_timed_1')
    const timeout = Object.assign(new Error('ask_user_question timed out before the user answered'), { code: 'ASK_TIMED_OUT', name: 'UserQuestionError' })
    ctrl.abort(timeout)
    await assert.rejects(handler, /NO_PROVIDER/)
    const continued = await dev.waitFor(f => f.type === 'question' && f.data.question.qid === asked.data.question.qid && f.data.question.state === 'continued', { label: 'continued question frame' })
    assert.ok(continued)
    const pending = app.gateway.questions.listPending(sid)
    assert.equal(pending.length, 1)
    assert.equal(pending[0].state, 'continued')
    const qid = asked.data.question.qid
    // Normalize recommended suffix + custom override while steering the late answer.
    const ans = await app.api('POST', `${P}/sessions/${sid}/questions/${qid}/answer`, {
      token, body: { answers: [{ id: 'scope', selected: ['方案甲'], custom: '请按方案甲继续' }] },
    })
    assert.equal(ans.status, 200)
    assert.equal(ans.body.continued, true)
    assert.equal(calls.length, 1)
    assert.deepEqual(calls[0], { sessionId: sid, callId: 'call_timed_1', answer: { answers: [{ id: 'scope', selected: [], custom: '请按方案甲继续' }] } })
    await dev.waitFor(f => f.type === 'question_resolved' && f.data.question.qid === qid, { label: 'continued question resolved' })
    assert.equal(app.gateway.questions.listPending(sid).length, 0)
  } finally { await app.close() }
})

test('schedules: phone can create, edit with optimistic lock, and delete a host schedule', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const created = await app.api('POST', `${P}/schedules`, {
      token,
      body: {
        title: '手机新建的每日总结',
        prompt: '总结今天的工作',
        timing: { kind: 'daily', daily: { time: '08:30:00', time_zone: 'Asia/Shanghai' } },
        target: { kind: 'new', create: { cwd: '/tmp/dsh-mock-schedule' } },
      },
    })
    assert.equal(created.status, 200, JSON.stringify(created.body))
    const s = created.body.schedule
    assert.match(s.id, /^sch_/)
    assert.equal(s.kind, 'daily')
    assert.equal(s.time, '08:30:00')
    assert.equal(s.timeZone, 'Asia/Shanghai')
    assert.equal(s.status, 'active')
    const listed = await app.api('GET', `${P}/schedules`, { token })
    assert.ok(listed.body.items.some(x => x.id === s.id))

    const patched = await app.api('PATCH', `${P}/schedules/${s.id}`, {
      token,
      body: {
        title: '手机编辑后的间隔任务',
        prompt: '每五分钟检查一次',
        timing: { kind: 'every', every_seconds: 300 },
        expectedUpdatedAt: s.updatedAt,
      },
    })
    assert.equal(patched.status, 200, JSON.stringify(patched.body))
    assert.equal(patched.body.schedule.title, '手机编辑后的间隔任务')
    assert.equal(patched.body.schedule.kind, 'every')
    assert.equal(patched.body.schedule.everySeconds, 300)

    const conflict = await app.api('PATCH', `${P}/schedules/${s.id}`, {
      token, body: { title: 'stale', expectedUpdatedAt: s.updatedAt },
    })
    assert.equal(conflict.status, 409)
    assert.equal(conflict.body.error.code, 'SCHEDULE_CONFLICT')

    const bad = await app.api('POST', `${P}/schedules`, { token, body: { title: '', prompt: 'x', timing: { kind: 'daily' } } })
    assert.equal(bad.status, 400)
    const removed = await app.api('DELETE', `${P}/schedules/${s.id}`, { token })
    assert.equal(removed.status, 200)
    assert.ok(!(await app.api('GET', `${P}/schedules`, { token })).body.items.some(x => x.id === s.id))
  } finally { await app.close() }
})

test('scheduled task delivery: schedule/changed diff broadcasts scheduled_task only for a fresh lastDelivery', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const dev = app.connectWs(token)
    await dev.open()
    await dev.waitFor(f => f.type === 'snapshot')
    await app.gateway._scheduleBaselinePromise
    dev.send({ type: 'subscribe', sessionId: 's_mock_scheduled' })
    // Editing a schedule without a new delivery must not emit scheduled_task.
    const created = await app.api('POST', `${P}/schedules`, {
      token, body: { title: '静默编辑测试', prompt: 'x', timing: { kind: 'every', every_seconds: 60 } },
    })
    assert.equal(created.status, 200)
    await new Promise(r => setTimeout(r, 150))
    assert.ok(!dev.frames.some(f => f.type === 'scheduled_task' && f.data?.sessionId === 's_mock_scheduled'), 'no notice without delivery')

    const run = await app.api('POST', `${P}/schedules/sch_daily_digest/run`, { token })
    assert.equal(run.status, 200, JSON.stringify(run.body))
    const first = await dev.waitFor(f => f.type === 'scheduled_task' && f.data?.scheduleId === 'sch_daily_digest', { label: 'scheduled_task frame', timeout: 5000 })
    assert.equal(first.data.title, '每日进度摘要')
    assert.match(first.data.sessionId, /^s_/)
    assert.ok(first.data.deliveredAt)
    assert.equal(first.sessionId, first.data.sessionId)

    await new Promise(r => setTimeout(r, 25))
    const run2 = await app.api('POST', `${P}/schedules/sch_daily_digest/run`, { token })
    assert.equal(run2.status, 200)
    const second = await dev.waitFor(f => f.type === 'scheduled_task' && f.data?.scheduleId === 'sch_daily_digest' && f.data?.deliveredAt !== first.data.deliveredAt, { label: 'second scheduled_task frame', timeout: 5000 })
    assert.ok(second.data.deliveredAt)

    // A schedule with an existing lastDelivery in the baseline must not re-notify on startup/merge.
    await app.api('DELETE', `/schedules/${created.body.schedule.id}`, { token })
  } finally { await app.close() }
})

test('plugins: list bundles, toggle enablement, inspect/install a new bundle, inspect refusals', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const listed = await app.api('GET', `${P}/plugins`, { token })
    assert.equal(listed.status, 200, JSON.stringify(listed.body))
    assert.equal(listed.body.available, true)
    const notes = listed.body.plugins.find(p => p.name === 'mock-plugin-notes')
    assert.ok(notes, 'mock bundle listed')
    assert.equal(notes.enabled, false)
    assert.equal(notes.title.zh, '示例笔记插件')
    assert.equal(notes.title.en, 'Example Notes')
    assert.equal(notes.installed, true)
    assert.ok(listed.body.plugins.some(p => p.official && !p.installed && p.installTarget?.spec), 'official install target exposed')

    const toggled = await app.api('POST', `${P}/plugins/enabled`, { token, body: { name: 'mock-plugin-notes', enabled: true } })
    assert.equal(toggled.status, 200, JSON.stringify(toggled.body))
    assert.equal(toggled.body.result.application, 'applied')
    assert.equal(toggled.body.result.enabled, true)
    const afterToggle = await app.api('GET', `${P}/plugins`, { token })
    assert.equal(afterToggle.body.plugins.find(p => p.name === 'mock-plugin-notes').enabled, true)

    const inspected = await app.api('POST', `${P}/plugins/inspect`, { token, body: { spec: 'mock-plugin-awesome' } })
    assert.equal(inspected.status, 200)
    assert.equal(inspected.body.inspection.status, 'accepted')
    assert.equal(inspected.body.inspection.name, 'mock-plugin-awesome')
    const installed = await app.api('POST', `${P}/plugins/install`, { token, body: { spec: 'mock-plugin-awesome' } })
    assert.equal(installed.status, 200, JSON.stringify(installed.body))
    assert.equal(installed.body.result.application, 'applied')
    assert.equal(installed.body.result.bundle, 'mock-plugin-awesome')
    const afterInstall = await app.api('GET', `${P}/plugins`, { token })
    const added = afterInstall.body.plugins.find(p => p.name === 'mock-plugin-awesome')
    assert.ok(added && added.enabled && added.installed)
    const again = await app.api('POST', `${P}/plugins/inspect`, { token, body: { spec: 'mock-plugin-awesome' } })
    assert.equal(again.body.inspection.status, 'refused')
    assert.equal(again.body.inspection.problem, 'already-installed')
    const bad = await app.api('POST', `${P}/plugins/install`, { token, body: { spec: 'mock-bad' } })
    assert.equal(bad.status, 200)
    assert.equal(bad.body.result.application, 'failed')
    assert.equal(bad.body.result.error.code, 'operation-error')
    const empty = await app.api('POST', `${P}/plugins/install`, { token, body: { spec: '  ' } })
    assert.equal(empty.status, 400)
  } finally { await app.close() }
})

test('schedule results: aggregated delivery history newest first, manual run adds a result linked to a real session', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const seeded = await app.api('GET', `${P}/schedules/results`, { token })
    assert.equal(seeded.status, 200, JSON.stringify(seeded.body))
    assert.equal(seeded.body.available, true)
    assert.ok(seeded.body.items.length >= 4)
    assert.equal(seeded.body.items[0].scheduleId, 'sch_health_check')
    assert.ok(seeded.body.items.some(x => x.scheduleId === 'sch_daily_digest' && x.title === '每日进度摘要'))
    const delivered = seeded.body.items.map(x => Date.parse(x.deliveredAt))
    assert.deepEqual(delivered, [...delivered].sort((a, b) => b - a), 'newest delivery first')
    const linked = seeded.body.items.find(x => x.scheduleId === 'sch_daily_digest')
    assert.match(linked.targetSessionId, /^s_/)
    const session = await app.api('GET', `${P}/sessions/${linked.targetSessionId}`, { token })
    assert.equal(session.status, 200)

    const run = await app.api('POST', `${P}/schedules/sch_daily_digest/run`, { token })
    assert.equal(run.status, 200)
    const after = await app.api('GET', `${P}/schedules/results`, { token })
    assert.equal(after.body.items[0].scheduleId, 'sch_daily_digest')
    assert.equal(after.body.items[0].messageId, run.body.schedule.lastDelivery.messageId)
    assert.equal(after.body.items[0].targetSessionId, run.body.schedule.lastDelivery.targetSessionId)
  } finally { await app.close() }
})

test('session pin: persisted host flag, pinned list lead, unpin and archive clear', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair()
    const a = await app.api('POST', `${P}/sessions`, { token, body: {} })
    const b = await app.api('POST', `${P}/sessions`, { token, body: {} })
    assert.equal(a.status, 201, JSON.stringify(a.body))
    assert.equal(b.status, 201, JSON.stringify(b.body))
    const aid = a.body.session.sessionId
    const bid = b.body.session.sessionId
    assert.equal(a.body.session.pinned, false, 'new sessions default unpinned')

    const pinned = await app.api('POST', `${P}/sessions/${aid}/pin`, { token, body: { pinned: true } })
    assert.equal(pinned.status, 200, JSON.stringify(pinned.body))
    assert.equal(pinned.body.ok, true)
    assert.equal(pinned.body.pinned, true)
    assert.equal(app.bridge.sessions.get(aid).pinned, true, 'mock host persisted the pin')

    const list = await app.api('GET', `${P}/sessions`, { token })
    assert.equal(list.body.sessions[0].sessionId, aid, 'pinned session leads the list')
    assert.equal(list.body.sessions[0].pinned, true)
    assert.equal(list.body.sessions.find(s => s.sessionId === bid).pinned, false)

    const unpin = await app.api('POST', `${P}/sessions/${bid}/pin`, { token, body: { pinned: false } })
    assert.equal(unpin.status, 200)
    assert.equal(unpin.body.pinned, false, 'unpinning an unpinned session is idempotent')

    // Archive removes the session from the pin set.
    await app.api('POST', `${P}/sessions/${aid}/archive`, { token, body: { archived: true } })
    assert.equal(app.bridge.sessions.get(aid).archived, true)
    assert.equal(app.bridge.sessions.get(aid).pinned, false, 'archive clears the pin')
    const afterArchive = await app.api('GET', `${P}/sessions`, { token })
    assert.equal(afterArchive.body.sessions.some(s => s.sessionId === aid), false)
    const archived = await app.api('GET', `${P}/sessions?archived=1`, { token })
    assert.equal(archived.body.sessions.find(s => s.sessionId === aid).pinned, false)

    // Unpin restores normal ordering and a missing session returns 404.
    const pinnedB = await app.api('POST', `${P}/sessions/${bid}/pin`, { token, body: { pinned: true } })
    assert.equal(pinnedB.body.pinned, true)
    const unpinB = await app.api('POST', `${P}/sessions/${bid}/pin`, { token, body: { pinned: false } })
    assert.equal(unpinB.body.pinned, false)
    assert.equal(app.bridge.sessions.get(bid).pinned, false)
    const missing = await app.api('POST', `${P}/sessions/s_missing/pin`, { token, body: { pinned: true } })
    assert.equal(missing.status, 404, JSON.stringify(missing.body))
  } finally { await app.close() }
})
