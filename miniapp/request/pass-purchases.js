import { nonEmptyText, nonNegativeInt, parseTimestamp, readAccountPage } from './account-page.js'

const NUMBER_PATTERN = /^[A-Za-z0-9._-]{1,96}$/

function validStateAmounts(state, due, paid, refundStatus) {
  if (state === 'reserved' || state === 'closed') return paid === null
  if (state === 'paid') return paid === due && refundStatus !== 'full'
  if (state === 'retired') return paid === due
  if (state === 'refunded') return paid === due && refundStatus === 'full'
  return state === 'reconcile' && (paid === null || paid === due)
}

function validRefund(status, paid, refunded) {
  if (status === 'none') return refunded === 0
  if (status === 'processing') return paid !== null && paid > 0 && refunded < paid
  if (status === 'partial') return paid !== null && refunded > 0 && refunded < paid
  if (status === 'full') return paid !== null && refunded > 0 && refunded === paid
  return false
}

function project(row) {
  if (typeof row.number !== 'string' || !NUMBER_PATTERN.test(row.number) ||
      !nonEmptyText(row.name) ||
      !nonNegativeInt(row.due) || (row.paid !== null && !nonNegativeInt(row.paid)) ||
      !nonNegativeInt(row.refunded) || row.refunded > (row.paid ?? 0) ||
      !validStateAmounts(row.state, row.due, row.paid, row.refund_status) ||
      !validRefund(row.refund_status, row.paid, row.refunded) ||
      parseTimestamp(row.created_at) === null) return null

  return {
    id: row.id,
    number: row.number,
    name: row.name,
    state: row.state,
    due: row.due,
    paid: row.paid,
    refunded: row.refunded,
    refund_status: row.refund_status,
    created_at: row.created_at,
  }
}

export function readPassPurchases(beforeId = null) {
  return readAccountPage('pass_purchases', '购卡记录', beforeId, project)
}
