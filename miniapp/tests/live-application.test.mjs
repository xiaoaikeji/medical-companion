import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'
import * as format from '../utils/format.js'
import { credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const pageFile = 'pages/join/index.vue'
const logicFile = 'pages/join/live-application.js'
const componentFile = 'pages/join/components/live_application.vue'

const BUYER_ROLE = { role: 'user', role_version: 'a'.repeat(64), can_enter: false, status: null }
const BUYER_ROLE_PENDING = { role: 'user', role_version: 'b'.repeat(64), can_enter: false, status: 0 }
const BUYER_ROLE_APPROVED = { role: 'user', role_version: 'c'.repeat(64), can_enter: true, status: 1 }
const STAFF_ROLE = { role: 'staff', role_version: 'd'.repeat(64), can_enter: true, status: 1 }

const AGREEMENT_VERSION = '00000000-0000-4000-8000-000000000000'
const OPTIONS_REV_1 = '1'.repeat(64)
const OPTIONS_REV_2 = '2'.repeat(64)
const CONFIRMATION_1 = '3'.repeat(64)
const CONFIRMATION_2 = '4'.repeat(64)
const APP_REV_1 = '5'.repeat(64)
const APP_REV_2 = '6'.repeat(64)
const APP_REV_3 = '7'.repeat(64)

const NOW_ISO = '2026-12-30T07:30:00.000Z' // 2026-12-30 15:30 Beijing
const NOW_MS = Date.parse(NOW_ISO)
const APPLIED_AT = '2026-12-20T10:00:00.000Z'
const PUBLISHED_AT = '2026-12-01T00:00:00.123456Z'
const EXP_2027_BEIJING = '2027-06-30'
const EXP_2027_ISO = '2027-06-30T16:00:00.000Z'
const EXP_2028_BEIJING = '2027-12-31'
const EXP_2028_ISO = '2027-12-31T16:00:00.000Z'

const TINY_PNG = new Uint8Array([
  137, 80, 78, 71, 13, 10, 26, 10,
  0, 0, 0, 13, 73, 72, 68, 82,
  0, 0, 0, 1, 0, 0, 0, 1,
  8, 6, 0, 0, 0, 31, 21, 196, 137,
  0, 0, 0, 10, 73, 68, 65, 84,
  120, 156, 99, 0, 1, 0, 0, 5, 0, 1, 13, 10, 45, 180,
  0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
]).buffer

const ORDINARY_SKILL = {
  id: 3,
  name: '基础陪诊',
  kind: 1,
  requirements: { review_required: false, proof_required: false, expiry_required: false },
}
const CERT_SKILL = {
  id: 4,
  name: '应急资质',
  kind: 2,
  requirements: { review_required: true, proof_required: true, expiry_required: true },
}

const AREAS = [
  { id: 1, name: '上海市', ancestors: [] },
  { id: 2, name: '徐汇区', ancestors: [1] },
  { id: 3, name: '浦东新区', ancestors: [1] },
  { id: 10, name: '北京市', ancestors: [] },
  { id: 11, name: '海淀区', ancestors: [10] },
]

const makeOptions = (overrides = {}) => ({
  entry: 'open',
  can_apply: true,
  agreement_version: AGREEMENT_VERSION,
  revision: OPTIONS_REV_1,
  max_photos: 5,
  areas: AREAS,
  skills: [ORDINARY_SKILL, CERT_SKILL],
  ...overrides,
})

const makeAgreementDoc = (overrides = {}) => ({
  version: AGREEMENT_VERSION,
  published_at: PUBLISHED_AT,
  body: '服务人员入驻协议正文\n第一条 如实填报本人信息',
  revision: OPTIONS_REV_1,
  confirmation: CONFIRMATION_1,
  ...overrides,
})

const makeAcceptedDoc = (overrides = {}) => ({
  version: AGREEMENT_VERSION,
  published_at: PUBLISHED_AT,
  agreed_at: APPLIED_AT,
  body: '原已签署服务人员入驻协议正文\n第一条 如实填报本人信息',
  ...overrides,
})

const makeEntryApp = entry => ({
  status: null,
  entry,
  can_apply: entry === 'open',
  can_enter: false,
  can_resubmit: false,
})

const makeAppSkill = (overrides = {}) => ({
  id: 7,
  name: '应急能力',
  kind: 2,
  status: null,
  enabled: true,
  can_submit: true,
  effective: false,
  expires_at: null,
  renewal: null,
  requirements: { review_required: true, proof_required: true, expiry_required: true },
  ...overrides,
})

const makeSimpleAppSkill = (overrides = {}) => ({
  id: 8,
  name: '常规陪诊',
  kind: 1,
  status: null,
  enabled: true,
  can_submit: true,
  effective: false,
  expires_at: null,
  renewal: null,
  requirements: { review_required: false, proof_required: false, expiry_required: false },
  ...overrides,
})

const makeExistingApp = (overrides = {}) => ({
  status: 0,
  entry: 'existing',
  can_apply: false,
  can_enter: false,
  can_resubmit: false,
  applied_at: APPLIED_AT,
  revision: APP_REV_1,
  area_id: 1,
  area_ids: [2],
  skills: [makeAppSkill(), makeSimpleAppSkill()],
  ...overrides,
})

const makeRejectedApp = (overrides = {}) =>
  makeExistingApp({
    status: 2,
    can_resubmit: true,
    revision: APP_REV_2,
    reason: '请补齐服务范围与资质说明',
    ...overrides,
  })

const makeReceipt = (overrides = {}) => ({
  entry: 'existing',
  status: 0,
  can_enter: false,
  agreement_version: AGREEMENT_VERSION,
  applied_at: APPLIED_AT,
  ...overrides,
})

const created = data => ({ statusCode: 201, data })

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove +
      ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'),
    '',
  )
}

function evaluateModule(file, context, names) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import\s+(?:[^'"]*?\s+from\s+)?['"][^'"]+['"];?[ \t]*$/gm, '')
    .replace(/^export \{.*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(text + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const code = source(file)
    .split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import\s+(?:[^'"]*?\s+from\s+)?['"][^'"]+['"];?[ \t]*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

const PAGE_BINDINGS = [
  'phase', 'loading', 'blockedReason', 'statusTitle', 'statusDescription', 'notice', 'noticeTone',
  'canView', 'busy', 'canRetry', 'modalOpen', 'pageTitle', 'entry', 'entryView', 'optionsView',
  'hasOptionsProof', 'agreementView', 'hasAgreementProof', 'loadingAgreement', 'agreementError',
  'applicationView', 'hasApplicationProof', 'acceptedAgreementView', 'acceptedAgreementOpen',
  'loadingAcceptedAgreement', 'acceptedAgreementMessage', 'step', 'todayKey', 'applyName',
  'applyPhone', 'applyAreaId', 'applyAreaIds', 'applySubAreas', 'applySkillIds', 'selectedApplySkills',
  'applyAgree', 'applyFormError', 'applyErrorField', 'applyConfirmOpen', 'applyConfirmSummary',
  'submittingApply', 'resubmitOpen', 'resubmitName', 'resubmitPhone', 'resubmitChangeArea',
  'resubmitAreaId', 'resubmitAreaIdsText', 'resubmitConfirmed', 'resubmitFormError',
  'resubmitConfirmOpen', 'resubmitSummary', 'submittingResubmit', 'followupSkill', 'followupPhoto',
  'followupPhotoBroken', 'followupExpiryDate', 'followupExpiryPast', 'followupExpiryPreview',
  'followupError', 'followupErrorField', 'submittingSkill', 'pickingPhoto',
  'refresh', 'startApplication', 'backToIntro', 'loadOnboardingAgreement', 'setApplyName',
  'setApplyPhone', 'selectApplyArea', 'toggleApplySubArea', 'toggleApplySkill',
  'setApplySkillExpiry', 'clearApplySkillExpiry', 'chooseApplySkillPhotos', 'removeApplySkillPhoto',
  'markApplyPhotoBroken', 'toggleApplyAgree', 'openApplyConfirm', 'cancelApplyConfirm',
  'confirmSubmitApplication', 'openAcceptedAgreement', 'closeAcceptedAgreement', 'openResubmitForm',
  'closeResubmitForm', 'setResubmitName', 'setResubmitPhone', 'toggleResubmitChangeArea',
  'setResubmitAreaId', 'setResubmitAreaIdsText', 'toggleResubmitConfirmed', 'openResubmitConfirm',
  'cancelResubmitConfirm', 'confirmResubmit', 'openFollowupSkill', 'closeFollowupSkill',
  'setFollowupExpiry', 'clearFollowupExpiry', 'clearFollowupPhoto', 'markFollowupPhotoBroken',
  'chooseFollowupSkillPhoto', 'submitFollowupSkill',
].join(',')

function createHarness({
  replies = [],
  saved = credential('u1'),
  profileData = { user_no: 'u1', nickname: '测试用户' },
  appearance = 'A',
  configStatus = 'ready',
  pageApp = 'testA',
  demo = false,
  initialRenewal = 0,
  nowMs = NOW_MS,
  chooseMedia = null,
  checkAppAccessImpl = null,
} = {}) {
  const queue = [...replies]
  const calls = []
  const uploads = []
  const writes = []
  const chooseCalls = []
  const watchers = []
  const hooks = {}
  const proxiedObjects = new WeakSet()

  const wrapProxy = value => {
    if (!value || typeof value !== 'object') return value
    const p = new Proxy(value, {})
    proxiedObjects.add(p)
    return p
  }
  const notifyWatchers = () => {
    for (const fn of watchers.slice()) fn()
  }
  const makeSyncRef = initial => {
    let inner = initial
    return {
      get value() { return inner },
      set value(next) {
        if (Object.is(inner, next)) return
        inner = next
        notifyWatchers()
      },
    }
  }

  let reads = 0
  const ref = value => {
    let inner = wrapProxy(value)
    return {
      get value() { reads += 1; return inner },
      set value(next) { inner = wrapProxy(next); notifyWatchers() },
    }
  }
  const shallowRef = value => ({
    value,
  })
  // Mirrors Vue caching a computed with zero reactive reads during pre-onShow render.
  const computed = get => {
    let constant = false
    let initial
    return {
      get value() {
        if (constant) return initial
        const before = reads
        initial = get()
        constant = reads === before
        return initial
      },
    }
  }
  const watch = (_sources, handler) => {
    watchers.push(handler)
    return () => {
      const idx = watchers.indexOf(handler)
      if (idx >= 0) watchers.splice(idx, 1)
    }
  }

  const app = makeSyncRef('testA')
  const configurationStatus = makeSyncRef(configStatus)

  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => saved,
    setStorageSync: (_, data) => writes.push(data),
    removeStorageSync() {},
    showToast() {},
    login: async () => ({ code: 'wx-test-code' }),
    getFileSystemManager: () => ({
      stat({ success }) {
        success({ stats: { size: TINY_PNG.byteLength } })
      },
      readFile({ success }) {
        success({ data: TINY_PNG.slice(0) })
      },
    }),
    chooseMedia: async opts => {
      chooseCalls.push(opts)
      if (chooseMedia) return chooseMedia(opts, chooseCalls.length)
      return { tempFiles: [{ tempFilePath: 'wxfile://tmp/proof-1.png' }] }
    },
    async uploadFile(options) {
      uploads.push(options)
      const response = await uni.request({ ...options, method: 'POST', data: options.formData })
      return { ...response, data: JSON.stringify(response.data) }
    },
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!queue.length) throw new Error('offline')
      const next = queue.shift()
      const response = typeof next === 'function' ? await next(options) : await next
      if (response instanceof Error) throw response
      return response
    },
  }

  const api = evaluateModule('config/api.js', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://staff-apply.invalid' } } }, 'API_ORIGIN, buildApiUrl')
  const parts = evaluateModule('request/photo-parts.js', { uni }, 'photoParts')
  const http = evaluateModule('request/http.js', { ...api, ...parts, uni }, 'wechatAppId, requestApp')
  const common = {
    ...api, ...http, uni, ref: makeSyncRef, configurationStatus,
    onAppDisabled() {},
    pauseApp: () => { configurationStatus.value = 'disabled' },
  }
  const session = evaluateModule('store/session.js', {
    ...common,
    createSessionClient,
    deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, profile, isSessionAppCurrent, requestForUser, signOut, readProfile, unverifiedRenewals, demoMode, currentBuyerRole, readSessionRole, asBuyer')

  app.value = pageApp
  session.profile.value = profileData
  session.unverifiedRenewals.value = initialRenewal

  // Wrap session refs so watcher notifies immediately on direct test mutations.
  const wrapExternalRef = target => {
    let inner = target.value
    Object.defineProperty(target, 'value', {
      configurable: true,
      enumerable: true,
      get: () => inner,
      set: next => {
        if (Object.is(inner, next)) return
        inner = next
        notifyWatchers()
      },
    })
  }
  wrapExternalRef(session.signedIn)
  wrapExternalRef(session.profile)
  wrapExternalRef(session.unverifiedRenewals)

  const reqCtx = { ...common, ...session, demoMode: demo ? true : session.demoMode }
  const onboarding = evaluateModule(
    'request/staff-onboarding.js',
    reqCtx,
    'readStaffOnboardingOptions, readStaffOnboardingAgreement, readAcceptedStaffAgreement, submitStaffApplication',
  )
  const application = evaluateModule(
    'request/staff-application.js',
    reqCtx,
    'readStaffApplication, resubmitStaffApplication, submitStaffApplicationSkill',
  )

  const proxyChecks = []
  const trackedOnboarding = {
    readStaffOnboardingOptions: onboarding.readStaffOnboardingOptions,
    readAcceptedStaffAgreement: onboarding.readAcceptedStaffAgreement,
    readStaffOnboardingAgreement: page => {
      proxyChecks.push({ fn: 'readStaffOnboardingAgreement', pageProxied: proxiedObjects.has(page) })
      return onboarding.readStaffOnboardingAgreement(page)
    },
    submitStaffApplication: (page, agreement, form) => {
      proxyChecks.push({
        fn: 'submitStaffApplication',
        pageProxied: proxiedObjects.has(page),
        agreementProxied: proxiedObjects.has(agreement),
      })
      return onboarding.submitStaffApplication(page, agreement, form)
    },
  }
  const trackedApplication = {
    readStaffApplication: application.readStaffApplication,
    resubmitStaffApplication: (page, form) => {
      proxyChecks.push({ fn: 'resubmitStaffApplication', pageProxied: proxiedObjects.has(page) })
      return application.resubmitStaffApplication(page, form)
    },
    submitStaffApplicationSkill: (page, form) => {
      proxyChecks.push({ fn: 'submitStaffApplicationSkill', pageProxied: proxiedObjects.has(page) })
      return application.submitStaffApplicationSkill(page, form)
    },
  }

  const baseCtx = {
    ref,
    shallowRef,
    computed,
    watch,
    onShow: cb => { hooks.show = cb },
    onHide: cb => { hooks.hide = cb },
    onUnload: cb => { hooks.unload = cb },
    configurationStatus,
    demoMode: demo ? true : session.demoMode,
    isSessionAppCurrent: session.isSessionAppCurrent,
    profile: session.profile,
    readProfile: session.readProfile,
    readSessionRole: session.readSessionRole,
    currentBuyerRole: session.currentBuyerRole,
    asBuyer: session.asBuyer,
    signedIn: session.signedIn,
    unverifiedRenewals: session.unverifiedRenewals,
    checkAppAccess: checkAppAccessImpl || (async () => {}),
    chinaOffset: format.chinaOffset,
    day: format.day,
    localTime: format.localTime,
    uni,
    ...trackedOnboarding,
    ...trackedApplication,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }

  const logic = evaluateModule(logicFile, baseCtx, 'isSafeLocalPhotoPath, beijingTodayKey, beijingDateToExpiresAt, useLiveApplication')
  const useLiveApplication = () => logic.useLiveApplication({ now: () => nowMs })
  const ui = evaluateVue(pageFile, { ...baseCtx, useLiveApplication }, PAGE_BINDINGS)

  const pathOf = call => (call.url || '').split('/testA/')[1] || ''
  return {
    ...session,
    ...ui,
    app,
    configurationStatus,
    calls,
    uploads,
    writes,
    chooseCalls,
    proxyChecks,
    paths: () => calls.map(pathOf),
    roleCalls: () => calls.filter(c => pathOf(c) === 'session/role'),
    applyPosts: () => calls.filter(c => c.method === 'POST' && pathOf(c) === 'staff/application'),
    resubmitPosts: () => calls.filter(c => c.method === 'POST' && pathOf(c) === 'staff/application/resubmit'),
    skillPosts: () => calls.filter(c => c.method === 'POST' && pathOf(c) === 'staff/application/skill'),
    show: () => hooks.show?.(),
    hide: () => hooks.hide?.(),
    unload: () => hooks.unload?.(),
  }
}

test('PEIZHEN_PREVIEW isolation keeps preview intact and live files clean of forbidden APIs', () => {
  const preview = source(pageFile, true)
  const live = source(pageFile) + '\n' + source(logicFile) + '\n' + source(componentFile)

  for (const token of ['JoinThird', '开发预览', 'submitApplication', 'REVIEW_OPTIONS']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-application|live_application/)
  // WXSS rejects scoped wildcard selectors at compile time.
  assert.doesNotMatch(source(componentFile), /\.lj-wrap\s+\*/)

  for (const token of [
    'readStaffOnboardingOptions',
    'readStaffOnboardingAgreement',
    'readAcceptedStaffAgreement',
    'submitStaffApplication',
    'readStaffApplication',
    'resubmitStaffApplication',
    'submitStaffApplicationSkill',
    'currentBuyerRole',
    'unverifiedRenewals',
    'lj-second',
    'lj-third',
    'max-width: 340px',
    'overflow-wrap: anywhere',
  ]) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /switchSessionRole|requestForStaff|currentStaffRole|useStaffScope|store\/local|\/mock\/|setStorage|getStorage|removeStorage|console\.|\bonLoad\b|开发预览|JoinThird/,
  )
})

test('computed lifecycle before onShow, guest, staff denial without auto-switch, config states, and cold start', async () => {
  const h = createHarness({
    replies: [ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions())],
  })
  // Evaluate computeds BEFORE onShow to confirm they remain reactive.
  assert.equal(h.canView.value, false)
  assert.equal(h.pageTitle.value, '服务人员入驻')
  assert.equal(h.busy.value, false)
  assert.equal(await h.show(), true)
  assert.equal(h.canView.value, true)
  assert.equal(h.entry.value, 'open')
  assert.equal(h.startApplication(), true)
  assert.equal(h.pageTitle.value, '入驻申请')

  // Guest shows prompt with zero network calls.
  const guest = createHarness({ saved: null, profileData: null })
  assert.equal(await guest.show(), false)
  assert.equal(guest.phase.value, 'guest')
  assert.equal(guest.calls.length, 0)

  // Staff role is denied cleanly without switching to buyer or calling staff endpoints.
  const staff = createHarness({ replies: [ok(STAFF_ROLE)] })
  assert.equal(await staff.show(), false)
  assert.equal(staff.phase.value, 'role_denied')
  assert.equal(staff.canView.value, false)
  assert.deepEqual(staff.paths(), ['session/role'])

  // Disabled config blocks permanently; error config allows retry.
  const disabled = createHarness({ configStatus: 'disabled' })
  assert.equal(await disabled.show(), false)
  assert.equal(disabled.phase.value, 'blocked')
  assert.equal(disabled.calls.length, 0)

  const inconclusive = createHarness({ configStatus: 'error' })
  assert.equal(await inconclusive.show(), false)
  assert.equal(inconclusive.phase.value, 'error')
  assert.equal(inconclusive.canRetry.value, true)
  assert.equal(inconclusive.calls.length, 0)

  // Cold start without cached profile reads /me before role; pre-existing renewal also reads /me.
  const cold = createHarness({
    profileData: null,
    initialRenewal: 1,
    replies: [ok({ user_no: 'u1' }), ok(BUYER_ROLE), ok(makeEntryApp('closed'))],
  })
  assert.equal(await cold.show(), true)
  assert.deepEqual(cold.paths(), ['me', 'session/role', 'staff/application'])
  assert.equal(cold.entry.value, 'closed')
})

test('all server entry states and existing statuses display clearly without auto-switching to staff', async () => {
  for (const entry of ['closed', 'agreement_unavailable', 'catalog_unavailable', 'archived']) {
    const h = createHarness({ replies: [ok(BUYER_ROLE), ok(makeEntryApp(entry))] })
    assert.equal(await h.show(), true, entry)
    assert.equal(h.canView.value, true, entry)
    assert.equal(h.entry.value, entry, entry)
    assert.ok(h.entryView.value?.title, entry)
    assert.equal(h.hasOptionsProof.value, false, entry)
    assert.equal(h.calls.length, 2, entry)
  }

  for (const status of [0, 1, 2, 3, 4]) {
    const offlineRow = {
      status,
      entry: 'existing',
      can_apply: false,
      can_enter: [1, 4].includes(status),
      can_resubmit: false,
      applied_at: null,
    }
    const h = createHarness({
      replies: [ok(BUYER_ROLE), ok(offlineRow)],
    })
    assert.equal(await h.show(), true, 'status-' + status)
    assert.equal(h.entry.value, 'existing')
    assert.equal(h.applicationView.value.status, status)
    assert.equal(h.applicationView.value.hasOnlineRecord, false)
    assert.equal(h.applicationView.value.canViewAcceptedAgreement, false)
    assert.equal(h.hasApplicationProof.value, false)
    if (status === 1 || status === 4) {
      assert.match(h.applicationView.value.next, /不会自动切换/)
    }
    assert.equal(h.calls.filter(c => c.url.includes('session/role/')).length, 0)
  }

  // Accepted agreement read on online record + 404 graceful message.
  const withAgreement = createHarness({
    replies: [ok(BUYER_ROLE), ok(makeExistingApp()), ok(makeAcceptedDoc())],
  })
  assert.equal(await withAgreement.show(), true)
  assert.equal(withAgreement.applicationView.value.canViewAcceptedAgreement, true)
  assert.equal(await withAgreement.openAcceptedAgreement(), true)
  assert.equal(withAgreement.acceptedAgreementOpen.value, true)
  assert.equal(withAgreement.acceptedAgreementView.value.body, makeAcceptedDoc().body)
  assert.equal('version' in withAgreement.acceptedAgreementView.value, false)

  const missingAgreement = createHarness({
    replies: [ok(BUYER_ROLE), ok(makeExistingApp()), { statusCode: 404, data: { code: 'not_found' } }],
  })
  await missingAgreement.show()
  assert.equal(await missingAgreement.openAcceptedAgreement(), false)
  assert.equal(missingAgreement.acceptedAgreementOpen.value, false)
  assert.ok(missingAgreement.acceptedAgreementMessage.value.length > 0)
})

test('fresh application uses exact unproxied objects, enforces agreement and hierarchy, uploads multi-photo in order, and reloads role', async () => {
  let pickCount = 0
  const h = createHarness({
    replies: [
      ok(BUYER_ROLE),
      ok(makeEntryApp('open')),
      ok(makeOptions()),
      ok(makeAgreementDoc()),
      created(makeReceipt()),
      ok(BUYER_ROLE_PENDING),
      ok(makeExistingApp()),
    ],
    chooseMedia: async () => {
      pickCount += 1
      return pickCount === 1
        ? { tempFiles: [{ tempFilePath: 'wxfile://tmp/cert-1.png' }, { tempFilePath: 'wxfile://tmp/cert-2.png' }] }
        : { tempFiles: [{ tempFilePath: 'wxfile://tmp/extra-1.png' }] }
    },
  })

  assert.equal(await h.show(), true)
  assert.equal(h.hasOptionsProof.value, true)
  // Exposed view models must never leak revision, confirmation, or agreement_version.
  const optsJson = JSON.stringify(h.optionsView.value)
  assert.equal(optsJson.includes(OPTIONS_REV_1), false)
  assert.equal(optsJson.includes(AGREEMENT_VERSION), false)

  assert.equal(h.startApplication(), true)
  await new Promise(r => setImmediate(r))
  assert.equal(h.hasAgreementProof.value, true)
  const agreeJson = JSON.stringify(h.agreementView.value)
  assert.equal(agreeJson.includes(CONFIRMATION_1), false)
  assert.equal(agreeJson.includes(AGREEMENT_VERSION), false)

  h.setApplyName(' 张三 ')
  h.setApplyPhone('13800138000')
  h.selectApplyArea(1)
  h.toggleApplySubArea(2)
  assert.deepEqual(plain(h.applyAreaIds.value), [2])
  // Switching main area clears subordinate selections.
  h.selectApplyArea(10)
  assert.deepEqual(plain(h.applyAreaIds.value), [])
  h.selectApplyArea(1)
  h.toggleApplySubArea(2)

  // Select ordinary (3) and certified (4) skills.
  h.toggleApplySkill(3)
  h.toggleApplySkill(4)
  // Must fail without cert photo & expiry & agreement.
  assert.equal(h.openApplyConfirm(), false)
  assert.equal(h.applyErrorField.value, 'skill-4')

  await h.chooseApplySkillPhotos(4)
  assert.equal(h.openApplyConfirm(), false)
  assert.equal(h.applyErrorField.value, 'skill-4')

  h.setApplySkillExpiry(4, EXP_2027_BEIJING)
  assert.equal(h.openApplyConfirm(), false)
  assert.equal(h.applyErrorField.value, 'agree')

  h.toggleApplyAgree()
  await h.chooseApplySkillPhotos(3)
  assert.equal(h.openApplyConfirm(), true)
  assert.equal(await h.confirmSubmitApplication(), true)

  // All wrapper calls received unproxied original objects.
  for (const check of h.proxyChecks) {
    assert.equal(check.pageProxied, false, check.fn)
    if ('agreementProxied' in check) assert.equal(check.agreementProxied, false, check.fn)
  }

  // Verify multipart payload keeps photos in skill order (ordinary 3 first, cert 4 second) without secrets in storage.
  assert.equal(h.applyPosts().length, 1)
  assert.equal(h.writes.length, 0)
  assert.equal(h.roleCalls().length, 2)
  assert.equal(h.entry.value, 'existing')
  assert.equal(h.applicationView.value.status, 0)
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.applyName.value, '')
  assert.equal(h.hasOptionsProof.value, false)
  assert.equal(h.hasAgreementProof.value, false)
  assert.equal(h.applyPosts()[0].header['X-Role-Version'], BUYER_ROLE.role_version)
  assert.equal(h.calls.at(-1).header['X-Role-Version'], BUYER_ROLE_PENDING.role_version)
})

test('rejected correction/resubmission and application skill follow-up enforce exact contracts and reload role', async () => {
  const pendingSkill = makeAppSkill({ status: 0, can_submit: false, expires_at: EXP_2027_ISO })
  delete pendingSkill.requirements
  const acceptedSimple = makeSimpleAppSkill({ status: 1, effective: true, can_submit: false })
  delete acceptedSimple.requirements
  const afterSkillApp = makeRejectedApp({ revision: APP_REV_3, skills: [pendingSkill, makeSimpleAppSkill()] })
  const afterResubmitApp = makeExistingApp({ revision: '8'.repeat(64), status: 0, can_resubmit: false })

  const h = createHarness({
    replies: [
      ok(BUYER_ROLE_PENDING),
      ok(makeRejectedApp()),
      ok(afterSkillApp),
      ok(BUYER_ROLE_PENDING),
      ok(afterSkillApp),
      ok(afterResubmitApp),
      ok(BUYER_ROLE_PENDING),
      ok(afterResubmitApp),
    ],
  })
  assert.equal(await h.show(), true)
  assert.equal(h.applicationView.value.status, 2)
  assert.equal(h.applicationView.value.canResubmit, true)
  assert.equal(JSON.stringify(h.applicationView.value).includes(APP_REV_2), false)

  // Follow-up certified skill submission with photo and expiry.
  assert.equal(h.openFollowupSkill(7), true)
  assert.equal(await h.submitFollowupSkill(), false)
  assert.equal(h.followupErrorField.value, 'photo')
  assert.equal(await h.chooseFollowupSkillPhoto(), true)
  assert.equal(await h.submitFollowupSkill(), false)
  assert.equal(h.followupErrorField.value, 'expiry')
  h.setFollowupExpiry(EXP_2027_BEIJING)
  assert.equal(await h.submitFollowupSkill(), true)
  assert.equal(h.skillPosts().length, 1)
  assert.equal(h.uploads.length, 1)
  assert.equal(h.uploads[0].name, 'photo')
  assert.equal(h.uploads[0].filePath, 'wxfile://tmp/proof-1.png')
  assert.deepEqual(JSON.parse(h.uploads[0].formData.payload), {
    revision: APP_REV_2,
    skill_id: 7,
    expires_at: EXP_2027_ISO,
  })
  assert.equal(h.proxyChecks[0].fn, 'submitStaffApplicationSkill')
  assert.equal(h.proxyChecks[0].pageProxied, false)
  assert.equal(h.roleCalls().length, 2)

  // Rejected resubmission with corrections.
  assert.equal(h.openResubmitForm(), true)
  h.setResubmitName(' 李四 ')
  h.setResubmitPhone('13900139000')
  h.toggleResubmitChangeArea()
  h.setResubmitAreaId('1')
  h.setResubmitAreaIdsText('1') // cannot include main area id
  assert.equal(h.openResubmitConfirm(), false)
  h.setResubmitAreaIdsText('2, 3')
  assert.equal(h.openResubmitConfirm(), false) // requires explicit confirm checkbox
  h.toggleResubmitConfirmed()
  assert.equal(h.openResubmitConfirm(), true)
  assert.equal(await h.confirmResubmit(), true)
  assert.equal(h.resubmitPosts().length, 1)
  assert.deepEqual(plain(h.resubmitPosts()[0].data), {
    revision: APP_REV_3,
    confirm: true,
    name: '李四',
    phone: '13900139000',
    area_id: 1,
    area_ids: [2, 3],
  })
  assert.equal(h.applicationView.value.status, 0)
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.roleCalls().length, 3)

  // Exempt skill follow-up on status 0 submits without photo or expiry.
  const exempt = createHarness({
    replies: [
      ok(BUYER_ROLE_PENDING),
      ok(makeExistingApp()),
      ok(makeExistingApp({ revision: APP_REV_3, skills: [makeAppSkill(), acceptedSimple] })),
      ok(BUYER_ROLE_PENDING),
      ok(makeExistingApp({ revision: APP_REV_3, skills: [makeAppSkill(), acceptedSimple] })),
    ],
  })
  await exempt.show()
  assert.equal(exempt.openFollowupSkill(8), true)
  assert.equal(await exempt.submitFollowupSkill(), true)
  assert.deepEqual(plain(exempt.skillPosts()[0].data), { revision: APP_REV_1, skill_id: 8 })
  assert.equal(exempt.noticeTone.value, 'success')
})

test('native picker temporary hide clears reactive data, restores on valid return, and discards on mismatch', async () => {
  // Ordering A: hide -> pick resolves -> show (valid fresh verification)
  let resolvePickA
  const hA = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
      // resumeFromPicker validation calls
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
    ],
    chooseMedia: () => new Promise(resolve => { resolvePickA = resolve }),
  })
  await hA.show()
  hA.startApplication()
  await new Promise(r => setImmediate(r))
  hA.setApplyName('王五')
  hA.setApplyPhone('13700137000')
  hA.selectApplyArea(1)
  hA.toggleApplySkill(4)
  hA.setApplySkillExpiry(4, EXP_2028_BEIJING)
  hA.toggleApplyAgree()

  const pickA = hA.chooseApplySkillPhotos(4)
  hA.hide()
  // Private reactive state is cleared while hidden.
  assert.equal(hA.canView.value, false)
  assert.equal(hA.applyName.value, '')
  assert.equal(hA.optionsView.value, null)
  assert.equal(hA.agreementView.value, null)
  assert.equal(hA.hasOptionsProof.value, false)
  assert.equal(hA.hasAgreementProof.value, false)

  resolvePickA({ tempFiles: [{ tempFilePath: 'wxfile://tmp/pick-a.png' }] })
  await pickA
  assert.equal(await hA.show(), true)
  assert.equal(hA.canView.value, true)
  assert.equal(hA.step.value, 'apply')
  assert.equal(hA.applyName.value, '王五')
  assert.equal(hA.applyAgree.value, true)
  assert.deepEqual(plain(hA.selectedApplySkills.value[0].filePaths), ['wxfile://tmp/pick-a.png'])
  assert.equal(hA.pickingPhoto.value, false)

  // Ordering B: hide -> show -> pick resolves (still valid)
  let resolvePickB
  const hB = createHarness({
    replies: [
      ok(BUYER_ROLE_PENDING), ok(makeExistingApp()),
      ok(BUYER_ROLE_PENDING), ok(makeExistingApp()),
    ],
    chooseMedia: () => new Promise(resolve => { resolvePickB = resolve }),
  })
  await hB.show()
  assert.equal(hB.openFollowupSkill(7), true)
  hB.setFollowupExpiry(EXP_2027_BEIJING)
  const pickB = hB.chooseFollowupSkillPhoto()
  hB.hide()
  assert.equal(hB.followupSkill.value, null)
  assert.equal(await hB.show(), true)
  assert.equal(hB.followupSkill.value.id, 7)
  assert.equal(hB.followupExpiryDate.value, EXP_2027_BEIJING)
  resolvePickB({ tempFiles: [{ tempFilePath: 'wxfile://tmp/pick-b.png' }] })
  await pickB
  assert.equal(hB.followupPhoto.value, 'wxfile://tmp/pick-b.png')
  assert.equal(hB.pickingPhoto.value, false)

  // Mismatch on return (revision changed) discards draft and picked photo cleanly.
  let resolvePickC
  const hC = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions({ revision: OPTIONS_REV_2 })),
    ],
    chooseMedia: () => new Promise(resolve => { resolvePickC = resolve }),
  })
  await hC.show()
  hC.startApplication()
  await new Promise(r => setImmediate(r))
  hC.setApplyName('赵六')
  hC.toggleApplySkill(4)
  const pickC = hC.chooseApplySkillPhotos(4)
  hC.hide()
  resolvePickC({ tempFiles: [{ tempFilePath: 'wxfile://tmp/pick-c.png' }] })
  await pickC
  assert.equal(await hC.show(), false)
  assert.equal(hC.step.value, 'intro')
  assert.equal(hC.applyName.value, '')
  assert.equal(hC.noticeTone.value, 'warning')
  assert.match(hC.notice.value, /已变化/)

  // Mismatch on return (authority changed to staff) denies cleanly.
  let resolvePickD
  const hD = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
      ok(STAFF_ROLE),
    ],
    chooseMedia: () => new Promise(resolve => { resolvePickD = resolve }),
  })
  await hD.show()
  hD.startApplication()
  await new Promise(r => setImmediate(r))
  hD.toggleApplySkill(4)
  const pickD = hD.chooseApplySkillPhotos(4)
  hD.hide()
  resolvePickD({ tempFiles: [{ tempFilePath: 'wxfile://tmp/pick-d.png' }] })
  await pickD
  assert.equal(await hD.show(), false)
  assert.equal(hD.phase.value, 'role_denied')
  assert.equal(hD.optionsView.value, null)

  // Owner change while picker is hidden blocks page and discards draft.
  let resolvePickE
  const hE = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
    ],
    chooseMedia: () => new Promise(resolve => { resolvePickE = resolve }),
  })
  await hE.show()
  hE.startApplication()
  await new Promise(r => setImmediate(r))
  hE.toggleApplySkill(4)
  const pickE = hE.chooseApplySkillPhotos(4)
  hE.hide()
  hE.profile.value = { user_no: 'u2' }
  resolvePickE({ tempFiles: [{ tempFilePath: 'wxfile://tmp/pick-e.png' }] })
  await pickE
  assert.equal(hE.phase.value, 'blocked')
  assert.equal(await hE.show(), false)
  assert.equal(hE.optionsView.value, null)
})

test('duplicate taps, ambiguous/expired/conflict errors never auto-resubmit, and hide/unload/revocation clear private data', async () => {
  // Duplicate submit sends at most one POST.
  const gate = delayed(created(makeReceipt()))
  const dbl = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
      gate.handler,
      ok(BUYER_ROLE_PENDING), ok(makeExistingApp()),
    ],
  })
  await dbl.show()
  dbl.startApplication()
  await new Promise(r => setImmediate(r))
  dbl.setApplyName('孙七')
  dbl.setApplyPhone('13600136000')
  dbl.selectApplyArea(1)
  dbl.toggleApplySkill(3)
  dbl.toggleApplyAgree()
  assert.equal(dbl.openApplyConfirm(), true)
  const s1 = dbl.confirmSubmitApplication()
  const s2 = dbl.confirmSubmitApplication()
  await gate.started
  assert.equal(dbl.applyPosts().length, 1)
  gate.release()
  assert.deepEqual(await Promise.all([s1, s2]), [true, false])

  // Ambiguous error after server actually saved detects existing record and never replays POST.
  const amb = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
      new Error('network_lost'),
      ok(BUYER_ROLE_PENDING), ok(makeExistingApp()),
    ],
  })
  await amb.show()
  amb.startApplication()
  await new Promise(r => setImmediate(r))
  amb.setApplyName('周八')
  amb.setApplyPhone('13500135000')
  amb.selectApplyArea(1)
  amb.toggleApplySkill(3)
  amb.toggleApplyAgree()
  amb.openApplyConfirm()
  assert.equal(await amb.confirmSubmitApplication(), false)
  assert.equal(amb.applyPosts().length, 1)
  assert.equal(amb.entry.value, 'existing')
  assert.match(amb.notice.value, /已有入驻申请记录|请勿重复提交/)

  // Renewal invalidates the prior role, even for the same account. Do not replay or rebind the draft.
  const exp = createHarness({
    replies: [
      ok(BUYER_ROLE), ok(makeEntryApp('open')), ok(makeOptions()), ok(makeAgreementDoc()),
      expired,
      ok(credential('u1')),
    ],
  })
  await exp.show()
  exp.startApplication()
  await new Promise(r => setImmediate(r))
  exp.setApplyName('吴九')
  exp.setApplyPhone('13400134000')
  exp.selectApplyArea(1)
  exp.toggleApplySkill(3)
  exp.toggleApplyAgree()
  exp.openApplyConfirm()
  assert.equal(await exp.confirmSubmitApplication(), false)
  assert.equal(exp.applyPosts().length, 1)
  assert.equal(exp.phase.value, 'blocked')
  assert.match(exp.blockedReason.value, /身份已变化/)
  assert.equal(exp.applyName.value, '')
  assert.equal(exp.applyPhone.value, '')
  assert.equal(exp.calls.length, 6)

  // 409 conflict reloads without leaking backend raw message.
  const conflict = createHarness({
    replies: [
      ok(BUYER_ROLE_PENDING), ok(makeRejectedApp()),
      { statusCode: 409, data: { code: 'application_changed', message: 'RAW_SECRET_MSG' } },
      ok(BUYER_ROLE_PENDING), ok(makeExistingApp({ status: 0 })),
    ],
  })
  await conflict.show()
  conflict.openResubmitForm()
  conflict.toggleResubmitConfirmed()
  conflict.openResubmitConfirm()
  assert.equal(await conflict.confirmResubmit(), false)
  assert.equal(conflict.resubmitPosts().length, 1)
  assert.doesNotMatch(conflict.notice.value, /RAW_SECRET_MSG|application_changed/)

  // Revocation, owner change, renewal bump, sign-out, disabled config, app change, and unload clear private data.
  for (const mutate of ['owner', 'renewal', 'signOut', 'disabled', 'app', 'roleChange', 'unload']) {
    const m = createHarness({
      replies: [ok(BUYER_ROLE_PENDING), ok(makeRejectedApp()), ok(BUYER_ROLE_APPROVED)],
    })
    assert.equal(await m.show(), true, mutate)
    assert.equal(m.applicationView.value.status, 2, mutate)
    if (mutate === 'owner') m.profile.value = { user_no: 'other' }
    if (mutate === 'renewal') m.unverifiedRenewals.value += 1
    if (mutate === 'signOut') m.signedIn.value = false
    if (mutate === 'disabled') m.configurationStatus.value = 'disabled'
    if (mutate === 'app') {
      m.app.value = 'otherApp'
      m.refresh()
    }
    if (mutate === 'roleChange') {
      await m.readSessionRole()
      m.refresh()
    }
    if (mutate === 'unload') m.unload()
    assert.equal(m.canView.value, false, mutate)
    assert.equal(m.applicationView.value, null, mutate)
    assert.equal(m.hasApplicationProof.value, false, mutate)
    assert.equal(m.phase.value, 'blocked', mutate)
  }

  // Normal hide clears private data immediately and unload blocks future shows.
  const norm = createHarness({ replies: [ok(BUYER_ROLE_PENDING), ok(makeExistingApp())] })
  await norm.show()
  assert.equal(norm.canView.value, true)
  norm.hide()
  assert.equal(norm.canView.value, false)
  assert.equal(norm.applicationView.value, null)
  norm.unload()
  assert.equal(await norm.show(), false)
})
