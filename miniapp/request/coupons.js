import { readAccountPage, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp } from './account-page.js'

const SCOPES = new Set(['all', 'items', 'category', 'plans'])
const STATUSES = new Set(['available', 'future', 'expired', 'held', 'used', 'replaced'])

function coupon(row) {
  if (!nonEmptyText(row.name) || !nonNegativeInt(row.minimum) || !positiveInt(row.discount) ||
      !SCOPES.has(row.scope) || typeof row.points !== 'boolean' || !STATUSES.has(row.status)) return null
  const startMs = parseTimestamp(row.starts_at)
  const endMs = parseTimestamp(row.expires_at)
  if (startMs === null || endMs === null || startMs >= endMs) return null
  return {
    id: row.id,
    name: row.name,
    minimum: row.minimum,
    discount: row.discount,
    scope: row.scope,
    points: row.points,
    status: row.status,
    starts_at: row.starts_at,
    expires_at: row.expires_at,
  }
}

export function readCoupons(beforeId = null) {
  return readAccountPage('coupons', '优惠券信息', beforeId, coupon)
}
