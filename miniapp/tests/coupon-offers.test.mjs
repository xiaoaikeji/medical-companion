import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const T1 = '2026-12-30T16:00:00.000Z'
const T2 = '2027-01-31T16:00:00.000Z'
const PAST1 = '2020-01-01T00:00:00.000Z'
const PAST2 = '2020-01-02T00:00:00.000Z'

const baseOffer = (id, overrides = {}) => ({
  id,
  version: 0,
  name: '出行关怀券',
  minimum: 20000,
  discount: 3000,
  scope: 'category',
  scope_names: ['门诊陪同', '取报告'],
  points: true,
  claim_from: null,
  claim_until: null,
  starts_at: T1,
  expires_at: T2,
  days: null,
  ...overrides,
})

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('coupon-offers', 'readCouponOffers', replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('projects full page with pagination copies scope_names keeps past dates and strips extras', async () => {
  const rawNames = ['门诊陪同', '门诊陪同']
  const items = Array.from({ length: 20 }, (_, i) => {
    const id = 200 - i
    if (i === 0) return baseOffer(id, { scope: 'all', scope_names: [], minimum: 0, points: false, days: 30, extra: 'drop' })
    if (i === 1) return baseOffer(id, { scope: 'items', scope_names: rawNames, claim_from: T1, claim_until: T2, internal_id: 9 })
    if (i === 2) return baseOffer(id, { scope: 'plans', scope_names: ['安心卡'], claim_from: T1, starts_at: PAST1, expires_at: PAST2 })
    if (i === 3) return baseOffer(id, { claim_until: T2 })
    return baseOffer(id)
  })
  const rt = runtimeFor([
    ok({ items, next_before_id: 181, debug: true }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await rt.readCouponOffers()
  assert.equal(first.items.length, 20)
  assert.equal(first.next_before_id, 181)
  assert.deepEqual(plain(first.items[0]), baseOffer(200, { scope: 'all', scope_names: [], minimum: 0, points: false, days: 30 }))
  assert.deepEqual(plain(first.items[1]), baseOffer(199, { scope: 'items', scope_names: ['门诊陪同', '门诊陪同'], claim_from: T1, claim_until: T2 }))
  assert.deepEqual(plain(first.items[2]), baseOffer(198, { scope: 'plans', scope_names: ['安心卡'], claim_from: T1, starts_at: PAST1, expires_at: PAST2 }))
  assert.deepEqual(plain(first.items[3]), baseOffer(197, { claim_until: T2 }))
  first.items[1].scope_names.push('篡改')
  assert.deepEqual(rawNames, ['门诊陪同', '门诊陪同'])

  const second = await rt.readCouponOffers(181)
  assert.deepEqual(plain(second), { items: [], next_before_id: null })
  assert.match(rt.calls[0].url, /\/coupon_offers$/)
  assert.ok(rt.calls[0].data === undefined || Object.keys(rt.calls[0].data).length === 0)
  assert.deepEqual(plain(rt.calls[1].data), { before_id: 181 })
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid beforeId extra args and malformed offer rows', async () => {
  const badArgs = runtimeFor([])
  await assert.rejects(() => badArgs.readCouponOffers(0), /列表已变化/)
  await assert.rejects(() => badArgs.readCouponOffers('10'), /列表已变化/)
  await assert.rejects(() => badArgs.readCouponOffers(null, 1))
  assert.equal(badArgs.calls.length, 0)

  const { days: _d, ...noDays } = baseOffer(10)
  const badPages = [
    { items: [noDays], next_before_id: null },
    { items: [baseOffer(10, { version: -0 })], next_before_id: null },
    { items: [baseOffer(10, { discount: 0 })], next_before_id: null },
    { items: [baseOffer(10, { points: 1 })], next_before_id: null },
    { items: [baseOffer(10, { scope: 'other' })], next_before_id: null },
    { items: [baseOffer(10, { scope: 'all', scope_names: ['不应有'] })], next_before_id: null },
    { items: [baseOffer(10, { scope: 'items', scope_names: [] })], next_before_id: null },
    { items: [baseOffer(10, { scope_names: new Array(1) })], next_before_id: null },
    { items: [baseOffer(10, { name: '  ' })], next_before_id: null },
    { items: [baseOffer(10, { claim_from: T1, claim_until: T1 })], next_before_id: null },
    { items: [baseOffer(10, { claim_from: T2, claim_until: T1 })], next_before_id: null },
    { items: [baseOffer(10, { starts_at: T1, expires_at: T1 })], next_before_id: null },
    { items: [baseOffer(10, { starts_at: '2026-12-30T16:00:00Z' })], next_before_id: null },
    { items: [baseOffer(10, { days: 0 })], next_before_id: null },
    { items: [baseOffer(10), baseOffer(10)], next_before_id: null },
  ]
  const rt = runtimeFor(badPages.map(ok))
  for (let i = 0; i < badPages.length; i += 1) {
    await assert.rejects(() => rt.readCouponOffers(), /可领优惠券未获确认/)
  }
  assert.equal(rt.writes.length, 0)
})

test('blocks guest preview wrong app and late responses on account switch or signOut', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readCouponOffers(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readCouponOffers(), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readCouponOffers(), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok({ items: [], next_before_id: null }))
  const switching = runtimeFor([switchGate.handler])
  const switchReq = switching.readCouponOffers()
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const outGate = delayed(ok({ items: [], next_before_id: null }))
  const signingOut = runtimeFor([outGate.handler])
  const outReq = signingOut.readCouponOffers()
  await outGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  outGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
