import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { chinaOffset, day as DAY_MS, localTime, minute as MINUTE_MS } from '../utils/format.js'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const LEAVE_PAGE = 'pages/staff/leave.vue'
const LIVE_COMPONENT = 'pages/staff/components/live_leave.vue'
const LIVE_LOGIC = 'pages/staff/live-leave.js'
const LIVE_SCOPE = 'pages/staff/live-scope.js'

const ORDER_NO = '000012345678'
const ATTEMPT_NO = '000000000001'
const OTHER_ORDER_NO = '261230000999'
const OTHER_ATTEMPT_NO = '261230000888'
const LEAVE_NO_1 = '000027020001'
const LEAVE_NO_2 = '000027020002'

// 2026-12-30T16:30:00.000Z is 2026-12-31 00:30 in Beijing time (UTC+8).
const BASE_NOW_MS = Date.parse('2026-12-30T16:30:00.000Z')
const SPAN_START = '2027-02-01T01:00:00.000Z' // 2027-02-01 09:00 Beijing
const SPAN_END = '2027-02-01T03:30:00.000Z' // 2027-02-01 11:30 Beijing
const CROSS_END = '2027-02-02T01:00:00.000Z' // 2027-02-02 09:00 Beijing
const ORDER_START = '2027-02-01T02:00:00.000Z'
const ORDER_STARTED = '2027-02-01T02:05:00.000Z'

const makeRole = (status = 1, digit = 'a') => ({
  role: 'staff',
  role_version: digit.repeat(64),
  status,
  can_enter: status === 1 || status === 4,
})

const makeUserRole = (digit = 'u') => ({
  role: 'user',
  role_version: digit.repeat(64),
  status: 1,
  can_enter: true,
})

const makeAvailability = (status = 1, versionChar = '1') => ({
  status,
  version: versionChar.repeat(64),
})

const makeLeave = (overrides = {}) => ({
  no: LEAVE_NO_1,
  version: 1,
  status: 'pending',
  start_at: SPAN_START,
  end_at: SPAN_END,
  reason: '陪家人复诊',
  pending_orders: 1,
  opinion: null,
  ...overrides,
})

const makePreview = (overrides = {}) => ({
  start_at: SPAN_START,
  end_at: SPAN_END,
  confirmation: 'c'.repeat(64),
  items: [{ at: SPAN_START, kind: 'invited' }],
  ...overrides,
})

const makeAppointment = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 0,
  status: 'scheduled',
  service: '全程陪诊',
  start_at: ORDER_START,
  area: '静安区',
  hospital: '示例医院',
  patient: '王真实姓名',
  contact: { name: '李联系人', phone: '13800001234' },
  address: '隐私地址 100 号',
  remark: '隐私备注',
  arrival: null,
  started_at: null,
  feedback_required: false,
  ...overrides,
})

const makeExitResult = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  status: 'pending',
  opinion: null,
  ...overrides,
})

const http404 = () => ({ statusCode: 404, data: { code: 'not_found', message: 'RAW_404' } })
const http403 = () => ({ statusCode: 403, data: { code: 'forbidden', message: 'RAW_403' } })
const tick = () => new Promise(resolve => setImmediate(resolve))

// Line-by-line conditional directive stripper that removes only the unwanted PEIZHEN_PREVIEW branch.
function stripConditional(text, preview = false) {
  const target = preview ? 'ifndef' : 'ifdef'
  const lines = text.split('\n')
  const out = []
  const stack = []
  const directiveRe = /^[ \t]*(?:\/\/|<!--|\/\*) #(ifdef|ifndef|endif)\b/
  for (const line of lines) {
    const match = directiveRe.exec(line)
    if (match) {
      const kind = match[1]
      if (kind === 'endif') {
        stack.pop()
      } else {
        stack.push(kind === target)
      }
      continue
    }
    if (!stack.some(Boolean)) out.push(line)
  }
  return out.join('\n')
}

// Strips single-line and multiline ES import declarations and export statements.
function stripImportsAndExports(code) {
  return code
    .replace(/^[ \t]*import\s+(?:[\s\S]*?\s+from\s+)?['"][^'"]+['"][ \t]*;?[ \t]*$/gm, '')
    .replace(/^[ \t]*export\s*\{[\s\S]*?\}[ \t]*;?[ \t]*$/gm, '')
    .replace(/^[ \t]*export\s+/gm, '')
}

function evaluateModule(file, context, names) {
  const raw = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const code = stripImportsAndExports(stripConditional(raw, false))
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVueScript(file, context, names) {
  const raw = stripConditional(readFileSync(new URL('../' + file, import.meta.url), 'utf8'), false)
  const scriptMatch = /<script\b[^>]*>([\s\S]*?)<\/script>/.exec(raw)
  assert.ok(scriptMatch, 'missing <script> block in ' + file)
  const code = stripImportsAndExports(scriptMatch[1])
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

// Vue-faithful reactivity: ref() wraps objects in Proxy (breaks WeakMap key identity if misused),
// shallowRef() preserves raw object references, computed() tracks dependencies even before onShow.
function makeReactiveSystem() {
  let activeEffect = null
  const proxyCache = new WeakMap()

  function toProxy(value) {
    if (value === null || typeof value !== 'object') return value
    if (proxyCache.has(value)) return proxyCache.get(value)
    const proxy = new Proxy(value, {
      get(target, prop, receiver) {
        return Reflect.get(target, prop, receiver)
      },
    })
    proxyCache.set(value, proxy)
    return proxy
  }

  function ref(initial) {
    let inner = toProxy(initial)
    const subs = new Set()
    return {
      get value() {
        if (activeEffect) subs.add(activeEffect)
        return inner
      },
      set value(next) {
        const wrapped = toProxy(next)
        if (Object.is(inner, wrapped)) return
        inner = wrapped
        for (const sub of Array.from(subs)) sub()
      },
    }
  }

  function shallowRef(initial) {
    let inner = initial
    const subs = new Set()
    return {
      get value() {
        if (activeEffect) subs.add(activeEffect)
        return inner
      },
      set value(next) {
        if (Object.is(inner, next)) return
        inner = next
        for (const sub of Array.from(subs)) sub()
      },
    }
  }

  function computed(getter) {
    let dirty = true
    let cached
    const subs = new Set()
    const invalidate = () => {
      if (dirty) return
      dirty = true
      for (const sub of Array.from(subs)) sub()
    }
    return {
      get value() {
        if (activeEffect) subs.add(activeEffect)
        if (dirty) {
          const prev = activeEffect
          activeEffect = invalidate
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

  function readSource(source) {
    return typeof source === 'function' ? source() : source.value
  }

  function watch(source, callback) {
    const isMulti = Array.isArray(source)
    const snapshot = () => (isMulti ? source.map(readSource) : [readSource(source)])
    let previous = snapshot()
    const check = () => {
      const next = snapshot()
      if (next.every((item, idx) => Object.is(previous[idx], item))) return
      const old = previous
      previous = next
      callback(isMulti ? next : next[0], isMulti ? old : old[0])
    }
    // Register dependency tracking so synchronous mutations trigger check immediately.
    const tracker = () => check()
    const prev = activeEffect
    activeEffect = tracker
    try {
      snapshot()
    } finally {
      activeEffect = prev
    }
    return () => {}
  }

  return { ref, shallowRef, computed, watch }
}

const EXPOSED_NAMES = [
  'mode', 'pageTitle', 'ready', 'loading', 'busy', 'error', 'readbackWarning',
  'invalidQuery', 'scopeDenied', 'terminalError', 'canRetry', 'notice', 'noticeTone',
  'availability', 'canToggleAvailability', 'changingAvailability',
  'leaves', 'withdrawingLeaveNo',
  'startDate', 'startTime', 'endDate', 'endTime', 'parsedSpan',
  'leaveReason', 'maxReasonLength', 'leaveFormError', 'leaveErrorField',
  'preview', 'previewing', 'submittingLeave', 'canPreviewLeave', 'canSubmitLeave',
  'exitOrder', 'exitResult', 'exitResultState', 'exitOrderMissing',
  'exitReason', 'exitFormError', 'submittingExit', 'canSubmitExit',
  'confirmModal', 'reload', 'goBack',
  'setStartDate', 'setStartTime', 'setEndDate', 'setEndTime', 'setLeaveReason',
  'requestPreview', 'openAvailabilityConfirm', 'openSubmitLeaveConfirm',
  'openWithdrawConfirm', 'setExitReason', 'openExitConfirm', 'cancelConfirm', 'confirmAction',
].join(', ')

function createHarness({
  replies = [],
  owner = 'staff-a',
  pageApp = 'testA',
  appearance = 'A',
  pages = [{ route: 'pages/staff/home' }, { route: 'pages/staff/leave' }],
  nowMs = BASE_NOW_MS,
  signedInValue = true,
  profileValue = { user_no: owner },
  configurationStatus = 'ready',
  unverifiedRenewals = 0,
  accessHandler = null,
} = {}) {
  const rx = makeReactiveSystem()
  const rt = accountRuntime(
    'staff-orders',
    'readStaffAppointment',
    replies,
    credential(owner),
    pageApp,
  )

  const signedInRef = rx.ref(signedInValue)
  const profileRef = rx.ref(profileValue)
  const configRef = rx.ref(configurationStatus)
  const renewalRef = rx.ref(unverifiedRenewals)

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

  const accountHelpers = evaluateModule(
    'request/account-page.js',
    {},
    'positiveInt, nonNegativeInt, parseTimestamp',
  )
  const staffLeavesApi = evaluateModule(
    'request/staff-leaves.js',
    { requestForStaff: rt.requestForStaff, ...accountHelpers },
    'readStaffLeaves, previewStaffLeave, submitStaffLeave, withdrawStaffLeave, readStaffAvailability, changeStaffAvailability, requestStaffExit, readStaffExitResult',
  )

  const hooks = { load: null, show: null, hide: null, unload: null }
  const navCalls = []
  const toasts = []
  let clockMs = nowMs

  class FakeDate extends Date {
    constructor(...args) {
      if (args.length === 0) super(clockMs)
      else super(...args)
    }
    static now() { return clockMs }
    static parse(s) { return Date.parse(s) }
    static UTC(...args) { return Date.UTC(...args) }
  }

  const uni = {
    navigateBack: opts => navCalls.push({ method: 'navigateBack', delta: opts?.delta }),
    redirectTo: opts => navCalls.push({ method: 'redirectTo', url: opts?.url }),
    switchTab: opts => navCalls.push({ method: 'switchTab', url: opts?.url }),
    showToast: opts => toasts.push(opts?.title),
  }

  const { useStaffScope } = evaluateModule(
    LIVE_SCOPE,
    {
      ref: rx.ref,
      watch: rx.watch,
      onShow: fn => { hooks.show = fn },
      onHide: fn => { hooks.hide = fn },
      onUnload: fn => { hooks.unload = fn },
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
    },
    'useStaffScope',
  )

  const logicHelpers = evaluateModule(
    LIVE_LOGIC,
    {
      ref: rx.ref,
      shallowRef: rx.shallowRef,
      computed: rx.computed,
      onLoad: fn => { hooks.load = fn },
      useStaffScope,
      ...staffLeavesApi,
      readStaffAppointment: rt.readStaffAppointment,
      chinaOffset,
      DAY_MS,
      localTime,
      MINUTE_MS,
      Date: FakeDate,
      uni,
      getCurrentPages: () => pages,
      crypto: globalThis.crypto,
    },
    'useLiveStaffLeave, parseRouteQuery, beijingDateKey, beijingDateTimeToIso, formatBeijingSpan, validateReasonText',
  )

  const vm = evaluateVueScript(
    LEAVE_PAGE,
    {
      secondAppearance: rx.ref(appearance === 'B'),
      thirdAppearance: rx.ref(appearance === 'C'),
      LiveLeave: {},
      useLiveStaffLeave: () => logicHelpers.useLiveStaffLeave({ now: () => clockMs }),
    },
    EXPOSED_NAMES,
  )

  const pathOf = call => {
    const marker = '/testA/'
    const idx = call.url.indexOf(marker)
    return idx >= 0 ? call.url.slice(idx + marker.length) : call.url
  }

  return {
    ...vm,
    rt,
    helpers: logicHelpers,
    hooks,
    navCalls,
    toasts,
    signedInRef,
    profileRef,
    configRef,
    renewalRef,
    setClockMs: ms => { clockMs = ms },
    loadQuery: query => hooks.load?.(query),
    async show() {
      await hooks.show?.()
      await tick()
    },
    hide() { hooks.hide?.() },
    unload() { hooks.unload?.() },
    paths: () => rt.calls.map(pathOf),
    callsFor: (method, suffix) => rt.calls.filter(c => c.method === method && pathOf(c) === suffix),
    deleteSessionCalls: () => rt.calls.filter(c => c.method === 'DELETE' && pathOf(c) === 'session'),
    domainCalls: () => rt.calls.filter(c => /^staff\//.test(pathOf(c))),
  }
}

test('compile-time isolation preserves preview and keeps live build clean with exact prop/emit parity', () => {
  const preview = stripConditional(readFileSync(new URL('../' + LEAVE_PAGE, import.meta.url), 'utf8'), true)
  const livePage = stripConditional(readFileSync(new URL('../' + LEAVE_PAGE, import.meta.url), 'utf8'), false)
  const liveComp = readFileSync(new URL('../' + LIVE_COMPONENT, import.meta.url), 'utf8')
  const liveLogic = readFileSync(new URL('../' + LIVE_LOGIC, import.meta.url), 'utf8')
  const liveBundle = livePage + '\n' + liveComp + '\n' + liveLogic

  for (const token of ['useStaff', 'LeaveSecond', 'applyLeave', 'decideLeave', '开发预览']) {
    assert.ok(preview.includes(token), 'missing preview token: ' + token)
  }
  assert.doesNotMatch(preview, /live-leave|live_leave|useLiveStaffLeave/)

  for (const token of [
    'useStaffScope',
    'readStaffLeaves',
    'previewStaffLeave',
    'submitStaffLeave',
    'withdrawStaffLeave',
    'readStaffAvailability',
    'changeStaffAvailability',
    'requestStaffExit',
    'readStaffExitResult',
    'readStaffAppointment',
    'LiveLeave',
  ]) {
    assert.ok(liveBundle.includes(token), 'missing live token: ' + token)
  }
  assert.doesNotMatch(
    liveBundle,
    /store\/(?:local|staff)|\/mock\/|LeaveSecond|applyLeave|decideLeave|requestAppointmentStartCode|setStorage|getStorage|\bconsole\.|PEIZHEN_PREVIEW|开发预览/,
  )
  assert.doesNotMatch(liveLogic, /\bonShow\b|\bonHide\b|\bonUnload\b/)

  // Verify every prop emitted/declared in live_leave.vue matches leave.vue bindings.
  const propKeys = [...liveComp.match(/defineProps\(\{([\s\S]*?)\}\)/)[1].matchAll(/^\s*([a-zA-Z0-9_]+):/gm)].map(m => m[1])
  for (const prop of propKeys) {
    const kebab = prop.replace(/([A-Z])/g, '-$1').toLowerCase()
    assert.ok(livePage.includes(':' + kebab + '='), 'leave.vue missing prop binding :' + kebab)
  }
  const emitKeys = [...liveComp.match(/defineEmits\(\[([\s\S]*?)\]\)/)[1].matchAll(/'([^']+)'/g)].map(m => m[1])
  for (const ev of emitKeys) {
    assert.ok(livePage.includes('@' + ev + '='), 'leave.vue missing emit listener @' + ev)
  }
})

test('strict entry-path separation enforces empty query or exact 12-digit {no,attempt} with leading zeros', async () => {
  for (const query of [undefined, {}]) {
    const h = createHarness({
      replies: [ok(makeRole(1)), ok(makeAvailability(1)), ok({ items: [] })],
    })
    h.loadQuery(query)
    await h.show()
    assert.equal(h.mode.value, 'personal')
    assert.equal(h.invalidQuery.value, false)
    assert.equal(h.ready.value, true)
    assert.equal(h.domainCalls().length, 2)
  }

  for (const bad of [
    null,
    'invalid',
    { date: String(BASE_NOW_MS) },
    { no: ORDER_NO },
    { attempt: ATTEMPT_NO },
    { no: ORDER_NO, attempt: ATTEMPT_NO, version: '0' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, phone: '13800001234' },
    { no: ORDER_NO, attempt: ATTEMPT_NO, role: 'staff' },
    { no: '12345678', attempt: ATTEMPT_NO },
    { no: Number('123456789012'), attempt: ATTEMPT_NO },
    { no: ORDER_NO, attempt: '00000000000a' },
    { no: ORDER_NO + '0', attempt: ATTEMPT_NO },
  ]) {
    const h = createHarness({ replies: [ok(makeRole(1))] })
    h.loadQuery(bad)
    await h.show()
    assert.equal(h.mode.value, 'invalid')
    assert.equal(h.invalidQuery.value, true)
    assert.equal(h.ready.value, false)
    assert.equal(h.canRetry.value, false)
    assert.equal(h.domainCalls().length, 0)
    assert.equal(h.goBack(), true)
    assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 1 }])
  }

  // Exact {no, attempt} with leading zeros works across appearances A/B/C and statuses 1/4.
  for (const [appearance, status] of [['A', 1], ['B', 4], ['C', 1]]) {
    const h = createHarness({
      appearance,
      replies: [ok(makeRole(status)), ok(makeAppointment({ version: 0 })), http404()],
    })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.mode.value, 'exit')
    assert.equal(h.ready.value, true)
    assert.equal(h.canSubmitExit.value, true)
    assert.deepEqual(
      Array.from(h.domainCalls(), c => c.url.split('/testA/')[1]),
      [
        'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO,
        'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/exit_result',
      ],
    )
  }
})

test('computed gates evaluated before onShow stay reactive through load, preview, invalidation, and hide', async () => {
  const h = createHarness({
    replies: [
      ok(makeRole(1)),
      ok(makeAvailability(1)),
      ok({ items: [] }),
      ok(makePreview()),
    ],
  })
  // Read computed gates BEFORE onShow.
  assert.equal(h.ready.value, false)
  assert.equal(h.canToggleAvailability.value, false)
  assert.equal(h.canPreviewLeave.value, false)
  assert.equal(h.canSubmitLeave.value, false)

  h.loadQuery({})
  await h.show()
  assert.equal(h.ready.value, true)
  assert.equal(h.canToggleAvailability.value, true)
  assert.equal(h.canPreviewLeave.value, false)
  assert.equal(h.canSubmitLeave.value, false)

  assert.equal(h.setStartDate('2027-02-01'), true)
  assert.equal(h.setStartTime('09:00'), true)
  assert.equal(h.setEndDate('2027-02-01'), true)
  assert.equal(h.setEndTime('11:30'), true)
  assert.equal(h.canPreviewLeave.value, true)
  assert.equal(h.canSubmitLeave.value, false)

  assert.equal(await h.requestPreview(), true)
  assert.equal(h.canSubmitLeave.value, true)

  // Editing any date/time invalidates the preview token and closes gate immediately.
  assert.equal(h.setEndTime('12:00'), true)
  assert.equal(h.preview.value, null)
  assert.equal(h.canSubmitLeave.value, false)

  h.hide()
  assert.equal(h.ready.value, false)
  assert.equal(h.canToggleAvailability.value, false)
  assert.equal(h.canPreviewLeave.value, false)
  assert.equal(h.canSubmitLeave.value, false)
  assert.equal(h.availability.value, null)
})

test('personal mode uses Beijing dates, validates inputs, preserves duplicate preview items, confirms, prevents double-tap, and reloads', async () => {
  const repeatedItems = [
    { at: SPAN_START, kind: 'invited' },
    { at: SPAN_START, kind: 'accepted' },
    { at: SPAN_START, kind: 'accepted' },
    { at: SPAN_START, kind: 'serving' },
    { at: SPAN_START, kind: 'held' },
    { at: SPAN_START, kind: 'payment_unknown' },
  ]
  const createdLeave = makeLeave({
    no: LEAVE_NO_2,
    pending_orders: repeatedItems.length,
    reason: '家人复诊需要陪同',
  })
  const submitGate = delayed(ok(createdLeave))
  const h = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAvailability(1, '1')),
      ok({ items: [] }),
      ok(makePreview({ items: repeatedItems })),
      submitGate.handler,
      ok(makeRole(1, 'b')),
      ok(makeAvailability(1, '2')),
      ok({ items: [createdLeave] }),
    ],
  })

  h.loadQuery({})
  await h.show()
  // 2026-12-30T16:30:00.000Z MUST default to Beijing date 2026-12-31.
  assert.equal(h.startDate.value, '2026-12-31')
  assert.equal(h.endDate.value, '2026-12-31')

  // Beijing conversion sanity checks (independent of local timezone).
  assert.deepEqual(
    plain(h.helpers.beijingDateTimeToIso('2027-02-01', '09:00')),
    { ms: Date.parse(SPAN_START), iso: SPAN_START },
  )
  assert.equal(h.helpers.beijingDateTimeToIso('2027-02-29', '09:00'), null)
  assert.equal(h.helpers.beijingDateTimeToIso('2027-02-01', '24:00'), null)
  assert.equal(h.helpers.formatBeijingSpan(SPAN_START, CROSS_END).crossDay, true)
  assert.equal(h.helpers.validateReasonText('联系 138-0000-1234').ok, false)
  assert.equal(h.helpers.validateReasonText('a'.repeat(301)).ok, false)
  assert.equal(h.helpers.validateReasonText('家中有事\n请审批').ok, true)

  // Invalid date / reversed span / past end time blocked before requesting preview.
  h.setStartDate('2027-02-01')
  h.setStartTime('12:00')
  h.setEndDate('2027-02-01')
  h.setEndTime('11:00')
  assert.equal(await h.requestPreview(), false)
  h.setStartDate('2026-12-30')
  h.setStartTime('10:00')
  h.setEndDate('2026-12-30')
  h.setEndTime('12:00')
  assert.equal(await h.requestPreview(), false)
  assert.equal(h.callsFor('POST', 'staff/leaves/preview').length, 0)

  // Valid span preview preserves all 6 items including duplicate 'accepted' and strips confirmation token.
  h.setStartDate('2027-02-01')
  h.setStartTime('09:00')
  h.setEndDate('2027-02-01')
  h.setEndTime('11:30')
  assert.equal(await h.requestPreview(), true)
  assert.equal(h.preview.value.total, 6)
  assert.deepEqual(
    Array.from(h.preview.value.counts, c => ({ key: c.key, count: c.count })),
    [
      { key: 'invited', count: 1 },
      { key: 'accepted', count: 2 },
      { key: 'serving', count: 1 },
      { key: 'held', count: 1 },
      { key: 'payment_unknown', count: 1 },
    ],
  )
  assert.equal('confirmation' in h.preview.value, false)
  assert.equal(h.preview.value.items.length, 6)

  // Reason validation runs before opening confirm modal.
  h.setLeaveReason('电话 13800001234')
  assert.equal(h.openSubmitLeaveConfirm(), false)
  assert.equal(h.leaveErrorField.value, 'reason')
  h.setLeaveReason('家人复诊需要陪同')
  assert.equal(h.openSubmitLeaveConfirm(), true)
  assert.equal(h.callsFor('POST', 'staff/leaves').length, 0)

  // Double-tap confirm sends only one POST.
  const first = h.confirmAction()
  const second = h.confirmAction()
  await submitGate.started
  assert.equal(h.callsFor('POST', 'staff/leaves').length, 1)
  const sent = plain(h.callsFor('POST', 'staff/leaves')[0].data)
  assert.equal(sent.start_at, SPAN_START)
  assert.equal(sent.end_at, SPAN_END)
  assert.equal(sent.reason, '家人复诊需要陪同')
  assert.equal(sent.confirmation, 'c'.repeat(64))
  assert.match(sent.key, /^[A-Za-z0-9_-]{1,100}$/)
  submitGate.release()
  assert.deepEqual(await Promise.all([first, second]), [true, false])
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.leaves.value.length, 1)
  assert.equal(h.leaves.value[0].no, LEAVE_NO_2)
  assert.equal(h.leaves.value[0].canWithdraw, true)
  assert.equal('version' in h.leaves.value[0], false)
  assert.equal(h.rt.writes.length, 0)
})

test('personal mode withdraws pending and approved leaves with exact non-proxied reference and blocks terminal statuses', async () => {
  const pending = makeLeave({ no: LEAVE_NO_1, status: 'pending', version: 1 })
  const approved = makeLeave({ no: LEAVE_NO_2, status: 'approved', version: 2, opinion: '已协调' })
  const rejected = makeLeave({ no: '000027020003', status: 'rejected', version: 2, opinion: '暂不支持' })
  const withdrawnAfter = { ...pending, status: 'withdrawn', version: 2 }

  const h = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAvailability(1, '1')),
      ok({ items: [pending, approved, rejected] }),
      ok(withdrawnAfter),
      ok(makeRole(1, 'b')),
      ok(makeAvailability(1, '2')),
      ok({ items: [withdrawnAfter, approved, rejected] }),
    ],
  })
  h.loadQuery({})
  await h.show()

  assert.equal(h.leaves.value[0].canWithdraw, true)
  assert.equal(h.leaves.value[1].canWithdraw, true)
  assert.equal(h.leaves.value[2].canWithdraw, false)
  assert.equal(h.openWithdrawConfirm(rejected.no), false)

  assert.equal(h.openWithdrawConfirm(LEAVE_NO_1), true)
  assert.equal(h.callsFor('POST', 'staff/leaves/' + LEAVE_NO_1 + '/withdraw').length, 0)
  assert.equal(await h.confirmAction(), true)
  assert.deepEqual(
    plain(h.callsFor('POST', 'staff/leaves/' + LEAVE_NO_1 + '/withdraw')[0].data),
    { version: 1 },
  )
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.leaves.value[0].status, 'withdrawn')
  assert.equal(h.leaves.value[0].canWithdraw, false)
})

test('explicit availability change refreshes role via reload, never signs out or exits orders, and rejects drift', async () => {
  const h = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAvailability(1, '1')),
      ok({ items: [] }),
      ok(makeAvailability(4, '2')),
      ok(makeRole(4, 'b')),
      ok(makeAvailability(4, '2')),
      ok({ items: [] }),
    ],
  })
  h.loadQuery({})
  await h.show()
  assert.equal(h.availability.value.status, 1)
  assert.equal(h.availability.value.label, '接单中')
  assert.equal('version' in h.availability.value, false)

  assert.equal(h.openAvailabilityConfirm(1), false)
  assert.equal(h.openAvailabilityConfirm(2), false)
  assert.equal(h.openAvailabilityConfirm(4), true)
  assert.equal(h.callsFor('POST', 'staff/availability').length, 0)
  assert.equal(await h.confirmAction(), true)
  assert.deepEqual(plain(h.callsFor('POST', 'staff/availability')[0].data), { status: 4, version: '1'.repeat(64) })
  assert.equal(h.availability.value.status, 4)
  assert.equal(h.availability.value.label, '休息中')
  assert.equal(h.signedInRef.value, true)
  assert.equal(h.deleteSessionCalls().length, 0)
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.rt.calls.filter(c => c.url.includes('/exit')).length, 0)

  // Drift between role.status and availability.status fails closed on load.
  const drift = createHarness({
    replies: [ok(makeRole(1, 'a')), ok(makeAvailability(4, '2'))],
  })
  drift.loadQuery({})
  await drift.show()
  assert.equal(drift.ready.value, false)
  assert.equal(drift.availability.value, null)
})

test('exit mode distinguishes 200+404 apply (version 0), 404+404 missing, 404+200 readonly, 403 denied, and mismatch', async () => {
  // 200 order (version 0) + 404 exit_result -> submit with exact {version:0, reason} -> reload to pending
  const apply = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAppointment({ version: 0, status: 'in_service', started_at: ORDER_STARTED })),
      http404(),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending', opinion: null }),
      ok(makeRole(1, 'b')),
      ok(makeAppointment({ version: 1, status: 'in_service', started_at: ORDER_STARTED })),
      ok(makeExitResult({ status: 'pending', opinion: null })),
    ],
  })
  apply.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await apply.show()
  assert.equal(apply.exitOrder.value.number, ORDER_NO)
  assert.equal(apply.exitOrder.value.attemptNo, ATTEMPT_NO)
  assert.equal('contact' in apply.exitOrder.value, false)
  assert.equal('patient' in apply.exitOrder.value, false)
  assert.equal('address' in apply.exitOrder.value, false)
  assert.equal('remark' in apply.exitOrder.value, false)
  assert.equal('version' in apply.exitOrder.value, false)
  assert.equal(apply.canSubmitExit.value, true)

  apply.setExitReason('突发身体不适无法继续服务')
  assert.equal(apply.openExitConfirm(), true)
  assert.equal(await apply.confirmAction(), true)
  assert.deepEqual(
    plain(apply.callsFor('POST', 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/exit')[0].data),
    { version: 0, reason: '突发身体不适无法继续服务' },
  )
  assert.equal(apply.noticeTone.value, 'success')
  assert.equal(apply.exitResult.value.status, 'pending')
  assert.equal(apply.canSubmitExit.value, false)

  // 200 order + 200 rejected -> allows explicit re-apply with latest version.
  const rejected = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAppointment({ version: 5 })),
      ok(makeExitResult({ status: 'rejected', opinion: '请补充原因后再申请' })),
    ],
  })
  rejected.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await rejected.show()
  assert.equal(rejected.exitResult.value.status, 'rejected')
  assert.equal(rejected.exitResult.value.opinion, '请补充原因后再申请')
  assert.equal(rejected.canSubmitExit.value, true)

  // 404 order + 404 exit_result -> distinct missing terminal state (NOT unauthorized).
  const missing = createHarness({
    replies: [ok(makeRole(1, 'a')), http404(), http404()],
  })
  missing.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await missing.show()
  assert.equal(missing.ready.value, false)
  assert.equal(missing.scopeDenied.value, false)
  assert.equal(missing.terminalError.value.code, 'missing')
  assert.equal(missing.canRetry.value, true)
  assert.doesNotMatch(missing.error.value, /RAW_404/)

  // 404 order + 200 approved -> read-only result, no exit application allowed.
  const readonly = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      http404(),
      ok(makeExitResult({ status: 'approved', opinion: '已同意退出并改派' })),
    ],
  })
  readonly.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await readonly.show()
  assert.equal(readonly.ready.value, true)
  assert.equal(readonly.exitOrderMissing.value, true)
  assert.equal(readonly.exitOrder.value, null)
  assert.equal(readonly.exitResult.value.status, 'approved')
  assert.equal(readonly.canSubmitExit.value, false)

  // 403 on appointment -> unauthorized denial without reading exit_result.
  const deniedOrder = createHarness({
    replies: [ok(makeRole(1, 'a')), http403()],
  })
  deniedOrder.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await deniedOrder.show()
  assert.equal(deniedOrder.ready.value, false)
  assert.equal(deniedOrder.scopeDenied.value, true)
  assert.equal(deniedOrder.canRetry.value, false)
  assert.equal(deniedOrder.callsFor('GET', 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/exit_result').length, 0)
  assert.doesNotMatch(deniedOrder.error.value, /RAW_403/)

  // 403 on exit_result -> clears order private data and marks unauthorized.
  const deniedResult = createHarness({
    replies: [ok(makeRole(1, 'a')), ok(makeAppointment({ version: 2 })), http403()],
  })
  deniedResult.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await deniedResult.show()
  assert.equal(deniedResult.ready.value, false)
  assert.equal(deniedResult.scopeDenied.value, true)
  assert.equal(deniedResult.exitOrder.value, null)

  // Mismatched number/attempt_no or offline exit_result fails closed.
  for (const badReplies of [
    [ok(makeRole(1, 'a')), ok(makeAppointment({ number: OTHER_ORDER_NO }))],
    [ok(makeRole(1, 'a')), ok(makeAppointment({ attempt_no: OTHER_ATTEMPT_NO }))],
    [ok(makeRole(1, 'a')), ok(makeAppointment({ version: 0 })), Error('offline')],
  ]) {
    const h = createHarness({ replies: badReplies })
    h.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, false)
    assert.equal(h.exitOrder.value, null)
    assert.equal(h.canSubmitExit.value, false)
  }
})

test('conflicts, uncertain writes, session expiry, read-back failures, hide/unload, and identity/app changes fail safely without retry', async () => {
  // 409 conflict on exit: no raw message leak, no auto-retry, reloads fresh state.
  const conflict = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAppointment({ version: 2 })),
      http404(),
      { statusCode: 409, data: { code: 'conflict', message: 'PRIVATE_DB_MSG' } },
      ok(makeRole(1, 'b')),
      ok(makeAppointment({ version: 3 })),
      ok(makeExitResult({ status: 'pending', opinion: null })),
    ],
  })
  conflict.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await conflict.show()
  conflict.setExitReason('现场突发情况')
  conflict.openExitConfirm()
  assert.equal(await conflict.confirmAction(), false)
  assert.equal(conflict.callsFor('POST', 'staff/appointments/' + ORDER_NO + '/' + ATTEMPT_NO + '/exit').length, 1)
  assert.equal(conflict.noticeTone.value, 'warning')
  assert.doesNotMatch(conflict.notice.value, /PRIVATE_DB_MSG/)
  assert.equal(conflict.exitResult.value.status, 'pending')

  // Offline write + failing read-back sets readbackWarning and does not claim success.
  const readbackFail = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAvailability(1, '1')),
      ok({ items: [] }),
      Error('offline'),
      ok(makeRole(1, 'b')),
      Error('still_offline'),
    ],
  })
  readbackFail.loadQuery({})
  await readbackFail.show()
  readbackFail.openAvailabilityConfirm(4)
  assert.equal(await readbackFail.confirmAction(), false)
  assert.equal(readbackFail.callsFor('POST', 'staff/availability').length, 1)
  assert.ok(readbackFail.readbackWarning.value.length > 0)
  assert.equal(readbackFail.ready.value, false)

  // Post-write read-back drift warns honestly instead of claiming success.
  const drift = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAvailability(1, '1')),
      ok({ items: [] }),
      ok(makeAvailability(4, '2')),
      ok(makeRole(1, 'b')),
      ok(makeAvailability(1, '3')),
      ok({ items: [] }),
    ],
  })
  drift.loadQuery({})
  await drift.show()
  drift.openAvailabilityConfirm(4)
  assert.equal(await drift.confirmAction(), true)
  assert.equal(drift.noticeTone.value, 'warning')
  assert.match(drift.notice.value, /不一致/)

  // 401 session expired on write renews session without auto-replaying POST.
  const sessExpired = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAvailability(1, '1')),
      ok({ items: [] }),
      expired,
      ok(credential('staff-a')),
    ],
  })
  sessExpired.loadQuery({})
  await sessExpired.show()
  sessExpired.openAvailabilityConfirm(4)
  assert.equal(await sessExpired.confirmAction(), false)
  assert.equal(sessExpired.callsFor('POST', 'staff/availability').length, 1)
  assert.equal(sessExpired.scopeDenied.value, true)
  assert.equal(sessExpired.ready.value, false)
  assert.equal(sessExpired.availability.value, null)
  assert.match(sessExpired.error.value, /身份或权限已变化/)
  assert.equal(await sessExpired.confirmAction(), false)
  assert.equal(sessExpired.callsFor('POST', 'staff/availability').length, 1)

  // Hide during in-flight write discards late completion and clears drafts/modals/private state.
  const lateWrite = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, status: 'pending', opinion: null }))
  const hidden = createHarness({
    replies: [
      ok(makeRole(1, 'a')),
      ok(makeAppointment({ version: 0 })),
      http404(),
      lateWrite.handler,
    ],
  })
  hidden.loadQuery({ no: ORDER_NO, attempt: ATTEMPT_NO })
  await hidden.show()
  hidden.setExitReason('临时有事')
  hidden.openExitConfirm()
  const inflight = hidden.confirmAction()
  await lateWrite.started
  hidden.hide()
  lateWrite.release()
  assert.equal(await inflight, false)
  assert.equal(hidden.exitOrder.value, null)
  assert.equal(hidden.confirmModal.value, null)
  assert.equal(hidden.exitReason.value, '')
  assert.equal(hidden.notice.value, '')

  // Reactive account change, app change, app disable, and unverified renewal immediately deny access.
  for (const mutate of [
    h => { h.profileRef.value = { user_no: 'other-user' } },
    h => { h.rt.app.value = 'otherApp'; h.openAvailabilityConfirm(4); return h.confirmAction() },
    h => { h.configRef.value = 'disabled' },
    h => { h.renewalRef.value += 1 },
  ]) {
    const h = createHarness({
      replies: [ok(makeRole(1, 'a')), ok(makeAvailability(1, '1')), ok({ items: [] })],
    })
    h.loadQuery({})
    await h.show()
    assert.equal(h.ready.value, true)
    await mutate(h)
    assert.equal(h.ready.value, false)
    assert.equal(h.scopeDenied.value, true)
    assert.equal(h.availability.value, null)
  }

  // User role without staff authority is denied cleanly with zero domain calls.
  const buyer = createHarness({ replies: [ok(makeUserRole())] })
  buyer.loadQuery({})
  await buyer.show()
  assert.equal(buyer.ready.value, false)
  assert.equal(buyer.scopeDenied.value, true)
  assert.equal(buyer.domainCalls().length, 0)
})
