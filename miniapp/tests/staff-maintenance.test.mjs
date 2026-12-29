import assert from 'node:assert/strict'
import test from 'node:test'
import { accountRuntime, delayed, expired, credential, plain, ok } from './account-runtime.mjs'

const staff = { role: 'staff', status: 4, can_enter: true, role_version: '1'.repeat(64) }
const user = { ...staff, role: 'user', role_version: '2'.repeat(64) }
const revision = '3'.repeat(64)
const changed = '4'.repeat(64)
const profile = { nickname: '小林', title: '陪诊员', years: 2, tags: ['耐心'], intro: null, area: { id: 1, name: '某市' }, areas: [] }
const requirements = { review_required: true, proof_required: true, expiry_required: true }
const cert = { id: 1, name: '培训', kind: 2, enabled: true, status: 1, effective: true,
  expires_at: '2027-01-01T00:00:00.000Z', renewal: null, can_submit: true, requirements }
const current = { revision, profile, skills: [cert] }
const pending = { ...cert, renewal: 'pending', can_submit: false }
delete pending.requirements
const renewed = { revision: changed, profile, skills: [pending] }
const item = { id: 5, name: '门诊陪伴', accepting: true, blocked: false, state: 'selling', can_change: true, revision }
const change = { id: 5, revision, accepting: false }
const closed = { ...item, accepting: false, revision: changed }
const input = { revision, skill_id: 1, expires_at: '2027-12-31T16:00:00.000Z', photo: 'wxfile://tmp/proof.jpg' }

function runtime(...replies) {
  const rt = accountRuntime('staff-maintenance',
    ['readStaffMaintenance', 'submitStaffSkill', 'readStaffProjects', 'setStaffProjectPreference'], [ok(staff), ...replies])
  rt.profile.value = { user_no: 'a' }
  rt.uni.uploadFile = async options => {
    const response = await rt.uni.request(options)
    return { ...response, data: JSON.stringify(response.data) }
  }
  return rt
}

test('reads only the display profile and the registered skill summary with a current staff role', async () => {
  const rt = runtime(ok({ ...current, audit: 'private', profile: { ...profile, name: 'drop', phone: 'drop', note: 'drop' },
    skills: [{ ...cert, attachment_ids: [1], reason: 'hidden', history: ['drop'], requirements: { ...requirements, note: 'drop' } }] }))
  const role = await rt.readSessionRole()
  await assert.rejects(rt.readStaffMaintenance({ ...role }))
  assert.deepEqual(plain(await rt.readStaffMaintenance(role)), current)
  assert.ok(rt.calls[1].url.endsWith('/staff/maintenance'))
  assert.equal(rt.calls[1].header['X-Role-Version'], role.role_version)
  assert.equal(rt.calls.length, 2)
  assert.equal(rt.writes.length, 0)
})

test('renewal uploads one protected photo with no local path in JSON and no implicit decision', async () => {
  const rt = runtime(ok(renewed))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.submitStaffSkill(role, input)), renewed)
  const sent = rt.calls[1]
  assert.ok(sent.url.endsWith('/staff/maintenance/skills'))
  assert.equal(sent.header['X-Role-Version'], role.role_version)
  assert.equal(sent.method, undefined)
  assert.equal(sent.name, 'photo')
  assert.equal(sent.filePath, input.photo)
  assert.deepEqual(JSON.parse(sent.formData.payload), { revision, skill_id: 1, expires_at: input.expires_at })
  assert.equal(rt.writes.length, 0)
})

test('an approved automatic response must match the selected skill and a new revision', async () => {
  const body = { revision, skill_id: 1, effective: true }
  const accepted = { ...renewed, skills: [{ ...pending, renewal: null, expires_at: null }] }
  const rt = runtime(ok(accepted), ok(renewed), ok(current), ok({ ...renewed, skills: [{ ...pending, id: 2 }] }))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.submitStaffSkill(role, body)), accepted)
  assert.equal(rt.calls[1].method, 'POST')
  assert.deepEqual(plain(rt.calls[1].data), body)
  await assert.rejects(rt.submitStaffSkill(role, body))
  await assert.rejects(rt.submitStaffSkill(role, input))
  await assert.rejects(rt.submitStaffSkill(role, input))
})

test('rejected renewal keeps the original expiry, suppresses unsafe reasons and rejects inconsistent profiles', async () => {
  const rejected = { ...cert, renewal: 'rejected', reason: '请补充材料' }
  const result = { ...current, skills: [rejected] }
  const invalid = [{ ...cert, enabled: false }, { ...cert, status: 0 }, { ...cert, renewal: 'pending' },
    { ...cert, expires_at: 'not-a-time' }, { ...cert, requirements: {} }, { ...rejected, reason: 'https://private.invalid' }]
  const rt = runtime(ok(result), ...invalid.map(value => ok({ ...current, skills: [value] })),
    ok({ ...current, skills: [cert, cert] }), ok({ ...current, profile: { ...profile, areas: [profile.area] } }))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.readStaffMaintenance(role)), result)
  for (let i = 0; i < invalid.length + 2; i++) await assert.rejects(rt.readStaffMaintenance(role))
})

test('a disabled credential retains its prior renewal state for display only', async () => {
  const disabled = { ...pending, status: 3, effective: false, renewal: 'approved' }
  const result = { ...current, skills: [disabled] }
  const bad = { ...current, skills: [{ ...disabled, can_submit: true, requirements }] }
  const rt = runtime(ok(result), ok(bad))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.readStaffMaintenance(role)), result)
  await assert.rejects(rt.readStaffMaintenance(role))
})

test('projects use strict order and a single explicit opt-out without any platform fields', async () => {
  const page = { items: [item], next_before_id: null }
  const rt = runtime(ok(page), ok({ ...closed, approved: true }), ok({ ...page, items: [item, item] }),
    ok({ ...page, next_before_id: 5 }), ok({ ...closed, blocked: true }), ok({ ...closed, id: 3 }), ok(item))
  const role = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.readStaffProjects(role, 7)), page)
  assert.deepEqual(plain(rt.calls[1].data), { before_id: 7 })
  assert.deepEqual(plain(await rt.setStaffProjectPreference(role, change)), closed)
  assert.ok(rt.calls[2].url.endsWith('/staff/projects/5/preference'))
  assert.equal(rt.calls[2].method, 'POST')
  assert.deepEqual(plain(rt.calls[2].data), { revision, accepting: false })
  for (let i = 0; i < 2; i++) await assert.rejects(rt.readStaffProjects(role))
  for (let i = 0; i < 3; i++) await assert.rejects(rt.setStaffProjectPreference(role, change))
  assert.equal(rt.writes.length, 0)
})

test('rejects extra fields, identity substitution, invalid dates, remote images and invalid toggles before sending', async () => {
  const rt = runtime()
  const role = await rt.readSessionRole()
  for (const patch of [{ skill_id: 0 }, { revision: 'stale' }, { name: 'drop' }, { area_id: 2 }, { status: 1 }, { reviewer_id: 2 },
    { attachment_ids: [1] }, { effective: 'true' }, { expires_at: '2028-02-30T00:00:00.000Z' },
    { expires_at: '2027-10-10T10:10:05.000Z' }, { photo: 'https://example.invalid/proof.jpg' },
    { photo: '/tmp/../secret' }, { photo: '//shared' }, { photo: '/tmp/\0proof' }, { photo: [] }]) {
    await assert.rejects(rt.submitStaffSkill(role, { ...input, ...patch }))
  }
  for (const patch of [{ id: -1 }, { blocked: false }, { accepting: 1 }, { approved: true }, { revision: 'stale' }]) {
    await assert.rejects(rt.setStaffProjectPreference(role, { ...change, ...patch }))
  }
  await assert.rejects(rt.readStaffProjects(role, 0))
  await assert.rejects(rt.readStaffMaintenance(role, 1))
  assert.equal(rt.calls.length, 1)
})

test('late uploads, role switches, duplicate touches and expired credentials are not replayed', async () => {
  for (const swap of ['user', 'app', 'account']) {
    const delay = delayed(ok(renewed))
    const rt = runtime(delay.handler, ok(user))
    const role = await rt.readSessionRole()
    const posted = rt.submitStaffSkill(role, input)
    await delay.started
    await assert.rejects(rt.submitStaffSkill(role, input))
    if (swap === 'user') await rt.switchSessionRole(role, 'user')
    if (swap === 'account') rt.profile.value = { user_no: 'b' }
    if (swap === 'app') rt.app.value = 'testB'
    delay.release()
    await assert.rejects(posted)
    assert.equal(rt.calls.filter(row => row.filePath).length, 1)
    assert.equal(rt.writes.length, 0)
  }
  const rt = runtime(expired, ok(credential('a')), ok(closed))
  await assert.rejects(rt.setStaffProjectPreference(await rt.readSessionRole(), change))
  assert.equal(rt.calls.filter(row => row.url.endsWith('/preference')).length, 1)
})
