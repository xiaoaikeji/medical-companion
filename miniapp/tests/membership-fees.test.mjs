import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const offer = { target: 'silver.01', title: '安心银卡', mode: 'difference', price: 6900, credit: 3900, due: 3000 }
const quote = { offer, confirmation: 'new-quote-only' }
const result = { id: 41, number: '261229000041', title: '安心银卡', state: 'created', price: 6900, credit: 3900, due: 3000 }
function start(replies, saved = credential('a'), appId = 'testA', options) {
  const rt = accountRuntime('membership-fees', 'quoteMembershipFee,confirmMembershipFee', replies, saved, appId, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}
const get = rt => rt.quoteMembershipFee('a', offer.target)

test('quote and explicit fee confirmation use only current membership purchase paths and a single private proof', async () => {
  for (const [shown, receipt] of [[offer, result],
    [{ ...offer, due: 0, credit: 6900 }, { ...result, state: 'active', due: 0, credit: 6900 }],
    [{ ...offer, mode: 'full', due: 6900, credit: 0 }, { ...result, due: 6900, credit: 0 }]]) {
    const rt = start([ok({ ...quote, offer: shown }), ok(receipt)])
    const display = await get(rt)
    assert.deepEqual(plain(display), shown)
    assert.ok(Object.isFrozen(display))
    assert.equal(rt.calls.length, 1)
    await assert.rejects(rt.confirmMembershipFee({ ...display }))
    await assert.rejects(rt.confirmMembershipFee(quote))
    assert.deepEqual(plain(await rt.confirmMembershipFee(display)), receipt)
    await assert.rejects(rt.confirmMembershipFee(display))
    assert.ok(rt.calls[0].url.endsWith('/membership_purchases/quote'))
    assert.ok(rt.calls[1].url.endsWith('/membership_purchases'))
    assert.ok(rt.calls.every(c => c.method === 'POST'))
    assert.deepEqual(rt.calls.map(c => plain(c.data)), [{ target: offer.target }, { confirmation: quote.confirmation }])
    assert.deepEqual(rt.writes, [])
  }
})

test('wrong identity, guest, preview, disabled app and invalid code cannot request a quote', async () => {
  const disabled = start([])
  disabled.configurationStatus.value = 'disabled'
  for (const rt of [disabled, start([], null), start([], credential('b')), start([], credential('a'), 'other'),
    start([], credential('a'), 'testA', { demo: true })]) {
    await assert.rejects(get(rt))
    assert.equal(rt.calls.length, 0)
  }
  const rt = start([])
  for (const code of ['', 'a/b', 9, 'a'.repeat(101), null]) await assert.rejects(rt.quoteMembershipFee('a', code))
  await assert.rejects(rt.quoteMembershipFee('a', offer.target, { price: 1 }))
  assert.equal(rt.calls.length, 0)
})

test('a changed account, app or offer cannot reuse a previously valid fee quote', async () => {
  for (const change of [rt => { rt.app.value = 'testB' }, rt => { rt.profile.value = { user_no: 'b' } },
    rt => { rt.unverifiedRenewals.value++ }, rt => { rt.configurationStatus.value = 'disabled' }]) {
    const rt = start([ok(quote)])
    const display = await get(rt)
    change(rt)
    await assert.rejects(rt.confirmMembershipFee(display))
    assert.equal(rt.calls.length, 1)
  }
  const rt = start([ok(quote), ok({ ...quote, confirmation: 'replacement' }), ok(result)])
  const old = await get(rt)
  const current = await get(rt)
  await assert.rejects(rt.confirmMembershipFee(old))
  await rt.confirmMembershipFee(current)
  assert.equal(rt.calls.at(-1).data.confirmation, 'replacement')
})

test('unusable prices, internal or legacy quote fields and malformed results never grant membership', async () => {
  for (const item of [null, { ...quote, confirmation: '' }, { ...quote, confirmation: 'x'.repeat(8193) },
    ...[{ price: -1 }, { target: 'gold' }, { title: '' }, { credit: 3901 }, { due: 3.1 },
      { mode: 'full' }, { mode: 'other' }, { plan: 'legacy', revision: '1' }].map(x => ({ ...quote, offer: { ...offer, ...x } }))]) {
    await assert.rejects(get(start([ok(item)])))
  }
  for (const change of [{ id: 0 }, { number: '99' }, { title: '金卡' }, { due: 1 }, { state: 'active' },
    { state: 'paying' }, { state: 'reconcile' }, { payment_no: 'internal' }]) {
    const rt = start([ok(quote), ok({ ...result, ...change })])
    await assert.rejects(rt.confirmMembershipFee(await get(rt)))
    assert.equal(rt.calls.length, 2)
  }
})

test('in-flight quote and confirmation exclude repeated taps, stale replies and automatic replay', async () => {
  const a = delayed(ok(quote)), b = delayed(ok(result))
  const rt = start([a.handler, b.handler])
  const preview = get(rt)
  await a.started
  await assert.rejects(get(rt))
  a.release()
  const shown = await preview
  const submitted = rt.confirmMembershipFee(shown)
  await b.started
  await assert.rejects(rt.confirmMembershipFee(shown))
  await assert.rejects(get(rt))
  rt.profile.value = { user_no: 'b' }
  b.release()
  await assert.rejects(submitted)
  assert.equal(rt.calls.length, 2)
  for (const failure of [expired, new Error('offline'), { statusCode: 409, data: {} }, { statusCode: 201, data: result }]) {
    const app = start([ok(quote), failure])
    const displayed = await get(app)
    await assert.rejects(app.confirmMembershipFee(displayed))
    await assert.rejects(app.confirmMembershipFee(displayed))
    assert.equal(app.calls.filter(c => c.url.endsWith('/membership_purchases')).length, 1)
  }
})

test('bind a fee quote and confirmation to the initiating role even after a round trip', async () => {
  const user = { status: 1, role: 'user', can_enter: true, role_version: 'a'.repeat(64) }
  const staff = { ...user, role: 'staff', role_version: 'b'.repeat(64) }
  const returned = { ...user, role_version: 'c'.repeat(64) }
  const rt = start([ok(user), ok(quote), ok(staff), ok(returned), ok(quote),
    { statusCode: 409, data: { code: 'purchase_payment_unavailable' } }])
  const role = await rt.readSessionRole()
  const shown = await rt.asBuyer(role, get, rt)
  const current = await rt.switchSessionRole(await rt.switchSessionRole(role, 'staff'), 'user')
  await assert.rejects(rt.asBuyer(current, rt.confirmMembershipFee, shown))
  const fresh = await rt.asBuyer(current, get, rt)
  await assert.rejects(rt.asBuyer(current, rt.confirmMembershipFee, fresh), { code: 'purchase_payment_unavailable' })
  await assert.rejects(rt.asBuyer(current, rt.confirmMembershipFee, fresh))
  assert.equal(rt.calls[1].header['X-Role-Version'], user.role_version)
  assert.equal(rt.calls[5].header['X-Role-Version'], returned.role_version)
  assert.equal(rt.calls.length, 6)
})
