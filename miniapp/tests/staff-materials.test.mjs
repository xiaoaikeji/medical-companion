import assert from 'node:assert/strict'
import test from 'node:test'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const user = { role: 'user', status: 1, can_enter: true, role_version: 'a'.repeat(64) }
const staff = { ...user, role: 'staff', role_version: 'b'.repeat(64) }
const round = { number: '000001234567', attempt_no: '000003456789', version: 5 }
const state = { ...round, confirmed: true, authorized: [2], pending: [1] }
const document = { ...round, type: 2, value: 'TEST-DOCUMENT-B' }

function runtime(...replies) {
  const rt = accountRuntime('staff-materials', ['readStaffMaterials', 'readStaffMaterial'], replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('an explicit staff role reads only the approved checklist, then posts a single type without persisting the value', async () => {
  const rt = runtime(ok(user), ok(staff), ok({ ...state, contact: 'drop', value: 'drop' }), ok({ ...document, ticket: 'drop' }))
  const previous = await rt.readSessionRole()
  await assert.rejects(rt.readStaffMaterials(previous, round))
  const role = await rt.switchSessionRole(previous, 'staff')
  await assert.rejects(rt.readStaffMaterial({ ...role }, round, 2))
  const checklist = await rt.readStaffMaterials(role, round)
  assert.deepEqual(plain(checklist), state)
  assert.ok(Object.isFrozen(checklist.authorized))
  const item = await rt.readStaffMaterial(role, checklist, 2)
  assert.deepEqual(plain(item), document)
  const [list, read] = rt.calls.slice(2)
  const path = '/staff/appointments/' + round.number + '/' + round.attempt_no + '/materials'
  assert.ok(list.url.endsWith(path))
  assert.equal(list.method, 'GET')
  assert.equal(list.header['X-Role-Version'], staff.role_version)
  assert.deepEqual(plain(list.data), { version: 5 })
  assert.ok(read.url.endsWith(path + '/read'))
  assert.equal(read.method, 'POST')
  assert.equal(read.header['X-Role-Version'], staff.role_version)
  assert.deepEqual(plain(read.data), { version: 5, type: 2 })
  assert.equal(rt.calls.length, 4)
  assert.equal(rt.writes.length, 0)
})

test('a pending checklist is distinct from no items and an active assignment survives rest', async () => {
  const waiting = { ...round, confirmed: false, authorized: [], pending: [] }
  const none = { ...waiting, confirmed: true }
  const rt = runtime(ok({ ...staff, status: 4 }), ok(waiting), ok(none))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.readStaffMaterials(role, round)), waiting)
  assert.deepEqual(plain(await rt.readStaffMaterials(role, round)), none)
})

test('rejects malformed rounds, duplicate and overlapping grants or invalid document types', async () => {
  const malformed = [null, {}, { ...state, confirmed: false }, { ...state, confirmed: 1 }, { ...state, version: 6 },
    { ...state, authorized: [1, 2] }, { ...state, pending: [1, 1] }, { ...state, authorized: [3] }, { ...state, pending: ['1'] }]
  const rt = runtime(ok(staff), ...malformed.map(ok))
  const role = await rt.readSessionRole()
  for (const target of [null, {}, { ...round, version: -0 }, { ...round, version: '5' }, { ...round, number: '../' },
    { ...round, attempt_no: 1 }, { ...round, version: 2 ** 53 }]) {
    await assert.rejects(rt.readStaffMaterials(role, target))
    await assert.rejects(rt.readStaffMaterial(role, target, 2))
  }
  for (const type of [null, undefined, [], 0, 3, '2', true]) await assert.rejects(rt.readStaffMaterial(role, round, type))
  await assert.rejects(rt.readStaffMaterial(role, round, 2, true))
  await assert.rejects(rt.readStaffMaterials(role, round, 2))
  assert.equal(rt.calls.length, 1)
  for (const _ of malformed) await assert.rejects(rt.readStaffMaterials(role, round))
  assert.equal(rt.writes.length, 0)
})

test('mismatched number, version, round, type and invalid values are never projected or echoed on errors', async () => {
  const malformed = [null, {}, ...[{ version: 7 }, { type: 1 }, { number: '000001234568' }, { attempt_no: '000003456788' },
    { value: null }, { value: ' ' }, { value: 'x'.repeat(33) }, { value: 'invalid\nline' }].map(bad => ({ ...document, ...bad }))]
  const rt = runtime(ok(staff), ...malformed.map(ok), { statusCode: 404, data: { message: document.value } })
  const role = await rt.readSessionRole()
  for (const _ of malformed) await assert.rejects(rt.readStaffMaterial(role, round, 2), /刷新/)
  await assert.rejects(rt.readStaffMaterial(role, round, 2), error =>
    error.statusCode === 404 && !String(error).includes(document.value) && !JSON.stringify(error).includes(document.value))
  assert.equal(rt.writes.length, 0)
})

test('a newer checklist revocation discards an in-flight document and double taps send only one audit request', async () => {
  const delay = delayed(ok(document))
  const revoked = { ...state, version: 6, authorized: [], pending: [1, 2] }
  const rt = runtime(ok(staff), delay.handler, ok(revoked))
  const role = await rt.readSessionRole()
  const first = rt.readStaffMaterial(role, round, 2)
  await delay.started
  await assert.rejects(rt.readStaffMaterial(role, round, 2))
  assert.deepEqual(plain(await rt.readStaffMaterials(role, { ...round, version: 6 })), revoked)
  delay.release()
  await assert.rejects(first)
  assert.equal(rt.calls.length, 3)
  assert.equal(rt.writes.length, 0)
})

test('switching role, app or account discards late reads without retaining document data', async () => {
  for (const change of ['role', 'app', 'account']) {
    const delay = delayed(ok(document))
    const rt = runtime(ok(staff), delay.handler, ok(user))
    const role = await rt.readSessionRole()
    const first = rt.readStaffMaterial(role, round, 2)
    await delay.started
    if (change === 'role') await rt.switchSessionRole(role, 'user')
    if (change === 'app') rt.app.value = 'testB'
    if (change === 'account') rt.profile.value = { user_no: 'b' }
    delay.release()
    await assert.rejects(first)
    await assert.rejects(rt.readStaffMaterials(role, round))
    assert.equal(rt.calls.length, change === 'role' ? 3 : 2)
    assert.equal(rt.writes.length, 0)
  }
})

test('expiry, revoked status and connection failures do not replay the POST', async () => {
  for (const fault of [expired, { statusCode: 409, data: { code: 'role_changed' } }, new Error('offline')]) {
    const rt = runtime(ok(staff), fault, ok(credential('a')), ok(document))
    const role = await rt.readSessionRole()
    await assert.rejects(rt.readStaffMaterial(role, round, 2))
    if (fault.statusCode) await assert.rejects(rt.readStaffMaterial(role, round, 2))
    assert.equal(rt.calls.filter(item => item.url.endsWith('/materials/read')).length, 1)
    assert.ok(!JSON.stringify(rt.writes).includes(document.value))
  }
})
