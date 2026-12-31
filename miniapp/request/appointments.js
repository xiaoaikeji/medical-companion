import { nonEmptyText, nonNegativeInt, parseTimestamp, positiveInt, readAccountItem, readAccountPage } from './account-page.js'

const NUMBER_PATTERN = /^\d{12}$/
const STATES = new Set([
  'coordinating', 'pending_payment', 'pending_settlement', 'pending_confirmation',
  'scheduled', 'in_service', 'pending_completion', 'completed', 'cancelled',
])
const PAYMENT_STATUSES = new Set(['unpaid', 'paying', 'paid', 'covered', 'closed', 'settling', 'review'])
const REFUND_STATUSES = new Set(['none', 'processing', 'partial', 'full'])

function optionalTime(value) {
  return value === null || parseTimestamp(value) !== null
}

function projectSummary(row) {
  if (!positiveInt(row.id) ||
      typeof row.number !== 'string' || !NUMBER_PATTERN.test(row.number) ||
      !nonEmptyText(row.service_name) || !STATES.has(row.status) ||
      !PAYMENT_STATUSES.has(row.payment_status) || !REFUND_STATUSES.has(row.refund_status) ||
      (row.amount_due !== null && !nonNegativeInt(row.amount_due)) ||
      !optionalTime(row.scheduled_at) || parseTimestamp(row.created_at) === null) return null

  return {
    id: row.id,
    number: row.number,
    service_name: row.service_name,
    status: row.status,
    payment_status: row.payment_status,
    refund_status: row.refund_status,
    amount_due: row.amount_due,
    scheduled_at: row.scheduled_at,
    created_at: row.created_at,
  }
}

function projectDetail(row, expectedNumber) {
  const summary = projectSummary(row)
  if (!summary || summary.number !== expectedNumber ||
      !nonNegativeInt(row.version) ||
      (row.paid !== null && !nonNegativeInt(row.paid)) ||
      !nonNegativeInt(row.refunded) || (row.paid !== null && row.refunded > row.paid) ||
      (row.payment_started !== undefined && typeof row.payment_started !== 'boolean') ||
      !optionalTime(row.completed_at) ||
      (row.payment_expires_at !== undefined && !optionalTime(row.payment_expires_at)) ||
      (row.server_time !== undefined && parseTimestamp(row.server_time) === null)) return null

  return {
    ...summary,
    version: row.version,
    paid: row.paid,
    refunded: row.refunded,
    completed_at: row.completed_at,
    ...(row.payment_started !== undefined && { payment_started: row.payment_started }),
    ...(row.payment_expires_at !== undefined && { payment_expires_at: row.payment_expires_at }),
    ...(row.server_time !== undefined && { server_time: row.server_time }),
  }
}

export async function readAppointments(beforeId = null, status = '') {
  if (!status) return readAccountPage('appointments', '预约订单', beforeId, projectSummary)
  if (!['pending_payment', 'scheduled', 'in_service', 'completed'].includes(status)) throw new Error('订单状态无效')
  return readAccountPage('appointments/status/' + status, '预约订单', beforeId, row =>
    row.status === status ? projectSummary(row) : null)
}

export async function readAppointment(number) {
  if (typeof number !== 'string' || !NUMBER_PATTERN.test(number)) {
    throw new Error('请选择有效的预约订单号')
  }
  return readAccountItem('appointments/' + number, '预约订单', row => projectDetail(row, number))
}
