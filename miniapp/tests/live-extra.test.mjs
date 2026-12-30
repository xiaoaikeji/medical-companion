import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const page = 'pages/orders/extra.vue'
const logic = 'pages/orders/live-extra.js'
const ORDER_NO = '261229000123'
const SEGMENT_NO = '261229000456'
const SEGMENT_NO_2 = '261229000789'
const BASE_PATH = 'appointments/' + ORDER_NO
const OVERTIME_PATH = BASE_PATH + '/overtime'
const SUPPLEMENTS_PATH = BASE_PATH + '/supplements'
const BUYER = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }

const START_AT = '2027-01-02T01:00:00.000Z'
const END_60 = '2027-01-02T02:00:00.000Z'
const END_30 = '2027-01-02T01:30:00.000Z'
const EXPIRES_AT = '2027-01-02T01:15:00.000Z'

const makeOrder = (overrides = {}) => ({
  id: 1,
  number: ORDER_NO,
  version: 3,
  service_name: '短时陪诊',
  status: 'in_service',
  payment_status: 'paid',
  refund_status: 'none',
  amount_due: 15900,
  paid: 15900,
  refunded: 0,
  scheduled_at: '2027-01-01T23:00:00.000Z',
  created_at: '2027-01-01T10:00:00.000Z',
  completed_at: null,
  ...overrides,
})

const makePlan = (overrides = {}) => ({
  minutes: 60,
  unit_minutes: 30,
  unit_cents: 1800,
  units: 2,
  payable: 3600,
  start_at: START_AT,
  end_at: END_60,
  ...overrides,
})

const makeEmptyOvertime = (overrides = {}) => ({
  number: ORDER_NO,
  version: 3,
  expected_end: START_AT,
  from: null,
  approved: false,
  plan: null,
  confirmation: null,
  ...overrides,
})

const makePreview = (overrides = {}) => ({
  number: ORDER_NO,
  version: 3,
  plan: makePlan(),
  confirmation: 'a'.repeat(64),
  ...overrides,
})

const makeBuyerProposal = (overrides = {}) => ({
  ...makeEmptyOvertime({
    version: 4,
    from: 'buyer',
    approved: false,
    plan: makePlan(),
    confirmation: 'b'.repeat(64),
  }),
  ...overrides,
})

const makeWorkerProposal = (overrides = {}) => ({
  ...makeEmptyOvertime({
    version: 4,
    from: 'worker',
    approved: false,
    plan: makePlan(),
    confirmation: 'b'.repeat(64),
  }),
  ...overrides,
})

const makeApproved = (overrides = {}) => ({
  ...makeEmptyOvertime({
    version: 5,
    from: 'worker',
    approved: true,
    plan: makePlan(),
    confirmation: 'c'.repeat(64),
  }),
  ...overrides,
})

const makePurchaseReceipt = (overrides = {}) => ({
  number: ORDER_NO,
  version: 6,
  segment_number: SEGMENT_NO,
  segment_version: 0,
  minutes: 60,
  amount_due: 3600,
  expires_at: EXPIRES_AT,
  ...overrides,
})

const makeSupplement = (id = 10, overrides = {}) => ({
  id,
  parent_number: ORDER_NO,
  number: SEGMENT_NO,
  minutes: 60,
  status: 'pending_payment',
  payment_status: 'unpaid',
  refund_status: 'none',
  amount_due: 3600,
  counted: false,
  extension_review: false,
  scheduled_at: START_AT,
  created_at: '2027-01-02T00:50:00.000Z',
  ...overrides,
})

const emptySupplements = () => ok({ items: [], next_before_id: null })

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove +
    ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'), '')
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

function createHarness({
  orders = [],
  replies = [],
  appearance = 'A',
  owner = 'a',
  pages = [],
  requestOverride = null,
} = {}) {
  const session = accountRuntime(
    'appointment-overtime',
    'readAppointmentOvertime,previewOvertime,proposeOvertime,respondToOvertime,createOvertimeSupplement',
    [ok(BUYER), ...replies],
    credential(owner)
  )
  session.profile.value = { user_no: owner }

  const navCalls = []
  const navUni = {
    navigateBack: opts => navCalls.push({ method: 'navigateBack', ...opts }),
    redirectTo: opts => navCalls.push({ method: 'redirectTo', ...opts }),
  }

  const accountPageHelpers = evaluateModule(
    'request/account-page.js',
    { ...session, configurationStatus: session.configurationStatus, demoMode: false },
    'readAccountPage, readAccountItem, postAppointmentAction, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp'
  )
  const planHelpers = evaluateModule(
    'request/overtime-plan.js',
    { ...accountPageHelpers },
    'quantity, validTime, planKeys, readPlan'
  )
  const supplementHelpers = evaluateModule(
    'request/appointment-supplements.js',
    { ...accountPageHelpers },
    'readAppointmentSupplements, readAppointmentSupplement'
  )

  const ref = value => ({ value })
  const reactive = obj => obj
  const computed = get => ({ get value() { return get() } })
  const watchers = []
  const watch = (_sources, handler) => {
    watchers.push(handler)
    return () => {}
  }

  let capturedReset = null
  let capturedLoad = null
  const scopeContext = ref(null)
  const scopeMessage = ref('正在读取订单…')
  const scopeFailed = ref(false)
  let generation = 0
  let denied = false
  let orderIndex = 0
  let rolePromise = session.readSessionRole()
  let activeRole = null

  function createCtx(row) {
    const myGen = ++generation
    const target = Object.freeze({ owner, number: row.number, version: row.version })
    const current = () => !denied && myGen === generation
    return {
      row,
      target,
      current,
      deny() {
        if (denied) return
        denied = true
        generation += 1
        scopeContext.value = null
        scopeFailed.value = false
        scopeMessage.value = '当前订单不可访问'
        capturedReset?.()
      },
      async request(apiFn, ...args) {
        if (!activeRole) activeRole = await rolePromise
        if (requestOverride) return requestOverride(apiFn, args, () => session.asBuyer(activeRole, apiFn, ...args))
        return session.asBuyer(activeRole, apiFn, ...args)
      },
    }
  }

  async function runReload() {
    if (denied) return
    const myReloadGen = ++generation
    scopeContext.value = null
    scopeFailed.value = false
    scopeMessage.value = '正在读取订单…'
    capturedReset?.()
    if (orderIndex >= orders.length) {
      scopeFailed.value = true
      scopeMessage.value = '暂时无法读取订单'
      return
    }
    const nextOrder = orders[orderIndex++]
    const row = typeof nextOrder === 'function' ? await nextOrder() : nextOrder
    if (denied || myReloadGen !== generation) return
    if (row instanceof Error) {
      scopeFailed.value = true
      scopeMessage.value = '暂时无法读取订单'
      return
    }
    if (row && (row.statusCode === 403 || row.statusCode === 404)) {
      denied = true
      scopeMessage.value = '当前订单不可访问'
      capturedReset?.()
      return
    }
    const ctx = createCtx(row)
    scopeContext.value = ctx
    try {
      await capturedLoad(ctx)
    } catch (error) {
      if (!ctx.current()) return
      if (error?.statusCode === 403 || error?.statusCode === 404) {
        ctx.deny()
        return
      }
      scopeContext.value = null
      scopeFailed.value = true
      scopeMessage.value = '暂时无法读取加时安排'
      capturedReset?.()
    }
  }

  function useBuyerOrder(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      context: scopeContext,
      message: scopeMessage,
      failed: scopeFailed,
      reload: runReload,
    }
  }

  const baseCtx = {
    ref,
    shallowRef: ref,
    reactive,
    computed,
    watch,
    localTime,
    ...display,
    readAppointmentOvertime: session.readAppointmentOvertime,
    previewOvertime: session.previewOvertime,
    proposeOvertime: session.proposeOvertime,
    respondToOvertime: session.respondToOvertime,
    createOvertimeSupplement: session.createOvertimeSupplement,
    quantity: planHelpers.quantity,
    validTime: planHelpers.validTime,
    readPlan: planHelpers.readPlan,
    readAppointmentSupplements: supplementHelpers.readAppointmentSupplements,
    readAppointmentSupplement: supplementHelpers.readAppointmentSupplement,
    useBuyerOrder,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
    uni: navUni,
    getCurrentPages: () => pages,
  }
  const { useLiveExtra } = evaluateModule(logic, baseCtx, 'useLiveExtra')
  const ui = evaluateVue(
    page,
    { ...baseCtx, useLiveExtra },
    'quickMinutes,order,overtime,supplements,supplementsVerified,highlightedSupplementNo,unresolvedSupplements,blockedReason,ineligible,canView,phase,phaseTitle,minutesInput,preview,pendingConfirm,formError,notice,noticeTone,needsVerification,verificationMessage,previewing,submitting,reloading,busy,canCompose,canAct,statusText,failed,setQuickMinutes,requestPreview,requestPropose,requestAgree,requestDecline,requestCreateSupplement,cancelConfirm,confirmAction,acknowledgeVerification,reload,openOriginalOrder'
  )

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...session,
    ...ui,
    navCalls,
    scopeContext,
    scopeFailed,
    scopeMessage,
    isDenied: () => denied,
    paths: () => session.calls.map(pathOf),
    overtimeGets: () => session.calls.filter(c => c.method === 'GET' && pathOf(c) === OVERTIME_PATH),
    supplementGets: () => session.calls.filter(c => c.method === 'GET' && pathOf(c).startsWith(SUPPLEMENTS_PATH)),
    posts: suffix => session.calls.filter(c => c.method === 'POST' && pathOf(c) === OVERTIME_PATH + '/' + suffix),
    triggerWatch: () => watchers.forEach(fn => fn()),
    hide() {
      generation += 1
      scopeContext.value = null
      capturedReset?.()
    },
    async show() {
      return runReload()
    },
    deny() {
      if (denied) return
      denied = true
      generation += 1
      scopeContext.value = null
      scopeFailed.value = false
      scopeMessage.value = '当前订单不可访问'
      capturedReset?.()
    },
  }
}

test('外观 A/B/C 支持服务中已付或权益结清的原单（含 version 0），且视图数据不含确认凭证', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    const h = createHarness({
      appearance,
      orders: [makeOrder({ version: 0, payment_status: 'paid' })],
      replies: [ok(makeEmptyOvertime({ version: 0 })), emptySupplements()],
    })
    await h.show()
    assert.equal(h.canView.value, true)
    assert.equal(h.ineligible.value, false)
    assert.equal(h.phase.value, 'idle')
    assert.equal(h.canCompose.value, true)
    assert.equal(h.overtime.value.expectedEndText, localTime(Date.parse(START_AT)))
    assert.equal('confirmation' in h.overtime.value, false)
    assert.equal(h.overtimeGets().length, 1)
    assert.equal(h.overtimeGets()[0].header['X-Role-Version'], BUYER.role_version)
    assert.equal(h.supplementGets().length, 1)
    assert.equal(h.writes.length, 0)
  }

  const covered = createHarness({
    orders: [makeOrder({ version: 0, payment_status: 'covered', amount_due: 0, paid: 0 })],
    replies: [ok(makeWorkerProposal({ version: 0, confirmation: 'd'.repeat(64) })), emptySupplements()],
  })
  await covered.show()
  assert.equal(covered.canView.value, true)
  assert.equal(covered.phase.value, 'worker_proposal')
  assert.equal(covered.overtime.value.fromLabel, '服务人员')
  assert.equal('confirmation' in covered.overtime.value, false)
  assert.equal(JSON.stringify(covered.overtime.value).includes('dddddddd'), false)
})

test('非服务中、未结清、有退款、已完成或补款子单均不读取加时接口', async () => {
  const ineligibleCases = [
    { status: 'pending_payment' },
    { status: 'coordinating' },
    { status: 'pending_settlement' },
    { status: 'pending_confirmation' },
    { status: 'scheduled' },
    { status: 'pending_completion' },
    { status: 'completed' },
    { status: 'cancelled' },
    { payment_status: 'unpaid' },
    { payment_status: 'paying' },
    { payment_status: 'review' },
    { payment_status: 'settling' },
    { payment_status: 'closed' },
    { refund_status: 'processing' },
    { refund_status: 'partial' },
    { refund_status: 'full' },
    { refunded: 1 },
    { completed_at: '2027-01-02T01:00:00.000Z' },
    { parent_number: '261229000001' },
  ]
  for (const overrides of ineligibleCases) {
    const h = createHarness({
      orders: [makeOrder(overrides)],
      replies: [ok(makeEmptyOvertime()), emptySupplements()],
    })
    await h.show()
    assert.equal(h.ineligible.value, true)
    assert.equal(h.canView.value, false)
    assert.equal(h.overtime.value, null)
    assert.equal(h.overtimeGets().length, 0)
    assert.equal(h.supplementGets().length, 0)
  }
})

test('分钟校验、可刷新服务端试算与取整、修改输入失效、确认发起与等待中撤回', async () => {
  const h = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeEmptyOvertime({ version: 3 })), emptySupplements(),
      ok(makePreview({ version: 3 })),
      ok(makePreview({ version: 3, plan: makePlan({ minutes: 30, units: 1, payable: 1800, end_at: END_30 }), confirmation: 'e'.repeat(64) })),
      ok(makePreview({ version: 3 })),
      ok(makeBuyerProposal({ version: 4 })),
      ok(makeBuyerProposal({ version: 4 })), emptySupplements(),
      ok(makeEmptyOvertime({ version: 5 })),
      ok(makeEmptyOvertime({ version: 5 })), emptySupplements(),
    ],
  })
  await h.show()

  // 非法输入本地拦截
  for (const bad of ['', '0', '-15', '30.5', '30abc', '030', '30\n', '2147483648']) {
    h.minutesInput.value = bad
    assert.equal(await h.requestPreview(), false)
    assert.ok(h.formError.value.length > 0)
  }
  assert.equal(h.posts('preview').length, 0)

  // 31 分钟取整试算（60 分钟、2 份、¥36），确认对象与视图不含 confirmation
  h.minutesInput.value = '31'
  assert.equal(await h.requestPreview(), true)
  assert.equal(h.preview.value.rounded, true)
  assert.equal(h.preview.value.requestedMinutes, 31)
  assert.equal(h.preview.value.plan.minutes, 60)
  assert.equal(h.preview.value.plan.payableText, '36')
  assert.equal('confirmation' in h.preview.value, false)

  // 快捷选择与修改输入清空旧试算与待确认状态
  assert.equal(h.requestPropose(), true)
  assert.equal(h.pendingConfirm.value.kind, 'propose')
  assert.equal('confirmation' in h.pendingConfirm.value, false)
  h.minutesInput.value = '30'
  assert.equal(await h.confirmAction(), false)
  assert.equal(h.posts('proposal').length, 0)
  assert.equal(h.preview.value, null)
  assert.equal(h.pendingConfirm.value, null)

  // 刷新试算（30 分钟），随后改为 45 分钟触发 watch 清空
  assert.equal(await h.requestPreview(), true)
  assert.equal(h.preview.value.rounded, false)
  assert.equal(h.preview.value.plan.minutes, 30)
  assert.equal(h.requestPropose(), true)
  h.minutesInput.value = '45'
  h.triggerWatch()
  assert.equal(h.preview.value, null)
  assert.equal(h.pendingConfirm.value, null)

  // 重新试算并显式确认发出申请
  assert.equal(await h.requestPreview(), true)
  assert.equal(h.requestPropose(), true)
  assert.equal(h.posts('proposal').length, 0)
  await h.confirmAction()
  assert.equal(h.posts('proposal').length, 1)
  assert.deepEqual(plain(h.posts('proposal')[0].data), {
    version: 3, minutes: 60, payable: 3600, confirmation: 'a'.repeat(64),
  })
  assert.equal(h.phase.value, 'buyer_waiting')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.requestAgree(), false)
  assert.equal(h.requestCreateSupplement(), false)

  // 买家可在等待中确认撤回
  assert.equal(h.requestDecline(), true)
  assert.equal(h.pendingConfirm.value.title, '确认撤回加时申请')
  await h.confirmAction()
  assert.equal(h.posts('response').length, 1)
  assert.deepEqual(plain(h.posts('response')[0].data), {
    version: 4, minutes: 60, payable: 3600, confirmation: 'b'.repeat(64), decision: 'decline',
  })
  assert.equal(h.phase.value, 'idle')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.writes.length, 0)
})

test('服务人员方案：未同意禁建补款单，确认同意后显式生成未付补款单且不宣称已付或已延长', async () => {
  const unpaidSeg = makeSupplement(10)
  const h = createHarness({
    orders: [makeOrder({ version: 4 }), makeOrder({ version: 5 }), makeOrder({ version: 6 })],
    pages: [{ route: 'pages/orders/detail', options: { no: ORDER_NO } }, { route: 'pages/orders/extra', options: { no: ORDER_NO } }],
    replies: [
      ok(makeWorkerProposal({ version: 4 })), emptySupplements(),
      ok(makeApproved({ version: 5 })),
      ok(makeApproved({ version: 5 })), emptySupplements(),
      ok(makePurchaseReceipt({ version: 6 })),
      ok(makeEmptyOvertime({ version: 6 })),
      ok({ items: [unpaidSeg], next_before_id: null }),
    ],
  })
  await h.show()
  assert.equal(h.phase.value, 'worker_proposal')
  assert.equal(h.requestCreateSupplement(), false)

  // 确认同意方案
  assert.equal(h.requestAgree(), true)
  assert.equal(h.posts('response').length, 0)
  await h.confirmAction()
  assert.equal(h.posts('response').length, 1)
  assert.deepEqual(plain(h.posts('response')[0].data), {
    version: 4, minutes: 60, payable: 3600, confirmation: 'b'.repeat(64), decision: 'agree',
  })
  assert.equal(h.posts('purchase').length, 0)
  assert.equal(h.phase.value, 'approved')
  assert.match(h.notice.value, /尚未延长/)

  // 显式确认创建补款单并经新鲜 GET 核对
  assert.equal(h.requestCreateSupplement(), true)
  assert.equal(h.posts('purchase').length, 0)
  await h.confirmAction()
  assert.equal(h.posts('purchase').length, 1)
  assert.deepEqual(plain(h.posts('purchase')[0].data), {
    version: 5, minutes: 60, payable: 3600, confirmation: 'c'.repeat(64),
  })
  assert.equal(h.highlightedSupplementNo.value, SEGMENT_NO)
  assert.equal(h.noticeTone.value, 'info')
  assert.match(h.notice.value, /补款单已生成/)
  assert.match(h.notice.value, /尚未付款/)
  assert.match(h.notice.value, /暂未延长/)
  assert.equal(h.supplements.value[0].paymentText, '未支付')
  assert.equal(h.supplements.value[0].resolved, false)
  // 存在未支付补款单时阻止继续申请
  assert.equal(h.canCompose.value, false)
  assert.ok(h.blockedReason.value.length > 0)

  // 返回原订单（栈中存在原单页时 navigateBack，否则 redirectTo）
  assert.equal(h.openOriginalOrder(), true)
  assert.deepEqual(h.navCalls, [{ method: 'navigateBack', delta: 1 }])

  const decline = createHarness({
    orders: [makeOrder({ version: 4 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeWorkerProposal({ version: 4 })), emptySupplements(),
      ok(makeEmptyOvertime({ version: 5 })),
      ok(makeEmptyOvertime({ version: 5 })), emptySupplements(),
    ],
  })
  await decline.show()
  assert.equal(decline.requestDecline(), true)
  await decline.confirmAction()
  assert.equal(decline.phase.value, 'idle')
  assert.equal(decline.openOriginalOrder(), true)
  assert.deepEqual(decline.navCalls, [{ method: 'redirectTo', url: '/pages/orders/detail?no=' + ORDER_NO }])
})

test('未决补款、补款读取失败、异常状态/版本错配与 403/404 均失败关闭', async () => {
  // 未决补款阻止操作；已计入或已取消关单允许继续
  for (const overrides of [
    { payment_status: 'unpaid', status: 'pending_payment' },
    { payment_status: 'paying', status: 'pending_payment' },
    { payment_status: 'review', status: 'scheduled' },
    { payment_status: 'paid', status: 'scheduled', counted: false, extension_review: true },
    { payment_status: 'paid', status: 'scheduled', counted: false, extension_review: false },
    { payment_status: 'paid', status: 'scheduled', counted: true, refund_status: 'processing' },
  ]) {
    const h = createHarness({
      orders: [makeOrder({ version: 3 })],
      replies: [ok(makeEmptyOvertime({ version: 3 })), ok({ items: [makeSupplement(10, overrides)], next_before_id: null })],
    })
    await h.show()
    assert.equal(h.canView.value, true)
    assert.equal(h.supplementsVerified.value, true)
    assert.equal(h.unresolvedSupplements.value.length, 1)
    assert.equal(h.canCompose.value, false)
    assert.equal(await h.requestPreview(), false)
  }

  const resolved = createHarness({
    orders: [makeOrder({ version: 3 })],
    replies: [
      ok(makeEmptyOvertime({ version: 3 })),
      ok({
        items: [
          makeSupplement(11, { number: SEGMENT_NO_2, status: 'scheduled', payment_status: 'paid', counted: true }),
          makeSupplement(10, { number: SEGMENT_NO, status: 'cancelled', payment_status: 'closed', counted: false }),
        ],
        next_before_id: null,
      }),
    ],
  })
  await resolved.show()
  assert.equal(resolved.unresolvedSupplements.value.length, 0)
  assert.equal(resolved.canCompose.value, true)

  // 补款列表读取失败时禁止操作且可重新加载恢复
  const supFail = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 })],
    replies: [
      ok(makeEmptyOvertime({ version: 3 })), Error('offline'),
      ok(makeEmptyOvertime({ version: 3 })), emptySupplements(),
    ],
  })
  await supFail.show()
  assert.equal(supFail.canView.value, true)
  assert.equal(supFail.supplementsVerified.value, false)
  assert.equal(supFail.canCompose.value, false)
  await supFail.reload()
  assert.equal(supFail.supplementsVerified.value, true)
  assert.equal(supFail.canCompose.value, true)

  // 加时读取版本/单号/未知发起方错配失败重试
  for (const bad of [
    ok(makeEmptyOvertime({ version: 4 })),
    ok(makeEmptyOvertime({ number: SEGMENT_NO })),
    ok(makeWorkerProposal({ version: 3, from: 'admin' })),
    ok(makeWorkerProposal({ version: 3, expected_end: END_60 })),
    Error('offline'),
  ]) {
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 })],
      replies: [bad, ok(makeEmptyOvertime({ version: 3 })), emptySupplements()],
    })
    await h.show()
    assert.equal(h.overtime.value, null)
    assert.equal(h.failed.value, true)
    assert.equal(h.isDenied(), false)
    await h.reload()
    assert.equal(h.overtime.value.version, 3)
  }

  // 403/404 读取加时与 403 读取补款永久拦截
  for (const statusCode of [403, 404]) {
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 })],
      replies: [{ statusCode, data: { message: '隐私' } }],
    })
    await h.show()
    assert.equal(h.isDenied(), true)
    assert.equal(h.overtime.value, null)
    await h.reload()
    assert.equal(h.overtimeGets().length, 1)
  }
  const supDenied = createHarness({
    orders: [makeOrder({ version: 3 })],
    replies: [ok(makeEmptyOvertime({ version: 3 })), { statusCode: 403, data: { message: '隐私' } }],
  })
  await supDenied.show()
  assert.equal(supDenied.isDenied(), true)
  assert.equal(supDenied.overtime.value, null)
})

test('409 冲突、confirmation_required、断网/500/回执异常、漂移与回读失败均需核对且不泄原文', async () => {
  const conflict = createHarness({
    orders: [makeOrder({ version: 4 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeWorkerProposal({ version: 4 })), emptySupplements(),
      { statusCode: 409, data: { code: 'overtime_conflict', message: '隐私原文' } },
      ok(makeEmptyOvertime({ version: 5 })), emptySupplements(),
    ],
  })
  await conflict.show()
  assert.equal(conflict.requestAgree(), true)
  await conflict.confirmAction()
  assert.equal(conflict.posts('response').length, 1)
  assert.equal(conflict.needsVerification.value, true)
  assert.doesNotMatch(conflict.notice.value, /隐私原文/)
  assert.doesNotMatch(conflict.verificationMessage.value, /隐私原文/)
  conflict.acknowledgeVerification()
  assert.equal(conflict.needsVerification.value, false)

  // confirmation_required 不自动重发
  let refreshedOnce = true
  const refreshed = createHarness({
    orders: [makeOrder({ version: 5 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeApproved({ version: 5 })), emptySupplements(),
      ok(makeApproved({ version: 5 })), emptySupplements(),
    ],
    requestOverride: (apiFn, _args, runReal) => {
      if (apiFn.name === 'createOvertimeSupplement' && refreshedOnce) {
        refreshedOnce = false
        const err = new Error('登录已恢复')
        err.code = 'confirmation_required'
        return Promise.reject(err)
      }
      return runReal()
    },
  })
  await refreshed.show()
  assert.equal(refreshed.requestCreateSupplement(), true)
  await refreshed.confirmAction()
  assert.equal(refreshed.posts('purchase').length, 0)
  assert.equal(refreshed.needsVerification.value, true)
  assert.match(refreshed.verificationMessage.value, /未自动重发/)

  // 断网、500、畸形回执均要求人工核对，且不声称成功或延长
  for (const ambiguous of [
    Error('offline'),
    { statusCode: 500, data: { message: '隐私原文' } },
    ok(makePurchaseReceipt({ version: 5 })),
  ]) {
    const h = createHarness({
      orders: [makeOrder({ version: 5 }), makeOrder({ version: 6 })],
      replies: [
        ok(makeApproved({ version: 5 })), emptySupplements(),
        ambiguous,
        ok(makeEmptyOvertime({ version: 6 })), ok({ items: [makeSupplement(10)], next_before_id: null }),
      ],
    })
    await h.show()
    assert.equal(h.requestCreateSupplement(), true)
    await h.confirmAction()
    assert.equal(h.posts('purchase').length, 1)
    assert.equal(h.needsVerification.value, true)
    assert.notEqual(h.noticeTone.value, 'success')
    assert.notEqual(h.noticeTone.value, 'info')
  }

  // 回执正常但回读版本漂移或回读失败
  const drifted = createHarness({
    orders: [makeOrder({ version: 5 }), makeOrder({ version: 7 })],
    replies: [
      ok(makeApproved({ version: 5 })), emptySupplements(),
      ok(makePurchaseReceipt({ version: 6 })),
      ok(makeEmptyOvertime({ version: 7 })), emptySupplements(),
    ],
  })
  await drifted.show()
  assert.equal(drifted.requestCreateSupplement(), true)
  await drifted.confirmAction()
  assert.equal(drifted.needsVerification.value, true)

  const rereadFail = createHarness({
    orders: [makeOrder({ version: 5 }), Error('offline'), makeOrder({ version: 6 })],
    replies: [
      ok(makeApproved({ version: 5 })), emptySupplements(),
      ok(makePurchaseReceipt({ version: 6 })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [makeSupplement(10)], next_before_id: null }),
    ],
  })
  await rereadFail.show()
  assert.equal(rereadFail.requestCreateSupplement(), true)
  await rereadFail.confirmAction()
  assert.equal(rereadFail.overtime.value, null)
  assert.equal(rereadFail.failed.value, true)
  await rereadFail.reload()
  assert.equal(rereadFail.needsVerification.value, true)

  // 写入返回 role_changed / 403 / 404 立即拒绝访问
  for (const deniedReply of [
    { statusCode: 409, data: { code: 'role_changed' } },
    { statusCode: 403, data: { message: 'forbidden' } },
    { statusCode: 404, data: { message: 'missing' } },
  ]) {
    const d = createHarness({
      orders: [makeOrder({ version: 4 })],
      replies: [ok(makeWorkerProposal({ version: 4 })), emptySupplements(), deniedReply],
    })
    await d.show()
    assert.equal(d.requestAgree(), true)
    await d.confirmAction()
    assert.equal(d.isDenied(), true)
    assert.equal(d.overtime.value, null)
  }
})

test('单操作并发锁、迟到读取/写入与陈旧 finally、隐藏与拒绝访问均不串改状态', async () => {
  // 确认中阻止试算和重读，双击确认仅发 1 次 POST
  const gate = delayed(ok(makeBuyerProposal({ version: 4 })))
  const lock = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    replies: [
      ok(makeEmptyOvertime({ version: 3 })), emptySupplements(),
      ok(makePreview({ version: 3 })),
      gate.handler,
      ok(makeBuyerProposal({ version: 4 })), emptySupplements(),
    ],
  })
  await lock.show()
  lock.minutesInput.value = '60'
  assert.equal(await lock.requestPreview(), true)
  assert.equal(lock.requestPropose(), true)
  assert.equal(lock.busy.value, true)
  assert.equal(await lock.requestPreview(), false)
  const p1 = lock.confirmAction()
  const p2 = lock.confirmAction()
  await gate.started
  assert.equal(lock.posts('proposal').length, 1)
  gate.release()
  await Promise.all([p1, p2])
  assert.equal(lock.submitting.value, false)
  assert.equal(lock.phase.value, 'buyer_waiting')

  // 迟到读取不覆盖新数据
  const readGate = delayed(ok(makeEmptyOvertime({ version: 3, expected_end: END_30 })))
  const staleRead = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    replies: [
      readGate.handler,
      ok(makeEmptyOvertime({ version: 4, expected_end: END_60 })), emptySupplements(),
    ],
  })
  const firstRead = staleRead.show()
  await readGate.started
  staleRead.hide()
  await staleRead.show()
  readGate.release()
  await firstRead
  assert.equal(staleRead.overtime.value.version, 4)
  assert.equal(staleRead.overtime.value.expectedEndIso, END_60)

  // 迟到写入（成功或失败）的 finally 不能清除新提交的 submitting
  for (const lateResult of [makeBuyerProposal({ version: 4 }), Error('offline')]) {
    const firstWrite = delayed(lateResult)
    const secondWrite = delayed(ok(makeBuyerProposal({ version: 4 })))
    let interceptFirst = true
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 }), makeOrder({ version: 4 })],
      replies: [
        ok(makeEmptyOvertime({ version: 3 })), emptySupplements(),
        ok(makePreview({ version: 3 })),
        ok(makeEmptyOvertime({ version: 3 })), emptySupplements(),
        ok(makePreview({ version: 3 })),
        secondWrite.handler,
        ok(makeBuyerProposal({ version: 4 })), emptySupplements(),
      ],
      requestOverride: async (apiFn, _args, runReal) => {
        if (apiFn.name === 'proposeOvertime' && interceptFirst) {
          interceptFirst = false
          const res = await firstWrite.handler()
          if (res instanceof Error) throw res
          return res
        }
        return runReal()
      },
    })
    await h.show()
    h.minutesInput.value = '60'
    assert.equal(await h.requestPreview(), true)
    assert.equal(h.requestPropose(), true)
    const w1 = h.confirmAction()
    await firstWrite.started

    h.hide()
    assert.equal(h.submitting.value, false)
    assert.equal(h.minutesInput.value, '')
    await h.show()
    h.minutesInput.value = '60'
    assert.equal(await h.requestPreview(), true)
    assert.equal(h.requestPropose(), true)
    const w2 = h.confirmAction()
    await secondWrite.started
    assert.equal(h.submitting.value, true)

    firstWrite.release()
    await w1
    assert.equal(h.submitting.value, true)
    secondWrite.release()
    await w2
    assert.equal(h.submitting.value, false)
    assert.equal(h.phase.value, 'buyer_waiting')
  }

  // 写入后重读期间隐藏，不得回填数据或提示
  const rereadGate = delayed(makeOrder({ version: 4 }))
  const hr = createHarness({
    orders: [makeOrder({ version: 3 }), rereadGate.handler],
    replies: [
      ok(makeEmptyOvertime({ version: 3 })), emptySupplements(),
      ok(makePreview({ version: 3 })),
      ok(makeBuyerProposal({ version: 4 })),
      ok(makeBuyerProposal({ version: 4 })), emptySupplements(),
    ],
  })
  await hr.show()
  hr.minutesInput.value = '60'
  assert.equal(await hr.requestPreview(), true)
  assert.equal(hr.requestPropose(), true)
  const writeAndReload = hr.confirmAction()
  await rereadGate.started
  hr.hide()
  rereadGate.release()
  await writeAndReload
  assert.equal(hr.overtime.value, null)
  assert.equal(hr.notice.value, '')
  assert.equal(hr.reloading.value, false)

  // 拒绝访问立即清空草稿与状态，迟到响应不回填
  const deniedGate = delayed(ok(makeBuyerProposal({ version: 4 })))
  const d = createHarness({
    orders: [makeOrder({ version: 3 })],
    replies: [ok(makeEmptyOvertime({ version: 3 })), emptySupplements(), ok(makePreview({ version: 3 })), deniedGate.handler],
  })
  await d.show()
  d.minutesInput.value = '60'
  assert.equal(await d.requestPreview(), true)
  assert.equal(d.requestPropose(), true)
  const pending = d.confirmAction()
  await deniedGate.started
  d.deny()
  assert.equal(d.overtime.value, null)
  assert.equal(d.minutesInput.value, '')
  assert.equal(d.preview.value, null)
  assert.equal(d.pendingConfirm.value, null)
  deniedGate.release()
  await pending
  assert.equal(d.overtime.value, null)
  assert.equal(d.notice.value, '')
})

test('预览模式完整保留原功能，正式模式隔离其余业务、支付触发、存储与日志', () => {
  const preview = source(page, true)
  const live = source(page) + '\n' + source(logic)

  for (const token of ['requestExtra', 'approveExtra', 'payExtra', 'extraBlockReason', '开发预览']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-extra/)

  for (const token of ['useBuyerOrder', 'readAppointmentOvertime', 'previewOvertime', 'proposeOvertime', 'respondToOvertime', 'createOvertimeSupplement', 'readAppointmentSupplements']) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|booking|orders)|\/mock\/|requestWechatPayment|booking\/pay|appointment-payments|staff-overtime|requestForStaff|setStorage|getStorage|console\.|\bonLoad\b|\bonShow\b|\bonHide\b|\bonUnload\b|开发预览/
  )
})
