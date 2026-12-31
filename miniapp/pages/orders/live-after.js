import { computed, ref, shallowRef } from 'vue'
import { localTime } from '@/utils/format.js'
import { readAppointmentRefunds, readAppointmentSupplementRefunds } from '@/request/appointment-refunds.js'
import { readAppointmentBenefits, readAppointmentPassReturns } from '@/request/appointment-benefits.js'
import { readAppointmentSupplements } from '@/request/appointment-supplements.js'
import { useBuyerOrder } from './buyer-order.js'
import { states, payments, refunds, amount } from './display.js'

export const AFTER_TABS = [
  { key: 'original', label: '原单退款' },
  { key: 'benefits', label: '退分退券' },
  { key: 'pass', label: '退次记录' },
  { key: 'supplements', label: '加时补款' },
]

const REFUND_ITEM_STATUS = {
  requested: '待审核',
  approved: '已核准',
  rejected: '已驳回',
  processing: '退款中',
  unknown: '结果待核实',
  succeeded: '已退款',
  failed: '退款失败',
}

const BENEFIT_STATUS = {
  requested: '待审核',
  pending: '处理中',
  succeeded: '已退还',
  rejected: '已驳回',
}

const COUPON_ACTION = {
  return: '原券退回',
  reissue: '补发优惠券',
}

const PASS_RETURN_STATUS = {
  requested: '待审核',
  succeeded: '已退次',
  rejected: '已驳回',
}

const time = value => localTime(Date.parse(value))
const price = cents => '¥' + amount(cents)

function formatOrder(row) {
  return {
    no: row.number,
    name: row.service_name,
    status: states[row.status] || '状态待核实',
    payment: payments[row.payment_status] || '状态待核实',
    refundStatus: refunds[row.refund_status] || '状态待核实',
    due: row.amount_due === null ? '待确定' : price(row.amount_due),
    paid: row.paid === null ? '待核实' : price(row.paid),
    refunded: price(row.refunded),
    cancelled: row.status === 'cancelled',
    noCash: row.paid === 0,
  }
}

// row 为 undefined 表示服务端未提供，null 表示没有取消退款记录。
function formatCancellation(row, { cancelled, noCash }) {
  if (!row) {
    if (!cancelled) return null
    if (noCash) return { note: '本单现金实付为 ¥0，暂无取消退款记录' }
    return { note: row === null ? '暂无取消退款记录，如有疑问请联系客服核实' : '暂未取得取消退款进度，请联系客服核实' }
  }
  let resultLabel = '尚未确认退款成功'
  if (row.status === 'succeeded') {
    resultLabel = row.refunded_cents === null ? '实际退款金额待核实' : '实际退款 ' + price(row.refunded_cents)
  }
  return {
    refundNo: row.refund_no,
    statusLabel: REFUND_ITEM_STATUS[row.status] || '状态待核实',
    requestedLabel: row.requested_cents === null ? '待核实' : price(row.requested_cents),
    resultLabel,
  }
}

function formatRefundItem(item) {
  return {
    refundNo: item.refund_no,
    requestedAt: time(item.requested_at),
    requestedCents: item.requested_cents,
    requestedLabel: item.requested_cents === null ? '客服核定' : price(item.requested_cents),
    status: item.status,
    statusLabel: REFUND_ITEM_STATUS[item.status] || '状态待核实',
  }
}

function formatBenefitItem(item) {
  const nullFallback = item.status === 'rejected' ? '未退还' : item.status === 'succeeded' ? '未涉及' : '待核定'
  return {
    requestedAt: time(item.requested_at),
    reviewedAt: item.reviewed_at ? time(item.reviewed_at) : null,
    status: item.status,
    statusLabel: BENEFIT_STATUS[item.status] || '状态待核实',
    credited: item.credited,
    creditedLabel: item.credited === null ? nullFallback : item.credited + ' 积分',
    coupon: item.coupon,
    couponLabel: item.coupon === null ? nullFallback : (COUPON_ACTION[item.coupon] || '状态待核实'),
  }
}

function formatPassReturnItem(item) {
  return {
    requestedAt: time(item.requested_at),
    reviewedAt: item.reviewed_at ? time(item.reviewed_at) : null,
    status: item.status,
    statusLabel: PASS_RETURN_STATUS[item.status] || '状态待核实',
    name: item.name,
    group: item.group,
  }
}

function formatSupplementItem(item) {
  return {
    id: item.id,
    parentNumber: item.parent_number,
    number: item.number,
    minutes: item.minutes,
    status: item.status,
    statusLabel: states[item.status] || '状态待核实',
    paymentStatus: item.payment_status,
    paymentLabel: payments[item.payment_status] || '状态待核实',
    refundStatus: item.refund_status,
    refundLabel: refunds[item.refund_status] || '状态待核实',
    amountDue: item.amount_due,
    dueLabel: item.amount_due === null ? '待确定' : price(item.amount_due),
    counted: item.counted,
    extensionReview: item.extension_review,
    scheduledAt: item.scheduled_at ? time(item.scheduled_at) : null,
    createdAt: time(item.created_at),
  }
}

function sectionErrorMessage(targetTab) {
  if (targetTab === 'original') return '暂时无法读取原单退款记录，请重试'
  if (targetTab === 'benefits') return '暂时无法读取退分退券记录，请重试'
  if (targetTab === 'pass') return '暂时无法读取退次记录，请重试'
  return '暂时无法读取加时补款记录，请重试'
}

export function useAfterSales() {
  const order = shallowRef(null)
  const tab = ref('original')
  const originalRefunds = shallowRef([])
  const cancellation = shallowRef(null)
  const benefitRequests = shallowRef([])
  const passReturns = shallowRef([])
  const supplements = shallowRef([])

  const sectionLoading = ref(false)
  const sectionError = ref('')
  const supplementsNextBeforeId = ref(null)
  const supplementsLoadingMore = ref(false)
  const supplementsMoreError = ref('')
  const hasMoreSupplements = computed(() => supplementsNextBeforeId.value !== null)

  const selectedSegment = shallowRef(null)
  const segmentRefunds = shallowRef([])
  const segmentLoaded = ref(false)
  const segmentLoading = ref(false)
  const segmentError = ref('')

  const loaded = { original: false, benefits: false, pass: false, supplements: false }
  const supplementSeenIds = new Set()
  const supplementSeenNumbers = new Set()
  let supplementMinId = null
  let sectionToken = 0
  let moreToken = 0
  let segmentToken = 0

  function clearSegmentState() {
    segmentToken++
    selectedSegment.value = null
    segmentRefunds.value = []
    segmentLoaded.value = false
    segmentLoading.value = false
    segmentError.value = ''
  }

  function reset() {
    sectionToken++
    moreToken++
    order.value = null
    tab.value = 'original'
    originalRefunds.value = []
    cancellation.value = null
    benefitRequests.value = []
    passReturns.value = []
    supplements.value = []
    loaded.original = false
    loaded.benefits = false
    loaded.pass = false
    loaded.supplements = false
    sectionLoading.value = false
    sectionError.value = ''
    supplementsNextBeforeId.value = null
    supplementsLoadingMore.value = false
    supplementsMoreError.value = ''
    supplementSeenIds.clear()
    supplementSeenNumbers.clear()
    supplementMinId = null
    clearSegmentState()
  }

  function applySupplementPage(page, number, beforeId, replace) {
    if (!page || !Array.isArray(page.items)) throw new Error('invalid')
    if (replace) {
      supplementSeenIds.clear()
      supplementSeenNumbers.clear()
      supplementMinId = null
      clearSegmentState()
    }

    const nextItems = replace ? [] : [...supplements.value]
    let lastId = replace ? null : supplementMinId
    let added = 0

    for (const row of page.items) {
      if (!row || !Number.isSafeInteger(row.id) || row.id <= 0) throw new Error('invalid')
      if (row.parent_number !== number || row.number === number) throw new Error('invalid')
      if (beforeId !== null && row.id >= beforeId) continue
      if (supplementSeenIds.has(row.id) || supplementSeenNumbers.has(row.number)) continue
      if (lastId !== null && row.id >= lastId) continue
      supplementSeenIds.add(row.id)
      supplementSeenNumbers.add(row.number)
      lastId = row.id
      nextItems.push(formatSupplementItem(row))
      added++
    }

    supplements.value = nextItems
    supplementMinId = lastId

    const cursor = page.next_before_id
    const validCursor = cursor !== null &&
      Number.isSafeInteger(cursor) &&
      cursor > 0 &&
      (beforeId === null || cursor < beforeId) &&
      lastId !== null &&
      cursor <= lastId &&
      added > 0
    supplementsNextBeforeId.value = validCursor ? cursor : null
  }

  async function fetchSection(targetTab, ctxOverride = null) {
    const ctx = ctxOverride || scope.context.value
    if (!ctx || !ctx.current()) return
    const token = ++sectionToken
    moreToken++
    supplementsLoadingMore.value = false
    supplementsMoreError.value = ''
    if (targetTab !== 'supplements') clearSegmentState()
    sectionLoading.value = true
    sectionError.value = ''
    const number = ctx.target.number

    try {
      if (targetTab === 'original') {
        const data = await ctx.request(readAppointmentRefunds, number)
        if (!ctx.current() || token !== sectionToken || tab.value !== targetTab) return
        if (!data || data.number !== number || data.segment_number !== null || !Array.isArray(data.items)) {
          throw new Error('invalid')
        }
        originalRefunds.value = data.items.map(formatRefundItem)
        cancellation.value = formatCancellation(data.cancellation, order.value)
        loaded.original = true
        return
      }

      if (targetTab === 'benefits') {
        const data = await ctx.request(readAppointmentBenefits, number)
        if (!ctx.current() || token !== sectionToken || tab.value !== targetTab) return
        if (!data || data.number !== number || !Array.isArray(data.items)) {
          throw new Error('invalid')
        }
        benefitRequests.value = data.items.map(formatBenefitItem)
        loaded.benefits = true
        return
      }

      if (targetTab === 'pass') {
        const data = await ctx.request(readAppointmentPassReturns, number)
        if (!ctx.current() || token !== sectionToken || tab.value !== targetTab) return
        if (!data || data.number !== number || !Array.isArray(data.items)) {
          throw new Error('invalid')
        }
        passReturns.value = data.items.map(formatPassReturnItem)
        loaded.pass = true
        return
      }

      if (targetTab === 'supplements') {
        const page = await ctx.request(readAppointmentSupplements, number, null)
        if (!ctx.current() || token !== sectionToken || tab.value !== targetTab) return
        applySupplementPage(page, number, null, true)
        loaded.supplements = true
      }
    } catch (error) {
      if (!ctx.current()) return
      if (error?.statusCode === 403) {
        ctx.deny()
        return
      }
      if (token !== sectionToken || tab.value !== targetTab) return
      sectionError.value = sectionErrorMessage(targetTab)
    } finally {
      if (ctx.current() && token === sectionToken && tab.value === targetTab) {
        sectionLoading.value = false
      }
    }
  }

  async function load(ctx) {
    if (!ctx.current()) return
    order.value = formatOrder(ctx.row)
    await fetchSection(tab.value, ctx)
  }

  const scope = useBuyerOrder(reset, load)

  function selectTab(nextTab) {
    const ctx = scope.context.value
    if (!ctx || !ctx.current()) return
    if (!AFTER_TABS.some(item => item.key === nextTab)) return
    if (tab.value === nextTab) return
    tab.value = nextTab
    sectionToken++
    moreToken++
    sectionLoading.value = false
    sectionError.value = ''
    supplementsLoadingMore.value = false
    supplementsMoreError.value = ''
    if (nextTab !== 'supplements') clearSegmentState()
    if (!loaded[nextTab]) return fetchSection(nextTab, ctx)
  }

  function retrySection() {
    const ctx = scope.context.value
    if (!ctx || !ctx.current()) return
    return fetchSection(tab.value, ctx)
  }

  async function loadMoreSupplements() {
    const ctx = scope.context.value
    if (!ctx || !ctx.current() || tab.value !== 'supplements') return
    if (sectionLoading.value || supplementsLoadingMore.value) return
    const beforeId = supplementsNextBeforeId.value
    if (beforeId === null) return

    const token = ++moreToken
    const currentSectionToken = sectionToken
    supplementsLoadingMore.value = true
    supplementsMoreError.value = ''
    const number = ctx.target.number

    try {
      const page = await ctx.request(readAppointmentSupplements, number, beforeId)
      if (!ctx.current() || token !== moreToken || currentSectionToken !== sectionToken || tab.value !== 'supplements') return
      applySupplementPage(page, number, beforeId, false)
    } catch (error) {
      if (!ctx.current()) return
      if (error?.statusCode === 403) {
        ctx.deny()
        return
      }
      if (token !== moreToken || currentSectionToken !== sectionToken || tab.value !== 'supplements') return
      supplementsMoreError.value = '暂时无法加载更多加时分段，请重试'
    } finally {
      if (ctx.current() && token === moreToken && currentSectionToken === sectionToken && tab.value === 'supplements') {
        supplementsLoadingMore.value = false
      }
    }
  }

  async function fetchSegmentRefunds(segment) {
    const ctx = scope.context.value
    if (!ctx || !ctx.current() || tab.value !== 'supplements') return
    const token = ++segmentToken
    const currentSectionToken = sectionToken
    selectedSegment.value = segment
    segmentRefunds.value = []
    segmentLoaded.value = false
    segmentLoading.value = true
    segmentError.value = ''
    const number = ctx.target.number
    const segmentNumber = segment.number

    try {
      const data = await ctx.request(readAppointmentSupplementRefunds, number, segmentNumber)
      if (!ctx.current() || token !== segmentToken || currentSectionToken !== sectionToken || tab.value !== 'supplements') return
      if (!data || data.number !== number || data.segment_number !== segmentNumber || !Array.isArray(data.items)) {
        throw new Error('invalid')
      }
      segmentRefunds.value = data.items.map(formatRefundItem)
      segmentLoaded.value = true
    } catch (error) {
      if (!ctx.current()) return
      if (error?.statusCode === 403) {
        ctx.deny()
        return
      }
      if (token !== segmentToken || currentSectionToken !== sectionToken || tab.value !== 'supplements') return
      segmentError.value = '暂时无法读取该加时分段的退款记录，请重试'
    } finally {
      if (ctx.current() && token === segmentToken && currentSectionToken === sectionToken && tab.value === 'supplements') {
        segmentLoading.value = false
      }
    }
  }

  function selectSegment(segmentNumber) {
    const ctx = scope.context.value
    if (!ctx || !ctx.current() || tab.value !== 'supplements') return
    if (typeof segmentNumber !== 'string') return
    const found = supplements.value.find(item =>
      item.number === segmentNumber &&
      item.parentNumber === ctx.target.number &&
      item.number !== ctx.target.number,
    )
    if (!found) return
    return fetchSegmentRefunds(found)
  }

  function retrySegmentRefunds() {
    const seg = selectedSegment.value
    if (!seg) return
    return selectSegment(seg.number)
  }

  return {
    tabs: AFTER_TABS,
    order,
    tab,
    originalRefunds,
    cancellation,
    benefitRequests,
    passReturns,
    supplements,
    sectionLoading,
    sectionError,
    hasMoreSupplements,
    supplementsLoadingMore,
    supplementsMoreError,
    selectedSegment,
    segmentRefunds,
    segmentLoaded,
    segmentLoading,
    segmentError,
    message: scope.message,
    failed: scope.failed,
    reload: scope.reload,
    selectTab,
    retrySection,
    loadMoreSupplements,
    selectSegment,
    retrySegmentRefunds,
  }
}
