import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const buyer = { status: 1, role: 'user', role_version: 'e'.repeat(64), can_enter: true }
const MEMBER_NO = '261229000001'
const PASS_NO = 'PASS_2026.12-01'
const SECRET_SIGN = 'A'.repeat(64)
const NONCE = '0123456789abcdef0123456789abcdef'
const NAMES = 'payMembershipPurchase,payPassPurchase'

function makeParams(overrides = {}) {
  return {
    timeStamp: String(Math.floor(Date.now() / 1000)),
    nonceStr: NONCE,
    package: 'prepay_id=mock_001',
    signType: 'HMAC-SHA256',
    paySign: SECRET_SIGN,
    ...overrides,
  }
}

function futureIso(offsetMs = 600_000) {
  return new Date(Date.now() + offsetMs).toISOString()
}

function memberCheckout(overrides = {}) {
  return {
    id: 11,
    number: MEMBER_NO,
    state: 'paying',
    due: 9900,
    expires_at: futureIso(),
    payment_params: makeParams(),
    ...overrides,
  }
}

function passCheckout(overrides = {}) {
  return {
    id: 22,
    number: PASS_NO,
    state: 'reserved',
    due: 19900,
    expires_at: futureIso(),
    payment_params: makeParams(),
    ...overrides,
  }
}

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('purchase-checkout', NAMES, replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  rt.uni.requestPayment = opts => opts.success({})
  return rt
}

test('runs membership and pass checkout through cashier and query via accountRuntime', async () => {
  const memberTarget = { owner: 'a', id: 11, number: MEMBER_NO, due: 9900 }
  const passTarget = { owner: 'a', id: 22, number: PASS_NO, due: 19900 }
  const rt = runtimeFor([
    ok(buyer),
    ok(memberCheckout()),
    ok({ id: 11, number: MEMBER_NO, due: 9900, state: 'active', retry_allowed: false }),
    ok(passCheckout()),
    ok({ id: 22, number: PASS_NO, due: 19900, state: 'paid', retry_allowed: false }),
  ])
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.payMembershipPurchase(role, memberTarget)), {
    cashier: 'returned',
    payment: { id: 11, number: MEMBER_NO, due: 9900, state: 'active', retry_allowed: false },
  })
  assert.deepEqual(plain(await rt.payPassPurchase(role, passTarget)), {
    cashier: 'returned',
    payment: { id: 22, number: PASS_NO, due: 19900, state: 'paid', retry_allowed: false },
  })
  assert.match(rt.calls[1].url, /\/membership_purchases\/11\/payment\/checkout$/)
  assert.deepEqual(plain(rt.calls[1].data), { number: MEMBER_NO })
  assert.match(rt.calls[3].url, /\/pass_purchases\/22\/payment\/checkout$/)
  assert.deepEqual(plain(rt.calls[3].data), { number: PASS_NO })
  assert.equal(rt.calls.length, 5)
  for (const call of rt.calls.slice(1)) {
    assert.equal(call.header['X-Role-Version'], buyer.role_version)
    assert.equal(call.header['content-type'], 'application/json')
  }
  assert.equal(rt.writes.length, 0)
})

test('queries backend on cashier cancel and uncertain failure and guards bad inputs', async () => {
  const target = { owner: 'a', id: 11, number: MEMBER_NO, due: 9900 }
  const outcomes = [
    opts => opts.fail({ errMsg: 'requestPayment:fail cancel' }),
    opts => opts.fail({ errMsg: 'requestPayment:fail unknown' }),
  ]
  const rt = runtimeFor([
    ok(buyer),
    ok(memberCheckout()),
    ok({ id: 11, number: MEMBER_NO, due: 9900, state: 'paying', retry_allowed: true }),
    ok(memberCheckout()),
    ok({ id: 11, number: MEMBER_NO, due: 9900, state: 'reconcile', retry_allowed: false }),
  ])
  const role = await rt.readSessionRole()
  rt.uni.requestPayment = outcomes[0]
  assert.deepEqual(plain(await rt.payMembershipPurchase(role, target)), {
    cashier: 'cancelled',
    payment: { id: 11, number: MEMBER_NO, due: 9900, state: 'paying', retry_allowed: true },
  })
  rt.uni.requestPayment = outcomes[1]
  assert.deepEqual(plain(await rt.payMembershipPurchase(role, target)), {
    cashier: 'failed',
    payment: { id: 11, number: MEMBER_NO, due: 9900, state: 'reconcile', retry_allowed: false },
  })

  await assert.rejects(() => rt.payMembershipPurchase(role, target, 1))
  await assert.rejects(() => rt.payMembershipPurchase(null, target))
  await assert.rejects(() => rt.payMembershipPurchase({}, target))
  await assert.rejects(() => rt.payMembershipPurchase(role, { ...target, extra: 1 }))
  await assert.rejects(() => rt.payMembershipPurchase(role, { ...target, due: 0 }))
  await assert.rejects(() => rt.payPassPurchase(role, { owner: 'a', id: 0, number: PASS_NO, due: 100 }))
  assert.equal(rt.calls.length, 5)

  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.payMembershipPurchase({}, target))
  assert.equal(guest.calls.length, 0)
  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.payPassPurchase({}, { owner: 'a', id: 22, number: PASS_NO, due: 19900 }))
  assert.equal(preview.calls.length, 0)
  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.payMembershipPurchase({}, target))
  assert.equal(wrongApp.calls.length, 0)
})

const target = { owner: 'a', id: 11, number: MEMBER_NO, due: 9900 }
const active = { id: 11, number: MEMBER_NO, due: 9900, state: 'active', retry_allowed: false }

test('checkout credentials are single-use inputs, never trusted as a receipt or stored', async () => {
  for (const invalid of [{ state: 'reserved' }, { id: 12 }, { number: PASS_NO }, { due: 9800 }, { extra: 'raw' },
    { expires_at: futureIso(-1000) }, { expires_at: 'invalid' }, { payment_params: makeParams({ extra: 'private' }) },
    { payment_params: makeParams({ timeStamp: String(Math.ceil(Date.now() / 1000) + 650) }) },
    { payment_params: makeParams({ package: 'invalid' }) }, { payment_params: makeParams({ paySign: 'X' }) }]) {
    const rt = runtimeFor([ok(buyer), ok(memberCheckout(invalid))])
    const role = await rt.readSessionRole()
    let calls = 0
    rt.uni.requestPayment = p => { calls++; p.success({}) }
    await assert.rejects(rt.payMembershipPurchase(role, target), err => !String(err).includes(SECRET_SIGN))
    assert.equal(calls, 0)
    assert.equal(rt.calls.length, 2)
    assert.equal(rt.writes.length, 0)
  }
  for (const changed of [{ due: 1 }, { id: 21 }, { number: PASS_NO }, { state: 'paid' }]) {
    const rt = runtimeFor([ok(buyer), ok(memberCheckout()), ok({ ...active, ...changed })])
    await assert.rejects(rt.payMembershipPurchase(await rt.readSessionRole(), target))
    assert.equal(rt.calls.length, 3)
  }
})

test('suppress duplicate checkout through the final query, and never issue it again after loss of response', async () => {
  const prep = delayed(ok(memberCheckout())), query = delayed(ok(active))
  const rt = runtimeFor([ok(buyer), prep.handler, query.handler, new Error('offline')])
  const role = await rt.readSessionRole()
  const first = rt.payMembershipPurchase(role, target)
  await prep.started
  await assert.rejects(rt.payMembershipPurchase(role, { ...target }))
  prep.release()
  await query.started
  await assert.rejects(rt.payMembershipPurchase(role, target))
  query.release()
  assert.deepEqual(plain((await first).payment), active)
  await assert.rejects(rt.payMembershipPurchase(role, target))
  assert.equal(rt.calls.length, 4)
})

test('account, application, role, renewal and amount changes block the next step', async () => {
  for (const step of ['prepare', 'cashier']) {
    for (const event of ['app', 'owner', 'role', 'renewal', 'amount']) {
      const draft = { ...target }
      const wait = delayed(ok(memberCheckout()))
      const staff = { ...buyer, role: 'staff', role_version: 'd'.repeat(64) }
      const rt = runtimeFor([ok(buyer), step === 'prepare' ? wait.handler : ok(memberCheckout()), ok(staff)])
      const role = await rt.readSessionRole()
      let opened = 0
      rt.uni.requestPayment = p => { opened++; wait.handler().then(() => p.success({})) }
      const result = rt.payMembershipPurchase(role, draft)
      await wait.started
      if (event === 'app') rt.app.value = 'other'
      if (event === 'owner') rt.profile.value = { user_no: 'b' }
      if (event === 'renewal') rt.unverifiedRenewals.value++
      if (event === 'amount') draft.due++
      if (event === 'role') await rt.switchSessionRole(role, 'staff')
      wait.release()
      await assert.rejects(result)
      assert.equal(opened, step === 'prepare' ? 0 : 1)
      assert.equal(rt.calls.filter(call => call.url.endsWith('/query')).length, 0)
    }
  }
})
