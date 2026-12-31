import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { localTime } from '../utils/format.js'

const page = 'pages/orders/after.vue'
const logic = 'pages/orders/live-after.js'
const ORDER_NO = '001234567890'
const SEG_A = '001234567891'
const SEG_B = '001234567892'
const SEG_C = '001234567893'
const T1 = '2026-12-29T23:15:00.000Z' // Beijing 2026-12-30 07:15
const T2 = '2026-12-30T01:30:00.000Z' // Beijing 2026-12-30 09:30

const baseOrder = {
  id: 1,
  number: ORDER_NO,
  version: 2,
  service_name: '短时陪诊',
  status: 'in_service',
  payment_status: 'paid',
  refund_status: 'partial',
  amount_due: 15901,
  paid: 15901,
  refunded: 301,
  scheduled_at: T1,
  created_at: T1,
  completed_at: null,
}

const makeSegment = (id, number, overrides = {}) => ({
  id,
  parent_number: ORDER_NO,
  number,
  minutes: 30,
  status: 'completed',
  payment_status: 'paid',
  refund_status: 'none',
  amount_due: 5000,
  counted: true,
  extension_review: false,
  scheduled_at: null,
  created_at: T1,
  ...overrides,
})

function deferred() {
  let resolve, reject
  const promise = new Promise((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove + ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'),
    '',
  )
}

function evaluate(file, context, names) {
  const code = source(file)
    .split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function createHarness(handlers = {}, { appearance = 'A' } = {}) {
  const ref = value => ({ value })
  const computed = get => ({ get value() { return get() } })
  const calls = []
  let capturedReset = null
  let capturedLoad = null
  let generation = 0
  let denied = false
  let deniedCount = 0
  let lastRow = baseOrder

  const scopeContext = ref(null)
  const scopeMessage = ref('正在读取订单…')
  const scopeFailed = ref(false)

  const readAppointmentRefunds = async number => {
    if (handlers.refunds) return handlers.refunds(number)
    return { number, segment_number: null, items: [] }
  }
  const readAppointmentBenefits = async number => {
    if (handlers.benefits) return handlers.benefits(number)
    return { number, items: [] }
  }
  const readAppointmentPassReturns = async number => {
    if (handlers.pass) return handlers.pass(number)
    return { number, items: [] }
  }
  const readAppointmentSupplements = async (number, beforeId = null) => {
    if (handlers.supplements) return handlers.supplements(number, beforeId)
    return { items: [], next_before_id: null }
  }
  const readAppointmentSupplementRefunds = async (number, segmentNumber) => {
    if (handlers.supplementRefunds) return handlers.supplementRefunds(number, segmentNumber)
    return { number, segment_number: segmentNumber, items: [] }
  }

  function makeCtx(row, target) {
    const myGen = generation
    const ctx = {
      row,
      target,
      current: () => !denied && generation === myGen && scopeContext.value === ctx,
      deny() {
        if (denied) return
        denied = true
        deniedCount++
        generation++
        scopeContext.value = null
        scopeFailed.value = false
        scopeMessage.value = '当前订单不可访问'
        capturedReset()
      },
      async request(fn, ...args) {
        calls.push({ fn, args })
        return fn(...args)
      },
    }
    return ctx
  }

  function useBuyerOrder(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      context: scopeContext,
      message: scopeMessage,
      failed: scopeFailed,
      reload: () => enter(lastRow),
    }
  }

  async function enter(row = baseOrder, target = { owner: 'u1', number: row.number, version: row.version }) {
    if (denied) return
    lastRow = row
    generation++
    scopeContext.value = null
    scopeFailed.value = false
    scopeMessage.value = '正在读取订单…'
    capturedReset()
    const ctx = makeCtx(row, target)
    scopeContext.value = ctx
    await capturedLoad(ctx)
  }

  function invalidate(reason = '身份已变化，请重新进入') {
    generation++
    scopeContext.value = null
    scopeMessage.value = reason
    capturedReset()
  }

  const baseContext = {
    ref,
    shallowRef: ref,
    computed,
    localTime,
    ...display,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
    readAppointmentRefunds,
    readAppointmentBenefits,
    readAppointmentPassReturns,
    readAppointmentSupplements,
    readAppointmentSupplementRefunds,
    useBuyerOrder,
  }

  const { useAfterSales, AFTER_TABS } = evaluate(logic, baseContext, 'useAfterSales,AFTER_TABS')
  const ui = evaluate(
    page,
    { ...baseContext, useAfterSales },
    [
      'tabs', 'order', 'tab', 'originalRefunds', 'cancellation', 'benefitRequests', 'passReturns', 'supplements',
      'sectionLoading', 'sectionError', 'hasMoreSupplements', 'supplementsLoadingMore', 'supplementsMoreError',
      'selectedSegment', 'segmentRefunds', 'segmentLoaded', 'segmentLoading', 'segmentError',
      'statusText', 'failed', 'reload', 'selectTab', 'retrySection', 'loadMoreSupplements',
      'selectSegment', 'retrySegmentRefunds',
    ].join(','),
  )

  return {
    ui,
    tabs: AFTER_TABS,
    calls,
    wrappers: {
      readAppointmentRefunds,
      readAppointmentBenefits,
      readAppointmentPassReturns,
      readAppointmentSupplements,
      readAppointmentSupplementRefunds,
    },
    enter,
    invalidate,
    isDenied: () => denied,
    deniedCount: () => deniedCount,
  }
}

test('按需加载四个分区，保留前导零、北京时间与精确分，区分申请金额与原单已退', async () => {
  const h = createHarness({
    refunds: async number => ({
      number,
      segment_number: null,
      items: [
        { refund_no: '20261230000000000001', requested_at: T1, requested_cents: 15901, status: 'processing' },
        { refund_no: '20261230000000000002', requested_at: T2, requested_cents: null, status: 'unknown' },
      ],
    }),
    benefits: async number => ({
      number,
      items: [
        { requested_at: T1, reviewed_at: T2, status: 'succeeded', credited: 120, coupon: 'return' },
      ],
    }),
    pass: async number => ({
      number,
      items: [
        { requested_at: T1, reviewed_at: T2, status: 'succeeded', name: '标准陪诊次卡', group: '短时陪诊' },
      ],
    }),
    supplements: async () => ({
      items: [makeSegment(12, SEG_A)],
      next_before_id: null,
    }),
  })

  await h.enter()
  assert.equal(h.ui.order.value.no, ORDER_NO)
  assert.equal(h.ui.order.value.name, '短时陪诊')
  assert.equal(h.ui.order.value.paid, '¥159.01')
  assert.equal(h.ui.order.value.refunded, '¥3.01')
  assert.equal(h.ui.order.value.refundStatus, '部分退款')
  assert.equal(h.calls.length, 1)
  assert.equal(h.calls[0].fn, h.wrappers.readAppointmentRefunds)
  assert.deepEqual(h.calls[0].args, [ORDER_NO])

  assert.equal(h.ui.originalRefunds.value.length, 2)
  assert.equal(h.ui.originalRefunds.value[0].requestedLabel, '¥159.01')
  assert.equal(h.ui.originalRefunds.value[0].requestedAt, '2026-12-30 07:15')
  assert.equal(h.ui.originalRefunds.value[0].statusLabel, '退款中')
  assert.equal(h.ui.originalRefunds.value[1].requestedLabel, '客服核定')
  assert.equal(h.ui.originalRefunds.value[1].statusLabel, '结果待核实')

  await h.ui.selectTab('benefits')
  assert.equal(h.calls.length, 2)
  assert.equal(h.calls[1].fn, h.wrappers.readAppointmentBenefits)
  assert.equal(h.ui.benefitRequests.value[0].creditedLabel, '120 积分')
  assert.equal(h.ui.benefitRequests.value[0].couponLabel, '原券退回')
  assert.equal(h.ui.benefitRequests.value[0].reviewedAt, '2026-12-30 09:30')

  // 切回已加载分区不重复请求
  await h.ui.selectTab('original')
  assert.equal(h.calls.length, 2)

  await h.ui.selectTab('pass')
  assert.equal(h.calls.length, 3)
  assert.equal(h.calls[2].fn, h.wrappers.readAppointmentPassReturns)
  assert.equal(h.ui.passReturns.value[0].name, '标准陪诊次卡')
  assert.equal(h.ui.passReturns.value[0].group, '短时陪诊')
  assert.equal(h.ui.passReturns.value[0].statusLabel, '已退次')

  await h.ui.selectTab('supplements')
  assert.equal(h.calls.length, 4)
  assert.equal(h.calls[3].fn, h.wrappers.readAppointmentSupplements)
  assert.deepEqual(h.calls[3].args, [ORDER_NO, null])
  assert.equal(h.ui.supplements.value.length, 1)
})

test('严格区分 0 与未知/未核定，大额安全整数按精确分展示', async () => {
  const h = createHarness({
    benefits: async number => ({
      number,
      items: [
        { requested_at: T1, reviewed_at: null, status: 'requested', credited: null, coupon: null },
        { requested_at: T1, reviewed_at: T2, status: 'succeeded', credited: 0, coupon: 'reissue' },
        { requested_at: T1, reviewed_at: T2, status: 'rejected', credited: null, coupon: null },
      ],
    }),
    supplements: async () => ({
      items: [
        makeSegment(20, SEG_A, { amount_due: null, extension_review: true, counted: false }),
        makeSegment(10, SEG_B, { amount_due: 0, payment_status: 'covered' }),
      ],
      next_before_id: null,
    }),
  })

  await h.enter({ ...baseOrder, amount_due: null, paid: null, refunded: 0, refund_status: 'none' })
  assert.equal(h.ui.order.value.due, '待确定')
  assert.equal(h.ui.order.value.paid, '待核实')
  assert.equal(h.ui.order.value.refunded, '¥0')

  await h.enter({ ...baseOrder, amount_due: Number.MAX_SAFE_INTEGER, paid: 0, refunded: 0 })
  assert.equal(h.ui.order.value.due, '¥90071992547409.91')
  assert.equal(h.ui.order.value.paid, '¥0')

  await h.ui.selectTab('benefits')
  assert.equal(h.ui.benefitRequests.value[0].creditedLabel, '待核定')
  assert.equal(h.ui.benefitRequests.value[0].couponLabel, '待核定')
  assert.equal(h.ui.benefitRequests.value[1].creditedLabel, '0 积分')
  assert.equal(h.ui.benefitRequests.value[1].couponLabel, '补发优惠券')
  assert.equal(h.ui.benefitRequests.value[2].creditedLabel, '未退还')
  assert.equal(h.ui.benefitRequests.value[2].couponLabel, '未退还')

  await h.ui.selectTab('supplements')
  assert.equal(h.ui.supplements.value[0].dueLabel, '待确定')
  assert.equal(h.ui.supplements.value[1].dueLabel, '¥0')
})

test('区分空记录与临时不可用并支持重试，不泄露原始错误', async () => {
  let benefitAttempts = 0
  let segRefundAttempts = 0
  const h = createHarness({
    refunds: async number => ({ number, segment_number: null, items: [] }),
    benefits: async number => {
      benefitAttempts++
      if (benefitAttempts === 1) throw new Error('INTERNAL_SQL_SECRET')
      return { number, items: [] }
    },
    supplements: async () => ({ items: [makeSegment(5, SEG_A)], next_before_id: null }),
    supplementRefunds: async (number, segmentNumber) => {
      segRefundAttempts++
      if (segRefundAttempts === 1) throw new Error('UPSTREAM_TIMEOUT_SECRET')
      return { number, segment_number: segmentNumber, items: [] }
    },
  })

  await h.enter()
  assert.equal(h.ui.sectionError.value, '')
  assert.deepEqual(Array.from(h.ui.originalRefunds.value), [])

  await h.ui.selectTab('benefits')
  assert.ok(h.ui.sectionError.value.length > 0)
  assert.doesNotMatch(h.ui.sectionError.value, /INTERNAL_SQL_SECRET/)
  await h.ui.retrySection()
  assert.equal(h.ui.sectionError.value, '')
  assert.deepEqual(Array.from(h.ui.benefitRequests.value), [])

  await h.ui.selectTab('supplements')
  await h.ui.selectSegment(SEG_A)
  assert.ok(h.ui.segmentError.value.length > 0)
  assert.doesNotMatch(h.ui.segmentError.value, /UPSTREAM_TIMEOUT_SECRET/)
  assert.equal(h.ui.segmentLoaded.value, false)

  await h.ui.retrySegmentRefunds()
  assert.equal(h.ui.segmentError.value, '')
  assert.equal(h.ui.segmentLoaded.value, true)
  assert.deepEqual(Array.from(h.ui.segmentRefunds.value), [])
})

test('切换分区、切换分段或重新加载后，迟到的响应不会回填或提前结束加载态', async () => {
  const slowBenefits = deferred()
  const slowPass = deferred()
  const slowSegA = deferred()
  const slowReload = deferred()
  let refundCall = 0

  const h = createHarness({
    refunds: async number => {
      refundCall++
      if (refundCall === 2) return slowReload.promise
      return {
        number,
        segment_number: null,
        items: [{ refund_no: '20261230000000000010', requested_at: T1, requested_cents: 1000, status: 'succeeded' }],
      }
    },
    benefits: () => slowBenefits.promise,
    pass: () => slowPass.promise,
    supplements: async () => ({
      items: [makeSegment(20, SEG_A), makeSegment(10, SEG_B)],
      next_before_id: null,
    }),
    supplementRefunds: async (number, segmentNumber) => {
      if (segmentNumber === SEG_A) return slowSegA.promise
      return {
        number,
        segment_number: SEG_B,
        items: [{ refund_no: '20261230000000000022', requested_at: T2, requested_cents: 2200, status: 'approved' }],
      }
    },
  })

  await h.enter()
  const pBenefits = h.ui.selectTab('benefits')
  assert.equal(h.ui.sectionLoading.value, true)
  const pPass = h.ui.selectTab('pass')
  assert.equal(h.ui.tab.value, 'pass')
  assert.equal(h.ui.sectionLoading.value, true)

  // benefits 迟到返回，不得污染 pass 的 loading 状态或写入旧分区数据
  slowBenefits.resolve({
    number: ORDER_NO,
    items: [{ requested_at: T1, reviewed_at: T2, status: 'succeeded', credited: 50, coupon: null }],
  })
  await pBenefits
  assert.equal(h.ui.tab.value, 'pass')
  assert.equal(h.ui.sectionLoading.value, true)
  assert.deepEqual(Array.from(h.ui.benefitRequests.value), [])

  slowPass.resolve({ number: ORDER_NO, items: [] })
  await pPass
  assert.equal(h.ui.sectionLoading.value, false)

  // 加时分段切换：SEG_A 迟到返回不得覆盖 SEG_B，也不得混入原单退款
  await h.ui.selectTab('supplements')
  const pSegA = h.ui.selectSegment(SEG_A)
  await h.ui.selectSegment(SEG_B)
  assert.equal(h.ui.selectedSegment.value.number, SEG_B)
  assert.equal(h.ui.segmentRefunds.value[0].refundNo, '20261230000000000022')

  slowSegA.resolve({
    number: ORDER_NO,
    segment_number: SEG_A,
    items: [{ refund_no: '20261230000000000011', requested_at: T1, requested_cents: 1100, status: 'failed' }],
  })
  await pSegA
  assert.equal(h.ui.selectedSegment.value.number, SEG_B)
  assert.equal(h.ui.segmentRefunds.value[0].refundNo, '20261230000000000022')
  assert.equal(h.ui.originalRefunds.value[0].refundNo, '20261230000000000010')

  // reload 期间旧请求迟到失败不得覆盖新代次
  const pSecond = h.enter()
  await h.enter({ ...baseOrder, service_name: '新版服务', version: 3 })
  slowReload.reject(new Error('late_network_error'))
  await pSecond
  assert.equal(h.ui.order.value.name, '新版服务')
  assert.equal(h.ui.sectionError.value, '')
  assert.equal(h.ui.originalRefunds.value.length, 1)
})

test('加时分页单调递增校验、去重、失败保留已加载页，且仅允许查询已加载真实分段的退款', async () => {
  let pageCalls = 0
  const h = createHarness({
    supplements: async (number, beforeId) => {
      pageCalls++
      if (beforeId === null) {
        return { items: [makeSegment(30, SEG_A), makeSegment(20, SEG_B)], next_before_id: 20 }
      }
      if (pageCalls === 2) throw new Error('temp_offline')
      // 返回含重复项与非单调游标（next_before_id === beforeId），须去重并停止继续翻页
      return {
        items: [makeSegment(20, SEG_B), makeSegment(10, SEG_C), makeSegment(10, SEG_C)],
        next_before_id: 20,
      }
    },
    supplementRefunds: async (number, segmentNumber) => ({
      number,
      segment_number: segmentNumber,
      items: [{ refund_no: '20261230000000000033', requested_at: T2, requested_cents: 3300, status: 'succeeded' }],
    }),
  })

  await h.enter()
  await h.ui.selectTab('supplements')
  assert.deepEqual(Array.from(h.ui.supplements.value.map(s => s.id)), [30, 20])
  assert.equal(h.ui.hasMoreSupplements.value, true)

  // 翻页失败保留第 1 页并提示重试
  await h.ui.loadMoreSupplements()
  assert.deepEqual(Array.from(h.ui.supplements.value.map(s => s.id)), [30, 20])
  assert.ok(h.ui.supplementsMoreError.value.length > 0)
  assert.equal(h.ui.hasMoreSupplements.value, true)

  // 重试成功，去重且非单调游标安全终止
  await h.ui.loadMoreSupplements()
  assert.equal(h.ui.supplementsMoreError.value, '')
  assert.deepEqual(Array.from(h.ui.supplements.value.map(s => s.id)), [30, 20, 10])
  assert.equal(h.ui.hasMoreSupplements.value, false)

  // 忽略未加载的分段号或原单号
  const beforeSegCalls = h.calls.length
  await h.ui.selectSegment('999999999999')
  await h.ui.selectSegment(ORDER_NO)
  assert.equal(h.calls.length, beforeSegCalls)

  // 选中真实已加载分段时传入双单号
  await h.ui.selectSegment(SEG_C)
  const lastCall = h.calls.at(-1)
  assert.equal(lastCall.fn, h.wrappers.readAppointmentSupplementRefunds)
  assert.deepEqual(lastCall.args, [ORDER_NO, SEG_C])
  assert.equal(h.ui.segmentRefunds.value[0].requestedLabel, '¥33')
})

test('身份失效立即清空全部状态并忽略迟到回执，403 触发不可逆 deny', async () => {
  const pendingBenefits = deferred()
  const h = createHarness({
    benefits: () => pendingBenefits.promise,
    pass: async () => { throw { statusCode: 403 } },
  })

  await h.enter()
  const p = h.ui.selectTab('benefits')
  h.invalidate('登录账号已变化，请重新进入')
  assert.equal(h.ui.order.value, null)
  assert.equal(h.ui.tab.value, 'original')
  assert.equal(h.ui.sectionLoading.value, false)
  assert.deepEqual(Array.from(h.ui.originalRefunds.value), [])

  pendingBenefits.resolve({
    number: ORDER_NO,
    items: [{ requested_at: T1, reviewed_at: T2, status: 'succeeded', credited: 10, coupon: null }],
  })
  await p
  assert.equal(h.ui.order.value, null)
  assert.deepEqual(Array.from(h.ui.benefitRequests.value), [])

  // 重新进入后遇到 403 立即清空并永久阻断
  await h.enter()
  assert.equal(h.ui.order.value.no, ORDER_NO)
  await h.ui.selectTab('pass')
  assert.equal(h.isDenied(), true)
  assert.equal(h.deniedCount(), 1)
  assert.equal(h.ui.order.value, null)
  assert.equal(h.ui.sectionLoading.value, false)
  assert.equal(h.ui.statusText.value, '当前订单不可访问')
})

const cancelledOrder = { ...baseOrder, status: 'cancelled', refund_status: 'processing', refunded: 0 }
const cancelRefund = { refund_no: '20261230000000000099', status: 'succeeded', requested_cents: 15901, refunded_cents: 15901 }
const withCancellation = extra => async number => ({ number, segment_number: null, items: [], ...extra })

test('已取消已支付订单单独展示取消退款，服务售后历史仍为空', async () => {
  const h = createHarness({ refunds: withCancellation({ cancellation: cancelRefund }) })
  await h.enter(cancelledOrder)
  assert.deepEqual(Array.from(h.ui.originalRefunds.value), [])
  assert.equal(h.ui.cancellation.value.refundNo, cancelRefund.refund_no)
  assert.equal(h.ui.cancellation.value.statusLabel, '已退款')
  assert.equal(h.ui.cancellation.value.requestedLabel, '¥159.01')
  assert.equal(h.ui.cancellation.value.resultLabel, '实际退款 ¥159.01')
  assert.equal(h.calls.length, 1)
})

test('未成功或金额未提供时，不把申请金额当作实际退款', async () => {
  for (const status of ['requested', 'approved', 'processing', 'unknown', 'failed', 'rejected']) {
    const h = createHarness({ refunds: withCancellation({ cancellation: { ...cancelRefund, status, refunded_cents: null } }) })
    await h.enter(cancelledOrder)
    assert.equal(h.ui.cancellation.value.resultLabel, '尚未确认退款成功')
  }
  const h = createHarness({ refunds: withCancellation({ cancellation: { ...cancelRefund, refunded_cents: null } }) })
  await h.enter(cancelledOrder)
  assert.equal(h.ui.cancellation.value.resultLabel, '实际退款金额待核实')
})

test('区分无现金、无记录、服务端未提供与仅服务售后', async () => {
  const noCash = createHarness({ refunds: withCancellation({ cancellation: null }) })
  await noCash.enter({ ...cancelledOrder, paid: 0 })
  assert.match(noCash.ui.cancellation.value.note, /现金实付为 ¥0/)

  const none = createHarness({ refunds: withCancellation({ cancellation: null }) })
  await none.enter(cancelledOrder)
  assert.equal(none.ui.cancellation.value.note, '暂无取消退款记录，如有疑问请联系客服核实')

  const zeroCash = createHarness({ refunds: withCancellation({ cancellation: { ...cancelRefund, refunded_cents: 0 } }) })
  await zeroCash.enter(cancelledOrder)
  assert.equal(zeroCash.ui.cancellation.value.resultLabel, '实际退款 ¥0')

  const absent = createHarness({ refunds: withCancellation({}) })
  await absent.enter({ ...cancelledOrder, paid: null })
  assert.match(absent.ui.cancellation.value.note, /暂未取得/)

  const serviceOnly = createHarness({ refunds: withCancellation({ cancellation: null }) })
  await serviceOnly.enter()
  assert.equal(serviceOnly.ui.cancellation.value, null)
})

test('身份失效或无权访问时清除取消退款信息', async () => {
  const h = createHarness({ refunds: withCancellation({ cancellation: cancelRefund }) })
  await h.enter(cancelledOrder)
  h.invalidate()
  assert.equal(h.ui.cancellation.value, null)

  const denied = createHarness({ refunds: async () => { throw { statusCode: 403 } } })
  await denied.enter(cancelledOrder)
  assert.equal(denied.isDenied(), true)
  assert.equal(denied.ui.cancellation.value, null)
  assert.equal(denied.ui.order.value, null)
})

test('保留离线预览分支，正式分支支持 A/B/C 外观且完全只读无写操作', () => {
  const preview = source(page, true)
  const live = source(page) + '\n' + source(logic)

  assert.match(preview, /store\/booking/)
  assert.match(preview, /applyRefund/)
  assert.match(preview, /custom-panel/)
  assert.doesNotMatch(preview, /live-after/)

  assert.match(live, /useAfterSales/)
  assert.match(live, /useBuyerOrder/)
  assert.match(live, /custom-page-header/)
  assert.match(live, /care-second/)
  assert.match(live, /adjust-third/)
  assert.match(live, /case-third/)
  assert.doesNotMatch(live, /applyRefund|store\/(?:local|booking|orders)|\/mock\/|custom-panel|custom-consultation|<picker|<input|<textarea|setStorage|navigateTo|switchTab|requestPayment/)
})
