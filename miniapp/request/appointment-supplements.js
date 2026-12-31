import { nonNegativeInt, parseTimestamp, positiveInt, readAccountItem, readAccountPage } from './account-page.js'

const NUMBER_PATTERN = /^\d{12}$/
const STATES = new Set([
  'coordinating', 'pending_payment', 'pending_settlement', 'pending_confirmation',
  'scheduled', 'in_service', 'pending_completion', 'completed', 'cancelled',
])
const COUNTABLE_STATES = new Set(['scheduled', 'in_service', 'pending_completion', 'completed'])
const PAYMENT_STATUSES = new Set(['unpaid', 'paying', 'paid', 'covered', 'closed', 'settling', 'review'])
const REFUND_STATUSES = new Set(['none', 'processing', 'partial', 'full'])

function optionalTime(value) {
  return value === null || parseTimestamp(value) !== null
}

function projectSummary(row, parentNumber) {
  if (!positiveInt(row.id) ||
      row.parent_number !== parentNumber ||
      typeof row.number !== 'string' || !NUMBER_PATTERN.test(row.number) || row.number === parentNumber ||
      !positiveInt(row.minutes) || !STATES.has(row.status) ||
      !PAYMENT_STATUSES.has(row.payment_status) || !REFUND_STATUSES.has(row.refund_status) ||
      (row.amount_due !== null && !nonNegativeInt(row.amount_due)) ||
      typeof row.counted !== 'boolean' || typeof row.extension_review !== 'boolean' ||
      (row.counted && (row.extension_review || !COUNTABLE_STATES.has(row.status) ||
        (row.payment_status !== 'paid' && row.payment_status !== 'review'))) ||
      !optionalTime(row.scheduled_at) || parseTimestamp(row.created_at) === null) return null

  return {
    id: row.id,
    parent_number: row.parent_number,
    number: row.number,
    minutes: row.minutes,
    status: row.status,
    payment_status: row.payment_status,
    refund_status: row.refund_status,
    amount_due: row.amount_due,
    counted: row.counted,
    extension_review: row.extension_review,
    scheduled_at: row.scheduled_at,
    created_at: row.created_at,
  }
}

function projectDetail(row, parentNumber, segmentNumber) {
  const summary = projectSummary(row, parentNumber)
  if (!summary || summary.number !== segmentNumber ||
      !nonNegativeInt(row.version) ||
      (row.paid !== null && !nonNegativeInt(row.paid)) ||
      !nonNegativeInt(row.refunded) || (row.paid !== null && row.refunded > row.paid) ||
      !optionalTime(row.completed_at) ||
      (row.payment_started !== undefined && typeof row.payment_started !== 'boolean')) return null

  return {
    ...summary,
    version: row.version,
    paid: row.paid,
    refunded: row.refunded,
    completed_at: row.completed_at,
    ...(row.payment_started !== undefined && { payment_started: row.payment_started }),
  }
}

// 仅以当前登录会话只读本人原预约下的加时补款分页，不缓存也不修改订单状态。
export async function readAppointmentSupplements(number, beforeId = null) {
  if (typeof number !== 'string' || !NUMBER_PATTERN.test(number)) {
    throw new Error('请选择有效的预约订单号')
  }
  return readAccountPage('appointments/' + number + '/supplements', '加时补款', beforeId,
    row => projectSummary(row, number))
}

// 仅以当前登录会话只读本人原预约下的单段加时补款详情，严格核对父号与段号一致。
export async function readAppointmentSupplement(number, segmentNumber) {
  if (typeof number !== 'string' || !NUMBER_PATTERN.test(number) ||
      typeof segmentNumber !== 'string' || !NUMBER_PATTERN.test(segmentNumber) || segmentNumber === number) {
    throw new Error('请选择有效的加时补款单号')
  }
  return readAccountItem('appointments/' + number + '/supplements/' + segmentNumber, '加时补款',
    row => projectDetail(row, number, segmentNumber))
}
