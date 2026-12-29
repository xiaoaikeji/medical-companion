import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const MEMBER_NO = '202612130001'
const PASS_NO = 'PASS_2026.12-01'
const PASS_NO_96 = 'P'.repeat(96)
const TIME = '2026-12-13T01:00:00.000Z'

const runtimeFor = (replies, saved, pageApp, options) =>
  accountRuntime('purchase-refunds', 'readMembershipRefunds, readPassRefunds', replies, saved, pageApp, options)

test('projects membership and pass refunds with strict whitelist order and no writes', async () => {
  const memberItems = [
    { kind: 'fee', status: 'requested', requested_at: TIME, requested_cents: 1200, refund_no: 'R1', reason: 'internal' },
    { kind: 'fee', status: 'succeeded', requested_at: TIME, requested_cents: null, channel_id: 'wx-secret' },
    { kind: 'fee_exit', status: 'pending', requested_at: TIME, requested_cents: null, operator_id: 9 },
  ]
  const passItems = [
    { kind: 'pass', status: 'processing', requested_at: TIME, requested_cents: 5000, internal_note: 'hidden' },
    { kind: 'pass_benefit', status: 'unknown', requested_at: TIME, requested_cents: null, user_id: 7 },
  ]

  const runtime = runtimeFor([
    ok({ id: 12, number: MEMBER_NO, items: memberItems, debug: true }),
    ok({ id: 12, number: MEMBER_NO, items: [] }),
    ok({ id: 34, number: PASS_NO, items: passItems, secret: 'x' }),
    ok({ id: 34, number: PASS_NO_96, items: [] }),
  ])

  assert.deepEqual(plain(await runtime.readMembershipRefunds(12)), {
    id: 12,
    number: MEMBER_NO,
    items: [
      { kind: 'fee', status: 'requested', requested_at: TIME, requested_cents: 1200 },
      { kind: 'fee', status: 'succeeded', requested_at: TIME, requested_cents: null },
      { kind: 'fee_exit', status: 'pending', requested_at: TIME, requested_cents: null },
    ],
  })
  assert.deepEqual(plain(await runtime.readMembershipRefunds(12)), { id: 12, number: MEMBER_NO, items: [] })
  assert.deepEqual(plain(await runtime.readPassRefunds(34)), {
    id: 34,
    number: PASS_NO,
    items: [
      { kind: 'pass', status: 'processing', requested_at: TIME, requested_cents: 5000 },
      { kind: 'pass_benefit', status: 'unknown', requested_at: TIME, requested_cents: null },
    ],
  })
  assert.deepEqual(plain(await runtime.readPassRefunds(34)), { id: 34, number: PASS_NO_96, items: [] })

  assert.equal(runtime.calls.length, 4)
  assert.match(runtime.calls[0].url, /\/membership_purchases\/12\/refunds$/)
  assert.match(runtime.calls[2].url, /\/pass_purchases\/34\/refunds$/)
  assert.equal(runtime.writes.length, 0)
})

test('rejects invalid ids without sending requests malformed cross-type payloads and server errors', async () => {
  const invalidCalls = runtimeFor([])
  for (const bad of [0, -0, -1, 1.5, '12', Number.MAX_SAFE_INTEGER + 1, NaN, null]) {
    await assert.rejects(() => invalidCalls.readMembershipRefunds(bad), /购买记录编号无效/)
    await assert.rejects(() => invalidCalls.readPassRefunds(bad), /购买记录编号无效/)
  }
  assert.equal(invalidCalls.calls.length, 0)

  const baseFee = { kind: 'fee', status: 'requested', requested_at: TIME, requested_cents: 100 }
  const { id: _id, ...noId } = { id: 12, number: MEMBER_NO, items: [] }
  const { kind: _k, ...noKind } = baseFee
  const { status: _s, ...noStatus } = baseFee
  const { requested_at: _ra, ...noRequestedAt } = baseFee
  const { requested_cents: _rc, ...noRequestedCents } = baseFee

  const badMembership = [
    { id: 99, number: MEMBER_NO, items: [] },
    noId,
    { id: 12, number: 'BAD', items: [] },
    { id: 12, items: [] },
    { id: 12, number: MEMBER_NO, items: {} },
    { id: 12, number: MEMBER_NO, items: new Array(1) },
    { id: 12, number: MEMBER_NO, items: [null] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, kind: 'pass' }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, kind: 'pass_benefit', requested_cents: null }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, status: 'pending' }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_cents: 0 }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_cents: -0 }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_cents: -1 }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_cents: 1.5 }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_cents: '100' }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_cents: Number.MAX_SAFE_INTEGER + 1 }] },
    { id: 12, number: MEMBER_NO, items: [{ kind: 'fee_exit', status: 'approved', requested_at: TIME, requested_cents: null }] },
    { id: 12, number: MEMBER_NO, items: [{ kind: 'fee_exit', status: 'failed', requested_at: TIME, requested_cents: null }] },
    { id: 12, number: MEMBER_NO, items: [{ kind: 'fee_exit', status: 'requested', requested_at: TIME, requested_cents: 0 }] },
    { id: 12, number: MEMBER_NO, items: [{ kind: 'fee_exit', status: 'requested', requested_at: TIME, requested_cents: 100 }] },
    { id: 12, number: MEMBER_NO, items: [{ ...baseFee, requested_at: '2026-12-13T01:00:00Z' }] },
    { id: 12, number: MEMBER_NO, items: [noKind] },
    { id: 12, number: MEMBER_NO, items: [noStatus] },
    { id: 12, number: MEMBER_NO, items: [noRequestedAt] },
    { id: 12, number: MEMBER_NO, items: [noRequestedCents] },
  ]
  const memberRuntime = runtimeFor(badMembership.map(ok))
  for (let i = 0; i < badMembership.length; i += 1) {
    await assert.rejects(() => memberRuntime.readMembershipRefunds(12), /会费退款进度未获确认/)
  }

  const basePass = { kind: 'pass', status: 'requested', requested_at: TIME, requested_cents: 50 }
  const badPass = [
    { id: 12, number: PASS_NO, items: [] },
    { id: 34, number: '', items: [] },
    { id: 34, number: 'a b', items: [] },
    { id: 34, number: 'a/b', items: [] },
    { id: 34, number: 'P'.repeat(97), items: [] },
    { id: 34, number: PASS_NO, items: [{ ...basePass, kind: 'fee' }] },
    { id: 34, number: PASS_NO, items: [{ ...basePass, kind: 'fee_exit', requested_cents: null }] },
    { id: 34, number: PASS_NO, items: [{ ...basePass, status: 'pending' }] },
    { id: 34, number: PASS_NO, items: [{ ...basePass, requested_cents: 0 }] },
    { id: 34, number: PASS_NO, items: [{ kind: 'pass_benefit', status: 'failed', requested_at: TIME, requested_cents: null }] },
    { id: 34, number: PASS_NO, items: [{ kind: 'pass_benefit', status: 'requested', requested_at: TIME, requested_cents: 50 }] },
  ]
  const passRuntime = runtimeFor(badPass.map(ok))
  for (let i = 0; i < badPass.length; i += 1) {
    await assert.rejects(() => passRuntime.readPassRefunds(34), /购卡退款进度未获确认/)
  }

  const errors = runtimeFor([
    { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'mismatch' } },
  ])
  await assert.rejects(() => errors.readMembershipRefunds(12))
  await assert.rejects(() => errors.readPassRefunds(34))
  assert.equal(errors.writes.length, 0)
})

test('blocks guest preview wrong app and late responses after account app or signOut changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readMembershipRefunds(12), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readPassRefunds(34), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readMembershipRefunds(12), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok({ id: 12, number: MEMBER_NO, items: [] }))
  const switching = runtimeFor([switchGate.handler])
  switching.profile.value = { user_no: 'a' }
  const switchReq = switching.readMembershipRefunds(12)
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const appGate = delayed(ok({ id: 34, number: PASS_NO, items: [] }))
  const changingApp = runtimeFor([appGate.handler])
  const appReq = changingApp.readPassRefunds(34)
  await appGate.started
  changingApp.app.value = 'testB'
  appGate.release()
  await assert.rejects(() => appReq, /应用已切换/)

  const signOutGate = delayed(ok({ id: 34, number: PASS_NO, items: [] }))
  const signingOut = runtimeFor([signOutGate.handler])
  const outReq = signingOut.readPassRefunds(34)
  await signOutGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  signOutGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
