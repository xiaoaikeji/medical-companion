import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localTime, money } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const DETAIL_PAGE = 'pages/staff/detail.vue'
const LIVE_COMPONENT = 'pages/staff/components/live_detail.vue'
const LIVE_LOGIC = 'pages/staff/live-detail.js'

const ORDER_NO = '000012345678'
const ATTEMPT_NO = '000000000001'
const OTHER_ORDER_NO = '261229000999'
const OTHER_ATTEMPT_NO = '261229000888'

const BASE_NOW_MS = Date.parse('2026-12-30T07:00:00.000Z')
const START_AT = '2026-12-31T01:30:00.000Z'
const DEADLINE_AT = '2026-12-30T07:10:00.000Z'
const ARRIVED_AT = '2026-12-31T01:25:00.000Z'
const REPORT_AT = '2026-12-31T02:00:00.000Z'
const STARTED_AT = '2026-12-31T01:35:00.000Z'

const makeRole = (status = 1, digit = 'b') => ({
  role: 'staff',
  role_version: digit.repeat(64),
  status,
  can_enter: status === 1 || status === 4,
})

const makeInvitation = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 0,
  service: '门诊陪同',
  start_at: START_AT,
  deadline: DEADLINE_AT,
  area: '浦东新区',
  hospital: '示例医院',
  patient: '张＊＊',
  commission: { cents: 12000, mode: 'fixed', rate_bps: null, settle_days: 7 },
  ...overrides,
})

const makeAppointment = (overrides = {}) => ({
  number: ORDER_NO,
  attempt_no: ATTEMPT_NO,
  version: 2,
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
    .replace(/^import .*$/gm, '')
    .replace(/^export \{.*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(text + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const code = source(file).split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

const ALL_EXPOSED = [
  'kind', 'ready', 'loading', 'busy', 'error', 'invalidQuery', 'terminalError', 'canRetry',
  'detail', 'expired', 'deadlineLabel', 'deadlineUrgent', 'canRespond', 'resting',
  'notice', 'noticeTone', 'confirming', 'declineReason', 'declineError', 'declineOptions',
  'submittedResult', 'reload', 'goBack', 'openAccept', 'openDecline', 'pickDeclineReason',
  'cancelConfirm', 'submitDecision', 'openTask',
].join(', ')

function createHarness({
  replies = [],
  roleStatus = 1,
  owner = 'staff-user-1',
  authorized = true,
  pages = [{ route: 'pages/staff/home' }, { route: 'pages/staff/detail' }],
  nowMs = BASE_NOW_MS,
  appearance = 'A',
} = {}) {
  const roleReply = ok(makeRole(roleStatus))
  const rt = accountRuntime(
    'staff-orders',
    'readStaffInvitation, readStaffAppointment, answerStaffInvitation',
    [roleReply, ...replies],
    credential(owner),
  )
  rt.profile.value = { user_no: owner }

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
  const navUni = {
    navigateTo: opts => navCalls.push({ method: 'navigateTo', url: opts.url }),
    navigateBack: opts => navCalls.push({ method: 'navigateBack', delta: opts?.delta }),
    redirectTo: opts => navCalls.push({ method: 'redirectTo', url: opts?.url }),
    switchTab: opts => navCalls.push({ method: 'switchTab', url: opts?.url }),
    showToast: opts => toasts.push(opts?.title),
  }

  const ref = value => ({ value })
  const computed = getter => ({ get value() { return getter() } })

  let onLoadHandler = null
  let capturedReset = null
  let capturedLoad = null
  const scopeReady = ref(false)
  const scopeLoading = ref(false)
  const scopeError = ref('')
  let visible = false
  let scopeAuthorized = authorized
  let generation = 0
  let currentCtx = null
  let cachedRole = null
  let rolePromise = null

  function clearScope(nextError = '') {
    generation += 1
    currentCtx = null
    scopeReady.value = false
    scopeLoading.value = false
    scopeError.value = nextError
    capturedReset?.()
  }

  function makeScopeCtx(myGen, roleObj) {
    const frozenRole = Object.freeze({ ...roleObj })
    const isCurrent = () => visible && scopeAuthorized && myGen === generation && rt.profile.value?.user_no === owner
    const ctx = {
      role: frozenRole,
      owner,
      current: isCurrent,
      async request(fn, ...args) {
        if (!isCurrent()) {
          const error = new Error('身份已变化')
          error.code = 'role_changed'
          throw error
        }
        const result = await fn(roleObj, ...args)
        if (!isCurrent()) {
          const error = new Error('身份已变化')
          error.code = 'role_changed'
          throw error
        }
        return result
      },
    }
    return ctx
  }

  async function runScopeReload() {
    if (!visible) return
    clearScope('')
    if (!scopeAuthorized) {
      scopeError.value = '当前不具备服务人员权限，请返回工作台核对'
      return
    }
    const myGen = generation
    scopeLoading.value = true
    try {
      if (!cachedRole) {
        if (!rolePromise) rolePromise = rt.readSessionRole()
        cachedRole = await rolePromise
      }
      if (!visible || !scopeAuthorized || myGen !== generation) return
      const ctx = makeScopeCtx(myGen, cachedRole)
      currentCtx = ctx
      await capturedLoad(ctx)
      if (!visible || !scopeAuthorized || myGen !== generation) return
      scopeLoading.value = false
      scopeReady.value = true
    } catch (err) {
      if (!visible || myGen !== generation) return
      currentCtx = null
      scopeLoading.value = false
      scopeReady.value = false
      scopeError.value = err?.message || '暂时无法加载'
    }
  }

  function useStaffScope(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      ready: scopeReady,
      loading: scopeLoading,
      error: scopeError,
      reload: runScopeReload,
      current: () => (visible && scopeReady.value && scopeAuthorized && currentCtx?.current() ? currentCtx : null),
    }
  }

  const baseCtx = {
    ref,
    shallowRef: ref,
    computed,
    onLoad: fn => { onLoadHandler = fn },
    useStaffScope,
    readStaffInvitation: rt.readStaffInvitation,
    readStaffAppointment: rt.readStaffAppointment,
    answerStaffInvitation: rt.answerStaffInvitation,
    localTime,
    money,
    uni: navUni,
    getCurrentPages: () => pages,
    Date: FakeDate,
    setInterval: fakeSetInterval,
    clearInterval: fakeClearInterval,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }

  const { useLiveStaffDetail } = evaluateModule(LIVE_LOGIC, baseCtx, 'useLiveStaffDetail, DECLINE_REASONS')
  const vm = evaluateVue(DETAIL_PAGE, { ...baseCtx, useLiveStaffDetail }, ALL_EXPOSED)

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...rt,
    ...vm,
    navCalls,
    toasts,
    scopeReady,
    scopeLoading,
    scopeError,
    activeTimerCount: () => timers.size,
    advanceMs(ms) {
      clockMs += ms
      for (const entry of [...timers.values()]) entry.fn()
    },
    setClockMs(ms) { clockMs = ms },
    loadQuery(query) { onLoadHandler?.(query) },
    async show() {
      visible = true
      await runScopeReload()
    },
    triggerScopeReload() {
      return runScopeReload()
    },
    hide() {
      visible = false
      clearScope('')
    },
    unload() {
      visible = false
      scopeAuthorized = false
      clearScope('页面已关闭')
    },
    revokeRole() {
      scopeAuthorized = false
      currentCtx = null
      scopeReady.value = false
    },
    paths: () => rt.calls.map(pathOf),
    gets: () => rt.calls.filter(c => c.method === 'GET'),
    posts: () => rt.calls.filter(c => c.method === 'POST'),
  }
}

test('exact onLoad query validation supports leading zeros and blocks tampered/extra params', async () => {
  const valid = createHarness({ replies: [ok(makeInvitation())] })
  valid.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await valid.show()
  assert.equal(valid.invalidQuery.value, false)
  assert.equal(valid.ready.value, true)
  assert.equal(valid.paths()[1], 'staff/invitations/' + ORDER_NO + '/' + ATTEMPT_NO)
  assert.equal(valid.detail.value.number, ORDER_NO)
  assert.equal(valid.detail.value.attemptNo, ATTEMPT_NO)
  valid.hide()
  assert.equal(valid.activeTimerCount(), 0)

  const badQueries = [
    undefined,
    {},
    { kind: 'invitation', no: ORDER_NO },
    { kind: 'other', no: ORDER_NO, attempt: ATTEMPT_NO },
    { kind: 'invitation', no: '12345678', attempt: ATTEMPT_NO },
    { kind: 'invitation', no: ORDER_NO + '9', attempt: ATTEMPT_NO },
    { kind: 'invitation', no: Number('123456789012'), attempt: ATTEMPT_NO },
    { kind: 'appointment', no: ORDER_NO, attempt: '00000000000a' },
    { kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO, role: 'staff' },
    { kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO, version: '0' },
    { kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO, phone: '13800000000' },
  ]
  for (const query of badQueries) {
    const h = createHarness({ replies: [ok(makeInvitation())] })
    h.loadQuery(query)
    await h.show()
    assert.equal(h.invalidQuery.value, true)
    assert.equal(h.ready.value, false)
    assert.equal(h.detail.value, null)
    assert.equal(h.gets().length, 1) // only /session/role from scope stub
    assert.equal(h.posts().length, 0)
    assert.equal(h.canRetry.value, false)
    assert.ok(h.error.value.length > 0)
    assert.equal(h.goBack(), true)
    assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 1 }])
  }
})

test('invitation displays scoped masked fields, Beijing time, money(cents), and resting status', async () => {
  const fixed = createHarness({
    roleStatus: 4,
    replies: [ok(makeInvitation({
      contact: { name: '泄露姓名', phone: '13999999999' },
      address: '不应出现的地址',
      remark: '不应出现的备注',
      commission: { cents: 12000, mode: 'fixed', rate_bps: null, settle_days: 7 },
    }))],
  })
  fixed.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await fixed.show()
  assert.equal(fixed.resting.value, true)
  assert.equal(fixed.canRespond.value, true)
  assert.equal(fixed.detail.value.patient, '张＊＊')
  assert.equal(fixed.detail.value.startAtText, localTime(Date.parse(START_AT)))
  assert.equal(fixed.detail.value.deadlineText, localTime(Date.parse(DEADLINE_AT)))
  assert.equal(fixed.detail.value.commission.amountText, money(12000))
  assert.equal(fixed.detail.value.commission.ruleText, '按单固定计佣')
  assert.equal(fixed.detail.value.commission.settleText, '预计完单后 7 天结算')
  assert.equal('contact' in fixed.detail.value, false)
  assert.equal('phone' in fixed.detail.value, false)
  assert.equal('address' in fixed.detail.value, false)
  assert.equal('remark' in fixed.detail.value, false)
  assert.equal('version' in fixed.detail.value, false)
  assert.equal(fixed.writes.length, 0)
  fixed.hide()

  const rate = createHarness({
    replies: [ok(makeInvitation({
      hospital: null,
      commission: { cents: 12350, mode: 'rate', rate_bps: 7550, settle_days: 0 },
    }))],
  })
  rate.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await rate.show()
  assert.equal(rate.detail.value.hospital, null)
  assert.equal(rate.detail.value.commission.amountText, money(12350))
  assert.equal(rate.detail.value.commission.ruleText, '按比例计佣（75.5%）')
  assert.equal(rate.detail.value.commission.settleText, '完单后按规则结算')
  rate.hide()

  const emptyComm = createHarness({
    replies: [ok(makeInvitation({ commission: null }))],
  })
  emptyComm.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await emptyComm.show()
  assert.equal(emptyComm.detail.value.commission, null)
  emptyComm.hide()

  // unmasked patient must be rejected
  const leaked = createHarness({ replies: [ok(makeInvitation({ patient: '张真实' }))] })
  leaked.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await leaked.show()
  assert.equal(leaked.detail.value, null)
  assert.equal(leaked.ready.value, false)
  assert.equal(leaked.canRetry.value, true)
  assert.equal(leaked.activeTimerCount(), 0)
})

test('multiline booking place fields open in invitation and appointment detail', async () => {
  for (const [kind, make] of [['invitation', makeInvitation], ['appointment', makeAppointment]]) {
    const h = createHarness({
      replies: [ok(make({ hospital: '示例医院\r\n门诊楼', address: '示例小区\r\n2 栋' }))],
    })
    h.loadQuery({ kind, no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.ready.value, true)
    assert.equal(h.detail.value.hospital, '示例医院\n门诊楼')
    assert.equal(h.detail.value.address, kind === 'appointment' ? '示例小区\n2 栋' : undefined)
    h.hide()

    const bad = createHarness({ replies: [ok(make({ hospital: '示例\u0000医院' }))] })
    bad.loadQuery({ kind, no: ORDER_NO, attempt: ATTEMPT_NO })
    await bad.show()
    assert.equal(bad.detail.value, null)
    assert.equal(bad.ready.value, false)
  }
})

test('invitation expiry blocks actions, closes open confirmation, and stops timer', async () => {
  const alreadyExpired = createHarness({
    nowMs: Date.parse(DEADLINE_AT),
    replies: [ok(makeInvitation())],
  })
  alreadyExpired.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await alreadyExpired.show()
  assert.equal(alreadyExpired.expired.value, true)
  assert.equal(alreadyExpired.deadlineLabel.value, '已截止')
  assert.equal(alreadyExpired.canRespond.value, false)
  assert.equal(alreadyExpired.openAccept(), false)
  assert.equal(alreadyExpired.openDecline(), false)
  assert.equal(alreadyExpired.activeTimerCount(), 0)

  const ticking = createHarness({
    nowMs: Date.parse(DEADLINE_AT) - 2000,
    replies: [ok(makeInvitation())],
  })
  ticking.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await ticking.show()
  assert.equal(ticking.deadlineUrgent.value, true)
  assert.equal(ticking.activeTimerCount(), 1)
  assert.equal(ticking.openDecline(), true)
  assert.equal(ticking.confirming.value, 'decline')
  ticking.advanceMs(2500)
  assert.equal(ticking.expired.value, true)
  assert.equal(ticking.confirming.value, '')
  assert.equal(ticking.canRespond.value, false)
  assert.equal(ticking.activeTimerCount(), 0)
  assert.equal(await ticking.submitDecision(), false)
  assert.equal(ticking.posts().length, 0)
  assert.match(ticking.notice.value, /截止/)
})

test('explicit accept passes version 0, clears old detail, never renders assignment, and returns to workbench', async () => {
  const h = createHarness({
    replies: [
      ok(makeInvitation({ version: 0 })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, result: 'accepted' }),
    ],
  })
  h.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  assert.equal(h.openAccept(), true)
  assert.equal(h.confirming.value, 'accept')
  assert.equal(h.posts().length, 0)
  assert.equal(await h.submitDecision(), true)
  assert.equal(h.posts().length, 1)
  assert.equal(h.paths().at(-1), 'staff/invitations/' + ORDER_NO + '/' + ATTEMPT_NO + '/response')
  assert.deepEqual(plain(h.posts()[0].data), { version: 0, decision: 'accept' })
  assert.equal(h.detail.value, null)
  assert.equal(h.submittedResult.value, 'accepted')
  assert.equal(h.ready.value, false)
  assert.equal(h.canRespond.value, false)
  assert.equal(h.activeTimerCount(), 0)
  assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 1 }])
  assert.equal(h.writes.length, 0)

  // alone on page stack -> redirectTo workbench
  const solo = createHarness({
    pages: [{ route: 'pages/staff/detail' }],
    replies: [
      ok(makeInvitation({ version: 0 })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, result: 'accepted' }),
    ],
  })
  solo.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await solo.show()
  assert.equal(solo.openAccept(), true)
  assert.equal(await solo.submitDecision(), true)
  assert.deepEqual(solo.navCalls, [{ method: 'redirectTo', url: '/pages/staff/home' }])
})

test('返回工作台会跳过中间页面，找不到时直达已注册的接口工作台', () => {
  const routes = (...names) => names.map(route => ({ route }))
  const deep = createHarness({ pages: routes('pages/staff/home', 'pages/staff/leave', 'pages/staff/detail') })
  deep.goBack()
  assert.deepEqual(deep.navCalls, [{ method: 'navigateBack', delta: 2 }])
  const direct = createHarness({ pages: routes('pages/ucenter/index', 'pages/staff/detail') })
  direct.goBack()
  assert.deepEqual(direct.navCalls, [{ method: 'redirectTo', url: '/pages/staff/home' }])
})

test('explicit decline requires mapped reason and returns to workbench on verified receipt', async () => {
  const h = createHarness({
    replies: [
      ok(makeInvitation({ version: 3 })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 4, result: 'declined' }),
    ],
  })
  h.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await h.show()
  assert.equal(h.openDecline(), true)
  assert.equal(await h.submitDecision(), false)
  assert.equal(h.declineError.value, '请选择拒接原因')
  assert.equal(h.posts().length, 0)

  assert.equal(h.pickDeclineReason('free-text'), false)
  assert.equal(h.declineReason.value, '')
  assert.equal(h.pickDeclineReason('travel'), true)
  assert.equal(h.declineError.value, '')
  assert.equal(await h.submitDecision(), true)
  assert.equal(h.posts().length, 1)
  assert.deepEqual(plain(h.posts()[0].data), { version: 3, decision: 'decline', reason: 'travel' })
  assert.equal(h.detail.value, null)
  assert.equal(h.submittedResult.value, 'declined')
  assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 1 }])
})

test('double tap sends only one write and failures lock repeated writes until fresh reload', async () => {
  const gate = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, result: 'accepted' }))
  const dbl = createHarness({
    replies: [ok(makeInvitation({ version: 0 })), gate.handler],
  })
  dbl.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await dbl.show()
  assert.equal(dbl.openAccept(), true)
  assert.equal(dbl.openDecline(), false)
  const first = dbl.submitDecision()
  const second = dbl.submitDecision()
  await gate.started
  assert.equal(dbl.posts().length, 1)
  gate.release()
  assert.deepEqual(await Promise.all([first, second]), [true, false])
  assert.equal(dbl.posts().length, 1)

  // 409 conflict: no raw leak, write locked until fresh reload supplies new version
  const conflict = createHarness({
    replies: [
      ok(makeInvitation({ version: 1 })),
      { statusCode: 409, data: { code: 'version_conflict', message: 'PRIVATE_SERVER_MSG' } },
      ok(makeInvitation({ version: 2 })),
      ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 3, result: 'accepted' }),
    ],
  })
  conflict.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await conflict.show()
  assert.equal(conflict.openAccept(), true)
  assert.equal(await conflict.submitDecision(), false)
  assert.equal(conflict.posts().length, 1)
  assert.equal(conflict.canRespond.value, false)
  assert.equal(conflict.openAccept(), false)
  assert.doesNotMatch(conflict.notice.value, /PRIVATE_SERVER_MSG/)
  assert.equal(conflict.notice.value, '邀请已变化，本次回复未生效，请刷新或返回工作台核对。')

  await conflict.reload()
  assert.equal(conflict.canRespond.value, true)
  assert.equal(conflict.openAccept(), true)
  assert.equal(await conflict.submitDecision(), true)
  assert.deepEqual(plain(conflict.posts()[1].data), { version: 2, decision: 'accept' })

  // 403 / 404 / 422 / confirmation_required / network / unverified receipt
  for (const [reply, expectTerminal, expectTitle] of [
    [{ statusCode: 403, data: { message: 'secret' } }, true, '无权处理该邀请'],
    [{ statusCode: 404, data: { message: 'secret' } }, true, '邀请已失效或已处理'],
    [{ statusCode: 422, data: { message: 'secret' } }, false, ''],
    [{ statusCode: 409, data: { code: 'confirmation_required', message: 'secret' } }, false, ''],
    [Error('offline secret'), false, ''],
    [ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 0, result: 'accepted' }), false, ''],
    [ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, result: 'declined' }), false, ''],
  ]) {
    const h = createHarness({ replies: [ok(makeInvitation({ version: 0 })), reply] })
    h.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.openAccept(), true)
    assert.equal(await h.submitDecision(), false)
    assert.equal(h.posts().length, 1)
    assert.equal(h.navCalls.length, 0)
    assert.equal(h.canRespond.value, false)
    assert.equal(h.submittedResult.value, '')
    if (expectTerminal) {
      assert.equal(h.detail.value, null)
      assert.equal(h.terminalError.value.title, expectTitle)
      assert.doesNotMatch(h.error.value, /secret/)
    } else {
      assert.equal(h.noticeTone.value, 'warning')
      assert.doesNotMatch(h.notice.value, /secret/)
    }
    h.hide()
  }
})

test('wrong pair mismatch and read denial fail closed without leaking raw exceptions', async () => {
  for (const bad of [
    ok(makeInvitation({ number: OTHER_ORDER_NO })),
    ok(makeInvitation({ attempt_no: OTHER_ATTEMPT_NO })),
    { statusCode: 403, data: { message: 'RAW_FORBIDDEN' } },
    { statusCode: 404, data: { message: 'RAW_NOT_FOUND' } },
    { statusCode: 409, data: { code: 'role_changed', message: 'RAW_ROLE' } },
  ]) {
    const h = createHarness({ replies: [bad] })
    h.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
    await h.show()
    assert.equal(h.detail.value, null)
    assert.equal(h.ready.value, false)
    assert.doesNotMatch(h.error.value, /RAW_/)
    assert.ok(h.error.value.length > 0)
  }

  const deniedScope = createHarness({ authorized: false, replies: [] })
  deniedScope.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await deniedScope.show()
  assert.equal(deniedScope.detail.value, null)
  assert.equal(deniedScope.ready.value, false)
  assert.equal(deniedScope.paths().length, 0)
})

test('stale reads, late writes, hide/unload cleanup, and role revocation never mutate or navigate', async () => {
  // late read after hide
  const lateRead = delayed(ok(makeAppointment()))
  const h1 = createHarness({ replies: [lateRead.handler] })
  h1.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  const showing = h1.show()
  await lateRead.started
  h1.hide()
  lateRead.release()
  await showing
  assert.equal(h1.detail.value, null)
  assert.equal(h1.ready.value, false)

  // late read after scope reload must not overwrite fresh detail
  const staleRead = delayed(ok(makeInvitation({ version: 0, area: '旧区域' })))
  const freshRead = ok(makeInvitation({ version: 5, area: '新区域' }))
  const hReload = createHarness({ replies: [staleRead.handler, freshRead] })
  hReload.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  const firstShow = hReload.show()
  await staleRead.started
  await hReload.reload() // ignored while loading
  assert.equal(hReload.gets().length, 2) // session/role + first invitation GET
  await hReload.triggerScopeReload()
  assert.equal(hReload.detail.value.area, '新区域')
  staleRead.release()
  await firstShow
  assert.equal(hReload.detail.value.area, '新区域')
  hReload.hide()

  // late write after hide must not navigate or render success
  const hideWrite = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, result: 'accepted' }))
  const hHideWrite = createHarness({ replies: [ok(makeInvitation({ version: 0 })), hideWrite.handler] })
  hHideWrite.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await hHideWrite.show()
  assert.equal(hHideWrite.openAccept(), true)
  const hideWriting = hHideWrite.submitDecision()
  await hideWrite.started
  hHideWrite.hide()
  hideWrite.release()
  assert.equal(await hideWriting, false)
  assert.equal(hHideWrite.submittedResult.value, '')
  assert.equal(hHideWrite.navCalls.length, 0)
  assert.equal(hHideWrite.detail.value, null)

  // late write after role revocation must not navigate or render success
  const lateWrite = delayed(ok({ number: ORDER_NO, attempt_no: ATTEMPT_NO, version: 1, result: 'accepted' }))
  const h2 = createHarness({ replies: [ok(makeInvitation({ version: 0 })), lateWrite.handler] })
  h2.loadQuery({ kind: 'invitation', no: ORDER_NO, attempt: ATTEMPT_NO })
  await h2.show()
  assert.equal(h2.openAccept(), true)
  const writing = h2.submitDecision()
  await lateWrite.started
  h2.revokeRole()
  lateWrite.release()
  assert.equal(await writing, false)
  assert.equal(h2.submittedResult.value, '')
  assert.equal(h2.navCalls.length, 0)
  h2.unload()
  assert.equal(h2.detail.value, null)
  assert.equal(h2.activeTimerCount(), 0)

  // hide clears private appointment contact/address/remark
  const h3 = createHarness({ replies: [ok(makeAppointment({ remark: '到南门联系' }))] })
  h3.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await h3.show()
  assert.equal(h3.detail.value.contact.phone, '13800001234')
  assert.equal(h3.detail.value.remark, '到南门联系')
  h3.hide()
  assert.equal(h3.detail.value, null)
  assert.equal(h3.ready.value, false)
})

test('入口跟随服务状态，只带原订单和派单编号，重复、离开或撤权后均不可再打开', async () => {
  for (const [status, task] of [['pending_confirmation', 'leave'], ['scheduled', 'leave'],
    ['scheduled', 'arrival'], ['in_service', 'service']]) {
    const h = createHarness({ roleStatus: 4, replies: [ok(makeAppointment({
      status, started_at: status === 'in_service' ? ARRIVED_AT : null,
    }))] })
    h.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
    assert.equal(h.openTask(task), false)
    await h.show()
    assert.equal(h.openTask('leave?next=0'), false)
    assert.equal(h.openTask(status === 'in_service' ? 'leave' : 'service'), false)
    if (status !== 'scheduled') assert.equal(h.openTask('arrival'), false)
    assert.equal(h.openTask(task), true)
    assert.equal(h.openTask(task), false)
    h.hide()
    assert.equal(h.openTask(task), false)
    assert.deepEqual(h.navCalls, [{ method: 'navigateTo', url: '/pages/staff/' + task + '?no=' + ORDER_NO + '&attempt=' + ATTEMPT_NO }])
    assert.equal(h.posts().length, 0)
  }
  const denied = createHarness({ replies: [ok(makeAppointment())] })
  denied.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await denied.show()
  denied.revokeRole()
  assert.equal(denied.openTask('arrival'), false)
  assert.equal(denied.navCalls.length, 0)
})

test('appointments preserve real pending_confirmation, scheduled arrival states, and in_service displays', async () => {
  const pending = createHarness({
    replies: [ok(makeAppointment({
      status: 'pending_confirmation',
      arrival: null,
      started_at: null,
      address: null,
      feedback_required: false,
    }))],
  })
  pending.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await pending.show()
  assert.equal(pending.detail.value.kind, 'appointment')
  assert.equal(pending.detail.value.status, 'pending_confirmation')
  assert.equal(pending.detail.value.statusLabel, '待确认')
  assert.equal(pending.detail.value.arrivalLabel, '未签到')
  assert.equal(pending.detail.value.feedbackRequired, false)
  assert.equal(pending.detail.value.address, null)
  assert.equal(pending.detail.value.contact.name, '李女士')
  assert.equal(pending.canRespond.value, false)
  assert.equal(pending.openAccept(), false)

  const scheduledPending = createHarness({
    replies: [ok(makeAppointment({
      status: 'scheduled',
      arrival: { state: 'pending', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: REPORT_AT, blocked: false },
    }))],
  })
  scheduledPending.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await scheduledPending.show()
  assert.equal(scheduledPending.detail.value.statusLabel, '待服务')
  assert.equal(scheduledPending.detail.value.arrivalLabel, '客服核实中')
  assert.equal(scheduledPending.detail.value.arrival.lateText, '准时到场')

  const scheduledRejected = createHarness({
    replies: [ok(makeAppointment({
      status: 'scheduled',
      arrival: { state: 'rejected', arrived_at: ARRIVED_AT, late_minutes: 12, report_at: REPORT_AT, blocked: true },
    }))],
  })
  scheduledRejected.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await scheduledRejected.show()
  assert.equal(scheduledRejected.detail.value.arrivalLabel, '核实未通过')
  assert.equal(scheduledRejected.detail.value.arrival.blocked, true)
  assert.equal(scheduledRejected.detail.value.arrival.lateText, '较预约晚 12 分钟')
  assert.match(scheduledRejected.detail.value.statusHint, /受限/)

  const scheduledConfirmed = createHarness({
    appearance: 'B',
    replies: [ok(makeAppointment({
      status: 'scheduled',
      arrival: { state: 'confirmed', arrived_at: ARRIVED_AT, late_minutes: 5, report_at: REPORT_AT, blocked: false },
    }))],
  })
  scheduledConfirmed.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await scheduledConfirmed.show()
  assert.equal(scheduledConfirmed.detail.value.statusLabel, '待服务')
  assert.equal(scheduledConfirmed.detail.value.arrivalLabel, '已确认到场')
  assert.equal(scheduledConfirmed.detail.value.arrival.lateText, '较预约晚 5 分钟')
  assert.equal(scheduledConfirmed.detail.value.arrival.arrivedAtText, localTime(Date.parse(ARRIVED_AT)))
  assert.equal(scheduledConfirmed.detail.value.arrival.reportAtText, localTime(Date.parse(REPORT_AT)))
  assert.match(scheduledConfirmed.detail.value.statusHint, /已确认到场/)

  const inService = createHarness({
    appearance: 'C',
    replies: [ok(makeAppointment({
      status: 'in_service',
      arrival: { state: 'started', arrived_at: ARRIVED_AT, late_minutes: 0, report_at: REPORT_AT, blocked: false },
      started_at: STARTED_AT,
      remark: '请提前十分钟到急诊楼',
      feedback_required: true,
    }))],
  })
  inService.loadQuery({ kind: 'appointment', no: ORDER_NO, attempt: ATTEMPT_NO })
  await inService.show()
  assert.equal(inService.detail.value.status, 'in_service')
  assert.equal(inService.detail.value.statusLabel, '服务中')
  assert.equal(inService.detail.value.arrivalLabel, '已验证开始')
  assert.equal(inService.detail.value.startedAtText, localTime(Date.parse(STARTED_AT)))
  assert.equal(inService.detail.value.remark, '请提前十分钟到急诊楼')
  assert.equal(inService.detail.value.feedbackRequired, true)
  assert.equal(inService.activeTimerCount(), 0)
})

test('preview mode stays intact while live API mode stays strictly isolated', () => {
  const preview = source(DETAIL_PAGE, true)
  const live = source(DETAIL_PAGE) + '\n' + source(LIVE_COMPONENT) + '\n' + source(LIVE_LOGIC)

  for (const token of ['useStaffOrder', 'DetailSecond', 'OrderFields', 'custom-staff-lab', '开发预览']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-detail|live_detail|useStaffScope/)

  for (const token of ['useStaffScope', 'readStaffInvitation', 'readStaffAppointment', 'answerStaffInvitation', 'LiveDetail']) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|staff)|\/mock\/|useStaffOrder|DetailSecond|OrderFields|custom-staff-lab|setStorage|getStorage|console\.|checkInStaffAppointment|startStaffAppointment|submitStaffCompletion|recordStaffContact|reportStaffAbsence|开发预览/,
  )
  assert.doesNotMatch(source(LIVE_LOGIC), /\bonShow\b|\bonHide\b|\bonUnload\b/)
})
