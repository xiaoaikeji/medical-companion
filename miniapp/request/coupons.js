import { readAccountPage, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp } from './account-page.js'
import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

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

const claiming = new Set()

function verifyBuyer(owner, renewal) {
  if (demoMode || !isSessionAppCurrent() || configurationStatus.value !== 'ready' ||
      !signedIn.value || !nonEmptyText(owner) || owner !== profile.value?.user_no || unverifiedRenewals.value !== renewal) {
    throw new Error('请重新核对账号和领券活动')
  }
}

// Keep the same key for the same intent. An ambiguous response is checked in
// the buyer's coupons, never retried with a new key by the request layer.
export async function claimCoupon(target, key) {
  const renewal = unverifiedRenewals.value
  const { owner, id, version, name, minimum, discount, points, scope, starts_at, expires_at, days } = target ?? {}
  verifyBuyer(owner, renewal)
  const start = parseTimestamp(starts_at), end = parseTimestamp(expires_at)
  if (arguments.length !== 2 || !positiveInt(id) || !nonNegativeInt(version) ||
      typeof key !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(key) ||
      !nonEmptyText(name) || !nonNegativeInt(minimum) || !positiveInt(discount) ||
      !SCOPES.has(scope) || typeof points !== 'boolean' || start === null || end === null || start >= end ||
      (days !== null && !positiveInt(days))) throw new Error('请重新选择可领优惠券')
  if (claiming.has(id)) throw new Error('正在领取，请稍候')
  claiming.add(id)
  try {
    const row = await requestForUser('coupon_offers/' + id + '/claim', {
      method: 'POST', data: { version, key }, expectedStatus: 200,
    }, owner)
    verifyBuyer(owner, renewal)
    const result = row && !Array.isArray(row) && positiveInt(row.id) && coupon(row)
    // Activity IDs and owned coupon IDs belong to different tables. Relative
    // validity starts at issuance, so it need not match the list's estimate.
    if (!result || result.name !== name || result.minimum !== minimum || result.discount !== discount ||
        result.points !== points || result.scope !== scope ||
        (days === null && (result.starts_at !== starts_at || result.expires_at !== expires_at))) {
      throw new Error('领取回执与活动不符')
    }
    return result
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('领取结果未确认，请先查看我的优惠券')
  } finally {
    claiming.delete(id)
  }
}
