import { test } from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential, expired } from './account-runtime.mjs'

const names = ['readAppointmentOptions', 'previewAppointment', 'submitAppointment', 'readCoordinationOptions', 'previewCoordinationCheckout', 'confirmCoordinationCheckout']
const at = '2027-01-08T00:30:00.000Z'
const proof = 'd'.repeat(64)
const none = { choice: 'none', use_points: false, coupon_id: null, card_id: null, bucket: null }
const coupon = { ...none, choice: 'coupon', use_points: true, coupon_id: 11 }
const card = { ...none, choice: 'card', card_id: 7, bucket: 'clinic' }
const base = { price_cents: 18800, discount_cents: 0, points: 0, available_points: 3000, offset_cents: 0,
  payable_cents: 18800, payment_minutes: 15, coupon_name: null, card_name: null, group: null, remaining: null,
  units: null, activated: null, expires_at: null }
const reduced = { ...base, discount_cents: 2000, points: 1680, offset_cents: 1680, payable_cents: 15120,
  coupon_name: '陪诊券', expires_at: at }
const covered = { ...base, payable_cents: 0, available_points: null, payment_minutes: null, card_name: '陪诊次卡',
  group: '门诊', remaining: 1, units: 1, activated: false }
const initial = { coordinating: false, selection: none, quote: base, confirmation: proof }
const receipt = { number: '261229000123', version: 0, status: 'pending_payment', payment_status: 'unpaid',
  scheduled_at: at, amount_due: 18800, expires_at: '2027-01-06T01:30:00.000Z' }
function draft(changes = {}) {
  return { owner: 'a', key: 'request_1', duplicate: null, values: {
    service_id: 1, service_version: 0, patient_id: 10, patient_version: 3, area_id: 6,
    hospital_id: 3, hospital_name: null, address: null, at, selected_skill_ids: [7], requested_taker_id: null,
    contact: { name: '小晴', phone: '00000' }, emergency_contact: null, accept_coordination: false, ...changes,
  } }
}

function start(replies, saved = credential('a'), appId = 'testA', options) {
  const rt = accountRuntime('appointment-intake', names, replies, saved, appId, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('compares options and submits only a confirmed selection with no client price or account identifier', async () => {
  const offer = { selection: coupon, quote: reduced, error: null }
  const unavailable = { selection: none, quote: null, error: '当前不可用' }
  const options = { coordinating: false, cash: [offer, unavailable], cards: [{ selection: card, quote: covered, error: null }] }
  const charged = { ...receipt, amount_due: 15120 }
  const rt = start([ok({ ...options, admin: true }),
    ok({ ...initial, selection: coupon, quote: { ...reduced, internal: 4 }, ticket: 'omit' }),
    ok({ ...charged, user_id: 45, payment_no: 'omit' })])
  const input = draft()
  const { owner, ...body } = input
  const result = await rt.readAppointmentOptions(input)
  assert.deepEqual(plain(result), options)
  const view = await rt.previewAppointment(input, result.cash[0].selection)
  assert.deepEqual(plain(view), { ...initial, selection: coupon, quote: reduced })
  assert.ok(Object.isFrozen(view) && Object.isFrozen(view.selection) && Object.isFrozen(view.quote))
  assert.deepEqual(plain(await rt.submitAppointment(input, view)), charged)
  const expected = [body, { ...body, selection: coupon }, { ...body, selection: coupon, confirmation: proof }]
  for (const [i, call] of rt.calls.entries()) {
    assert.equal(call.method, 'POST')
    assert.ok(call.url.endsWith('/appointments' + ['/options', '/preview', ''][i]))
    assert.deepEqual(plain(call.data), expected[i])
  }
  assert.equal(rt.writes.length, 0)
})

test('coordination remains unpriced and card settlement stays distinct from payment', async () => {
  for (const [input, view, booked] of [
    [draft({ accept_coordination: true }), { coordinating: true, selection: null, quote: null, confirmation: proof },
      { ...receipt, status: 'coordinating', amount_due: null, expires_at: null }],
    [draft(), { ...initial, selection: card, quote: covered },
      { ...receipt, status: 'pending_settlement', payment_status: 'settling', amount_due: 0, expires_at: null }],
  ]) {
    const rt = start([ok(view), ok(booked)])
    const preview = await rt.previewAppointment(input, view.selection)
    assert.deepEqual(plain(await rt.submitAppointment(input, preview)), booked)
    assert.equal(rt.calls.length, 2)
    assert.equal(rt.writes.length, 0)
  }
})

test('rejects incomplete dates, untrusted draft keys, duplicate skills and mixed benefits before sending', async () => {
  const rt = start([])
  for (const input of [
    { ...draft(), key: ' ' }, { ...draft(), amount_due: 0 }, { ...draft(), owner: 'b' },
    { ...draft(), duplicate: { key: 'request_1', confirmation: proof } },
    draft({ at: '2027-02-29T00:00:00.000Z' }), draft({ at: '2027-01-08T00:30:01.000Z' }),
    draft({ address: '南路' }), draft({ hospital_id: null }), draft({ address: '南路', hospital_id: null, at: null }),
    draft({ service_version: -0 }), draft({ patient_id: '12' }), draft({ selected_skill_ids: [7, 7] }),
    draft({ selected_skill_ids: Array(1) }), draft({ contact: { name: '陈女士', phone: '000' } }),
    draft({ emergency_contact: { name: '小王', phone: '00000', document: 'x' } }), draft({ source: 'other' }),
  ]) await assert.rejects(() => rt.readAppointmentOptions(input))
  for (const invalid of [null, { ...none, use_points: 1 }, { ...coupon, coupon_id: null }, { ...card, use_points: true },
    { ...coupon, card_id: 1 }, { ...none, price_cents: 10 }]) {
    await assert.rejects(() => rt.previewAppointment(draft(), invalid))
  }
  await assert.rejects(() => rt.previewAppointment(draft({ accept_coordination: true }), none))
  await assert.rejects(() => rt.submitAppointment(draft(), initial))
  assert.equal(rt.calls.length, 0)
})

test('a soft conflict gives only the current buyer the previous numbers and requires an explicit new key', async () => {
  const row = { number: receipt.number, version: 4 }
  const conflict = { statusCode: 409, data: { code: 'duplicate_appointment', duplicates: [{ ...row, contact: 'omit' }],
    duplicate_confirmation: proof, ticket: 'omit' } }
  const rt = start([conflict, ok({ coordinating: false, cash: [], cards: [] })])
  const input = draft()
  const warning = await rt.readAppointmentOptions(input).catch(error => error)
  assert.equal(warning.code, 'duplicate_appointment')
  assert.equal(warning.statusCode, 409)
  assert.deepEqual(plain(warning.duplicates), [row])
  assert.equal(warning.ticket, undefined)
  assert.deepEqual(plain(warning.duplicate), { key: input.key, confirmation: proof })
  assert.equal(rt.calls.length, 1)
  await assert.rejects(() => rt.readAppointmentOptions({ ...input, duplicate: warning.duplicate }))
  await rt.readAppointmentOptions({ ...input, key: 'request_2', duplicate: warning.duplicate })
  assert.deepEqual(plain(rt.calls[1].data.duplicate), plain(warning.duplicate))
  const gate = delayed(conflict)
  const switched = start([gate.handler])
  const pending = switched.readAppointmentOptions(input)
  await gate.started
  switched.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(pending, error => !error.duplicates && !error.duplicate)
  for (const duplicates of [[], [row, row], [{ number: '5', version: 2 }]]) {
    const bad = start([{ ...conflict, data: { ...conflict.data, duplicates } }])
    await assert.rejects(() => bad.readAppointmentOptions(input), error => !error.duplicate)
  }
})

test('previews require consistent arithmetic, method, card usage, deadlines and confirmation', async () => {
  for (const row of [
    { ...initial, selection: coupon }, { ...initial, confirmation: proof.toUpperCase() },
    { ...initial, quote: { ...base, payable_cents: 18900 } },
    { ...initial, quote: { ...base, available_points: -1 } },
    { ...initial, quote: { ...base, payment_minutes: null } },
    { ...initial, coordinating: true }, { ...initial, quote: covered },
    { ...initial, quote: { ...base, points: 1, offset_cents: 1, payable_cents: 18799 } },
  ]) await assert.rejects(() => start([ok(row)]).previewAppointment(draft(), none))
  for (const quote of [{ ...covered, units: 2 }, { ...covered, remaining: 0 }, { ...covered, payable_cents: 1 }]) {
    await assert.rejects(() => start([ok({ ...initial, selection: card, quote })]).previewAppointment(draft(), card))
  }
  for (const bad of [null, { ...receipt, number: 'bad' }, { ...receipt, amount_due: 0 },
    { ...receipt, expires_at: null }, { ...receipt, status: 'coordinating' }, { ...receipt, amount_due: 10 }]) {
    const rt = start([ok(initial), ok(bad)])
    const view = await rt.previewAppointment(draft(), none)
    await assert.rejects(() => rt.submitAppointment(draft(), view), /先查看原预约/)
  }
})

test('rejects edited drafts and copied previews, blocks concurrent taps and does not repeat an ambiguous POST', async () => {
  const gate = delayed(new Error('offline'))
  const rt = start([ok(initial), gate.handler, ok({ ...receipt, version: 4, status: 'scheduled', payment_status: 'paid' })])
  const input = draft()
  const view = await rt.previewAppointment(input, none)
  await assert.rejects(() => rt.submitAppointment({ ...input, key: 'other' }, view))
  await assert.rejects(() => rt.submitAppointment(draft({ patient_version: 4 }), view))
  await assert.rejects(() => rt.submitAppointment(draft({ contact: { name: '小林', phone: '00000' } }), view))
  await assert.rejects(() => rt.submitAppointment(input, { ...view }))
  const pending = rt.submitAppointment(input, view)
  await gate.started
  input.values.contact.name = '已修改'
  assert.equal(rt.calls[1].data.values.contact.name, '小晴')
  await assert.rejects(() => rt.submitAppointment(draft(), view), /正在处理/)
  gate.release()
  await assert.rejects(pending, /查看原预约/)
  assert.equal(rt.calls.length, 2)
  const reread = await rt.submitAppointment(draft(), view)
  assert.equal(reread.status, 'scheduled')
  assert.deepEqual(plain(rt.calls[2].data), plain(rt.calls[1].data))
  assert.equal(rt.writes.length, 0)
})

test('rejects guest, demo, switched and disabled contexts, discards replies after account changes and expiry', async () => {
  for (const rt of [start([], null), start([], credential('a'), 'testA', { demo: true }), start([], credential('a'), 'other')]) {
    await assert.rejects(() => rt.readAppointmentOptions(draft()))
    assert.equal(rt.calls.length, 0)
  }
  for (const change of [rt => { rt.profile.value = { user_no: 'b' } }, rt => { rt.app.value = 'other' },
    rt => { rt.configurationStatus.value = 'disabled' }, rt => { rt.unverifiedRenewals.value++ }]) {
    const gate = delayed(ok(receipt))
    const rt = start([ok(initial), gate.handler])
    const preview = await rt.previewAppointment(draft(), none)
    const pending = rt.submitAppointment(draft(), preview)
    await gate.started
    change(rt)
    gate.release()
    await assert.rejects(pending)
    assert.equal(rt.calls.length, 2)
  }
  const rt = start([ok(initial), expired, ok({ ...credential('a'), token: 'renewed' })])
  const preview = await rt.previewAppointment(draft(), none)
  await assert.rejects(() => rt.submitAppointment(draft(), preview))
  assert.equal(rt.calls.filter(call => call.url.endsWith('/appointments')).length, 1)
})

const existing = { number: receipt.number, version: 3 }
const agreed = { ...existing, owner: 'a' }
const coordinated = { ...existing, selection: none, quote: base, confirmation: proof }
const pending = { ...receipt, version: 4 }

test('coordinated checkout keeps the order, dormant choices and exact amount without booking again', async () => {
  const options = { ...existing, cash: [{ selection: none, quote: base, error: null },
    { selection: coupon, quote: null, error: '该券已过期' }], cards: [{ selection: card, quote: covered, error: null }] }
  const rt = start([ok({ ...options, private: 42 }), ok(coordinated), ok({ ...pending, private: 7 })])
  assert.deepEqual(plain(await rt.readCoordinationOptions(agreed)), options)
  const preview = await rt.previewCoordinationCheckout(agreed, none)
  assert.deepEqual(plain(preview), coordinated)
  assert.ok(Object.isFrozen(preview) && Object.isFrozen(preview.selection) && Object.isFrozen(preview.quote))
  assert.deepEqual(plain(await rt.confirmCoordinationCheckout(agreed, preview)), pending)
  assert.deepEqual(rt.calls.map(c => c.url.split('/appointments/')[1]),
    ['options', 'preview', 'confirm'].map(s => existing.number + '/coordination/checkout/' + s))
  assert.deepEqual(plain(rt.calls.map(c => c.data)), [{ version: 3 }, { version: 3, selection: none },
    { version: 3, selection: none, confirmation: proof }])
  assert.equal(rt.writes.length, 0)
})

test('coordinated zero balance needs separate explicit settlement', async () => {
  const held = { ...pending, status: 'pending_settlement', payment_status: 'settling', amount_due: 0, expires_at: null }
  const rt = start([ok({ ...coordinated, selection: card, quote: covered }), ok(held)])
  const preview = await rt.previewCoordinationCheckout(agreed, card)
  assert.deepEqual(plain(await rt.confirmCoordinationCheckout(agreed, preview)), held)
  assert.equal(rt.calls.length, 2)
})

test('coordinated choices and confirmation must belong to that buyer, version, order and renewal', async () => {
  const rt = start([ok(coordinated)])
  await assert.rejects(rt.previewCoordinationCheckout(agreed, null))
  await assert.rejects(rt.previewCoordinationCheckout(agreed, { ...none, amount_due: 0 }))
  await assert.rejects(rt.previewCoordinationCheckout({ ...agreed, owner: 'b' }, none))
  const preview = await rt.previewCoordinationCheckout(agreed, none)
  for (const changes of [{ version: 4 }, { owner: 'b' }, { number: '261229000124' }]) {
    await assert.rejects(rt.confirmCoordinationCheckout({ ...agreed, ...changes }, preview))
  }
  await assert.rejects(rt.confirmCoordinationCheckout(agreed, plain(preview)))
  await assert.rejects(rt.submitAppointment(draft(), preview))
  rt.unverifiedRenewals.value++
  await assert.rejects(rt.confirmCoordinationCheckout(agreed, preview))
  assert.equal(rt.calls.length, 1)
})

test('rejects mismatched coordinated selections, receipt states, amounts and versions', async () => {
  for (const change of [{ version: 4 }, { selection: coupon, quote: reduced }, { quote: { ...base, payable_cents: 1 } },
    { confirmation: '' }, { number: '261229000124' }]) {
    await assert.rejects(start([ok({ ...coordinated, ...change })]).previewCoordinationCheckout(agreed, none))
  }
  for (const change of [{ version: 3 }, { status: 'scheduled' }, { payment_status: 'paid' }, { scheduled_at: null },
    { number: '261229000124' }, { amount_due: 1 }, { expires_at: null }]) {
    const rt = start([ok(coordinated), ok({ ...pending, ...change })])
    const preview = await rt.previewCoordinationCheckout(agreed, none)
    await assert.rejects(rt.confirmCoordinationCheckout(agreed, preview))
  }
})

test('uncertain coordinated checkout and expired sessions never auto-submit the same proof again', async () => {
  for (const response of [expired, new Error('offline'), { statusCode: 409, data: { code: 'coordination_checkout_unavailable' } }]) {
    const rt = start([ok(coordinated), response, ok({ ...credential('a'), token: 'renewed' })])
    const preview = await rt.previewCoordinationCheckout(agreed, none)
    await assert.rejects(rt.confirmCoordinationCheckout(agreed, preview))
    await assert.rejects(rt.confirmCoordinationCheckout(agreed, preview))
    assert.equal(rt.calls.filter(c => c.url.endsWith('/checkout/confirm')).length, 1)
    assert.equal(rt.calls.length, response === expired ? 3 : 2)
  }
})
