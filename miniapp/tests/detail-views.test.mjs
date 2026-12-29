import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'

const buyer = { role: 'user', role_version: '1'.repeat(64), status: 1, can_enter: true }
const staff = { ...buyer, role: 'staff', role_version: '2'.repeat(64) }
function session(replies) {
  const s = accountRuntime('detail-views', 'createDetailView', replies)
  s.profile.value = { user_no: 'a' }
  return s
}

test('only recording a visible result logs, one event per user and target across refreshes', async () => {
  const later = delayed(ok({ recorded: true }))
  const s = session([later.handler, ok({ recorded: true }), ok({ recorded: true })])
  const view = s.createDetailView()
  const show = view('services', 2, 5)
  assert.equal(s.calls.length, 0)
  const first = show()
  await later.started
  const second = view('services', 2, 5)()
  assert.equal(s.calls.length, 1)
  later.release()
  assert.deepEqual(await Promise.all([first, second, show()]), [true, true, true])
  assert.equal(s.calls.length, 1)
  const call = s.calls[0]
  assert.equal(call.method, 'POST')
  assert.match(call.url, /\/services\/2\/view$/)
  assert.deepEqual(plain(call.data), { event_id: call.data.event_id, area_id: 5 })
  assert.match(call.data.event_id, /^view_[a-z0-9]{20,48}$/)
  assert.equal(await view('people', 2, 5)(), true)
  assert.equal(await s.createDetailView()('services', 2, 5)(), true)
  assert.equal(new Set(s.calls.map(r => r.data.event_id)).size, 3)
})

test('late displays are dropped for a new account, role, app or failed eligibility', async () => {
  const s = session([ok(buyer), ok({ recorded: true }), ok(staff)])
  const view = s.createDetailView()
  for (const params of [['services', 0, 1], ['people', 2, '4'], ['patients', 1, 1]]) assert.equal(view(...params), null)
  const show = () => view('people', 3, 4)
  const early = show()
  s.app.value = 'testB'
  assert.equal(await early(), false)
  s.app.value = 'testA'
  s.profile.value = { user_no: 'b' }
  assert.equal(await early(), false)
  s.profile.value = { user_no: 'a' }
  const role = await s.readSessionRole()
  assert.equal(await early(), false)
  const rendered = show()
  assert.equal(await rendered(), true)
  assert.equal(s.calls[1].header['X-Role-Version'], buyer.role_version)
  await s.switchSessionRole(role, 'staff')
  assert.equal(await rendered(), false)
  assert.equal(await view('services', 5, 3)(), false)
  assert.equal(s.calls.length, 3)
})

test('a failed acknowledgment never blocks browsing, retry only on display with the same event', async () => {
  const s = session([new Error('offline'), ok({ recorded: 'true' }), ok({ recorded: true })])
  const view = s.createDetailView()
  const show = () => view('services', 8, 4)()
  assert.equal(await show(), false)
  assert.equal(await show(), false)
  assert.equal(await show(), true)
  assert.equal(s.calls.length, 3)
  assert.equal(new Set(s.calls.map(r => r.data.event_id)).size, 1)
})
