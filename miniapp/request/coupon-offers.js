import { nonEmptyText, nonNegativeInt, parseTimestamp, positiveInt, readAccountPage } from './account-page.js'

const SCOPES = new Set(['all', 'items', 'category', 'plans'])
const REQUIRED_KEYS = [
  'id', 'version', 'name', 'minimum', 'discount',
  'scope', 'scope_names', 'points',
  'claim_from', 'claim_until', 'starts_at', 'expires_at', 'days',
]

const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function projectScopeNames(scope, raw) {
  if (!Array.isArray(raw)) return null
  if (scope === 'all') return raw.length === 0 ? [] : null
  if (raw.length === 0) return null
  const names = []
  for (let i = 0; i < raw.length; i += 1) {
    if (!(i in raw) || !nonEmptyText(raw[i])) return null
    names.push(raw[i])
  }
  return names
}

function projectOffer(row) {
  for (let i = 0; i < REQUIRED_KEYS.length; i += 1) {
    if (!hasOwn(row, REQUIRED_KEYS[i])) return null
  }
  if (!positiveInt(row.id) || !nonNegativeInt(row.version) || !nonEmptyText(row.name)) return null
  if (!nonNegativeInt(row.minimum) || !positiveInt(row.discount) || typeof row.points !== 'boolean') return null
  if (typeof row.scope !== 'string' || !SCOPES.has(row.scope)) return null
  const scopeNames = projectScopeNames(row.scope, row.scope_names)
  if (!scopeNames) return null

  const claimFromMs = row.claim_from === null ? null : parseTimestamp(row.claim_from)
  const claimUntilMs = row.claim_until === null ? null : parseTimestamp(row.claim_until)
  if ((row.claim_from !== null && claimFromMs === null) || (row.claim_until !== null && claimUntilMs === null)) {
    return null
  }
  if (claimFromMs !== null && claimUntilMs !== null && claimFromMs >= claimUntilMs) return null

  const startsMs = parseTimestamp(row.starts_at)
  const expiresMs = parseTimestamp(row.expires_at)
  if (startsMs === null || expiresMs === null || startsMs >= expiresMs) return null
  if (row.days !== null && !positiveInt(row.days)) return null

  return {
    id: row.id,
    version: row.version,
    name: row.name,
    minimum: row.minimum,
    discount: row.discount,
    scope: row.scope,
    scope_names: scopeNames,
    points: row.points,
    claim_from: row.claim_from,
    claim_until: row.claim_until,
    starts_at: row.starts_at,
    expires_at: row.expires_at,
    days: row.days,
  }
}

export async function readCouponOffers(beforeId = null) {
  if (arguments.length > 1) throw new Error('不接受额外参数')
  return readAccountPage('coupon_offers', '可领优惠券', beforeId, projectOffer)
}
