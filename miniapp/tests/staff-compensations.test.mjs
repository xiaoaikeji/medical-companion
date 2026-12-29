import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const source = readFileSync(new URL('../request/staff-compensations.js', import.meta.url), 'utf8')
assert.match(source, /^import \{ requestForStaff \} from '\.\.\/store\/session\.js'$/m)
const names = ['readStaffCompensations', 'readStaffCompensation', 'requestStaffCompensation']
const plain = value => JSON.parse(JSON.stringify(value))

function runtime(replies) {
  const calls = []
  const role = Object.freeze({})
  const requestForStaff = async (current, path, options) => {
    calls.push({ current, path, options })
    assert.equal(current, role)
    assert.ok(path.startsWith('staff/compensations'))
    assert.equal(options.expectedStatus, 200)
    const next = replies.shift()
    if (next instanceof Error) throw next
    return next
  }
  const api = runInNewContext(source.replace(/^import .*$/gm, '').replace(/^export /gm, '') +
    '\n;({' + names.join(',') + '})', { requestForStaff })
  return { ...api, role, calls }
}

const number = '261229000005', attempt_no = '261229000015'
const accepted_at = '2026-12-29T07:59:00.650Z', arrived_at = '2026-12-29T08:10:00.150Z'
const cancel_requested_at = '2026-12-29T08:10:00.333Z', cancelled_at = '2026-12-29T08:10:02.000Z'
const available = { number, attempt_no, status: 'available', accepted_at, arrived_at, cancel_requested_at, cancelled_at }
const item = { id: 19, number, status: 'available', cancelled_at }
const form = { journey: '转乘公交', reason: '已出发后取消', departed_at: '2026-12-29T08:10:00.999Z', filePath: 'wxfile://tmp/claim.jpg' }
const pending = { ...available, status: 'pending', departed_at: form.departed_at, requested_at: '2026-12-29T08:15:00.000Z' }
const reviewed_at = '2026-12-29T08:20:00.000Z'
const approved = { ...pending, status: 'approved', reviewed_at, amount_cents: 3000 }
const denied = { ...pending, status: 'rejected', reviewed_at, reason: '未能核实实际行程' }

test('only the role and original number discover a cancelled round, retaining no customer or attachment fields', async () => {
  const extras = { contact: 'private', attachment_ids: [1], photo: 'hidden', journey: 'private', refund: {}, reference_cents: 2000 }
  const rt = runtime([{ items: [{ ...item, ...extras }], next_before_id: 18 }, { items: [], next_before_id: null },
    { ...available, ...extras }, { ...pending, ...extras }, { ...approved, ...extras }, { ...denied, ...extras }])
  assert.deepEqual(plain(await rt.readStaffCompensations(rt.role)), { items: [item], next_before_id: 18 })
  assert.deepEqual(plain(await rt.readStaffCompensations(rt.role, 18)), { items: [], next_before_id: null })
  assert.deepEqual(plain(rt.calls[1].options), { expectedStatus: 200, data: { before_id: 18 } })
  for (const expected of [available, pending, approved, denied]) {
    const row = await rt.readStaffCompensation(rt.role, number)
    assert.deepEqual(plain(row), expected)
    assert.ok(Object.isFrozen(row))
    if (expected !== available) await assert.rejects(rt.requestStaffCompensation(rt.role, row, form))
  }
  assert.equal(rt.calls.length, 6)
  assert.equal(rt.calls[2].path, 'staff/compensations/' + number)
  assert.deepEqual(plain(rt.calls[2].options), { expectedStatus: 200 })
})

test('same-second evidence uses a single upload without role headers, raw contact or private file data in the body', async () => {
  for (const departed_at of ['2026-12-29T07:59:00.000Z', form.departed_at]) {
    const receipt = { ...pending, departed_at }
    const rt = runtime([available, receipt])
    const row = await rt.readStaffCompensation(rt.role, number)
    const result = await rt.requestStaffCompensation(rt.role, row, { ...form, departed_at })
    assert.deepEqual(plain(result), receipt)
    assert.deepEqual(plain(rt.calls[1].options), { method: 'POST', expectedStatus: 200,
      upload: { name: 'photo', filePath: form.filePath },
      data: { attempt_no, departed_at, journey: form.journey, reason: form.reason } })
    await assert.rejects(rt.requestStaffCompensation(rt.role, row, form))
    assert.equal(rt.calls.length, 2)
  }
})

test('the earlier of verified arrival and cancellation limits filing and the service may return an older application', async () => {
  const later = '2026-12-29T08:12:30.000Z'
  const start = { ...available, cancel_requested_at: later, cancelled_at: later }
  const receipt = { ...approved, cancel_requested_at: later, cancelled_at: later }
  const rt = runtime([start, receipt])
  const row = await rt.readStaffCompensation(rt.role, number)
  for (const change of [{ departed_at: '2026-12-29T07:58:59.999Z' }, { departed_at: '2026-12-29T08:10:01.000Z' },
    { departed_at: '2026-12-29T08:10' }, { journey: '' }, { reason: '电话 13800000000' }, { filePath: [] },
    { amount_cents: 1 }, { attempt_no: '261229000014' }, { photo: 'saved' }]) {
    await assert.rejects(rt.requestStaffCompensation(rt.role, row, { ...form, ...change }))
  }
  await assert.rejects(rt.requestStaffCompensation({}, row, form))
  await assert.rejects(rt.requestStaffCompensation(rt.role, plain(row), form))
  assert.deepEqual(plain(await rt.requestStaffCompensation(rt.role, row, { ...form, departed_at: accepted_at })), receipt)
  assert.equal(rt.calls.length, 2)
})

test('malformed pages, approval amounts, timestamps and wrong round receipts cannot create false progress', async () => {
  for (const bad of [{ items: null }, { items: [item, item] }, { items: [{ ...item, id: '19' }] },
    { items: [{ ...item, number: 1 }] }, { items: [item], next_before_id: 20 }]) {
    const rt = runtime([{ items: [], next_before_id: null, ...bad }])
    await assert.rejects(rt.readStaffCompensations(rt.role))
  }
  for (const bad of [{ ...available, amount_cents: 1 }, { ...pending, reviewed_at }, { ...pending, approved: true, status: 'other' },
    { ...denied, reason: ' ' }, { ...approved, amount_cents: 0 }, { ...approved, amount_cents: 100.5 },
    { ...approved, reviewed_at: accepted_at }, { ...available, arrived_at: '2026-12-31' }]) {
    const rt = runtime([bad])
    await assert.rejects(rt.readStaffCompensation(rt.role, number))
  }
  for (const bad of [available, { ...pending, attempt_no: '261229000014' }, { ...pending, number: '261229000007' },
    { ...pending, accepted_at: '2026-12-29T07:59:00.001Z' }]) {
    const rt = runtime([available, bad])
    const row = await rt.readStaffCompensation(rt.role, number)
    await assert.rejects(rt.requestStaffCompensation(rt.role, row, form), /重读/)
  }
  const rt = runtime([])
  await assert.rejects(rt.readStaffCompensation(rt.role, number + '?user_id=1'))
  await assert.rejects(rt.readStaffCompensations(rt.role, 0))
  assert.equal(rt.calls.length, 0)
})

test('the same reviewed round cannot be re-sent on double taps, role conflict, expired login or a lost reply', async () => {
  let release
  const wait = new Promise(resolve => { release = resolve })
  const rt = runtime([available, available, wait])
  const one = await rt.readStaffCompensation(rt.role, number)
  const two = await rt.readStaffCompensation(rt.role, number)
  const sending = rt.requestStaffCompensation(rt.role, one, form)
  await assert.rejects(rt.requestStaffCompensation(rt.role, one, form))
  await assert.rejects(rt.requestStaffCompensation(rt.role, two, form))
  release(pending)
  assert.deepEqual(plain(await sending), pending)
  assert.equal(rt.calls.length, 3)
  for (const error of [new Error('offline'), Object.assign(new Error('changed'), { code: 'role_changed', statusCode: 409 }),
    Object.assign(new Error('expired'), { code: 'session_expired', statusCode: 401 })]) {
    const session = runtime([available, error, approved])
    const row = await session.readStaffCompensation(session.role, number)
    await assert.rejects(session.requestStaffCompensation(session.role, row, form))
    await assert.rejects(session.requestStaffCompensation(session.role, row, form))
    assert.equal(session.calls.length, 2)
    assert.deepEqual(plain(await session.readStaffCompensation(session.role, number)), approved)
  }
})
