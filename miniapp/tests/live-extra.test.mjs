import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const page = 'pages/orders/extra.vue'
const logic = 'pages/orders/live-extra.js'
const supplementLogic = 'pages/orders/live-supplement.js'
const checksLogic = 'pages/orders/supplement-checks.js'
const CHECK_NAMES = 'needsPaymentCheck, requirePaymentCheck, clearPaymentCheck, beginSupplementPayment, isSupplementPaymentActive'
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
const PAID_AT = '2027-01-02T01:02:00.000Z'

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

const makeSupplementDetail = (id = 10, overrides = {}) => ({
  ...makeSupplement(id),
  version: 0,
  paid: 0,
  refunded: 0,
  completed_at: null,
  ...overrides,
})

const makeCashierParams = (overrides = {}) => ({
  timeStamp: '1780000000',
  nonceStr: 'a'.repeat(32),
  package: 'prepay_id=example_1-2',
  signType: 'HMAC-SHA256',
  paySign: 'A'.repeat(64),
  ...overrides,
})

const makePaymentCheckoutReply = (overrides = {}) => ({
  number: ORDER_NO,
  segment_number: SEGMENT_NO,
  version: 1,
  amount_due: 3600,
  expires_at: EXPIRES_AT,
  payment_params: makeCashierParams(),
  ...overrides,
})

const makePaymentQueryReply = (overrides = {}) => ({
  number: ORDER_NO,
  segment_number: SEGMENT_NO,
  version: 1,
  status: 'pending_payment',
  payment_status: 'unpaid',
  amount_due: 3600,
  paid: 0,
  paid_at: null,
  expires_at: EXPIRES_AT,
  review: false,
  extension_review: false,
  ...overrides,
})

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

const storageUni = storage => ({
  getStorageSync: key => storage.has(key) ? storage.get(key) : '',
  setStorageSync: (key, value) => storage.set(key, value),
  removeStorageSync: key => storage.delete(key),
})

function createHarness({
  orders = [],
  replies = [],
  appearance = 'A',
  owner = 'a',
  pages = [],
  requestOverride = null,
  requestPayment = null,
  // 传入同一 storage 模拟重启后重进，传入同一 checks 模拟同一运行期内重进。
  storage = new Map(),
  checks = null,
} = {}) {
  const session = accountRuntime(
    'appointment-overtime',
    'readAppointmentOvertime,previewOvertime,proposeOvertime,respondToOvertime,createOvertimeSupplement',
    [ok(BUYER), ...replies],
    credential(owner)
  )
  session.profile.value = { user_no: owner }

  const cashierOpens = []
  session.uni.requestPayment = opts => {
    cashierOpens.push({
      provider: opts.provider,
      timeStamp: opts.timeStamp,
      nonceStr: opts.nonceStr,
      package: opts.package,
      signType: opts.signType,
      paySign: opts.paySign,
    })
    if (requestPayment) return requestPayment(opts, cashierOpens.length)
    opts.success({ paid: true })
  }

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
  const wechatPayHelpers = evaluateModule(
    'utils/wechat-pay.js',
    { uni: session.uni },
    'requestWechatPayment, queryAfterCashier'
  )
  const cashierParamHelpers = evaluateModule(
    'request/cashier-params.js',
    { ...accountPageHelpers },
    'cashierParams'
  )
  const paymentHelpers = evaluateModule(
    'request/appointment-payments.js',
    {
      ...session,
      ...accountPageHelpers,
      configurationStatus: session.configurationStatus,
      demoMode: false,
      ...wechatPayHelpers,
      ...cashierParamHelpers,
    },
    'payAppointment, queryAppointmentPayment, payAppointmentSupplement, queryAppointmentSupplementPayment, coverAppointment'
  )
  const liveSupplementHelpers = evaluateModule(
    supplementLogic,
    {
      quantity: planHelpers.quantity,
      validTime: planHelpers.validTime,
      localTime,
      ...display,
    },
    'isExtendedSupplement, isClosedSupplement, isFullRefundedSupplement, isResolvedSupplement, supplementEffectText, supplementBadge, projectSupplementItem, selectPayableSupplement, selectQueryableSupplement, projectVerifiedSupplementDetail, buildSupplementPayConfirmation, projectSupplementPaymentReceipt, projectCashierPaymentResult, evaluateSupplementPostReload'
  )

  const checkHelpers = checks || evaluateModule(
    checksLogic,
    { wechatAppId: () => session.app.value, uni: storageUni(storage) },
    CHECK_NAMES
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
    const current = () => !denied && myGen === generation && session.profile.value?.user_no === owner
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
        if (!current()) throw new Error('请重新打开订单')
        if (!activeRole) activeRole = await rolePromise
        if (!current()) throw new Error('请重新打开订单')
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
    payAppointmentSupplement: paymentHelpers.payAppointmentSupplement,
    queryAppointmentSupplementPayment: paymentHelpers.queryAppointmentSupplementPayment,
    ...liveSupplementHelpers,
    ...checkHelpers,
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
    'quickMinutes,order,overtime,supplements,supplementsVerified,highlightedSupplementNo,uncertainPaymentSegment,unresolvedSupplements,payableSupplement,queryableSupplement,blockedReason,ineligible,canView,phase,phaseTitle,minutesInput,preview,pendingConfirm,formError,notice,noticeTone,needsVerification,verificationMessage,previewing,submitting,preparingSupplementPay,payingSupplement,queryingSupplement,reloading,busy,canCompose,canAct,statusText,failed,setQuickMinutes,requestPreview,requestPropose,requestAgree,requestDecline,requestCreateSupplement,requestPaySupplement,querySupplementPayment,cancelConfirm,confirmAction,acknowledgeVerification,reload,openOriginalOrder'
  )

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...session,
    ...ui,
    storage,
    checks: checkHelpers,
    navCalls,
    cashierOpens,
    scopeContext,
    scopeFailed,
    scopeMessage,
    isDenied: () => denied,
    paths: () => session.calls.map(pathOf),
    overtimeGets: () => session.calls.filter(c => c.method === 'GET' && pathOf(c) === OVERTIME_PATH),
    supplementGets: () => session.calls.filter(c => c.method === 'GET' && pathOf(c).startsWith(SUPPLEMENTS_PATH)),
    supplementDetailGets: (segment = SEGMENT_NO) => session.calls.filter(c => c.method === 'GET' && pathOf(c) === SUPPLEMENTS_PATH + '/' + segment),
    supplementCheckoutPosts: (segment = SEGMENT_NO) => session.calls.filter(c => c.method === 'POST' && pathOf(c) === SUPPLEMENTS_PATH + '/' + segment + '/payment/checkout'),
    supplementQueryPosts: (segment = SEGMENT_NO) => session.calls.filter(c => c.method === 'POST' && pathOf(c) === SUPPLEMENTS_PATH + '/' + segment + '/payment/query'),
    originalPaymentPosts: () => session.calls.filter(c => c.method === 'POST' && pathOf(c).startsWith(BASE_PATH + '/payment/')),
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
  assert.equal(refreshed.verificationMessage.value, '登录已恢复，未再次提交，请核对加时安排。')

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

test('补款显式支付：使用子单详情版本（含 version 0），独立确认、不自动开窗、不付原单，重读已计入后才提示延长', async () => {
  for (const segmentVersion of [0, 2]) {
    const unpaid = makeSupplement(10)
    const detail = makeSupplementDetail(10, { version: segmentVersion })
    const extended = makeSupplement(10, { status: 'scheduled', payment_status: 'paid', counted: true })
    const checkoutReply = makePaymentCheckoutReply({ version: segmentVersion + 1 })
    const queryReply = makePaymentQueryReply({
      version: segmentVersion + 2,
      status: 'scheduled',
      payment_status: 'paid',
      paid: 3600,
      paid_at: PAID_AT,
    })

    const h = createHarness({
      orders: [makeOrder({ version: 6 }), makeOrder({ version: 7 })],
      replies: [
        ok(makeEmptyOvertime({ version: 6 })),
        ok({ items: [unpaid], next_before_id: null }),
        ok(detail),
        ok(detail),
        ok(checkoutReply),
        ok(queryReply),
        ok(makeEmptyOvertime({ version: 7, expected_end: END_60 })),
        ok({ items: [extended], next_before_id: null }),
      ],
    })
    await h.show()

    // 页面加载后不会自动打开确认层、详情读取或收银台
    assert.equal(h.payableSupplement.value.number, SEGMENT_NO)
    assert.equal(h.queryableSupplement.value, null)
    assert.equal(h.pendingConfirm.value, null)
    assert.equal(h.supplementDetailGets().length, 0)
    assert.equal(h.cashierOpens.length, 0)
    assert.equal(h.originalPaymentPosts().length, 0)

    // 首次打开敏感确认后取消，清空目标且不调用 checkout/收银台
    assert.equal(await h.requestPaySupplement(SEGMENT_NO), true)
    assert.equal(h.pendingConfirm.value.kind, 'pay_supplement')
    assert.equal(h.pendingConfirm.value.title, '确认支付加时补款')
    assert.deepEqual(plain(h.pendingConfirm.value.items), [
      { label: '补款单号', value: SEGMENT_NO },
      { label: '加时时长', value: '60 分钟' },
      { label: '补款金额', value: '¥36', highlight: true },
    ])
    const serialized = JSON.stringify(h.pendingConfirm.value)
    assert.equal(serialized.includes('version'), false)
    assert.equal(serialized.includes('owner'), false)
    assert.equal(serialized.includes('paySign'), false)
    assert.equal(serialized.includes('nonceStr'), false)
    assert.equal(serialized.includes('prepay_id'), false)
    assert.equal(h.cancelConfirm(), true)
    assert.equal(h.pendingConfirm.value, null)
    assert.equal(h.supplementCheckoutPosts().length, 0)
    assert.equal(h.cashierOpens.length, 0)

    // 再次新鲜读取子单详情并显式确认支付：必须发送子单版本，绝不发送原单版本 6
    assert.equal(await h.requestPaySupplement(SEGMENT_NO), true)
    assert.equal(h.supplementDetailGets().length, 2)
    assert.equal(h.supplementCheckoutPosts().length, 0)
    assert.equal(await h.confirmAction(), true)

    assert.equal(h.supplementCheckoutPosts().length, 1)
    assert.deepEqual(plain(h.supplementCheckoutPosts()[0].data), { version: segmentVersion })
    assert.notEqual(h.supplementCheckoutPosts()[0].data.version, 6)
    assert.equal(h.supplementCheckoutPosts()[0].header['X-Role-Version'], BUYER.role_version)
    assert.equal(h.cashierOpens.length, 1)
    assert.equal(h.supplementQueryPosts().length, 1)
    assert.deepEqual(plain(h.supplementQueryPosts()[0].data), { version: segmentVersion + 1 })
    assert.equal(h.originalPaymentPosts().length, 0)

    // 支付后重读了原单、加时与补款列表，且仅在最新 counted: true 时提示已延长
    assert.equal(h.overtimeGets().length, 2)
    assert.equal(h.overtime.value.expectedEndIso, END_60)
    assert.equal(h.overtime.value.expectedEndText, localTime(Date.parse(END_60)))
    assert.equal(h.supplements.value[0].extended, true)
    assert.equal(h.supplements.value[0].badgeTone, 'extended')
    assert.equal(h.supplements.value[0].badgeText, '已支付')
    assert.equal(h.supplements.value[0].effectText, '已计入预计结束时间')
    assert.equal(h.noticeTone.value, 'success')
    assert.match(h.notice.value, /已计入加时/)
    assert.equal(h.payableSupplement.value, null)
    assert.equal(h.queryableSupplement.value, null)
    assert.equal(h.writes.length, 0)
  }
})

test('查单后同号记录的编号、时长或金额不同，不能把它当成刚才支付的那一笔', async () => {
  for (const drift of [{ id: 11 }, { minutes: 120 }, { amount_due: 7200 }]) {
    const h = createHarness({
      appearance: 'B',
      orders: [makeOrder({ version: 6 }), makeOrder({ version: 7 })],
      replies: [
        ok(makeEmptyOvertime({ version: 6 })),
        ok({ items: [makeSupplement(10)], next_before_id: null }),
        ok(makeSupplementDetail(10)),
        ok(makePaymentCheckoutReply({ version: 1 })),
        ok(makePaymentQueryReply({ version: 2, status: 'scheduled', payment_status: 'paid', paid: 3600, paid_at: PAID_AT })),
        ok(makeEmptyOvertime({ version: 7, expected_end: END_60 })),
        ok({ items: [makeSupplement(10, { status: 'scheduled', payment_status: 'paid', counted: true, ...drift })], next_before_id: null }),
      ],
    })
    await h.show()
    assert.equal(h.phaseTitle.value, '待处理补款')
    assert.equal(await h.requestPaySupplement(SEGMENT_NO), true)
    assert.equal(await h.confirmAction(), true)
    assert.equal(h.needsVerification.value, true)
    assert.equal(h.noticeTone.value, 'warning')
    assert.equal(h.canCompose.value, false)
    assert.equal(h.cashierOpens.length, 1)
    assert.equal(h.supplementCheckoutPosts().length, 1)
    assert.equal(h.supplementQueryPosts().length, 1)
  }
})

test('补款详情版本非法或与列表字段错配时拦截支付，不弹确认、不开收银台并重读最新状态', async () => {
  const unpaid = makeSupplement(10)
  const badDetails = [
    makeSupplementDetail(10, { version: -1 }),
    makeSupplementDetail(10, { version: null }),
    makeSupplementDetail(10, { version: undefined }),
    makeSupplementDetail(10, { version: '0' }),
    makeSupplementDetail(10, { version: 1.5 }),
    makeSupplementDetail(10, { paid: null }),
    makeSupplementDetail(10, { paid: 3600 }),
    makeSupplementDetail(10, { refunded: 1 }),
    makeSupplementDetail(10, { amount_due: 1800 }),
    makeSupplementDetail(10, { minutes: 30 }),
    makeSupplementDetail(10, { status: 'scheduled' }),
    makeSupplementDetail(10, { payment_status: 'paying' }),
    makeSupplementDetail(10, { extension_review: true }),
    makeSupplementDetail(10, { counted: true }),
    makeSupplementDetail(10, { parent_number: SEGMENT_NO_2 }),
    makeSupplementDetail(10, { number: SEGMENT_NO_2 }),
  ]

  for (const bad of badDetails) {
    const h = createHarness({
      orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
      replies: [
        ok(makeEmptyOvertime({ version: 6 })),
        ok({ items: [unpaid], next_before_id: null }),
        ok(bad),
        ok(makeEmptyOvertime({ version: 6 })),
        ok({ items: [unpaid], next_before_id: null }),
      ],
    })
    await h.show()
    assert.equal(await h.requestPaySupplement(SEGMENT_NO), false)
    assert.equal(h.pendingConfirm.value, null)
    assert.equal(h.supplementCheckoutPosts().length, 0)
    assert.equal(h.cashierOpens.length, 0)
    assert.equal(h.originalPaymentPosts().length, 0)
    assert.equal(h.overtimeGets().length, 2)
    assert.equal(h.noticeTone.value, 'warning')
    assert.match(h.notice.value, /未发起支付/)
  }
})

test('补款支付前置守卫：拒绝进行中方案、多笔未决、未核实列表、零金额、核实/退款与错误目标，允许已关单共存', async () => {
  const unpaid = makeSupplement(10)

  // 有进行中的加时方案
  const withOffer = createHarness({
    orders: [makeOrder({ version: 4 })],
    replies: [ok(makeWorkerProposal({ version: 4 })), ok({ items: [unpaid], next_before_id: null })],
  })
  await withOffer.show()
  assert.equal(withOffer.payableSupplement.value, null)
  assert.equal(await withOffer.requestPaySupplement(SEGMENT_NO), false)

  // 多笔未决补款
  const multi = createHarness({
    orders: [makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })),
      ok({ items: [makeSupplement(11, { number: SEGMENT_NO_2 }), unpaid], next_before_id: null }),
    ],
  })
  await multi.show()
  assert.equal(multi.payableSupplement.value, null)
  assert.equal(multi.queryableSupplement.value, null)
  assert.match(multi.blockedReason.value, /多笔未完结补款/)
  assert.equal(await multi.requestPaySupplement(SEGMENT_NO), false)

  // 补款列表未核实
  const unverified = createHarness({
    orders: [makeOrder({ version: 6 })],
    replies: [ok(makeEmptyOvertime({ version: 6 })), Error('offline')],
  })
  await unverified.show()
  assert.equal(unverified.payableSupplement.value, null)
  assert.equal(await unverified.requestPaySupplement(SEGMENT_NO), false)

  // 零金额、待核实、有退款
  for (const overrides of [
    { amount_due: 0 },
    { amount_due: null },
    { extension_review: true },
    { refund_status: 'processing' },
    { refund_status: 'partial' },
  ]) {
    const h = createHarness({
      orders: [makeOrder({ version: 6 })],
      replies: [ok(makeEmptyOvertime({ version: 6 })), ok({ items: [makeSupplement(10, overrides)], next_before_id: null })],
    })
    await h.show()
    assert.equal(h.payableSupplement.value, null)
    assert.equal(h.queryableSupplement.value, null)
    assert.equal(await h.requestPaySupplement(SEGMENT_NO), false)
    assert.equal(h.supplementDetailGets().length, 0)
  }

  // 一笔已关闭记录 + 一笔待付记录：仅允许支付待付记录，且拒绝错误目标或多余参数
  const closed = makeSupplement(9, { number: SEGMENT_NO_2, status: 'cancelled', payment_status: 'closed', counted: false })
  const withClosed = createHarness({
    orders: [makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })),
      ok({ items: [unpaid, closed], next_before_id: null }),
      ok(makeSupplementDetail(10, { version: 1 })),
    ],
  })
  await withClosed.show()
  assert.equal(withClosed.supplements.value[1].closed, true)
  assert.equal(withClosed.supplements.value[1].badgeTone, 'closed')
  assert.equal(withClosed.supplements.value[1].badgeText, '未付关闭')
  assert.equal(withClosed.payableSupplement.value.number, SEGMENT_NO)
  assert.equal(await withClosed.requestPaySupplement(SEGMENT_NO_2), false)
  assert.equal(await withClosed.requestPaySupplement(ORDER_NO), false)
  assert.equal(await withClosed.requestPaySupplement({ number: SEGMENT_NO }), false)
  assert.equal(await withClosed.requestPaySupplement(SEGMENT_NO, 'extra'), false)
  assert.equal(await withClosed.querySupplementPayment(SEGMENT_NO), false)
  assert.equal(withClosed.supplementDetailGets().length, 0)
  assert.equal(await withClosed.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(withClosed.pendingConfirm.value.segmentNumber, SEGMENT_NO)

  // needsVerification 为真时禁止发起补款支付
  const conflict = createHarness({
    orders: [makeOrder({ version: 4 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeWorkerProposal({ version: 4 })), emptySupplements(),
      { statusCode: 409, data: { code: 'overtime_conflict' } },
      ok(makeEmptyOvertime({ version: 5 })), ok({ items: [unpaid], next_before_id: null }),
    ],
  })
  await conflict.show()
  assert.equal(conflict.requestAgree(), true)
  await conflict.confirmAction()
  assert.equal(conflict.needsVerification.value, true)
  assert.equal(conflict.payableSupplement.value, null)
  assert.equal(await conflict.requestPaySupplement(SEGMENT_NO), false)
})

test('取消/失败/不确定收银台、已付待核实不等于延长、仅查询模式与已关单/全额退款区分', async () => {
  const unpaid = makeSupplement(10)
  const detail0 = makeSupplementDetail(10, { version: 0 })

  // 取消收银台后仍为未付：切换为仅查询，禁止重复支付
  const cancelled = createHarness({
    orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentCheckoutReply({ version: 1 })),
      ok(makePaymentQueryReply({ version: 1, payment_status: 'unpaid', paid: 0 })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
    ],
    requestPayment: opts => opts.fail({ errMsg: 'requestPayment:fail cancel' }),
  })
  await cancelled.show()
  assert.equal(await cancelled.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await cancelled.confirmAction(), true)
  assert.equal(cancelled.uncertainPaymentSegment.value, SEGMENT_NO)
  assert.equal(cancelled.payableSupplement.value, null)
  assert.equal(cancelled.queryableSupplement.value.number, SEGMENT_NO)
  assert.equal(cancelled.noticeTone.value, 'warning')
  assert.match(cancelled.notice.value, /可能已扣款/)
  assert.match(cancelled.notice.value, /请勿重复支付/)
  assert.equal(await cancelled.requestPaySupplement(SEGMENT_NO), false)
  assert.equal(cancelled.supplementCheckoutPosts().length, 1)

  // 失败回调但实际渠道已扣款进入已付待核实：绝不能提示已延长
  const paidReview = makeSupplement(10, { status: 'scheduled', payment_status: 'paid', counted: false, extension_review: true })
  const failedButPaid = createHarness({
    orders: [makeOrder({ version: 6 }), makeOrder({ version: 7 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentCheckoutReply({ version: 1 })),
      ok(makePaymentQueryReply({ version: 2, status: 'scheduled', payment_status: 'paid', paid: 3600, paid_at: PAID_AT, extension_review: true })),
      ok(makeEmptyOvertime({ version: 7 })), ok({ items: [paidReview], next_before_id: null }),
    ],
    requestPayment: opts => opts.fail({ errMsg: 'declined' }),
  })
  await failedButPaid.show()
  assert.equal(await failedButPaid.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await failedButPaid.confirmAction(), true)
  assert.equal(failedButPaid.noticeTone.value, 'warning')
  assert.match(failedButPaid.notice.value, /暂未延长/)
  assert.equal(failedButPaid.supplements.value[0].extended, false)
  assert.equal(failedButPaid.supplements.value[0].badgeTone, 'warning')
  assert.equal(failedButPaid.supplements.value[0].badgeText, '已付待核实')

  // 客户端 success 回调但最新列表仍未计入：绝不宣称已付或已延长，切到仅查询
  const clientSuccessStillUnpaid = createHarness({
    orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentCheckoutReply({ version: 1 })),
      ok(makePaymentQueryReply({ version: 1, payment_status: 'unpaid', paid: 0 })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
    ],
    requestPayment: opts => opts.success({ paid: true }),
  })
  await clientSuccessStillUnpaid.show()
  assert.equal(await clientSuccessStillUnpaid.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await clientSuccessStillUnpaid.confirmAction(), true)
  assert.equal(clientSuccessStillUnpaid.noticeTone.value, 'warning')
  assert.doesNotMatch(clientSuccessStillUnpaid.notice.value, /已计入加时/)
  assert.equal(clientSuccessStillUnpaid.uncertainPaymentSegment.value, SEGMENT_NO)
  assert.equal(clientSuccessStillUnpaid.payableSupplement.value, null)

  // checkout 异常（断网/500/409/confirmation_required）不自动重试，切到仅查询
  let refreshedOnce = true
  for (const kind of ['offline', '500', '409', 'confirmation_required']) {
    const reply = kind === 'offline'
      ? Error('offline')
      : kind === '500'
        ? { statusCode: 500, data: { message: '内部错误' } }
        : kind === '409'
          ? { statusCode: 409, data: { code: 'conflict' } }
          : ok(makePaymentCheckoutReply({ version: 1 }))
    const h = createHarness({
      orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
      replies: [
        ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
        ok(detail0),
        // 身份刷新在发请求前拦截，队列中的下一条必须是原单加时回读。
        ...(kind === 'confirmation_required' ? [] : [reply]),
        ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ],
      requestOverride: kind === 'confirmation_required'
        ? (apiFn, _args, runReal) => {
            if (apiFn.name === 'payAppointmentSupplement' && refreshedOnce) {
              refreshedOnce = false
              const err = new Error('登录已恢复')
              err.code = 'confirmation_required'
              return Promise.reject(err)
            }
            return runReal()
          }
        : null,
    })
    refreshedOnce = true
    await h.show()
    assert.equal(await h.requestPaySupplement(SEGMENT_NO), true)
    assert.equal(await h.confirmAction(), true)
    assert.equal(h.cashierOpens.length, 0)
    assert.equal(h.supplementCheckoutPosts().length, kind === 'confirmation_required' ? 0 : 1)
    assert.equal(h.uncertainPaymentSegment.value, SEGMENT_NO)
    assert.equal(h.payableSupplement.value, null)
    assert.equal(h.queryableSupplement.value.number, SEGMENT_NO)
    assert.equal(h.noticeTone.value, 'warning')
    assert.match(h.notice.value, /未自动重试/)
  }

  // 仅查询：paying -> 刷新为已计入；review -> 刷新为已未付关闭；paying -> 全额退款；不确定未付 -> 核对仍未付清除锁定；查询失败保留仅查询
  const paying = makeSupplement(10, { status: 'pending_payment', payment_status: 'paying' })
  const extended = makeSupplement(10, { status: 'scheduled', payment_status: 'paid', counted: true })
  const qExtended = createHarness({
    orders: [makeOrder({ version: 7 }), makeOrder({ version: 8 })],
    replies: [
      ok(makeEmptyOvertime({ version: 7 })), ok({ items: [paying], next_before_id: null }),
      ok(makeSupplementDetail(10, { status: 'pending_payment', payment_status: 'paying', version: 3, paid: null })),
      ok(makePaymentQueryReply({ version: 4, status: 'scheduled', payment_status: 'paid', paid: 3600, paid_at: PAID_AT })),
      ok(makeEmptyOvertime({ version: 8, expected_end: END_60 })), ok({ items: [extended], next_before_id: null }),
    ],
  })
  await qExtended.show()
  assert.equal(qExtended.payableSupplement.value, null)
  assert.equal(qExtended.queryableSupplement.value.number, SEGMENT_NO)
  assert.equal(await qExtended.querySupplementPayment(SEGMENT_NO_2), false)
  assert.equal(await qExtended.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(qExtended.supplementCheckoutPosts().length, 0)
  assert.equal(qExtended.cashierOpens.length, 0)
  assert.deepEqual(plain(qExtended.supplementQueryPosts()[0].data), { version: 3 })
  assert.equal(qExtended.supplements.value[0].extended, true)
  assert.equal(qExtended.noticeTone.value, 'success')

  const review = makeSupplement(10, { status: 'pending_payment', payment_status: 'review' })
  const closed = makeSupplement(10, { status: 'cancelled', payment_status: 'closed', counted: false })
  const qClosed = createHarness({
    orders: [makeOrder({ version: 7 }), makeOrder({ version: 8 })],
    replies: [
      ok(makeEmptyOvertime({ version: 7 })), ok({ items: [review], next_before_id: null }),
      ok(makeSupplementDetail(10, { status: 'pending_payment', payment_status: 'review', version: 3, paid: null })),
      ok(makePaymentQueryReply({ version: 4, status: 'cancelled', payment_status: 'closed', paid: 0 })),
      ok(makeEmptyOvertime({ version: 8 })), ok({ items: [closed], next_before_id: null }),
    ],
  })
  await qClosed.show()
  assert.equal(await qClosed.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(qClosed.supplements.value[0].closed, true)
  assert.equal(qClosed.supplements.value[0].extended, false)
  assert.equal(qClosed.supplements.value[0].badgeTone, 'closed')
  assert.equal(qClosed.noticeTone.value, 'info')
  assert.match(qClosed.notice.value, /未支付，已关闭/)

  const refundedFull = makeSupplement(10, { status: 'cancelled', payment_status: 'paid', refund_status: 'full', counted: false })
  const qRefunded = createHarness({
    orders: [makeOrder({ version: 7 }), makeOrder({ version: 8 })],
    replies: [
      ok(makeEmptyOvertime({ version: 7 })), ok({ items: [paying], next_before_id: null }),
      ok(makeSupplementDetail(10, { status: 'pending_payment', payment_status: 'paying', version: 3, paid: null })),
      ok(makePaymentQueryReply({ version: 4, status: 'cancelled', payment_status: 'paid', paid: 3600, paid_at: PAID_AT })),
      ok(makeEmptyOvertime({ version: 8 })), ok({ items: [refundedFull], next_before_id: null }),
    ],
  })
  await qRefunded.show()
  assert.equal(await qRefunded.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(qRefunded.supplements.value[0].refundedFull, true)
  assert.equal(qRefunded.supplements.value[0].badgeTone, 'closed')
  assert.equal(qRefunded.supplements.value[0].badgeText, '已取消并退款')
  assert.equal(qRefunded.noticeTone.value, 'info')

  // 不确定未付：查询失败或仅返回未付都保持锁定，服务端明确可重新支付才解除
  const qUnpaid = createHarness({
    orders: Array.from({ length: 5 }, () => makeOrder({ version: 6 })),
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      Error('offline'),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      Error('offline'),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentQueryReply({ version: 1, status: 'pending_payment', payment_status: 'unpaid', paid: 0 })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentQueryReply({ version: 1, retry_eligible: true })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
    ],
  })
  await qUnpaid.show()
  assert.equal(await qUnpaid.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await qUnpaid.confirmAction(), true)
  assert.equal(qUnpaid.uncertainPaymentSegment.value, SEGMENT_NO)
  assert.equal(await qUnpaid.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(qUnpaid.uncertainPaymentSegment.value, SEGMENT_NO)
  assert.equal(qUnpaid.noticeTone.value, 'warning')
  assert.equal(await qUnpaid.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(qUnpaid.uncertainPaymentSegment.value, SEGMENT_NO)
  assert.equal(qUnpaid.payableSupplement.value, null)
  assert.match(qUnpaid.notice.value, /请勿重复支付/)
  assert.equal(await qUnpaid.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(qUnpaid.uncertainPaymentSegment.value, '')
  assert.equal(qUnpaid.payableSupplement.value.number, SEGMENT_NO)
  assert.equal(qUnpaid.noticeTone.value, 'info')
  assert.match(qUnpaid.notice.value, /仍为未支付/)
})

test('补款防双击、隐藏/迟到响应清理、切账号拦截、403/404/role_changed 与回读失败恢复', async () => {
  const unpaid = makeSupplement(10)
  const detail0 = makeSupplementDetail(10, { version: 0 })

  // 双击 requestPaySupplement 仅发 1 次详情读取
  const detailGate = delayed(ok(detail0))
  const doubleDetail = createHarness({
    orders: [makeOrder({ version: 6 })],
    replies: [ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }), detailGate.handler],
  })
  await doubleDetail.show()
  const d1 = doubleDetail.requestPaySupplement(SEGMENT_NO)
  const d2 = doubleDetail.requestPaySupplement(SEGMENT_NO)
  await detailGate.started
  assert.equal(doubleDetail.supplementDetailGets().length, 1)
  detailGate.release()
  assert.deepEqual(await Promise.all([d1, d2]), [true, false])

  // 双击 confirmAction 仅发 1 次 checkout 与 1 次收银台
  const checkoutGate = delayed(ok(makePaymentCheckoutReply({ version: 1 })))
  const doublePay = createHarness({
    orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      checkoutGate.handler,
      ok(makePaymentQueryReply({ version: 1, payment_status: 'unpaid', paid: 0 })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
    ],
  })
  await doublePay.show()
  assert.equal(await doublePay.requestPaySupplement(SEGMENT_NO), true)
  const c1 = doublePay.confirmAction()
  const c2 = doublePay.confirmAction()
  await checkoutGate.started
  assert.equal(doublePay.supplementCheckoutPosts().length, 1)
  checkoutGate.release()
  assert.deepEqual(await Promise.all([c1, c2]), [true, false])
  assert.equal(doublePay.cashierOpens.length, 1)

  // 双击 querySupplementPayment 仅发 1 次查询
  const paying = makeSupplement(10, { status: 'pending_payment', payment_status: 'paying' })
  const queryGate = delayed(ok(makePaymentQueryReply({ version: 2, status: 'pending_payment', payment_status: 'paying', paid: null })))
  const doubleQuery = createHarness({
    orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [paying], next_before_id: null }),
      ok(makeSupplementDetail(10, { status: 'pending_payment', payment_status: 'paying', version: 1, paid: null })),
      queryGate.handler,
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [paying], next_before_id: null }),
    ],
  })
  await doubleQuery.show()
  const q1 = doubleQuery.querySupplementPayment(SEGMENT_NO)
  const q2 = doubleQuery.querySupplementPayment(SEGMENT_NO)
  await queryGate.started
  assert.equal(doubleQuery.supplementQueryPosts().length, 1)
  queryGate.release()
  assert.deepEqual(await Promise.all([q1, q2]), [true, false])

  // 详情在途时隐藏并重新打开：旧详情不弹确认、不清除新操作锁
  const staleDetailGate = delayed(ok(detail0))
  const nextDetailGate = delayed(ok(detail0))
  const staleHide = createHarness({
    orders: [makeOrder({ version: 6 }), makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      staleDetailGate.handler,
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      nextDetailGate.handler,
    ],
  })
  await staleHide.show()
  const firstPrepare = staleHide.requestPaySupplement(SEGMENT_NO)
  await staleDetailGate.started
  staleHide.hide()
  assert.equal(staleHide.preparingSupplementPay.value, false)
  assert.equal(staleHide.supplements.value.length, 0)
  await staleHide.show()
  const secondPrepare = staleHide.requestPaySupplement(SEGMENT_NO)
  await nextDetailGate.started
  staleDetailGate.release()
  assert.equal(await firstPrepare, false)
  assert.equal(staleHide.preparingSupplementPay.value, true)
  assert.equal(staleHide.pendingConfirm.value, null)
  nextDetailGate.release()
  assert.equal(await secondPrepare, true)
  assert.equal(staleHide.preparingSupplementPay.value, false)

  // 确认前切账号：拒绝发起 checkout
  const ownerBefore = createHarness({
    orders: [makeOrder({ version: 6 })],
    replies: [ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }), ok(detail0)],
  })
  await ownerBefore.show()
  assert.equal(await ownerBefore.requestPaySupplement(SEGMENT_NO), true)
  ownerBefore.profile.value = { user_no: 'b' }
  assert.equal(await ownerBefore.confirmAction(), false)
  assert.equal(ownerBefore.supplementCheckoutPosts().length, 0)
  assert.equal(ownerBefore.cashierOpens.length, 0)

  // 收银台打开期间切账号：不发支付后查询、不宣称已付或已延长
  const ownerDuring = createHarness({
    orders: [makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentCheckoutReply({ version: 1 })),
    ],
    requestPayment: opts => {
      ownerDuring.profile.value = { user_no: 'b' }
      opts.success({ paid: true })
    },
  })
  await ownerDuring.show()
  assert.equal(await ownerDuring.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await ownerDuring.confirmAction(), false)
  assert.equal(ownerDuring.supplementQueryPosts().length, 0)
  assert.equal(ownerDuring.notice.value, '')

  // 详情 / 支付 / 查询返回 403 / 404 / role_changed 立即拒绝访问
  for (const deniedReply of [
    { statusCode: 403, data: { message: 'forbidden' } },
    { statusCode: 404, data: { message: 'missing' } },
    { statusCode: 409, data: { code: 'role_changed' } },
  ]) {
    const hd = createHarness({
      orders: [makeOrder({ version: 6 })],
      replies: [ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }), deniedReply],
    })
    await hd.show()
    assert.equal(await hd.requestPaySupplement(SEGMENT_NO), false)
    assert.equal(hd.isDenied(), true)
    assert.equal(hd.overtime.value, null)
    assert.equal(hd.supplements.value.length, 0)

    const hp = createHarness({
      orders: [makeOrder({ version: 6 })],
      replies: [ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }), ok(detail0), deniedReply],
    })
    await hp.show()
    assert.equal(await hp.requestPaySupplement(SEGMENT_NO), true)
    assert.equal(await hp.confirmAction(), false)
    assert.equal(hp.isDenied(), true)
    assert.equal(hp.cashierOpens.length, 0)

    const hq = createHarness({
      orders: [makeOrder({ version: 6 })],
      replies: [
        ok(makeEmptyOvertime({ version: 6 })), ok({ items: [paying], next_before_id: null }),
        ok(makeSupplementDetail(10, { status: 'pending_payment', payment_status: 'paying', version: 1, paid: null })),
        deniedReply,
      ],
    })
    await hq.show()
    assert.equal(await hq.querySupplementPayment(SEGMENT_NO), false)
    assert.equal(hq.isDenied(), true)
  }

  // 支付后重读失败：不宣称已付或已延长，重新加载后若仍未付则落入仅查询模式
  const reloadFail = createHarness({
    orders: [makeOrder({ version: 6 }), Error('offline'), makeOrder({ version: 6 })],
    replies: [
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
      ok(detail0),
      ok(makePaymentCheckoutReply({ version: 1 })),
      ok(makePaymentQueryReply({ version: 1, payment_status: 'unpaid', paid: 0 })),
      ok(makeEmptyOvertime({ version: 6 })), ok({ items: [unpaid], next_before_id: null }),
    ],
  })
  await reloadFail.show()
  assert.equal(await reloadFail.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await reloadFail.confirmAction(), true)
  assert.equal(reloadFail.failed.value, true)
  assert.equal(reloadFail.overtime.value, null)
  assert.match(reloadFail.statusText.value, /支付结果尚未核实/)
  await reloadFail.reload()
  assert.equal(reloadFail.failed.value, false)
  assert.equal(reloadFail.uncertainPaymentSegment.value, SEGMENT_NO)
  assert.equal(reloadFail.payableSupplement.value, null)
  assert.equal(reloadFail.queryableSupplement.value.number, SEGMENT_NO)
})

const listReplies = (item = makeSupplement(10)) => [
  ok(makeEmptyOvertime({ version: 6 })), ok({ items: [item], next_before_id: null }),
]
const sameOrders = count => Array.from({ length: count }, () => makeOrder({ version: 6 }))

test('支付中隐藏再返回：不重新开放付款，在途时不查询，NOTPAY 与 USERPAYING 分开处理', async () => {
  let cashier, opened
  const cashierOpened = new Promise(resolve => { opened = resolve })
  const unpaidDetail = makeSupplementDetail(10, { payment_started: true })
  const h = createHarness({
    orders: sameOrders(4),
    replies: [
      ...listReplies(), ok(unpaidDetail), ok(makePaymentCheckoutReply({ version: 1 })),
      ...listReplies(),
      ok(makePaymentQueryReply({ payment_status: 'paying', paid: null, retry_eligible: false })),
      ok(unpaidDetail), ok(makePaymentQueryReply({ retry_eligible: false })), ...listReplies(),
      ok(unpaidDetail), ok(makePaymentQueryReply({ retry_eligible: true })), ...listReplies(),
    ],
    requestPayment: opts => { cashier = opts; opened() },
  })
  await h.show()
  assert.equal(await h.requestPaySupplement(SEGMENT_NO), true)
  const flight = h.confirmAction()
  await cashierOpened
  h.hide()
  await h.show()
  assert.equal(h.payableSupplement.value, null)
  assert.equal(h.queryableSupplement.value.number, SEGMENT_NO)
  assert.equal(await h.querySupplementPayment(SEGMENT_NO), false)
  assert.equal(h.supplementDetailGets().length, 1)
  assert.match(h.notice.value, /仍在处理中/)

  cashier.success({})
  assert.equal(await flight, false)
  assert.equal(h.payableSupplement.value, null)

  assert.equal(await h.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(h.payableSupplement.value, null)
  assert.equal(await h.requestPaySupplement(SEGMENT_NO), false)

  assert.equal(await h.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(h.payableSupplement.value.number, SEGMENT_NO)
  assert.equal(h.pendingConfirm.value, null)
  assert.equal(h.cashierOpens.length, 1)
  assert.equal(h.supplementCheckoutPosts().length, 1)
  assert.equal(h.storage.size, 0)
})

test('重新进入保留待查记录，只存账号、应用和单号；换账号不沿用', async () => {
  const first = createHarness({
    orders: sameOrders(2),
    replies: [...listReplies(), ok(makeSupplementDetail()), Error('offline'), ...listReplies()],
  })
  await first.show()
  assert.equal(await first.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await first.confirmAction(), true)
  assert.deepEqual([...first.storage], [[['peizhen-supplement-check', 'testA', 'a', ORDER_NO, SEGMENT_NO].join(':'), true]])

  const again = createHarness({ storage: first.storage, orders: sameOrders(1), replies: listReplies() })
  await again.show()
  assert.equal(again.payableSupplement.value, null)
  assert.equal(again.queryableSupplement.value.number, SEGMENT_NO)
  assert.equal(await again.requestPaySupplement(SEGMENT_NO), false)
  assert.equal(again.supplementCheckoutPosts().length, 0)
  assert.equal(again.cashierOpens.length, 0)

  const other = createHarness({ owner: 'b', storage: first.storage, orders: sameOrders(1), replies: listReplies() })
  await other.show()
  assert.equal(other.payableSupplement.value.number, SEGMENT_NO)
})

test('曾见支付中，之后只显示未付仍须查询确认；已计入后清除记录', async () => {
  const paying = makeSupplement(10, { payment_status: 'paying' })
  const seen = createHarness({ orders: sameOrders(1), replies: listReplies(paying) })
  await seen.show()
  assert.equal(seen.storage.size, 1)

  const later = createHarness({ storage: seen.storage, orders: sameOrders(1), replies: listReplies() })
  await later.show()
  assert.equal(later.payableSupplement.value, null)
  assert.equal(later.queryableSupplement.value.number, SEGMENT_NO)

  const done = makeSupplement(10, { status: 'scheduled', payment_status: 'paid', counted: true })
  const settled = createHarness({ storage: seen.storage, orders: sameOrders(1), replies: listReplies(done) })
  await settled.show()
  assert.equal(settled.storage.size, 0)
})

test('服务端确认从未分配付款编号时解除锁定，不发起查款或收银台', async () => {
  const h = createHarness({
    orders: sameOrders(3),
    replies: [
      ...listReplies(), ok(makeSupplementDetail()), { statusCode: 409, data: { code: 'appointment_payment_unavailable' } },
      ...listReplies(), ok(makeSupplementDetail(10, { payment_started: false })), ...listReplies(),
    ],
  })
  await h.show()
  assert.equal(await h.requestPaySupplement(SEGMENT_NO), true)
  assert.equal(await h.confirmAction(), true)
  assert.equal(h.payableSupplement.value, null)
  assert.equal(await h.querySupplementPayment(SEGMENT_NO), true)
  assert.equal(h.payableSupplement.value.number, SEGMENT_NO)
  assert.equal(h.supplementQueryPosts().length, 0)
  assert.equal(h.cashierOpens.length, 0)
})

test('待查记录按应用隔离，本机存储不可用时按待查处理', () => {
  const storage = new Map()
  let app = 'testA'
  const checks = evaluateModule(checksLogic, { wechatAppId: () => app, uni: storageUni(storage) }, CHECK_NAMES)
  const target = { owner: 'a', number: ORDER_NO }
  checks.requirePaymentCheck(target, SEGMENT_NO)
  app = 'testB'
  assert.equal(checks.needsPaymentCheck(target, SEGMENT_NO), false)
  app = 'testA'
  assert.equal(checks.needsPaymentCheck(target, SEGMENT_NO), true)

  const fail = () => { throw Error('storage') }
  const broken = evaluateModule(checksLogic, {
    wechatAppId: () => app, uni: { getStorageSync: fail, setStorageSync: fail, removeStorageSync: fail },
  }, CHECK_NAMES)
  assert.equal(broken.needsPaymentCheck(target, SEGMENT_NO), true)
  broken.requirePaymentCheck(target, SEGMENT_NO)
  assert.equal(broken.needsPaymentCheck(target, SEGMENT_NO), true)
  broken.clearPaymentCheck(target, SEGMENT_NO)
  assert.equal(broken.needsPaymentCheck(target, SEGMENT_NO), false)
})

test('预览模式完整保留原功能，正式模式隔离其余业务、支付触发、存储与日志', () => {
  const preview = source(page, true)
  const live = source(page) + '\n' + source(logic) + '\n' + source(supplementLogic)

  for (const token of ['requestExtra', 'approveExtra', 'payExtra', 'extraBlockReason', '开发预览']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-extra|live-supplement/)

  for (const token of [
    'useBuyerOrder', 'readAppointmentOvertime', 'previewOvertime', 'proposeOvertime',
    'respondToOvertime', 'createOvertimeSupplement', 'readAppointmentSupplements',
    'readAppointmentSupplement', 'payAppointmentSupplement', 'queryAppointmentSupplementPayment',
  ]) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|booking|orders)|\/mock\/|\bpayAppointment\b|\bqueryAppointmentPayment\b|\bcoverAppointment\b|requestWechatPayment|booking\/pay|staff-overtime|requestForStaff|setStorage|getStorage|console\.|\bonLoad\b|\bonShow\b|\bonHide\b|\bonUnload\b|开发预览/
  )
})
