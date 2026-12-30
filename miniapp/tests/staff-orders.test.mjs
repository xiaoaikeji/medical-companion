import assert from 'node:assert/strict'
import test from 'node:test'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const methods = [
  'readStaffInvitations', 'readStaffAppointments', 'readStaffInvitation', 'readStaffAppointment',
  'answerStaffInvitation', 'checkInStaffAppointment', 'recordStaffContact', 'reportStaffAbsence',
  'startStaffAppointment', 'submitStaffCompletion', 'requestAppointmentStartCode',
]
const identity = (role = 'user', digit = 'a', status = 1) => ({
  role, role_version: digit.repeat(64), status, can_enter: status === 1 || status === 4,
})
const user = identity()
const working = identity('staff', 'b')
const again = identity('user', 'c')
const page = { items: [], next_before_id: null }
const round = { number: '261229333334', attempt_no: '261229666669', version: 2 }
const receipt = (status, state, overrides = {}) => ({ ...round, version: 3, status, state, ...overrides })
const appointment = { ...round, start_at: '2026-12-29T12:05:01.001Z', service: '门诊陪同', area: '闵行区', hospital: null }
const invitation = { ...appointment, deadline: '2026-12-28T12:00:01.000Z', patient: '徐＊＊', commission: null }
const arrival = { note: '已到一楼', location: { lat: 30, lng: 120 }, photo: 'wxfile://tmp/arrival.jpg', reason: null, place: null }

function runtime(replies, saved = credential('a')) {
  const rt = accountRuntime('staff-orders', methods, replies, saved)
  rt.profile.value = { user_no: 'a' }
  rt.uni.uploadFile = async options => {
    const response = await rt.uni.request(options)
    return { ...response, data: JSON.stringify(response.data) }
  }
  return rt
}

test('only an explicit role switch authorizes this login, with an immutable page snapshot and no storage', async () => {
  const rt = runtime([ok({ ...user, other: 'private' }), ok(working), ok(page), ok(again), ok(page)])
  const buyer = await rt.readSessionRole()
  assert.deepEqual(plain(buyer), user)
  assert.ok(Object.isFrozen(buyer))
  await assert.rejects(rt.readStaffInvitations(buyer))
  await assert.rejects(rt.switchSessionRole(user, 'staff'))
  const staff = await rt.switchSessionRole(buyer, 'staff')
  assert.deepEqual(plain(rt.calls[1].data), { role_version: user.role_version })
  assert.equal(rt.calls[1].header['X-Role-Version'], undefined)
  assert.equal(rt.calls[1].method, 'POST')
  assert.ok(rt.calls[1].url.endsWith('/session/role/staff'))
  await assert.rejects(rt.readStaffAppointments({ ...working }))
  assert.deepEqual(plain(await rt.readStaffInvitations(staff, 60)), page)
  assert.equal(rt.calls[2].header['X-Role-Version'], working.role_version)
  assert.deepEqual(plain(rt.calls[2].data), { before_id: 60 })
  const next = await rt.switchSessionRole(staff, 'user')
  await assert.rejects(rt.readStaffAppointments(staff))
  await assert.rejects(rt.asBuyer(buyer, rt.requestForUser, 'patients'))
  await assert.rejects(rt.requestForUser('patients'))
  await rt.asBuyer(next, rt.requestForUser, 'patients')
  assert.equal(rt.calls[4].header['X-Role-Version'], again.role_version)
  assert.equal(rt.calls.length, 5)
  assert.equal(rt.writes.length, 0)
})

test('rejects a mismatched status, missing fields, unchanged switch, non-eligible role and other devices', async () => {
  for (const row of [null, { ...user, status: 3 }, { ...working, status: null, can_enter: false },
    { ...working, role_version: 'bad' }, { ...user, role: 'admin' }, { ...user, status: -0, can_enter: false }]) {
    await assert.rejects(runtime([ok(row)]).readSessionRole())
  }
  for (const status of [null, 0, 2, 3]) {
    const rt = runtime([ok(identity('user', 'a', status))])
    await assert.rejects(rt.switchSessionRole(await rt.readSessionRole(), 'staff'))
    assert.equal(rt.calls.length, 1)
  }
  const rt = runtime([ok(user), ok(identity('staff', 'a'))])
  const snapshot = await rt.readSessionRole()
  await assert.rejects(runtime([]).switchSessionRole(snapshot, 'staff'))
  await assert.rejects(rt.switchSessionRole(snapshot, 'staff'))
  await assert.rejects(rt.switchSessionRole(snapshot, 'staff'))
  assert.equal(rt.calls.length, 2)
  await assert.rejects(runtime([], null).readSessionRole())
})

test('rapid page re-entry shares only a live read for the same app and account, not a cached role', async () => {
  const wait = delayed(ok(working))
  const rt = runtime([wait.handler, ok(working)])
  const first = rt.readSessionRole()
  await wait.started
  const second = rt.readSessionRole()
  rt.app.value = 'another'
  await assert.rejects(rt.readSessionRole())
  rt.app.value = 'testA'
  rt.profile.value = { user_no: 'b' }
  await assert.rejects(rt.readSessionRole())
  rt.profile.value = { user_no: 'a' }
  wait.release()
  const snapshot = await first
  assert.equal(await second, snapshot)
  assert.equal(rt.calls.length, 1)
  assert.notEqual(await rt.readSessionRole(), snapshot)
  assert.equal(rt.calls.length, 2)
})

test('drops a late response when switching out or changing apps and blocks requests while a switch is pending', async () => {
  const late = delayed(ok(page))
  const switching = delayed(ok(again))
  const rt = runtime([ok(working), late.handler, switching.handler])
  const old = await rt.readSessionRole()
  const read = rt.readStaffAppointments(old)
  await late.started
  const first = rt.switchSessionRole(old, 'user')
  await switching.started
  await assert.rejects(rt.readSessionRole())
  await assert.rejects(rt.switchSessionRole(old, 'user'))
  await assert.rejects(rt.readStaffAppointments(old))
  switching.release()
  await first
  late.release()
  await assert.rejects(read)
  assert.equal(rt.calls.length, 3)
  const rt2 = runtime([ok(working)])
  const role = await rt2.readSessionRole()
  rt2.app.value = 'another'
  await assert.rejects(rt2.readStaffAppointments(role))
  assert.equal(rt2.calls.length, 1)
})

test('switch, staff requests and legacy buyer calls never reuse a new role after expiry or invalidation', async () => {
  const rt = runtime([ok(working), expired, ok(credential('a')), ok(page)])
  const staff = await rt.readSessionRole()
  await assert.rejects(rt.readStaffAppointments(staff))
  await assert.rejects(rt.readStaffAppointments(staff))
  assert.equal(rt.calls.length, 3)
  const waiting = delayed(ok(page))
  const buyer = runtime([waiting.handler, ok(user)])
  const read = buyer.requestForUser('appointments')
  await waiting.started
  await buyer.readSessionRole()
  waiting.release()
  await assert.rejects(read)
  const rt2 = runtime([ok(working), { statusCode: 409, data: { code: 'role_changed' } }])
  const previous = await rt2.readSessionRole()
  await assert.rejects(rt2.readStaffInvitations(previous))
  await assert.rejects(rt2.readStaffAppointments(previous))
  assert.equal(rt2.calls.length, 2)
})

test('invitations hide contact data, verify both numbers and send a single decision', async () => {
  const waiting = delayed(ok({ ...round, version: 4, result: 'accepted' }))
  const rt = runtime([ok(working), ok({ ...invitation, phone: 'private' }), waiting.handler, ok({ ...round, version: 3, result: 'declined' })])
  const staff = await rt.readSessionRole()
  const offer = await rt.readStaffInvitation(staff, round)
  assert.deepEqual(plain(offer), invitation)
  await assert.rejects(rt.answerStaffInvitation(staff, offer, 'accept', 'time'))
  await assert.rejects(rt.answerStaffInvitation(staff, offer, 'decline', 'other text'))
  const accepting = rt.answerStaffInvitation(staff, offer, 'accept')
  await waiting.started
  await assert.rejects(rt.answerStaffInvitation(staff, offer, 'decline', 'travel'))
  waiting.release()
  assert.equal((await accepting).result, 'accepted')
  assert.deepEqual(plain(rt.calls[2].data), { version: 2, decision: 'accept' })
  assert.ok(rt.calls[2].url.endsWith('/staff/invitations/' + round.number + '/' + round.attempt_no + '/response'))
  assert.equal((await rt.answerStaffInvitation(staff, round, 'decline', 'time')).result, 'declined')
  assert.deepEqual(plain(rt.calls[3].data), { version: 2, decision: 'decline', reason: 'time' })
  const wrong = runtime([ok(working), ok({ ...invitation, attempt_no: '261229222222' })])
  await assert.rejects(wrong.readStaffInvitation(await wrong.readSessionRole(), round))
})

test('arrival and feedback uploads carry the same login, version and isolated payload, without an extra method field', async () => {
  const rt = runtime([ok(working), ok(receipt('scheduled', 'confirmed', { version: 4 })),
    ok(receipt('scheduled', 'pending')), ok(receipt('pending_completion', 'submitted'))])
  const staff = await rt.readSessionRole()
  for (const bad of [{ photo: 'https://files.invalid/a' }, { note: '' }, { location: null }, { location: { lat: 93, lng: 23 } },
    { missing: ['photo'] }, { reason: '替代' }]) {
    await assert.rejects(rt.checkInStaffAppointment(staff, round, { ...arrival, ...bad }))
  }
  await rt.checkInStaffAppointment(staff, round, arrival)
  const call = rt.calls[1]
  assert.equal(call.name, 'photo')
  assert.equal(call.filePath, arrival.photo)
  assert.deepEqual(Object.keys(call.formData), ['payload'])
  assert.equal(call.header['X-Role-Version'], working.role_version)
  assert.deepEqual(JSON.parse(call.formData.payload), { version: 2, note: arrival.note,
    location: arrival.location, missing: [], reason: null, place: null })
  await rt.checkInStaffAppointment(staff, round, { ...arrival, location: null, photo: null, place: '急诊门口', reason: '无法定位或拍照' })
  assert.deepEqual(plain(rt.calls[2].data.missing), ['location', 'photo'])
  await rt.submitStaffCompletion(staff, round, null, 'wxfile://tmp/feedback.jpg')
  assert.equal(rt.calls[3].name, 'photos[]')
  assert.deepEqual(JSON.parse(rt.calls[3].formData.payload), { version: 2, feedback: null })
  assert.equal(rt.writes.length, 0)
})

test('staff cannot retrieve codes, a buyer must explicitly confirm and a failed start is never retried', async () => {
  const rt = runtime([ok(working), { statusCode: 422, data: { code: 'invalid_start_code' } },
    ok(receipt('in_service', 'started', { code: '000011' })), ok(again), ok({ number: round.number, version: 2, code: '000011' })])
  const staff = await rt.readSessionRole()
  const target = { owner: 'a', number: round.number, version: 2 }
  await assert.rejects(rt.requestAppointmentStartCode(target, true))
  await assert.rejects(rt.startStaffAppointment(staff, round, 11))
  await assert.rejects(rt.startStaffAppointment(staff, round, '100000'), { statusCode: 422 })
  assert.equal(rt.calls.length, 2)
  assert.deepEqual(plain(await rt.startStaffAppointment(staff, round, '000011')), receipt('in_service', 'started'))
  const buyer = await rt.switchSessionRole(staff, 'user')
  await assert.rejects(rt.asBuyer(buyer, rt.requestAppointmentStartCode, target, false))
  const result = await rt.asBuyer(buyer, rt.requestAppointmentStartCode, target, true)
  assert.equal(result.code, '000011')
  assert.equal(rt.calls[4].header['X-Role-Version'], again.role_version)
  assert.equal(rt.writes.length, 0)
})

test('contact, absence and final feedback reject mismatched receipts and never retry an unknown outcome', async () => {
  const rt = runtime([ok(identity('staff', 'a', 4)), ok(receipt('scheduled', 'confirmed')),
    ok(receipt('scheduled', 'pending')), ok(receipt('pending_completion', 'submitted', { attempt_no: '261229001122' })), Error('offline')])
  const role = await rt.readSessionRole()
  await assert.rejects(rt.recordStaffContact(role, round, 'unknown'))
  await rt.recordStaffContact(role, round, 'unreachable')
  await assert.rejects(rt.reportStaffAbsence(role, round))
  await assert.rejects(rt.submitStaffCompletion(role, round, '已确认离院'))
  await assert.rejects(rt.submitStaffCompletion(role, round, '已确认离院'))
  assert.equal(rt.calls.length, 5)
  assert.equal(rt.writes.length, 0)
})

test('applicant actions and purchase checks stay in the user role across a staff round trip', async () => {
  const paths = ['staff/application', 'staff/application/skill', 'staff/application/resubmit',
    'membership_purchases/12/payment/query', 'pass_purchases/14/payment/query',
    'membership/benefits?area_id=23&before_id=45', 'coupons/1', 'pass_cards/1']
  const rt = runtime([ok(user), ok(working), ok(again), ...paths.map(() => ok({}))])
  const first = await rt.readSessionRole()
  const staff = await rt.switchSessionRole(first, 'staff')
  for (const path of paths) {
    await assert.rejects(rt.requestForStaff(staff, path))
    await assert.rejects(rt.requestForUser(path))
  }
  const next = await rt.switchSessionRole(staff, 'user')
  for (const path of paths) {
    await assert.rejects(rt.asBuyer(first, rt.requestForUser, path))
    await rt.asBuyer(next, rt.requestForUser, path)
    assert.equal(rt.calls.at(-1).header['X-Role-Version'], again.role_version)
  }
  assert.equal(rt.calls.length, paths.length + 3)
})
