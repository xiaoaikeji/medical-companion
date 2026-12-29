import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'

const user = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
const staff = { ...user, role: 'staff', role_version: 'b'.repeat(64) }
const next = { ...user, role_version: 'c'.repeat(64) }
const initial = { account_status: 'active', request_status: 'none', number: null, requested_at: null,
  reason_code: null, can_submit: false }
const done = { ...initial, request_status: 'done', number: '261226123456', requested_at: '2026-12-26T10:12:14.000Z',
  reason_code: 'status_mismatch' }
const base = {
  progress: initial, screen: 'review',
  issues: [
    { level: 'review', code: 'negative_points', count: 1, numbers: [] },
    { level: 'pending', code: 'buyer_orders', count: 2, numbers: ['261224123456', '261223123456'] },
    { level: 'pending', code: 'withdrawal_pending', count: 1, numbers: [] },
  ],
  benefits: { coupons: 0, held_coupons: 0, points: -40, available_points: 0, held_points: 0,
    cards: 0, remaining_units: 0, paid_memberships: 0 },
  funds: { pending_cents: 0, paused_cents: 0, review_count: 0, balance_cents: 0, available_cents: 0,
    frozen_cents: 24000, withdrawal_cents: 24000, recovery_cents: 0, minimum_cents: 1000 },
}
function runtime(...replies) {
  const rt = accountRuntime('account-cancellation', 'readAccountCancellationProgress,readAccountCancellationCheck',
    [ok(user), ...replies])
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('both roles can read only their current account, without persisting results or authorizing closure', async () => {
  const raw = structuredClone(base)
  raw.openid = raw.funds.account = raw.benefits.name = raw.progress.note = raw.issues[0].internal = 'private'
  const rt = runtime(ok(raw), ok(staff), ok({ ...done, reason: 'internal' }), ok(next), ok(initial))
  const original = await rt.readSessionRole()
  await assert.rejects(rt.readAccountCancellationCheck(user))
  await assert.rejects(rt.readAccountCancellationProgress(original, 'other'))
  await assert.rejects(rt.requestCancellationCheck(original, 'submit'))
  assert.deepEqual(plain(await rt.readAccountCancellationCheck(original)), base)
  const worker = await rt.switchSessionRole(original, 'staff')
  assert.deepEqual(plain(await rt.readAccountCancellationProgress(worker)), done)
  const back = await rt.switchSessionRole(worker, 'user')
  await assert.rejects(rt.readAccountCancellationCheck(original))
  await assert.rejects(rt.readAccountCancellationProgress(worker))
  assert.deepEqual(plain(await rt.readAccountCancellationProgress(back)), initial)
  assert.equal(rt.calls.length, 6)
  for (const [i, role] of [original, worker, back].entries()) {
    const call = rt.calls[1 + i * 2]
    assert.ok(call.url.endsWith('/account/cancellation/' + (i ? 'progress' : 'check')))
    assert.equal(call.header['X-Role-Version'], role.role_version)
    assert.equal(call.method, 'GET')
    assert.equal(call.data ?? null, null)
  }
  assert.deepEqual(rt.writes, [])
})

test('unconfirmed amounts are not zero and a past application is not proof of cancellation', async () => {
  const raw = structuredClone(base)
  raw.benefits.points = null
  raw.issues[0].code = 'benefits_unknown'
  const empty = { ...base, issues: [], screen: 'none_seen',
    benefits: { ...base.benefits, points: 0 }, funds: { ...base.funds, frozen_cents: 0, withdrawal_cents: 0 } }
  const rt = runtime(ok(raw), ok(empty))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.readAccountCancellationCheck(role)), raw)
  assert.deepEqual(plain(await rt.readAccountCancellationCheck(role)), empty)
})

test('invalid totals, leaked identifiers, hidden obligations and unexpected permissions fail closed', async () => {
  const invalid = [
    { screen: 'none_seen' }, { progress: { ...initial, can_submit: true } }, { progress: done },
    { progress: { ...done, requested_at: '2026-02-31T00:00:00.000Z' } },
    { progress: { ...initial, request_status: 'pending' } }, { benefits: { ...base.benefits, points: null } },
    { funds: { ...base.funds, pending_cents: 0.8 } }, { funds: { ...base.funds, frozen_cents: -1 } },
    { issues: [base.issues[0], base.issues[0]] }, { issues: new Array(1) },
    { issues: [{ ...base.issues[0], code: 'unverified' }] },
    { issues: [{ ...base.issues[0], numbers: ['261224123456'] }] },
    { issues: [base.issues[0], { ...base.issues[1], numbers: Array(2) }] },
    { issues: [base.issues[0], { ...base.issues[1], numbers: ['261224123456', '261224123456'] }] },
  ]
  const rt = runtime(...invalid.map(change => ok({ ...base, ...change })))
  const role = await rt.readSessionRole()
  for (const _ of invalid) await assert.rejects(rt.readAccountCancellationCheck(role), /核实/)
  assert.equal(rt.calls.length, invalid.length + 1)
})

test('an in-flight inventory is dropped after changing role, app or account', async () => {
  for (const change of ['role', 'app', 'account']) {
    const d = delayed(ok(base))
    const rt = runtime(d.handler, ok(staff))
    const role = await rt.readSessionRole()
    const waiting = rt.readAccountCancellationCheck(role)
    await d.started
    if (change === 'role') await rt.switchSessionRole(role, 'staff')
    if (change === 'app') rt.app.value = 'another'
    if (change === 'account') rt.profile.value = { user_no: 'b' }
    d.release()
    await assert.rejects(waiting)
    assert.deepEqual(rt.writes, [])
  }
})
