import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { delayed, plain } from './account-runtime.mjs'

function source(file) {
  return readFileSync(new URL('../request/' + file + '.js', import.meta.url), 'utf8')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
}
const account = runInNewContext(source('account-page') + '\n;({ positiveInt, nonNegativeInt, parseTimestamp })')
const methods = 'readStaffLeaves, previewStaffLeave, submitStaffLeave, withdrawStaffLeave, readStaffAvailability, changeStaffAvailability, requestStaffExit, readStaffExitResult'
const staff = Object.freeze({ role: 'staff' })
const other = Object.freeze({ role: 'staff' })
const span = { start_at: '2027-02-01T01:00:00.000Z', end_at: '2027-02-01T02:00:00.000Z' }
const quote = { ...span, confirmation: 'c'.repeat(64), items: [{ at: span.start_at, kind: 'invited' }] }
const details = { key: 'winter-1', reason: '陪家人复诊' }
const pending = { ...span, status: 'pending', version: 1, no: '270201123456', reason: details.reason, pending_orders: 1, opinion: null }
const withdrawn = { ...pending, status: 'withdrawn', version: 2 }
const active = { status: 1, version: 'a'.repeat(64) }
const rest = { status: 4, version: 'b'.repeat(64) }
const target = { number: '270201999999', attempt_no: '270201123789' }
const exit = { ...target, version: 3 }
const result = { ...target, status: 'pending', opinion: null }

function setup(...replies) {
  const calls = []
  const requestForStaff = async (role, path, options) => {
    assert.equal(role, staff)
    calls.push(plain({ path, ...options }))
    if (replies.length === 0) throw new Error('unexpected request')
    const reply = replies.shift()
    if (reply instanceof Error) throw reply
    return typeof reply === 'function' ? reply() : reply
  }
  return { calls, ...runInNewContext(source('staff-leaves') + '\n;({' + methods + '})', { requestForStaff, ...account }) }
}

test('preview, file, list and withdraw only the original confirmed request', async () => {
  const api = setup(quote, pending, { items: [pending] }, withdrawn)
  const view = await api.previewStaffLeave(staff, span)
  assert.deepEqual(plain(view), { ...span, items: quote.items })
  assert.ok(Object.isFrozen(view) && Object.isFrozen(view.items[0]))
  await assert.rejects(api.submitStaffLeave(other, view, details))
  await assert.rejects(api.submitStaffLeave(staff, { ...view }, details))
  await assert.rejects(api.submitStaffLeave(staff, view, { ...details, items: [] }))
  const created = await api.submitStaffLeave(staff, view, details)
  assert.deepEqual(plain(created), pending)
  await assert.rejects(api.submitStaffLeave(staff, view, details))
  const previous = await api.readStaffLeaves(staff)
  assert.deepEqual(plain(previous), { items: [pending] })
  await assert.rejects(api.withdrawStaffLeave(other, previous.items[0]))
  await assert.rejects(api.withdrawStaffLeave(staff, pending))
  assert.deepEqual(plain(await api.withdrawStaffLeave(staff, previous.items[0])), withdrawn)
  await assert.rejects(api.withdrawStaffLeave(staff, previous.items[0]))
  assert.deepEqual(api.calls, [
    { path: 'staff/leaves/preview', method: 'POST', expectedStatus: 200, data: span },
    { path: 'staff/leaves', method: 'POST', expectedStatus: 200, data: { ...span, ...details, confirmation: quote.confirmation } },
    { path: 'staff/leaves', expectedStatus: 200 },
    { path: 'staff/leaves/270201123456/withdraw', method: 'POST', expectedStatus: 200, data: { version: 1 } },
  ])
})

test('public overlap types preserve repeats without revealing any order identifiers', async () => {
  const items = ['invited', 'accepted', 'serving', 'held', 'payment_unknown', 'accepted'].map(kind => ({ kind, at: span.start_at }))
  const api = setup({ ...quote, items })
  assert.deepEqual(plain((await api.previewStaffLeave(staff, span)).items), items)
})

for (const [field, value] of Object.entries({
  impersonation: { ...span, user_id: 12 }, invalidDay: { ...span, end_at: '2027-02-31T01:00:00.000Z' },
  reversed: { ...span, start_at: span.end_at }, offset: { ...span, end_at: '2027-02-01T02:00:00+00:00' },
})) {
  test('reject malformed leave time or user override before requesting ' + field, async () => {
    const api = setup()
    await assert.rejects(api.previewStaffLeave(staff, value))
    assert.equal(api.calls.length, 0)
  })
}

for (const [field, value] of Object.entries({
  old: { ...quote, end_at: span.start_at }, leak: { ...quote, items: [{ ...quote.items[0], patient: '王女士' }] },
  kind: { ...quote, items: [{ ...quote.items[0], kind: 'finished' }] }, weak: { ...quote, confirmation: null },
  sparse: { ...quote, items: Array(1) }, extra: { ...quote, id: 9 },
})) {
  test('reject unexpected preview result ' + field, async () => {
    await assert.rejects(setup(value).previewStaffLeave(staff, span))
  })
}

test('only active leaves issued for the current role can be withdrawn', async () => {
  for (const status of ['ended', 'withdrawn', 'rejected']) {
    const api = setup({ items: [{ ...pending, status }] })
    const row = (await api.readStaffLeaves(staff)).items[0]
    await assert.rejects(api.withdrawStaffLeave(staff, row))
    assert.equal(api.calls.length, 1)
  }
  const approved = { ...pending, status: 'approved', opinion: '已核对' }
  const api = setup({ items: [approved] }, { ...withdrawn, opinion: approved.opinion })
  const row = (await api.readStaffLeaves(staff)).items[0]
  assert.equal((await api.withdrawStaffLeave(staff, row)).opinion, approved.opinion)
})

test('leave history rejects repeated numbers, personal identifiers and unsafe values', async () => {
  for (const items of [[pending, pending], [{ ...pending, taker_id: 9 }], [{ ...pending, version: 0 }],
    [{ ...pending, opinion: '请联系 130-0000-1234' }], [{ ...pending, pending_orders: -1 }], [null]]) {
    await assert.rejects(setup({ items }).readStaffLeaves(staff))
  }
})

test('unsure result and rejected writes are never sent automatically or recycled', async () => {
  const expired = Object.assign(new Error('session'), { code: 'role_changed', statusCode: 409 })
  for (const reply of [expired, new Error('offline'), { ...pending, pending_orders: 0 }, { ...pending, status: 'approved' }]) {
    const api = setup(quote, reply)
    const view = await api.previewStaffLeave(staff, span)
    for (const invalid of [{ ...details, key: ' ' }, { ...details, reason: '130 0000 1234' }]) {
      await assert.rejects(api.submitStaffLeave(staff, view, invalid))
    }
    await assert.rejects(api.submitStaffLeave(staff, view, details), reply === expired ? { code: 'role_changed' } : /未确认/)
    await assert.rejects(api.submitStaffLeave(staff, view, details))
    assert.equal(api.calls.length, 2)
  }
})

test('status switches use a private one-time version bound to the issued role', async () => {
  const api = setup(active, rest, { ...active, version: 'e'.repeat(64) })
  const initial = await api.readStaffAvailability(staff)
  assert.deepEqual(plain(initial), { status: 1 })
  await assert.rejects(api.changeStaffAvailability(other, initial, 4))
  await assert.rejects(api.changeStaffAvailability(staff, { ...initial }, 4))
  for (const status of [1, '4', false, 2, 3]) await assert.rejects(api.changeStaffAvailability(staff, initial, status))
  const changed = await api.changeStaffAvailability(staff, initial, 4)
  await assert.rejects(api.changeStaffAvailability(staff, initial, 4))
  assert.equal(changed.status, 4)
  assert.equal((await api.changeStaffAvailability(staff, changed, 1)).status, 1)
  assert.equal(api.calls.length, 3)
  assert.deepEqual(api.calls[1], { path: 'staff/availability', data: { status: 4, version: active.version }, method: 'POST', expectedStatus: 200 })
  assert.deepEqual(api.calls[2].data, { status: 1, version: rest.version })
})

test('reject stale, unapproved or leaky status, and a switch with the old snapshot', async () => {
  for (const value of [{ ...active, status: 3 }, { ...rest, token: 'x' }, { ...active, version: '' }]) {
    await assert.rejects(setup(value).readStaffAvailability(staff))
  }
  const api = setup(active, { ...rest, version: active.version })
  await assert.rejects(api.changeStaffAvailability(staff, await api.readStaffAvailability(staff), 4))
})

test('only the accepted round is targeted, with explicit pending outcome and without auto-replay', async () => {
  const delay = delayed({ ...result, version: 4 })
  const api = setup(delay.handler, result, { ...result, status: 'approved', opinion: '同意退出' })
  const first = api.requestStaffExit(staff, exit, details.reason)
  await delay.started
  await assert.rejects(api.requestStaffExit(staff, exit, details.reason))
  delay.release()
  assert.deepEqual(plain(await first), { ...result, version: 4 })
  assert.deepEqual(plain(await api.readStaffExitResult(staff, target)), result)
  assert.equal((await api.readStaffExitResult(staff, target)).status, 'approved')
  const path = 'staff/appointments/' + target.number + '/' + target.attempt_no + '/exit'
  assert.deepEqual(api.calls, [
    { path, method: 'POST', expectedStatus: 200, data: { version: 3, reason: details.reason } },
    { path: path + '_result', expectedStatus: 200 }, { path: path + '_result', expectedStatus: 200 },
  ])
})

test('reject old versions, wrong rounds and unrelated order fields', async () => {
  const api = setup()
  for (const value of [{ ...exit, version: -0 }, { ...exit, version: 2 ** 53 },
    { ...exit, number: 123 }, { ...exit, attempt_no: '123' }, { ...exit, order_id: 1 }]) {
    await assert.rejects(api.requestStaffExit(staff, value, details.reason))
  }
  assert.equal(api.calls.length, 0)
  for (const item of [{ ...result, version: 3 }, { ...result, version: 4, status: 'approved' },
    { ...result, version: 4, attempt_no: target.number }]) {
    await assert.rejects(setup(item).requestStaffExit(staff, exit, details.reason))
  }
  await assert.rejects(setup({ ...result, version: 5 }).readStaffExitResult(staff, target))
  await assert.rejects(setup({ ...result, opinion: '待核实' }).readStaffExitResult(staff, target))
})
