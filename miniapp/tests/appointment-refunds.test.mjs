import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const SEGMENT_NO = '202612130002'
const TIME = '2026-12-13T01:00:00.000Z'
const refundNo = n => '2026121300000000000' + n
const STATUSES = ['requested', 'approved', 'rejected', 'processing', 'unknown', 'succeeded', 'failed']

const runtimeFor = (replies, saved, pageApp, options) =>
  accountRuntime('appointment-refunds', 'readAppointmentRefunds, readAppointmentSupplementRefunds', replies, saved, pageApp, options)

test('projects original and supplement refunds with strict whitelist order and no writes', async () => {
  const originalItems = STATUSES.map((status, i) => ({
    refund_no: refundNo(i + 1),
    requested_at: TIME,
    requested_cents: i % 2 === 0 ? (i + 1) * 100 : null,
    status,
    internal_note: 'hidden',
    operator_id: i + 10,
  }))
  const expectedOriginalItems = originalItems.map(({ refund_no, requested_at, requested_cents, status }) => ({
    refund_no, requested_at, requested_cents, status,
  }))
  const supplementItem = {
    refund_no: refundNo(8),
    requested_at: TIME,
    requested_cents: 500,
    status: 'succeeded',
    channel_refund_id: 'wx-secret',
  }

  const runtime = runtimeFor([
    ok({ number: ORDER_NO, segment_number: null, items: originalItems, debug: true }),
    ok({ number: ORDER_NO, segment_number: null, items: [] }),
    ok({ number: ORDER_NO, segment_number: SEGMENT_NO, items: [supplementItem], order_id: 99 }),
    ok({ number: ORDER_NO, segment_number: SEGMENT_NO, items: [] }),
  ])

  assert.deepEqual(plain(await runtime.readAppointmentRefunds(ORDER_NO)), {
    number: ORDER_NO, segment_number: null, items: expectedOriginalItems,
  })
  assert.deepEqual(plain(await runtime.readAppointmentRefunds(ORDER_NO)), {
    number: ORDER_NO, segment_number: null, items: [],
  })
  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO)), {
    number: ORDER_NO,
    segment_number: SEGMENT_NO,
    items: [{ refund_no: refundNo(8), requested_at: TIME, requested_cents: 500, status: 'succeeded' }],
  })
  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO)), {
    number: ORDER_NO, segment_number: SEGMENT_NO, items: [],
  })

  assert.equal(runtime.calls.length, 4)
  assert.match(runtime.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/refunds$'))
  assert.match(runtime.calls[2].url, new RegExp('/appointments/' + ORDER_NO + '/supplements/' + SEGMENT_NO + '/refunds$'))
  assert.equal(runtime.writes.length, 0)
})

test('rejects invalid numbers without sending requests malformed payloads and server errors', async () => {
  const invalidCalls = runtimeFor([])
  for (const bad of ['', '123', '20261213000a', '2026121300001', 202612130001, null]) {
    await assert.rejects(() => invalidCalls.readAppointmentRefunds(bad), /编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentSupplementRefunds(bad, SEGMENT_NO), /编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentSupplementRefunds(ORDER_NO, bad), /编号无效/)
  }
  await assert.rejects(() => invalidCalls.readAppointmentSupplementRefunds(ORDER_NO, ORDER_NO), /编号无效/)
  assert.equal(invalidCalls.calls.length, 0)

  const baseItem = { refund_no: refundNo(1), requested_at: TIME, requested_cents: 100, status: 'requested' }
  const { refund_no: _rn, ...noRefundNo } = baseItem
  const { requested_at: _ra, ...noRequestedAt } = baseItem
  const { requested_cents: _rc, ...noRequestedCents } = baseItem
  const { status: _st, ...noStatus } = baseItem
  const sparseItems = new Array(1)

  const badOriginal = [
    { number: SEGMENT_NO, segment_number: null, items: [] },
    { number: ORDER_NO, segment_number: SEGMENT_NO, items: [] },
    { number: ORDER_NO, items: [] },
    { number: ORDER_NO, segment_number: null, items: {} },
    { number: ORDER_NO, segment_number: null, items: sparseItems },
    { number: ORDER_NO, segment_number: null, items: [null] },
    { number: ORDER_NO, segment_number: null, items: [baseItem, { ...baseItem }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, refund_no: '123' }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, refund_no: '2026121300000000000a' }] },
    { number: ORDER_NO, segment_number: null, items: [noRefundNo] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_at: null }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_at: '2026-12-13T09:00:00+08:00' }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_at: '2026-12-13T01:00:00Z' }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_at: '2026-02-30T01:00:00.000Z' }] },
    { number: ORDER_NO, segment_number: null, items: [noRequestedAt] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_cents: 0 }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_cents: -0 }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_cents: -1 }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_cents: 1.5 }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_cents: '100' }] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, requested_cents: Number.MAX_SAFE_INTEGER + 1 }] },
    { number: ORDER_NO, segment_number: null, items: [noRequestedCents] },
    { number: ORDER_NO, segment_number: null, items: [{ ...baseItem, status: 'pending' }] },
    { number: ORDER_NO, segment_number: null, items: [noStatus] },
  ]
  const originalRuntime = runtimeFor(badOriginal.map(ok))
  for (let i = 0; i < badOriginal.length; i += 1) {
    await assert.rejects(() => originalRuntime.readAppointmentRefunds(ORDER_NO), /退款进度未获确认/)
  }

  const badSupplement = [
    { number: SEGMENT_NO, segment_number: SEGMENT_NO, items: [] },
    { number: ORDER_NO, segment_number: null, items: [] },
    { number: ORDER_NO, segment_number: '202612130003', items: [] },
    { number: ORDER_NO, items: [] },
  ]
  const supplementRuntime = runtimeFor(badSupplement.map(ok))
  for (let i = 0; i < badSupplement.length; i += 1) {
    await assert.rejects(() => supplementRuntime.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO), /退款进度未获确认/)
  }

  const errors = runtimeFor([
    { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'appointment_mismatch' } },
  ])
  await assert.rejects(() => errors.readAppointmentRefunds(ORDER_NO))
  await assert.rejects(() => errors.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO))
  assert.equal(errors.writes.length, 0)
})

test('projects the optional cancellation refund and never derives a paid amount', async () => {
  const body = cancellation => ({ number: ORDER_NO, segment_number: null, items: [], cancellation })
  const base = { refund_no: refundNo(9), status: 'succeeded', requested_cents: 500, refunded_cents: 500 }
  const valid = [
    null,
    base,
    { ...base, refunded_cents: null },
    { ...base, refunded_cents: 0 },
    { ...base, status: 'processing', refunded_cents: null },
    { ...base, status: 'unknown', requested_cents: null, refunded_cents: null },
  ]
  const runtime = runtimeFor(valid.map(row => ok(body(row && { ...row, channel_refund_id: 'wx-secret', note: 'hidden' }))))
  for (const row of valid) {
    assert.deepEqual(plain(await runtime.readAppointmentRefunds(ORDER_NO)), body(row))
  }

  const { refunded_cents: _paid, ...noRefunded } = base
  const invalid = [
    [],
    noRefunded,
    { ...base, refund_no: '123' },
    { ...base, status: 'pending' },
    { ...base, requested_cents: 0 },
    { ...base, refunded_cents: -1 },
    { ...base, refunded_cents: '500' },
    { ...base, status: 'approved' },
    { ...base, status: 'unknown' },
  ]
  const rejected = runtimeFor(invalid.map(row => ok(body(row))))
  for (let i = 0; i < invalid.length; i += 1) {
    await assert.rejects(() => rejected.readAppointmentRefunds(ORDER_NO), /退款进度未获确认/)
  }

  const supplement = runtimeFor([ok({ number: ORDER_NO, segment_number: SEGMENT_NO, items: [], cancellation: base })])
  assert.deepEqual(plain(await supplement.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO)), {
    number: ORDER_NO, segment_number: SEGMENT_NO, items: [],
  })
})

test('blocks guest preview wrong app and late responses after account or app changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readAppointmentRefunds(ORDER_NO), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO), /预览模式不支持读取退款进度/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readAppointmentRefunds(ORDER_NO), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok({ number: ORDER_NO, segment_number: null, items: [] }))
  const switching = runtimeFor([switchGate.handler])
  switching.profile.value = { user_no: 'a' }
  const switchReq = switching.readAppointmentRefunds(ORDER_NO)
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const appGate = delayed(ok({ number: ORDER_NO, segment_number: SEGMENT_NO, items: [] }))
  const changingApp = runtimeFor([appGate.handler])
  const appReq = changingApp.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO)
  await appGate.started
  changingApp.app.value = 'testB'
  appGate.release()
  await assert.rejects(() => appReq, /应用已切换/)

  const signOutGate = delayed(ok({ number: ORDER_NO, segment_number: SEGMENT_NO, items: [] }))
  const signingOut = runtimeFor([signOutGate.handler])
  const outReq = signingOut.readAppointmentSupplementRefunds(ORDER_NO, SEGMENT_NO)
  await signOutGate.started
  await signingOut.signOut()
  const signedOutStorage = plain(signingOut.writes)
  signOutGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.equal(signingOut.signedIn.value, false)
  assert.deepEqual(plain(signingOut.writes), signedOutStorage)
})
