import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { chinaOffset, day, localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok } from './account-runtime.mjs'

// Runs the real scope and skill logic together, so page hide/show behaves as in the app.
function evaluate(file, context, names) {
  const code = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

const ROLE = { role: 'staff', status: 1, can_enter: true, role_version: '1'.repeat(64) }
const REV_1 = 'a'.repeat(64)
const REV_2 = 'b'.repeat(64)
const PHOTO = 'wxfile://tmp/proof.jpg'
const PICKED = { tempFiles: [{ tempFilePath: PHOTO }] }

const skill = {
  id: 1, name: '基础陪诊', kind: 1, status: 1, effective: true, enabled: true, can_submit: true,
  expires_at: null, renewal: null,
  requirements: { review_required: true, proof_required: true, expiry_required: true },
}
const { requirements, ...rest } = skill
const pendingSkill = { ...rest, can_submit: false, renewal: 'pending' }

const maintenance = (revision = REV_1, row = skill) => ({
  revision,
  profile: {
    nickname: '林阿姨', title: null, intro: null, years: null, tags: [],
    area: { id: 1, name: '杭州市' }, areas: [],
  },
  skills: [row],
})
const projects = { items: [], next_before_id: null }
const screen = (role = ROLE, data = maintenance()) => [ok(role), ok(data), ok(projects)]

async function setup(...later) {
  const rt = accountRuntime(
    'staff-maintenance',
    ['readStaffMaintenance', 'submitStaffSkill', 'readStaffProjects', 'setStaffProjectPreference'],
    [...screen(), ...later],
    credential('a'),
  )
  rt.profile.value = { user_no: 'a' }
  rt.uni.uploadFile = async options => {
    const response = await rt.uni.request(options)
    return { ...response, data: JSON.stringify(response.data) }
  }
  const picks = []
  rt.uni.chooseMedia = () => new Promise((resolve, reject) => picks.push({ resolve, reject }))

  const ref = value => ({ value })
  const computed = getter => ({ get value() { return getter() } })
  const hooks = {}
  const watchers = []
  const scope = evaluate('pages/staff/live-scope.js', {
    ...rt,
    ref,
    watch: (_, callback) => watchers.push(callback),
    onShow: callback => { hooks.show = callback },
    onHide: callback => { hooks.hide = callback },
    onUnload: callback => { hooks.unload = callback },
    checkAppAccess: async () => {},
  }, 'useStaffScope')
  const logic = evaluate('pages/staff/live-skills.js', {
    ref, shallowRef: ref, computed, chinaOffset, day, localTime,
    readStaffMaintenance: rt.readStaffMaintenance,
    readStaffProjects: rt.readStaffProjects,
    submitStaffSkill: rt.submitStaffSkill,
    setStaffProjectPreference: rt.setStaffProjectPreference,
    useStaffScope: scope.useStaffScope,
    uni: rt.uni,
  }, 'useLiveSkills')

  const page = logic.useLiveSkills()
  const h = {
    ...page,
    rt,
    picks,
    show: () => hooks.show(),
    hide: () => hooks.hide(),
    unload: () => hooks.unload(),
    sessionChanged: () => watchers.forEach(callback => callback()),
  }
  await h.show()
  assert.equal(h.openSkillSubmit(1), true)
  h.setSkillExpiry('2099-12-31')
  return h
}

function assertRestored(h) {
  assert.equal(h.activeSkill.value?.id, 1)
  assert.equal(h.draftExpiryDate.value, '2099-12-31')
}

function assertDiscarded(h) {
  assert.equal(h.activeSkill.value, null)
  assert.equal(h.draftPhoto.value, '')
  assert.equal(h.draftExpiryDate.value, '')
  assert.equal(h.pickingPhoto.value, false)
}

test('a result arriving while the picker hides the page restores the draft and can be submitted', async () => {
  const after = maintenance(REV_2, pendingSkill)
  const h = await setup(...screen(), ok(after), ok(after))
  const picking = h.chooseSkillPhoto()
  h.hide()
  assert.equal(h.activeSkill.value, null)
  h.picks[0].resolve(PICKED)
  await h.show()
  assert.equal(await picking, true)
  assertRestored(h)
  assert.equal(h.draftPhoto.value, PHOTO)
  assert.equal(h.pickingPhoto.value, false)
  assert.equal(await h.submitSkill(), true)
})

test('a result arriving during or after the fresh read applies to the restored draft', async () => {
  const late = await setup(...screen())
  const latePick = late.chooseSkillPhoto()
  late.hide()
  await late.show()
  assertRestored(late)
  assert.equal(late.pickingPhoto.value, true)
  late.picks[0].resolve(PICKED)
  assert.equal(await latePick, true)
  assert.equal(late.draftPhoto.value, PHOTO)

  const gate = delayed(ok(maintenance()))
  const during = await setup(ok(ROLE), gate.handler, ok(projects))
  const duringPick = during.chooseSkillPhoto()
  during.hide()
  const showing = during.show()
  await gate.started
  during.picks[0].resolve(PICKED)
  gate.release()
  await showing
  assert.equal(await duringPick, true)
  assert.equal(during.draftPhoto.value, PHOTO)
})

test('cancel keeps the restored form and an invalid path is rejected', async () => {
  const cancelled = await setup(...screen())
  const cancelPick = cancelled.chooseSkillPhoto()
  cancelled.hide()
  cancelled.picks[0].reject({ errMsg: 'chooseMedia:fail cancel' })
  await cancelled.show()
  assert.equal(await cancelPick, false)
  assertRestored(cancelled)
  assert.equal(cancelled.draftPhoto.value, '')
  assert.equal(cancelled.skillFormError.value, '')

  const invalid = await setup(...screen())
  const invalidPick = invalid.chooseSkillPhoto()
  invalid.hide()
  invalid.picks[0].resolve({ tempFiles: [{ tempFilePath: 'https://evil.invalid/a.jpg' }] })
  await invalid.show()
  assert.equal(await invalidPick, false)
  assert.equal(invalid.draftPhoto.value, '')
  assert.equal(invalid.skillErrorField.value, 'photo')
})

test('identity, permission, material or read changes discard the hidden draft and its result', async () => {
  const cases = [
    { name: 'role version', replies: screen({ ...ROLE, role_version: '2'.repeat(64) }) },
    { name: 'role status', replies: screen({ ...ROLE, status: 4 }) },
    { name: 'role revoked', replies: [ok({ ...ROLE, role: 'user' })] },
    { name: 'material version', replies: screen(ROLE, maintenance(REV_2)) },
    { name: 'skill state', replies: screen(ROLE, maintenance(REV_1, pendingSkill)) },
    { name: 'read failure', replies: [ok(ROLE), Error('offline')] },
    { name: 'account', change: h => { h.rt.profile.value = { user_no: 'b' }; h.sessionChanged() } },
    { name: 'app', change: h => { h.rt.app.value = 'otherApp' } },
    { name: 'renewal', change: h => { h.rt.unverifiedRenewals.value += 1; h.sessionChanged() } },
    {
      name: 'signed out and back',
      replies: screen(),
      change: h => {
        h.rt.signedIn.value = false
        h.sessionChanged()
        h.rt.signedIn.value = true
        h.sessionChanged()
      },
    },
  ]
  for (const { name, replies = [], change } of cases) {
    const h = await setup(...replies)
    const picking = h.chooseSkillPhoto()
    h.hide()
    change?.(h)
    h.picks[0].resolve(PICKED)
    await h.show()
    assert.equal(await picking, false, name)
    assertDiscarded(h)
  }
})

test('further navigation, unload or closing the form drops a late picker result', async () => {
  const leave = [
    async h => { h.hide(); await h.show(); h.hide(); await h.show() },
    async h => { h.hide(); const showing = h.show(); h.hide(); await showing; await h.show() },
    async h => { h.hide(); h.unload() },
    async h => { h.unload() },
    async h => { h.hide(); await h.show(); h.closeSkillModal() },
  ]
  for (const depart of leave) {
    const h = await setup(...screen(), ...screen(), ...screen())
    const picking = h.chooseSkillPhoto()
    await depart(h)
    h.picks[0].resolve(PICKED)
    assert.equal(await picking, false)
    assert.equal(h.activeSkill.value, null)
    assert.equal(h.draftPhoto.value, '')
  }
})

test('leaving without an open picker never restores the draft', async () => {
  const h = await setup(...screen())
  h.hide()
  await h.show()
  assertDiscarded(h)
})
