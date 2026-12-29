import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { delayed, plain } from './account-runtime.mjs'

function source(file) {
  return readFileSync(new URL('../request/' + file + '.js', import.meta.url), 'utf8')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
}
const account = runInNewContext(source('account-page') + '\n;({ positiveInt, parseTimestamp })')
const names = 'readStaffScheduleEdit, previewStaffScheduleEdit, confirmStaffScheduleEdit'
const staff = Object.freeze({ role: 'staff' })
const other = Object.freeze({ role: 'staff' })
const day = '2028-02-29'
const version = 'e'.repeat(64), confirmation = 'd'.repeat(64)
const slot = (start, end, service_ids = null) => ({ start, end, service_ids })
const morning = slot('09:00', '11:00')
const services = [{ id: 4, name: '服务甲' }, { id: 7, name: '服务乙' }]
const page = { day, source: 'weekly', state: 'scheduled', slots: [morning], version, services }
const rest = { mode: 'rest', slots: [] }
const impact = { kind: 'held', from: '2028-02-29T02:00:00.000Z', to: '2028-02-29T03:00:00.000Z' }
const preview = { day, source: 'date', state: 'rest', ...rest, affected: [impact], contact_required: true, version, confirmation }
const saved = view => ({ ...view, previous_version: view.version, version: 'f'.repeat(64) })

function setup(...replies) {
  const calls = []
  const requestForStaff = async (role, path, options) => {
    assert.equal(role, staff)
    calls.push(plain({ path, ...options }))
    assert.ok(replies.length, 'unexpected request')
    const reply = replies.shift()
    if (reply instanceof Error) throw reply
    return typeof reply === 'function' ? reply() : reply
  }
  return { calls, ...runInNewContext(source('staff-schedule-edit') + '\n;({' + names + '})', { requestForStaff, ...account }) }
}

test('read the original date, review the effective change and submit only its original payload once', async () => {
  const api = setup(page, preview, saved(preview))
  const editor = await api.readStaffScheduleEdit(staff, day)
  assert.deepEqual(plain(editor), { day, source: 'weekly', state: 'scheduled', slots: [morning], services })
  assert.ok(Object.isFrozen(editor) && Object.isFrozen(editor.slots[0]) && Object.isFrozen(editor.services[0]))
  await assert.rejects(api.previewStaffScheduleEdit(other, editor, rest))
  await assert.rejects(api.previewStaffScheduleEdit(staff, { ...editor }, rest))
  const quote = await api.previewStaffScheduleEdit(staff, editor, rest)
  assert.deepEqual(plain(quote), { day, source: 'date', state: 'rest', ...rest, affected: [impact], contact_required: true })
  assert.ok(Object.isFrozen(quote) && Object.isFrozen(quote.affected) && Object.isFrozen(quote.affected[0]))
  await assert.rejects(api.confirmStaffScheduleEdit(other, quote))
  await assert.rejects(api.confirmStaffScheduleEdit(staff, { ...quote }))
  await assert.rejects(api.confirmStaffScheduleEdit(staff, quote, { affected: [] }))
  assert.deepEqual(plain(await api.confirmStaffScheduleEdit(staff, quote)), plain(quote))
  await assert.rejects(api.confirmStaffScheduleEdit(staff, quote))
  await assert.rejects(api.previewStaffScheduleEdit(staff, editor, rest))
  assert.deepEqual(api.calls, [
    { path: 'staff/schedule/edit', expectedStatus: 200, data: { day } },
    { path: 'staff/schedule/preview', method: 'POST', expectedStatus: 200, data: { ...rest, day, version } },
    { path: 'staff/schedule/confirm', method: 'POST', expectedStatus: 200, data: { ...rest, day, version, confirmation } },
  ])
})

test('weekday editor sorts adjacent slots and services once, preserves midnight, and copies the original values', async () => {
  const slots = [slot('07:00', '10:00'), slot('10:00', '24:00', [4, 7])]
  const view = { ...preview, day: '7', source: 'weekly', mode: 'work', state: 'scheduled', slots, contact_required: false, affected: [] }
  const api = setup({ ...page, day: '7', source: 'none', state: 'unset', slots: [] }, view, saved(view))
  const editor = await api.readStaffScheduleEdit(staff, '7')
  const form = { mode: 'work', slots: [slot('10:00', '24:00', [7, 4]), slot('07:00', '10:00')] }
  const quote = await api.previewStaffScheduleEdit(staff, editor, form)
  form.slots[0].service_ids.pop()
  assert.ok(Object.isFrozen(quote.slots[1].service_ids))
  await api.confirmStaffScheduleEdit(staff, quote)
  assert.deepEqual(api.calls[1].data.slots, slots)
  assert.deepEqual(api.calls[2].data.slots, slots)
})

test('restore submits an empty list even if the restored week contains retired services', async () => {
  const view = { ...preview, source: 'weekly', state: 'scheduled', mode: 'restore',
    slots: [slot('09:00', '12:00', [8])], contact_required: false, affected: [] }
  const api = setup({ ...page, source: 'date' }, view, saved(view))
  const editor = await api.readStaffScheduleEdit(staff, day)
  const quote = await api.previewStaffScheduleEdit(staff, editor, { mode: 'restore', slots: [] })
  const receipt = await api.confirmStaffScheduleEdit(staff, quote)
  assert.deepEqual(plain(receipt.slots), view.slots)
  assert.deepEqual(api.calls[2].data, { mode: 'restore', day, slots: [], version, confirmation })
})

test('only a canonical day, one permitted mode and complete non-overlapping time restrictions reach the server', async () => {
  const api = setup(page)
  for (const value of [0, 7, '0', '08', '2027-02-29', '2028-02-1', '2028-02-30', '1&day=6', {}]) {
    await assert.rejects(api.readStaffScheduleEdit(staff, value))
  }
  const editor = await api.readStaffScheduleEdit(staff, day)
  for (const value of [{ ...rest, day }, { ...rest, affected: [] }, { mode: 'restore', slots: [] }, { ...rest, slots: [morning] },
    { mode: 'clear', slots: [] }, { mode: 'work', slots: [] }, { mode: 'work', slots: Array(1) }]) {
    await assert.rejects(api.previewStaffScheduleEdit(staff, editor, value))
  }
  for (const row of [slot('09:00', '11:30'), slot('17:00', '15:00'), slot('24:00', '24:00'), slot('11:00', '24:01'),
    slot('9:00', '13:00'), slot('12:00', '12:00'), { start: '15:00', end: '16:00' }, { ...morning, permission: true },
    ...[[], [0], [4, 4], ['4'], [8], Array(1), [false], [1e20]].map(ids => slot('11:00', '23:59', ids))]) {
    await assert.rejects(api.previewStaffScheduleEdit(staff, editor, { mode: 'work', slots: [morning, row] }))
  }
  assert.equal(api.calls.length, 1)
})

test('a new read or draft invalidates earlier results even when their requests complete late', async () => {
  const first = delayed(page), second = delayed(preview)
  const api = setup(first.handler, page, second.handler, preview, page)
  const old = api.readStaffScheduleEdit(staff, day)
  await first.started
  const editor = await api.readStaffScheduleEdit(staff, day)
  first.release()
  await assert.rejects(old)
  const late = api.previewStaffScheduleEdit(staff, editor, rest)
  await second.started
  const current = await api.previewStaffScheduleEdit(staff, editor, rest)
  second.release()
  await assert.rejects(late)
  await api.readStaffScheduleEdit(staff, day)
  await assert.rejects(api.confirmStaffScheduleEdit(staff, current))
  assert.equal(api.calls.length, 5)
})

test('a pending or uncertain submission must not be repeated or replace a different draft', async () => {
  const delayedWrite = delayed({ ...saved(preview), affected: [], contact_required: false })
  const api = setup(page, preview, delayedWrite.handler)
  const editor = await api.readStaffScheduleEdit(staff, day)
  const quote = await api.previewStaffScheduleEdit(staff, editor, rest)
  const request = api.confirmStaffScheduleEdit(staff, quote)
  await delayedWrite.started
  await assert.rejects(api.confirmStaffScheduleEdit(staff, quote))
  await assert.rejects(api.readStaffScheduleEdit(staff, day))
  await assert.rejects(api.previewStaffScheduleEdit(staff, editor, rest))
  delayedWrite.release()
  await assert.rejects(request, /未确认/)
  await assert.rejects(api.confirmStaffScheduleEdit(staff, quote))
  assert.equal(api.calls.length, 3)
})

test('an impact conflict surfaces unchanged and forces a new read and preview', async () => {
  const conflict = Object.assign(new Error('changed'), { code: 'schedule_changed', statusCode: 409 })
  const api = setup(page, preview, conflict)
  const editor = await api.readStaffScheduleEdit(staff, day)
  const quote = await api.previewStaffScheduleEdit(staff, editor, rest)
  await assert.rejects(api.confirmStaffScheduleEdit(staff, quote), error => error === conflict)
  await assert.rejects(api.confirmStaffScheduleEdit(staff, quote))
  await assert.rejects(api.previewStaffScheduleEdit(staff, editor, rest))
  assert.equal(api.calls.length, 3)
})

test('public affected intervals keep all five states and repeated time ranges', async () => {
  const affected = ['invited', 'accepted', 'serving', 'held', 'payment_unknown'].map(kind => ({ ...impact, kind }))
  const api = setup(page, { ...preview, affected })
  const quote = await api.previewStaffScheduleEdit(staff, await api.readStaffScheduleEdit(staff, day), rest)
  assert.deepEqual(plain(quote.affected), affected)
})

for (const [name, bad] of Object.entries({
  disclosure: { ...page, leave_reason: 'private' }, extra: { ...page, services: [{ ...services[0], price: 1 }] },
  duplicate: { ...page, services: services.concat(services[0]) }, source: { ...page, source: 'none' },
  invalid: { ...page, state: 'rest' }, outOfOrder: { ...page, slots: [slot('12:00', '13:00'), morning] },
  serviceOrder: { ...page, slots: [slot('12:00', '16:00', [7, 4])] }, empty: { ...page, slots: [] },
})) {
  test('reject malformed scheduling editor ' + name, async () => {
    await assert.rejects(setup(bad).readStaffScheduleEdit(staff, day))
  })
}

for (const [name, bad] of Object.entries({
  disclosure: { ...preview, affected: [{ ...impact, number: 'private' }] }, stale: { ...preview, version: '9'.repeat(64) },
  different: { ...preview, day: '1' }, intent: { ...preview, mode: 'work' }, token: { ...preview, confirmation: '' },
  times: { ...preview, affected: [{ ...impact, from: impact.to }] }, malformed: { ...preview, affected: Array(1) },
  impossible: { ...preview, affected: [{ ...impact, to: '2028-02-30T03:00:00.000Z' }] },
  kind: { ...preview, affected: [{ ...impact, kind: 'cancelled' }] }, mismatch: { ...preview, contact_required: false },
})) {
  test('reject unexpected impact ' + name, async () => {
    const api = setup(page, bad)
    await assert.rejects(api.previewStaffScheduleEdit(staff, await api.readStaffScheduleEdit(staff, day), rest))
  })
}

for (const [name, bad] of Object.entries({
  version: { ...saved(preview), version }, missing: preview,
  snapshot: { ...saved(preview), previous_version: '2'.repeat(64) },
  token: { ...saved(preview), confirmation: '0'.repeat(64) },
  altered: { ...saved(preview), affected: [{ ...impact, kind: 'accepted' }] },
  identity: { ...saved(preview), worker_id: 1 }, network: new Error('offline'),
})) {
  test('reread after an unverified receipt ' + name, async () => {
    const api = setup(page, preview, bad)
    const editor = await api.readStaffScheduleEdit(staff, day)
    const quote = await api.previewStaffScheduleEdit(staff, editor, rest)
    await assert.rejects(api.confirmStaffScheduleEdit(staff, quote), /未确认/)
    await assert.rejects(api.confirmStaffScheduleEdit(staff, quote))
    assert.equal(api.calls.length, 3)
  })
}
