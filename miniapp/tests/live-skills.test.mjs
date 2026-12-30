import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { chinaOffset, day, localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const pageFile = 'pages/staff/skills.vue'
const logicFile = 'pages/staff/live-skills.js'
const viewFile = 'pages/staff/components/live_skills.vue'

const STAFF_ACTIVE = Object.freeze({ role: 'staff', status: 1, can_enter: true, role_version: '1'.repeat(64) })
const STAFF_RESTING = Object.freeze({ role: 'staff', status: 4, can_enter: true, role_version: '2'.repeat(64) })
const USER_ROLE = Object.freeze({ role: 'user', status: 1, can_enter: true, role_version: '3'.repeat(64) })

const REV_1 = 'a'.repeat(64)
const REV_2 = 'b'.repeat(64)
const REV_3 = 'c'.repeat(64)
const PROJ_REV_1 = 'd'.repeat(64)
const PROJ_REV_2 = 'e'.repeat(64)
const PROJ_REV_3 = 'f'.repeat(64)

const NOW_ISO = '2026-12-30T07:30:00.000Z' // 2026-12-30 15:30 Beijing
const NOW_MS = Date.parse(NOW_ISO)
const EXP_2027 = '2027-06-30T16:00:00.000Z' // 2027-07-01 00:00 Beijing
const EXP_2028 = '2027-12-31T16:00:00.000Z' // 2028-01-01 00:00 Beijing

const makeProfile = (overrides = {}) => ({
  nickname: '林阿姨',
  title: '资深陪诊员',
  intro: '熟悉三甲医院门诊流程',
  years: 5,
  tags: ['耐心', '普通话'],
  area: { id: 1, name: '杭州市' },
  areas: [{ id: 2, name: '绍兴市' }],
  ...overrides,
})

const makeSkill = (overrides = {}) => ({
  id: 1,
  name: '基础陪诊',
  kind: 1,
  status: 1,
  effective: true,
  enabled: true,
  can_submit: true,
  expires_at: EXP_2027,
  renewal: null,
  requirements: { review_required: true, proof_required: true, expiry_required: true },
  ...overrides,
})

const makeMaintenance = (overrides = {}) => ({
  revision: REV_1,
  profile: makeProfile(),
  skills: [makeSkill()],
  ...overrides,
})

const makeProject = (id, overrides = {}) => ({
  id,
  name: '项目' + id,
  state: 'selling',
  accepting: true,
  blocked: false,
  can_change: true,
  revision: PROJ_REV_1,
  ...overrides,
})

const makeProjectsPage = (items, next_before_id = null) => ({ items, next_before_id })

const descProjects = (fromId, count, overridesFn = null) =>
  Array.from({ length: count }, (_, idx) => {
    const id = fromId - idx
    return makeProject(id, overridesFn ? overridesFn(id) : {})
  })

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove +
    ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'), '')
}

function evaluateLogic(context) {
  const code = readFileSync(new URL('../' + logicFile, import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(
    code + '\n;({ isSafeLocalPhotoPath, parseIsoUtcMs, isValidStaffRole, beijingTodayKey, beijingDateToExpiresAt, validateMaintenancePayload, validateProjectsPage, projectProfile, projectSkillItem, projectProjectItem, useLiveSkills })',
    { ...context },
    { filename: logicFile },
  )
}

function evaluatePage(context, names) {
  const code = source(pageFile).split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import .*$/gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: pageFile })
}

const PAGE_BINDINGS = [
  'loading', 'error', 'canView', 'statusTitle', 'needsReload', 'busy', 'modalOpen',
  'profile', 'summary', 'skills', 'projects', 'projectsHasMore', 'loadingMoreProjects',
  'projectsMoreError', 'notice', 'noticeTone', 'activeSkill', 'draftPhoto',
  'draftPhotoBroken', 'draftExpiryDate', 'draftExpiryPreview', 'draftExpiryPast',
  'todayKey', 'skillFormError', 'skillErrorField', 'pickingPhoto', 'submittingSkill',
  'pendingProjectConfirm', 'submittingProject', 'busyProjectId',
  'reloadPage', 'loadMoreProjects', 'openSkillSubmit', 'closeSkillModal',
  'chooseSkillPhoto', 'clearSkillPhoto', 'markDraftPhotoBroken', 'setSkillExpiry',
  'clearSkillExpiry', 'submitSkill', 'requestProjectPreference',
  'cancelProjectConfirm', 'confirmProjectPreference',
].join(',')

function createHarness({
  role = STAFF_ACTIVE,
  owner = 'a',
  appearance = 'A',
  replies = [],
  nowMs = NOW_MS,
  chooseMedia = null,
  readRoleOnShow = true,
  onReload = null,
} = {}) {
  const rt = accountRuntime(
    'staff-maintenance',
    ['readStaffMaintenance', 'submitStaffSkill', 'readStaffProjects', 'setStaffProjectPreference'],
    readRoleOnShow ? [ok(role), ...replies] : [...replies],
    credential(owner),
  )
  rt.profile.value = { user_no: owner }

  const chooseCalls = []
  rt.uni.uploadFile = async options => {
    const response = await rt.uni.request(options)
    return { ...response, data: JSON.stringify(response.data) }
  }
  rt.uni.chooseMedia = async opts => {
    chooseCalls.push(opts)
    if (chooseMedia) return chooseMedia(opts, chooseCalls.length)
    return { tempFiles: [{ tempFilePath: 'wxfile://tmp/proof.jpg' }] }
  }

  const ref = value => ({ value })
  const computed = getter => ({ get value() { return getter() } })

  let capturedReset = null
  let capturedLoad = null
  const ready = ref(false)
  const loading = ref(false)
  const error = ref('')

  let visible = false
  let authorized = true
  let generation = 0
  let activeCtx = null
  let currentRole = role
  let currentOwner = owner
  let roleLoaded = false
  let reloadCount = 0

  function makeCtx(ticket, roleSnap, ownerSnap) {
    const ctxCurrent = () =>
      visible && authorized && ticket === generation &&
      rt.profile.value?.user_no === ownerSnap && rt.app.value === 'testA'
    return {
      role: roleSnap,
      owner: ownerSnap,
      current: ctxCurrent,
      async request(fn, ...args) {
        if (!ctxCurrent()) {
          const err = new Error('身份已变化')
          err.code = 'role_changed'
          throw err
        }
        const result = await fn(roleSnap, ...args)
        if (!ctxCurrent()) {
          const err = new Error('身份已变化')
          err.code = 'role_changed'
          throw err
        }
        return result
      },
    }
  }

  async function runReload() {
    reloadCount += 1
    if (onReload) await onReload(reloadCount)
    generation += 1
    const ticket = generation
    ready.value = false
    activeCtx = null
    capturedReset?.()
    if (!visible) return
    if (!authorized) {
      loading.value = false
      error.value = '请以有效服务人员身份进入'
      return
    }
    loading.value = true
    error.value = ''
    try {
      if (readRoleOnShow && !roleLoaded) {
        currentRole = await rt.readSessionRole()
        roleLoaded = true
      }
      if (!visible || !authorized || ticket !== generation) return
      const ctx = makeCtx(ticket, currentRole, currentOwner)
      await capturedLoad(ctx)
      if (!ctx.current()) return
      activeCtx = ctx
      loading.value = false
      ready.value = true
    } catch (err) {
      if (!visible || ticket !== generation) return
      activeCtx = null
      ready.value = false
      loading.value = false
      error.value = err?.message || '加载失败，请重试'
      capturedReset?.()
    }
  }

  function useStaffScope(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      ready,
      loading,
      error,
      reload: runReload,
      current: () =>
        visible && authorized && ready.value && !loading.value && !error.value &&
        activeCtx && activeCtx.current()
          ? activeCtx
          : null,
    }
  }

  const logic = evaluateLogic({
    ref,
    shallowRef: ref,
    computed,
    chinaOffset,
    day,
    localTime,
    readStaffMaintenance: rt.readStaffMaintenance,
    readStaffProjects: rt.readStaffProjects,
    submitStaffSkill: rt.submitStaffSkill,
    setStaffProjectPreference: rt.setStaffProjectPreference,
    useStaffScope,
    uni: rt.uni,
  })

  const useLiveSkills = () => logic.useLiveSkills({ now: () => nowMs })
  const page = evaluatePage({
    useLiveSkills,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }, PAGE_BINDINGS)

  const pathOf = call => call.url.split('/testA/')[1]

  return {
    ...rt,
    ...page,
    helpers: logic,
    ready,
    loading,
    error,
    chooseCalls,
    reloadCount: () => reloadCount,
    maintenanceGets: () => rt.calls.filter(c => c.method === 'GET' && pathOf(c) === 'staff/maintenance'),
    projectGets: () => rt.calls.filter(c => c.method === 'GET' && pathOf(c) === 'staff/projects'),
    skillPosts: () => rt.calls.filter(c => pathOf(c) === 'staff/maintenance/skills'),
    preferencePosts: () => rt.calls.filter(c => c.method === 'POST' && /^staff\/projects\/\d+\/preference$/.test(pathOf(c))),
    async show() {
      visible = true
      await runReload()
    },
    hide() {
      visible = false
      generation += 1
      activeCtx = null
      ready.value = false
      loading.value = false
      error.value = ''
      capturedReset?.()
    },
    unload() {
      visible = false
      authorized = false
      generation += 1
      activeCtx = null
      ready.value = false
      loading.value = false
      error.value = ''
      capturedReset?.()
    },
    invalidateScope() {
      authorized = false
      generation += 1
      activeCtx = null
      ready.value = false
      capturedReset?.()
    },
    setNextRole(next) {
      currentRole = next
      roleLoaded = true
    },
    switchAccount(nextOwner) {
      currentOwner = nextOwner
      rt.profile.value = { user_no: nextOwner }
      generation += 1
      activeCtx = null
      ready.value = false
      capturedReset?.()
    },
    snapshotExposedJson() {
      return JSON.stringify({
        profile: page.profile.value,
        summary: page.summary.value,
        skills: page.skills.value,
        projects: page.projects.value,
        notice: page.notice.value,
        activeSkill: page.activeSkill.value,
        pendingProjectConfirm: page.pendingProjectConfirm.value,
        statusTitle: page.statusTitle.value,
      })
    },
  }
}

test('scope contract supports active and resting staff across A/B/C appearances and hides internal revisions', async () => {
  for (const [role, expectedLabel, appearance] of [
    [STAFF_ACTIVE, '接单中', 'A'],
    [STAFF_RESTING, '休息中', 'B'],
    [STAFF_ACTIVE, '接单中', 'C'],
  ]) {
    const h = createHarness({
      role,
      appearance,
      replies: [
        ok(makeMaintenance({ profile: makeProfile({ years: 0, title: null, intro: null, tags: [] }) })),
        ok(makeProjectsPage([makeProject(10)])),
      ],
    })
    await h.show()
    assert.equal(h.canView.value, true)
    assert.equal(h.error.value, '')
    assert.equal(h.profile.value.statusLabel, expectedLabel)
    assert.equal(h.profile.value.yearsText, '从业未满 1 年')
    assert.equal(h.profile.value.mainAreaName, '杭州市')
    assert.equal(h.profile.value.allAreasText, '杭州市、绍兴市')
    assert.equal(h.chooseCalls.length, 0)
    const exposed = h.snapshotExposedJson()
    assert.equal(exposed.includes(REV_1), false)
    assert.equal(exposed.includes(PROJ_REV_1), false)
    assert.equal(exposed.includes(role.role_version), false)
    assert.equal('revision' in h.projects.value[0], false)
    assert.equal(h.writes.length, 0)
  }

  // Reject non-staff role propagated to scope error state
  const badRole = createHarness({ role: USER_ROLE, replies: [] })
  await badRole.show()
  assert.equal(badRole.canView.value, false)
  assert.ok(badRole.error.value.length > 0)
  assert.equal(badRole.maintenanceGets().length, 0)

  // Discards in-flight load when hidden before response settles
  const gate = delayed(ok(makeMaintenance()))
  const stale = createHarness({ replies: [gate.handler, ok(makeProjectsPage([makeProject(1)]))] })
  const loadingPromise = stale.show()
  await gate.started
  stale.hide()
  gate.release()
  await loadingPromise
  assert.equal(stale.canView.value, false)
  assert.equal(stale.profile.value, null)
  assert.equal(stale.skills.value.length, 0)
  assert.equal(stale.projects.value.length, 0)

  // Propagates initial load error to scope and clears partial data
  const failProj = createHarness({ replies: [ok(makeMaintenance()), Error('offline')] })
  await failProj.show()
  assert.equal(failProj.canView.value, false)
  assert.ok(failProj.error.value.length > 0)
  assert.equal(failProj.skills.value.length, 0)
})

test('projects accurate skill/qualification states, separates rules from renewal, uses Beijing time', async () => {
  const skills = [
    makeSkill({ id: 1, name: '慢病陪诊', kind: 1, status: 0, effective: false, enabled: true, can_submit: false, expires_at: null, renewal: null }),
    makeSkill({ id: 2, name: '基础护理', kind: 2, status: 1, effective: true, enabled: true, can_submit: true, expires_at: EXP_2027, renewal: 'pending' }),
    makeSkill({ id: 3, name: '康复辅助', kind: 2, status: 1, effective: false, enabled: true, can_submit: true, expires_at: null, renewal: 'rejected', reason: '证明过期请重传', requirements: { review_required: true, proof_required: true, expiry_required: false } }),
    makeSkill({ id: 4, name: '语言引导', kind: 1, status: 2, effective: false, enabled: true, can_submit: true, expires_at: null, renewal: null, reason: '信息不完整', requirements: { review_required: false, proof_required: false, expiry_required: false } }),
    makeSkill({ id: 5, name: '停用资质', kind: 2, status: 3, effective: false, enabled: true, can_submit: false, expires_at: EXP_2027, renewal: 'approved' }),
    makeSkill({ id: 6, name: '未启用项', kind: 1, status: 1, effective: false, enabled: false, can_submit: false, expires_at: null, renewal: null }),
  ]
  // Note: skill 2 with renewal='pending' cannot have can_submit=true in server contract
  skills[1] = makeSkill({ id: 2, name: '基础护理', kind: 2, status: 1, effective: true, enabled: true, can_submit: false, expires_at: EXP_2027, renewal: 'pending' })
  delete skills[1].requirements
  delete skills[0].requirements
  delete skills[4].requirements
  delete skills[5].requirements

  const h = createHarness({
    replies: [ok(makeMaintenance({ skills })), ok(makeProjectsPage([]))],
  })
  await h.show()
  assert.equal(h.skills.value.length, 6)

  const [s0, s1, s2, s3, s4, s5] = h.skills.value
  assert.equal(s0.kindLabel, '技能')
  assert.equal(s0.statusLabel, '待审核')
  assert.equal(s0.effectiveLabel, '当前未生效')
  assert.equal(s0.requirements, null)
  assert.equal(h.openSkillSubmit(1), false)

  assert.equal(s1.kindLabel, '资质')
  assert.equal(s1.statusLabel, '已通过')
  assert.equal(s1.effectiveLabel, '当前有效')
  assert.equal(s1.expiresAtText, '有效期至 ' + localTime(Date.parse(EXP_2027)))
  assert.equal(s1.renewal.label, '续审待审核')
  assert.equal(s1.requirements, null)
  assert.equal(h.openSkillSubmit(2), false)

  // Rejected renewal keeps reason inside renewal, NOT primary statusReason
  assert.equal(s2.statusLabel, '已通过')
  assert.equal(s2.effectiveLabel, '当前未生效')
  assert.equal(s2.statusReason, '')
  assert.equal(s2.renewal.label, '续审已驳回')
  assert.equal(s2.renewal.reason, '证明过期请重传')
  assert.equal(s2.requirements.proofRequired, true)
  assert.equal(s2.requirements.expiryRequired, false)
  assert.equal(s2.actionLabel, '重新提交')

  // Rejected primary status keeps reason inside statusReason, renewal stays null
  assert.equal(s3.statusLabel, '已驳回')
  assert.equal(s3.statusReason, '信息不完整')
  assert.equal(s3.renewal, null)
  assert.equal(s3.requirements.reviewLabel, '免审直接生效')
  assert.equal(s3.requirements.proofLabel, '证明图片选填')
  assert.equal(s3.requirements.expiryLabel, '有效期选填')

  // Disabled credential retains prior approved renewal strictly for display
  assert.equal(s4.statusLabel, '已停用')
  assert.equal(s4.effective, false)
  assert.equal(s4.renewal.label, '历史续审已通过')
  assert.equal(h.openSkillSubmit(5), false)

  // Disabled enabled=false item cannot submit
  assert.equal(s5.statusLabel, '已通过')
  assert.equal(s5.enabled, false)
  assert.equal(s5.effective, false)
  assert.equal(h.openSkillSubmit(6), false)

  assert.equal(h.summary.value.effectiveSkills, 1)
  assert.equal(h.summary.value.attentionSkills, 6)
})

test('skill submission enforces returned requirements, tap-only image selection, exact input contract, and draft cleanup', async () => {
  const reviewSkill = makeSkill({
    id: 1,
    name: '执业证明',
    kind: 2,
    status: 1,
    effective: true,
    can_submit: true,
    renewal: null,
    requirements: { review_required: true, proof_required: true, expiry_required: true },
  })
  const pendingSkill = { ...reviewSkill, renewal: 'pending', can_submit: false }
  delete pendingSkill.requirements

  const directSkill = makeSkill({
    id: 2,
    name: '普通技能',
    kind: 1,
    status: 2,
    effective: false,
    can_submit: true,
    expires_at: null,
    renewal: null,
    reason: '待补充',
    requirements: { review_required: false, proof_required: false, expiry_required: false },
  })
  const directActive = { ...directSkill, status: 1, effective: true, expires_at: null, renewal: null, can_submit: true }
  delete directActive.reason

  const initialMaint = makeMaintenance({ revision: REV_1, skills: [reviewSkill, directSkill] })
  const afterReview = makeMaintenance({ revision: REV_2, skills: [pendingSkill, directSkill] })
  const afterDirect = makeMaintenance({ revision: REV_3, skills: [pendingSkill, directActive] })

  let pickerMode = 'bad'
  const h = createHarness({
    replies: [
      ok(initialMaint), ok(makeProjectsPage([])),
      ok(afterReview), ok(afterReview),
      ok(afterDirect), ok(afterDirect),
    ],
    chooseMedia: async () => {
      if (pickerMode === 'bad') return { tempFiles: [{ tempFilePath: 'https://evil.invalid/a.jpg' }] }
      if (pickerMode === 'cancel') {
        const err = new Error('chooseMedia:fail cancel')
        err.errMsg = 'chooseMedia:fail cancel'
        throw err
      }
      return { tempFiles: [{ tempFilePath: 'wxfile://tmp/proof.jpg' }] }
    },
  })
  await h.show()
  assert.equal(h.chooseCalls.length, 0)
  assert.equal(h.openSkillSubmit(1), true)
  assert.equal(h.chooseCalls.length, 0)

  // Required proof & expiry block submit
  assert.equal(await h.submitSkill(), false)
  assert.equal(h.skillErrorField.value, 'photo')
  assert.equal(h.skillPosts().length, 0)

  // Invalid remote photo rejected
  assert.equal(await h.chooseSkillPhoto(), false)
  assert.equal(h.draftPhoto.value, '')
  assert.equal(h.skillErrorField.value, 'photo')

  // Cancel is silent
  pickerMode = 'cancel'
  assert.equal(await h.chooseSkillPhoto(), false)
  assert.equal(h.draftPhoto.value, '')

  // Valid tap selection
  pickerMode = 'ok'
  assert.equal(await h.chooseSkillPhoto(), true)
  assert.equal(h.draftPhoto.value, 'wxfile://tmp/proof.jpg')

  // Required expiry rejects empty, invalid calendar date, and past Beijing date
  assert.equal(await h.submitSkill(), false)
  assert.equal(h.skillErrorField.value, 'expiry')
  h.setSkillExpiry('2028-02-30')
  assert.equal(await h.submitSkill(), false)
  assert.equal(h.skillErrorField.value, 'expiry')
  h.setSkillExpiry('2026-12-29')
  assert.equal(h.draftExpiryPast.value, true)
  assert.equal(await h.submitSkill(), false)
  assert.equal(h.skillErrorField.value, 'expiry')

  // Valid future Beijing date converts to exact UTC ISO ending :00.000Z
  h.setSkillExpiry('2027-12-31')
  assert.equal(h.draftExpiryPast.value, false)
  assert.equal(await h.submitSkill(), true)
  assert.equal(h.skillPosts().length, 1)
  const sentUpload = h.skillPosts()[0]
  assert.equal(sentUpload.name, 'photo')
  assert.equal(sentUpload.filePath, 'wxfile://tmp/proof.jpg')
  const payload = JSON.parse(sentUpload.formData.payload)
  assert.deepEqual(payload, { revision: REV_1, skill_id: 1, expires_at: EXP_2028 })
  assert.equal('effective' in payload, false)
  assert.equal('photo' in payload, false)
  assert.equal(h.draftPhoto.value, '')
  assert.equal(h.activeSkill.value, null)
  assert.equal(h.noticeTone.value, 'info')
  assert.match(h.notice.value, /待审核/)
  assert.equal(h.skills.value[0].renewal.label, '续审待审核')

  // Direct effective skill with optional proof & expiry omits optional fields cleanly
  assert.equal(h.openSkillSubmit(2), true)
  assert.equal(await h.submitSkill(), true)
  const directCall = h.skillPosts()[1]
  assert.equal(directCall.method, 'POST')
  assert.deepEqual(plain(directCall.data), { revision: REV_2, skill_id: 2, effective: true })
  assert.equal('expires_at' in directCall.data, false)
  assert.equal('photo' in directCall.data, false)
  assert.equal(h.noticeTone.value, 'success')
  assert.match(h.notice.value, /已生效/)
  assert.equal(h.writes.length, 0)
})

test('late photo picker result is ignored after closing modal or hiding page', async () => {
  let resolvePick
  const h = createHarness({
    replies: [ok(makeMaintenance()), ok(makeProjectsPage([]))],
    chooseMedia: () => new Promise(resolve => { resolvePick = resolve }),
  })
  await h.show()
  assert.equal(h.openSkillSubmit(1), true)
  const pickPromise = h.chooseSkillPhoto()
  assert.equal(h.pickingPhoto.value, true)
  assert.equal(h.closeSkillModal(), true)
  resolvePick({ tempFiles: [{ tempFilePath: 'wxfile://tmp/late.jpg' }] })
  assert.equal(await pickPromise, false)
  assert.equal(h.draftPhoto.value, '')
  assert.equal(h.pickingPhoto.value, false)

  // Draft cleared on hide
  assert.equal(h.openSkillSubmit(1), true)
  h.setSkillExpiry('2027-12-31')
  h.hide()
  assert.equal(h.activeSkill.value, null)
  assert.equal(h.draftExpiryDate.value, '')
  assert.equal(h.draftPhoto.value, '')
})

test('project preferences honor official can_change/blocked, confirm with original revision, re-read and compare', async () => {
  const rows = [
    makeProject(10, { name: '受限项目', state: 'selling', accepting: false, blocked: true, can_change: false, revision: PROJ_REV_1 }),
    makeProject(9, { name: '锁定在售', state: 'selling', accepting: true, blocked: false, can_change: false, revision: PROJ_REV_1 }),
    makeProject(8, { name: '停售可改', state: 'closed', accepting: true, blocked: false, can_change: true, revision: PROJ_REV_1 }),
  ]
  const closed8Receipt = makeProject(8, { name: '停售可改', state: 'closed', accepting: false, blocked: false, can_change: true, revision: PROJ_REV_2 })

  // Exact match case
  const h = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage(rows)),
      ok(closed8Receipt),
      ok(makeProjectsPage([rows[0], rows[1], closed8Receipt])),
    ],
  })
  await h.show()
  assert.equal(h.requestProjectPreference(10), false) // blocked
  assert.equal(h.requestProjectPreference(9), false) // !can_change even though selling & !blocked
  assert.equal(h.projects.value[2].stateLabel, '项目已停售')
  assert.equal(h.projects.value[2].preferenceLabel, '愿意接新单')

  // Requesting confirmation sends no write yet
  assert.equal(h.requestProjectPreference(8), true)
  assert.equal(h.preferencePosts().length, 0)
  assert.equal(h.pendingProjectConfirm.value.fromLabel, '愿意接新单')
  assert.equal(h.pendingProjectConfirm.value.targetLabel, '暂不接新单')
  assert.equal('revision' in h.pendingProjectConfirm.value, false)

  // Confirm uses ORIGINAL revision and re-reads + compares
  assert.equal(await h.confirmProjectPreference(), true)
  assert.equal(h.preferencePosts().length, 1)
  assert.deepEqual(plain(h.preferencePosts()[0].data), { revision: PROJ_REV_1, accepting: false })
  assert.equal(h.projectGets().length, 2)
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.projects.value[2].accepting, false)

  // Drifted re-read (newly blocked after write) warns honestly
  const drifted = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([rows[2]])),
      ok(closed8Receipt),
      ok(makeProjectsPage([makeProject(8, { name: '停售可改', state: 'closed', accepting: false, blocked: true, can_change: false, revision: PROJ_REV_3 })])),
    ],
  })
  await drifted.show()
  assert.equal(drifted.requestProjectPreference(8), true)
  assert.equal(await drifted.confirmProjectPreference(), true)
  assert.equal(drifted.noticeTone.value, 'warning')
  assert.match(drifted.notice.value, /平台限制/)
  assert.equal(drifted.projects.value[0].blocked, true)
  assert.equal(drifted.projects.value[0].canChange, false)

  // Post-write re-read failure locks stale actions and asks to reload
  const rereadFail = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([rows[2]])),
      ok(closed8Receipt),
      Error('offline'),
    ],
  })
  await rereadFail.show()
  assert.equal(rereadFail.requestProjectPreference(8), true)
  assert.equal(await rereadFail.confirmProjectPreference(), true)
  assert.equal(rereadFail.needsReload.value, true)
  assert.equal(rereadFail.noticeTone.value, 'warning')
  assert.equal(rereadFail.requestProjectPreference(8), false)
})

test('pagination loads strictly ordered pages, re-reads multi-page target on write, and rejects duplicate pages', async () => {
  const page1 = descProjects(40, 20)
  const page2 = descProjects(20, 5)
  const updated18 = makeProject(18, { accepting: false, revision: PROJ_REV_2 })
  const page2After = page2.map(p => p.id === 18 ? updated18 : p)

  const h = createHarness({
    replies: [
      ok(makeMaintenance()),
      ok(makeProjectsPage(page1, 21)),
      ok(makeProjectsPage(page2, null)),
      ok(updated18),
      ok(makeProjectsPage(page1, 21)),
      ok(makeProjectsPage(page2After, null)),
    ],
  })
  await h.show()
  assert.equal(h.projects.value.length, 20)
  assert.equal(h.projectsHasMore.value, true)
  assert.equal(await h.loadMoreProjects(), true)
  assert.equal(h.projects.value.length, 25)
  assert.equal(h.projectsHasMore.value, false)
  assert.deepEqual(plain(h.projectGets()[1].data), { before_id: 21 })

  // Toggle page-2 item (id 18) and confirm re-read walks both pages
  assert.equal(h.requestProjectPreference(18), true)
  assert.equal(await h.confirmProjectPreference(), true)
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.projects.value.find(p => p.id === 18).accepting, false)
  assert.equal(h.projectGets().length, 4)

  // Duplicate page (repeated IDs) rejected without merging
  const dup = createHarness({
    replies: [
      ok(makeMaintenance()),
      ok(makeProjectsPage(page1, 21)),
      ok(makeProjectsPage(page1, 21)),
    ],
  })
  await dup.show()
  assert.equal(await dup.loadMoreProjects(), false)
  assert.equal(dup.projects.value.length, 20)
  assert.equal(dup.needsReload.value, true)
  assert.match(dup.projectsMoreError.value, /重复|异常/)
})

test('prevents duplicate taps, discards late writes on identity change, and never auto-retries errors', async () => {
  // Double-tap confirmProjectPreference sends only 1 write
  const writeGate = delayed(ok(makeProject(5, { accepting: false, revision: PROJ_REV_2 })))
  const dbl = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([makeProject(5)])),
      writeGate.handler,
      ok(makeProjectsPage([makeProject(5, { accepting: false, revision: PROJ_REV_2 })])),
    ],
  })
  await dbl.show()
  assert.equal(dbl.requestProjectPreference(5), true)
  const p1 = dbl.confirmProjectPreference()
  const p2 = dbl.confirmProjectPreference()
  await writeGate.started
  assert.equal(dbl.preferencePosts().length, 1)
  writeGate.release()
  assert.deepEqual(await Promise.all([p1, p2]), [true, false])

  // Account switch during in-flight skill upload discards late response
  const pendingSkill = { ...makeSkill(), renewal: 'pending', can_submit: false }
  delete pendingSkill.requirements
  const uploadGate = delayed(ok(makeMaintenance({ revision: REV_2, skills: [pendingSkill] })))
  const swap = createHarness({
    replies: [ok(makeMaintenance()), ok(makeProjectsPage([])), uploadGate.handler],
  })
  await swap.show()
  assert.equal(swap.openSkillSubmit(1), true)
  assert.equal(await swap.chooseSkillPhoto(), true)
  swap.setSkillExpiry('2027-12-31')
  const up = swap.submitSkill()
  await uploadGate.started
  swap.switchAccount('b')
  uploadGate.release()
  assert.equal(await up, false)
  assert.equal(swap.skillPosts().length, 1)
  assert.equal(swap.notice.value, '')

  // 409 conflict refreshes without leaking backend message or retrying
  const conflict = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([makeProject(5)])),
      { statusCode: 409, data: { code: 'conflict', message: 'INTERNAL_SECRET' } },
      ok(makeProjectsPage([makeProject(5, { revision: PROJ_REV_2 })])),
    ],
  })
  await conflict.show()
  assert.equal(conflict.requestProjectPreference(5), true)
  assert.equal(await conflict.confirmProjectPreference(), false)
  assert.equal(conflict.preferencePosts().length, 1)
  assert.equal(conflict.noticeTone.value, 'warning')
  assert.doesNotMatch(conflict.notice.value, /INTERNAL_SECRET/)

  // 401 session expired on write renews session, invalidates role, triggers reload and does NOT replay write
  const sess = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([makeProject(5)])),
      expired,
      ok(credential('a')),
    ],
  })
  await sess.show()
  const sessReloads = sess.reloadCount()
  assert.equal(sess.requestProjectPreference(5), true)
  assert.equal(await sess.confirmProjectPreference(), false)
  assert.equal(sess.preferencePosts().length, 1)
  assert.equal(sess.reloadCount(), sessReloads + 1)

  // 422 validation error on same skill revision keeps form open with safe error message
  const valErr = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([])),
      { statusCode: 422, data: { message: 'RAW_TRACE' } },
      ok(makeMaintenance()),
    ],
  })
  await valErr.show()
  assert.equal(valErr.openSkillSubmit(1), true)
  assert.equal(await valErr.chooseSkillPhoto(), true)
  valErr.setSkillExpiry('2027-12-31')
  assert.equal(await valErr.submitSkill(), false)
  assert.equal(valErr.skillPosts().length, 1)
  assert.ok(valErr.activeSkill.value !== null)
  assert.ok(valErr.skillFormError.value.length > 0)
  assert.doesNotMatch(valErr.skillFormError.value, /RAW_TRACE/)

  // 403 / role_changed triggers scope reload instead of retrying write
  const authErr = createHarness({
    replies: [
      ok(makeMaintenance()), ok(makeProjectsPage([makeProject(5)])),
      { statusCode: 403, data: { code: 'role_changed', message: 'DENIED' } },
      ok(makeMaintenance()), ok(makeProjectsPage([makeProject(5)])),
    ],
  })
  await authErr.show()
  const beforeReloads = authErr.reloadCount()
  assert.equal(authErr.requestProjectPreference(5), true)
  assert.equal(await authErr.confirmProjectPreference(), false)
  assert.equal(authErr.reloadCount(), beforeReloads + 1)
  assert.equal(authErr.preferencePosts().length, 1)
})

test('preserves PEIZHEN_PREVIEW isolation and keeps live code free of preview assets, storage, logs and revisions', () => {
  const preview = source(pageFile, true)
  const livePage = source(pageFile)
  const liveLogic = source(logicFile)
  const liveView = source(viewFile)
  const combinedLive = livePage + '\n' + liveLogic + '\n' + liveView

  for (const token of ['useStaff', 'SkillsSecond', 'reviewProof', '开发预览']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-skills|useLiveSkills|live_skills/)

  for (const token of ['useStaffScope', 'readStaffMaintenance', 'readStaffProjects', 'submitStaffSkill', 'setStaffProjectPreference']) {
    assert.ok(combinedLive.includes(token), token)
  }
  assert.doesNotMatch(
    combinedLive,
    /store\/(?:local|staff)|\/mock\/|utils\/(?:schedule|native)|static\/care\/|setStorage|getStorage|console\.|previewImage|\bonLoad\b|\bonShow\b|\bonHide\b|\bonUnload\b|开发预览/,
  )
  assert.doesNotMatch(liveView, /revision|role_version/)
})
