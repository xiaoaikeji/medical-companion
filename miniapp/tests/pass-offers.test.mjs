import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const service = { id: 12, name: '陪同复诊', duration_minutes: 120, price_cents: 18000 }
const group = { title: '门诊', units: 3, duration_minutes: null, services: [service,
  { id: 13, name: '协助检查', duration_minutes: 90, price_cents: 12000 }] }
const offer = { id: 41, version: 0, name: '安心陪诊三次卡', price_cents: 42000, activation: 'first', days: 180,
  activate_days: 60, gift: true, groups: [group] }
const target = { owner: 'a', area_id: 5, offer }
const selection = { use_points: true, coupon_id: 13 }
const page = { area_id: 5, items: [offer], next_before_id: null }
const quote = { area_id: 5, offer, coupon_id: 13, discount_cents: 3000, points: 2700, offset_cents: 2700, due_cents: 36300 }
function start(replies, saved = credential('a'), appId = 'testA', options) {
  const rt = accountRuntime('pass-offers', 'readPassOffers,quotePassOffer', replies, saved, appId, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('list preserves area, grouped units and individual retail terms, without inferring totals or savings', async () => {
  const item = { ...offer, internal: true, groups: [{ ...group, allocation_cents: 123, services: group.services.map(s => ({ ...s, cost: 50 })) }] }
  const full = { ...page, items: Array.from({ length: 20 }, (_, i) => ({ ...item, id: 41 - i })), next_before_id: 22 }
  const rt = start([ok(full), ok({ ...page, items: [] })])
  const rows = await rt.readPassOffers(5)
  assert.deepEqual(plain(rows.items[0]), offer)
  assert.equal(rows.next_before_id, 22)
  assert.deepEqual(plain(await rt.readPassOffers(5, 22)), { ...page, items: [] })
  assert.ok(rt.calls[0].url.endsWith('/pass_offers?area_id=5'))
  assert.ok(rt.calls[1].url.endsWith('/pass_offers?area_id=5&before_id=22'))
  assert.ok(rt.calls.every(c => c.method === 'GET' && c.data === undefined))
  assert.equal(rt.writes.length, 0)
})

test('valid activation modes and group agreement are distinct from service duration', async () => {
  const fixedGroup = { ...group, duration_minutes: 120, services: [service] }
  for (const item of [{ ...offer, activate_days: null },
    { ...offer, activation: 'purchase', gift: false, activate_days: null, groups: [fixedGroup] }]) {
    const rt = start([ok({ ...page, items: [item] })])
    assert.deepEqual(plain((await rt.readPassOffers(5)).items[0]), item)
  }
  for (const change of [{ activation: 'other' }, { activation: 'purchase', activate_days: null },
    { activation: 'purchase', gift: false }, { days: 0 }, { activate_days: 100000 }, { groups: [] },
    { groups: [group, group] }, { groups: [{ ...group, units: 0 }] }, { groups: [{ ...group, duration_minutes: 120 }] },
    { groups: [{ ...group, services: [service, service] }] }, { groups: [{ ...group, services: [{ ...service, price_cents: null }] }] },
    { groups: [{ ...group, services: [] }] }, { price_cents: 0 }, { version: -1 }]) {
    await assert.rejects(start([ok({ ...page, items: [{ ...offer, ...change }] })]).readPassOffers(5))
  }
})

test('list refuses invalid region, crossed cursor, repeated record and malformed pages', async () => {
  const rt = start([])
  for (const pair of [[0], ['5'], [1, 0], [1, -1], [1, 1.1], [1, 2, 3]]) await assert.rejects(rt.readPassOffers(...pair))
  assert.equal(rt.calls.length, 0)
  for (const data of [{ ...page, area_id: 3 }, { ...page, items: [offer, offer] },
    { ...page, next_before_id: offer.id }, { ...page, items: new Array(21) }]) {
    await assert.rejects(start([ok(data)]).readPassOffers(5))
  }
  await assert.rejects(start([ok(page)]).readPassOffers(5, offer.id))
})

test('quote uses explicit coupon and point choices, no automatic booking, payment or stock reservation', async () => {
  const free = { ...quote, due_cents: 0, discount_cents: offer.price_cents, points: 0, offset_cents: 0 }
  const unchanged = { ...quote, coupon_id: null, discount_cents: 0, points: 0, offset_cents: 0, due_cents: offer.price_cents }
  for (const [options, result] of [[selection, quote], [selection, free], [{ use_points: true }, unchanged],
    [{ use_points: false }, unchanged]]) {
    const rt = start([ok({ ...result, ticket: 'not for display', savings: 5000 })])
    assert.deepEqual(plain(await rt.quotePassOffer(target, options)), result)
    assert.equal(rt.calls.length, 1)
    assert.ok(rt.calls[0].url.endsWith('/pass_offers/41/quote'))
    assert.equal(rt.calls[0].method, 'POST')
    assert.deepEqual(plain(rt.calls[0].data), { area_id: 5, version: 0, ...options })
    assert.equal(rt.writes.length, 0)
  }
})

test('unexpected pricing, changed public terms and unknown coupon are not treated as confirmed quotes', async () => {
  for (const change of [{ area_id: 3 }, { offer: { ...offer, version: 1 } }, { offer: { ...offer, price_cents: 41000 } },
    { coupon_id: 14 }, { points: 0 }, { offset_cents: 0 }, { discount_cents: -1 }, { due_cents: 0 }, { points: null },
    { offer: { ...offer, groups: [{ ...group, units: 2 }] } }]) {
    await assert.rejects(start([ok({ ...quote, ...change })]).quotePassOffer(target, selection))
  }
  const rt = start([])
  for (const data of [{ coupon_id: 3 }, { use_points: 0 }, { ...selection, coupon_id: null },
    { ...selection, coupon_id: -3 }, { ...selection, due_cents: 1 }, { ...selection, gift: true }]) {
    await assert.rejects(rt.quotePassOffer(target, data))
  }
  assert.equal(rt.calls.length, 0)
})

test('quote is bound to the current account, offer and selection until it returns', async () => {
  for (const rt of [start([], null), start([], credential('b')), start([], credential('a'), 'other'),
    start([], credential('a'), 'testA', { demo: true })]) {
    await assert.rejects(rt.quotePassOffer(target, selection))
    assert.equal(rt.calls.length, 0)
  }
  for (const change of [rt => { rt.app.value = 'other' }, rt => { rt.profile.value = { user_no: 'b' } },
    rt => { rt.unverifiedRenewals.value++ }, rt => { rt.configurationStatus.value = 'disabled' },
    (rt, draft) => { draft.area_id = 8 }, (rt, draft) => { draft.offer.groups[0].units++ },
    (rt, draft, options) => { options.coupon_id++ }]) {
    const first = delayed(ok(quote))
    const rt = start([first.handler])
    const draft = plain(target), options = { ...selection }
    const task = rt.quotePassOffer(draft, options)
    await first.started
    await assert.rejects(rt.quotePassOffer(draft, options))
    change(rt, draft, options)
    first.release()
    await assert.rejects(task)
    assert.equal(rt.calls.length, 1)
  }
  for (const failure of [expired, { statusCode: 409, data: {} }, new Error('offline')]) {
    const a = start([failure])
    await assert.rejects(a.quotePassOffer(target, selection))
    assert.equal(a.calls.filter(c => c.url.endsWith('/quote')).length, 1)
  }
})
