import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, ok, delayed, expired, plain } from './account-runtime.mjs'

const offer = { owner: 'a', id: 3, version: 7, name: '出行关怀券', minimum: 20000, discount: 3000, scope: 'category',
  scope_names: ['取报告'], points: true, claim_from: null, claim_until: null,
  starts_at: '2026-12-01T00:00:00.000Z', expires_at: '2026-12-31T00:00:00.000Z', days: null }
const claimed = { id: 23, name: offer.name, minimum: offer.minimum, discount: offer.discount, scope: offer.scope,
  points: true, starts_at: offer.starts_at, expires_at: offer.expires_at, status: 'available' }
const key = 'claim_1-T'
function start(replies, saved = credential('a'), appId = 'testA', options) {
  const rt = accountRuntime('coupons', 'claimCoupon,readCoupons', replies, saved, appId, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('claim sends only version and intent, projects owned coupon and keeps current state on explicit same-key lookup', async () => {
  const used = { ...claimed, status: 'used' }
  const rt = start([ok({ ...claimed, internal: 'private' }), ok(used), ok({ items: [used], next_before_id: null })])
  assert.deepEqual(plain(await rt.claimCoupon(offer, key)), claimed)
  assert.equal(rt.calls.length, 1)
  assert.deepEqual(plain(await rt.claimCoupon(offer, key)), used)
  for (const c of rt.calls) {
    assert.equal(c.method, 'POST')
    assert.ok(c.url.endsWith('/coupon_offers/3/claim'))
    assert.deepEqual(plain(c.data), { key, version: offer.version })
  }
  assert.deepEqual(plain((await rt.readCoupons()).items), [used])
  assert.equal(rt.writes.length, 0)
})

test('relative expiry comes from actual issuance; fixed dates and advertised terms must agree', async () => {
  const actual = { ...claimed, starts_at: '2026-12-02T12:00:00.000Z', expires_at: '2027-01-01T12:00:00.000Z' }
  assert.deepEqual(plain(await start([ok(actual)]).claimCoupon({ ...offer, days: 30 }, key)), actual)
  for (const change of [actual, { status: 'other' }, { points: false }, { scope: 'items' }, { minimum: 0 },
    { discount: 1 }, { name: '另一活动' }, { id: 0 }, { starts_at: 'unknown' }]) {
    await assert.rejects(start([ok({ ...claimed, ...change })]).claimCoupon(offer, key))
  }
})

test('invalid owner, app, offer, intent and preview are rejected before any request', async () => {
  const rt = start([])
  for (const id of ['', 'A'.repeat(65), 1, 'key?x', 'two words']) await assert.rejects(rt.claimCoupon(offer, id))
  for (const change of [{ owner: 'b' }, { version: -1 }, { version: null }, { id: 1.1 }, { days: 0 },
    { name: '  ' }, { discount: 0 }, { scope: 'unsupported' }, { minimum: -1 }, { expires_at: offer.starts_at }]) {
    await assert.rejects(rt.claimCoupon({ ...offer, ...change }, key))
  }
  assert.equal(rt.calls.length, 0)
  for (const a of [start([], null), start([], credential('b')), start([], credential('a'), 'other'),
    start([], credential('a'), 'testA', { demo: true })]) {
    await assert.rejects(a.claimCoupon(offer, key))
    assert.equal(a.calls.length, 0)
  }
})

test('multiple taps, lost responses, stale credentials and application changes cannot issue another claim', async () => {
  for (const change of [a => { a.app.value = 'other' }, a => { a.profile.value = { user_no: 'b' } },
    a => { a.unverifiedRenewals.value++ }, a => { a.configurationStatus.value = 'disabled' }]) {
    const first = delayed(ok(claimed))
    const rt = start([first.handler])
    const task = rt.claimCoupon(offer, key)
    await first.started
    await assert.rejects(rt.claimCoupon(offer, 'new'))
    change(rt)
    first.release()
    await assert.rejects(task)
    assert.equal(rt.calls.length, 1)
  }
  for (const reply of [expired, new Error('offline'), { statusCode: 409, data: { code: 'coupon_sold_out' } },
    { statusCode: 201, data: claimed }]) {
    const app = start([reply])
    await assert.rejects(app.claimCoupon(offer, key))
    assert.equal(app.calls.filter(c => c.url.endsWith('/claim')).length, 1)
  }
})
