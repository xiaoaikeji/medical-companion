import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const names = 'previewPassGift,confirmPassGift,readPassGift,readPurchaseGift,passGiftShare,withdrawPassGift,' +
  'previewPassGiftReceipt,receivePassGift,readPassGiftReceipt'
const target = { owner: 'a', id: 32 }
const purchase = { owner: 'a', purchase_id: 78 }
const share = 's-'.repeat(48)
const guest = { owner: 'b', share }
const expires_at = '2099-03-02T04:05:06.007Z'
const item = { name: '门诊陪诊', duration_minutes: 120 }
const group = { title: '就诊', units: 3, remaining: 2, duration_minutes: 120, services: [item] }
const terms = { name: '门诊卡', days: 30, activation: 'first', activate_by: null, groups: [group] }
const offer = { id: 32, terms, gift_hours: 24, confirmation: 'g'.repeat(64) }
const pending = { id: 32, status: 'pending', expires_at, share, confirmation: 'w'.repeat(64) }
const revoked = { ...pending, status: 'revoked', share: null, confirmation: null }
const invitation = { terms, expires_at, confirmation: 'r'.repeat(64) }
const claimed = { id: 32, status: 'claimed' }

function start(replies, owner = 'a', app = 'testA', options) {
  const rt = accountRuntime('pass-gifts', names, replies, owner ? credential(owner) : null, app, options)
  if (owner) rt.profile.value = { user_no: owner }
  return rt
}

function calls(rt, expected) {
  assert.deepEqual(rt.calls.map(c => [c.url.split('/testA/').at(-1), plain(c.data)]), expected)
  assert.ok(rt.calls.every(c => c.method === 'POST' && !c.url.includes('?') &&
    ![share, offer.confirmation, pending.confirmation, invitation.confirmation].some(secret => c.url.includes(secret))))
  assert.equal(rt.writes.length, 0)
}

test('gifting requires the displayed frozen quote and keeps private credentials out of the UI', async () => {
  const rt = start([ok(offer), ok(pending), ok(revoked)])
  const quote = await rt.previewPassGift(target)
  assert.deepEqual(plain(quote), { id: 32, terms, gift_hours: 24 })
  assert.ok(Object.isFrozen(quote.terms.groups[0].services[0]))
  assert.throws(() => { quote.terms.groups[0].units++ })
  assert.throws(() => rt.passGiftShare(quote))
  await assert.rejects(rt.receivePassGift(quote))
  await assert.rejects(rt.confirmPassGift({ ...quote }))
  const sent = await rt.confirmPassGift(quote)
  assert.deepEqual(plain(sent), { id: 32, status: 'pending', expires_at })
  assert.equal(rt.passGiftShare(sent), share)
  assert.equal(rt.passGiftShare(sent), share)
  assert.throws(() => rt.passGiftShare({ ...sent }))
  await assert.rejects(rt.confirmPassGift(quote))
  await assert.rejects(rt.receivePassGift(sent))
  const closed = await rt.withdrawPassGift(sent)
  assert.deepEqual(plain(closed), { id: 32, status: 'revoked', expires_at })
  await assert.rejects(rt.withdrawPassGift(sent))
  await assert.rejects(rt.withdrawPassGift(closed))
  assert.throws(() => rt.passGiftShare(sent))
  calls(rt, [['pass_cards/32/gift/preview', {}], ['pass_cards/32/gift', { confirmation: offer.confirmation }],
    ['pass_cards/32/gift/withdraw', { confirmation: pending.confirmation }]])
})

test('read-back uses the correct card or purchase id across devices and accepts only terminal status without tokens', async () => {
  for (const status of ['revoked', 'expired', 'claimed']) {
    const rt = start([ok({ ...revoked, status }), ok({ ...revoked, status, purchase_id: 78 })])
    const a = await rt.readPassGift(target)
    const b = await rt.readPurchaseGift(purchase)
    assert.deepEqual(plain(a), { id: 32, status, expires_at })
    assert.deepEqual(plain(b), { id: 32, status, expires_at, purchase_id: 78 })
    assert.throws(() => rt.passGiftShare(a))
    await assert.rejects(rt.withdrawPassGift(b))
    calls(rt, [['pass_cards/32/gift/status', {}], ['pass_purchases/78/gift/status', {}]])
  }
  const rt = start([ok({ ...pending, purchase_id: 78 }), ok(revoked)])
  const latest = await rt.readPurchaseGift(purchase)
  await rt.withdrawPassGift(latest)
  assert.ok(rt.calls[1].url.endsWith('/pass_cards/32/gift/withdraw'))
  await assert.rejects(start([ok({ ...pending, purchase_id: 32 })]).readPurchaseGift(purchase))
})

test('recipient sees terms before an explicit one-time claim and can independently read the same card', async () => {
  const rt = start([ok(invitation), ok(claimed), ok(claimed)], 'b')
  const shown = await rt.previewPassGiftReceipt(guest)
  assert.deepEqual(plain(shown), { terms, expires_at })
  assert.throws(() => rt.passGiftShare(shown))
  await assert.rejects(rt.confirmPassGift(shown))
  await assert.rejects(rt.receivePassGift(plain(shown)))
  assert.deepEqual(plain(await rt.receivePassGift(shown)), claimed)
  await assert.rejects(rt.receivePassGift(shown))
  assert.deepEqual(plain(await rt.readPassGiftReceipt(guest)), claimed)
  calls(rt, [['pass_gifts/preview', { share }], ['pass_gifts/receive', { share, confirmation: invitation.confirmation }],
    ['pass_gifts/status', { share }]])
})

test('reading another quote or state invalidates all previous approvals without silently submitting', async () => {
  const replacement = 'c'.repeat(64)
  const rt = start([ok(offer), ok({ ...offer, confirmation: replacement }), ok(pending), ok(revoked)])
  const first = await rt.previewPassGift(target)
  const latest = await rt.previewPassGift(target)
  await assert.rejects(rt.confirmPassGift(first))
  const sent = await rt.confirmPassGift(latest)
  assert.equal(rt.calls[2].data.confirmation, replacement)
  await rt.readPassGift(target)
  assert.throws(() => rt.passGiftShare(sent))
  await assert.rejects(rt.withdrawPassGift(sent))
  const visitor = start([ok(invitation), ok({ ...invitation, confirmation: replacement }), ok(claimed)], 'b')
  const old = await visitor.previewPassGiftReceipt(guest)
  const next = await visitor.previewPassGiftReceipt(guest)
  await assert.rejects(visitor.receivePassGift(old))
  await visitor.receivePassGift(next)
  assert.equal(visitor.calls[2].data.confirmation, replacement)
})

test('no request accepts ids as strings, user override, terms, private data, URLs or loose arguments', async () => {
  const rt = start([])
  for (const id of [0, '1', -1, 1.5, 2 ** 54, null]) {
    await assert.rejects(rt.previewPassGift({ owner: 'a', id }))
    await assert.rejects(rt.readPassGift({ owner: 'a', id }))
    await assert.rejects(rt.readPurchaseGift({ owner: 'a', purchase_id: id }))
  }
  for (const token of ['', 5, 'a'.repeat(31), 'x'.repeat(1025), share + '\n', 'https://example.invalid/' + share]) {
    await assert.rejects(rt.previewPassGiftReceipt({ owner: 'a', share: token }))
    await assert.rejects(rt.readPassGiftReceipt({ owner: 'a', share: token }))
  }
  await assert.rejects(rt.previewPassGift({ ...target, terms }))
  await assert.rejects(rt.previewPassGift(target, { gift_hours: 500 }))
  await assert.rejects(rt.readPassGift({ ...target, user_id: 90 }))
  await assert.rejects(rt.readPassGiftReceipt({ owner: 'a', share, holder_id: 91 }))
  assert.equal(rt.calls.length, 0)
})

test('inconsistent terms, hidden fields, malformed timestamps and stale cards cannot be presented as valid', async () => {
  const groups = changes => [{ ...group, ...changes }]
  for (const patch of [{ name: ' ' }, { activate_by: '2026' }, { activation: 'purchase' }, { days: 100000 }, { days: -1 },
    { owner_id: 123 }, { groups: [] }, { groups: [group, group] }, { groups: groups({ remaining: 4 }) },
    { groups: groups({ remaining: -0 }) }, { groups: groups({ remaining: 0 }) }, { groups: groups({ units: 2 ** 31 }) },
    { groups: groups({ duration_minutes: 30 }) }, { groups: groups({ services: [null] }) },
    { groups: groups({ services: [{ ...item, name: '' }] }) }, { groups: groups({ services: [{ ...item, code: 'internal' }] }) }]) {
    await assert.rejects(start([ok({ ...offer, terms: { ...terms, ...patch } })]).previewPassGift(target))
  }
  for (const patch of [{ id: 78 }, { gift_hours: 0 }, { confirmation: '' }, { owner_id: 123 }]) {
    await assert.rejects(start([ok({ ...offer, ...patch })]).previewPassGift(target))
  }
  for (const patch of [{ id: 0 }, { id: 33 }, { share: null }, { share: pending.confirmation },
    { expires_at: '2026-02-30T00:00:00.000Z' }, { status: 'claimed' }, { status: 'received' }, { buyer_id: 25 }]) {
    await assert.rejects(start([ok({ ...pending, ...patch })]).readPassGift(target))
  }
  for (const patch of [{ id: 0 }, { status: 'pending' }, { holder_id: 25 }]) {
    await assert.rejects(start([ok({ ...claimed, ...patch })], 'b').readPassGiftReceipt(guest))
  }
  await assert.rejects(start([ok({ ...invitation, terms: { ...terms, activate_by: '2098-03-01T00:00:00.000Z' } })], 'b')
    .previewPassGiftReceipt(guest))
  const expiredTime = '2001-01-01T00:00:00.000Z'
  const rt = start([ok({ ...pending, expires_at: expiredTime })])
  const old = await rt.readPassGift(target)
  assert.throws(() => rt.passGiftShare(old))
  await assert.rejects(rt.withdrawPassGift(old))
  const stranger = start([ok({ ...invitation, expires_at: expiredTime })], 'b')
  const stale = await stranger.previewPassGiftReceipt(guest)
  await assert.rejects(stranger.receivePassGift(stale))
  assert.equal(stranger.calls.length, 1)
})

test('no demo or unknown session can send an invitation or replay it in another context', async () => {
  for (const rt of [start([], null), start([], 'b'), start([], 'a', 'other'), start([], 'a', 'testA', { demo: true })]) {
    await assert.rejects(rt.previewPassGift(target))
    assert.equal(rt.calls.length, 0)
  }
  for (const change of [rt => { rt.app.value = 'other' }, rt => { rt.profile.value = { user_no: 'other' } },
    rt => { rt.configurationStatus.value = 'disabled' }, rt => { rt.unverifiedRenewals.value++ }, rt => { rt.signedIn.value = false }]) {
    const rt = start([ok(offer)])
    const quote = await rt.previewPassGift(target)
    change(rt)
    await assert.rejects(rt.confirmPassGift(quote))
    assert.equal(rt.calls.length, 1)
    const pendingApp = start([ok(pending)])
    const sent = await pendingApp.readPassGift(target)
    change(pendingApp)
    assert.throws(() => pendingApp.passGiftShare(sent))
    await assert.rejects(pendingApp.withdrawPassGift(sent))
    const reply = delayed(ok(invitation))
    const client = start([reply.handler], 'b')
    const request = client.previewPassGiftReceipt(guest)
    await reply.started
    change(client)
    reply.release()
    await assert.rejects(request)
    assert.equal(client.calls.length, 1)
  }
})

test('a tap cannot start another operation while the first is pending, and stale page changes discard results', async () => {
  const slow = delayed(ok(offer))
  const rt = start([slow.handler])
  const draft = { ...target }
  const request = rt.previewPassGift(draft)
  await slow.started
  await assert.rejects(rt.previewPassGift(draft))
  draft.id++
  slow.release()
  await assert.rejects(request)
  const delayedReceipt = delayed(ok(claimed))
  const visitor = start([ok(invitation), delayedReceipt.handler], 'b')
  const decision = await visitor.previewPassGiftReceipt(guest)
  const first = visitor.receivePassGift(decision)
  await delayedReceipt.started
  await assert.rejects(visitor.receivePassGift(decision))
  await assert.rejects(visitor.readPassGiftReceipt(guest))
  visitor.unverifiedRenewals.value++
  delayedReceipt.release()
  await assert.rejects(first)
  assert.equal(visitor.calls.length, 2)
})

test('lost or rejected writes consume the proof, with no POST replay even on successful renewal', async () => {
  for (const failure of [expired, { statusCode: 409, data: {} }, new Error('offline'), { statusCode: 201, data: claimed }]) {
    const rt = start([ok(invitation), failure, ok(credential('b'))], 'b')
    const shown = await rt.previewPassGiftReceipt(guest)
    await assert.rejects(rt.receivePassGift(shown))
    await assert.rejects(rt.receivePassGift(shown))
    assert.equal(rt.calls.filter(call => call.url.endsWith('/pass_gifts/receive')).length, 1)
    assert.equal(JSON.stringify(rt.writes).includes(share), false)
    assert.equal(JSON.stringify(rt.writes).includes(invitation.confirmation), false)
  }
})
