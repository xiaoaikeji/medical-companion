import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const SEGMENT_NO = '202612130002'

const baseEstimate = overrides => ({
  number: ORDER_NO,
  segment_number: null,
  version: 2,
  paid_cents: 1000,
  refunded_cents: 100,
  reserved_cents: 100,
  ceiling_cents: 800,
  requested_cents: null,
  amount_cents: 800,
  suggested_cents: null,
  basis: 'manual',
  ...overrides,
})

const runtimeFor = (replies, saved, pageApp, options) =>
  accountRuntime('appointment-estimates', 'readAppointmentRefundEstimate, readAppointmentSupplementRefundEstimate', replies, saved, pageApp, options)

test('projects original and supplement estimates across valid bases with strict whitelist and no writes', async () => {
  const originalManual = baseEstimate({ ticket: 'secret-ticket', raw: { note: 'hidden' } })
  const originalPartial = baseEstimate({ version: 0, suggested_cents: 400, basis: 'partial' })
  const originalRequest = baseEstimate({ requested_cents: 500, amount_cents: 500, suggested_cents: 500, basis: 'request' })
  const originalExact = baseEstimate({ requested_cents: 800, amount_cents: 800, suggested_cents: 800, basis: 'request' })
  const originalLimit = baseEstimate({ requested_cents: 1200, amount_cents: 800, suggested_cents: 800, basis: 'limit' })

  const suppAgreed = baseEstimate({ segment_number: SEGMENT_NO, suggested_cents: 600, basis: 'agreed', ticket: 'drop-me' })
  const suppUnused = baseEstimate({ segment_number: SEGMENT_NO, suggested_cents: 800, basis: 'unused' })
  const suppUnusedRequested = baseEstimate({ segment_number: SEGMENT_NO, requested_cents: 300, amount_cents: 800, suggested_cents: 800, basis: 'unused' })
  const suppRequest = baseEstimate({ segment_number: SEGMENT_NO, requested_cents: 300, amount_cents: 300, suggested_cents: 300, basis: 'request' })
  const suppLimit = baseEstimate({ segment_number: SEGMENT_NO, requested_cents: 900, amount_cents: 800, suggested_cents: 800, basis: 'limit' })

  const runtime = runtimeFor([
    ok(originalManual), ok(originalPartial), ok(originalRequest), ok(originalExact), ok(originalLimit),
    ok(suppAgreed), ok(suppUnused), ok(suppUnusedRequested), ok(suppRequest), ok(suppLimit),
  ])

  assert.deepEqual(plain(await runtime.readAppointmentRefundEstimate(ORDER_NO)), baseEstimate())
  assert.deepEqual(plain(await runtime.readAppointmentRefundEstimate(ORDER_NO, null)), originalPartial)
  assert.deepEqual(plain(await runtime.readAppointmentRefundEstimate(ORDER_NO, 500)), originalRequest)
  assert.deepEqual(plain(await runtime.readAppointmentRefundEstimate(ORDER_NO, 800)), originalExact)
  assert.deepEqual(plain(await runtime.readAppointmentRefundEstimate(ORDER_NO, 1200)), originalLimit)

  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO)),
    baseEstimate({ segment_number: SEGMENT_NO, suggested_cents: 600, basis: 'agreed' }))
  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO)), suppUnused)
  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO, 300)), suppUnusedRequested)
  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO, 300)), suppRequest)
  assert.deepEqual(plain(await runtime.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO, 900)), suppLimit)

  assert.equal(runtime.calls.length, 10)
  assert.match(runtime.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/refund_estimate$'))
  assert.match(runtime.calls[2].url, new RegExp('/appointments/' + ORDER_NO + '/refund_estimate\\?requested_cents=500$'))
  assert.match(runtime.calls[5].url, new RegExp('/appointments/' + ORDER_NO + '/supplements/' + SEGMENT_NO + '/refund_estimate$'))
  assert.match(runtime.calls[8].url, new RegExp('/appointments/' + ORDER_NO + '/supplements/' + SEGMENT_NO + '/refund_estimate\\?requested_cents=300$'))
  for (const call of runtime.calls) {
    assert.ok(call.data === undefined || Object.keys(call.data).length === 0)
  }
  assert.equal(runtime.writes.length, 0)
})

test('rejects invalid inputs without requests malformed mismatched payloads and server errors', async () => {
  const invalidCalls = runtimeFor([])
  for (const badNo of ['', '123', '20261213000a', 202612130001, null]) {
    await assert.rejects(() => invalidCalls.readAppointmentRefundEstimate(badNo), /编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentSupplementRefundEstimate(badNo, SEGMENT_NO), /编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentSupplementRefundEstimate(ORDER_NO, badNo), /编号无效/)
  }
  await assert.rejects(() => invalidCalls.readAppointmentSupplementRefundEstimate(ORDER_NO, ORDER_NO), /编号无效/)
  for (const badCents of [0, -0, -1, 1.5, '100', Number.MAX_SAFE_INTEGER + 1, NaN, false]) {
    await assert.rejects(() => invalidCalls.readAppointmentRefundEstimate(ORDER_NO, badCents), /金额无效/)
    await assert.rejects(() => invalidCalls.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO, badCents), /金额无效/)
  }
  assert.equal(invalidCalls.calls.length, 0)

  const { basis: _b, ...noBasis } = baseEstimate()
  const badOriginal = [
    { requested: null, payload: baseEstimate({ number: '202612139999' }) },
    { requested: null, payload: baseEstimate({ segment_number: SEGMENT_NO }) },
    { requested: null, payload: baseEstimate({ version: -0 }) },
    { requested: null, payload: baseEstimate({ refunded_cents: -0 }) },
    { requested: null, payload: baseEstimate({ reserved_cents: -0 }) },
    { requested: null, payload: baseEstimate({ ceiling_cents: 799 }) },
    { requested: 500, payload: baseEstimate({ requested_cents: 400, amount_cents: 400, suggested_cents: 400, basis: 'request' }) },
    { requested: null, payload: baseEstimate({ suggested_cents: 500, basis: 'agreed' }) },
    { requested: null, payload: baseEstimate({ suggested_cents: 800, basis: 'unused' }) },
    { requested: null, payload: baseEstimate({ suggested_cents: 100, basis: 'manual' }) },
    { requested: null, payload: baseEstimate({ amount_cents: 700, basis: 'manual' }) },
    { requested: null, payload: baseEstimate({ suggested_cents: null, basis: 'partial' }) },
    { requested: null, payload: baseEstimate({ suggested_cents: 801, basis: 'partial' }) },
    { requested: 500, payload: baseEstimate({ requested_cents: 500, amount_cents: 500, suggested_cents: 400, basis: 'request' }) },
    { requested: 800, payload: baseEstimate({ requested_cents: 800, amount_cents: 800, suggested_cents: 800, basis: 'limit' }) },
    { requested: null, payload: noBasis },
  ]
  const originalRuntime = runtimeFor(badOriginal.map(entry => ok(entry.payload)))
  for (let i = 0; i < badOriginal.length; i += 1) {
    await assert.rejects(() => originalRuntime.readAppointmentRefundEstimate(ORDER_NO, badOriginal[i].requested), /退款试算未获确认/)
  }

  const badSupplement = [
    { requested: null, payload: baseEstimate({ segment_number: null, suggested_cents: 600, basis: 'agreed' }) },
    { requested: null, payload: baseEstimate({ segment_number: '202612130003', suggested_cents: 600, basis: 'agreed' }) },
    { requested: null, payload: baseEstimate({ segment_number: SEGMENT_NO, suggested_cents: 600, basis: 'partial' }) },
    { requested: 500, payload: baseEstimate({ segment_number: SEGMENT_NO, requested_cents: 500, amount_cents: 800, suggested_cents: 500, basis: 'agreed' }) },
    { requested: null, payload: baseEstimate({ segment_number: SEGMENT_NO, suggested_cents: 801, basis: 'agreed' }) },
    { requested: null, payload: baseEstimate({ segment_number: SEGMENT_NO, amount_cents: 700, suggested_cents: 800, basis: 'unused' }) },
    { requested: null, payload: baseEstimate({ segment_number: SEGMENT_NO, amount_cents: 800, suggested_cents: 700, basis: 'unused' }) },
  ]
  const supplementRuntime = runtimeFor(badSupplement.map(entry => ok(entry.payload)))
  for (let i = 0; i < badSupplement.length; i += 1) {
    await assert.rejects(
      () => supplementRuntime.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO, badSupplement[i].requested),
      /退款试算未获确认/,
    )
  }

  const errors = runtimeFor([
    { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'appointment_mismatch' } },
  ])
  await assert.rejects(() => errors.readAppointmentRefundEstimate(ORDER_NO))
  await assert.rejects(() => errors.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO))
  assert.equal(errors.writes.length, 0)
})

test('blocks guest preview wrong app and late responses after account app or signOut changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readAppointmentRefundEstimate(ORDER_NO), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readAppointmentRefundEstimate(ORDER_NO), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok(baseEstimate()))
  const switching = runtimeFor([switchGate.handler])
  switching.profile.value = { user_no: 'a' }
  const switchReq = switching.readAppointmentRefundEstimate(ORDER_NO)
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const suppReply = baseEstimate({ segment_number: SEGMENT_NO, suggested_cents: 800, basis: 'unused' })
  const appGate = delayed(ok(suppReply))
  const changingApp = runtimeFor([appGate.handler])
  const appReq = changingApp.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO)
  await appGate.started
  changingApp.app.value = 'testB'
  appGate.release()
  await assert.rejects(() => appReq, /应用已切换/)

  const signOutGate = delayed(ok(suppReply))
  const signingOut = runtimeFor([signOutGate.handler])
  const outReq = signingOut.readAppointmentSupplementRefundEstimate(ORDER_NO, SEGMENT_NO)
  await signOutGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  signOutGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
