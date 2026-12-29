import { readAccountPage, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp } from './account-page.js'

const STATES = new Set(['created', 'paying', 'active', 'closed', 'ended', 'reconcile'])
const NUMBER_PATTERN = /^\d{12}$/

function validRefund({ refund_status, paid, refunded }) {
  switch (refund_status) {
    case 'none': return refunded === 0
    case 'processing': return paid !== null && refunded < paid
    case 'partial': return refunded > 0 && refunded < paid
    case 'full': return refunded > 0 && refunded === paid
    default: return false
  }
}

function purchase(row) {
  if (typeof row.number !== 'string' || !NUMBER_PATTERN.test(row.number) ||
      !nonEmptyText(row.title) || !STATES.has(row.state) ||
      !positiveInt(row.price) || !nonNegativeInt(row.credit) || !nonNegativeInt(row.due) ||
      row.price - row.credit !== row.due ||
      (row.paid !== null && (!nonNegativeInt(row.paid) || row.paid !== row.due)) ||
      !nonNegativeInt(row.refunded) || !validRefund(row) || parseTimestamp(row.created_at) === null) return null
  return {
    id: row.id,
    number: row.number,
    title: row.title,
    state: row.state,
    price: row.price,
    credit: row.credit,
    due: row.due,
    paid: row.paid,
    refunded: row.refunded,
    refund_status: row.refund_status,
    created_at: row.created_at,
  }
}

export function readMembershipPurchases(beforeId = null) {
  return readAccountPage('membership_purchases', '会员购买记录', beforeId, purchase)
}
