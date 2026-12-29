import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const TIME = '2026-12-13T01:00:00.000Z'
const REVIEWED_TIME = '2026-12-13T02:00:00.000Z'

const runtimeFor = (replies, saved, pageApp, options) =>
  accountRuntime('appointment-benefits', 'readAppointmentBenefits, readAppointmentPassReturns', replies, saved, pageApp, options)

test('projects benefit requests and pass returns with strict whitelist order and no writes', async () => {
  const benefitItems = [
    { requested_at: TIME, reviewed_at: null, status: 'requested', credited: null, coupon: null, request_no: 'R1', user_id: 1, internal_note: 'hidden' },
    { requested_at: TIME, reviewed_at: REVIEWED_TIME, status: 'pending', credited: 0, coupon: 'return', order_id: 10 },
    { requested_at: TIME, reviewed_at: REVIEWED_TIME, status: 'succeeded', credited: 250, coupon: 'reissue', request_no: 'R2' },
    { requested_at: REVIEWED_TIME, reviewed_at: REVIEWED_TIME, status: 'rejected', credited: null, coupon: null },
  ]
  const passItems = [
    { requested_at: TIME, reviewed_at: null, status: 'requested', name: '标准陪诊次卡', group: '陪诊卡', request_no: 'P1', card_id: 7, user_id: 1 },
    { requested_at: TIME, reviewed_at: REVIEWED_TIME, status: 'succeeded', name: '标准陪诊次卡', group: '陪诊卡', internal_note: 'hidden' },
    { requested_at: REVIEWED_TIME, reviewed_at: REVIEWED_TIME, status: 'rejected', name: '加急次卡', group: '专项卡' },
  ]

  const runtime = runtimeFor([
    ok({ number: ORDER_NO, items: benefitItems, debug: true }),
    ok({ number: ORDER_NO, items: [], debug: true }),
    ok({ number: ORDER_NO, items: passItems, order_id: 10 }),
    ok({ number: ORDER_NO, items: [] }),
  ])

  assert.deepEqual(plain(await runtime.readAppointmentBenefits(ORDER_NO)), {
    number: ORDER_NO,
    items: [
      { requested_at: TIME, reviewed_at: null, status: 'requested', credited: null, coupon: null },
      { requested_at: TIME, reviewed_at: REVIEWED_TIME, status: 'pending', credited: 0, coupon: 'return' },
      { requested_at: TIME, reviewed_at: REVIEWED_TIME, status: 'succeeded', credited: 250, coupon: 'reissue' },
      { requested_at: REVIEWED_TIME, reviewed_at: REVIEWED_TIME, status: 'rejected', credited: null, coupon: null },
    ],
  })
  assert.deepEqual(plain(await runtime.readAppointmentBenefits(ORDER_NO)), { number: ORDER_NO, items: [] })
  assert.deepEqual(plain(await runtime.readAppointmentPassReturns(ORDER_NO)), {
    number: ORDER_NO,
    items: [
      { requested_at: TIME, reviewed_at: null, status: 'requested', name: '标准陪诊次卡', group: '陪诊卡' },
      { requested_at: TIME, reviewed_at: REVIEWED_TIME, status: 'succeeded', name: '标准陪诊次卡', group: '陪诊卡' },
      { requested_at: REVIEWED_TIME, reviewed_at: REVIEWED_TIME, status: 'rejected', name: '加急次卡', group: '专项卡' },
    ],
  })
  assert.deepEqual(plain(await runtime.readAppointmentPassReturns(ORDER_NO)), { number: ORDER_NO, items: [] })

  assert.equal(runtime.calls.length, 4)
  assert.match(runtime.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/benefit_requests$'))
  assert.match(runtime.calls[2].url, new RegExp('/appointments/' + ORDER_NO + '/pass_returns$'))
  assert.equal(runtime.writes.length, 0)
})

test('rejects invalid numbers without sending requests malformed payloads and server errors', async () => {
  const invalidCalls = runtimeFor([])
  for (const bad of ['', '123', '20261213000a', '2026121300001', 202612130001, null]) {
    await assert.rejects(() => invalidCalls.readAppointmentBenefits(bad), /预约编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentPassReturns(bad), /预约编号无效/)
  }
  assert.equal(invalidCalls.calls.length, 0)

  const baseBenefit = { requested_at: TIME, reviewed_at: null, status: 'requested', credited: null, coupon: null }
  const { requested_at: _br, ...benefitNoReqAt } = baseBenefit
  const { reviewed_at: _bv, ...benefitNoRevAt } = baseBenefit
  const { status: _bs, ...benefitNoStatus } = baseBenefit
  const { credited: _bc, ...benefitNoCredited } = baseBenefit
  const { coupon: _bp, ...benefitNoCoupon } = baseBenefit
  const badBenefits = [
    { number: ORDER_NO, items: [{ ...baseBenefit, reviewed_at: REVIEWED_TIME }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: 0 }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, status: 'pending' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, status: 'rejected', reviewed_at: REVIEWED_TIME, credited: 0 }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, status: 'rejected', reviewed_at: REVIEWED_TIME, coupon: 'return' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, status: 'succeeded', reviewed_at: REVIEWED_TIME }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, status: 'succeeded', credited: 250 }] },
    { number: '202612139999', items: [] },
    { items: [] },
    { number: ORDER_NO, items: {} },
    { number: ORDER_NO, items: new Array(1) },
    { number: ORDER_NO, items: [null] },
    { number: ORDER_NO, items: [{ ...baseBenefit, requested_at: null }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, requested_at: '2026-12-13T09:00:00+08:00' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, requested_at: '2026-12-13T01:00:00Z' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, requested_at: '2026-02-30T01:00:00.000Z' }] },
    { number: ORDER_NO, items: [benefitNoReqAt] },
    { number: ORDER_NO, items: [{ ...baseBenefit, reviewed_at: 'bad' }] },
    { number: ORDER_NO, items: [benefitNoRevAt] },
    { number: ORDER_NO, items: [{ ...baseBenefit, status: 'unknown' }] },
    { number: ORDER_NO, items: [benefitNoStatus] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: -0 }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: -1 }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: 1.5 }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: '0' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: false }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, credited: Number.MAX_SAFE_INTEGER + 1 }] },
    { number: ORDER_NO, items: [benefitNoCredited] },
    { number: ORDER_NO, items: [{ ...baseBenefit, coupon: 'refund' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, coupon: '' }] },
    { number: ORDER_NO, items: [{ ...baseBenefit, coupon: 1 }] },
    { number: ORDER_NO, items: [benefitNoCoupon] },
  ]
  const benefitRuntime = runtimeFor(badBenefits.map(ok))
  for (let i = 0; i < badBenefits.length; i += 1) {
    await assert.rejects(() => benefitRuntime.readAppointmentBenefits(ORDER_NO), /退分退券未获确认/)
  }

  const basePass = { requested_at: TIME, reviewed_at: null, status: 'requested', name: '标准陪诊次卡', group: '陪诊卡' }
  const { requested_at: _pr, ...passNoReqAt } = basePass
  const { reviewed_at: _pv, ...passNoRevAt } = basePass
  const { status: _ps, ...passNoStatus } = basePass
  const { name: _pn, ...passNoName } = basePass
  const { group: _pg, ...passNoGroup } = basePass
  const badPassReturns = [
    { number: ORDER_NO, items: [{ ...basePass, reviewed_at: REVIEWED_TIME }] },
    { number: ORDER_NO, items: [{ ...basePass, status: 'succeeded' }] },
    { number: ORDER_NO, items: [{ ...basePass, status: 'rejected' }] },
    { number: '202612139999', items: [] },
    { number: ORDER_NO, items: new Array(1) },
    { number: ORDER_NO, items: [{ ...basePass, requested_at: null }] },
    { number: ORDER_NO, items: [passNoReqAt] },
    { number: ORDER_NO, items: [{ ...basePass, reviewed_at: 'bad' }] },
    { number: ORDER_NO, items: [passNoRevAt] },
    { number: ORDER_NO, items: [{ ...basePass, status: 'pending' }] },
    { number: ORDER_NO, items: [passNoStatus] },
    { number: ORDER_NO, items: [{ ...basePass, name: '' }] },
    { number: ORDER_NO, items: [{ ...basePass, name: '  ' }] },
    { number: ORDER_NO, items: [{ ...basePass, name: null }] },
    { number: ORDER_NO, items: [{ ...basePass, name: 123 }] },
    { number: ORDER_NO, items: [passNoName] },
    { number: ORDER_NO, items: [{ ...basePass, group: '' }] },
    { number: ORDER_NO, items: [{ ...basePass, group: '  ' }] },
    { number: ORDER_NO, items: [{ ...basePass, group: null }] },
    { number: ORDER_NO, items: [passNoGroup] },
  ]
  const passRuntime = runtimeFor(badPassReturns.map(ok))
  for (let i = 0; i < badPassReturns.length; i += 1) {
    await assert.rejects(() => passRuntime.readAppointmentPassReturns(ORDER_NO), /退次未获确认/)
  }

  const errors = runtimeFor([
    { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'appointment_mismatch' } },
  ])
  await assert.rejects(() => errors.readAppointmentBenefits(ORDER_NO))
  await assert.rejects(() => errors.readAppointmentPassReturns(ORDER_NO))
  assert.equal(errors.writes.length, 0)
})

test('blocks guest preview wrong app and late responses after account app or signOut changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readAppointmentBenefits(ORDER_NO), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readAppointmentPassReturns(ORDER_NO), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readAppointmentBenefits(ORDER_NO), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok({ number: ORDER_NO, items: [] }))
  const switching = runtimeFor([switchGate.handler])
  switching.profile.value = { user_no: 'a' }
  const switchReq = switching.readAppointmentBenefits(ORDER_NO)
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const appGate = delayed(ok({ number: ORDER_NO, items: [] }))
  const changingApp = runtimeFor([appGate.handler])
  const appReq = changingApp.readAppointmentPassReturns(ORDER_NO)
  await appGate.started
  changingApp.app.value = 'testB'
  appGate.release()
  await assert.rejects(() => appReq, /应用已切换/)

  const signOutGate = delayed(ok({ number: ORDER_NO, items: [] }))
  const signingOut = runtimeFor([signOutGate.handler])
  const outReq = signingOut.readAppointmentPassReturns(ORDER_NO)
  await signOutGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  signOutGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
