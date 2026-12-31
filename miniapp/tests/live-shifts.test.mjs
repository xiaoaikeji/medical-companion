import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { day as DAY_MS, localTime } from '../utils/format.js'
import { delayed, plain } from './account-runtime.mjs'

const SCHEDULE_PAGE = 'pages/staff/schedule.vue'
const EDIT_PAGE = 'pages/staff/edit.vue'
const LOGIC_FILE = 'pages/staff/live-shifts.js'

const ACTIVE_STAFF = Object.freeze({ role: 'staff', role_version: 'a'.repeat(64), status: 1, can_enter: true })
const RESTING_STAFF = Object.freeze({ role: 'staff', role_version: 'b'.repeat(64), status: 4, can_enter: true })
const BUYER_ROLE = Object.freeze({ role: 'user', role_version: 'c'.repeat(64), status: 1, can_enter: true })

const DATE_DAY = '2028-02-29'
const WEEK_DAY = '3'
const V1 = '1'.repeat(64)
const V2 = '2'.repeat(64)
const C1 = 'c'.repeat(64)
const SERVICES = Object.freeze([
  Object.freeze({ id: 4, name: '门诊陪同' }),
  Object.freeze({ id: 7, name: '院内取药' }),
])
const makeSlot = (start, end, service_ids = null) => ({ start, end, service_ids })
const makePage = (overrides = {}) => ({
  day: DATE_DAY,
  source: 'weekly',
  state: 'scheduled',
  slots: [makeSlot('09:00', '11:00', [4])],
  version: V1,
  services: SERVICES.map((s) => ({ ...s })),
  ...overrides,
})
const makePreview = (overrides = {}) => ({
  day: DATE_DAY,
  source: 'date',
  state: 'rest',
  mode: 'rest',
  slots: [],
  affected: [],
  contact_required: false,
  version: V1,
  confirmation: C1,
  ...overrides,
})
const makeSaved = (preview, nextVersion = V2) => ({
  ...preview,
  previous_version: preview.version,
  version: nextVersion,
})

function stripConditional(text, preview = false) {
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove + ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'),
    '',
  ).replace(/^[ \t]*(?:\/\/|<!--|\/\*) #(?:ifn?def PEIZHEN_PREVIEW|endif).*$/gm, '')
}

function readClean(file, preview = false) {
  return stripConditional(readFileSync(new URL('../' + file, import.meta.url), 'utf8'), preview)
}

function evaluateModule(file, context, names) {
  const code = readClean(file)
    .replace(/^import .*$/gm, '')
    .replace(/^export \{.*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const script = readClean(file).split('</script>')[0].replace('<script setup>', '')
  const code = script.replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

const accountHelpers = evaluateModule('request/account-page.js', {}, 'positiveInt, parseTimestamp')

const LOGIC_NAMES = [
  'WEEKDAY_NAMES', 'SOURCE_LABELS', 'STATE_LABELS', 'MODE_LABELS', 'AFFECTED_KIND_LABELS',
  'isValidDateKey', 'isValidWeekdayKey', 'isValidScheduleDay', 'parseRouteDay',
  'beijingDateKey', 'shiftDateKey', 'weekdayOfDate', 'formatDayTitle',
  'isValidStartTime', 'isValidEndTime', 'formatAffectedRange', 'formatSlotView',
  'projectScheduleView', 'projectPreviewView', 'sameSlots', 'sameAffected', 'sameReceipt',
  'isScopeAuthError', 'draftSignature', 'buildValidatedForm',
  'useLiveSchedule', 'useLiveShiftEditor',
].join(', ')

const SCHEDULE_NAMES = [
  'ready', 'loading', 'error', 'reload',
  'selectedDay', 'todayDay', 'isToday', 'weekdayLabel',
  'schedule', 'dateLoading', 'dateError',
  'selectDate', 'stepDate', 'selectToday', 'retryDate', 'openEdit',
].join(', ')

const EDIT_NAMES = [
  'ready', 'loading', 'error', 'reload',
  'routeDay', 'routeInvalid', 'editorView', 'draftMode', 'draftSlots',
  'previewView', 'confirmOpen', 'formError', 'notice', 'noticeTone',
  'needsVerification', 'readbackWarning', 'previewing', 'submitting', 'reloading',
  'busy', 'canEdit',
  'setMode', 'addSlot', 'removeSlot', 'setSlotStart', 'setSlotEnd',
  'setSlotRestriction', 'toggleSlotService', 'removeUnknownService',
  'requestPreview', 'openConfirm', 'cancelConfirm', 'confirmSave',
  'acknowledgeVerification', 'reloadEditor', 'goBack',
].join(', ')

function createHarness({
  kind = 'edit',
  replies = [],
  roleReply = ACTIVE_STAFF,
  owner = 'worker-1',
  appearance = 'A',
  pages = [{ route: 'pages/staff/schedule' }, { route: 'pages/staff/edit' }],
  nowMs = Date.parse('2026-12-30T07:00:00.000Z'),
  requestOverride = null,
} = {}) {
  const ref = (value) => ({ value })
  const computed = (fn) => ({ get value() { return fn() } })
  const calls = []
  const navCalls = []
  const storageWrites = []
  const loadHandlers = []

  const requestForStaff = async (role, path, options = {}) => {
    calls.push(plain({ role: role?.role, roleVersion: role?.role_version, path, ...options }))
    if (requestOverride) return requestOverride(path, options, () => consumeReply())
    return consumeReply()
  }

  async function consumeReply() {
    assert.ok(replies.length > 0, 'unexpected request without queued reply')
    const next = replies.shift()
    const value = typeof next === 'function' ? await next() : await next
    if (value instanceof Error) throw value
    return value
  }

  const scheduleApi = evaluateModule(
    'request/staff-schedule-edit.js',
    { requestForStaff, positiveInt: accountHelpers.positiveInt, parseTimestamp: accountHelpers.parseTimestamp },
    'readStaffScheduleEdit, previewStaffScheduleEdit, confirmStaffScheduleEdit',
  )

  let capturedReset = null
  let capturedLoad = null
  const ready = ref(false)
  const loading = ref(false)
  const error = ref('')
  let visible = false
  let gen = 0
  let activeCtx = null
  let activeRole = roleReply

  function makeCtx(ticket, roleObj) {
    const isCtxCurrent = () => visible && ticket === gen && roleObj?.role === 'staff' && roleObj?.can_enter === true
    return {
      role: roleObj,
      owner,
      current: isCtxCurrent,
      async request(fn, ...args) {
        if (!isCtxCurrent()) throw Object.assign(new Error('role changed'), { code: 'role_changed' })
        const result = await fn(roleObj, ...args)
        if (!isCtxCurrent()) throw Object.assign(new Error('role changed'), { code: 'role_changed' })
        return result
      },
    }
  }

  async function reload() {
    if (!visible) return
    const ticket = ++gen
    activeCtx = null
    ready.value = false
    loading.value = true
    error.value = ''
    capturedReset?.()
    if (!activeRole || activeRole.role !== 'staff' || activeRole.can_enter !== true) {
      loading.value = false
      error.value = '请先以服务人员身份进入'
      return
    }
    const ctx = makeCtx(ticket, activeRole)
    try {
      await capturedLoad?.(ctx)
      if (!ctx.current()) return
      activeCtx = ctx
      ready.value = true
    } catch (err) {
      if (!ctx.current()) return
      activeCtx = null
      ready.value = false
      error.value = err?.code === 'role_changed' ? '身份已变化，请重新进入' : '暂时无法读取排班，请重试'
      capturedReset?.()
    } finally {
      if (ticket === gen) loading.value = false
    }
  }

  function useStaffScope(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      ready,
      loading,
      error,
      reload,
      current: () => (visible && ready.value && activeCtx && activeCtx.current() ? activeCtx : null),
    }
  }

  const fakeDate = class extends Date {
    constructor(...args) { super(...(args.length ? args : [nowMs])) }
    static now() { return nowMs }
  }

  const uni = {
    navigateTo: (opts) => navCalls.push({ method: 'navigateTo', ...opts }),
    navigateBack: (opts) => navCalls.push({ method: 'navigateBack', ...opts }),
    redirectTo: (opts) => navCalls.push({ method: 'redirectTo', ...opts }),
    setStorageSync: (k, v) => storageWrites.push({ k, v }),
  }

  const baseContext = {
    ref,
    shallowRef: ref,
    computed,
    onLoad: (fn) => loadHandlers.push(fn),
    useStaffScope,
    ...scheduleApi,
    DAY_MS,
    localTime,
    Date: fakeDate,
    uni,
    getCurrentPages: () => pages,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
    LiveShift: {},
    LiveEditor: {},
  }

  const logic = evaluateModule(LOGIC_FILE, baseContext, LOGIC_NAMES)
  const ui =
    kind === 'schedule'
      ? evaluateVue(SCHEDULE_PAGE, { ...baseContext, useLiveSchedule: logic.useLiveSchedule }, SCHEDULE_NAMES)
      : evaluateVue(EDIT_PAGE, { ...baseContext, useLiveShiftEditor: logic.useLiveShiftEditor }, EDIT_NAMES)

  return {
    ...ui,
    logic,
    calls,
    navCalls,
    storageWrites,
    gets: () => calls.filter((c) => c.path === 'staff/schedule/edit'),
    previews: () => calls.filter((c) => c.path === 'staff/schedule/preview'),
    confirms: () => calls.filter((c) => c.path === 'staff/schedule/confirm'),
    setRole: (role) => { activeRole = role },
    load: (query) => loadHandlers.forEach((fn) => fn(query)),
    show: async () => { visible = true; await reload() },
    hide: () => { visible = false; gen += 1; activeCtx = null; ready.value = false; loading.value = false; capturedReset?.() },
    unload: () => { visible = false; gen += 1; activeCtx = null; ready.value = false; loading.value = false; capturedReset?.() },
  }
}

test('compile-time isolation keeps API build free of preview imports, console, and storage writes', () => {
  for (const file of [SCHEDULE_PAGE, EDIT_PAGE]) {
    const apiBuild = readClean(file, false)
    assert.doesNotMatch(apiBuild, /@\/store\/staff\.js|@\/store\/local\.js|@\/utils\/schedule\.js|@\/utils\/booking\.js/)
    assert.doesNotMatch(apiBuild, /schedule_second|edit_second|PEIZHEN_PREVIEW/)
    assert.doesNotMatch(apiBuild, /\bconsole\.|setStorageSync|getStorageSync/)
    assert.match(apiBuild, /live-shifts\.js/)

    const previewBuild = readClean(file, true)
    assert.match(previewBuild, /useStaff/)
    assert.doesNotMatch(previewBuild, /live-shifts\.js|live_shift\.vue|live_editor\.vue/)
  }
  const logicCode = readClean(LOGIC_FILE, false)
  assert.doesNotMatch(logicCode, /\bconsole\.|setStorageSync|getStorageSync|@\/store\/|@\/mock\//)
  assert.match(logicCode, /from '\.\/live-scope\.js'/)
})

test('daily schedule defaults to Beijing today, allows active/resting staff, switches dates, and guards navigation', async () => {
  // 2026-12-30T16:30:00.000Z is 2026-12-31 00:30 in Beijing time (UTC+8).
  const h = createHarness({
    kind: 'schedule',
    nowMs: Date.parse('2026-12-30T16:30:00.000Z'),
    roleReply: RESTING_STAFF,
    replies: [
      makePage({ day: '2026-12-31', source: 'none', state: 'unset', slots: [] }),
      makePage({ day: '2027-01-01', source: 'date', state: 'scheduled', slots: [makeSlot('08:00', '12:00'), makeSlot('12:00', '24:00', [4, 99])] }),
      makePage({ day: '2026-12-31', source: 'weekly', state: 'rest', slots: [] }),
    ],
  })
  await h.show()
  assert.equal(h.selectedDay.value, '2026-12-31')
  assert.equal(h.isToday.value, true)
  assert.equal(h.weekdayLabel.value, '周四')
  assert.equal(h.schedule.value.sourceLabel, '未设置')
  assert.equal(h.schedule.value.stateLabel, '暂未设置')
  assert.equal(h.gets()[0].roleVersion, RESTING_STAFF.role_version)

  // Step forward across year boundary.
  assert.equal(await h.stepDate(1), true)
  assert.equal(h.selectedDay.value, '2027-01-01')
  assert.equal(h.isToday.value, false)
  assert.equal(h.weekdayLabel.value, '周五')
  assert.equal(h.schedule.value.sourceLabel, '单日排班')
  assert.equal(h.schedule.value.slots[0].serviceText, '不限服务项目')
  assert.equal(h.schedule.value.slots[1].end, '24:00')
  assert.equal(h.schedule.value.slots[1].serviceText, '门诊陪同、历史/已移除项目 #99')
  assert.equal(h.schedule.value.hasUnknownServices, true)

  // Explicit navigation to date and weekly editor (ISO weekday 5 = Friday).
  assert.equal(h.openEdit(false), true)
  assert.equal(h.openEdit(true), true)
  assert.deepEqual(h.navCalls, [
    { method: 'navigateTo', url: '/pages/staff/edit?day=2027-01-01' },
    { method: 'navigateTo', url: '/pages/staff/edit?day=5' },
  ])

  // Invalid date picker input rejected without API calls.
  assert.equal(await h.selectDate('2027-02-29'), false)
  assert.equal(h.gets().length, 2)

  // Return to today.
  assert.equal(await h.stepDate(-1), true)
  assert.equal(h.selectedDay.value, '2026-12-31')
  assert.equal(h.schedule.value.stateLabel, '全天休息')
  assert.equal(h.storageWrites.length, 0)

  // Non-staff role is blocked with zero reads.
  const denied = createHarness({ kind: 'schedule', roleReply: BUYER_ROLE })
  await denied.show()
  assert.equal(denied.ready.value, false)
  assert.ok(denied.error.value.length > 0)
  assert.equal(denied.gets().length, 0)
})

test('daily schedule drops late read responses after rapid date switch or hide', async () => {
  const first = delayed(makePage({ day: '2026-12-30', source: 'weekly', state: 'scheduled', slots: [makeSlot('08:00', '09:00')] }))
  const h = createHarness({
    kind: 'schedule',
    replies: [
      makePage({ day: '2026-12-30' }),
      first.handler,
      makePage({ day: '2027-01-02', source: 'date', state: 'scheduled', slots: [makeSlot('13:00', '18:00')] }),
    ],
  })
  await h.show()
  const slow = h.selectDate('2026-12-30')
  await first.started
  assert.equal(await h.selectDate('2027-01-02'), true)
  first.release()
  assert.equal(await slow, false)
  assert.equal(h.selectedDay.value, '2027-01-02')
  assert.equal(h.schedule.value.slots[0].start, '13:00')

  h.hide()
  assert.equal(h.schedule.value, null)
})

test('editor strictly validates ?day query and issues zero requests for invalid params', async () => {
  const badQueries = [
    undefined,
    null,
    {},
    { day: '' },
    { day: '0' },
    { day: '8' },
    { day: '01' },
    { day: 3 },
    { day: '2027-02-29' },
    { day: '2028-02-30' },
    { day: '2028-02-29', user_no: 'other' },
    { day: '3', weekly: '1' },
    { date: '1767052800000', weekly: '0' },
  ]
  for (const query of badQueries) {
    const h = createHarness({ kind: 'edit' })
    h.load(query)
    await h.show()
    assert.equal(h.routeInvalid.value, true)
    assert.equal(h.editorView.value, null)
    assert.equal(h.calls.length, 0)
  }

  for (const good of ['1', '7', '2028-02-29']) {
    const h = createHarness({ kind: 'edit', replies: [makePage({ day: good })] })
    h.load({ day: good })
    await h.show()
    assert.equal(h.routeInvalid.value, false)
    assert.equal(h.routeDay.value, good)
    assert.equal(h.gets().length, 1)
  }
})

test('invalid drafts are rejected locally and unknown services never silently broaden to all', async () => {
  const h = createHarness({
    kind: 'edit',
    replies: [makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', slots: [makeSlot('09:00', '11:00', [4, 99])] })],
  })
  h.load({ day: DATE_DAY })
  await h.show()

  // Cannot restore a weekly-sourced date.
  assert.equal(h.setMode('restore'), false)
  assert.equal(await h.requestPreview(), false)

  // Unknown service ID #99 must block preview rather than auto-broadening.
  assert.equal(h.editorView.value.hasUnknownServices, true)
  assert.equal(await h.requestPreview(), false)
  assert.match(h.formError.value, /#99/)
  assert.equal(h.previews().length, 0)

  // Removing unknown service ID keeps slot restricted to [4].
  assert.equal(h.removeUnknownService(0, 99), true)
  assert.equal(h.draftSlots.value[0].restricted, true)
  assert.deepEqual(plain(h.draftSlots.value[0].serviceIds), [4])

  // Removing the last service ID keeps restricted=true and blocks preview.
  assert.equal(h.toggleSlotService(0, 4), true)
  assert.equal(h.draftSlots.value[0].restricted, true)
  assert.deepEqual(plain(h.draftSlots.value[0].serviceIds), [])
  assert.equal(await h.requestPreview(), false)
  assert.equal(h.previews().length, 0)

  // Restore valid service restriction, then check invalid times & overlaps.
  assert.equal(h.toggleSlotService(0, 7), true)
  assert.equal(h.setSlotStart(0, '24:00'), true)
  assert.equal(await h.requestPreview(), false)
  assert.equal(h.setSlotStart(0, '11:00'), true)
  assert.equal(h.setSlotEnd(0, '11:00'), true)
  assert.equal(await h.requestPreview(), false)
  assert.equal(h.setSlotEnd(0, '24:01'), true)
  assert.equal(await h.requestPreview(), false)

  // Overlapping slots blocked without auto-adjustment.
  assert.equal(h.setSlotStart(0, '09:00'), true)
  assert.equal(h.setSlotEnd(0, '12:00'), true)
  assert.equal(h.addSlot(), true)
  assert.equal(h.setSlotStart(1, '11:30'), true)
  assert.equal(h.setSlotEnd(1, '14:00'), true)
  assert.equal(await h.requestPreview(), false)
  assert.match(h.formError.value, /重叠/)
  assert.equal(h.draftSlots.value[1].start, '11:30')

  // Empty work slots blocked.
  assert.equal(h.removeSlot(1), true)
  assert.equal(h.removeSlot(0), true)
  assert.equal(await h.requestPreview(), false)
  assert.equal(h.previews().length, 0)
  assert.equal(h.confirms().length, 0)
})

test('adding a slot finds a real free gap in merged ranges and refuses a full day', async () => {
  async function draft(ranges) {
    const h = createHarness({ kind: 'edit', replies: [makePage({ state: 'rest', slots: [] })] })
    h.load({ day: DATE_DAY })
    await h.show()
    for (const [index, [start, end]] of ranges.entries()) {
      assert.equal(h.addSlot(), true)
      assert.equal(h.setSlotStart(index, start), true)
      assert.equal(h.setSlotEnd(index, end), true)
    }
    return h
  }

  for (const [ranges, expected] of [
    [[], ['09:00', '12:00']],
    [[['00:00', '08:00'], ['18:00', '24:00']], ['08:00', '10:00']],
    [[['00:00', '08:00'], ['09:00', '24:00']], ['08:00', '09:00']],
    [[['00:00', '12:00'], ['01:00', '02:00'], ['12:00', '14:00'], ['15:00', '24:00']], ['14:00', '15:00']],
    [[['08:00', '20:00'], ['09:00', '10:00']], ['20:00', '22:00']],
    [[['06:00', '24:00'], ['07:00', '08:00']], ['04:00', '06:00']],
  ]) {
    const h = await draft(ranges)
    assert.equal(h.addSlot(), true)
    const added = h.draftSlots.value.at(-1)
    assert.deepEqual([added.start, added.end], expected)
  }

  for (const ranges of [
    [['00:00', '24:00']],
    [['00:00', '12:00'], ['12:00', '24:00']],
    [['00:00', '15:00'], ['10:00', '24:00']],
  ]) {
    const h = await draft(ranges)
    assert.equal(h.addSlot(), false)
    assert.match(h.formError.value, /排满/)
    assert.equal(h.draftSlots.value.length, ranges.length)
  }
})

test('work edit supports multiple adjacent slots incl. 24:00, affected segments, contact_required, explicit confirm, and read-back', async () => {
  const affected = [
    { kind: 'held', from: '2028-02-29T01:00:00.000Z', to: '2028-02-29T02:00:00.000Z' },
    { kind: 'payment_unknown', from: '2028-02-29T03:00:00.000Z', to: '2028-02-29T04:00:00.000Z' },
    { kind: 'invited', from: '2028-02-29T05:00:00.000Z', to: '2028-02-29T06:00:00.000Z' },
    { kind: 'accepted', from: '2028-02-29T07:00:00.000Z', to: '2028-02-29T08:00:00.000Z' },
    { kind: 'serving', from: '2028-02-29T15:30:00.000Z', to: '2028-02-29T16:30:00.000Z' },
  ]
  const expectedSlots = [
    makeSlot('08:00', '12:00', [4, 7]),
    makeSlot('12:00', '24:00', null),
  ]
  const quote = makePreview({
    day: DATE_DAY,
    source: 'date',
    state: 'scheduled',
    mode: 'work',
    slots: expectedSlots,
    affected,
    contact_required: true,
    version: V1,
  })
  const h = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', slots: [makeSlot('09:00', '11:00', [4])] }),
      quote,
      makeSaved(quote, V2),
      makePage({ day: DATE_DAY, source: 'date', state: 'scheduled', slots: expectedSlots, version: V2 }),
    ],
  })
  h.load({ day: DATE_DAY })
  await h.show()

  assert.equal(h.setSlotStart(0, '08:00'), true)
  assert.equal(h.setSlotEnd(0, '12:00'), true)
  assert.equal(h.toggleSlotService(0, 7), true)
  assert.equal(h.addSlot(), true)
  assert.equal(h.draftSlots.value[1].start, '12:00')
  assert.equal(h.setSlotEnd(1, '24:00'), true)

  assert.equal(await h.requestPreview(), true)
  assert.equal(h.previewView.value.affectedCount, 5)
  assert.equal(h.previewView.value.contactRequired, true)
  assert.equal(h.previewView.value.affected[0].rangeText, '2028-02-29 09:00 – 10:00')
  assert.equal(h.previewView.value.affected[4].rangeText, '2028-02-29 23:30 至 2028-03-01 00:30')
  assert.equal(h.confirms().length, 0)

  // Opening confirm panel does not send POST yet.
  assert.equal(h.openConfirm(), true)
  assert.equal(h.confirmOpen.value, true)
  assert.equal(h.confirms().length, 0)

  assert.equal(await h.confirmSave(), true)
  assert.deepEqual(h.previews()[0].data, { day: DATE_DAY, version: V1, mode: 'work', slots: expectedSlots })
  assert.deepEqual(h.confirms()[0].data, { day: DATE_DAY, version: V1, mode: 'work', slots: expectedSlots, confirmation: C1 })
  assert.equal(h.gets().length, 2)
  assert.equal(h.needsVerification.value, false)
  assert.equal(h.noticeTone.value, 'success')
  assert.match(h.notice.value, /5 段/)
  assert.match(h.notice.value, /未自动调整/)
  assert.equal(h.storageWrites.length, 0)
})

test('date restore submits empty slots while preserving retired weekly service restrictions on preview and read-back', async () => {
  const retiredSlots = [makeSlot('09:00', '12:00', [88])]
  const quote = makePreview({
    day: DATE_DAY,
    source: 'weekly',
    state: 'scheduled',
    mode: 'restore',
    slots: retiredSlots,
    affected: [],
    contact_required: false,
    version: V1,
  })
  const h = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: DATE_DAY, source: 'date', state: 'rest', slots: [], version: V1 }),
      quote,
      makeSaved(quote, V2),
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', slots: retiredSlots, version: V2 }),
    ],
  })
  h.load({ day: DATE_DAY })
  await h.show()
  assert.equal(h.editorView.value.canRestore, true)
  assert.equal(h.setMode('restore'), true)
  assert.equal(await h.requestPreview(), true)
  assert.equal(h.previewView.value.hasUnknownServices, true)
  assert.equal(h.previewView.value.slots[0].serviceText, '历史/已移除项目 #88')
  assert.equal(h.openConfirm(), true)
  assert.equal(await h.confirmSave(), true)

  assert.deepEqual(h.previews()[0].data, { day: DATE_DAY, version: V1, mode: 'restore', slots: [] })
  assert.deepEqual(h.confirms()[0].data, { day: DATE_DAY, version: V1, mode: 'restore', slots: [], confirmation: C1 })
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.editorView.value.source, 'weekly')
  assert.equal(h.editorView.value.slots[0].serviceText, '历史/已移除项目 #88')
})

test('weekly rest edit invalidates preview on mutation and prevents double confirm', async () => {
  const restQuote = makePreview({ day: WEEK_DAY, source: 'weekly', state: 'rest', mode: 'rest', slots: [], version: V1 })
  const gate = delayed(makeSaved(restQuote, V2))
  const h = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: WEEK_DAY, source: 'weekly', state: 'scheduled', slots: [makeSlot('09:00', '11:00')] }),
      restQuote,
      restQuote,
      gate.handler,
      makePage({ day: WEEK_DAY, source: 'weekly', state: 'rest', slots: [], version: V2 }),
    ],
  })
  h.load({ day: WEEK_DAY })
  await h.show()
  assert.equal(h.setMode('rest'), true)
  assert.equal(await h.requestPreview(), true)

  // Changing draft clears preview and blocks openConfirm/confirmSave.
  assert.equal(h.setMode('work'), true)
  assert.equal(h.previewView.value, null)
  assert.equal(h.openConfirm(), false)
  assert.equal(await h.confirmSave(), false)
  assert.equal(h.confirms().length, 0)

  // Re-preview rest and fire two concurrent confirms: only one POST is sent.
  assert.equal(h.setMode('rest'), true)
  assert.equal(await h.requestPreview(), true)
  assert.equal(h.openConfirm(), true)
  const first = h.confirmSave()
  const second = h.confirmSave()
  await gate.started
  assert.equal(h.confirms().length, 1)
  gate.release()
  await Promise.all([first, second])
  assert.equal(h.confirms().length, 1)
  assert.equal(h.noticeTone.value, 'success')
})

test('conflict, confirmation_required, unverified receipt, read-back drift, and hide never retry or leak raw errors', async () => {
  // 409 conflict triggers read-back and requires explicit acknowledgement.
  const restQuote = makePreview({ day: DATE_DAY, source: 'date', state: 'rest', mode: 'rest', slots: [] })
  const conflict = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', version: V1 }),
      restQuote,
      Object.assign(new Error('raw secret db trace'), { code: 'schedule_changed', statusCode: 409 }),
      makePage({ day: DATE_DAY, source: 'date', state: 'scheduled', slots: [makeSlot('10:00', '12:00')], version: V2 }),
    ],
  })
  conflict.load({ day: DATE_DAY })
  await conflict.show()
  assert.equal(conflict.setMode('rest'), true)
  assert.equal(await conflict.requestPreview(), true)
  assert.equal(conflict.openConfirm(), true)
  await conflict.confirmSave()
  assert.equal(conflict.confirms().length, 1)
  assert.equal(conflict.gets().length, 2)
  assert.equal(conflict.needsVerification.value, true)
  assert.equal(conflict.noticeTone.value, 'warning')
  assert.doesNotMatch(conflict.notice.value, /raw secret/)
  assert.equal(conflict.acknowledgeVerification(), true)
  assert.equal(conflict.needsVerification.value, false)

  // confirmation_required never retries POST.
  const refreshed = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', version: V1 }),
      restQuote,
      Object.assign(new Error('session renewed'), { code: 'confirmation_required' }),
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', version: V1 }),
    ],
  })
  refreshed.load({ day: DATE_DAY })
  await refreshed.show()
  assert.equal(refreshed.setMode('rest'), true)
  assert.equal(await refreshed.requestPreview(), true)
  assert.equal(refreshed.openConfirm(), true)
  await refreshed.confirmSave()
  assert.equal(refreshed.confirms().length, 1)
  assert.equal(refreshed.needsVerification.value, true)
  assert.match(refreshed.notice.value, /未自动重发/)

  // Read-back drift after valid receipt flags needsVerification instead of claiming success.
  const drift = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', version: V1 }),
      restQuote,
      makeSaved(restQuote, V2),
      makePage({ day: DATE_DAY, source: 'date', state: 'scheduled', slots: [makeSlot('14:00', '16:00')], version: '3'.repeat(64) }),
    ],
  })
  drift.load({ day: DATE_DAY })
  await drift.show()
  assert.equal(drift.setMode('rest'), true)
  assert.equal(await drift.requestPreview(), true)
  assert.equal(drift.openConfirm(), true)
  await drift.confirmSave()
  assert.equal(drift.needsVerification.value, true)
  assert.equal(drift.noticeTone.value, 'warning')
  assert.match(drift.notice.value, /不一致/)

  // Hide during in-flight confirm clears everything and ignores late completion.
  const confirmGate = delayed(makeSaved(restQuote, V2))
  const hidden = createHarness({
    kind: 'edit',
    replies: [
      makePage({ day: DATE_DAY, source: 'weekly', state: 'scheduled', version: V1 }),
      restQuote,
      confirmGate.handler,
    ],
  })
  hidden.load({ day: DATE_DAY })
  await hidden.show()
  assert.equal(hidden.setMode('rest'), true)
  assert.equal(await hidden.requestPreview(), true)
  assert.equal(hidden.openConfirm(), true)
  const inflight = hidden.confirmSave()
  await confirmGate.started
  hidden.hide()
  assert.equal(hidden.editorView.value, null)
  assert.equal(hidden.previewView.value, null)
  assert.equal(hidden.submitting.value, false)
  confirmGate.release()
  await inflight
  assert.equal(hidden.editorView.value, null)
  assert.equal(hidden.notice.value, '')
  assert.equal(hidden.gets().length, 1)
})
