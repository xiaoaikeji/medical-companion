import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const names = 'coverAppointment, payAppointment, payAppointmentSupplement, queryAppointmentPayment, queryAppointmentSupplementPayment'
const order = { owner: 'a', number: '261229000041', amount_due: 5200, version: 7 }
const segment = '261229000092'
const params = { timeStamp: '1780000000', nonceStr: 'a'.repeat(32), package: 'prepay_id=example_1-2',
  signType: 'HMAC-SHA256', paySign: 'A'.repeat(64) }
const header = { number: order.number, segment_number: null, version: 8, amount_due: 5200, expires_at: '2027-01-02T12:00:00.000Z' }
const ready = { ...header, payment_params: params }
const pending = { ...header, status: 'pending_payment', payment_status: 'paying', paid: null, paid_at: null,
  review: false, extension_review: false }
const paid = { ...pending, version: 9, status: 'scheduled', payment_status: 'paid', paid: 5200, paid_at: '2026-12-29T11:55:00.000Z' }
function start(replies, saved = credential('a'), appId = 'testA', options) {
  const rt = accountRuntime('appointment-payments', names, replies, saved, appId, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  const opens = []
  rt.uni.requestPayment = opts => { opens.push(opts); opts.success({ paid: true }) }
  return { ...rt, opens }
}

const buyer = { status: 1, role: 'user', role_version: 'e'.repeat(64), can_enter: true }
test('cashier query re-enters the original buyer scope for both original and supplement', async () => {
  for (const id of [null, segment]) {
    const result = { ...paid, segment_number: id }
    const rt = start([ok(buyer), ok({ ...ready, segment_number: id }), ok(result)])
    const role = await rt.readSessionRole()
    const payment = id ? await rt.asBuyer(role, rt.payAppointmentSupplement, order, id) :
      await rt.asBuyer(role, rt.payAppointment, order)
    assert.deepEqual(plain(payment.payment), result)
    assert.equal(rt.opens.length, 1)
    assert.deepEqual(rt.calls.slice(1).map(c => c.header['X-Role-Version']), [buyer.role_version, buyer.role_version])
    assert.deepEqual(rt.calls.slice(1).map(c => c.data.version), [7, 8])
  }
})

test('an unrelated request cannot borrow the cashier scope and a changed role cancels the query', async () => {
  const rt = start([ok(buyer), ok(ready), ok({ ...buyer, role_version: 'd'.repeat(64) })])
  const role = await rt.readSessionRole()
  let entered
  const opened = new Promise(resolve => { entered = resolve })
  rt.uni.requestPayment = entered
  const action = rt.asBuyer(role, rt.payAppointment, order)
  const cashier = await opened
  await assert.rejects(rt.requestForUser('appointments/' + order.number, {}, order.owner))
  await rt.readSessionRole()
  cashier.success({})
  await assert.rejects(action)
  assert.equal(rt.calls.length, 3)
  assert.equal(rt.calls.some(c => c.url.endsWith('/payment/query')), false)
})

test('appointment cashier returns only the server query, with exact fields and refreshed version', async () => {
  const rt = start([ok({ ...ready, payment_params: { ...params, key: 'omit' } }), ok({ ...pending, payment_no: 'omit' })])
  assert.deepEqual(plain(await rt.payAppointment({ ...order, paid: 1 })), { cashier: 'returned', payment: pending })
  assert.deepEqual(plain(rt.opens), [{ provider: 'wxpay', ...params }])
  assert.deepEqual(rt.calls.map(c => plain(c.data)), [{ version: 7 }, { version: 8 }])
  for (const [i, action] of ['checkout', 'query'].entries()) {
    assert.equal(rt.calls[i].method, 'POST')
    assert.ok(rt.calls[i].url.endsWith('/appointments/' + order.number + '/payment/' + action))
  }
  assert.deepEqual(rt.writes, [])
})

test('cancellation and failure query only the bound supplement, paid does not imply extension', async () => {
  for (const [msg, cashier] of [['requestPayment:fail cancel', 'cancelled'], ['declined', 'failed'], [null, 'failed']]) {
    const p = { ...params, signType: 'RSA', paySign: 'B'.repeat(342) + '==' }
    const result = { ...paid, segment_number: segment, extension_review: true }
    const rt = start([ok({ ...ready, segment_number: segment, payment_params: p }), ok(result)])
    rt.uni.requestPayment = opts => {
      assert.equal(opts.signType, 'RSA')
      if (!msg) throw Error('unsupported')
      opts.fail({ errMsg: msg })
    }
    assert.deepEqual(plain(await rt.payAppointmentSupplement(order, segment)), { cashier, payment: result })
    assert.ok(rt.calls.every(c => c.url.includes('/appointments/' + order.number + '/supplements/' + segment + '/payment/')))
    assert.deepEqual(rt.calls.map(c => plain(c.data)), [{ version: 7 }, { version: 8 }])
  }
})

test('buyer-initiated query keeps pending, closed and disputed amounts separate', async () => {
  for (const result of [pending, paid, { ...pending, payment_status: 'review', review: true },
    { ...paid, payment_status: 'review', review: true }, { ...pending, paid: 0, payment_status: 'unpaid' },
    { ...pending, status: 'cancelled', payment_status: 'closed', paid: 0 }]) {
    const rt = start([ok(result)])
    assert.deepEqual(plain(await rt.queryAppointmentPayment(order)), result)
    assert.equal(rt.calls.length, 1)
    assert.equal(rt.opens.length, 0)
  }
  const rt = start([ok({ ...pending, segment_number: segment })])
  await rt.queryAppointmentSupplementPayment(order, segment)
  assert.ok(rt.calls[0].url.endsWith('/supplements/' + segment + '/payment/query'))
})

test('retry eligibility is passed through only for a confirmed unpaid order', async () => {
  const unpaid = { ...pending, payment_status: 'unpaid', paid: 0 }
  for (const result of [{ ...unpaid, retry_eligible: true }, { ...unpaid, retry_eligible: false },
    { ...pending, retry_eligible: false }]) {
    assert.deepEqual(plain(await start([ok(result)]).queryAppointmentPayment(order)), result)
  }
  for (const result of [{ ...pending, retry_eligible: true }, { ...paid, retry_eligible: true },
    { ...unpaid, status: 'cancelled', retry_eligible: true }, { ...unpaid, retry_eligible: 'true' }]) {
    await assert.rejects(start([ok(result)]).queryAppointmentPayment(order))
  }
})

test('invalid target, anonymous, wrong app, non-owner and preview fail before checkout', async () => {
  const rt = start([])
  for (const s of [null, undefined, 1, order.number, '123', segment + '/query']) {
    await assert.rejects(rt.payAppointmentSupplement(order, s))
    await assert.rejects(rt.queryAppointmentSupplementPayment(order, s))
  }
  for (const delta of [{ version: -1 }, { owner: 'b' }, { number: 'x' }, { amount_due: 0 }, { amount_due: 1.5 }]) {
    await assert.rejects(rt.payAppointment({ ...order, ...delta }))
  }
  assert.equal(rt.calls.length, 0)
  const disabled = start([])
  disabled.configurationStatus.value = 'disabled'
  for (const a of [disabled, start([], null), start([], credential('b')), start([], credential('a'), 'other'),
    start([], credential('a'), 'testA', { demo: true })]) {
    await assert.rejects(a.payAppointment(order))
    assert.equal(a.calls.length, 0)
  }
})

test('mismatched business context, invalid credentials and malformed checkout never open the cashier', async () => {
  const errors = [null, [], { ...params, signType: 'MD5' }, { ...params, nonceStr: '' }, { ...params, timeStamp: 5 },
    { ...params, paySign: '' }, { ...params, package: 'wrong' }]
  for (const change of [{ number: segment }, { amount_due: 1 }, { version: 6 }, { segment_number: segment },
    { expires_at: null }, { expires_at: '2020-01-01T00:00:00.000Z' }, ...errors.map(payment_params => ({ payment_params }))]) {
    const rt = start([ok({ ...ready, ...change })])
    await assert.rejects(rt.payAppointment(order))
    assert.equal(rt.opens.length, 0)
    assert.equal(rt.calls.length, 1)
  }
  const rt = start([ok(ready)])
  await assert.rejects(rt.payAppointmentSupplement(order, segment))
  assert.equal(rt.opens.length, 0)
})

test('ambiguous query and terminal errors do not trigger a second checkout', async () => {
  for (const change of [{ version: 7 }, { amount_due: 1 }, { payment_status: 'paid' }, { status: 'unknown' },
    { review: true }, { extension_review: true }, { paid: 0 }, { paid_at: paid.paid_at }, { segment_number: segment }]) {
    const rt = start([ok(ready), ok({ ...pending, ...change })])
    await assert.rejects(rt.payAppointment(order))
    assert.equal(rt.calls.length, 2)
  }
  for (const response of [expired, { statusCode: 409, data: {} }, { statusCode: 201, data: ready }, new Error('offline')]) {
    const rt = start([response])
    await assert.rejects(rt.payAppointment(order))
    assert.equal(rt.opens.length, 0)
    assert.equal(rt.calls.filter(c => c.url.endsWith('/payment/checkout')).length, 1)
  }
})

test('a single flight covers checkout, cashier and query on the same parent', async () => {
  const first = delayed(ok(ready)), last = delayed(ok(paid))
  const rt = start([first.handler, last.handler])
  let finish
  const opened = new Promise(resolve => { rt.uni.requestPayment = options => { finish = options.success; resolve() } })
  const task = rt.payAppointment(order)
  await first.started
  await assert.rejects(rt.payAppointment(order))
  first.release()
  await opened
  await assert.rejects(rt.payAppointmentSupplement(order, segment))
  finish()
  await last.started
  await assert.rejects(rt.queryAppointmentPayment(order))
  last.release()
  await task
  assert.equal(rt.calls.length, 2)
})

test('changed account, context, renewal or displayed price discards late preparation and queries', async () => {
  for (const change of [rt => { rt.profile.value = { user_no: 'b' } }, rt => { rt.app.value = 'other' },
    rt => { rt.configurationStatus.value = 'disabled' }, rt => { rt.unverifiedRenewals.value++ },
    (_, draft) => { draft.amount_due++ }, rt => rt.signOut()]) {
    const first = delayed(ok(ready))
    const a = start([first.handler])
    const draft = { ...order }
    const task = a.payAppointment(draft)
    await first.started
    await change(a, draft)
    first.release()
    await assert.rejects(task)
    assert.equal(a.opens.length, 0)
  }
  const b = start([ok(ready)])
  b.uni.requestPayment = options => { b.profile.value = { user_no: 'b' }; options.success() }
  await assert.rejects(b.payAppointment(order))
  assert.equal(b.calls.length, 1)
})

const zero = { ...order, amount_due: 0, status: 'pending_settlement', payment_status: 'settling' }
const covered = { ...paid, status: 'pending_confirmation', payment_status: 'covered',
  paid: 0, amount_due: 0, paid_at: null, expires_at: null }

test('zero-cash settlement is a separate owner action without a cashier, ticket or payment query', async () => {
  const rt = start([ok({ ...covered, internal: 'not for display' })])
  assert.deepEqual(plain(await rt.coverAppointment(zero)), covered)
  assert.equal(rt.calls.length, 1)
  assert.equal(rt.calls[0].method, 'POST')
  assert.ok(rt.calls[0].url.endsWith('/appointments/' + order.number + '/payment/cover'))
  assert.deepEqual(plain(rt.calls[0].data), { version: order.version })
  assert.equal(rt.opens.length, 0)
  assert.equal(rt.writes.length, 0)
})

test('no settlement on cash, unknown, wrong owner, wrong step, supplement or stale state', async () => {
  const rt = start([])
  for (const change of [{ amount_due: 1 }, { amount_due: null }, { owner: 'b' }, { status: 'coordinating' },
    { payment_status: 'covered' }, { parent_number: segment }, { segment_number: segment }, { version: -1 }]) {
    await assert.rejects(rt.coverAppointment({ ...zero, ...change }))
  }
  await assert.rejects(rt.coverAppointment(zero, 'ticket'))
  assert.equal(rt.calls.length, 0)
  for (const change of [{ version: 7 }, { number: segment }, { segment_number: segment }, { paid: 1 },
    { paid_at: paid.paid_at }, { expires_at: ready.expires_at }, { payment_status: 'paid' }, { amount_due: null },
    { extension_review: true }, { review: true }, { status: 'completed' }]) {
    await assert.rejects(start([ok({ ...covered, ...change })]).coverAppointment(zero))
  }
})

test('concurrent, stale or ambiguous zero-cash confirmations cannot trigger automatic submission or a cashier', async () => {
  const late = delayed(ok(covered))
  const rt = start([late.handler])
  const task = rt.coverAppointment(zero)
  await late.started
  await assert.rejects(rt.coverAppointment(zero))
  rt.profile.value = { user_no: 'b' }
  late.release()
  await assert.rejects(task)
  assert.equal(rt.calls.length, 1)
  for (const failure of [new Error('offline'), { statusCode: 409, data: { code: 'appointment_payment_unavailable' } }]) {
    const app = start([failure])
    await assert.rejects(app.coverAppointment(zero))
    assert.equal(app.calls.length, 1)
    assert.equal(app.opens.length, 0)
  }
})
