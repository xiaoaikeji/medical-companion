import { quantity, validTime } from '@/request/overtime-plan.js'
import { localTime } from '@/utils/format.js'
import { states, payments, refunds, amount } from './display.js'

const ORDER_NUMBER = /^[0-9]{12}$/
const COUNTABLE_STATES = new Set(['scheduled', 'in_service', 'pending_completion', 'completed'])
const RECEIPT_PAYMENT_STATUSES = new Set(['unpaid', 'paying', 'paid', 'closed', 'review'])
const CASHIER_OUTCOMES = new Set(['returned', 'cancelled', 'failed'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positiveInt = value => Number.isSafeInteger(value) && value > 0

function formatTime(iso) {
  if (!validTime(iso)) return ''
  const ms = Date.parse(iso)
  if (!Number.isFinite(ms) || ms <= 0) return ''
  return localTime(ms)
}

export function isExtendedSupplement(row) {
  return !!row &&
    row.counted === true &&
    row.extension_review === false &&
    COUNTABLE_STATES.has(row.status) &&
    (row.payment_status === 'paid' || row.payment_status === 'covered') &&
    row.refund_status === 'none'
}

export function isClosedSupplement(row) {
  return !!row &&
    row.status === 'cancelled' &&
    row.counted === false &&
    row.extension_review === false &&
    row.payment_status === 'closed' &&
    row.refund_status === 'none'
}

export function isFullRefundedSupplement(row) {
  return !!row &&
    row.status === 'cancelled' &&
    row.counted === false &&
    row.extension_review === false &&
    row.payment_status === 'paid' &&
    row.refund_status === 'full'
}

export function isResolvedSupplement(row) {
  if (!row || row.extension_review === true) return false
  return isExtendedSupplement(row) || isClosedSupplement(row) || isFullRefundedSupplement(row)
}

export function supplementEffectText(row) {
  if (row.extension_review) {
    return row.payment_status === 'paid' ? '已支付，暂未延长，待客服核实' : '暂未延长，待客服核实'
  }
  if (isExtendedSupplement(row)) return '已计入预计结束时间'
  if (isClosedSupplement(row)) return '未付关闭，未延长'
  if (isFullRefundedSupplement(row)) return '已取消并全额退款，未延长'
  if (row.payment_status === 'unpaid') return '尚未延长'
  if (row.payment_status === 'paying') return '款项核实中，尚未延长，请勿重复支付'
  if (row.payment_status === 'review') return '待核账，尚未延长，请勿重复支付'
  if (row.payment_status === 'settling') return '款项核实中，尚未延长'
  if (row.refund_status === 'processing') return '退款处理中，请以原订单核实为准'
  return '尚未计入加时，请以原订单核实为准'
}

export function supplementBadge(row) {
  if (isExtendedSupplement(row)) {
    return { badgeText: payments[row.payment_status], badgeTone: 'extended' }
  }
  if (isClosedSupplement(row)) {
    return { badgeText: '未付关闭', badgeTone: 'closed' }
  }
  if (isFullRefundedSupplement(row)) {
    return { badgeText: '已取消并退款', badgeTone: 'closed' }
  }
  if (row.extension_review) {
    return { badgeText: row.payment_status === 'paid' ? '已付待核实' : '待客服核实', badgeTone: 'warning' }
  }
  if (row.refund_status !== 'none') {
    return { badgeText: refunds[row.refund_status], badgeTone: 'warning' }
  }
  if (row.payment_status === 'unpaid') return { badgeText: '未支付', badgeTone: 'warning' }
  if (row.payment_status === 'paying') return { badgeText: '支付核实中', badgeTone: 'warning' }
  if (row.payment_status === 'review') return { badgeText: '待核账', badgeTone: 'warning' }
  if (row.payment_status === 'paid') return { badgeText: '已付未计入', badgeTone: 'warning' }
  return { badgeText: payments[row.payment_status], badgeTone: 'warning' }
}

export function projectSupplementItem(raw, parentNumber) {
  if (!isRecord(raw) || !positiveInt(raw.id) || raw.parent_number !== parentNumber) return null
  if (typeof raw.number !== 'string' || !ORDER_NUMBER.test(raw.number) || raw.number === parentNumber) return null
  if (!quantity(raw.minutes)) return null
  if (!hasOwn(states, raw.status) || !hasOwn(payments, raw.payment_status) || !hasOwn(refunds, raw.refund_status)) {
    return null
  }
  if (raw.amount_due !== null && !nonNegativeInt(raw.amount_due)) return null
  if (typeof raw.counted !== 'boolean' || typeof raw.extension_review !== 'boolean') return null
  if (raw.counted && raw.extension_review) return null
  if (raw.counted && (!COUNTABLE_STATES.has(raw.status) ||
      (raw.payment_status !== 'paid' && raw.payment_status !== 'review'))) return null
  if (raw.scheduled_at !== null && !validTime(raw.scheduled_at)) return null
  const createdAtText = formatTime(raw.created_at)
  if (!createdAtText) return null
  const extended = isExtendedSupplement(raw)
  const closed = isClosedSupplement(raw)
  const refundedFull = isFullRefundedSupplement(raw)
  const { badgeText, badgeTone } = supplementBadge(raw)
  return Object.freeze({
    id: raw.id,
    parentNumber: raw.parent_number,
    number: raw.number,
    minutes: raw.minutes,
    status: raw.status,
    statusText: states[raw.status],
    paymentStatus: raw.payment_status,
    paymentText: payments[raw.payment_status],
    refundStatus: raw.refund_status,
    refundText: raw.refund_status === 'none' ? '' : refunds[raw.refund_status],
    amountDue: raw.amount_due,
    amountText: raw.amount_due === null ? '金额待核实' : '¥' + amount(raw.amount_due),
    counted: raw.counted,
    extensionReview: raw.extension_review,
    scheduledAt: raw.scheduled_at,
    createdAt: raw.created_at,
    createdAtText,
    extended,
    closed,
    refundedFull,
    resolved: isResolvedSupplement(raw),
    badgeText,
    badgeTone,
    effectText: supplementEffectText(raw),
  })
}

function isCommonActionableSupplement(item, parentNumber) {
  return !!item &&
    typeof parentNumber === 'string' && ORDER_NUMBER.test(parentNumber) &&
    item.parentNumber === parentNumber &&
    typeof item.number === 'string' && ORDER_NUMBER.test(item.number) && item.number !== parentNumber &&
    positiveInt(item.id) &&
    quantity(item.minutes) &&
    positiveInt(item.amountDue) &&
    item.counted === false &&
    item.extensionReview === false &&
    item.refundStatus === 'none' &&
    item.resolved === false
}

export function selectPayableSupplement({
  canView,
  supplementsVerified,
  unresolvedSupplements,
  phase,
  needsVerification,
  parentNumber,
  uncertainPaymentSegment,
} = {}) {
  if (!canView || !supplementsVerified || phase !== 'idle' || needsVerification) return null
  if (!Array.isArray(unresolvedSupplements) || unresolvedSupplements.length !== 1) return null
  const item = unresolvedSupplements[0]
  if (!isCommonActionableSupplement(item, parentNumber)) return null
  if (item.status !== 'pending_payment' || item.paymentStatus !== 'unpaid') return null
  if (uncertainPaymentSegment === item.number) return null
  return item
}

export function selectQueryableSupplement({
  canView,
  supplementsVerified,
  unresolvedSupplements,
  phase,
  needsVerification,
  parentNumber,
  uncertainPaymentSegment,
} = {}) {
  if (!canView || !supplementsVerified || phase !== 'idle' || needsVerification) return null
  if (!Array.isArray(unresolvedSupplements) || unresolvedSupplements.length !== 1) return null
  const item = unresolvedSupplements[0]
  if (!isCommonActionableSupplement(item, parentNumber)) return null
  if (item.status === 'pending_payment' && item.paymentStatus === 'paying') return item
  if (item.status !== 'cancelled' && item.paymentStatus === 'review') return item
  if (item.status === 'pending_payment' && item.paymentStatus === 'unpaid' &&
      uncertainPaymentSegment === item.number) return item
  return null
}

export function projectVerifiedSupplementDetail(raw, listItem, parentNumber, mode) {
  if (mode !== 'pay' && mode !== 'query') return null
  if (!isRecord(raw) || !isRecord(listItem)) return null
  if (typeof parentNumber !== 'string' || !ORDER_NUMBER.test(parentNumber)) return null
  if (!positiveInt(raw.id) || raw.id !== listItem.id) return null
  if (raw.parent_number !== parentNumber || listItem.parentNumber !== parentNumber) return null
  if (typeof raw.number !== 'string' || !ORDER_NUMBER.test(raw.number) ||
      raw.number !== listItem.number || raw.number === parentNumber) return null
  if (!quantity(raw.minutes) || raw.minutes !== listItem.minutes) return null
  if (!hasOwn(states, raw.status) || raw.status !== listItem.status) return null
  if (!hasOwn(payments, raw.payment_status) || raw.payment_status !== listItem.paymentStatus) return null
  if (raw.refund_status !== 'none' || raw.refund_status !== listItem.refundStatus) return null
  if (!positiveInt(raw.amount_due) || raw.amount_due !== listItem.amountDue) return null
  if (raw.counted !== false || raw.counted !== listItem.counted) return null
  if (raw.extension_review !== false || raw.extension_review !== listItem.extensionReview) return null
  if (raw.scheduled_at !== listItem.scheduledAt || (raw.scheduled_at !== null && !validTime(raw.scheduled_at))) {
    return null
  }
  if (raw.created_at !== listItem.createdAt || !validTime(raw.created_at)) return null
  if (!nonNegativeInt(raw.version)) return null
  if (!nonNegativeInt(raw.refunded) || raw.refunded !== 0) return null
  if (raw.completed_at !== null && !validTime(raw.completed_at)) return null

  if (mode === 'pay') {
    if (raw.status !== 'pending_payment' || raw.payment_status !== 'unpaid' ||
        !nonNegativeInt(raw.paid) || raw.paid !== 0 || raw.completed_at !== null) {
      return null
    }
  } else if (raw.payment_status === 'paying') {
    if (raw.status !== 'pending_payment' ||
        (raw.paid !== null && (!nonNegativeInt(raw.paid) || raw.paid !== 0)) ||
        raw.completed_at !== null) {
      return null
    }
  } else if (raw.payment_status === 'review') {
    if (raw.status === 'cancelled' ||
        (raw.paid !== null && (!nonNegativeInt(raw.paid) || (raw.paid !== 0 && raw.paid !== raw.amount_due)))) {
      return null
    }
  } else if (raw.payment_status === 'unpaid') {
    if (raw.status !== 'pending_payment' ||
        (raw.paid !== null && (!nonNegativeInt(raw.paid) || raw.paid !== 0)) ||
        raw.completed_at !== null) {
      return null
    }
  } else {
    return null
  }

  return Object.freeze({
    id: raw.id,
    parentNumber: raw.parent_number,
    number: raw.number,
    minutes: raw.minutes,
    status: raw.status,
    paymentStatus: raw.payment_status,
    refundStatus: raw.refund_status,
    amountDue: raw.amount_due,
    version: raw.version,
    paid: raw.paid,
    refunded: raw.refunded,
    counted: raw.counted,
    extensionReview: raw.extension_review,
    scheduledAt: raw.scheduled_at,
    createdAt: raw.created_at,
    completedAt: raw.completed_at,
    paymentStarted: raw.payment_started,
  })
}

export function buildSupplementPayConfirmation(parentNumber, detail) {
  return Object.freeze({
    kind: 'pay_supplement',
    title: '确认支付加时补款',
    confirmLabel: '确认支付',
    cancelLabel: '暂不支付',
    warning: '本次只支付加时费用。补款到账并计入订单后，服务时间才会延长。',
    danger: false,
    number: parentNumber,
    segmentNumber: detail.number,
    minutes: detail.minutes,
    amountDue: detail.amountDue,
    items: Object.freeze([
      Object.freeze({ label: '补款单号', value: detail.number }),
      Object.freeze({ label: '加时时长', value: detail.minutes + ' 分钟' }),
      Object.freeze({ label: '补款金额', value: '¥' + amount(detail.amountDue), highlight: true }),
    ]),
  })
}

export function projectSupplementPaymentReceipt(raw, expectedParent, expectedSegment, minSegmentVersion, expectedAmountDue) {
  if (!isRecord(raw)) return null
  if (raw.number !== expectedParent || raw.segment_number !== expectedSegment) return null
  if (!nonNegativeInt(raw.version) || !nonNegativeInt(minSegmentVersion) || raw.version < minSegmentVersion) return null
  if (!hasOwn(states, raw.status) || !RECEIPT_PAYMENT_STATUSES.has(raw.payment_status)) return null
  if (!positiveInt(expectedAmountDue) || raw.amount_due !== expectedAmountDue) return null
  if (raw.review !== (raw.payment_status === 'review') || typeof raw.extension_review !== 'boolean') return null
  if (raw.paid_at !== null && !validTime(raw.paid_at)) return null
  if (!validTime(raw.expires_at)) return null

  if (raw.payment_status === 'review') {
    if (raw.paid_at === null ? raw.paid !== null : raw.paid !== raw.amount_due) return null
  } else if (raw.payment_status === 'paid') {
    if (raw.paid !== raw.amount_due || raw.paid_at === null) return null
  } else if (raw.payment_status === 'paying') {
    if (raw.paid_at !== null || raw.paid !== null) return null
  } else if (raw.paid_at !== null || raw.paid !== 0) {
    return null
  }

  return Object.freeze({
    number: raw.number,
    segmentNumber: raw.segment_number,
    version: raw.version,
    status: raw.status,
    paymentStatus: raw.payment_status,
    amountDue: raw.amount_due,
    paid: raw.paid,
    paidAt: raw.paid_at,
    expiresAt: raw.expires_at,
    review: raw.review,
    extensionReview: raw.extension_review,
    retryEligible: raw.retry_eligible === true && raw.status === 'pending_payment' && raw.payment_status === 'unpaid',
  })
}

export function projectCashierPaymentResult(raw, expectedParent, expectedSegment, minSegmentVersion, expectedAmountDue) {
  if (!isRecord(raw) || !CASHIER_OUTCOMES.has(raw.cashier)) return null
  const receipt = projectSupplementPaymentReceipt(
    raw.payment,
    expectedParent,
    expectedSegment,
    minSegmentVersion,
    expectedAmountDue
  )
  if (!receipt) return null
  return Object.freeze({ cashier: raw.cashier, receipt })
}

export function evaluateSupplementPostReload(outcome, matched, { overtime, supplementsVerified } = {}) {
  if (!supplementsVerified || !matched) {
    return {
      needsVerification: true,
      uncertainSegment: '',
      highlightSegment: '',
      noticeTone: 'warning',
      notice: '已重新读取最新状态，但暂时无法核对对应补款记录，请返回原订单确认。',
    }
  }

  if (matched.extended === true) {
    const endText = overtime?.expectedEndText ? '，最新预计结束 ' + overtime.expectedEndText : ''
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'success',
      notice: '补款已到账，已计入加时' + endText + '。',
    }
  }

  if (matched.extensionReview === true) {
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'warning',
      notice: matched.paymentStatus === 'paid'
        ? '已核对补款已支付，但本次加时暂未延长，待客服核实。'
        : '本次补款暂未延长服务，待客服核实。',
    }
  }

  if (matched.closed === true) {
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'info',
      notice: '补款单未支付，已关闭。服务时间未延长。',
    }
  }

  if (matched.refundedFull === true) {
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'info',
      notice: '补款已全额退回，服务时间未延长。',
    }
  }

  if (matched.paymentStatus === 'paying') {
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'warning',
      notice: '补款正在核实中，渠道可能已扣款，暂未延长服务。请勿重复支付，可点击查询支付结果。',
    }
  }

  if (matched.paymentStatus === 'review') {
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'warning',
      notice: '补款待核账，暂未延长服务。请勿重复支付，可点击查询支付结果或联系客服。',
    }
  }

  if (matched.paymentStatus === 'paid') {
    return {
      needsVerification: false,
      uncertainSegment: '',
      highlightSegment: matched.number,
      noticeTone: 'warning',
      notice: matched.refundStatus !== 'none'
        ? '补款存在退款处理，暂未延长服务，请返回原订单核实。'
        : '已核对补款已支付，但尚未计入预计结束时间，请稍后刷新或返回原订单核实。',
    }
  }

  if (matched.status === 'pending_payment' && matched.paymentStatus === 'unpaid' &&
      !matched.counted && !matched.extensionReview && matched.refundStatus === 'none') {
    if (outcome.action === 'supplement_prepare') {
      return {
        needsVerification: false,
        uncertainSegment: '',
        highlightSegment: matched.number,
        noticeTone: 'warning',
        notice: outcome.kind === 'session_refreshed'
          ? '登录状态已刷新，未发起支付。请核对补款状态后再试。'
          : '补款单状态或详情已变化，未发起支付，请核对最新记录。',
      }
    }
    if (outcome.action === 'pay_supplement') {
      let notice = '支付结果待确认，未自动重试。渠道可能已扣款，请勿重复支付，先查询支付结果。'
      if (outcome.kind === 'session_refreshed') {
        notice = '登录状态已刷新，未自动重试。如已发起支付请先查询支付结果，勿重复支付。'
      } else if (outcome.cashier === 'cancelled') {
        notice = '已取消本次支付窗口，但渠道可能已扣款。暂未延长服务，请勿重复支付，先查询支付结果。'
      } else if (outcome.cashier === 'failed') {
        notice = '微信支付未返回成功，但渠道可能已扣款。暂未延长服务，请勿重复支付，先查询支付结果。'
      } else if (outcome.cashier === 'returned') {
        notice = '支付结果尚未确认，暂未延长服务。请勿重复支付，请先查询支付结果。'
      }
      return {
        needsVerification: false,
        uncertainSegment: matched.number,
        highlightSegment: matched.number,
        noticeTone: 'warning',
        notice,
      }
    }
    if (outcome.action === 'query_supplement') {
      // 仅“当前未支付”不够：须服务端明确可重新支付，或确认本单从未发起过支付。
      const confirmedUnpaid = outcome.kind === 'not_started' || (outcome.kind === 'queried' && outcome.receipt &&
        outcome.receipt.retryEligible === true &&
        outcome.receipt.status === 'pending_payment' &&
        outcome.receipt.paymentStatus === 'unpaid' &&
        outcome.receipt.paid === 0 &&
        outcome.receipt.paidAt === null &&
        outcome.receipt.review === false &&
        outcome.receipt.extensionReview === false)
      if (confirmedUnpaid) {
        return {
          needsVerification: false,
          retryConfirmed: true,
          uncertainSegment: '',
          highlightSegment: matched.number,
          noticeTone: 'info',
          notice: '已核对当前仍为未支付，服务时间未延长。如需继续可手动发起支付。',
        }
      }
      let notice = '查询结果暂未确认，未自动重试。请勿重复支付，稍后再查询或返回原订单核实。'
      if (outcome.kind === 'session_refreshed') {
        notice = '登录状态已刷新，查询未自动重发。请勿重复支付，请重新查询支付结果。'
      } else if (outcome.kind === 'conflict' || outcome.kind === 'detail_mismatch') {
        notice = '补款单状态或详情已变化，暂未确认是否已扣款。请勿重复支付，请重新查询支付结果。'
      } else if (outcome.kind === 'queried' && outcome.receipt?.paymentStatus === 'unpaid') {
        notice = '暂未确认可以重新支付，请勿重复支付，稍后再查询。'
      } else if (outcome.kind === 'queried') {
        notice = '查询回执与最新补款列表不一致，请勿重复支付，请重新查询或返回原订单核实。'
      }
      return {
        needsVerification: false,
        uncertainSegment: matched.number,
        highlightSegment: matched.number,
        noticeTone: 'warning',
        notice,
      }
    }
  }

  return {
    needsVerification: false,
    uncertainSegment: '',
    highlightSegment: matched.number,
    noticeTone: 'warning',
    notice: '已刷新补款状态（' + matched.effectText + '），请返回原订单核对。',
  }
}
