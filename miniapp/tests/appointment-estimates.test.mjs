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

const target = { owner: 'a', number: ORDER_NO, version: 2 }
const confirm = 'af'.repeat(32)
const reason = '请核对本笔费用'
const base = baseEstimate({ requested_cents: 900, suggested_cents: 800, basis: 'limit', confirmation: confirm })
const supplement = baseEstimate({ segment_number: SEGMENT_NO, version: 8, requested_cents: 1, suggested_cents: 800,
  basis: 'unused', confirmation: 'ad'.repeat(32) })

function receipt(q) {
  return { number: ORDER_NO, segment_number: q.segment_number, version: q.version + 1, requested_cents: q.requested_cents,
    amount_cents: q.amount_cents, status: 'requested', requested_at: '2026-12-29T01:05:00.000Z' }
}

function forActions(...replies) {
  const rt = accountRuntime('appointment-estimates', [
    'previewAppointmentRefund', 'previewAppointmentSupplementRefund', 'readAppointmentRefundEstimate',
    'requestAppointmentRefund', 'requestAppointmentSupplementRefund',
  ], replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('keeps the requested amount separate from the reservation and only submits on confirmation', async () => {
  const rt = forActions(ok({ ...base, ticket: 'private' }), ok({ ...receipt(base), refund_no: 'internal', approved_cents: 7 }))
  const q = await rt.previewAppointmentRefund(target, 900)
  assert.deepEqual(plain(q), base)
  assert.equal(Object.isFrozen(q), true)
  assert.equal(rt.calls.length, 1)
  assert.equal(rt.calls[0].method, 'POST')
  assert.ok(rt.calls[0].url.endsWith('/appointments/' + ORDER_NO + '/refunds/preview'))
  assert.deepEqual(plain(rt.calls[0].data), { version: 2, requested_cents: 900 })
  assert.deepEqual(plain(await rt.requestAppointmentRefund(target, q, '  ' + reason + ' ')), receipt(base))
  assert.ok(rt.calls[1].url.endsWith('/appointments/' + ORDER_NO + '/refunds'))
  assert.deepEqual(plain(rt.calls[1].data), { version: 2, requested_cents: 900, confirmation: confirm, reason })
  assert.equal(rt.writes.length, 0)
})

test('an unused supplement occupies the full balance on its own payment version', async () => {
  const rt = forActions(ok(supplement), ok(receipt(supplement)))
  const t = { ...target, version: 8 }
  const q = await rt.previewAppointmentSupplementRefund(t, SEGMENT_NO, 1)
  assert.deepEqual(plain(q), supplement)
  assert.deepEqual(plain(await rt.requestAppointmentSupplementRefund(t, SEGMENT_NO, q, reason)), receipt(supplement))
  const suffix = '/appointments/' + ORDER_NO + '/supplements/' + SEGMENT_NO + '/refunds'
  assert.ok(rt.calls[0].url.endsWith(suffix + '/preview'))
  assert.ok(rt.calls[1].url.endsWith(suffix))
  assert.deepEqual(plain(rt.calls[1].data), { version: 8, requested_cents: 1, confirmation: q.confirmation, reason })
})

test('an unspecified amount stays null and GET estimates cannot authorize a submission', async () => {
  const quote = baseEstimate({ confirmation: confirm })
  const rt = forActions(ok(quote), ok(quote), ok(receipt(quote)))
  const old = await rt.readAppointmentRefundEstimate(ORDER_NO)
  assert.equal('confirmation' in old, false)
  await assert.rejects(() => rt.requestAppointmentRefund(target, old, reason))
  const q = await rt.previewAppointmentRefund(target)
  assert.deepEqual(plain(await rt.requestAppointmentRefund(target, q, reason)), receipt(quote))
  assert.deepEqual(plain(rt.calls[1].data), { version: 2, requested_cents: null })
  assert.deepEqual(plain(rt.calls[2].data), { version: 2, requested_cents: null, confirmation: confirm, reason })
})

test('rejects another payment, invalid request, unsafe text or stale preview before sending', async () => {
  const rt = forActions()
  for (const value of [null, ORDER_NO, 'invalid', SEGMENT_NO + '/refunds']) {
    await assert.rejects(() => rt.previewAppointmentSupplementRefund(target, value))
    await assert.rejects(() => rt.requestAppointmentSupplementRefund(target, value, base, reason))
  }
  for (const amount of [0, '500', -1, 0.1, Number.MAX_SAFE_INTEGER + 1]) {
    await assert.rejects(() => rt.previewAppointmentRefund(target, amount))
  }
  for (const bad of [{ number: SEGMENT_NO }, { amount_cents: 1 }, { segment_number: SEGMENT_NO }, { version: 1 },
    { confirmation: 'b'.repeat(63) }, { confirmation: 'Z'.repeat(64) }, { ticket: 'private' }]) {
    await assert.rejects(() => rt.requestAppointmentRefund(target, { ...base, ...bad }, reason))
  }
  for (const note of ['   ', '1-2-3 45 67', '字'.repeat(301), {}, null]) {
    await assert.rejects(() => rt.requestAppointmentRefund(target, base, note))
  }
  await assert.rejects(() => rt.requestAppointmentRefund(target, base, reason, 50))
  await assert.rejects(() => rt.previewAppointmentRefund({ ...target, owner: 'b' }))
  await assert.rejects(() => rt.requestAppointmentSupplementRefund(target, SEGMENT_NO, supplement, reason))
  assert.equal(rt.calls.length, 0)
})

test('rejects a wrong amount, missing key, previous version or payment confirmation in an application receipt', async () => {
  const badQuotes = [{ version: 4 }, { amount_cents: 900 }, { reserved_cents: 1 }, { segment_number: SEGMENT_NO },
    { confirmation: null }, { confirmation: confirm.toUpperCase() }, { requested_cents: null }]
  const badReceipts = [{ number: SEGMENT_NO }, { segment_number: undefined }, { version: 2 }, { status: 'succeeded' },
    { requested_cents: 800 }, { amount_cents: 900 }, { requested_at: '2026-02-31T01:05:00.000Z' }]
  const rt = forActions(...badQuotes.map(x => ok({ ...base, ...x })), ...badReceipts.map(x => ok({ ...receipt(base), ...x })))
  for (const _ of badQuotes) await assert.rejects(() => rt.previewAppointmentRefund(target, 900))
  for (const _ of badReceipts) await assert.rejects(() => rt.requestAppointmentRefund(target, base, reason))
  assert.equal(rt.calls.length, badQuotes.length + badReceipts.length)
  assert.equal(rt.writes.length, 0)
})

test('keeps one write per original order and discards stale responses without resending', async () => {
  const gate = delayed(ok(receipt(base)))
  const rt = forActions(gate.handler)
  const pending = rt.requestAppointmentRefund(target, base, reason)
  await gate.started
  await assert.rejects(() => rt.requestAppointmentSupplementRefund({ ...target, version: 8 }, SEGMENT_NO, supplement, reason))
  rt.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(() => pending)
  assert.equal(rt.calls.length, 1)
  for (const reply of [new Error('offline'), { statusCode: 409, data: { code: 'refund_unavailable' } }]) {
    const failed = forActions(reply)
    await assert.rejects(() => failed.requestAppointmentRefund(target, base, reason))
    assert.equal(failed.calls.length, 1)
    assert.equal(failed.writes.length, 0)
  }
})
