import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const source = readFileSync(new URL('../request/staff-application.js', import.meta.url), 'utf8')
const names = ['readStaffApplication', 'submitStaffApplicationSkill', 'resubmitStaffApplication']
const plain = value => JSON.parse(JSON.stringify(value))
const entry = { status: null, entry: 'closed', can_apply: false, can_enter: false, can_resubmit: false }
const applied_at = '2026-12-20T10:00:00.000Z'
const expiry = '2027-08-22T10:00:00.000Z'
const filePath = 'wxfile://tmp/proof.jpg'
const rules = { proof_required: true, expiry_required: true, review_required: true }
const cert = { id: 7, name: '应急能力', kind: 2, status: null, enabled: true, can_submit: true,
  effective: false, expires_at: null, renewal: null, requirements: rules }
const simple = { ...cert, id: 8, name: '陪诊', kind: 1,
  requirements: { proof_required: false, expiry_required: false, review_required: false } }
const opened = { ...entry, entry: 'existing', applied_at, status: 0, revision: 'a'.repeat(64),
  area_id: 1, area_ids: [2], skills: [cert, simple] }
const declined = { ...opened, revision: 'b'.repeat(64), status: 2, can_resubmit: true, reason: '请修改服务范围' }
const proof = { skill_id: cert.id, expires_at: expiry, filePath }

function runtime(replies, demoMode = false) {
  const calls = []
  const state = { app: true, configurationStatus: { value: 'ready' }, profile: { value: { user_no: '20000011' } },
    signedIn: { value: true }, unverifiedRenewals: { value: 0 }, demoMode }
  const requestForUser = async (path, options, owner) => {
    calls.push({ path, options: plain(options), owner })
    const next = replies.shift()
    if (next instanceof Error) throw next
    return next
  }
  const functions = runInNewContext(source.replace(/^import .*$/gm, '').replace(/^export /gm, '') +
    '\n;({' + names.join(',') + '})', { ...state, requestForUser, isSessionAppCurrent: () => state.app })
  return { ...functions, calls, state }
}

test('a closed or unverified entrance, archived person or an offline record offers no self-service action', async () => {
  for (const value of [entry, { ...entry, entry: 'agreement_unavailable' }, { ...entry, entry: 'archived' },
    ...[0, 1, 2, 3, 4].map(status => ({ ...entry, entry: 'existing', applied_at: null, status, can_enter: [1, 4].includes(status) }))]) {
    const api = runtime([{ ...value, user_id: 5, phone: 'hidden', reason: 'secret', attachments: [] }])
    const page = await api.readStaffApplication()
    assert.deepEqual(plain(page), value)
    await assert.rejects(api.submitStaffApplicationSkill(page, proof))
    await assert.rejects(api.resubmitStaffApplication(page, { confirm: true }))
    assert.deepEqual(api.calls, [{ path: 'staff/application', options: { expectedStatus: 200 }, owner: '20000011' }])
  }
})

test('one native photo and a JSON payload are submitted for the same rejected application without applying again', async () => {
  const pending = { ...cert, status: 0, can_submit: false, expires_at: expiry }
  delete pending.requirements
  const receipt = { ...declined, revision: 'c'.repeat(64), skills: [pending, simple] }
  const api = runtime([{ ...declined, note: 'private', skills: [{ ...cert, attachment_ids: [1] }, simple] },
    { ...receipt, photo: 'private' }])
  const page = await api.readStaffApplication()
  assert.deepEqual(plain(page), declined)
  assert.ok(Object.isFrozen(page.skills[0].requirements))
  await assert.rejects(api.submitStaffApplicationSkill(plain(page), proof))
  for (const invalid of [{ expires_at: '2027-02-29T16:00:00.000Z' }, { expires_at: '2027-08-22T10:00:01.000Z' },
    { filePath: [] }, { filePath: '' }, { skill_id: 99 }, { reviewed: true }, { attachment_id: 1 }, { status: 1 }]) {
    await assert.rejects(api.submitStaffApplicationSkill(page, { ...proof, ...invalid }))
  }
  const current = await api.submitStaffApplicationSkill(page, proof)
  assert.deepEqual(plain(current), receipt)
  assert.deepEqual(api.calls[1], { path: 'staff/application/skill', owner: '20000011',
    options: { method: 'POST', expectedStatus: 200, upload: { filePath, name: 'photo' },
      data: { payload: JSON.stringify({ revision: declined.revision, skill_id: 7, expires_at: expiry }) } } })
  await assert.rejects(api.submitStaffApplicationSkill(page, proof))
  await assert.rejects(api.resubmitStaffApplication(current, { confirm: true }))
  assert.equal(api.calls.length, 2)
})

test('a clear exemption can submit a normal skill, with no automatic personnel approval or guessed evidence', async () => {
  const accepted = { ...simple, status: 1, effective: true, can_submit: false }
  delete accepted.requirements
  const receipt = { ...opened, revision: 'e'.repeat(64), skills: [cert, accepted] }
  const api = runtime([opened, receipt])
  const page = await api.readStaffApplication()
  await assert.rejects(api.resubmitStaffApplication(page, { confirm: true }))
  assert.deepEqual(plain(await api.submitStaffApplicationSkill(page, { skill_id: 8 })), receipt)
  assert.deepEqual(api.calls[1].options, { method: 'POST', expectedStatus: 200,
    data: { revision: opened.revision, skill_id: 8 } })
})

test('only the original rejected application can be explicitly resubmitted with the chosen corrections', async () => {
  const api = runtime([declined, opened])
  const page = await api.readStaffApplication()
  for (const invalid of [{ confirm: false }, { area_id: 2 }, { area_ids: [] }, { area_id: 1, area_ids: [1] },
    { area_id: 1, area_ids: [2, 2] }, { phone: '' }, { name: ' ' }, { user_id: 5 }, { reviewer_id: 5 }, { status: 1 }]) {
    await assert.rejects(api.resubmitStaffApplication(page, { confirm: true, ...invalid }))
  }
  const form = { confirm: true, name: ' 样例 ', phone: '13811112222', area_id: 1, area_ids: [2] }
  assert.deepEqual(plain(await api.resubmitStaffApplication(page, form)), opened)
  assert.deepEqual(api.calls[1], { path: 'staff/application/resubmit', owner: '20000011',
    options: { method: 'POST', expectedStatus: 200, data: { revision: declined.revision, ...form, name: '样例' } } })
})

test('untrusted progress, invalid roles and inconsistent evidence cannot become executable actions', async () => {
  for (const change of [{ can_apply: true }, { can_enter: true }, { can_resubmit: true }, { revision: 'fake' },
    { area_ids: [2, 2] }, { skills: [cert, cert] }, { skills: [{ ...cert, requirements: {} }] },
    { skills: [{ ...cert, enabled: false }] }, { skills: [{ ...cert, effective: true }] },
    { status: 2, can_resubmit: true, reason: 'https://example.org/private' }]) {
    await assert.rejects(runtime([{ ...opened, ...change }]).readStaffApplication())
  }
  for (const receipt of [declined, { ...opened, applied_at: expiry }, { ...opened, status: 4, can_enter: true }]) {
    const api = runtime([declined, receipt])
    await assert.rejects(api.resubmitStaffApplication(await api.readStaffApplication(), { confirm: true }), /重读/)
  }
})

test('renewal, actor loss and delayed replies never move old application materials between sessions', async () => {
  const preview = runtime([opened], true)
  await assert.rejects(preview.readStaffApplication())
  assert.equal(preview.calls.length, 0)
  for (const update of [s => { s.configurationStatus.value = 'disabled' }, s => { s.signedIn.value = false },
    s => { s.app = false }, s => { s.profile.value.user_no = '20000012' }, s => { s.unverifiedRenewals.value++ }]) {
    const api = runtime([opened])
    const page = await api.readStaffApplication()
    update(api.state)
    await assert.rejects(api.submitStaffApplicationSkill(page, proof))
    assert.equal(api.calls.length, 1)
  }
  const api = runtime([declined, opened])
  const page = await api.readStaffApplication()
  const writing = api.resubmitStaffApplication(page, { confirm: true })
  api.state.profile.value = null
  await assert.rejects(writing)
})

test('a second tap or an unknown response cannot replay a write without rereading the application', async () => {
  let release
  const api = runtime([declined, declined, new Promise(resolve => { release = resolve })])
  const first = await api.readStaffApplication()
  const second = await api.readStaffApplication()
  const writing = api.resubmitStaffApplication(first, { confirm: true })
  await assert.rejects(api.resubmitStaffApplication(second, { confirm: true }))
  release(opened)
  await writing
  assert.equal(api.calls.length, 3)
  for (const failure of [new Error('offline'), Object.assign(new Error('changed'), { statusCode: 409 })]) {
    const rt = runtime([declined, failure])
    const row = await rt.readStaffApplication()
    await assert.rejects(rt.resubmitStaffApplication(row, { confirm: true }))
    await assert.rejects(rt.resubmitStaffApplication(row, { confirm: true }))
    assert.equal(rt.calls.length, 2)
  }
})
