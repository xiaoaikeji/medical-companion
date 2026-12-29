import { test } from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, expired, credential } from './account-runtime.mjs'

const names = ['readAppointmentOvertime', 'previewOvertime', 'proposeOvertime', 'respondToOvertime', 'createOvertimeSupplement']
const number = '261229000123'
const segment = '261229000456'
const target = (version = 3) => ({ number, version, owner: 'a' })
const plan = { minutes: 60, unit_minutes: 30, unit_cents: 1800, units: 2, payable: 3600,
  start_at: '2027-01-02T01:00:00.000Z', end_at: '2027-01-02T02:00:00.000Z' }
const empty = { number, version: 3, expected_end: plan.start_at, from: null, approved: false, plan: null, confirmation: null }
const preview = { number, version: 3, plan, confirmation: 'a'.repeat(64) }
const buyer = { ...empty, version: 4, from: 'buyer', plan, confirmation: 'b'.repeat(64) }
const worker = { ...buyer, from: 'worker' }
const agreed = { ...buyer, version: 5, approved: true, confirmation: 'c'.repeat(64) }
const supplement = { number, version: 6, segment_number: segment, segment_version: 0, minutes: 60,
  amount_due: 3600, expires_at: '2027-01-02T01:15:00.000Z' }

function start(replies, options) {
  const rt = accountRuntime('appointment-overtime', names, replies, credential('a'), 'testA', options)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('a rounded preview needs an explicit proposal and approval before creating a separate unpaid segment', async () => {
  const rt = start([ok(empty), ok({ ...preview, plan: { ...plan, internal: 1 } }), ok(buyer), ok(agreed), ok({ ...supplement, ticket: 'hidden' })])
  assert.deepEqual(plain(await rt.readAppointmentOvertime(number)), empty)
  const offer = await rt.previewOvertime(target(), 31)
  assert.deepEqual(plain(offer), preview)
  assert.ok(Object.isFrozen(offer) && Object.isFrozen(offer.plan))
  const current = await rt.proposeOvertime(target(), offer)
  assert.deepEqual(plain(current), buyer)
  await assert.rejects(rt.respondToOvertime(target(4), current, 'agree'))
  await assert.rejects(rt.createOvertimeSupplement(target(4), current))
  const approved = await rt.readAppointmentOvertime(number)
  assert.deepEqual(plain(await rt.createOvertimeSupplement(target(5), approved)), supplement)
  await assert.rejects(rt.createOvertimeSupplement(target(5), approved))
  assert.deepEqual(rt.calls.map(c => c.url.split('/appointments/')[1]), ['', '/preview', '/proposal', '', '/purchase']
    .map(path => number + '/overtime' + path))
  assert.deepEqual(plain(rt.calls.map(c => c.data)), [null, { version: 3, minutes: 31 },
    { version: 3, minutes: 60, payable: 3600, confirmation: preview.confirmation }, null,
    { version: 5, minutes: 60, payable: 3600, confirmation: agreed.confirmation }])
  assert.equal(rt.writes.length, 0)
})

test('buyers can accept a worker proposal or decline without buying', async () => {
  for (const [from, decision] of [[worker, 'agree'], [worker, 'decline'], [buyer, 'decline'], [agreed, 'decline']]) {
    const result = { ...(decision === 'agree' ? { ...agreed, from: 'worker' } : empty), version: from.version + 1 }
    const rt = start([ok(from), ok(result)])
    const current = await rt.readAppointmentOvertime(number)
    const row = await rt.respondToOvertime(target(from.version), current, decision)
    assert.deepEqual(plain(row), result)
    assert.deepEqual(plain(rt.calls[1].data), { decision, version: from.version, minutes: 60, payable: 3600, confirmation: from.confirmation })
    assert.equal(rt.calls.length, 2)
  }
})

test('no consent from copied state, another device context, stale version or other order', async () => {
  const rt = start([ok(agreed)])
  const current = await rt.readAppointmentOvertime(number)
  for (const change of [{ version: 4 }, { number: segment }, { owner: 'b' }]) {
    await assert.rejects(rt.createOvertimeSupplement({ ...target(5), ...change }, current))
  }
  await assert.rejects(rt.createOvertimeSupplement(target(5), plain(current)))
  await assert.rejects(rt.proposeOvertime(target(5), current))
  await assert.rejects(rt.respondToOvertime(target(5), current, 'agree'))
  rt.unverifiedRenewals.value++
  await assert.rejects(rt.createOvertimeSupplement(target(5), current))
  assert.equal(rt.calls.length, 1)
})

test('no malformed minutes, unrecognized actions, foreign app or demo writes', async () => {
  const rt = start([ok(worker)])
  for (const value of [0, '30', null, 1.1, -1, 2147483648]) await assert.rejects(rt.previewOvertime(target(), value))
  await assert.rejects(rt.readAppointmentOvertime(number + '?as_worker=1'))
  await assert.rejects(rt.previewOvertime(target(), 30, { worker: true }))
  const current = await rt.readAppointmentOvertime(number)
  await assert.rejects(rt.respondToOvertime(target(4), current, 'accept'))
  rt.app.value = 'another'
  await assert.rejects(rt.respondToOvertime(target(4), current, 'agree'))
  assert.equal(rt.calls.length, 1)
  const demo = start([], { demo: true })
  await assert.rejects(demo.previewOvertime(target(), 30))
  assert.equal(demo.calls.length, 0)
})

test('never infers a bargain from wrong units, price, window, origin or original booking', async () => {
  for (const change of [{ minutes: 30 }, { payable: 3500 }, { unit_cents: 0 }, { units: 2.5 }, { end_at: plan.start_at }, { start_at: 'bad' }]) {
    const rt = start([ok({ ...preview, plan: { ...plan, ...change } })])
    await assert.rejects(rt.previewOvertime(target(), 31))
  }
  await assert.rejects(start([ok(preview)]).previewOvertime(target(), 10))
  for (const change of [{ number: segment }, { from: 'admin' }, { expected_end: plan.end_at }, { plan: null },
    { approved: 1 }, { confirmation: 'bad' }, { from: null }]) {
    await assert.rejects(start([ok({ ...worker, ...change })]).readAppointmentOvertime(number))
  }
})

test('a new supplement must be separate, unpaid and consistent with the accepted plan', async () => {
  for (const change of [{ number: segment }, { segment_number: number }, { segment_version: -1 }, { version: 5 },
    { amount_due: 0 }, { minutes: 30 }, { expires_at: null }]) {
    const rt = start([ok(agreed), ok({ ...supplement, ...change })])
    const current = await rt.readAppointmentOvertime(number)
    await assert.rejects(rt.createOvertimeSupplement(target(5), current))
  }
})

test('a delayed proposal blocks other actions, and a late reply cannot follow the previous owner', async () => {
  const wait = delayed(ok(buyer))
  const rt = start([ok(preview), wait.handler])
  const quote = await rt.previewOvertime(target(), 31)
  const pending = rt.proposeOvertime(target(), quote)
  await wait.started
  await assert.rejects(rt.previewOvertime(target(), 60))
  rt.profile.value = { user_no: 'b' }
  wait.release()
  await assert.rejects(pending)
  assert.equal(rt.calls.length, 2)
})

test('no retry after a failed purchase, review conflict or session renewal', async () => {
  for (const reply of [new Error('offline'), { statusCode: 409, data: { code: 'overtime_review' } }, expired]) {
    const rt = start([ok(agreed), reply, ok(credential('a'))])
    const current = await rt.readAppointmentOvertime(number)
    await assert.rejects(rt.createOvertimeSupplement(target(5), current), error =>
      reply.statusCode !== 409 || error.code === 'overtime_review')
    await assert.rejects(rt.createOvertimeSupplement(target(5), current))
    assert.equal(rt.calls.filter(c => c.url.endsWith('/overtime/purchase')).length, 1)
  }
})
