import { test } from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, expired, credential } from './account-runtime.mjs'

const methods = ['readAppointmentMaterialReview', 'supplyAppointmentMaterial', 'decideAppointmentMaterial']
const number = '261229000001'
const target = (version = 3) => ({ number, version, owner: 'a' })
const first = { number, version: 3, patient_id: 8, patient_version: 1, required: [1, 2], missing: [2], pending: [2],
  authorized: [], can_supply: true, assignee: null, confirmation: 'review-a' }
const saved = { number, version: 4, patient_id: 8, patient_version: 2, type: 2, saved: true }
const accepted = { ...first, version: 5, patient_version: 2, missing: [], can_supply: false, assignee: { id: 7, nickname: '接单人' },
  confirmation: 'review-b' }
const granted = { number, version: 6, patient_id: 8, patient_version: 2, type: 2, allowed: true }
const ready = { ...accepted, version: 6, pending: [], authorized: [2], confirmation: 'review-c' }
const revoked = { ...granted, version: 7, allowed: false }

function start(replies, options = {}) {
  const rt = accountRuntime('appointment-materials', methods, replies, credential('a'), 'testA', options)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('one missing item does not grant access, each original-order decision requires another reviewed state', async () => {
  const rt = start([ok({ ...first, phone: 'private', id_number: 'secret' }), ok(saved),
    ok({ ...accepted, assignee: { ...accepted.assignee, phone: 'private' } }), ok(granted), ok(ready), ok(revoked)])
  const view = await rt.readAppointmentMaterialReview(number)
  assert.doesNotMatch(JSON.stringify(view), /private|secret|review-a|confirmation/)
  assert.ok(Object.isFrozen(view) && Object.isFrozen(view.pending))
  await assert.rejects(rt.decideAppointmentMaterial(target(), view, 2, true))
  await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 1, 'TEST-NO'))
  assert.deepEqual(plain(await rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-FILL')), saved)
  await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-RETRY'))
  const current = await rt.readAppointmentMaterialReview(number)
  assert.deepEqual(plain(current.assignee), accepted.assignee)
  await assert.rejects(rt.decideAppointmentMaterial(target(5), current, 1, true))
  await assert.rejects(rt.decideAppointmentMaterial(target(5), current, 2, false))
  assert.deepEqual(plain(await rt.decideAppointmentMaterial(target(5), current, 2, true)), granted)
  const reviewed = await rt.readAppointmentMaterialReview(number)
  await assert.rejects(rt.decideAppointmentMaterial(target(6), reviewed, 2, true))
  assert.deepEqual(plain(await rt.decideAppointmentMaterial(target(6), reviewed, 2, false)), revoked)
  assert.deepEqual(rt.calls.map(c => c.url.split('/appointments/')[1]), ['review', 'supply', 'review', 'consent', 'review', 'consent']
    .map(action => number + '/materials/' + action))
  assert.deepEqual(plain(rt.calls.map(c => c.data)), [null,
    { confirmation: first.confirmation, version: 3, patient_id: 8, patient_version: 1, insurance_number: 'TEST-FILL' }, null,
    { confirmation: accepted.confirmation, version: 5, patient_id: 8, patient_version: 2, type: 2, allow: true }, null,
    { confirmation: ready.confirmation, version: 6, patient_id: 8, patient_version: 2, type: 2, allow: false }])
  assert.equal(rt.writes.length, 0)
})

test('a forged or copied target, blank value, wrong item, unverified renewal or demo does not send', async () => {
  const rt = start([ok(first), ok(accepted)])
  await assert.rejects(rt.readAppointmentMaterialReview(number + '?as_worker=1'))
  const view = await rt.readAppointmentMaterialReview(number)
  for (const value of [null, '', ' ', false, 'x\n', 'x'.repeat(33)]) {
    await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 2, value))
  }
  await assert.rejects(rt.supplyAppointmentMaterial(target(), plain(view), 2, 'TEST'))
  const current = await rt.readAppointmentMaterialReview(number)
  for (const bad of [{ owner: 'b' }, { version: 4 }, { number: '261229000002' }]) {
    await assert.rejects(rt.decideAppointmentMaterial({ ...target(5), ...bad }, current, 2, true))
  }
  for (const value of [0, 1, 'false', null, undefined]) {
    await assert.rejects(rt.decideAppointmentMaterial(target(5), current, 2, value))
  }
  rt.unverifiedRenewals.value++
  await assert.rejects(rt.decideAppointmentMaterial(target(5), current, 2, true))
  assert.equal(rt.calls.length, 2)
  const demo = start([ok(first)], { demo: true })
  await assert.rejects(demo.readAppointmentMaterialReview(number))
  assert.equal(demo.calls.length, 0)
})

test('invalid grants, inconsistent checklists and wrong readbacks must not produce a receipt', async () => {
  for (const bad of [{ number: '261229000002' }, { patient_id: 0 }, { patient_version: -1 }, { required: [2, 2] },
    { required: [1] }, { missing: [3] }, { pending: null }, { authorized: [2] }, { authorized: [1] }, { required: [] },
    { can_supply: null }, { confirmation: ' ' }, { assignee: { id: 1 } }]) {
    await assert.rejects(start([ok({ ...first, ...bad })]).readAppointmentMaterialReview(number))
  }
  for (const bad of [{ type: 1 }, { patient_id: 1 }, { number: '261229000002' }, { version: 3 }, { patient_version: 1 },
    { saved: false }]) {
    const rt = start([ok(first), ok({ ...saved, ...bad })])
    const view = await rt.readAppointmentMaterialReview(number)
    await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-NEW'))
  }
  for (const bad of [{ type: 1 }, { version: 5 }, { patient_version: 3 }, { allowed: false }]) {
    const rt = start([ok(accepted), ok({ ...granted, ...bad })])
    const current = await rt.readAppointmentMaterialReview(number)
    await assert.rejects(rt.decideAppointmentMaterial(target(5), current, 2, true))
  }
})

test('double taps, delayed writes, switched accounts, disconnects and 401s cannot replay material submissions', async () => {
  for (const change of [rt => { rt.app.value = 'testB' }, rt => { rt.profile.value = { user_no: 'b' } },
    rt => { rt.unverifiedRenewals.value++ }, rt => { rt.configurationStatus.value = 'disabled' }, rt => rt.signOut()]) {
    const reply = delayed(ok(saved))
    const rt = start([ok(first), reply.handler])
    const view = await rt.readAppointmentMaterialReview(number)
    const pending = rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-NEW')
    await reply.started
    await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-RETRY'))
    await change(rt)
    reply.release()
    await assert.rejects(pending)
    assert.equal(rt.calls.filter(c => c.method === 'POST').length, 1)
  }
  for (const replies of [[expired, ok(credential('a'))], [new Error('offline')], [{ statusCode: 409 }]]) {
    const rt = start([ok(first), ...replies, ok(saved)])
    const view = await rt.readAppointmentMaterialReview(number)
    await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-NEW'))
    await assert.rejects(rt.supplyAppointmentMaterial(target(), view, 2, 'TEST-RETRY'))
    assert.equal(rt.calls.filter(c => c.url.endsWith('supply')).length, 1)
    assert.doesNotMatch(JSON.stringify(rt.writes), /TEST-NEW|review-a/)
  }
})
