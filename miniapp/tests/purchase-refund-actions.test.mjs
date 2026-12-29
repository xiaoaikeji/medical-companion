import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const names = 'previewMembershipRefund,submitMembershipRefund,previewPassRefund,submitPassRefund'
const fee = { owner: 'a', id: 38, number: '261229000038' }
const pass = { owner: 'a', id: 7, number: 'card-001' }
const amount = { paid_cents: 9800, refunded_cents: 1000, reserved_cents: 800, ceiling_cents: 8000,
  requested_cents: 9000, suggested_cents: 8000 }
const zero = { paid_cents: 0, refunded_cents: 0, reserved_cents: 0, ceiling_cents: 0,
  requested_cents: null, suggested_cents: null }
const preview = { id: fee.id, number: fee.number, kind: 'fee', intent: 'end', blocked: false, cash: amount,
  confirmation: 'offer-a' }
const groups = [{ title: '门诊陪同', remaining: 2, count: 1 }, { title: '出院办理', remaining: 1, count: 0 }]
const card = { id: pass.id, number: pass.number, kind: 'pass', action: 'revoke_groups', groups, used: true,
  occupied: false, expired: false, confirmation: 'offer-b', cash: { ...amount, reference_cents: null, suggested_cents: null } }
const partial = { action: 'revoke_groups', groups: [{ title: '门诊陪同', count: 1 }], requested_cents: 9000 }
const exit = { intent: 'end', requested_cents: 9000 }
const reason = '复诊计划变更'
const receipt = ({ id, number, kind, cash }) => ({ id, number, kind, status: 'requested',
  requested_at: '2026-12-29T05:00:00.000Z', requested_cents: cash.requested_cents })
function start(replies, saved = credential('a'), appId = 'testA', options) {
  const rt = accountRuntime('purchase-refund-actions', names, replies, saved, appId, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('member quote preserves an over-ceiling request, confirmation sends only the proof and reason', async () => {
  for (const intent of ['end', 'retain', 'balance']) {
    const result = { ...preview, intent, blocked: intent === 'retain' }
    const rt = start([ok(result), ok({ ...receipt(result), transaction_no: 'omit' })])
    const input = { ...exit, intent }
    const shown = await rt.previewMembershipRefund(fee, input)
    const { confirmation, ...fields } = result
    assert.deepEqual(plain(shown), fields)
    assert.equal(rt.calls.length, 1)
    await assert.rejects(rt.submitPassRefund(shown, reason))
    await assert.rejects(rt.submitMembershipRefund({ ...shown }, reason))
    assert.deepEqual(plain(await rt.submitMembershipRefund(shown, ' ' + reason + ' ')), receipt(result))
    await assert.rejects(rt.submitMembershipRefund(shown, reason))
    assert.deepEqual(rt.calls.map(c => plain(c.data)), [input, { confirmation, reason }])
    assert.ok(rt.calls[0].url.endsWith('/membership_purchases/38/refunds/preview'))
    assert.ok(rt.calls[1].url.endsWith('/membership_purchases/38/refunds'))
    assert.ok(rt.calls.every(c => c.method === 'POST'))
    assert.equal(rt.writes.length, 0)
  }
})

test('pass quote checks each original group, preserves a missing reference and strips private fields', async () => {
  const rt = start([ok({ ...card, holder: 10, groups: groups.map(g => ({ ...g, bucket: 'private' })) }), ok(receipt(card))])
  const display = await rt.previewPassRefund(pass, partial)
  const { confirmation, ...fields } = card
  assert.deepEqual(plain(display), fields)
  assert.ok(Object.isFrozen(display.groups[0]))
  await assert.rejects(rt.submitMembershipRefund(display, reason))
  assert.deepEqual(plain(await rt.submitPassRefund(display, reason)), receipt(card))
  assert.ok(rt.calls[0].url.endsWith('/pass_purchases/7/refunds/preview'))
  assert.ok(rt.calls[1].url.endsWith('/pass_purchases/7/refunds'))
  assert.deepEqual(rt.calls.map(c => plain(c.data)), [partial, { confirmation, reason }])
})

test('a zero-cash exit never implies cash or completion, a full revocation uses only remaining units', async () => {
  const free = { ...preview, kind: 'fee_exit', cash: zero }
  const whole = { ...card, action: 'void', kind: 'pass_benefit', groups: groups.map(g => ({ ...g, count: g.remaining })),
    cash: { ...zero, reference_cents: null } }
  const rt = start([ok(free), ok(receipt(free)), ok(whole), ok(receipt(whole))])
  const feeExit = await rt.previewMembershipRefund(fee, { intent: 'end' })
  assert.equal((await rt.submitMembershipRefund(feeExit, reason)).requested_cents, null)
  const cancel = await rt.previewPassRefund(pass, { action: 'void' })
  assert.equal((await rt.submitPassRefund(cancel, reason)).status, 'requested')
  const keep = { ...card, action: 'keep', groups: groups.map(g => ({ ...g, count: 0 })) }
  const app = start([ok(keep)])
  await app.previewPassRefund(pass, { action: 'keep', requested_cents: 9000 })
})

test('only reviewed paid card evidence can report approval, never a refund execution result', async () => {
  const full = { ...card, used: false, action: 'void', groups: groups.map(g => ({ ...g, count: g.remaining })),
    cash: { ...amount, refunded_cents: 0, reserved_cents: 0, ceiling_cents: 9800, requested_cents: null,
      suggested_cents: 9800, reference_cents: 9800 } }
  const rt = start([ok(full), ok({ ...receipt(full), status: 'approved' })])
  assert.equal((await rt.submitPassRefund(await rt.previewPassRefund(pass, { action: 'void' }), reason)).status, 'approved')
  for (const change of [{ status: 'approved' }, { status: 'succeeded' }, { number: fee.number }, { id: 99 },
    { requested_at: 'today' }, { requested_cents: 8000 }, { kind: 'pass_benefit' }]) {
    const a = start([ok(card), ok({ ...receipt(card), ...change })])
    await assert.rejects(a.submitPassRefund(await a.previewPassRefund(pass, partial), reason))
  }
})

test('mixed inputs, unsupported selections, identity data and invalid application amounts stay local', async () => {
  const rt = start([])
  for (const change of [{ groups: [] }, { groups: [partial.groups[0], partial.groups[0]] },
    { groups: [{ title: 'x', count: 0 }] }, { groups: [{ title: 'x', count: 1, id: 4 }] }, { action: 'void' },
    { action: 'keep' }, { requested_cents: 0 }, { requested_cents: null }, { requested_cents: 1e12 }, { user_id: 1 }]) {
    await assert.rejects(rt.previewPassRefund(pass, { ...partial, ...change }))
  }
  for (const bad of [{ intent: 'manual' }, { intent: 'end', requested_cents: 1e10 }, { ...exit, action: 'keep' }]) {
    await assert.rejects(rt.previewMembershipRefund(fee, bad))
  }
  for (const change of [{ owner: 'b' }, { number: pass.number }, { id: 0 }]) {
    await assert.rejects(rt.previewMembershipRefund({ ...fee, ...change }, exit))
  }
  assert.equal(rt.calls.length, 0)
  const app = start([ok(preview)])
  const display = await app.previewMembershipRefund(fee, exit)
  for (const bad of ['', '   ', 'a'.repeat(301), '123-45 67', null]) await assert.rejects(app.submitMembershipRefund(display, bad))
  assert.equal(app.calls.length, 1)
})

test('wrong groups, numbers, totals, benefit flags and missing proof are rejected', async () => {
  for (const change of [{ id: 9 }, { number: 'another' }, { used: 1 }, { confirmation: '' },
    { groups: [groups[1]] }, { groups: [groups[0], groups[0]] }, { groups: [{ ...groups[0], remaining: 0 }] },
    { groups: [{ ...groups[0], count: 2 }] }, { kind: 'pass_benefit' }, { action: 'keep' },
    ...[{ reserved_cents: 0 }, { suggested_cents: 9000 }, { suggested_cents: 0 }, { requested_cents: 8000 }, { reference_cents: -1 }]
      .map(c => ({ cash: { ...card.cash, ...c } }))]) {
    await assert.rejects(start([ok({ ...card, ...change })]).previewPassRefund(pass, partial))
  }
})

test('stale drafts, changed login, simultaneous taps and lost responses cannot trigger another request', async () => {
  for (const change of [rt => { rt.app.value = 'other' }, rt => { rt.configurationStatus.value = 'disabled' },
    rt => { rt.profile.value = { user_no: 'b' } }, rt => { rt.unverifiedRenewals.value++ }]) {
    const rt = start([ok(preview)])
    const shown = await rt.previewMembershipRefund(fee, exit)
    change(rt)
    await assert.rejects(rt.submitMembershipRefund(shown, reason))
    assert.equal(rt.calls.length, 1)
  }
  const first = delayed(ok(receipt(card)))
  const rt = start([ok(card), first.handler])
  const shown = await rt.previewPassRefund(pass, partial)
  const task = rt.submitPassRefund(shown, reason)
  await first.started
  await assert.rejects(rt.submitPassRefund(shown, reason))
  await assert.rejects(rt.previewPassRefund(pass, partial))
  rt.app.value = 'other'
  first.release()
  await assert.rejects(task)
  assert.equal(rt.calls.length, 2)
  for (const response of [expired, new Error('offline'), { statusCode: 409, data: {} }]) {
    const a = start([ok(preview), response])
    const display = await a.previewMembershipRefund(fee, exit)
    await assert.rejects(a.submitMembershipRefund(display, reason))
    await assert.rejects(a.submitMembershipRefund(display, reason))
    assert.equal(a.calls.filter(c => c.url.endsWith('/refunds')).length, 1)
  }
})
