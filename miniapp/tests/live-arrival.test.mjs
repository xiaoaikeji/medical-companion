import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const ARRIVAL_PAGE = 'pages/staff/arrival.vue'
const LIVE_COMPONENT = 'pages/staff/components/live_arrival.vue'
const LIVE_LOGIC = 'pages/staff/live-arrival.js'
const LIVE_SCOPE = 'pages/staff/live-scope.js'

const ORDER_NO = '000012345678'
const ATTEMPT_NO = '000000000001'
const OTHER_ORDER_NO = '261230000999'
const OTHER_ATTEMPT_NO = '261230000888'
const START_AT = '2026-12-31T01:30:00.000Z'
const ARRIVED_AT = '2026-12-31T01:25:00.000Z'
const REPORT_AT = '2026-12-31T02:00:00.000Z'
const STARTED_AT = '2026-12-31T01:35:00.000Z'

const makeRole = (role = 'staff', status = 1, digit = 'b', canEnter = status === 1 || status === 4) => ({
  role,
  role_version: digit.repeat(64),
  status,
  can_enter: canEnter,
})

const makeAppointment = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 0,
  status: 'scheduled',
  service: '全程陪诊',
  start_at: START_AT,
  area: '静安区',
  hospital: '示例中心医院',
  patient: '王小明',
  contact: { name: '李女士', phone: '13800001234' },
  address: '示例路 100 号 2 栋',
  arrival: null,
  started_at: null,
  feedback_required: true,
  ...overrides,
})

const makeReceipt = (status, state, version, overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version,
  status,
  state,
  ...overrides,
})

const flushMicrotasks = () => new Promise(resolve => setImmediate(resolve))

function stripConditional(text, preview = false) {
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp(
      '^[ \\t]*(?://|<!--|/\\*) #' + remove +
        ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$',
      'gm',
    ),
    '',
  )
}

function stripImportsAndExports(code) {
  return code
    .replace(/^import\s+(?:[^'"]*?\s+from\s+)?['"][^'"]+['"];?[ \t]*$/gm, '')
    .replace(/^export\s+\{[^}]*\};?[ \t]*$/gm, '')
    .replace(/^export\s+/gm, '')
}

function evaluateModule(file, context, names) {
  const text = stripImportsAndExports(stripConditional(readFileSync(new URL('../' + file, import.meta.url), 'utf8'), false))
  return runInNewContext(text + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const code = stripImportsAndExports(
    stripConditional(readFileSync(new URL('../' + file, import.meta.url), 'utf8'), false)
      .split('</script>')[0]
      .replace('<script setup>', ''),
  )
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

// Reactive primitives matching Vue 3: ref() wraps objects in Proxy; shallowRef() does not;
// computed() caches and tracks dependencies so pre-onShow evaluations react when state updates.
function makeReactiveSystem() {
  let activeEffect = null
  const isObj = value => value !== null && typeof value === 'object'
  const proxyCache = new WeakMap()

  const toProxy = value => {
    if (!isObj(value)) return value
    if (proxyCache.has(value)) return proxyCache.get(value)
    const proxy = new Proxy(value, {
      get(target, prop, receiver) {
        return Reflect.get(target, prop, receiver)
      },
    })
    proxyCache.set(value, proxy)
    return proxy
  }

  const ref = initial => {
    let inner = toProxy(initial)
    const deps = new Set()
    return {
      get value() {
        if (activeEffect) deps.add(activeEffect)
        return inner
      },
      set value(next) {
        const wrapped = toProxy(next)
        if (Object.is(inner, wrapped)) return
        inner = wrapped
        for (const fn of Array.from(deps)) fn()
      },
    }
  }

  const shallowRef = initial => {
    let inner = initial
    const deps = new Set()
    return {
      get value() {
        if (activeEffect) deps.add(activeEffect)
        return inner
      },
      set value(next) {
        if (Object.is(inner, next)) return
        inner = next
        for (const fn of Array.from(deps)) fn()
      },
    }
  }

  const computed = getter => {
    let dirty = true
    let cached
    const deps = new Set()
    const notify = () => {
      if (dirty) return
      dirty = true
      for (const fn of Array.from(deps)) fn()
    }
    return {
      get value() {
        if (activeEffect) deps.add(activeEffect)
        if (dirty) {
          const prev = activeEffect
          activeEffect = notify
          try {
            cached = getter()
          } finally {
            activeEffect = prev
          }
          dirty = false
        }
        return cached
      },
    }
  }

  const readSource = src => (typeof src === 'function' ? src() : src.value)
  const watch = (source, callback) => {
    const many = Array.isArray(source)
    const read = () => (many ? source.map(readSource) : [readSource(source)])
    let previous = read()
    const tracker = () => {
      const next = read()
      if (next.every((v, i) => Object.is(previous[i], v))) return
      const old = previous
      previous = next
      callback(many ? next : next[0], many ? old : old[0])
    }
    const prevEffect = activeEffect
    activeEffect = tracker
    try {
      read()
    } finally {
      activeEffect = prevEffect
    }
    return () => {}
  }

  return { ref, shallowRef, computed, watch }
}

const ALL_EXPOSED = [
  'liveReady', 'liveLoading', 'liveBusy', 'liveError', 'liveInvalidQuery', 'liveTerminalError',
  'liveCanRetry', 'liveDetail', 'livePhase', 'liveResting', 'liveNotice', 'liveNoticeTone',
  'liveNeedsVerification', 'liveStartedSuccess', 'liveLocation', 'livePhoto', 'liveNote',
  'liveExceptionMode', 'liveReason', 'livePlace', 'liveLocationFailed', 'livePhotoFailed',
  'liveLocating', 'liveCapturing', 'liveMissingItems', 'liveFormError', 'liveCode', 'liveCodeError',
  'liveSubmitting', 'liveConfirming', 'liveCanCheckIn', 'liveCanVerify', 'liveCanRecordContact',
  'liveCanReportAbsence', 'liveReasonOptions', 'liveContactOptions',
  'liveLocate', 'liveClearLocation', 'liveCapturePhoto', 'liveClearPhoto', 'liveEditNote',
  'liveToggleException', 'liveSelectReason', 'liveEditReason', 'liveEditPlace', 'liveEditCode',
  'liveClearCode', 'liveOpenCheckInConfirm', 'liveOpenContactConfirm', 'liveOpenAbsenceConfirm',
  'liveOpenStartConfirm', 'liveCancelConfirm', 'liveConfirmAction', 'liveAcknowledgeVerification',
  'liveReload', 'liveGoBack',
].join(', ')

function createHarness({
  replies = [],
  roleStatus = 1,
  includeRoleReply = true,
  owner = 'staff-owner-1',
  pages = [
    { route: 'pages/staff/home' },
    { route: 'pages/staff/detail', options: { kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO } },
    { route: 'pages/staff/arrival', options: { no: ORDER_NO, attempt: ATTEMPT_NO } },
  ],
  appearance = 'A',
  configurationStatus = 'ready',
  signedInValue = true,
  pageApp = 'testA',
  accessHandler = null,
} = {}) {
  const rx = makeReactiveSystem()
  const queue = includeRoleReply ? [ok(makeRole('staff', roleStatus)), ...replies] : [...replies]
  const rt = accountRuntime(
    'staff-orders',
    'readStaffAppointment, checkInStaffAppointment, recordStaffContact, reportStaffAbsence, startStaffAppointment',
    queue,
    credential(owner),
    pageApp,
  )

  const signedInRef = rx.ref(signedInValue)
  const profileRef = rx.ref({ user_no: owner })
  const configRef = rx.ref(configurationStatus)
  const renewalRef = rx.ref(0)

  Object.defineProperty(rt.signedIn, 'value', {
    get: () => signedInRef.value,
    set: v => { signedInRef.value = v },
  })
  Object.defineProperty(rt.profile, 'value', {
    get: () => profileRef.value,
    set: v => { profileRef.value = v },
  })
  Object.defineProperty(rt.configurationStatus, 'value', {
    get: () => configRef.value,
    set: v => { configRef.value = v },
  })
  Object.defineProperty(rt.unverifiedRenewals, 'value', {
    get: () => renewalRef.value,
    set: v => { renewalRef.value = v },
  })

  rt.uni.uploadFile = async options => {
    const response = await rt.uni.request({ ...options, method: 'POST' })
    return { ...response, data: JSON.stringify(response.data) }
  }

  const navCalls = []
  const toasts = []
  const locationCalls = []
  const mediaCalls = []
  let locationHandler = async () => ({ latitude: 31.2304, longitude: 121.4737 })
  let mediaHandler = async () => ({ tempFiles: [{ tempFilePath: 'wxfile://tmp/arrival-sign.jpg' }] })

  const pageUni = {
    navigateBack: opts => navCalls.push({ method: 'navigateBack', delta: opts?.delta }),
    redirectTo: opts => navCalls.push({ method: 'redirectTo', url: opts?.url }),
    switchTab: opts => navCalls.push({ method: 'switchTab', url: opts?.url }),
    showToast: opts => toasts.push(opts?.title),
    getLocation: async opts => {
      locationCalls.push(opts)
      return locationHandler(opts)
    },
    chooseMedia: async opts => {
      mediaCalls.push(opts)
      return mediaHandler(opts)
    },
  }

  const hooks = { load: [], show: [], hide: [], unload: [] }

  const scopeCtx = {
    ref: rx.ref,
    watch: rx.watch,
    onShow: fn => hooks.show.push(fn),
    onHide: fn => hooks.hide.push(fn),
    onUnload: fn => hooks.unload.push(fn),
    configurationStatus: configRef,
    currentStaffRole: rt.currentStaffRole,
    isSessionAppCurrent: rt.isSessionAppCurrent,
    profile: profileRef,
    readProfile: rt.readProfile,
    readSessionRole: rt.readSessionRole,
    signedIn: signedInRef,
    unverifiedRenewals: renewalRef,
    checkAppAccess: async () => {
      if (accessHandler) return accessHandler(configRef)
    },
  }
  const { useStaffScope } = evaluateModule(LIVE_SCOPE, scopeCtx, 'useStaffScope')

  const logicCtx = {
    ref: rx.ref,
    shallowRef: rx.shallowRef,
    computed: rx.computed,
    onLoad: fn => hooks.load.push(fn),
    onUnload: fn => hooks.unload.push(fn),
    useStaffScope,
    readStaffAppointment: rt.readStaffAppointment,
    checkInStaffAppointment: rt.checkInStaffAppointment,
    recordStaffContact: rt.recordStaffContact,
    reportStaffAbsence: rt.reportStaffAbsence,
    startStaffAppointment: rt.startStaffAppointment,
    localTime,
    uni: pageUni,
    getCurrentPages: () => pages,
  }
  const { useLiveArrival } = evaluateModule(LIVE_LOGIC, logicCtx, 'useLiveArrival, REASON_OPTIONS, CONTACT_OPTIONS')

  const vm = evaluateVue(
    ARRIVAL_PAGE,
    {
      ...logicCtx,
      useLiveArrival,
      secondAppearance: rx.ref(appearance === 'B'),
      thirdAppearance: rx.ref(appearance === 'C'),
    },
    ALL_EXPOSED,
  )

  const pathOf = call => call.url.split('/testA/')[1]
  async function settle() {
    for (let i = 0; i < 6; i += 1) await flushMicrotasks()
  }

  return {
    ...rt,
    ...vm,
    signedInRef,
    profileRef,
    configRef,
    renewalRef,
    navCalls,
    toasts,
    locationCalls,
    mediaCalls,
    setLocationHandler: fn => { locationHandler = fn },
    setMediaHandler: fn => { mediaHandler = fn },
    loadQuery(query) {
      hooks.load.forEach(fn => fn(query))
    },
    async show() {
      const results = hooks.show.map(fn => fn())
      await Promise.all(results)
      await settle()
    },
    hide() {
      hooks.hide.forEach(fn => fn())
    },
    unload() {
      hooks.unload.forEach(fn => fn())
    },
    settle,
    paths: () => rt.calls.map(pathOf),
    gets: () => rt.calls.filter(c => c.method === 'GET'),
    posts: () => rt.calls.filter(c => c.method === 'POST'),
  }
}

test('pre-onShow computed gates react after onShow and route query rejects invalid/extra parameters', async () => {
  const h = createHarness({ replies: [ok(makeAppointment({ version: 0 }))] })
  // Evaluate computed gates BEFORE onShow to ensure all lifecycle state uses reactive refs.
  assert.equal(h.liveReady.value, false)
  assert.equal(h.liveCanCheckIn.value, false)
  assert.equal(h.liveCanVerify.value, false)
  assert.equal(h.liveCanRecordContact.value, false)
  assert.equal(h.liveCanReportAbsence.value, false)

  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  assert.equal(h.liveInvalidQuery.value, false)
  assert.equal(h.liveReady.value, true)
  assert.equal(h.livePhase.value, 'checkin')
  assert.equal(h.liveCanCheckIn.value, true)
  assert.equal(h.liveCanVerify.value, false)
  assert.equal(h.paths()[1], 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO)
  assert.equal('version' in h.liveDetail.value, false)
  // No automatic location or camera calls on onShow.
  assert.equal(h.locationCalls.length, 0)
  assert.equal(h.mediaCalls.length, 0)

  const badQueries = [
    undefined,
    {},
    { no: ORDER_NO },
    { attempt: ATTEMPT_NO },
    { no: '123456', attempt: ATTEMPT_NO },
    { no: ORDER_NO, attempt: Number('123456789012') },
    { no: ORDER_NO, attempt: '00000000000a' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, version: '0' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, role: 'staff' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, phone: '13800001234' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, code: '123456' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, kind: 'appointment' },
  ]
  for (const query of badQueries) {
    const bad = createHarness({ replies: [ok(makeAppointment())] })
    bad.loadQuery(query)
    await bad.show()
    assert.equal(bad.liveInvalidQuery.value, true)
    assert.equal(bad.liveReady.value, false)
    assert.equal(bad.liveDetail.value, null)
    assert.equal(bad.gets().length, 1) // session/role only
    assert.equal(bad.posts().length, 0)
    assert.equal(bad.liveCanRetry.value, false)
    assert.ok(bad.liveError.value.length > 0)
  }

  // Response identifier mismatch fails closed without leaking raw server text.
  for (const mismatch of [
    ok(makeAppointment({ number: OTHER_ORDER_NO })),
    ok(makeAppointment({ attempt_no: OTHER_ATTEMPT_NO })),
  ]) {
    const m = createHarness({ replies: [mismatch] })
    m.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await m.show()
    assert.equal(m.liveReady.value, false)
    assert.equal(m.liveDetail.value, null)
    assert.ok(m.liveError.value.length > 0)
  }
})

test('access statuses 1 and 4 work across A/B/C; non-1/4, user role, and 403 deny and disable retry', async () => {
  for (const [status, appearance] of [[1, 'A'], [4, 'B'], [4, 'C']]) {
    const h = createHarness({
      roleStatus: status,
      appearance,
      replies: [ok(makeAppointment({ version: 0 }))],
    })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.liveReady.value, true)
    assert.equal(h.liveResting.value, status === 4)
    assert.equal(h.liveCanCheckIn.value, true)
    h.hide()
    assert.equal(h.liveDetail.value, null)
    assert.equal(h.liveReady.value, false)
  }

  for (const roleReply of [
    ok(makeRole('user', 1, 'a', true)),
    ok(makeRole('staff', 0, 'b', false)),
    ok(makeRole('staff', 2, 'b', false)),
    ok(makeRole('staff', 3, 'b', false)),
    ok(makeRole('staff', null, 'b', false)),
    { statusCode: 403, data: { message: 'RAW_DENIED' } },
    { statusCode: 409, data: { code: 'staff_unavailable', message: 'RAW_STAFF' } },
  ]) {
    const h = createHarness({ includeRoleReply: false, replies: [roleReply] })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.liveReady.value, false)
    assert.equal(h.liveDetail.value, null)
    assert.equal(h.liveCanCheckIn.value, false)
    assert.equal(h.liveCanRetry.value, false)
    assert.doesNotMatch(h.liveError.value, /RAW_/)
  }
})

test('appointment and arrival states distinguish read-only vs actionable with no invented report_at threshold', async () => {
  const cases = [
    [{ status: 'pending_confirmation', arrival: null }, 'pending_confirmation', false, false],
    [{ status: 'in_service', arrival: { state: 'started', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false }, started_at: STARTED_AT }, 'in_service', false, false],
    [{ status: 'scheduled', arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 5, report_at: REPORT_AT, blocked: true } }, 'blocked', false, false],
    [{ status: 'scheduled', arrival: { state: 'rejected', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: true } }, 'blocked', false, false],
    [{ status: 'scheduled', arrival: { state: 'pending', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false } }, 'pending', false, false],
    [{ status: 'scheduled', arrival: { state: 'rejected', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false } }, 'checkin', true, false],
    [{ status: 'scheduled', arrival: null }, 'checkin', true, false],
    [{ status: 'scheduled', arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false } }, 'confirmed', false, true],
  ]

  for (const [overrides, expectedPhase, expectCheckIn, expectVerify] of cases) {
    const h = createHarness({ replies: [ok(makeAppointment(overrides))] })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.livePhase.value, expectedPhase)
    assert.equal(h.liveCanCheckIn.value, expectCheckIn)
    assert.equal(h.liveCanVerify.value, expectVerify)
    assert.equal(h.liveCanRecordContact.value, expectVerify)
    assert.equal(h.liveCanReportAbsence.value, expectVerify)
  }
})

test('normal check-in with version 0 requires explicit confirmation, uploads photo with isolated payload, and reloads confirmed state', async () => {
  const h = createHarness({
    replies: [
      ok(makeAppointment({ version: 0, arrival: null })),
      ok(makeReceipt('scheduled', 'confirmed', 1)),
      ok(makeRole()),
      ok(makeAppointment({
        version: 1,
        arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: REPORT_AT, blocked: false },
      })),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  assert.equal(await h.liveLocate(), true)
  assert.deepEqual(plain(h.locationCalls[0]), { type: 'gcj02' })
  assert.equal(await h.liveCapturePhoto(), true)
  assert.deepEqual(plain(h.mediaCalls[0]), { count: 1, mediaType: ['image'], sourceType: ['camera'] })
  assert.equal(h.liveEditNote('东院区门诊大厅导诊台'), true)

  // Validation before confirmation
  assert.equal(h.liveOpenCheckInConfirm(), true)
  assert.equal(h.liveConfirming.value.kind, 'checkin_normal')
  assert.equal(h.posts().length, 0)

  // Double tap sends only one POST.
  const first = h.liveConfirmAction()
  const second = h.liveConfirmAction()
  assert.deepEqual(await Promise.all([first, second]), [true, false])
  assert.equal(h.posts().length, 1)

  const uploadCall = h.posts()[0]
  assert.equal(uploadCall.name, 'photo')
  assert.equal(uploadCall.filePath, 'wxfile://tmp/arrival-sign.jpg')
  assert.deepEqual(Object.keys(uploadCall.formData), ['payload'])
  assert.deepEqual(JSON.parse(uploadCall.formData.payload), {
    version: 0,
    note: '东院区门诊大厅导诊台',
    location: { lat: 31.2304, lng: 121.4737 },
    missing: [],
    reason: null,
    place: null,
  })
  assert.equal(h.livePhase.value, 'confirmed')
  assert.equal(h.liveCanVerify.value, true)
  assert.equal(h.liveLocation.value, null)
  assert.equal(h.livePhoto.value, '')
  assert.equal(h.liveNote.value, '')
  assert.equal(h.liveNoticeTone.value, 'success')
  assert.equal(h.writes.length, 0)
})

test('declining location and photo never blocks exception check-in requiring reason and place', async () => {
  const h = createHarness({
    replies: [
      ok(makeAppointment({ version: 0, arrival: null })),
      ok(makeReceipt('scheduled', 'pending', 1)),
      ok(makeRole()),
      ok(makeAppointment({
        version: 1,
        arrival: { state: 'pending', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false },
      })),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  h.setLocationHandler(async () => { throw new Error('auth deny') })
  h.setMediaHandler(async () => { throw { errMsg: 'chooseMedia:fail cancel' } })
  assert.equal(await h.liveLocate(), false)
  assert.equal(h.liveLocationFailed.value, true)
  assert.equal(h.liveExceptionMode.value, true)
  assert.equal(await h.liveCapturePhoto(), false)
  assert.deepEqual(Array.from(h.liveMissingItems.value), ['定位', '现场照片'])

  h.liveEditNote('已到达医院大厅入口')
  assert.equal(h.liveOpenCheckInConfirm(), false)
  assert.match(h.liveFormError.value, /异常原因/)

  h.liveSelectReason('现场禁拍且定位失败')
  assert.equal(h.liveOpenCheckInConfirm(), false)
  assert.match(h.liveFormError.value, /实际所在地点/)

  h.liveEditPlace('门诊一楼导诊台旁')
  assert.equal(h.liveOpenCheckInConfirm(), true)
  assert.equal(h.liveConfirming.value.kind, 'checkin_exception')
  assert.equal(await h.liveConfirmAction(), true)

  const post = h.posts()[0]
  assert.equal(post.filePath, undefined)
  assert.deepEqual(plain(post.data), {
    version: 0,
    note: '已到达医院大厅入口',
    location: null,
    missing: ['location', 'photo'],
    reason: '现场禁拍且定位失败',
    place: '门诊一楼导诊台旁',
  })
  assert.equal(h.livePhase.value, 'pending')
  assert.equal(h.liveCanCheckIn.value, false)
  assert.equal(h.liveCanVerify.value, false)

  // Invalid coordinates and non-local photo paths are never accepted or substituted.
  const badNative = createHarness({ replies: [ok(makeAppointment({ version: 0 }))] })
  badNative.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await badNative.show()
  badNative.setLocationHandler(async () => ({ latitude: 95, longitude: 120 }))
  badNative.setMediaHandler(async () => ({ tempFiles: [{ tempFilePath: 'https://evil.invalid/a.jpg' }] }))
  assert.equal(await badNative.liveLocate(), false)
  assert.equal(badNative.liveLocation.value, null)
  assert.equal(await badNative.liveCapturePhoto(), false)
  assert.equal(badNative.livePhoto.value, '')
})

test('native picker return keeps valid draft across onHide/onShow only when assignment, version, owner, and authority match', async () => {
  // 1. Native photo settles WHILE hidden, then onShow reloads same assignment + version -> restored & applied.
  const sameWhileHidden = createHarness({
    replies: [
      ok(makeAppointment({ version: 0 })),
      ok(makeRole('staff', 1, 'b')),
      ok(makeAppointment({ version: 0 })),
    ],
  })
  const photoGate = delayed({ tempFiles: [{ tempFilePath: 'wxfile://tmp/returned.jpg' }] })
  sameWhileHidden.setMediaHandler(photoGate.handler)
  sameWhileHidden.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await sameWhileHidden.show()
  sameWhileHidden.liveEditNote('保留的说明')
  const capturing = sameWhileHidden.liveCapturePhoto()
  await photoGate.started
  sameWhileHidden.hide()
  assert.equal(sameWhileHidden.liveNote.value, '')
  photoGate.release()
  await capturing
  await sameWhileHidden.show()
  assert.equal(sameWhileHidden.liveNote.value, '保留的说明')
  assert.equal(sameWhileHidden.livePhoto.value, 'wxfile://tmp/returned.jpg')

  // 2. Native location settles AFTER onShow reload of same assignment + version -> restored & applied.
  const sameAfterShow = createHarness({
    replies: [
      ok(makeAppointment({ version: 2 })),
      ok(makeRole('staff', 1, 'b')),
      ok(makeAppointment({ version: 2 })),
    ],
  })
  const locGate = delayed({ latitude: 31.2, longitude: 121.4 })
  sameAfterShow.setLocationHandler(locGate.handler)
  sameAfterShow.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await sameAfterShow.show()
  sameAfterShow.liveEditNote('定位期间保留')
  const locating = sameAfterShow.liveLocate()
  await locGate.started
  sameAfterShow.hide()
  await sameAfterShow.show()
  assert.equal(sameAfterShow.liveNote.value, '定位期间保留')
  assert.equal(sameAfterShow.liveLocating.value, true)
  locGate.release()
  assert.equal(await locating, true)
  assert.deepEqual(plain(sameAfterShow.liveLocation.value), { lat: 31.2, lng: 121.4 })
  assert.equal(sameAfterShow.liveLocating.value, false)

  // 3. Version change on reload discards saved draft and late native result.
  const drifted = createHarness({
    replies: [
      ok(makeAppointment({ version: 0 })),
      ok(makeRole('staff', 1, 'b')),
      ok(makeAppointment({ version: 1 })),
    ],
  })
  const driftGate = delayed({ tempFiles: [{ tempFilePath: 'wxfile://tmp/stale.jpg' }] })
  drifted.setMediaHandler(driftGate.handler)
  drifted.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await drifted.show()
  drifted.liveEditNote('旧版本草稿')
  const driftCap = drifted.liveCapturePhoto()
  await driftGate.started
  drifted.hide()
  driftGate.release()
  await driftCap
  await drifted.show()
  assert.equal(drifted.liveNote.value, '')
  assert.equal(drifted.livePhoto.value, '')

  // An unchanged assignment cannot carry a draft across a new authorization.
  const renewed = createHarness({
    replies: [ok(makeAppointment()), ok(makeRole('staff', 1, 'c')), ok(makeAppointment())],
  })
  const oldPhoto = delayed({ tempFiles: [{ tempFilePath: 'wxfile://tmp/previous.jpg' }] })
  renewed.setMediaHandler(oldPhoto.handler)
  renewed.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await renewed.show()
  renewed.liveEditNote('原身份的草稿')
  const capture = renewed.liveCapturePhoto()
  await oldPhoto.started
  renewed.hide()
  await renewed.show()
  oldPhoto.release()
  assert.equal(await capture, false)
  assert.equal(renewed.liveNote.value, '')
  assert.equal(renewed.livePhoto.value, '')

  // 4. Plain onHide without native capture clears all drafts, code, and confirmation panel.
  const plainHide = createHarness({
    replies: [
      ok(makeAppointment({
        version: 1,
        arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false },
      })),
    ],
  })
  plainHide.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await plainHide.show()
  plainHide.liveEditCode('000011')
  assert.equal(plainHide.liveOpenStartConfirm(), true)
  plainHide.hide()
  assert.equal(plainHide.liveCode.value, '')
  assert.equal(plainHide.liveConfirming.value, null)
  assert.equal(plainHide.liveDetail.value, null)

  // 5. Re-assignment (404), owner change, app switch, or unload discards saved native draft completely.
  const reassigned = createHarness({
    replies: [
      ok(makeAppointment({ version: 0 })),
      ok(makeRole('staff', 1, 'b')),
      { statusCode: 404, data: { message: 'GONE' } },
    ],
  })
  const rGate = delayed({ tempFiles: [{ tempFilePath: 'wxfile://tmp/reassigned.jpg' }] })
  reassigned.setMediaHandler(rGate.handler)
  reassigned.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await reassigned.show()
  reassigned.liveEditNote('改派前草稿')
  const rCap = reassigned.liveCapturePhoto()
  await rGate.started
  reassigned.hide()
  rGate.release()
  await rCap
  await reassigned.show()
  assert.equal(reassigned.liveDetail.value, null)
  assert.equal(reassigned.liveNote.value, '')
  assert.equal(reassigned.livePhoto.value, '')
  assert.equal(reassigned.liveCanRetry.value, false)
  assert.match(reassigned.liveError.value, /已改派/)
  assert.doesNotMatch(reassigned.liveError.value, /GONE/)

  const ownerChanged = createHarness({
    replies: [
      ok(makeAppointment({ version: 0 })),
      ok(makeRole('staff', 1, 'b')),
      ok(makeAppointment({ version: 0 })),
    ],
  })
  const oGate = delayed({ tempFiles: [{ tempFilePath: 'wxfile://tmp/owner.jpg' }] })
  ownerChanged.setMediaHandler(oGate.handler)
  ownerChanged.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await ownerChanged.show()
  ownerChanged.liveEditNote('旧账号草稿')
  const oCap = ownerChanged.liveCapturePhoto()
  await oGate.started
  ownerChanged.hide()
  ownerChanged.profileRef.value = { user_no: 'other-owner' }
  oGate.release()
  await oCap
  await ownerChanged.show()
  assert.equal(ownerChanged.liveNote.value, '')
  assert.equal(ownerChanged.livePhoto.value, '')

  const unloadedNative = createHarness({
    replies: [ok(makeAppointment({ version: 0 }))],
  })
  const uGate = delayed({ latitude: 31.2, longitude: 121.4 })
  unloadedNative.setLocationHandler(uGate.handler)
  unloadedNative.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await unloadedNative.show()
  unloadedNative.liveEditNote('卸载前草稿')
  const uLoc = unloadedNative.liveLocate()
  await uGate.started
  unloadedNative.unload()
  uGate.release()
  assert.equal(await uLoc, false)
  assert.equal(unloadedNative.liveLocation.value, null)
  assert.equal(unloadedNative.liveNote.value, '')
})

test('contact recording and absence reporting require confirmation, send exact targets, and reload cleanly', async () => {
  const confirmedRow = (version, overrides = {}) => makeAppointment({
    version,
    arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: REPORT_AT, blocked: false, ...overrides },
  })
  const h = createHarness({
    replies: [
      ok(confirmedRow(0)),
      ok(makeReceipt('scheduled', 'confirmed', 1)),
      ok(makeRole()),
      ok(confirmedRow(1)),
      ok(makeReceipt('scheduled', 'confirmed', 2)),
      ok(makeRole()),
      ok(confirmedRow(2, { blocked: true })),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  assert.equal(h.liveOpenContactConfirm('invalid'), false)
  assert.equal(h.liveOpenContactConfirm('unreachable'), true)
  assert.equal(h.posts().length, 0)
  assert.equal(await h.liveConfirmAction(), true)
  assert.equal(h.paths().at(-3), 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/contact')
  assert.equal(h.paths().at(-2), 'session/role')
  assert.deepEqual(plain(h.posts()[0].data), { version: 0, result: 'unreachable' })
  assert.match(h.liveNotice.value, /未联系上/)

  assert.equal(h.liveOpenAbsenceConfirm(), true)
  assert.equal(await h.liveConfirmAction(), true)
  assert.equal(h.paths().at(-3), 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/absence')
  assert.equal(h.paths().at(-2), 'session/role')
  assert.deepEqual(plain(h.posts()[1].data), { version: 1 })
  assert.equal(h.livePhase.value, 'blocked')
  assert.equal(h.liveCanVerify.value, false)
  assert.equal(h.liveCanReportAbsence.value, false)
})

test('start verification preserves leading-zero code, never stores or exposes it, handles invalid_start_code, and returns to caller on success', async () => {
  const confirmed = makeAppointment({
    version: 2,
    arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false },
  })
  const h = createHarness({
    replies: [
      ok(confirmed),
      { statusCode: 422, data: { code: 'invalid_start_code', message: 'PRIVATE_RAW_ERR' } },
      ok(makeReceipt('in_service', 'started', 3)),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  // Reject incomplete or non-numeric codes.
  for (const bad of ['', '0011', '00a011', '1234567']) {
    h.liveEditCode(bad)
    assert.equal(h.liveOpenStartConfirm(), false)
    assert.ok(h.liveCodeError.value.length > 0)
  }

  // Wrong code: clears code immediately on submit, no raw leak, no navigation, allows retry.
  h.liveEditCode('000010')
  assert.equal(h.liveOpenStartConfirm(), true)
  assert.equal(JSON.stringify(h.liveConfirming.value).includes('000010'), false)
  assert.equal(await h.liveConfirmAction(), false)
  assert.equal(h.liveCode.value, '')
  assert.doesNotMatch(h.liveCodeError.value, /PRIVATE_RAW_ERR/)
  assert.equal(h.navCalls.length, 0)
  assert.equal(h.posts().length, 1)

  // Corrected leading-zero code verifies and returns to caller staff detail.
  h.liveEditCode(' 000011 ')
  assert.equal(h.liveCode.value, '000011')
  assert.equal(h.liveOpenStartConfirm(), true)
  assert.equal(await h.liveConfirmAction(), true)
  assert.deepEqual(plain(h.posts()[1].data), { version: 2, code: '000011' })
  assert.equal(h.liveCode.value, '')
  assert.equal(h.liveDetail.value, null)
  assert.equal(h.liveStartedSuccess.value, true)
  assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 1 }])
  assert.equal(h.writes.length, 0)

  // Solo page stack falls back to redirectTo clean detail URL with zero private data.
  const solo = createHarness({
    pages: [{ route: 'pages/staff/arrival', options: { no: ORDER_NO, attempt: ATTEMPT_NO } }],
    replies: [ok(confirmed), ok(makeReceipt('in_service', 'started', 3))],
  })
  solo.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await solo.show()
  solo.liveEditCode('000011')
  solo.liveOpenStartConfirm()
  assert.equal(await solo.liveConfirmAction(), true)
  assert.deepEqual(solo.navCalls, [
    { method: 'redirectTo', url: '/pages/staff/detail?kind=appointment&no=' + ORDER_NO + '&attempt=' + ATTEMPT_NO },
  ])
})

test('409 conflict, confirmation_required, network uncertainty, response drift, and late responses fail closed', async () => {
  const confirmed = version => makeAppointment({
    version,
    arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: null, blocked: false },
  })

  // 409 conflict -> reloads fresh version, no raw leak, no auto-retry.
  const conflict = createHarness({
    replies: [
      ok(confirmed(1)),
      { statusCode: 409, data: { code: 'version_conflict', message: 'RAW_CONFLICT' } },
      ok(makeRole('staff', 1, 'b')),
      ok(confirmed(2)),
    ],
  })
  conflict.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await conflict.show()
  conflict.liveOpenContactConfirm('reached')
  assert.equal(await conflict.liveConfirmAction(), false)
  assert.equal(conflict.posts().length, 1)
  assert.doesNotMatch(conflict.liveNotice.value, /RAW_CONFLICT/)
  assert.equal(conflict.liveNotice.value, '服务安排已变化，本次操作未生效，请核对最新状态。')

  // Network error -> sets needsVerification until explicitly acknowledged.
  const netErr = createHarness({
    replies: [
      ok(confirmed(1)),
      Error('offline secret'),
      ok(makeRole('staff', 1, 'b')),
      ok(confirmed(1)),
    ],
  })
  netErr.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await netErr.show()
  netErr.liveOpenAbsenceConfirm()
  assert.equal(await netErr.liveConfirmAction(), false)
  assert.equal(netErr.posts().length, 1)
  assert.equal(netErr.liveNeedsVerification.value, true)
  assert.equal(netErr.liveCanReportAbsence.value, false)
  assert.doesNotMatch(netErr.liveNotice.value, /offline secret/)
  assert.equal(netErr.liveAcknowledgeVerification(), true)
  assert.equal(netErr.liveNeedsVerification.value, false)
  assert.equal(netErr.liveCanReportAbsence.value, true)

  // A failed reread cannot turn an uncertain write into a fresh action on retry.
  const reread = createHarness({
    replies: [
      ok(confirmed(1)), Error('offline write'),
      ok(makeRole()), Error('offline read'),
      ok(makeRole()), ok(confirmed(1)),
    ],
  })
  reread.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await reread.show()
  reread.liveOpenAbsenceConfirm()
  assert.equal(await reread.liveConfirmAction(), false)
  assert.equal(reread.liveCanRetry.value, true)
  assert.match(reread.liveError.value, /未自动重试/)
  await reread.liveReload()
  assert.equal(reread.liveNeedsVerification.value, true)
  assert.equal(reread.liveCanReportAbsence.value, false)
  assert.equal(reread.posts().length, 1)
  assert.equal(reread.liveAcknowledgeVerification(), true)
  assert.equal(reread.liveCanReportAbsence.value, true)

  const away = delayed(Error('offline'))
  const resumed = createHarness({
    replies: [ok(confirmed(1)), away.handler, ok(makeRole()), ok(confirmed(1))],
  })
  resumed.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await resumed.show()
  resumed.liveOpenAbsenceConfirm()
  const sending = resumed.liveConfirmAction()
  await away.started
  resumed.hide()
  const showing = resumed.show()
  assert.equal(resumed.liveCanReportAbsence.value, false)
  away.release()
  assert.equal(await sending, false)
  await showing
  assert.equal(resumed.liveNeedsVerification.value, true)
  assert.equal(resumed.liveCanReportAbsence.value, false)
  assert.equal(resumed.liveAcknowledgeVerification(), true)
  assert.equal(resumed.liveCanReportAbsence.value, true)
  assert.equal(resumed.posts().length, 1)

  // Response drift after receipt -> sets needsVerification.
  const drift = createHarness({
    replies: [
      ok(confirmed(1)),
      ok(makeReceipt('scheduled', 'confirmed', 2)),
      ok(makeRole('staff', 1, 'b')),
      ok(confirmed(3)),
    ],
  })
  drift.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await drift.show()
  drift.liveOpenContactConfirm('reached')
  assert.equal(await drift.liveConfirmAction(), true)
  assert.equal(drift.liveNeedsVerification.value, true)

  // Late start response after hide / owner change / app switch / config disable never navigates.
  for (const invalidate of [
    m => m.hide(),
    m => m.unload(),
    m => { m.profileRef.value = { user_no: 'other-user' } },
    m => { m.app.value = 'otherApp'; m.renewalRef.value += 1 },
    m => { m.configRef.value = 'disabled' },
    m => { m.renewalRef.value += 1 },
  ]) {
    const gate = delayed(ok(makeReceipt('in_service', 'started', 3)))
    const late = createHarness({ replies: [ok(confirmed(2)), gate.handler] })
    late.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await late.show()
    late.liveEditCode('000011')
    late.liveOpenStartConfirm()
    const submitting = late.liveConfirmAction()
    await gate.started
    invalidate(late)
    gate.release()
    assert.equal(await submitting, false)
    assert.equal(late.liveStartedSuccess.value, false)
    assert.equal(late.navCalls.length, 0)
    assert.equal(late.liveDetail.value, null)
  }

  // 404 on write clears private data cleanly.
  const missing = createHarness({
    replies: [ok(confirmed(2)), { statusCode: 404, data: { message: 'RAW_404' } }],
  })
  missing.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await missing.show()
  missing.liveOpenContactConfirm('reached')
  assert.equal(await missing.liveConfirmAction(), false)
  assert.equal(missing.liveDetail.value, null)
  assert.equal(missing.liveTerminalError.value.kind, 'empty')
  assert.doesNotMatch(missing.liveError.value, /RAW_404/)
})

test('preview remains intact while live files stay strictly isolated', () => {
  const preview = stripConditional(readFileSync(new URL('../' + ARRIVAL_PAGE, import.meta.url), 'utf8'), true)
  const livePage = stripConditional(readFileSync(new URL('../' + ARRIVAL_PAGE, import.meta.url), 'utf8'), false)
  const liveComp = readFileSync(new URL('../' + LIVE_COMPONENT, import.meta.url), 'utf8')
  const liveLogic = readFileSync(new URL('../' + LIVE_LOGIC, import.meta.url), 'utf8')
  const liveAll = livePage + '\n' + liveComp + '\n' + liveLogic

  for (const token of ['useStaffOrder', 'ArrivalSecond', 'custom-staff-lab']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /useLiveArrival|live-arrival|LiveArrival|useStaffScope/)

  for (const token of [
    'useStaffScope',
    'readStaffAppointment',
    'checkInStaffAppointment',
    'recordStaffContact',
    'reportStaffAbsence',
    'startStaffAppointment',
    'LiveArrival',
  ]) {
    assert.ok(liveAll.includes(token), token)
  }
  assert.doesNotMatch(
    liveAll,
    /useStaffOrder|ArrivalSecond|custom-staff-lab|store\/(?:local|staff)|\/mock\/|setStorage|getStorage|removeStorage|console\.|requestAppointmentStartCode|asBuyer|requestForUser|开发预览/,
  )
  assert.doesNotMatch(
    liveComp,
    /@\/(?:store|mock|request)\/|uni\.(?:request|navigateTo|redirectTo|switchTab|reLaunch|getLocation|chooseMedia|setStorage|getStorage)\b|latitude|longitude/,
  )
})
