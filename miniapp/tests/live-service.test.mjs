import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { runInNewContext } from 'node:vm'
import { localTime } from '../utils/format.js'
import { staffMoney } from '../utils/staff-display.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const SERVICE_PAGE = 'pages/staff/service.vue'
const LIVE_COMPONENT = 'pages/staff/components/live_service.vue'
const LIVE_LOGIC = 'pages/staff/live-service.js'
const LIVE_SCOPE = 'pages/staff/live-scope.js'

const ORDER_NO = '000012345678'
const ATTEMPT_NO = '000000000007'
const OTHER_ORDER_NO = '261229000999'
const OTHER_ATTEMPT_NO = '261229000888'
const SEG_1 = '261230000101'
const SEG_2 = '261230000202'

const BASE_NOW_MS = Date.parse('2026-12-30T02:00:00.000Z')
const START_AT = '2026-12-30T01:00:00.000Z'
const STARTED_AT = '2026-12-30T01:05:00.000Z'
const EXPECTED_END = '2026-12-30T03:00:00.000Z'
const EXT_END_60 = '2026-12-30T04:00:00.000Z'
const EXT_END_30 = '2026-12-30T03:30:00.000Z'
const ARRIVED_AT = '2026-12-30T00:55:00.000Z'
const REPORT_AT = '2026-12-30T01:30:00.000Z'

const makeRole = (status = 1, digit = 'b', role = 'staff') => ({
  role,
  role_version: digit.repeat(64),
  status,
  can_enter: status === 1 || status === 4,
})

const makeAppointment = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 0,
  status: 'in_service',
  service: '全程陪诊',
  start_at: START_AT,
  area: '静安区',
  hospital: '示例中心医院',
  patient: '王小明',
  contact: { name: '李女士', phone: '13800001234' },
  address: '示例路 100 号 2 栋',
  arrival: { state: 'started', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: REPORT_AT, blocked: false },
  started_at: STARTED_AT,
  feedback_required: true,
  ...overrides,
})

const makePlan = (overrides = {}) => ({
  minutes: 60,
  unit_minutes: 30,
  unit_cents: 4500,
  units: 2,
  payable: 9000,
  start_at: EXPECTED_END,
  end_at: EXT_END_60,
  ...overrides,
})

const makeOvertime = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 0,
  expected_end: EXPECTED_END,
  from: null,
  approved: false,
  plan: null,
  confirmation: null,
  segments: [],
  ...overrides,
})

const makePreview = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 0,
  plan: makePlan(),
  confirmation: 'c'.repeat(64),
  ...overrides,
})

const makeSegment = (overrides = {}) => ({
  segment_number: SEG_1,
  segment_version: 0,
  status: 'scheduled',
  minutes: 30,
  start_at: EXPECTED_END,
  end_at: EXT_END_30,
  started_at: null,
  ended_at: null,
  partial: false,
  ...overrides,
})

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp(
      '^[ \\t]*(?://|<!--|/\\*) #' +
        remove +
        ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$',
      'gm',
    ),
    '',
  )
}

function stripModuleSyntax(code) {
  return code
    .replace(/^[ \t]*import\s+(?:type\s+)?[\s\S]*?\s+from\s+['"][^'"]+['"][ \t]*;?[ \t]*$/gm, '')
    .replace(/^[ \t]*import\s+['"][^'"]+['"][ \t]*;?[ \t]*$/gm, '')
    .replace(/^[ \t]*export\s+\{[\s\S]*?\}(?:\s+from\s+['"][^'"]+['"])?[ \t]*;?[ \t]*$/gm, '')
    .replace(/^[ \t]*export\s+(?=(?:async\s+)?(?:function|const|let|var|class)\b)/gm, '')
}

function evaluateModule(file, context, names) {
  const text = stripModuleSyntax(source(file, false))
  return runInNewContext(text + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const code = stripModuleSyntax(source(file, false).split('</script>')[0].replace('<script setup>', ''))
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function createReactivity() {
  let activeEffect = null
  const depsMap = new WeakMap()
  const rawToProxy = new WeakMap()
  const proxySet = new WeakSet()

  function track(target, key) {
    if (!activeEffect) return
    let keyMap = depsMap.get(target)
    if (!keyMap) {
      keyMap = new Map()
      depsMap.set(target, keyMap)
    }
    let deps = keyMap.get(key)
    if (!deps) {
      deps = new Set()
      keyMap.set(key, deps)
    }
    deps.add(activeEffect)
  }

  function trigger(target, key) {
    const keyMap = depsMap.get(target)
    if (!keyMap) return
    const deps = keyMap.get(key)
    if (!deps) return
    for (const effect of Array.from(deps)) effect()
  }

  function toReactive(value) {
    if (value === null || typeof value !== 'object') return value
    if (proxySet.has(value) || Object.isFrozen(value)) return value
    if (rawToProxy.has(value)) return rawToProxy.get(value)
    const proxy = new Proxy(value, {
      get(target, key, receiver) {
        track(target, key)
        const res = Reflect.get(target, key, receiver)
        return toReactive(res)
      },
      set(target, key, nextVal, receiver) {
        const prev = target[key]
        const ok = Reflect.set(target, key, nextVal, receiver)
        if (!Object.is(prev, nextVal)) trigger(target, key)
        return ok
      },
    })
    rawToProxy.set(value, proxy)
    proxySet.add(proxy)
    return proxy
  }

  function makeRef(initial, shallow) {
    const box = { _value: shallow ? initial : toReactive(initial) }
    Object.defineProperty(box, 'value', {
      enumerable: true,
      configurable: true,
      get() {
        track(box, 'value')
        return box._value
      },
      set(nextVal) {
        const resolved = shallow ? nextVal : toReactive(nextVal)
        if (!Object.is(box._value, resolved)) {
          box._value = resolved
          trigger(box, 'value')
        }
      },
    })
    return box
  }

  function upgradeRef(existing) {
    if (Object.getOwnPropertyDescriptor(existing, 'value')?.get) return existing
    let current = existing.value
    Object.defineProperty(existing, 'value', {
      enumerable: true,
      configurable: true,
      get() {
        track(existing, 'value')
        return current
      },
      set(nextVal) {
        if (!Object.is(current, nextVal)) {
          current = nextVal
          trigger(existing, 'value')
        }
      },
    })
    return existing
  }

  function computed(getter) {
    let dirty = true
    let cached
    const box = {}
    const runner = () => {
      dirty = true
      trigger(box, 'value')
    }
    Object.defineProperty(box, 'value', {
      enumerable: true,
      get() {
        if (dirty) {
          const prevEffect = activeEffect
          activeEffect = runner
          try {
            cached = getter()
          } finally {
            activeEffect = prevEffect
          }
          dirty = false
        }
        track(box, 'value')
        return cached
      },
    })
    return box
  }

  function readSource(src) {
    if (typeof src === 'function') return src()
    if (Array.isArray(src)) return src.map(readSource)
    return src?.value
  }

  function watch(src, cb) {
    let oldVal
    let initialized = false
    const runner = () => {
      const nextVal = readSource(src)
      if (!initialized) {
        initialized = true
        oldVal = nextVal
        return
      }
      const changed = Array.isArray(nextVal) && Array.isArray(oldVal)
        ? nextVal.length !== oldVal.length || nextVal.some((v, i) => !Object.is(v, oldVal[i]))
        : !Object.is(nextVal, oldVal)
      if (changed) {
        const prev = oldVal
        oldVal = nextVal
        cb(nextVal, prev)
      }
    }
    const prevEffect = activeEffect
    activeEffect = runner
    try {
      runner()
    } finally {
      activeEffect = prevEffect
    }
    return () => {}
  }

  return {
    ref: value => makeRef(value, false),
    shallowRef: value => makeRef(value, true),
    computed,
    watch,
    upgradeRef,
  }
}

const ALL_EXPOSED = [
  'quickMinutes', 'interruptReasons', 'ready', 'loading', 'busy', 'error',
  'invalidQuery', 'terminalError', 'ineligibleState', 'submittedOutcome',
  'isAuthDenied', 'canRetry', 'appointment', 'overtime', 'overtimeUnavailable', 'resting',
  'elapsedText', 'activeSegment', 'activeSegmentElapsedText',
  'hasActiveSegment', 'hasScheduledSegment', 'nextEnterableSegmentNo',
  'isPastExpectedEnd', 'isEarlyComplete', 'overtimePhase',
  'minutesInput', 'preview', 'overtimeFormError',
  'feedbackText', 'feedbackPhoto', 'feedbackError', 'pickingPhoto',
  'photoSupported', 'canChoosePhoto', 'canEditFeedback',
  'canComposeOvertime', 'canProposeOvertime', 'canAgreeOvertime',
  'canDeclineOvertime', 'canControlSegment', 'completeBlockReason',
  'canComplete', 'canInterrupt', 'notice', 'noticeTone',
  'needsVerification', 'verificationMessage', 'pendingConfirm',
  'interruptReason', 'panelError', 'previewing', 'submitting', 'reloading',
  'setQuickMinutes', 'editMinutes', 'requestOvertimePreview',
  'openProposeOvertime', 'openAgreeOvertime', 'openDeclineOvertime',
  'openSegmentAction', 'openInterrupt', 'openComplete',
  'pickInterruptReason', 'editInterruptReason', 'cancelConfirm',
  'confirmPendingAction', 'editFeedbackText', 'chooseFeedbackPhoto',
  'removeFeedbackPhoto', 'previewFeedbackPhoto', 'acknowledgeVerification',
  'reload', 'goBack',
].join(', ')

function createHarness({
  replies = [],
  roleStatus = 1,
  roleKind = 'staff',
  includeRoleReply = true,
  owner = 'staff-user-1',
  pages = [{ route: 'pages/staff/home' }, { route: 'pages/staff/detail' }, { route: 'pages/staff/service' }],
  nowMs = BASE_NOW_MS,
  appearance = 'A',
  chooseMediaImpl = undefined,
  supportsChooseMedia = true,
  checkAppAccessImpl = async () => {},
} = {}) {
  const rx = createReactivity()
  const initialReplies = includeRoleReply ? [ok(makeRole(roleStatus, 'b', roleKind)), ...replies] : [...replies]
  const rt = accountRuntime(
    'staff-orders',
    'readStaffAppointment, submitStaffCompletion',
    initialReplies,
    credential(owner),
  )
  rt.profile.value = { user_no: owner }
  rx.upgradeRef(rt.signedIn)
  rx.upgradeRef(rt.profile)
  rx.upgradeRef(rt.unverifiedRenewals)
  rx.upgradeRef(rt.configurationStatus)

  // Share the single session/request runtime between staff-orders and staff-overtime wrappers.
  const { nonNegativeInt, positiveInt, parseTimestamp } = evaluateModule(
    'request/account-page.js',
    {
      demoMode: false,
      isSessionAppCurrent: rt.isSessionAppCurrent,
      profile: rt.profile,
      requestForUser: rt.requestForUser,
      signedIn: rt.signedIn,
      configurationStatus: rt.configurationStatus,
    },
    'nonNegativeInt, positiveInt, parseTimestamp',
  )
  const { quantity, validTime, planKeys, readPlan } = evaluateModule(
    'request/overtime-plan.js',
    { positiveInt, parseTimestamp },
    'quantity, validTime, planKeys, readPlan',
  )
  const sharedOt = evaluateModule(
    'request/staff-overtime.js',
    {
      requestForStaff: rt.requestForStaff,
      nonEmptyText: v => typeof v === 'string' && v.trim().length > 0,
      nonNegativeInt,
      parseTimestamp,
      quantity,
      validTime,
      planKeys,
      readPlan,
    },
    'readStaffOvertime, previewStaffOvertime, proposeStaffOvertime, respondStaffOvertime, updateStaffSegment, interruptStaffService',
  )

  rt.uni.uploadFile = async options => {
    const response = await rt.uni.request({ ...options, method: 'POST' })
    return { ...response, data: JSON.stringify(response.data) }
  }

  const RealDate = Date
  let clockMs = nowMs
  class FakeDate extends RealDate {
    constructor(...args) {
      if (args.length === 0) super(clockMs)
      else super(...args)
    }
    static now() { return clockMs }
    static parse(s) { return RealDate.parse(s) }
    static UTC(...args) { return RealDate.UTC(...args) }
  }

  let nextTimerId = 1
  const timers = new Map()
  const fakeSetInterval = (fn, delay) => {
    const id = nextTimerId++
    timers.set(id, { fn, delay })
    return id
  }
  const fakeClearInterval = id => {
    timers.delete(id)
  }

  const navCalls = []
  const toasts = []
  const previewCalls = []
  const navUni = {
    navigateBack: opts => {
      navCalls.push({ method: 'navigateBack', delta: opts?.delta })
      opts.success?.()
    },
    reLaunch: opts => {
      navCalls.push({ method: 'reLaunch', url: opts?.url })
      opts.success?.()
    },
    redirectTo: opts => navCalls.push({ method: 'redirectTo', url: opts?.url }),
    switchTab: opts => navCalls.push({ method: 'switchTab', url: opts?.url }),
    showToast: opts => toasts.push(opts?.title),
    previewImage: opts => previewCalls.push({ current: opts?.current, urls: Array.from(opts?.urls || []) }),
  }
  if (supportsChooseMedia) {
    navUni.chooseMedia = chooseMediaImpl || (async () => ({ tempFiles: [{ tempFilePath: 'wxfile://tmp/feedback.jpg' }] }))
  }

  let onLoadHandler = null
  let onShowHandler = null
  let onHideHandler = null
  let onUnloadHandler = null
  let onBeforeUnmountHandler = null

  const scopeCtx = {
    ref: rx.ref,
    watch: rx.watch,
    onShow: fn => { onShowHandler = fn },
    onHide: fn => { onHideHandler = fn },
    onUnload: fn => { onUnloadHandler = fn },
    configurationStatus: rt.configurationStatus,
    currentStaffRole: rt.currentStaffRole,
    isSessionAppCurrent: rt.isSessionAppCurrent,
    profile: rt.profile,
    readProfile: rt.readProfile,
    readSessionRole: rt.readSessionRole,
    signedIn: rt.signedIn,
    unverifiedRenewals: rt.unverifiedRenewals,
    checkAppAccess: checkAppAccessImpl,
  }
  const { useStaffScope } = evaluateModule(LIVE_SCOPE, scopeCtx, 'useStaffScope')

  const baseCtx = {
    ref: rx.ref,
    shallowRef: rx.shallowRef,
    computed: rx.computed,
    watch: rx.watch,
    onLoad: fn => { onLoadHandler = fn },
    onBeforeUnmount: fn => { onBeforeUnmountHandler = fn },
    configurationStatus: rt.configurationStatus,
    currentStaffRole: rt.currentStaffRole,
    isSessionAppCurrent: rt.isSessionAppCurrent,
    profile: rt.profile,
    signedIn: rt.signedIn,
    useStaffScope,
    readStaffAppointment: rt.readStaffAppointment,
    submitStaffCompletion: rt.submitStaffCompletion,
    readStaffOvertime: sharedOt.readStaffOvertime,
    previewStaffOvertime: sharedOt.previewStaffOvertime,
    proposeStaffOvertime: sharedOt.proposeStaffOvertime,
    respondStaffOvertime: sharedOt.respondStaffOvertime,
    updateStaffSegment: sharedOt.updateStaffSegment,
    interruptStaffService: sharedOt.interruptStaffService,
    nonNegativeInt,
    positiveInt,
    parseTimestamp,
    quantity,
    planKeys,
    localTime,
    staffMoney,
    uni: navUni,
    getCurrentPages: () => pages,
    Date: FakeDate,
    setInterval: fakeSetInterval,
    clearInterval: fakeClearInterval,
    secondAppearance: rx.ref(appearance === 'B'),
    thirdAppearance: rx.ref(appearance === 'C'),
  }

  const { useLiveStaffService } = evaluateModule(LIVE_LOGIC, baseCtx, 'useLiveStaffService, INTERRUPT_REASONS')
  const vm = evaluateVue(SERVICE_PAGE, { ...baseCtx, useLiveStaffService }, ALL_EXPOSED)

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...rt,
    ...vm,
    navCalls,
    toasts,
    previewCalls,
    activeTimerCount: () => timers.size,
    advanceMs(ms) {
      clockMs += ms
      for (const entry of Array.from(timers.values())) entry.fn()
    },
    setClockMs(ms) { clockMs = ms },
    loadQuery(query) { onLoadHandler?.(query) },
    show() { return onShowHandler?.() },
    hide() { onHideHandler?.() },
    // A real page unload runs the page hook first, then unmounts the component.
    unload() {
      onUnloadHandler?.()
      onBeforeUnmountHandler?.()
    },
    paths: () => rt.calls.map(pathOf),
    gets: () => rt.calls.filter(c => c.method === 'GET'),
    posts: () => rt.calls.filter(c => c.method === 'POST'),
    businessCalls: () => rt.calls.filter(c => !pathOf(c).startsWith('session/role')),
    postTo: suffix => rt.calls.filter(c => c.method === 'POST' && pathOf(c).endsWith(suffix)),
    pushReply: reply => { initialReplies.push(reply) },
  }
}

test('exact {no, attempt} query validation supports leading zeros, version 0, and A/B/C appearances without leaking confirmation', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    const h = createHarness({
      appearance,
      replies: [ok(makeAppointment({ version: 0 })), ok(makeOvertime({ version: 0, confirmation: null }))],
    })
    // Computed gates evaluated BEFORE onShow start false
    assert.equal(h.ready.value, false)
    assert.equal(h.canComposeOvertime.value, false)
    assert.equal(h.canComplete.value, false)
    assert.equal(h.canInterrupt.value, false)

    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.invalidQuery.value, false)
    assert.equal(h.ready.value, true)
    assert.equal(h.canComposeOvertime.value, true)
    assert.equal(h.canComplete.value, true)
    assert.equal(h.canInterrupt.value, true)
    assert.equal(h.appointment.value.number, ORDER_NO)
    assert.equal(h.appointment.value.attemptNo, ATTEMPT_NO)
    assert.equal('confirmation' in h.overtime.value, false)
    assert.equal(h.paths()[1], 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO)
    assert.equal(h.paths()[2], 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/overtime')
    assert.equal(h.writes.length, 0)
    h.hide()
    assert.equal(h.activeTimerCount(), 0)
  }

  const badQueries = [
    undefined,
    {},
    { no: ORDER_NO },
    { attempt: ATTEMPT_NO },
    { no: ORDER_NO, attempt: ATTEMPT_NO, version: '0' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, kind: 'appointment' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, phone: '13800001234' },
    { no: '12345678', attempt: ATTEMPT_NO },
    { no: Number('123456789012'), attempt: ATTEMPT_NO },
    { no: ORDER_NO, attempt: '00000000000a' },
  ]
  for (const query of badQueries) {
    const h = createHarness({ replies: [] })
    h.loadQuery(query)
    await h.show()
    assert.equal(h.invalidQuery.value, true)
    assert.equal(h.ready.value, false)
    assert.equal(h.appointment.value, null)
    assert.equal(h.overtime.value, null)
    assert.equal(h.businessCalls().length, 0)
    assert.equal(h.canRetry.value, false)
    h.hide()
  }
})

test('access statuses 1 and 4 are allowed while ineligible roles fail closed with canRetry false', async () => {
  const resting = createHarness({
    roleStatus: 4,
    replies: [ok(makeAppointment({ version: 2 })), ok(makeOvertime({ version: 2 }))],
  })
  resting.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await resting.show()
  assert.equal(resting.ready.value, true)
  assert.equal(resting.resting.value, true)
  assert.equal(resting.canComplete.value, true)
  resting.hide()

  for (const [roleKind, status] of [['user', 1], ['staff', 0], ['staff', 2], ['staff', 3]]) {
    const h = createHarness({ roleKind, roleStatus: status, replies: [] })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, false)
    assert.equal(h.isAuthDenied.value, true)
    assert.equal(h.canRetry.value, false)
    assert.equal(h.businessCalls().length, 0)
  }
})

test('non-in_service appointments, identifier/version mismatches, and 404 fail closed without calling overtime or leaking errors', async () => {
  for (const status of ['pending_confirmation', 'scheduled']) {
    const h = createHarness({
      replies: [ok(makeAppointment({ status, started_at: null, arrival: null }))],
    })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, false)
    assert.equal(h.ineligibleState.value.status, status)
    assert.equal(h.appointment.value, null)
    assert.equal(h.overtime.value, null)
    assert.equal(h.businessCalls().length, 1)
    assert.equal(h.canRetry.value, true)
  }

  for (const badReply of [
    ok(makeAppointment({ number: OTHER_ORDER_NO })),
    ok(makeAppointment({ attempt_no: OTHER_ATTEMPT_NO })),
    { statusCode: 404, data: { message: 'RAW_SECRET_404' } },
  ]) {
    const h = createHarness({ replies: [badReply] })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, false)
    assert.equal(h.appointment.value, null)
    assert.doesNotMatch(h.error.value, /RAW_SECRET_404/)
  }

  const versionMismatch = createHarness({
    replies: [ok(makeAppointment({ version: 2 })), ok(makeOvertime({ version: 3 }))],
  })
  versionMismatch.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await versionMismatch.show()
  assert.equal(versionMismatch.ready.value, false)
  assert.equal(versionMismatch.appointment.value, null)
  assert.equal(versionMismatch.overtime.value, null)
})

test('live base clock ticks HH:MM:SS without calling endpoints or auto-completing and stops on hide/unload', async () => {
  const h = createHarness({
    nowMs: Date.parse(STARTED_AT) + 65_000,
    replies: [ok(makeAppointment()), ok(makeOvertime())],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  assert.equal(h.elapsedText.value, '00:01:05')
  assert.equal(h.isEarlyComplete.value, true)
  assert.equal(h.isPastExpectedEnd.value, false)
  assert.equal(h.activeTimerCount(), 1)
  const callsBefore = h.calls.length

  h.advanceMs(Date.parse(EXPECTED_END) - (Date.parse(STARTED_AT) + 65_000) + 2000)
  assert.equal(h.isEarlyComplete.value, false)
  assert.equal(h.isPastExpectedEnd.value, true)
  assert.equal(h.calls.length, callsBefore)
  assert.equal(h.submittedOutcome.value, null)

  h.hide()
  assert.equal(h.activeTimerCount(), 0)
  assert.equal(h.appointment.value, null)
  assert.equal(h.overtime.value, null)
})

test('overtime preview validates input, retains raw proof unproxied, proposes after confirm, blocks complete while waiting, and withdraws', async () => {
  const workerOffer = makeOvertime({ version: 1, from: 'worker', approved: false, plan: makePlan(), confirmation: 'd'.repeat(64) })
  const withdrawn = makeOvertime({ version: 2 })
  const h = createHarness({
    replies: [
      ok(makeAppointment({ version: 0 })), ok(makeOvertime({ version: 0 })),
      ok(makePreview({ version: 0, confirmation: 'e'.repeat(64) })),
      ok(makePreview({ version: 0, confirmation: 'f'.repeat(64) })),
      ok(workerOffer),
      ok(makeRole(1)), ok(makeAppointment({ version: 1 })), ok(workerOffer),
      ok(withdrawn),
      ok(makeRole(1)), ok(makeAppointment({ version: 2 })), ok(withdrawn),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  for (const bad of ['', '0', '-10', '30.5', '030', 'abc']) {
    h.minutesInput.value = bad
    assert.equal(await h.requestOvertimePreview(), false)
    assert.ok(h.overtimeFormError.value.length > 0)
  }
  assert.equal(h.postTo('/overtime/preview').length, 0)

  // 31 min rounds to 60 min / 2 units
  h.minutesInput.value = '31'
  assert.equal(await h.requestOvertimePreview(), true)
  assert.equal(h.preview.value.rounded, true)
  assert.equal(h.preview.value.plan.minutes, 60)
  assert.equal(h.preview.value.plan.payableText, staffMoney(9000))
  assert.equal('confirmation' in h.preview.value, false)

  // Input change clears preview & pending confirm
  assert.equal(h.openProposeOvertime(), true)
  h.minutesInput.value = '45'
  assert.equal(h.preview.value, null)
  assert.equal(h.pendingConfirm.value, null)
  assert.equal(h.postTo('/overtime/proposal').length, 0)

  // Re-preview and explicitly confirm proposal
  assert.equal(await h.requestOvertimePreview(), true)
  assert.equal(h.openProposeOvertime(), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.deepEqual(plain(h.postTo('/overtime/proposal')[0].data), {
    version: 0,
    minutes: 60,
    payable: 9000,
    confirmation: 'f'.repeat(64),
  })
  assert.equal(h.overtimePhase.value, 'worker_waiting')
  assert.equal(h.canAgreeOvertime.value, false)
  assert.equal(h.canComplete.value, false)
  assert.equal(h.noticeTone.value, 'success')

  // Explicitly withdraw worker proposal
  assert.equal(h.openDeclineOvertime(), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.deepEqual(plain(h.postTo('/overtime/response')[0].data), {
    version: 1,
    minutes: 60,
    payable: 9000,
    confirmation: 'd'.repeat(64),
    decision: 'decline',
  })
  assert.equal(h.overtimePhase.value, 'idle')
  assert.equal(h.canComplete.value, true)
})

test('buyer overtime proposal supports explicit agree -> approved (waiting payment, cannot re-agree) -> abandon', async () => {
  const buyerOffer = makeOvertime({ version: 2, from: 'buyer', approved: false, plan: makePlan(), confirmation: '1'.repeat(64) })
  const approved = makeOvertime({ version: 3, from: 'buyer', approved: true, plan: makePlan(), confirmation: '2'.repeat(64) })
  const cancelled = makeOvertime({ version: 4 })
  const h = createHarness({
    replies: [
      ok(makeAppointment({ version: 2 })), ok(buyerOffer),
      ok(approved),
      ok(makeRole(1)), ok(makeAppointment({ version: 3 })), ok(approved),
      ok(cancelled),
      ok(makeRole(1)), ok(makeAppointment({ version: 4 })), ok(cancelled),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  assert.equal(h.overtimePhase.value, 'buyer_proposal')
  assert.equal(h.canAgreeOvertime.value, true)
  assert.equal(h.canDeclineOvertime.value, true)
  assert.equal(h.canComplete.value, false)

  assert.equal(h.openAgreeOvertime(), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.equal(h.overtimePhase.value, 'approved')
  assert.equal(h.canAgreeOvertime.value, false)
  assert.equal(h.openAgreeOvertime(), false)
  assert.match(h.notice.value, /补款/)

  assert.equal(h.openDeclineOvertime(), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.equal(h.overtimePhase.value, 'idle')
})

test('paid overtime segments enforce sequential enter then finish with exact versions and block complete while active', async () => {
  const seg1 = makeSegment({ segment_number: SEG_1, segment_version: 0, start_at: EXPECTED_END, end_at: EXT_END_30 })
  const seg2 = makeSegment({ segment_number: SEG_2, segment_version: 0, start_at: EXT_END_30, end_at: EXT_END_60 })
  const baseOt = makeOvertime({ version: 3, expected_end: EXT_END_60, segments: [seg1, seg2] })
  const seg1Running = makeOvertime({
    version: 4,
    expected_end: EXT_END_60,
    segments: [{ ...seg1, segment_version: 1, status: 'in_service', started_at: EXPECTED_END }, seg2],
  })
  const seg1Finished = makeOvertime({
    version: 5,
    expected_end: EXT_END_60,
    segments: [{ ...seg1, segment_version: 2, status: 'pending_completion', started_at: EXPECTED_END, ended_at: EXT_END_30, partial: true }, seg2],
  })

  const h = createHarness({
    replies: [
      ok(makeAppointment({ version: 3 })), ok(baseOt),
      ok(seg1Running),
      ok(makeRole(1)), ok(makeAppointment({ version: 4 })), ok(seg1Running),
      ok(seg1Finished),
      ok(makeRole(1)), ok(makeAppointment({ version: 5 })), ok(seg1Finished),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  assert.equal(h.nextEnterableSegmentNo.value, SEG_1)
  assert.equal(h.openSegmentAction(SEG_2, 'enter'), false)
  assert.equal(h.openSegmentAction(SEG_1, 'finish'), false)

  assert.equal(h.openSegmentAction(SEG_1, 'enter'), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.deepEqual(plain(h.postTo('/supplements/' + SEG_1 + '/enter')[0].data), { version: 3, segment_version: 0 })
  assert.equal(h.hasActiveSegment.value, true)
  assert.equal(h.canComplete.value, false)
  assert.equal(h.openSegmentAction(SEG_2, 'enter'), false)

  assert.equal(h.openSegmentAction(SEG_1, 'finish'), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.deepEqual(plain(h.postTo('/supplements/' + SEG_1 + '/finish')[0].data), { version: 4, segment_version: 1 })
  assert.equal(h.hasActiveSegment.value, false)
  assert.equal(h.canComplete.value, true)
  assert.equal(h.overtime.value.segments[0].partial, true)
  assert.equal(h.nextEnterableSegmentNo.value, SEG_2)
})

test('interruption validates reason, works during active segment, clears private data, distinguishes waiting confirmation, and navigates back', async () => {
  const segRunning = makeSegment({ segment_number: SEG_1, segment_version: 1, status: 'in_service', started_at: EXPECTED_END })
  const h = createHarness({
    replies: [
      ok(makeAppointment({ version: 4 })),
      ok(makeOvertime({ version: 4, expected_end: EXT_END_30, segments: [segRunning] })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 5, status: 'pending_completion', state: 'interrupted' }),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  assert.equal(h.canInterrupt.value, true)
  assert.equal(h.openInterrupt(), true)
  h.editInterruptReason('   ')
  assert.equal(await h.confirmPendingAction(), false)
  assert.ok(h.panelError.value.length > 0)

  h.editInterruptReason('a\0b')
  assert.equal(await h.confirmPendingAction(), false)
  assert.ok(h.panelError.value.length > 0)

  h.editInterruptReason('因'.repeat(301))
  assert.equal(await h.confirmPendingAction(), false)
  assert.ok(h.panelError.value.length > 0)

  const exact300 = '因'.repeat(300)
  h.editInterruptReason(exact300)
  assert.equal(await h.confirmPendingAction(), true)
  assert.deepEqual(plain(h.postTo('/interrupt')[0].data), { version: 4, reason: exact300 })
  assert.equal(h.appointment.value, null)
  assert.equal(h.overtime.value, null)
  assert.equal(h.submittedOutcome.value.kind, 'interrupted')
  assert.match(h.submittedOutcome.value.title, /中断/)
  assert.match(h.submittedOutcome.value.description, /确认/)
  assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 2 }])
  assert.match(h.toasts.at(-1), /核实确认/)
})

test('completion enforces feedback_required, supports optional 1 user-chosen photo, handles unsupported/invalid/cancel/stale picker, and redirects when solo', async () => {
  // feedback_required=true with photo-only upload & no existing workbench
  const h = createHarness({
    pages: [{ route: 'pages/staff/service' }],
    replies: [
      ok(makeAppointment({ version: 0, feedback_required: true })),
      ok(makeOvertime({ version: 0 })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending_completion', state: 'submitted' }),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()

  assert.equal(h.openComplete(), false)
  assert.ok(h.feedbackError.value.length > 0)

  assert.equal(await h.chooseFeedbackPhoto(), true)
  assert.equal(h.feedbackPhoto.value, 'wxfile://tmp/feedback.jpg')
  assert.equal(h.previewFeedbackPhoto(), true)
  assert.equal(h.previewCalls.length, 1)

  assert.equal(h.openComplete(), true)
  assert.equal(await h.confirmPendingAction(), true)
  const uploadCall = h.postTo('/completion')[0]
  assert.equal(uploadCall.name, 'photos[]')
  assert.equal(uploadCall.filePath, 'wxfile://tmp/feedback.jpg')
  assert.deepEqual(JSON.parse(uploadCall.formData.payload), { version: 0, feedback: null })
  assert.equal(h.appointment.value, null)
  assert.equal(h.submittedOutcome.value.kind, 'completed')
  assert.match(h.submittedOutcome.value.title, /待下单人确认/)
  assert.deepEqual(h.navCalls, [{ method: 'reLaunch', url: '/pages/staff/home' }])
  assert.match(h.toasts.at(-1), /待下单人确认/)

  // feedback_required=false with empty feedback and unsupported chooseMedia
  const optional = createHarness({
    supportsChooseMedia: false,
    replies: [
      ok(makeAppointment({ version: 1, feedback_required: false })),
      ok(makeOvertime({ version: 1 })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 2, status: 'pending_completion', state: 'submitted' }),
    ],
  })
  optional.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await optional.show()
  assert.equal(optional.photoSupported.value, false)
  assert.equal(optional.canChoosePhoto.value, false)
  assert.equal(optional.openComplete(), true)
  assert.equal(await optional.confirmPendingAction(), true)
  assert.deepEqual(plain(optional.postTo('/completion')[0].data), { version: 1, feedback: null })

  // invalid photo path and cancelled picker
  const badPhoto = createHarness({
    chooseMediaImpl: async () => ({ tempFiles: [{ tempFilePath: 'https://evil.invalid/a.jpg' }] }),
    replies: [ok(makeAppointment()), ok(makeOvertime())],
  })
  badPhoto.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await badPhoto.show()
  assert.equal(await badPhoto.chooseFeedbackPhoto(), false)
  assert.equal(badPhoto.feedbackPhoto.value, '')
  assert.ok(badPhoto.feedbackError.value.length > 0)

  const cancelled = createHarness({
    chooseMediaImpl: async () => { throw { errMsg: 'chooseMedia:fail cancel' } },
    replies: [ok(makeAppointment()), ok(makeOvertime())],
  })
  cancelled.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await cancelled.show()
  assert.equal(await cancelled.chooseFeedbackPhoto(), false)
  assert.equal(cancelled.feedbackError.value, '')

  // stale picker resolution after hide must be discarded
  let resolvePicker
  const stalePick = createHarness({
    chooseMediaImpl: () => new Promise(resolve => { resolvePicker = resolve }),
    replies: [ok(makeAppointment()), ok(makeOvertime())],
  })
  stalePick.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await stalePick.show()
  const picking = stalePick.chooseFeedbackPhoto()
  stalePick.hide()
  resolvePicker({ tempFiles: [{ tempFilePath: 'wxfile://tmp/late.jpg' }] })
  assert.equal(await picking, false)
  assert.equal(stalePick.feedbackPhoto.value, '')
})

test('double-tap single write, conflicts, uncertain completion/interruption, and late responses after hide/session changes fail closed', async () => {
  // Double-tap completion sends only one write
  const gate = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending_completion', state: 'submitted' }))
  const dbl = createHarness({
    replies: [ok(makeAppointment({ version: 0, feedback_required: false })), ok(makeOvertime({ version: 0 })), gate.handler],
  })
  dbl.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await dbl.show()
  assert.equal(dbl.openComplete(), true)
  const p1 = dbl.confirmPendingAction()
  const p2 = dbl.confirmPendingAction()
  await gate.started
  assert.equal(dbl.postTo('/completion').length, 1)
  gate.release()
  assert.deepEqual(await Promise.all([p1, p2]), [true, false])

  // 409 conflict triggers reload and needsVerification without leaking raw server text
  const conflict = createHarness({
    replies: [
      ok(makeAppointment({ version: 1 })), ok(makeOvertime({ version: 1, from: 'buyer', approved: false, plan: makePlan(), confirmation: 'a'.repeat(64) })),
      { statusCode: 409, data: { code: 'version_conflict', message: 'PRIVATE_ERR_MSG' } },
      ok(makeRole(1)), ok(makeAppointment({ version: 2 })), ok(makeOvertime({ version: 2 })),
    ],
  })
  conflict.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await conflict.show()
  assert.equal(conflict.openAgreeOvertime(), true)
  await conflict.confirmPendingAction()
  assert.equal(conflict.needsVerification.value, true)
  assert.doesNotMatch(conflict.verificationMessage.value, /PRIVATE_ERR_MSG/)
  assert.equal(conflict.acknowledgeVerification(), true)
  assert.equal(conflict.needsVerification.value, false)

  // Uncertain completion where reload returns 404 must NOT claim success
  const unc404 = createHarness({
    replies: [
      ok(makeAppointment({ version: 0, feedback_required: false })), ok(makeOvertime({ version: 0 })),
      Error('network lost'),
      ok(makeRole(1)), { statusCode: 404, data: { message: 'gone' } },
    ],
  })
  unc404.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await unc404.show()
  assert.equal(unc404.openComplete(), true)
  await unc404.confirmPendingAction()
  assert.equal(unc404.submittedOutcome.value, null)
  assert.equal(unc404.navCalls.length, 0)
  assert.match(unc404.terminalError.value.title, /待核实/)

  // Late write after hide must not navigate or set submittedOutcome
  const lateWrite = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending_completion', state: 'submitted' }))
  const hHide = createHarness({
    replies: [ok(makeAppointment({ version: 0, feedback_required: false })), ok(makeOvertime({ version: 0 })), lateWrite.handler],
  })
  hHide.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await hHide.show()
  assert.equal(hHide.openComplete(), true)
  const writing = hHide.confirmPendingAction()
  await lateWrite.started
  hHide.hide()
  lateWrite.release()
  assert.equal(await writing, false)
  assert.equal(hHide.submittedOutcome.value, null)
  assert.equal(hHide.navCalls.length, 0)
  assert.equal(hHide.appointment.value, null)

  // Live reactive session sign-out wipes private data immediately
  const hAuth = createHarness({
    replies: [ok(makeAppointment()), ok(makeOvertime())],
  })
  hAuth.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await hAuth.show()
  assert.equal(hAuth.ready.value, true)
  hAuth.signedIn.value = false
  assert.equal(hAuth.ready.value, false)
  assert.equal(hAuth.appointment.value, null)
  assert.equal(hAuth.overtime.value, null)
  assert.equal(hAuth.isAuthDenied.value, true)
  assert.equal(hAuth.canRetry.value, false)
})

test('post-write reload failure and role/user/app drift block actions without claiming success', async () => {
  // Uncertain overtime write followed by offline reload saves retryable verification state
  const offlineReload = createHarness({
    replies: [
      ok(makeAppointment({ version: 0 })), ok(makeOvertime({ version: 0 })),
      ok(makePreview({ version: 0, confirmation: '9'.repeat(64) })),
      Error('offline write'),
      ok(makeRole(1)), Error('offline reload'),
    ],
  })
  offlineReload.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await offlineReload.show()
  offlineReload.minutesInput.value = '60'
  assert.equal(await offlineReload.requestOvertimePreview(), true)
  assert.equal(offlineReload.openProposeOvertime(), true)
  assert.equal(await offlineReload.confirmPendingAction(), true)
  assert.equal(offlineReload.ready.value, false)
  assert.equal(offlineReload.canRetry.value, true)
  assert.match(offlineReload.error.value, /请勿重复|重新加载/)

  // Late write discarded when app changes mid-flight
  const lateApp = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending_completion', state: 'submitted' }))
  const hApp = createHarness({
    replies: [ok(makeAppointment({ version: 0, feedback_required: false })), ok(makeOvertime({ version: 0 })), lateApp.handler],
  })
  hApp.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await hApp.show()
  assert.equal(hApp.openComplete(), true)
  const appWrite = hApp.confirmPendingAction()
  await lateApp.started
  hApp.app.value = 'otherApp'
  lateApp.release()
  assert.equal(await appWrite, false)
  assert.equal(hApp.submittedOutcome.value, null)
  assert.equal(hApp.navCalls.length, 0)

  // Late write discarded when user profile switches mid-flight
  const lateUser = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending_completion', state: 'interrupted' }))
  const hUser = createHarness({
    replies: [ok(makeAppointment({ version: 0 })), ok(makeOvertime({ version: 0 })), lateUser.handler],
  })
  hUser.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await hUser.show()
  assert.equal(hUser.openInterrupt(), true)
  hUser.pickInterruptReason('用户临时中止')
  const userWrite = hUser.confirmPendingAction()
  await lateUser.started
  hUser.profile.value = { user_no: 'another-user' }
  lateUser.release()
  assert.equal(await userWrite, false)
  assert.equal(hUser.submittedOutcome.value, null)
  assert.equal(hUser.navCalls.length, 0)
  assert.equal(hUser.appointment.value, null)
  assert.equal(hUser.isAuthDenied.value, true)
})

const DRAFT_TEXT = '已完成陪诊与交接'
const DRAFT_PHOTO = 'wxfile://tmp/draft.jpg'
const picked = path => ({ tempFiles: [{ tempFilePath: path }] })
const cancelError = { errMsg: 'chooseMedia:fail cancel' }
const initialReads = () => [ok(makeAppointment()), ok(makeOvertime())]
const rereads = () => [ok(makeRole(1)), ...initialReads()]

async function feedbackHarness(replies) {
  const picks = []
  const h = createHarness({
    chooseMediaImpl: () => new Promise((resolve, reject) => picks.push({ resolve, reject })),
    replies: [...initialReads(), ...replies],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  assert.equal(h.editFeedbackText(DRAFT_TEXT), true)
  return { h, picks }
}

async function choosePhoto(h, picks, path = DRAFT_PHOTO) {
  const choosing = h.chooseFeedbackPhoto()
  picks.at(-1).resolve(picked(path))
  assert.equal(await choosing, true)
}

function assertDraft(h, text, photo) {
  assert.equal(h.feedbackText.value, text)
  assert.equal(h.feedbackPhoto.value, photo)
  assert.equal(h.pickingPhoto.value, false)
}

test('a pending completion blocks other writes across hide/show until the refreshed state is checked', async () => {
  const wait = delayed(Error('network'))
  const h = createHarness({
    replies: [
      ok(makeAppointment({ feedback_required: false })), ok(makeOvertime()), wait.handler,
      ok(makeRole(1)), ok(makeAppointment({ feedback_required: false })), ok(makeOvertime()),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  assert.equal(h.openComplete(), true)
  const completing = h.confirmPendingAction()
  await wait.started
  h.hide()
  const showing = h.show()
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(h.ready.value, false)
  assert.equal(h.openInterrupt(), false)
  assert.equal(h.calls.length, 4)
  wait.release()
  assert.equal(await completing, false)
  await showing
  assert.equal(h.needsVerification.value, true)
  assert.equal(h.canInterrupt.value, false)
  assert.equal(h.acknowledgeVerification(), true)
  assert.equal(h.canInterrupt.value, true)
  assert.equal(h.posts().length, 1)
})

test('native picker hide/show keeps the draft and late result in every callback order', async () => {
  for (const order of ['before-show', 'during-reread', 'after-reread']) {
    const gate = delayed(ok(makeAppointment()))
    const { h, picks } = await feedbackHarness([ok(makeRole(1)), gate.handler, ok(makeOvertime())])
    const choosing = h.chooseFeedbackPhoto()
    h.hide()
    assertDraft(h, '', '')

    if (order === 'before-show') {
      picks[0].resolve(picked(DRAFT_PHOTO))
      assert.equal(await choosing, false)
      assertDraft(h, '', '')
    }
    const showing = h.show()
    await gate.started
    if (order === 'during-reread') {
      picks[0].resolve(picked(DRAFT_PHOTO))
      assert.equal(await choosing, false)
      assertDraft(h, '', '')
    }
    gate.release()
    await showing
    if (order === 'after-reread') {
      assert.equal(h.feedbackText.value, DRAFT_TEXT)
      assert.equal(h.pickingPhoto.value, true)
      assert.equal(h.canComplete.value, false)
      picks[0].resolve(picked(DRAFT_PHOTO))
      assert.equal(await choosing, true)
    }

    assertDraft(h, DRAFT_TEXT, DRAFT_PHOTO)
    assert.equal(h.canComplete.value, true)
    assert.equal(h.writes.length, 0)
  }
})

test('cancelling a reselect across hide/show keeps the previous draft without an error', async () => {
  for (const early of [true, false]) {
    const { h, picks } = await feedbackHarness(rereads())
    await choosePhoto(h, picks)
    const choosing = h.chooseFeedbackPhoto()
    h.hide()
    if (early) {
      picks[1].reject(cancelError)
      assert.equal(await choosing, false)
    }
    await h.show()
    if (!early) {
      picks[1].reject(cancelError)
      assert.equal(await choosing, false)
    }
    assertDraft(h, DRAFT_TEXT, DRAFT_PHOTO)
    assert.equal(h.feedbackError.value, '')
  }
})

test('authority or state drift discards the draft and late result, and never resurrects them', async () => {
  const running = makeSegment({ segment_version: 1, status: 'in_service', started_at: EXPECTED_END })
  const role = () => ok(makeRole(1))
  const gone = { statusCode: 404, data: {} }
  const cases = {
    roleVersion: [[ok(makeRole(1, 'c')), ...initialReads()]],
    changedStatus: [[ok(makeRole(4)), ...initialReads()]],
    ineligibleStaff: [[ok(makeRole(2))]],
    buyerRole: [[ok(makeRole(1, 'b', 'user'))]],
    assignmentNumber: [[role(), ok(makeAppointment({ number: OTHER_ORDER_NO }))]],
    attempt: [[role(), ok(makeAppointment({ attempt_no: OTHER_ATTEMPT_NO }))]],
    appointmentVersion: [[role(), ok(makeAppointment({ version: 1 })), ok(makeOvertime({ version: 1 }))]],
    activeSegment: [[role(), ok(makeAppointment()), ok(makeOvertime({ expected_end: EXT_END_30, segments: [running] }))]],
    notInService: [[role(), ok(makeAppointment({ status: 'scheduled', started_at: null, arrival: null }))]],
    appointmentGone: [[role(), gone]],
    overtimeGone: [[role(), ok(makeAppointment()), gone]],
    readFailure: [[role(), Error('offline')]],
    owner: [[], h => { h.profile.value = { user_no: 'another-user' } }],
    signedOut: [[], h => { h.signedIn.value = false }],
    appChanged: [[], h => { h.app.value = 'otherApp' }],
  }

  for (const [name, [replies, drift]] of Object.entries(cases)) {
    for (const early of [true, false]) {
      const label = name + (early ? ' early' : ' late')
      const { h, picks } = await feedbackHarness([...replies])
      const choosing = h.chooseFeedbackPhoto()
      h.hide()
      drift?.(h)
      if (early) {
        picks[0].resolve(picked(DRAFT_PHOTO))
        assert.equal(await choosing, false, label)
      }
      await h.show()
      if (!early) {
        picks[0].resolve(picked(DRAFT_PHOTO))
        assert.equal(await choosing, false, label)
      }
      assert.equal(h.feedbackText.value, '', label)
      assert.equal(h.feedbackPhoto.value, '', label)
      assert.equal(h.pickingPhoto.value, false, label)

      h.hide()
      for (const reply of rereads()) h.pushReply(reply)
      await h.show()
      assert.equal(h.feedbackText.value, '', label)
      assert.equal(h.feedbackPhoto.value, '', label)
    }
  }
})

test('ordinary hide, a second hide, and unload discard the draft and ignore later callbacks', async () => {
  const ordinary = await feedbackHarness(rereads())
  await choosePhoto(ordinary.h, ordinary.picks)
  ordinary.h.hide()
  await ordinary.h.show()
  assertDraft(ordinary.h, '', '')

  const twice = await feedbackHarness([...rereads(), ...rereads()])
  const twicePicking = twice.h.chooseFeedbackPhoto()
  twice.h.hide()
  await twice.h.show()
  twice.h.hide()
  await twice.h.show()
  twice.picks[0].resolve(picked(DRAFT_PHOTO))
  assert.equal(await twicePicking, false)
  assertDraft(twice.h, '', '')

  const unloaded = await feedbackHarness(rereads())
  const unloadedPicking = unloaded.h.chooseFeedbackPhoto()
  unloaded.h.unload()
  unloaded.picks[0].resolve(picked(DRAFT_PHOTO))
  assert.equal(await unloadedPicking, false)
  // Unload is final; showing again here only proves that nothing was retained.
  await unloaded.h.show()
  assertDraft(unloaded.h, '', '')
})

test('photo preview carries the draft for one native round trip only', async () => {
  const { h, picks } = await feedbackHarness([...rereads(), ...rereads()])
  await choosePhoto(h, picks)
  assert.equal(h.previewFeedbackPhoto(), true)
  h.hide()
  assertDraft(h, '', '')
  await h.show()
  assertDraft(h, DRAFT_TEXT, DRAFT_PHOTO)
  h.hide()
  await h.show()
  assertDraft(h, '', '')

  // Input after a preview proves it closed, so the next hide is an ordinary one.
  const edited = await feedbackHarness(rereads())
  await choosePhoto(edited.h, edited.picks)
  assert.equal(edited.h.previewFeedbackPhoto(), true)
  assert.equal(edited.h.editFeedbackText('补充记录'), true)
  edited.h.hide()
  await edited.h.show()
  assertDraft(edited.h, '', '')

  const drifted = await feedbackHarness([
    ok(makeRole(1)), ok(makeAppointment({ version: 1 })), ok(makeOvertime({ version: 1 })),
  ])
  await choosePhoto(drifted.h, drifted.picks)
  assert.equal(drifted.h.previewFeedbackPhoto(), true)
  drifted.h.hide()
  await drifted.h.show()
  assertDraft(drifted.h, '', '')
})

test('a restored draft is submitted once and not retained after submission', async () => {
  const { h, picks } = await feedbackHarness([
    ...rereads(),
    ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending_completion', state: 'submitted' }),
    ...rereads(),
  ])
  const choosing = h.chooseFeedbackPhoto()
  h.hide()
  picks[0].resolve(picked(DRAFT_PHOTO))
  assert.equal(await choosing, false)
  await h.show()

  assert.equal(h.openComplete(), true)
  assert.equal(await h.confirmPendingAction(), true)
  assert.equal(h.postTo('/completion').length, 1)
  assert.equal(h.postTo('/completion')[0].filePath, DRAFT_PHOTO)
  assert.deepEqual(JSON.parse(h.postTo('/completion')[0].formData.payload), { version: 0, feedback: DRAFT_TEXT })

  h.hide()
  await h.show()
  assertDraft(h, '', '')
})

const refused = code => ({ statusCode: 409, data: { code, message: 'PRIVATE_REFUSAL' } })

test('a barred overtime read leaves the interruption report as the only write', async () => {
  for (const code of ['staff_action_unavailable', 'overtime_review']) {
    const h = createHarness({
      replies: [
        ok(makeAppointment({ version: 4 })), refused(code),
        ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 5, status: 'pending_completion', state: 'interrupted' }),
      ],
    })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, true, code)
    assert.equal(h.error.value, '')
    assert.equal(h.overtimeUnavailable.value, true)
    assert.equal(h.overtime.value, null)
    assert.equal(h.activeTimerCount(), 1)
    assert.equal(h.canInterrupt.value, true)
    for (const gate of [h.canComplete, h.canComposeOvertime, h.canProposeOvertime, h.canAgreeOvertime,
      h.canDeclineOvertime, h.canControlSegment, h.canEditFeedback, h.canChoosePhoto]) {
      assert.equal(gate.value, false)
    }
    assert.match(h.completeBlockReason.value, /不可提交/)
    assert.equal(h.editFeedbackText('记录'), false)
    assert.equal(h.openComplete(), false)
    assert.equal(h.openAgreeOvertime(), false)
    assert.equal(h.openDeclineOvertime(), false)
    assert.equal(h.openSegmentAction(SEG_1, 'enter'), false)
    assert.equal(await h.requestOvertimePreview(), false)
    assert.equal(h.posts().length, 0)

    assert.equal(h.openInterrupt(), true)
    assert.deepEqual(plain(h.pendingConfirm.value.items), [{ label: '订单号', value: ORDER_NO }])
    h.pickInterruptReason('现场条件无法继续')
    assert.equal(await h.confirmPendingAction(), true)
    assert.equal(h.posts().length, 1)
    assert.deepEqual(plain(h.postTo('/interrupt')[0].data), { version: 4, reason: '现场条件无法继续' })
    assert.equal(h.submittedOutcome.value.kind, 'interrupted')
    assert.equal(h.appointment.value, null)
  }
  assert.match(source(LIVE_COMPONENT), /v-if="overtimeUnavailable"/)
  assert.match(source(SERVICE_PAGE), /:overtime-unavailable="overtimeUnavailable"/)
})

test('auth, ownership, version drift and unknown read failures never unlock interruption', async () => {
  const denied = [
    { statusCode: 403, data: {} },
    refused('role_changed'),
    refused('staff_unavailable'),
  ]
  const closed = [
    { statusCode: 404, data: {} },
    refused('version_conflict'),
    refused('confirmation_required'),
    refused(undefined),
    { statusCode: 500, data: { code: 'staff_action_unavailable' } },
    Error('offline'),
    ok(makeOvertime({ version: 1 })),
  ]
  const appointmentRefused = [[refused('staff_action_unavailable')]]
  const cases = [...denied, ...closed].map(reply => [ok(makeAppointment()), reply]).concat(appointmentRefused)
  for (const [index, replies] of cases.entries()) {
    const h = createHarness({ replies })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, false, 'case ' + index)
    assert.equal(h.isAuthDenied.value, index < denied.length, 'case ' + index)
    assert.equal(h.overtimeUnavailable.value, false)
    assert.equal(h.appointment.value, null)
    assert.equal(h.canInterrupt.value, false)
    assert.equal(h.openInterrupt(), false)
    assert.equal(h.posts().length, 0)
    assert.doesNotMatch(h.error.value, /PRIVATE_REFUSAL/)
  }
})

test('a handover arriving mid-session rereads into interrupt-only after acknowledgement', async () => {
  const h = createHarness({
    replies: [
      ok(makeAppointment()), ok(makeOvertime()),
      refused('staff_action_unavailable'),
      ok(makeRole(1)), ok(makeAppointment({ version: 1 })), refused('staff_action_unavailable'),
    ],
  })
  h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  h.minutesInput.value = '60'
  assert.equal(await h.requestOvertimePreview(), false)
  assert.equal(h.overtimeUnavailable.value, true)
  assert.equal(h.needsVerification.value, true)
  assert.equal(h.canInterrupt.value, false)
  assert.equal(h.acknowledgeVerification(), true)
  assert.equal(h.canInterrupt.value, true)
  assert.equal(h.canComplete.value, false)
  assert.equal(h.postTo('/interrupt').length, 0)
})

test('preview remains intact, live build stays strictly isolated, and multiline import stripping works', () => {
  const preview = source(SERVICE_PAGE, true)
  const live = source(SERVICE_PAGE) + '\n' + source(LIVE_COMPONENT) + '\n' + source(LIVE_LOGIC)

  for (const token of ['useStaffOrder', 'ServiceSecond', 'OrderFields', 'custom-staff-lab']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-service|live_service|useStaffScope/)

  for (const token of ['useStaffScope', 'readStaffAppointment', 'readStaffOvertime', 'submitStaffCompletion', 'interruptStaffService', 'LiveService']) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|staff)|\/mock\/|useStaffOrder|ServiceSecond|OrderFields|custom-staff-lab|requestAppointmentStartCode|getLocation|setStorage|getStorage|console\.|开发预览/,
  )
  assert.doesNotMatch(source(LIVE_LOGIC), /\bonShow\b|\bonHide\b|\bonUnload\b/)

  const sample = "import {\n  a,\n  b,\n} from './x.js'\nconst kept = 1"
  assert.equal(stripModuleSyntax(sample).trim(), 'const kept = 1')
})
