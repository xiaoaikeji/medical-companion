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

const buyer = { status: 1, role: 'user', role_version: 'a'.repeat(64), can_enter: true }
const preview = { ...quote, points: 39000, offset_cents: 39000, due_cents: 0, confirmation: 'b'.repeat(64) }
const covered = { id: 62, number: '270101205634', offer_id: 41, card_id: 104, version: 1,
  status: 'covered', due_cents: 0, paid_cents: 0, covered_at: '2027-01-01T01:02:00.125Z' }
const key = 'new_pass_12'
async function purchase(replies) {
  const rt = accountRuntime('pass-offers', 'previewPassCover,confirmPassCover,previewPassPurchase,confirmPassPurchase', [ok(buyer), ...replies])
  rt.profile.value = { user_no: 'a' }
  const role = await rt.readSessionRole()
  return { ...rt, role, preview: () => rt.previewPassCover(role, target, selection, key) }
}

test('zero due requires an explicit unmodified current preview before requesting the covered card once', async () => {
  const delay = delayed(ok({ ...covered, internal: 'private' }))
  const s = await purchase([ok(preview), delay.handler])
  const offerReview = await s.preview()
  const { confirmation, ...safe } = preview
  assert.deepEqual(plain(offerReview), safe)
  const data = { area_id: 5, version: 0, use_points: true, coupon_id: 13, key }
  assert.deepEqual(plain(s.calls[1].data), data)
  assert.match(s.calls[1].url, /\/pass_offers\/41\/cover\/preview$/)
  assert.equal(s.calls[1].header['X-Role-Version'], buyer.role_version)
  for (const wrong of [0, 'true', false, null]) await assert.rejects(s.confirmPassCover(s.role, offerReview, wrong))
  await assert.rejects(s.confirmPassCover(s.role, plain(offerReview), true))
  const first = s.confirmPassCover(s.role, offerReview, true)
  await delay.started
  await assert.rejects(s.confirmPassCover(s.role, offerReview, true))
  delay.release()
  assert.deepEqual(plain(await first), covered)
  assert.match(s.calls[2].url, /\/pass_offers\/41\/cover$/)
  assert.deepEqual(plain(s.calls[2].data), { ...data, confirmation, confirmed: true })
  assert.equal(s.calls[2].header['X-Role-Version'], buyer.role_version)
  assert.equal(s.calls.length, 3)
  assert.equal(s.writes.length, 0)
})

test('a paid quote, inconsistent benefits, unverified key or cash-like receipt cannot be treated as coverage', async () => {
  const s = await purchase([])
  for (const k of ['', 'bad key', 'x'.repeat(65), 18]) await assert.rejects(s.previewPassCover(s.role, target, selection, k))
  assert.equal(s.calls.length, 1)
  for (const row of [quote, { ...quote, confirmation: preview.confirmation }, { ...preview, points: 0 },
    { ...preview, confirmation: null }, { ...preview, confirmation: 'c'.repeat(63) }, { ...preview, area_id: 9 }]) {
    await assert.rejects((await purchase([ok(row)])).preview())
  }
  for (const fields of [{ card_id: 0 }, { paid_cents: 1 }, { status: 'paid' }, { due_cents: null },
    { covered_at: '2027-02-30T00:00:00.000Z' }, { number: 123 }, { offer_id: 43 }]) {
    const rt = await purchase([ok(preview), ok({ ...covered, ...fields })])
    const shown = await rt.preview()
    await assert.rejects(rt.confirmPassCover(rt.role, shown, true))
    await assert.rejects(rt.confirmPassCover(rt.role, shown, true))
    assert.equal(rt.calls.length, 3)
  }
})

test('new identity, changed display, lost response and 401 never silently submit or repeat an issue', async () => {
  for (const change of ['identity', 'content', 'role', 'app']) {
    const s = await purchase([ok(preview), ok({ ...buyer, role: 'staff', role_version: 'f'.repeat(64) })])
    const shown = await s.preview()
    if (change === 'identity') s.profile.value = { user_no: 'other' }
    if (change === 'content') shown.offer.groups[0].units++
    if (change === 'role') await s.switchSessionRole(s.role, 'staff')
    if (change === 'app') s.app.value = 'other'
    await assert.rejects(s.confirmPassCover(s.role, shown, true))
    assert.equal(s.calls.length, change === 'role' ? 3 : 2)
  }
  for (const response of [new Error('offline'), expired]) {
    const s = await purchase([ok(preview), response])
    const shown = await s.preview()
    await assert.rejects(s.confirmPassCover(s.role, shown, true))
    await assert.rejects(s.confirmPassCover(s.role, shown, true))
    assert.equal(s.calls.filter(call => call.url.endsWith('/cover')).length, 1)
  }
})

const positive = { ...quote, confirmation: 'f'.repeat(64) }
const reservation = { id: 42, number: '270101205635', state: 'reserved', due: quote.due_cents,
  expires_at: new Date(Date.now() + 900000).toISOString() }

test('reserve only the buyer-reviewed positive amount, without a cashier or a card', async () => {
  const rt = await purchase([ok(positive), ok(reservation), ok(preview), ok(covered)])
  const shown = await rt.previewPassPurchase(rt.role, target, selection, key)
  assert.deepEqual(plain(shown), quote)
  const params = { area_id: 5, version: 0, use_points: true, coupon_id: 13, key }
  assert.match(rt.calls[1].url, /\/pass_offers\/41\/purchase\/preview$/)
  assert.deepEqual(plain(rt.calls[1].data), params)
  await assert.rejects(rt.confirmPassCover(rt.role, shown, true))
  await assert.rejects(rt.confirmPassPurchase(rt.role, plain(shown), true))
  await assert.rejects(rt.confirmPassPurchase(rt.role, shown, 'true'))
  assert.deepEqual(plain(await rt.confirmPassPurchase(rt.role, shown, true)), reservation)
  assert.match(rt.calls[2].url, /\/pass_offers\/41\/purchase$/)
  assert.deepEqual(plain(rt.calls[2].data), { ...params, confirmed: true, confirmation: positive.confirmation })
  await assert.rejects(rt.confirmPassPurchase(rt.role, shown, true))
  assert.equal(rt.calls.length, 3)
  const free = await rt.preview()
  await assert.rejects(rt.confirmPassPurchase(rt.role, free, true))
  assert.deepEqual(plain(await rt.confirmPassCover(rt.role, free, true)), covered)
  for (const call of rt.calls.slice(1)) assert.equal(call.header['X-Role-Version'], buyer.role_version)
})

test('mismatches, already expired reservation, wrong action and no channel never generate a new reservation', async () => {
  for (const malformed of [preview, quote, { ...positive, confirmation: 'x'.repeat(64) }, { ...positive, area_id: 9 }]) {
    const rt = await purchase([ok(malformed)])
    await assert.rejects(rt.previewPassPurchase(rt.role, target, selection, key))
  }
  for (const answer of [ok(covered), { statusCode: 409, data: { code: 'purchase_payment_unavailable' } }, expired,
    ...[{ number: 'bad' }, { id: -1 }, { due: 0 }, { due: reservation.due - 1 }, { state: 'paid' },
      { expires_at: '2020-01-02T01:02:03.456Z' }, { expires_at: null }, { payment_params: {} }]
      .map(change => ok({ ...reservation, ...change }))]) {
    const rt = await purchase([ok(positive), answer])
    const shown = await rt.previewPassPurchase(rt.role, target, selection, key)
    await assert.rejects(rt.confirmPassPurchase(rt.role, shown, true))
    await assert.rejects(rt.confirmPassPurchase(rt.role, shown, true))
    assert.equal(rt.calls.filter(call => call.url.endsWith('/purchase')).length, 1)
  }
})
