import assert from 'node:assert/strict'
import test from 'node:test'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const names = 'queryMembershipPayment, queryPassPayment'
const fee = { owner: 'a', id: 37, number: '261226003703' }
const sale = { owner: 'a', id: 94, number: 'sale-94.2026' }
const active = { id: fee.id, number: fee.number, state: 'active', due: 3900, retry_allowed: false }
const paid = { id: sale.id, number: sale.number, state: 'paid', due: 15300, retry_allowed: false }

function start(replies, saved = credential('a'), options) {
  const rt = accountRuntime('purchase-payments', names, replies, saved, 'testA', options)
  rt.profile.value = saved && { user_no: saved.user_no }
  return rt
}

for (const [action, original, data, path, states] of [
  ['queryMembershipPayment', fee, active, 'membership_purchases', ['created', 'paying', 'active', 'closed', 'ended', 'reconcile']],
  ['queryPassPayment', sale, paid, 'pass_purchases', ['reserved', 'paid', 'closed', 'retired', 'refunded', 'reconcile']],
]) {
  test(action + ' sends the original number only and never invokes a cashier', async () => {
    const rt = start(states.map(state => ok({ ...data, state })))
    rt.uni.requestPayment = () => assert.fail('cashier should not open')
    for (const state of states) {
      const result = await rt[action](original)
      assert.deepEqual(plain(result), { ...data, state })
      assert.ok(Object.isFrozen(result))
      const call = rt.calls.at(-1)
      assert.ok(call.url.endsWith('/' + path + '/' + original.id + '/payment/query'))
      assert.equal(call.method, 'POST')
      assert.deepEqual(plain(call.data), { number: original.number })
    }
    assert.deepEqual(rt.writes, [])
  })

  test(action + ' refuses another owner, unsafe IDs, and any additional inputs', async () => {
    const rt = start([])
    for (const values of [{ id: 0 }, { owner: 'b' }, { id: 2 ** 53 }, { number: '../x' }, { number: 38 },
      { payment_no: '123' }, { due: 100 }, { paid: true }, { action: 'checkout' }]) {
      await assert.rejects(rt[action]({ ...original, ...values }))
    }
    await assert.rejects(rt[action](original, {}))
    await assert.rejects(rt[action](null))
    assert.equal(rt.calls.length, 0)
  })

  test(action + ' verifies the response belongs to the exact purchase and refuses internal fields', async () => {
    for (const patch of [{ id: original.id + 1 }, { number: '260901111111' }, { due: null }, { due: 1.5 },
      { due: -1 }, { due: 2 ** 53 }, { state: 'SUCCESS' }, { transaction_no: '123' }, { payer_id: 'x' }]) {
      const rt = start([ok({ ...data, ...patch })])
      await assert.rejects(rt[action](original))
      assert.equal(rt.calls.length, 1)
    }
  })

  test(action + ' blocks duplicate requests and ignores late data after a change', async () => {
    for (const change of [rt => { rt.app.value = 'testB' }, rt => { rt.profile.value = { user_no: 'b' } },
      rt => { rt.configurationStatus.value = 'disabled' }, rt => { rt.unverifiedRenewals.value++ }]) {
      const delay = delayed(ok(data))
      const rt = start([delay.handler])
      const call = rt[action](original)
      await delay.started
      await assert.rejects(rt[action](original))
      change(rt)
      delay.release()
      await assert.rejects(call)
      assert.equal(rt.calls.length, 1)
    }
  })

  test(action + ' does not silently replay on ambiguous result, expired login, or conflict', async () => {
    for (const result of [expired, new Error('offline'), { statusCode: 409, data: { code: 'role_changed' } }]) {
      const rt = start([result, ok(credential('a'))])
      await assert.rejects(rt[action](original))
      assert.equal(rt.calls.filter(call => call.url.endsWith('/payment/query')).length, 1)
    }
  })
}

test('zero cash is distinct from a waiting cash order, and types cannot cross', async () => {
  const rt = start([ok({ ...active, due: 0 }), ok({ ...paid, due: 0 }), ok({ ...active, state: 'paid' }),
    ok({ ...paid, state: 'active' }), ok({ ...active, state: 'paying', due: 0 })])
  assert.equal((await rt.queryMembershipPayment(fee)).due, 0)
  assert.equal((await rt.queryPassPayment(sale)).due, 0)
  await assert.rejects(rt.queryMembershipPayment(fee))
  await assert.rejects(rt.queryPassPayment(sale))
  await assert.rejects(rt.queryMembershipPayment(fee))
})

test('retry eligibility is an explicit boolean, accepted only for payable states', async () => {
  for (const [action, original, data, payable] of [
    ['queryMembershipPayment', fee, active, ['created', 'paying']],
    ['queryPassPayment', sale, paid, ['reserved']],
  ]) {
    for (const state of payable) {
      const rt = start([ok({ ...data, state, retry_allowed: true })])
      assert.equal((await rt[action](original)).retry_allowed, true)
    }
    const { retry_allowed, ...missing } = data
    for (const reply of [missing, { ...missing, state: payable[0] }, { ...data, state: payable[0], retry_allowed: 'true' },
      { ...data, state: payable[0], retry_allowed: 1 }, { ...data, retry_allowed: true },
      { ...data, state: 'reconcile', retry_allowed: true }, { ...data, state: payable[0], due: 0, retry_allowed: true }]) {
      const rt = start([ok(reply)])
      await assert.rejects(rt[action](original))
    }
  }
})

test('demo, unsigned, disabled or wrong app do not query', async () => {
  for (const rt of [start([], null), start([], credential('a'), { demo: true }),
    start([], credential('b'))]) {
    await assert.rejects(rt.queryMembershipPayment(fee))
    await assert.rejects(rt.queryPassPayment(sale))
    assert.equal(rt.calls.length, 0)
  }
  const rt = start([])
  rt.app.value = 'testB'
  await assert.rejects(rt.queryMembershipPayment(fee))
  rt.app.value = 'testA'
  rt.configurationStatus.value = 'disabled'
  await assert.rejects(rt.queryPassPayment(sale))
  assert.equal(rt.calls.length, 0)
})
