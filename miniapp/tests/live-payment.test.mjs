import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const payPage = 'pages/booking/pay.vue'
const resultPage = 'pages/booking/result.vue'
const logic = 'pages/booking/live-payment.js'
const ORDER_NO = '261230000041'
const OTHER_NO = '261230000099'
const BUYER = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const FUTURE_EXPIRES = '2027-01-02T12:00:00.000Z'
const PAID_AT = '2026-12-30T06:00:00.000Z'
const CASHIER_PARAMS = {
  timeStamp: '1780000000',
  nonceStr: 'a'.repeat(32),
  package: 'prepay_id=example_1-2',
  signType: 'HMAC-SHA256',
  paySign: 'A'.repeat(64),
}

const makeOrder = (overrides = {}) => ({
  id: 1,
  number: ORDER_NO,
  version: 0,
  service_name: '半日陪诊',
  status: 'pending_payment',
  payment_status: 'unpaid',
  refund_status: 'none',
  amount_due: 5200,
  paid: 0,
  refunded: 0,
  scheduled_at: '2026-12-31T01:00:00.000Z',
  created_at: '2026-12-30T05:00:00.000Z',
  completed_at: null,
  ...overrides,
})

const makeZeroOrder = (overrides = {}) => makeOrder({
  status: 'pending_settlement',
  payment_status: 'settling',
  amount_due: 0,
  paid: 0,
  ...overrides,
})

const makeCheckout = (overrides = {}) => ({
  number: ORDER_NO,
  segment_number: null,
  version: 1,
  amount_due: 5200,
  expires_at: FUTURE_EXPIRES,
  payment_params: CASHIER_PARAMS,
  ...overrides,
})

const makePaymentReceipt = (overrides = {}) => ({
  number: ORDER_NO,
  segment_number: null,
  version: 1,
  status: 'pending_payment',
  payment_status: 'paying',
  amount_due: 5200,
  paid: null,
  paid_at: null,
  expires_at: FUTURE_EXPIRES,
  review: false,
  extension_review: false,
  ...overrides,
})

const makePaidReceipt = (overrides = {}) => makePaymentReceipt({
  version: 2,
  status: 'pending_confirmation',
  payment_status: 'paid',
  paid: 5200,
  paid_at: PAID_AT,
  ...overrides,
})

const makeCoveredReceipt = (overrides = {}) => ({
  number: ORDER_NO,
  segment_number: null,
  version: 1,
  status: 'pending_confirmation',
  payment_status: 'covered',
  amount_due: 0,
  paid: 0,
  paid_at: null,
  expires_at: null,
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

function evaluate(file, context, names) {
  const code = source(file).split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function createHarness({
  kind = 'pay',
  orders = [],
  replies = [],
  appearance = 'A',
  owner = 'a',
  roleScoped = true,
  cashier = null,
  requestOverride = null,
  pages = [],
  clock = null,
} = {}) {
  const apiReplies = roleScoped ? [ok(BUYER), ...replies] : [...replies]
  const session = accountRuntime(
    'appointment-payments',
    'payAppointment,queryAppointmentPayment,coverAppointment',
    apiReplies,
    credential(owner),
  )
  session.profile.value = { user_no: owner }

  const opens = []
  const redirects = []
  const backs = []
  const navigates = []
  let pageStack = pages

  session.uni.requestPayment = opts => {
    opens.push(opts)
    if (cashier) return cashier(opts)
    opts.success({ paid: true })
  }
  session.uni.redirectTo = opts => {
    redirects.push(opts)
    if (opts.success) opts.success()
  }
  session.uni.navigateBack = opts => {
    backs.push(opts)
    if (opts.success) opts.success()
  }
  session.uni.navigateTo = opts => {
    navigates.push(opts)
    if (opts.success) opts.success()
  }

  const ref = value => ({ value })
  const computed = get => ({ get value() { return get() } })

  let capturedReset = null
  let capturedLoad = null
  const scopeContext = ref(null)
  const scopeMessage = ref('正在读取订单…')
  const scopeFailed = ref(false)
  let generation = 0
  let denied = false
  let orderIndex = 0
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
        if (!current()) throw new Error('请重新打开订单')
        try {
          const invoke = () => roleScoped ? session.asBuyer(activeRole, apiFn, ...args) : apiFn(...args)
          const result = requestOverride ? await requestOverride(apiFn, args, invoke) : await invoke()
          if (!current()) throw new Error('请重新打开订单')
          return result
        } catch (error) {
          if (error?.statusCode === 403 || error?.code === 'role_changed' || error?.code === 'role_unavailable') {
            if (current()) this.deny()
          }
          throw error
        }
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
    if (roleScoped && !activeRole) {
      activeRole = await session.readSessionRole()
      if (denied || myReloadGen !== generation) return
    }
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
      scopeMessage.value = '暂时无法读取订单'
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
    computed,
    localTime,
    ...display,
    payAppointment: session.payAppointment,
    queryAppointmentPayment: session.queryAppointmentPayment,
    coverAppointment: session.coverAppointment,
    useBuyerOrder,
    uni: session.uni,
    getCurrentPages: () => pageStack,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
    ...clock?.context,
  }
  const mod = evaluate(logic, baseCtx, 'useLivePay,useLiveResult')
  const ui = kind === 'pay'
    ? evaluate(
      payPage,
      { ...baseCtx, useLivePay: mod.useLivePay },
      'order,payMode,pendingConfirm,cashierPending,uncertain,busy,busyLabel,reloading,notice,noticeTone,pageTitle,hero,expired,countdown,canPay,canCover,canQuery,canRefresh,canOpenResult,canOpenDetail,statusText,failed,requestPay,requestCover,cancelConfirm,confirmAction,queryPayment,reload,openResult,openDetail',
    )
    : evaluate(
      resultPage,
      { ...baseCtx, useLiveResult: mod.useLiveResult },
      'order,outcome,querying,reloading,busy,notice,noticeTone,canQuery,canRefresh,canOpenDetail,statusText,failed,queryPayment,reload,openDetail',
    )

  return {
    ...session,
    ...ui,
    opens,
    redirects,
    backs,
    navigates,
    scopeContext,
    scopeFailed,
    scopeMessage,
    isDenied: () => denied,
    setPages: next => { pageStack = next },
    posts: action => session.calls.filter(call => call.method === 'POST' && call.url.endsWith('/payment/' + action)),
    hide() {
      generation += 1
      scopeContext.value = null
      capturedReset?.()
    },
    show: () => runReload(),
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

test('正向支付在外观 A/B/C 下均需显式确认，加载零写入，收银台三种回调均跳结果页核实且不落盘', async () => {
  const outcomes = [
    ['A', opts => opts.success({ paid: true })],
    ['B', opts => opts.fail({ errMsg: 'requestPayment:fail cancel' })],
    ['C', opts => opts.fail({ errMsg: 'requestPayment:fail unknown' })],
  ]
  for (const [appearance, cashier] of outcomes) {
    const h = createHarness({
      kind: 'pay',
      appearance,
      roleScoped: true,
      cashier,
      orders: [makeOrder({ version: 0 })],
      replies: [ok(makeCheckout({ version: 1 })), ok(makePaymentReceipt({ version: 1 }))],
    })
    await h.show()
    assert.equal(h.payMode.value, 'pay')
    assert.equal(h.canPay.value, true)
    assert.equal(h.canCover.value, false)
    assert.equal(h.canQuery.value, false)
    assert.equal(h.posts('checkout').length, 0)
    assert.equal(h.opens.length, 0)
    assert.equal(h.redirects.length, 0)

    // 取消确认不发起任何写入或收银台
    assert.equal(h.requestCover(), false)
    assert.equal(h.requestPay(), true)
    assert.ok(h.pendingConfirm.value)
    assert.equal(h.canPay.value, false)
    h.cancelConfirm()
    assert.equal(h.pendingConfirm.value, null)
    assert.equal(h.posts('checkout').length, 0)
    assert.equal(h.opens.length, 0)

    // 显式确认后拉起收银台并查单，最终跳结果页重新读取原单
    assert.equal(h.requestPay(), true)
    await h.confirmAction()
    assert.equal(h.posts('checkout').length, 1)
    assert.equal(h.posts('query').length, 1)
    assert.equal(h.opens.length, 1)
    assert.deepEqual(plain(h.posts('checkout')[0].data), { version: 0 })
    assert.deepEqual(plain(h.posts('query')[0].data), { version: 1 })
    assert.equal(h.posts('checkout')[0].header['X-Role-Version'], BUYER.role_version)
    assert.equal(h.posts('query')[0].header['X-Role-Version'], BUYER.role_version)
    assert.equal('owner' in h.posts('checkout')[0].data, false)
    assert.deepEqual(plain(h.redirects.map(r => r.url)), ['/pages/booking/result?no=' + ORDER_NO])
    assert.equal(h.writes.length, 0)
  }
})

test('零元权益结清独立确认（含 version 0），走 roleScoped 携带 X-Role-Version，不拉起收银台', async () => {
  const h = createHarness({
    kind: 'pay',
    roleScoped: true,
    orders: [makeZeroOrder({ version: 0 })],
    replies: [ok(makeCoveredReceipt({ version: 1 }))],
  })
  await h.show()
  assert.equal(h.payMode.value, 'cover')
  assert.equal(h.canCover.value, true)
  assert.equal(h.canPay.value, false)
  assert.equal(h.canQuery.value, false)
  assert.equal(h.requestPay(), false)
  assert.equal(h.posts('cover').length, 0)

  assert.equal(h.requestCover(), true)
  assert.equal(h.pendingConfirm.value.kind, 'cover')
  await h.confirmAction()
  assert.equal(h.posts('cover').length, 1)
  assert.equal(h.posts('cover')[0].header['X-Role-Version'], BUYER.role_version)
  assert.deepEqual(plain(h.posts('cover')[0].data), { version: 0 })
  assert.equal(h.opens.length, 0)
  assert.deepEqual(plain(h.redirects.map(r => r.url)), ['/pages/booking/result?no=' + ORDER_NO])
  assert.equal(h.writes.length, 0)
})

test('缺金额、错状态、已付/已结清/已关闭/退款等订单绝不开放支付或权益结清', async () => {
  const blockedCases = [
    makeOrder({ paid: null }), makeZeroOrder({ paid: null }),
    makeOrder({ amount_due: null }),
    makeOrder({ amount_due: 0 }),
    makeZeroOrder({ amount_due: null }),
    makeZeroOrder({ amount_due: 100 }),
    makeOrder({ status: 'coordinating', amount_due: null }),
    makeOrder({ status: 'pending_confirmation', payment_status: 'paid', paid: 5200 }),
    makeOrder({ status: 'pending_confirmation', payment_status: 'covered', amount_due: 0, paid: 0 }),
    makeOrder({ status: 'cancelled', payment_status: 'closed', paid: 0 }),
    makeOrder({ status: 'cancelled', payment_status: 'unpaid', paid: 0 }),
    makeOrder({ status: 'in_service', payment_status: 'unpaid', paid: 0 }),
    makeOrder({ status: 'completed', payment_status: 'paid', paid: 5200, completed_at: PAID_AT }),
    makeOrder({ refund_status: 'processing' }),
    makeOrder({ refund_status: 'partial', paid: 5200, refunded: 100 }),
    makeOrder({ paid: 100 }),
    makeZeroOrder({ paid: 1 }),
  ]
  for (const row of blockedCases) {
    const h = createHarness({ kind: 'pay', orders: [row] })
    await h.show()
    assert.equal(h.canPay.value, false)
    assert.equal(h.canCover.value, false)
    assert.equal(h.canQuery.value, false)
    assert.equal(h.requestPay(), false)
    assert.equal(h.requestCover(), false)
    assert.equal(h.posts('checkout').length, 0)
    assert.equal(h.posts('cover').length, 0)
    assert.equal(h.opens.length, 0)
  }
})

test('paying/review 永不开放支付或结清，仅在明确正金额时允许显式查单并刷新原单', async () => {
  for (const payment_status of ['paying', 'review']) {
    const h = createHarness({
      kind: 'pay',
      roleScoped: true,
      orders: [
        makeOrder({ payment_status, amount_due: 5200, version: 3 }),
        makeOrder({ status: 'pending_confirmation', payment_status: 'paid', amount_due: 5200, paid: 5200, version: 4 }),
      ],
      replies: [ok(makePaidReceipt({ version: 4, status: 'pending_confirmation' }))],
    })
    await h.show()
    assert.equal(h.payMode.value, 'query')
    assert.equal(h.canPay.value, false)
    assert.equal(h.canCover.value, false)
    assert.equal(h.canQuery.value, true)
    assert.equal(h.posts('query').length, 0)

    await h.queryPayment()
    assert.equal(h.posts('query').length, 1)
    assert.equal(h.posts('query')[0].header['X-Role-Version'], BUYER.role_version)
    assert.equal(h.payMode.value, 'settled')
    assert.equal(h.order.value.paidConfirmed, true)
    assert.equal(h.noticeTone.value, 'success')

    // 金额缺失或为 0 时不允许调用现金查单接口
    for (const amount_due of [null, 0]) {
      const noQuery = createHarness({
        kind: 'pay',
        roleScoped: true,
        orders: [makeOrder({ payment_status, amount_due, paid: null })],
      })
      await noQuery.show()
      assert.equal(noQuery.canPay.value, false)
      assert.equal(noQuery.canCover.value, false)
      assert.equal(noQuery.canQuery.value, false)
    }
  }
})

test('409/断网/会话刷新/畸形回执均不自动重试且阻止二次提交，403/404/role_changed 不可逆拦截', async () => {
  const ambiguousCases = [
    [Error('offline'), 'pay'],
    [{ statusCode: 409, data: { code: 'version_conflict', message: '隐私原文' } }, 'pay'],
    [{ statusCode: 500, data: { message: '内部错误' } }, 'cover'],
    [ok(makeCoveredReceipt({ version: 0 })), 'cover'],
    [ok(makeCoveredReceipt({ payment_status: 'paid' })), 'cover'],
  ]
  for (const [reply, mode] of ambiguousCases) {
    const isCover = mode === 'cover'
    const h = createHarness({
      kind: 'pay',
      roleScoped: isCover,
      orders: [isCover ? makeZeroOrder({ version: 0 }) : makeOrder({ version: 0 })],
      replies: [reply],
    })
    await h.show()
    assert.equal(isCover ? h.requestCover() : h.requestPay(), true)
    await h.confirmAction()
    assert.equal(h.uncertain.value, true)
    assert.equal(h.canPay.value, false)
    assert.equal(h.canCover.value, false)
    assert.equal(h.canQuery.value, !isCover)
    assert.equal(h.noticeTone.value, 'warning')
    assert.doesNotMatch(h.notice.value, /隐私原文|内部错误/)
    assert.equal(h.redirects.length, 0)
    assert.equal(h.posts(isCover ? 'cover' : 'checkout').length, 1)
  }

  // 会话刷新导致的 confirmation_required 不自动重发
  let throwRefresh = true
  const refreshed = createHarness({
    kind: 'pay',
    roleScoped: true,
    orders: [makeZeroOrder({ version: 0 })],
    replies: [],
    requestOverride: (_fn, _args, runReal) => {
      if (throwRefresh) {
        throwRefresh = false
        const error = new Error('登录已恢复')
        error.code = 'confirmation_required'
        return Promise.reject(error)
      }
      return runReal()
    },
  })
  await refreshed.show()
  assert.equal(refreshed.requestCover(), true)
  await refreshed.confirmAction()
  assert.equal(refreshed.uncertain.value, true)
  assert.match(refreshed.notice.value, /未自动重发/)
  assert.equal(refreshed.canCover.value, false)

  // 收银台回执畸形（模拟绕过请求层投影）不跳结果页
  const badCashier = createHarness({
    kind: 'pay',
    roleScoped: false,
    orders: [makeOrder({ version: 0 })],
    replies: [],
    requestOverride: async () => ({ cashier: 'returned', payment: makePaymentReceipt({ amount_due: 1 }) }),
  })
  await badCashier.show()
  assert.equal(badCashier.requestPay(), true)
  await badCashier.confirmAction()
  assert.equal(badCashier.uncertain.value, true)
  assert.equal(badCashier.redirects.length, 0)

  // 403 / 404 / role_changed 直接拒绝访问
  for (const deniedReply of [
    { statusCode: 403, data: { message: 'forbidden' } },
    { statusCode: 404, data: { message: 'missing' } },
    { statusCode: 409, data: { code: 'role_changed' } },
  ]) {
    const d = createHarness({
      kind: 'pay',
      roleScoped: true,
      orders: [makeZeroOrder({ version: 0 })],
      replies: [deniedReply],
    })
    await d.show()
    assert.equal(d.requestCover(), true)
    await d.confirmAction()
    assert.equal(d.isDenied(), true)
    assert.equal(d.order.value, null)
    assert.equal(d.redirects.length, 0)
  }
})

test('收银台跨 onHide/onShow 维持单飞保护，防双击，切账号/拒绝访问后迟到结果不串改状态', async () => {
  // 1. 隐藏后返回前台时收银台仍在途：保留 cashierPending 禁用所有操作，结算后跳结果页
  let finishCashier
  const cashierOpened = new Promise(resolve => { finishCashier = resolve })
  let invokeCashierResolve
  const h = createHarness({
    kind: 'pay',
    roleScoped: false,
    orders: [makeOrder({ version: 0 }), makeOrder({ version: 1, payment_status: 'paying' })],
    replies: [ok(makeCheckout({ version: 1 })), ok(makePaymentReceipt({ version: 1 }))],
    cashier: opts => {
      invokeCashierResolve = () => opts.success({ paid: true })
      finishCashier()
    },
  })
  await h.show()
  assert.equal(h.requestPay(), true)
  const p1 = h.confirmAction()
  const p2 = h.confirmAction()
  await cashierOpened
  assert.equal(h.cashierPending.value, true)
  assert.equal(h.posts('checkout').length, 1)

  h.hide()
  assert.equal(h.order.value, null)
  assert.equal(h.pendingConfirm.value, null)
  assert.equal(h.cashierPending.value, true)

  await h.show()
  assert.equal(h.cashierPending.value, true)
  assert.equal(h.canPay.value, false)
  assert.equal(h.requestPay(), false)

  invokeCashierResolve()
  await Promise.all([p1, p2])
  assert.equal(h.cashierPending.value, false)
  assert.deepEqual(plain(h.redirects.map(r => r.url)), ['/pages/booking/result?no=' + ORDER_NO])

  // 2. 隐藏期间收银台完成，返回前台重新读取时再跳结果页
  let resolveHiddenCashier
  const hiddenOpened = new Promise(resolve => { resolveHiddenCashier = resolve })
  let endHiddenCashier
  const hHidden = createHarness({
    kind: 'pay',
    roleScoped: false,
    orders: [makeOrder({ version: 0 }), makeOrder({ version: 1, payment_status: 'paying' })],
    replies: [ok(makeCheckout({ version: 1 })), ok(makePaymentReceipt({ version: 1 }))],
    cashier: opts => {
      endHiddenCashier = () => opts.fail({ errMsg: 'requestPayment:fail cancel' })
      resolveHiddenCashier()
    },
  })
  await hHidden.show()
  assert.equal(hHidden.requestPay(), true)
  const hiddenFlight = hHidden.confirmAction()
  await hiddenOpened
  hHidden.hide()
  endHiddenCashier()
  await hiddenFlight
  assert.equal(hHidden.redirects.length, 0)
  await hHidden.show()
  assert.deepEqual(plain(hHidden.redirects.map(r => r.url)), ['/pages/booking/result?no=' + ORDER_NO])

  // 3. 收银台未结束期间发生身份/应用切换（deny），迟到结算不得回填或跳转
  let openedDenied
  const deniedReady = new Promise(resolve => { openedDenied = resolve })
  let finishDenied
  const hDenied = createHarness({
    kind: 'pay',
    roleScoped: false,
    orders: [makeOrder({ version: 0 })],
    replies: [ok(makeCheckout({ version: 1 })), ok(makePaidReceipt({ version: 2 }))],
    cashier: opts => {
      finishDenied = () => opts.success({ paid: true })
      openedDenied()
    },
  })
  await hDenied.show()
  assert.equal(hDenied.requestPay(), true)
  const deniedFlight = hDenied.confirmAction()
  await deniedReady
  hDenied.deny()
  finishDenied()
  await deniedFlight
  assert.equal(hDenied.order.value, null)
  assert.equal(hDenied.redirects.length, 0)
  assert.equal(hDenied.cashierPending.value, false)

  // 4. 迟到的查单响应不覆盖新页面状态
  const lateQuery = delayed(ok(makePaidReceipt({ version: 4 })))
  const hQuery = createHarness({
    kind: 'pay',
    roleScoped: true,
    orders: [
      makeOrder({ payment_status: 'paying', version: 3 }),
      makeOrder({ payment_status: 'review', version: 3 }),
    ],
    replies: [lateQuery.handler],
  })
  await hQuery.show()
  const qPromise = hQuery.queryPayment()
  await lateQuery.started
  hQuery.hide()
  await hQuery.show()
  assert.equal(hQuery.order.value.paymentCode, 'review')
  lateQuery.release()
  await qPromise
  assert.equal(hQuery.order.value.paymentCode, 'review')
  assert.equal(hQuery.busy.value, false)
  assert.equal(hQuery.canQuery.value, true)
})

test('结果页直接读取无写入无跳转，正确区分已付/权益结清/退款/关闭/未付/核实中并支持显式查单', async () => {
  const paidOk = createHarness({
    kind: 'result',
    orders: [makeOrder({ status: 'pending_confirmation', payment_status: 'paid', amount_due: 5200, paid: 5200 })],
  })
  await paidOk.show()
  assert.equal(paidOk.outcome.value.tone, 'success')
  assert.equal(paidOk.outcome.value.heading, '支付成功')
  assert.equal(paidOk.canQuery.value, false)
  assert.equal(paidOk.posts('query').length, 0)
  assert.equal(paidOk.redirects.length, 0)

  const coveredOk = createHarness({
    kind: 'result',
    orders: [makeZeroOrder({ status: 'pending_confirmation', payment_status: 'covered', paid: 0 })],
  })
  await coveredOk.show()
  assert.equal(coveredOk.outcome.value.tone, 'success')
  assert.equal(coveredOk.outcome.value.heading, '权益已结清')
  assert.match(coveredOk.outcome.value.note, /非现金支付/)
  assert.equal(coveredOk.canQuery.value, false)

  const refunded = createHarness({
    kind: 'result',
    orders: [makeOrder({ status: 'cancelled', payment_status: 'paid', refund_status: 'partial', amount_due: 5200, paid: 5200, refunded: 1200 })],
  })
  await refunded.show()
  assert.equal(refunded.outcome.value.heading, '原单已支付')
  assert.match(refunded.outcome.value.note, /部分退款/)
  assert.match(refunded.outcome.value.note, /¥12/)

  const closed = createHarness({
    kind: 'result',
    orders: [makeOrder({ status: 'cancelled', payment_status: 'closed', paid: 0 })],
  })
  await closed.show()
  assert.equal(closed.outcome.value.tone, 'closed')
  assert.equal(closed.outcome.value.heading, '交易已关闭')
  assert.equal(closed.canQuery.value, false)

  const inconsistent = createHarness({
    kind: 'result',
    orders: [makeOrder({ status: 'pending_confirmation', payment_status: 'paid', amount_due: 5200, paid: 100 })],
  })
  await inconsistent.show()
  assert.equal(inconsistent.outcome.value.tone, 'waiting')
  assert.equal(inconsistent.outcome.value.heading, '支付金额待核实')

  const settling = createHarness({
    kind: 'result',
    orders: [makeZeroOrder()],
  })
  await settling.show()
  assert.equal(settling.outcome.value.heading, '待权益结清')
  assert.equal(settling.canQuery.value, false)

  const unpaid = createHarness({
    kind: 'result',
    orders: [makeOrder({ status: 'pending_payment', payment_status: 'unpaid', amount_due: 5200 })],
  })
  await unpaid.show()
  assert.equal(unpaid.outcome.value.heading, '尚未支付')
  assert.equal(unpaid.canQuery.value, true)
  assert.equal(unpaid.redirects.length, 0)

  // 结果页显式查单后以重新读取的原单状态为准
  const verified = createHarness({
    kind: 'result',
    roleScoped: true,
    orders: [
      makeOrder({ status: 'pending_payment', payment_status: 'paying', amount_due: 5200, version: 2 }),
      makeOrder({ status: 'pending_confirmation', payment_status: 'paid', amount_due: 5200, paid: 5200, version: 3 }),
    ],
    replies: [ok(makePaidReceipt({ version: 3 }))],
  })
  await verified.show()
  assert.equal(verified.outcome.value.heading, '付款结果核实中')
  assert.equal(verified.canQuery.value, true)
  await verified.queryPayment()
  assert.equal(verified.posts('query').length, 1)
  assert.equal(verified.posts('query')[0].header['X-Role-Version'], BUYER.role_version)
  assert.equal(verified.outcome.value.heading, '支付成功')
  assert.equal(verified.canQuery.value, false)
  assert.equal(verified.writes.length, 0)
})

test('外观 B 的支付金额和结果区分待付、待查、已结清和关闭，结果未知保留防重复提醒', async () => {
  const due = makeOrder({ amount_due: 29800 })
  for (const [row, payTone, resultTone] of [
    [due, 'pay', 'waiting'],
    [makeZeroOrder(), 'cover', 'waiting'],
    [{ ...due, payment_status: 'paying', paid: null }, 'waiting', 'waiting'],
    [{ ...due, payment_status: 'review', paid: null }, 'waiting', 'waiting'],
    [{ ...due, status: 'pending_confirmation', payment_status: 'paid', paid: 29800 }, 'success', 'success'],
    [makeZeroOrder({ status: 'completed', payment_status: 'covered' }), 'success', 'success'],
    [{ ...due, status: 'cancelled', payment_status: 'closed' }, 'closed', 'closed'],
  ]) {
    const pay = createHarness({ appearance: 'B', orders: [row] })
    const result = createHarness({ appearance: 'B', kind: 'result', orders: [row] })
    await pay.show()
    await result.show()
    assert.equal(pay.hero.value.amountText, row.amount_due ? '¥298' : '¥0')
    assert.equal(pay.hero.value.tone, payTone)
    assert.equal(result.outcome.value.tone, resultTone)
    if (payTone === 'waiting') assert.match(pay.hero.value.note, /勿重复支付/)
    if (resultTone === 'waiting' && row.amount_due) assert.match(result.outcome.value.note, /勿重复支付/)
  }
})

test('外观 B 标题与金额继承状态区配色，通用价格色不再覆盖金额', () => {
  const css = source('pages/booking/live-payment.scss')
  assert.doesNotMatch(css, /\.live-payment\s+\.live-hero\.is-\w+\s+\.live-hero-(amount|note)\b/)
  for (const field of ['hero-label', 'hero-amount', 'hero-note', 'result-heading']) {
    const selector = '.care-second.live-payment .live-' + field
    assert.ok(css.includes(selector))
    assert.match(css.split(selector)[1], /^[^{]*\{[^}]*color:\s*inherit;/)
  }
})

test('返回原单详情按栈去重，避免重复压栈或错回其他订单', async () => {
  const fromSameDetail = createHarness({
    kind: 'result',
    orders: [makeOrder()],
    pages: [
      { route: 'pages/orders/index', options: {} },
      { route: 'pages/orders/detail', options: { no: ORDER_NO } },
      { route: 'pages/booking/result', options: { no: ORDER_NO } },
    ],
  })
  await fromSameDetail.show()
  fromSameDetail.openDetail()
  assert.equal(fromSameDetail.backs.length, 1)
  assert.equal(fromSameDetail.backs[0].delta, 1)
  assert.equal(fromSameDetail.redirects.length, 0)

  const fromOtherDetail = createHarness({
    kind: 'result',
    orders: [makeOrder()],
    pages: [
      { route: 'pages/orders/detail', options: { no: OTHER_NO } },
      { route: 'pages/booking/result', options: { no: ORDER_NO } },
    ],
  })
  await fromOtherDetail.show()
  fromOtherDetail.openDetail()
  assert.equal(fromOtherDetail.backs.length, 0)
  assert.deepEqual(plain(fromOtherDetail.redirects.map(r => r.url)), ['/pages/orders/detail?no=' + ORDER_NO])
})

function fakeClock(start) {
  let now = Date.parse(start)
  let id = 0
  const timers = new Map()
  return {
    context: {
      Date: { now: () => now, parse: Date.parse },
      setInterval: fn => { timers.set(++id, fn); return id },
      clearInterval: handle => timers.delete(handle),
    },
    // 前台经过时间会触发定时器；后台经过时间不会。
    advance(ms) { now += ms; for (const fn of [...timers.values()]) fn() },
    skip(ms) { now += ms },
    running: () => timers.size,
  }
}

const SERVER_NOW = '2027-01-02T11:58:30.000Z'
const timedOrder = (overrides = {}) => makeOrder({
  payment_expires_at: FUTURE_EXPIRES,
  server_time: SERVER_NOW,
  ...overrides,
})

test('付款倒计时按服务端时间与原单固定期限计算，重读不顺延', async () => {
  // 设备时间偏差三年，也按服务端时间倒计时。
  const clock = fakeClock('2030-01-01T00:00:00.000Z')
  const h = createHarness({
    clock,
    orders: [timedOrder(), timedOrder({ server_time: '2027-01-02T11:59:00.000Z' })],
  })
  await h.show()
  assert.equal(h.countdown.value, '1:30')
  assert.equal(h.canPay.value, true)
  clock.advance(1000)
  assert.equal(h.countdown.value, '1:29')
  clock.advance(29000)
  await h.reload()
  assert.equal(h.countdown.value, '1:00')
  assert.equal(clock.running(), 1)
  h.hide()
  assert.equal(clock.running(), 0)
})

test('到期后关闭确认层与付款入口，只允许查原单', async () => {
  const clock = fakeClock(SERVER_NOW)
  const h = createHarness({ clock, orders: [timedOrder()] })
  await h.show()
  assert.equal(h.requestPay(), true)
  clock.advance(90000)
  assert.equal(h.pendingConfirm.value, null)
  assert.equal(h.expired.value, true)
  assert.equal(h.countdown.value, '')
  assert.equal(h.canPay.value, false)
  assert.equal(h.canQuery.value, true)
  assert.equal(h.hero.value.label, '付款时间已到')
  assert.equal(h.requestPay(), false)
  await h.confirmAction()
  assert.equal(h.posts('checkout').length, 0)
  assert.equal(h.opens.length, 0)
  assert.equal(clock.running(), 0)
})

test('定时器未触发时确认付款也重新判断期限；回到前台直接识别已到期', async () => {
  const clock = fakeClock(SERVER_NOW)
  const h = createHarness({ clock, orders: [timedOrder()] })
  await h.show()
  assert.equal(h.requestPay(), true)
  clock.skip(90000)
  await h.confirmAction()
  assert.equal(h.posts('checkout').length, 0)
  assert.equal(h.opens.length, 0)

  const resumed = fakeClock(SERVER_NOW)
  const r = createHarness({
    clock: resumed,
    orders: [timedOrder(), timedOrder({ server_time: '2027-01-02T12:05:00.000Z' })],
  })
  await r.show()
  r.hide()
  resumed.skip(390000)
  await r.show()
  assert.equal(r.expired.value, true)
  assert.equal(r.canPay.value, false)
  assert.equal(r.canQuery.value, true)
  assert.equal(resumed.running(), 0)
})

test('已付、零元和核实中订单不显示倒计时，也不因期限改变原有操作', async () => {
  const past = { payment_expires_at: '2027-01-02T11:00:00.000Z', server_time: SERVER_NOW }
  for (const [row, mode] of [
    [makeOrder({ ...past, status: 'pending_confirmation', payment_status: 'paid', paid: 5200 }), 'settled'],
    [makeZeroOrder({ server_time: SERVER_NOW, payment_expires_at: null }), 'cover'],
    [makeOrder({ ...past, payment_status: 'paying', paid: null }), 'query'],
  ]) {
    const clock = fakeClock(SERVER_NOW)
    const h = createHarness({ clock, orders: [row] })
    await h.show()
    assert.equal(h.payMode.value, mode)
    assert.equal(h.expired.value, false)
    assert.equal(h.countdown.value, '')
    assert.equal(h.canCover.value, mode === 'cover')
    assert.equal(h.canQuery.value, mode === 'query')
    assert.equal(clock.running(), 0)
  }
})

test('预览模式完整保留原功能，正式模式隔离其余业务、补款、存储、日志与直接生命周期钩子', () => {
  const payPreview = source(payPage, true)
  const resultPreview = source(resultPage, true)
  for (const token of ['checkout', 'queryOriginal', 'queryChannels', 'payment-third.scss', 'careIcons.payment']) {
    assert.ok(payPreview.includes(token), token)
  }
  for (const token of ['settled', 'queryOriginal', 'queryChannels', 'returnToMember', 'payment-third.scss']) {
    assert.ok(resultPreview.includes(token), token)
  }
  assert.doesNotMatch(payPreview, /live-payment/)
  assert.doesNotMatch(resultPreview, /live-payment/)

  const live = source(payPage) + '\n' + source(resultPage) + '\n' + source(logic)
  for (const token of ['useBuyerOrder', 'payAppointment', 'queryAppointmentPayment', 'coverAppointment', 'useLivePay', 'useLiveResult']) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|booking|orders)|utils\/settlement|\/mock\/|payAppointmentSupplement|queryAppointmentSupplementPayment|careIcons\.payment|setStorage|getStorage|console\.|\bonLoad\b|\bonShow\b|\bonHide\b|\bonUnload\b/,
  )
})

test('appointments 请求层仅在详情校验并透出可选布尔 payment_started，不透出 payment_no', async () => {
  const appts = accountRuntime('appointments', 'readAppointments,readAppointment', [
    ok(makeOrder({ payment_started: false, payment_no: '261231999888' })),
    ok(makeOrder({ payment_started: true, payment_no: '261231999888' })),
    ok(makeOrder({ payment_no: '261231999888' })),
    ok(makeOrder({ payment_started: null })),
    ok(makeOrder({ payment_started: 1 })),
    ok(makeOrder({ payment_started: 'true' })),
    ok({ items: [makeOrder({ payment_started: true, payment_no: '261231999888' })], next_before_id: null }),
  ])
  const detailFalse = await appts.readAppointment(ORDER_NO)
  assert.equal(detailFalse.payment_started, false)
  assert.equal('payment_no' in detailFalse, false)

  const detailTrue = await appts.readAppointment(ORDER_NO)
  assert.equal(detailTrue.payment_started, true)
  assert.equal('payment_no' in detailTrue, false)

  const detailLegacy = await appts.readAppointment(ORDER_NO)
  assert.equal('payment_started' in detailLegacy, false)
  assert.equal('payment_no' in detailLegacy, false)

  for (let i = 0; i < 3; i += 1) {
    await assert.rejects(() => appts.readAppointment(ORDER_NO))
  }

  const list = await appts.readAppointments()
  assert.equal('payment_started' in list.items[0], false)
  assert.equal('payment_no' in list.items[0], false)
})

test('原单超时后跨隐藏重进与重读持续拦截，未启动及旧接口无号不锁死，非布尔被拒绝', async () => {
  // 1. payment_started: false 允许首次支付，超时后重进仍 payment_started: true 且 unpaid 必须保持锁定
  const started = createHarness({
    kind: 'pay',
    roleScoped: true,
    clock: fakeClock(SERVER_NOW),
    orders: [
      timedOrder({ payment_started: false }),
      timedOrder({ payment_started: true }),
      timedOrder({ payment_started: true }),
    ],
    replies: [Error('cashier_timeout')],
  })
  await started.show()
  assert.equal(started.canPay.value, true)
  assert.equal(started.pageTitle.value, '确认支付')
  assert.equal(started.requestPay(), true)
  await started.confirmAction()
  assert.equal(started.uncertain.value, true)
  assert.equal(started.canPay.value, false)
  assert.equal(started.canQuery.value, true)
  assert.equal(started.posts('checkout').length, 1)

  started.hide()
  await started.show()
  assert.equal(started.uncertain.value, true)
  assert.equal(started.canPay.value, false)
  assert.equal(started.canQuery.value, true)
  assert.equal(started.pageTitle.value, '核实付款结果')
  assert.equal(started.requestPay(), false)
  await started.reload()
  assert.equal(started.canPay.value, false)
  assert.equal(started.canQuery.value, true)
  assert.equal(started.posts('checkout').length, 1)

  // 2. 旧接口省略 payment_started 时靠内存守卫跨隐藏重进拦截；但服务端明确返回 false 时放开（不误锁无号单）
  const legacy = createHarness({
    kind: 'pay',
    roleScoped: false,
    clock: fakeClock(SERVER_NOW),
    orders: [timedOrder(), timedOrder(), timedOrder({ payment_started: false })],
    replies: [Error('cashier_timeout')],
  })
  await legacy.show()
  assert.equal(legacy.canPay.value, true)
  assert.equal(legacy.requestPay(), true)
  await legacy.confirmAction()
  legacy.hide()
  await legacy.show()
  assert.equal(legacy.canPay.value, false)
  assert.equal(legacy.canQuery.value, true)
  assert.equal(legacy.requestPay(), false)
  await legacy.reload()
  assert.equal(legacy.canPay.value, true)
  assert.equal(legacy.uncertain.value, false)

  // 3. 冷重进直接见到 payment_started: true + unpaid 立即拦截；非布尔 payment_started 拒绝加载
  const cold = createHarness({
    kind: 'pay',
    clock: fakeClock(SERVER_NOW),
    orders: [timedOrder({ payment_started: true })],
  })
  await cold.show()
  assert.equal(cold.canPay.value, false)
  assert.equal(cold.canQuery.value, true)
  assert.equal(cold.pageTitle.value, '核实付款结果')
  assert.equal(cold.requestPay(), false)

  const badFlag = createHarness({
    kind: 'pay',
    clock: fakeClock(SERVER_NOW),
    orders: [timedOrder({ payment_started: 'true' })],
  })
  await badFlag.show()
  assert.equal(badFlag.order.value, null)
  assert.equal(badFlag.canPay.value, false)
  assert.equal(badFlag.failed.value, true)
})

test('仅显式手动查单返回匹配 retry_eligible===true 且重读一致未过期时才放开一次重试，其余情况绝不解锁', async () => {
  const unpaidEligible = (overrides = {}) => makePaymentReceipt({
    version: 1,
    status: 'pending_payment',
    payment_status: 'unpaid',
    paid: 0,
    paid_at: null,
    retry_eligible: true,
    ...overrides,
  })

  // 1. 合法 retry_eligible: true + 一致重读解锁，不自动重提；发起重试后解锁立即消耗，隐藏重进也重置解锁
  const unlockFlow = createHarness({
    kind: 'pay',
    roleScoped: true,
    clock: fakeClock(SERVER_NOW),
    orders: [
      timedOrder({ version: 1, payment_started: true }),
      timedOrder({ version: 1, payment_started: true }),
      timedOrder({ version: 1, payment_started: true }),
      timedOrder({ version: 1, payment_started: true }),
      timedOrder({ version: 1, payment_started: true }),
    ],
    replies: [
      ok(unpaidEligible()),
      Error('retry_timeout'),
      ok(unpaidEligible()),
    ],
  })
  await unlockFlow.show()
  assert.equal(unlockFlow.canPay.value, false)
  assert.equal(unlockFlow.canQuery.value, true)
  await unlockFlow.queryPayment()
  assert.equal(unlockFlow.posts('checkout').length, 0)
  assert.equal(unlockFlow.canPay.value, true)
  assert.equal(unlockFlow.uncertain.value, false)
  assert.equal(unlockFlow.pageTitle.value, '确认支付')

  // 发起重试后立即消耗解锁，超时后再次跨隐藏重进锁定
  assert.equal(unlockFlow.requestPay(), true)
  await unlockFlow.confirmAction()
  assert.equal(unlockFlow.posts('checkout').length, 1)
  assert.equal(unlockFlow.canPay.value, false)
  unlockFlow.hide()
  await unlockFlow.show()
  assert.equal(unlockFlow.canPay.value, false)
  assert.equal(unlockFlow.canQuery.value, true)

  // 解锁后未支付直接隐藏重进，解锁同样失效
  await unlockFlow.queryPayment()
  assert.equal(unlockFlow.canPay.value, true)
  unlockFlow.hide()
  await unlockFlow.show()
  assert.equal(unlockFlow.canPay.value, false)
  assert.equal(unlockFlow.canQuery.value, true)

  // 2. 不解锁矩阵：retry_eligible false/缺失、USERPAYING、查单失败/409、错单号/金额/旧版本/回执与重读版本不一致
  const lockedCases = [
    { reply: ok(unpaidEligible({ retry_eligible: false })), fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: ok(unpaidEligible({ retry_eligible: undefined })), fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: ok(makePaymentReceipt({ version: 1, payment_status: 'paying', paid: null, retry_eligible: true })), fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: ok(makePaymentReceipt({ version: 1, payment_status: 'paying', paid: null })), fresh: timedOrder({ version: 1, payment_status: 'paying', paid: null, payment_started: true }) },
    { reply: { statusCode: 500, data: { message: 'boom' } }, fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: { statusCode: 409, data: { code: 'version_conflict' } }, fresh: timedOrder({ version: 2, payment_started: true }) },
    { reply: ok(unpaidEligible({ number: OTHER_NO })), fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: ok(unpaidEligible({ amount_due: 5300 })), fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: ok(unpaidEligible({ version: 0 })), fresh: timedOrder({ version: 1, payment_started: true }) },
    { reply: ok(unpaidEligible({ version: 1 })), fresh: timedOrder({ version: 2, payment_started: true }) },
  ]
  for (const item of lockedCases) {
    const h = createHarness({
      kind: 'pay',
      roleScoped: true,
      clock: fakeClock(SERVER_NOW),
      orders: [timedOrder({ version: 1, payment_started: true }), item.fresh],
      replies: [item.reply],
    })
    await h.show()
    assert.equal(h.canPay.value, false)
    await h.queryPayment()
    assert.equal(h.canPay.value, false)
    assert.equal(h.requestPay(), false)
    assert.equal(h.posts('checkout').length, 0)
  }

  // 3. 收银台返回时自动查单即使带 retry_eligible: true 也不解锁（模拟跳转结果页失败留在原页）
  const autoReturn = createHarness({
    kind: 'pay',
    roleScoped: false,
    clock: fakeClock(SERVER_NOW),
    orders: [timedOrder({ payment_started: false }), timedOrder({ payment_started: true })],
    replies: [ok(makeCheckout({ version: 1 })), ok(unpaidEligible({ version: 1 }))],
  })
  autoReturn.uni.redirectTo = opts => { opts.fail?.() }
  await autoReturn.show()
  assert.equal(autoReturn.requestPay(), true)
  await autoReturn.confirmAction()
  assert.equal(autoReturn.posts('query').length, 1)
  assert.equal(autoReturn.canPay.value, false)
  assert.equal(autoReturn.canQuery.value, true)
  autoReturn.hide()
  await autoReturn.show()
  assert.equal(autoReturn.canPay.value, false)
  assert.equal(autoReturn.canQuery.value, true)

  // 4. 已到期订单即使返回 retry_eligible: true 也不解锁
  const expiredClock = fakeClock('2027-01-02T12:00:01.000Z')
  const expiredCase = createHarness({
    kind: 'pay',
    roleScoped: true,
    clock: expiredClock,
    orders: [
      timedOrder({ version: 1, payment_started: true, server_time: '2027-01-02T12:00:01.000Z' }),
      timedOrder({ version: 1, payment_started: true, server_time: '2027-01-02T12:00:01.000Z' }),
    ],
    replies: [ok(unpaidEligible({ version: 1, expires_at: FUTURE_EXPIRES }))],
  })
  await expiredCase.show()
  assert.equal(expiredCase.expired.value, true)
  assert.equal(expiredCase.hero.value.label, '付款时间已到')
  await expiredCase.queryPayment()
  assert.equal(expiredCase.canPay.value, false)
  assert.equal(expiredCase.requestPay(), false)

  // 5. 内存守卫按 owner/app/number 隔离；已付/关闭/零元流程不受 payment_started 影响
  const scopedOrder = createHarness({
    kind: 'pay',
    roleScoped: false,
    clock: fakeClock(SERVER_NOW),
    orders: [timedOrder(), timedOrder({ number: OTHER_NO })],
    replies: [Error('timeout')],
  })
  await scopedOrder.show()
  assert.equal(scopedOrder.requestPay(), true)
  await scopedOrder.confirmAction()
  scopedOrder.hide()
  await scopedOrder.show()
  assert.equal(scopedOrder.canPay.value, true)

  const scopedApp = createHarness({
    kind: 'pay',
    roleScoped: false,
    clock: fakeClock(SERVER_NOW),
    orders: [timedOrder(), timedOrder()],
    replies: [Error('timeout')],
  })
  await scopedApp.show()
  assert.equal(scopedApp.requestPay(), true)
  await scopedApp.confirmAction()
  scopedApp.hide()
  scopedApp.app.value = 'testB'
  await scopedApp.show()
  assert.equal(scopedApp.canPay.value, true)

  for (const [row, mode, cover] of [
    [makeOrder({ status: 'pending_confirmation', payment_status: 'paid', paid: 5200, payment_started: true }), 'settled', false],
    [makeOrder({ status: 'cancelled', payment_status: 'closed', paid: 0, payment_started: true }), 'closed', false],
    [makeZeroOrder({ payment_started: false }), 'cover', true],
  ]) {
    const u = createHarness({ kind: 'pay', orders: [row] })
    await u.show()
    assert.equal(u.payMode.value, mode)
    assert.equal(u.canPay.value, false)
    assert.equal(u.canCover.value, cover)
    assert.equal(u.uncertain.value, false)
  }
})
