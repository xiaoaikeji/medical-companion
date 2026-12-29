import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }
const CONF = 'a'.repeat(64)
const T1 = '2026-12-13T10:00:00.000Z'
const NAMES = [
  'previewAppointmentBenefits',
  'previewAppointmentPassReturn',
  'requestAppointmentBenefits',
  'requestAppointmentPassReturn',
]

function runtimeFor(replies) {
  const rt = accountRuntime('appointment-benefit-actions', NAMES, replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('previews and requests benefits and pass returns with strict whitelist projection', async () => {
  const emojis300 = '😀'.repeat(300)
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: 0, coupon: { name: '满减券', expired: true, handled: false, id: 9 }, ticket: 'drop' }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: 200, coupon: { name: '抵扣券', expired: false, handled: true } }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: 100, coupon: null }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, name: '标准次卡', group: '陪诊卡', remaining: 0, units: 5, expired: true, card_id: 2 }),
    ok({ number: ORDER_NO, version: 4, status: 'requested', requested_at: T1, credited: 200, ticket: 'drop' }),
    ok({ number: ORDER_NO, version: 4, status: 'requested', requested_at: T1, extra: true }),
  ])

  assert.deepEqual(plain(await rt.previewAppointmentBenefits(TARGET)), {
    number: ORDER_NO, version: 3, confirmation: CONF, points: 0, coupon: { name: '满减券', expired: true, handled: false },
  })
  assert.deepEqual(plain(await rt.previewAppointmentBenefits(TARGET)), {
    number: ORDER_NO, version: 3, confirmation: CONF, points: 200, coupon: { name: '抵扣券', expired: false, handled: true },
  })
  assert.deepEqual(plain(await rt.previewAppointmentBenefits(TARGET)), {
    number: ORDER_NO, version: 3, confirmation: CONF, points: 100, coupon: null,
  })
  assert.deepEqual(plain(await rt.previewAppointmentPassReturn(TARGET)), {
    number: ORDER_NO, version: 3, confirmation: CONF, name: '标准次卡', group: '陪诊卡', remaining: 0, units: 5, expired: true,
  })
  assert.deepEqual(plain(await rt.requestAppointmentBenefits(TARGET, { confirmation: CONF, reason: '  核对123456未用权益  ' })), {
    number: ORDER_NO, version: 4, status: 'requested', requested_at: T1,
  })
  assert.deepEqual(plain(await rt.requestAppointmentPassReturn(TARGET, { confirmation: CONF, reason: emojis300 })), {
    number: ORDER_NO, version: 4, status: 'requested', requested_at: T1,
  })

  assert.equal(rt.calls.length, 6)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/benefit_requests/preview$'))
  assert.deepEqual(plain(rt.calls[0].data), { version: 3 })
  assert.match(rt.calls[3].url, new RegExp('/appointments/' + ORDER_NO + '/pass_returns/preview$'))
  assert.match(rt.calls[4].url, new RegExp('/appointments/' + ORDER_NO + '/benefit_requests$'))
  assert.deepEqual(plain(rt.calls[4].data), { version: 3, confirmation: CONF, reason: '核对123456未用权益' })
  assert.match(rt.calls[5].url, new RegExp('/appointments/' + ORDER_NO + '/pass_returns$'))
  assert.deepEqual(plain(rt.calls[5].data), { version: 3, confirmation: CONF, reason: emojis300 })
  assert.equal(rt.writes.length, 0)
})

test('rejects extra fields, invalid confirmations and invalid reasons before sending', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.previewAppointmentBenefits(TARGET, undefined))
  await assert.rejects(() => rt.previewAppointmentPassReturn(TARGET, {}))
  await assert.rejects(() => rt.requestAppointmentBenefits(TARGET, { confirmation: CONF, reason: 'ok' }, null))
  await assert.rejects(() => rt.requestAppointmentPassReturn(TARGET, { confirmation: CONF, reason: 'ok' }, null))

  const badDetails = [
    null,
    { confirmation: CONF },
    { confirmation: CONF, reason: 'ok', ticket: 'x' },
    { confirmation: CONF, reason: 'ok', amount: 100 },
    { confirmation: CONF, reason: 'ok', owner: 'a' },
    { confirmation: 'A'.repeat(64), reason: 'ok' },
    { confirmation: 'a'.repeat(63), reason: 'ok' },
    { confirmation: 'g'.repeat(64), reason: 'ok' },
    { confirmation: CONF, reason: '   ' },
    { confirmation: CONF, reason: '😀'.repeat(301) },
    { confirmation: CONF, reason: '1234567' },
    { confirmation: CONF, reason: '138-1234-5678' },
    { confirmation: CONF, reason: '1 2 3 4 5 6 7' },
  ]
  for (const details of badDetails) {
    await assert.rejects(() => rt.requestAppointmentBenefits(TARGET, details))
    await assert.rejects(() => rt.requestAppointmentPassReturn(TARGET, details))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed preview and request responses', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 4, confirmation: CONF, points: 10, coupon: null }),
    ok({ number: ORDER_NO, version: 3, confirmation: 'A'.repeat(64), points: 10, coupon: null }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: 0, coupon: null }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: null, coupon: { name: '券', expired: false, handled: true } }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: -0, coupon: { name: '券', expired: false, handled: false } }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: 10, coupon: { name: '券', expired: 'false', handled: false } }),
    ok({ number: ORDER_NO, version: 4, confirmation: CONF, name: '卡', group: '组', remaining: 1, units: 2, expired: false }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, name: '卡', group: '组', remaining: 2, units: 2, expired: false }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, name: '卡', group: '组', remaining: -0, units: 2, expired: false }),
    ok({ number: ORDER_NO, version: 3, confirmation: CONF, name: '卡', group: '组', remaining: 1, units: 2, expired: 0 }),
    ok({ number: ORDER_NO, version: 3, status: 'requested', requested_at: T1 }),
    ok({ number: ORDER_NO, version: 4, status: 'succeeded', requested_at: T1 }),
    ok({ number: ORDER_NO, version: 4, status: 'requested', requested_at: '2026-12-13T10:00:00Z' }),
  ])

  for (let i = 0; i < 6; i += 1) {
    await assert.rejects(() => rt.previewAppointmentBenefits(TARGET))
  }
  for (let i = 0; i < 4; i += 1) {
    await assert.rejects(() => rt.previewAppointmentPassReturn(TARGET))
  }
  await assert.rejects(() => rt.requestAppointmentBenefits(TARGET, { confirmation: CONF, reason: '核对' }))
  await assert.rejects(() => rt.requestAppointmentPassReturn(TARGET, { confirmation: CONF, reason: '核对' }))
  await assert.rejects(() => rt.requestAppointmentBenefits(TARGET, { confirmation: CONF, reason: '核对' }))
  assert.equal(rt.writes.length, 0)
})

test('rejects a buyer change before or during the request and does not retry failures', async () => {
  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.previewAppointmentBenefits({ ...TARGET, owner: 'b' }))
  assert.equal(wrongOwner.calls.length, 0)

  const previewGate = delayed(ok({ number: ORDER_NO, version: 3, confirmation: CONF, points: 10, coupon: null }))
  const previewRt = runtimeFor([previewGate.handler])
  const previewReq = previewRt.previewAppointmentBenefits(TARGET)
  await previewGate.started
  previewRt.profile.value = { user_no: 'b' }
  previewGate.release()
  await assert.rejects(() => previewReq)

  const reqGate = delayed(ok({ number: ORDER_NO, version: 4, status: 'requested', requested_at: T1 }))
  const reqRt = runtimeFor([reqGate.handler])
  const reqPending = reqRt.requestAppointmentPassReturn(TARGET, { confirmation: CONF, reason: '核对' })
  await reqGate.started
  reqRt.profile.value = { user_no: 'b' }
  reqGate.release()
  await assert.rejects(() => reqPending)
  assert.equal(reqRt.writes.length, 0)

  const errRt = runtimeFor([new Error('offline'), { statusCode: 500, data: { code: 'server_error' } }])
  await assert.rejects(() => errRt.previewAppointmentPassReturn(TARGET))
  assert.equal(errRt.calls.length, 1)
  await assert.rejects(() => errRt.requestAppointmentBenefits(TARGET, { confirmation: CONF, reason: '核对' }))
  assert.equal(errRt.calls.length, 2)
})

test('a preview does not submit and a pending request blocks another action on the same order', async () => {
  const preview = { number: ORDER_NO, version: 3, points: null, confirmation: CONF,
    coupon: { name: '陪诊优惠券', expired: false, handled: false } }
  const gate = delayed(ok({ number: ORDER_NO, version: 4, status: 'requested', requested_at: T1 }))
  const rt = runtimeFor([ok(preview), gate.handler])
  const quote = await rt.previewAppointmentBenefits(TARGET)
  assert.deepEqual(plain(quote), preview)
  assert.equal(rt.calls.length, 1)

  const data = { confirmation: quote.confirmation, reason: '核对原券' }
  const pending = rt.requestAppointmentBenefits(TARGET, data)
  await gate.started
  await assert.rejects(() => rt.requestAppointmentBenefits(TARGET, data))
  await assert.rejects(() => rt.previewAppointmentPassReturn(TARGET))
  data.reason = '变更后的说明'
  data.confirmation = 'b'.repeat(64)
  gate.release()
  assert.equal((await pending).status, 'requested')
  assert.deepEqual(plain(rt.calls[1].data), { version: 3, confirmation: CONF, reason: '核对原券' })
  assert.equal(rt.calls.length, 2)
  assert.equal(rt.writes.length, 0)
})
