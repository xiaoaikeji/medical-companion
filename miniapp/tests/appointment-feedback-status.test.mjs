import assert from 'node:assert/strict'
import test from 'node:test'
import { accountRuntime, ok, delayed, credential, plain } from './account-runtime.mjs'

const number = '000123456789'
const target = { owner: 'a', number, version: 7 }
const submitted = { number, version: 7, required: true, status: 'submitted', access: 'unverified' }
const skipped = { number, version: 7, required: false, status: 'skipped', access: 'not_applicable' }
const role = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const staff = { ...role, role: 'staff', role_version: 'b'.repeat(64) }

function runtime(replies, ...args) {
  const app = accountRuntime('appointment-feedback-status', 'readAppointmentFeedbackStatus', replies, ...args)
  app.profile.value = { user_no: 'a' }
  return app
}

test('read fresh status for the original order only, without identifiers in the query or permission to read content', async () => {
  for (const data of [submitted, { ...submitted, required: false }, skipped]) {
    const rt = runtime([ok(role), ok(data), ok(data)])
    const user = await rt.readSessionRole()
    for (let i = 1; i <= 2; i++) {
      const row = await rt.asBuyer(user, rt.readAppointmentFeedbackStatus, target)
      assert.deepEqual(plain(row), data)
      assert.ok(Object.isFrozen(row))
      assert.equal(rt.calls[i].method, 'GET')
      assert.ok(rt.calls[i].url.endsWith('/appointments/' + number + '/feedback/status'))
      assert.equal(rt.calls[i].data, undefined)
      assert.equal(rt.calls[i].header['X-Role-Version'], role.role_version)
    }
    assert.equal(rt.writes.length, 0)
  }
})

test('no guest, preview, changed account or application, injected grant, patient id or invalid target reaches the route', async () => {
  const app = runtime([])
  for (const change of [{ owner: 'b' }, { authorized: true }, { patient_id: 1 }, { number: 123456789012 },
    { number: '1?photo=1' }, { version: -0 }, { version: 1e20 }, { version: '7' }]) {
    await assert.rejects(app.readAppointmentFeedbackStatus({ ...target, ...change }))
  }
  await assert.rejects(app.readAppointmentFeedbackStatus(target, true))
  assert.equal(app.calls.length, 0)
  for (const rt of [runtime([], null), runtime([], credential('a'), 'testB'),
    runtime([], credential('a'), 'testA', { demo: true })]) {
    await assert.rejects(rt.readAppointmentFeedbackStatus(target))
    assert.equal(rt.calls.length, 0)
  }
})

test('reject a mismatched revision, hidden payload, grant, or inconsistent submission result', async () => {
  const invalid = [null, {}, { ...skipped, required: true }, { ...skipped, access: 'unverified' },
    ...[{ number: '000123456788' }, { version: 6 }, { version: 8 }, { required: 1 }, { status: 'completed' },
      { access: 'granted' }, { photos: [] }, { feedback: 'private' }, { photo_count: 1 }].map(change => ({ ...submitted, ...change }))]
  const rt = runtime(invalid.map(ok))
  for (const item of invalid) await assert.rejects(rt.readAppointmentFeedbackStatus(target), /未获确认/)
  assert.equal(rt.calls.length, invalid.length)
  assert.equal(rt.writes.length, 0)
})

test('delayed status does not follow an application, buyer or staff change', async () => {
  for (const swap of ['staff', 'buyer', 'app']) {
    const gate = delayed(ok(submitted))
    const rt = runtime([ok(role), gate.handler, ok(staff)])
    const user = await rt.readSessionRole()
    const request = rt.asBuyer(user, rt.readAppointmentFeedbackStatus, target)
    await gate.started
    if (swap === 'staff') await rt.switchSessionRole(user, 'staff')
    if (swap === 'buyer') rt.profile.value = { user_no: 'b' }
    if (swap === 'app') rt.app.value = 'testB'
    gate.release()
    await assert.rejects(request)
    assert.equal(rt.writes.length, 0)
  }
})
