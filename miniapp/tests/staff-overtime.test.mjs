import { test } from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'

const methods = ['readStaffOvertime', 'previewStaffOvertime', 'proposeStaffOvertime', 'respondStaffOvertime',
  'updateStaffSegment', 'interruptStaffService']
const staff = { role: 'staff', role_version: 'c'.repeat(64), status: 1, can_enter: true }
const target = { number: '261229123443', attempt_no: '261229344398', version: 3 }
const start = '2026-12-29T01:00:00.000Z'
const end = '2026-12-29T01:30:00.000Z'
const plan = { minutes: 30, units: 1, unit_minutes: 30, unit_cents: 4500, payable: 4500, start_at: start, end_at: end }
const quote = { ...target, plan, confirmation: 'd'.repeat(64) }
const empty = { ...target, expected_end: start, plan: null, confirmation: null, from: null, approved: false, segments: [] }
const worker = { ...quote, version: 4, from: 'worker', approved: false, expected_end: start, segments: [] }
const segment = { segment_number: '261229654329', segment_version: 1, status: 'scheduled', minutes: 30,
  start_at: start, end_at: end, started_at: null, ended_at: null, partial: false }
const scheduled = { ...empty, expected_end: end, segments: [segment] }
const running = { ...scheduled, version: 4, segments: [{ ...segment, segment_version: 2, status: 'in_service', started_at: start }] }
const finished = { ...running, version: 5, segments: [{ ...running.segments[0], segment_version: 3,
  status: 'pending_completion', ended_at: end }] }

async function open(...replies) {
  const rt = accountRuntime('staff-overtime', methods, [ok(staff), ...replies])
  rt.profile.value = { user_no: 'a' }
  const role = await rt.readSessionRole()
  rt.calls.shift()
  return { ...rt, role }
}

test('staff propose only the priced and rounded quote once, without charging the buyer', async () => {
  const rt = await open(ok(quote), ok(worker), ok({ ...empty, version: 5 }))
  const preview = await rt.previewStaffOvertime(rt.role, target, 17)
  assert.ok(Object.isFrozen(preview.plan))
  await assert.rejects(rt.proposeStaffOvertime(rt.role, { ...preview }))
  await assert.rejects(rt.respondStaffOvertime(rt.role, preview, 'decline'))
  const offer = await rt.proposeStaffOvertime(rt.role, preview)
  assert.deepEqual(plain(rt.calls[1].data), { version: 3, minutes: 30, payable: 4500, confirmation: quote.confirmation })
  await assert.rejects(rt.proposeStaffOvertime(rt.role, preview))
  await assert.rejects(rt.respondStaffOvertime(rt.role, offer, 'agree'))
  assert.equal((await rt.respondStaffOvertime(rt.role, offer, 'decline')).from, null)
  assert.equal(rt.calls.length, 3)
  assert.ok(rt.calls.every(call => call.header['X-Role-Version'] === staff.role_version && call.url.includes('/overtime/')))
})

test('buyer agreement alone cannot start a segment or be acknowledged again', async () => {
  const buyer = { ...worker, from: 'buyer', version: 3 }
  const rt = await open(ok(buyer), ok({ ...buyer, approved: true, version: 4 }))
  const current = await rt.readStaffOvertime(rt.role, target)
  const approved = await rt.respondStaffOvertime(rt.role, current, 'agree')
  await assert.rejects(rt.respondStaffOvertime(rt.role, approved, 'agree'))
  await assert.rejects(rt.updateStaffSegment(rt.role, approved, segment.segment_number, 'enter'))
  assert.equal(rt.calls.length, 2)
})

test('effective intervals require both versions and an explicit enter then finish', async () => {
  const rt = await open(ok(scheduled), ok(running), ok(finished))
  const view = await rt.readStaffOvertime(rt.role, target)
  const run = (value, action) => rt.updateStaffSegment(rt.role, value, segment.segment_number, action)
  assert.ok(Object.isFrozen(view.segments[0]) && Object.isFrozen(view.segments))
  await assert.rejects(run(view, 'finish'))
  await assert.rejects(run({ ...view }, 'enter'))
  await assert.rejects(rt.updateStaffSegment(rt.role, view, target.number, 'enter'))
  const active = await run(view, 'enter')
  await assert.rejects(run(view, 'enter'))
  assert.deepEqual(plain(await run(active, 'finish')), finished)
  assert.deepEqual(rt.calls.slice(1).map(c => plain(c.data)), [{ version: 3, segment_version: 1 }, { version: 4, segment_version: 2 }])
})

test('reject a substituted round, wrong price, gaps, malformed receipt or unchanged segment version', async () => {
  const invalid = [{ ...empty, version: 2 }, { ...empty, attempt_no: '261229000000' },
    { ...scheduled, expected_end: start }, { ...scheduled, segments: [segment, segment] },
    { ...scheduled, segments: [{ ...segment, status: 'unpaid' }] }, { ...empty, approved: true }]
  for (const raw of invalid) {
    const rt = await open(ok(raw))
    await assert.rejects(rt.readStaffOvertime(rt.role, target))
  }
  const rt = await open(ok({ ...quote, plan: { ...plan, payable: 10 } }), ok(scheduled),
    ok({ ...running, segments: [{ ...running.segments[0], segment_version: 1 }] }))
  await assert.rejects(rt.previewStaffOvertime(rt.role, target, 10))
  const view = await rt.readStaffOvertime(rt.role, target)
  await assert.rejects(rt.updateStaffSegment(rt.role, view, segment.segment_number, 'enter'), /未确认/)
})

test('interrupt and finish cannot both run, a late response after switching is discarded', async () => {
  const slow = delayed(ok({ ...target, version: 6, status: 'pending_completion', state: 'interrupted' }))
  const rt = await open(ok(running), slow.handler, ok({ ...staff, role: 'user', role_version: 'e'.repeat(64) }))
  const view = await rt.readStaffOvertime(rt.role, { ...target, version: 4 })
  await assert.rejects(rt.interruptStaffService(rt.role, view, '  '))
  const pending = rt.interruptStaffService(rt.role, view, '  现场无法继续  ')
  await slow.started
  await assert.rejects(rt.updateStaffSegment(rt.role, view, segment.segment_number, 'finish'))
  await assert.rejects(rt.interruptStaffService(rt.role, view, '其他原因'))
  await rt.switchSessionRole(rt.role, 'user')
  slow.release()
  await assert.rejects(pending)
  assert.deepEqual(plain(rt.calls[1].data), { version: 4, reason: '现场无法继续' })
  assert.equal(rt.calls.length, 3)
})

test('an uncertain proposal cannot be replayed and a new login cannot reuse the preview', async () => {
  const a = await open(ok(quote), new Error('offline'))
  const b = await open()
  const view = await a.previewStaffOvertime(a.role, target, 30)
  await assert.rejects(b.proposeStaffOvertime(b.role, view))
  await assert.rejects(a.proposeStaffOvertime(a.role, view))
  await assert.rejects(a.proposeStaffOvertime(a.role, view))
  assert.equal(a.calls.length, 2)
  assert.equal(b.calls.length, 0)
})
