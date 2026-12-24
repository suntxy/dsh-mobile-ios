import test from 'node:test'
import assert from 'node:assert/strict'
import { boot } from './helpers.js'

const P = '/mobile-api/v1'

test('health advertises schedules feature', async () => {
  const app = await boot()
  try {
    const health = await app.api('GET', `${P}/health`)
    assert.equal(health.status, 200)
    assert.equal(health.body.features.schedules, true)
  } finally {
    await app.close()
  }
})

test('schedules: list seeded items with full shape', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair('iPhone Schedules')
    const res = await app.api('GET', `${P}/schedules`, { token })
    assert.equal(res.status, 200)
    assert.equal(res.body.available, true)
    assert.equal(res.body.total, 3)
    assert.equal(res.body.shown, 3)
    assert.ok(Array.isArray(res.body.items))
    const byId = Object.fromEntries(res.body.items.map(i => [i.id, i]))
    assert.equal(byId.sch_daily_digest.status, 'active')
    assert.equal(byId.sch_daily_digest.kind, 'daily')
    assert.equal(byId.sch_daily_digest.title, '每日进度摘要')
    assert.equal(byId.sch_daily_digest.timeZone, 'Asia/Shanghai')
    assert.equal(byId.sch_daily_digest.target.kind, 'new')
    assert.ok(byId.sch_daily_digest.scheduledAt)
    assert.equal(byId.sch_health_check.status, 'paused')
    assert.equal(byId.sch_health_check.kind, 'cron')
    assert.equal(byId.sch_health_check.expression, '0 */6 * * *')
    assert.equal(byId.sch_health_check.target.kind, 'new_once')
    assert.equal(byId.sch_weekly_review.status, 'ended')
    assert.equal(byId.sch_weekly_review.kind, 'weekly')
    assert.deepEqual(byId.sch_weekly_review.weekdays, [5])
    assert.equal(byId.sch_weekly_review.time, '18:00:00')
  } finally {
    await app.close()
  }
})

test('schedules: run, pause/resume, delete and error mapping', async () => {
  const app = await boot()
  try {
    const { token } = await app.pair('iPhone Schedules Ops')

    // run an active schedule -> lastDelivery recorded
    const run = await app.api('POST', `${P}/schedules/sch_daily_digest/run`, { token })
    assert.equal(run.status, 200)
    assert.equal(run.body.ok, true)
    assert.equal(run.body.schedule.id, 'sch_daily_digest')
    assert.ok(run.body.schedule.lastDelivery, 'lastDelivery set after run')
    assert.ok(run.body.schedule.lastDelivery.deliveredAt)

    // paused -> active -> paused
    const resume = await app.api('POST', `${P}/schedules/sch_health_check/active`, { token, body: { active: true } })
    assert.equal(resume.status, 200)
    assert.equal(resume.body.schedule.status, 'active')
    const pause = await app.api('POST', `${P}/schedules/sch_health_check/active`, { token, body: { active: false } })
    assert.equal(pause.status, 200)
    assert.equal(pause.body.schedule.status, 'paused')

    // ended schedule cannot run or toggle -> 409 SCHEDULE_CONFLICT
    const runEnded = await app.api('POST', `${P}/schedules/sch_weekly_review/run`, { token })
    assert.equal(runEnded.status, 409)
    assert.equal(runEnded.body.error.code, 'SCHEDULE_CONFLICT')
    const toggleEnded = await app.api('POST', `${P}/schedules/sch_weekly_review/active`, { token, body: { active: true } })
    assert.equal(toggleEnded.status, 409)
    assert.equal(toggleEnded.body.error.code, 'SCHEDULE_CONFLICT')

    // invalid active body -> 400
    const badBody = await app.api('POST', `${P}/schedules/sch_health_check/active`, { token, body: { active: 'yes' } })
    assert.equal(badBody.status, 400)

    // unknown id -> 404 SCHEDULE_NOT_FOUND
    for (const [method, path, body] of [
      ['POST', `${P}/schedules/nope/run`, undefined],
      ['POST', `${P}/schedules/nope/active`, { active: true }],
      ['DELETE', `${P}/schedules/nope`, undefined],
    ]) {
      const missing = await app.api(method, path, { token, body })
      assert.equal(missing.status, 404, `${method} ${path}`)
      assert.equal(missing.body.error.code, 'SCHEDULE_NOT_FOUND')
    }

    // delete then gone
    const del = await app.api('DELETE', `${P}/schedules/sch_weekly_review`, { token })
    assert.equal(del.status, 200)
    assert.equal(del.body.ok, true)
    assert.equal(del.body.deleted, true)
    const after = await app.api('GET', `${P}/schedules`, { token })
    assert.equal(after.body.total, 2)
    assert.ok(!after.body.items.some(i => i.id === 'sch_weekly_review'))
    const reDelete = await app.api('DELETE', `${P}/schedules/sch_weekly_review`, { token })
    assert.equal(reDelete.status, 404)
  } finally {
    await app.close()
  }
})

test('schedules: auth, permissions and host without schedule service', async () => {
  const app = await boot()
  try {
    // unauthenticated -> 401
    const noAuth = await app.api('GET', `${P}/schedules`)
    assert.equal(noAuth.status, 401)
    assert.equal(noAuth.body.error.code, 'UNAUTHORIZED')

    const { token, deviceId } = await app.pair('iPhone Schedules Perm')

    // allowInput false -> read still allowed, writes denied
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowInput: false } } })
    const list = await app.api('GET', `${P}/schedules`, { token })
    assert.equal(list.status, 200)
    const runDenied = await app.api('POST', `${P}/schedules/sch_daily_digest/run`, { token })
    assert.equal(runDenied.status, 403)
    assert.equal(runDenied.body.error.code, 'PERMISSION_DENIED')
    const toggleDenied = await app.api('POST', `${P}/schedules/sch_daily_digest/active`, { token, body: { active: false } })
    assert.equal(toggleDenied.status, 403)
    const delDenied = await app.api('DELETE', `${P}/schedules/sch_daily_digest`, { token })
    assert.equal(delDenied.status, 403)

    // restore and simulate a bridge without schedule support
    await app.api('PATCH', `${P}/admin/devices/${deviceId}`, { body: { permissions: { allowInput: true } } })
    const savedSchedules = app.bridge.schedules
    const savedRun = app.bridge.runSchedule
    const savedActive = app.bridge.setScheduleActive
    const savedDelete = app.bridge.deleteSchedule
    app.bridge.schedules = undefined
    app.bridge.runSchedule = undefined
    app.bridge.setScheduleActive = undefined
    app.bridge.deleteSchedule = undefined

    const health = await app.api('GET', `${P}/health`)
    assert.equal(health.body.features.schedules, false)
    const empty = await app.api('GET', `${P}/schedules`, { token })
    assert.equal(empty.status, 200)
    assert.equal(empty.body.available, false)
    assert.deepEqual(empty.body.items, [])
    const unsupported = await app.api('POST', `${P}/schedules/sch_daily_digest/run`, { token })
    assert.equal(unsupported.status, 409)
    assert.equal(unsupported.body.error.code, 'SCHEDULE_UNSUPPORTED')

    app.bridge.schedules = savedSchedules
    app.bridge.runSchedule = savedRun
    app.bridge.setScheduleActive = savedActive
    app.bridge.deleteSchedule = savedDelete
  } finally {
    await app.close()
  }
})
