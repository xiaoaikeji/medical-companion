import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, delayed, plain, expired, credential } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const OTHER_NO = '202612130002'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }
const START = '2026-12-13T10:00:00.000Z'
const PREV_START = '2026-12-13T09:00:00.000Z'
const DUE = '2026-12-13T09:30:00.000Z'
const DUP = { order_id: 11, number: OTHER_NO, version: 0 }

const NAMES = [
  'requestAppointmentChange',
  'receiveAppointmentChange',
  'receiveAppointmentCoordination',
  'respondAppointmentChange',
  'respondAppointmentCoordination',
].join(', ')

function runtimeFor(replies) {
  const rt = accountRuntime('appointment-arrangements', NAMES, replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

const receiptBase = overrides => ({
  number: ORDER_NO,
  version: 3,
  taker_id: 5,
  nickname: '陈护',
  start_at: START,
  reply_due_at: DUE,
  difference: 0,
  duplicates: [{ ...DUP, extra: 'drop' }],
  secret: 'drop',
  ...overrides,
})

test('executes all five arrangement actions with whitelist payloads and projections', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 4, state: 'requested', internal: 1 }),
    ok({ number: ORDER_NO, version: 4, state: 'requested' }),
    ok(receiptBase({ reply_due_at: START, previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ version: 4, previous_start: PREV_START, previous_person: 8 })),
    ok(receiptBase({ price: 18800, amount_due: null })),
    ok({ number: ORDER_NO, version: 4, state: 'applied', debug: true }),
    ok({ number: ORDER_NO, version: 4, state: 'review' }),
    ok({ number: ORDER_NO, version: 4, state: 'refund' }),
    ok({ number: ORDER_NO, version: 4, state: 'agreed' }),
    ok({ number: ORDER_NO, version: 4, state: 'declined' }),
    ok({ number: ORDER_NO, version: 4, state: 'reselect' }),
  ])

  assert.deepEqual(plain(await rt.requestAppointmentChange(TARGET, { kind: 'replace', reason: '  时间冲突  ' })),
    { number: ORDER_NO, version: 4, state: 'requested' })
  assert.deepEqual(plain(await rt.requestAppointmentChange(TARGET, { kind: 'reschedule', start_at: START })),
    { number: ORDER_NO, version: 4, state: 'requested' })

  assert.deepEqual(plain(await rt.receiveAppointmentChange(TARGET)), {
    number: ORDER_NO, version: 3, taker_id: 5, nickname: '陈护', start_at: START,
    reply_due_at: START, difference: 0, duplicates: [DUP], previous_start: PREV_START, previous_person: null,
  })
  assert.deepEqual(plain(await rt.receiveAppointmentChange(TARGET)), {
    number: ORDER_NO, version: 4, taker_id: 5, nickname: '陈护', start_at: START,
    reply_due_at: DUE, difference: 0, duplicates: [DUP], previous_start: PREV_START, previous_person: 8,
  })
  assert.deepEqual(plain(await rt.receiveAppointmentCoordination(TARGET)), {
    number: ORDER_NO, version: 3, taker_id: 5, nickname: '陈护', start_at: START,
    reply_due_at: DUE, difference: 0, duplicates: [DUP], price: 18800, amount_due: null,
  })

  assert.deepEqual(plain(await rt.respondAppointmentChange(TARGET, 'agree', [{ ...DUP, extra: 'drop' }])),
    { number: ORDER_NO, version: 4, state: 'applied' })
  assert.deepEqual(plain(await rt.respondAppointmentChange(TARGET, 'decline')),
    { number: ORDER_NO, version: 4, state: 'review' })
  assert.deepEqual(plain(await rt.respondAppointmentChange(TARGET, 'decline_all')),
    { number: ORDER_NO, version: 4, state: 'refund' })
  assert.deepEqual(plain(await rt.respondAppointmentCoordination(TARGET, 'agree', [])),
    { number: ORDER_NO, version: 4, state: 'agreed' })
  assert.deepEqual(plain(await rt.respondAppointmentCoordination(TARGET, 'decline')),
    { number: ORDER_NO, version: 4, state: 'declined' })
  assert.deepEqual(plain(await rt.respondAppointmentCoordination(TARGET, 'reselect')),
    { number: ORDER_NO, version: 4, state: 'reselect' })

  assert.equal(rt.calls.length, 11)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/change/request$'))
  assert.deepEqual(plain(rt.calls[0].data), { version: 3, kind: 'replace', reason: '时间冲突' })
  assert.deepEqual(plain(rt.calls[1].data), { version: 3, kind: 'reschedule', start_at: START })
  assert.match(rt.calls[2].url, new RegExp('/appointments/' + ORDER_NO + '/change/receipt$'))
  assert.deepEqual(plain(rt.calls[2].data), { version: 3 })
  assert.match(rt.calls[4].url, new RegExp('/appointments/' + ORDER_NO + '/coordination/receipt$'))
  assert.match(rt.calls[5].url, new RegExp('/appointments/' + ORDER_NO + '/change/response$'))
  assert.deepEqual(plain(rt.calls[5].data), { version: 3, decision: 'agree', confirmed_duplicates: [DUP] })
  assert.deepEqual(plain(rt.calls[6].data), { version: 3, decision: 'decline' })
  assert.match(rt.calls[8].url, new RegExp('/appointments/' + ORDER_NO + '/coordination/response$'))
  assert.deepEqual(plain(rt.calls[8].data), { version: 3, decision: 'agree', confirmed_duplicates: [] })
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid inputs before sending any request', async () => {
  const rt = runtimeFor([])
  const badDetails = [
    null,
    { kind: 'replace', reason: '   ' },
    { kind: 'replace', reason: '请联系 123-4567' },
    { kind: 'replace', reason: '字'.repeat(301) },
    { kind: 'replace', reason: 'ok', extra: 1 },
    { kind: 'reschedule', start_at: '2026-12-13T10:00:30.000Z' },
    { kind: 'reschedule', start_at: '2026-12-13T10:00:00Z' },
    { kind: 'reschedule', start_at: START, reason: 'mix' },
    { kind: 'other', reason: 'x' },
  ]
  for (const details of badDetails) {
    await assert.rejects(() => rt.requestAppointmentChange(TARGET, details))
  }

  for (const decision of ['reselect', 'toString', '']) {
    await assert.rejects(() => rt.respondAppointmentChange(TARGET, decision))
  }
  for (const decision of ['decline_all', 'toString', '']) {
    await assert.rejects(() => rt.respondAppointmentCoordination(TARGET, decision))
  }

  await assert.rejects(() => rt.respondAppointmentChange(TARGET, 'agree'))
  await assert.rejects(() => rt.respondAppointmentChange(TARGET, 'agree', null))
  await assert.rejects(() => rt.respondAppointmentCoordination(TARGET, 'agree'))
  for (const extra of [[], null, undefined]) {
    await assert.rejects(() => rt.respondAppointmentChange(TARGET, 'decline', extra))
    await assert.rejects(() => rt.respondAppointmentCoordination(TARGET, 'reselect', extra))
  }

  const badDups = [
    new Array(1),
    [{ order_id: 1, number: ORDER_NO, version: 0 }],
    [DUP, { order_id: 11, number: '202612130003', version: 0 }],
    [DUP, { order_id: 12, number: OTHER_NO, version: 0 }],
    [{ order_id: 0, number: OTHER_NO, version: 0 }],
    [{ order_id: 11, number: OTHER_NO, version: -0 }],
    [{ order_id: 11, number: OTHER_NO }],
  ]
  for (const list of badDups) {
    await assert.rejects(() => rt.respondAppointmentChange(TARGET, 'agree', list))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed stale or cross-branch responses', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, state: 'requested' }),
    ok({ number: ORDER_NO, version: 4, state: 'applied' }),
    ok({ number: ORDER_NO, version: 3, state: 'applied' }),
    ok({ number: ORDER_NO, version: 4, state: 'agreed' }),
    ok({ number: ORDER_NO, version: 4, state: 'refund' }),
    ok(receiptBase({ reply_due_at: '2026-12-13T10:01:00.000Z', previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ difference: -0, previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ difference: 1, previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ previous_start: PREV_START, previous_person: 0 })),
    ok(receiptBase({ price: 18800, amount_due: null })),
    ok(receiptBase({ price: 18800, amount_due: 0 })),
    ok(receiptBase({ price: 0, amount_due: null })),
    ok(receiptBase({ previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ duplicates: [{ order_id: 1, number: ORDER_NO, version: 0 }], previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ duplicates: [DUP, { order_id: 11, number: '202612130003', version: 0 }], previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ duplicates: [DUP, { order_id: 12, number: OTHER_NO, version: 0 }], previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ duplicates: new Array(1), previous_start: PREV_START, previous_person: null })),
    ok(receiptBase({ duplicates: [{ order_id: 11, number: OTHER_NO, version: -0 }], previous_start: PREV_START, previous_person: null })),
  ])

  await assert.rejects(() => rt.requestAppointmentChange(TARGET, { kind: 'reschedule', start_at: START }))
  await assert.rejects(() => rt.requestAppointmentChange(TARGET, { kind: 'reschedule', start_at: START }))
  await assert.rejects(() => rt.respondAppointmentChange(TARGET, 'agree', []))
  await assert.rejects(() => rt.respondAppointmentChange(TARGET, 'agree', []))
  await assert.rejects(() => rt.respondAppointmentCoordination(TARGET, 'decline'))

  for (let i = 0; i < 5; i += 1) {
    await assert.rejects(() => rt.receiveAppointmentChange(TARGET))
  }
  for (let i = 0; i < 3; i += 1) {
    await assert.rejects(() => rt.receiveAppointmentCoordination(TARGET))
  }
  for (let i = 0; i < 5; i += 1) {
    await assert.rejects(() => rt.receiveAppointmentChange(TARGET))
  }
  assert.equal(rt.writes.length, 0)
})

test('rejects wrong owner target and late response after account switch', async () => {
  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.receiveAppointmentChange({ ...TARGET, owner: 'b' }))
  assert.equal(wrongOwner.calls.length, 0)

  const gate = delayed(ok({ number: ORDER_NO, version: 4, state: 'requested' }))
  const switching = runtimeFor([gate.handler])
  const pending = switching.requestAppointmentChange(TARGET, { kind: 'replace', reason: '换人' })
  await gate.started
  switching.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(() => pending)
  assert.equal(switching.writes.length, 0)
})

test('a write requires the active buyer in both profile and credential before sending', async () => {
  const invalid = [null, { ...TARGET, version: -0 }, { ...TARGET, version: '3' },
    { ...TARGET, number: '23' }, { ...TARGET, owner: '' }]
  const rt = runtimeFor([])
  for (const target of invalid) await assert.rejects(rt.receiveAppointmentChange(target))
  assert.equal(rt.calls.length, 0)
  for (const [saved, app, demo] of [[null], [credential('b')], [credential('a'), 'other'], [credential('a'), 'testA', true]]) {
    const client = accountRuntime('appointment-arrangements', NAMES, [], saved, app, { demo })
    client.profile.value = { user_no: 'a' }
    await assert.rejects(client.receiveAppointmentCoordination(TARGET))
    assert.equal(client.calls.length, 0)
  }
  rt.configurationStatus.value = 'disabled'
  await assert.rejects(rt.receiveAppointmentChange(TARGET))
  rt.configurationStatus.value = 'ready'
  rt.profile.value = null
  await assert.rejects(rt.receiveAppointmentChange(TARGET))
  assert.equal(rt.calls.length, 0)
})

test('same-order submissions share a lock, failure releases it, late or ambiguous success is not accepted', async () => {
  const row = { number: ORDER_NO, version: 4, state: 'requested' }
  const gate = delayed(ok(row))
  const rt = runtimeFor([gate.handler, new Error('lost'), { statusCode: 201, data: row }, ok(row)])
  const submit = () => rt.requestAppointmentChange(TARGET, { kind: 'replace', reason: '调整安排' })
  const pending = submit()
  await gate.started
  await assert.rejects(rt.respondAppointmentCoordination(TARGET, 'decline'), /正在处理/)
  assert.equal(rt.calls.length, 1)
  rt.app.value = 'other'
  gate.release()
  await assert.rejects(pending)
  rt.app.value = 'testA'
  await assert.rejects(submit(), /刷新原预约/)
  await assert.rejects(submit(), /刷新原预约/)
  assert.deepEqual(plain(await submit()), row)
  assert.equal(rt.calls.length, 4)
})

test('expired login never repeats a write and local renewal cannot send to a new identity', async () => {
  const rt = runtimeFor([expired, ok(credential('a'))])
  await assert.rejects(rt.respondAppointmentChange(TARGET, 'agree', []), { code: 'confirmation_required' })
  assert.equal(rt.calls.filter(c => c.url.includes('/appointments/')).length, 1)
  for (const buyer of ['b', undefined]) {
    const saved = { ...credential('a'), expires_at: '2020-01-01T00:00:00.000Z' }
    const client = accountRuntime('appointment-arrangements', NAMES, [ok(credential(buyer))], saved)
    client.profile.value = { user_no: 'a' }
    await assert.rejects(client.respondAppointmentChange(TARGET, 'decline'))
    assert.ok(client.calls.some(c => c.url.endsWith('/session')))
    assert.equal(client.calls.filter(c => c.url.includes('/appointments/')).length, 0)
  }
})

test('an in-flight target mutation cannot make a stale change receipt look fresh', async () => {
  const target = { ...TARGET }
  const gate = delayed(ok({ number: ORDER_NO, version: target.version, state: 'applied' }))
  const rt = runtimeFor([gate.handler])
  const pending = rt.respondAppointmentChange(target, 'agree', [])
  await gate.started
  target.version = 0
  gate.release()
  await assert.rejects(pending)
})
