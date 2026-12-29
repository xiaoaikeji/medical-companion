import { readAccountItem, positiveInt, nonNegativeInt, nonEmptyText, parseTimestamp } from './account-page.js'

const PAGE_SIZE = 20
const COUPON_SCOPES = new Set(['all', 'category', 'items', 'plans'])
const COUPON_STATUSES = new Set(['available', 'future', 'expired', 'held', 'used', 'replaced'])
const PASS_STATUSES = new Set(['active', 'inactive', 'expired', 'gifting', 'held', 'exhausted', 'refunded'])
const PASS_ACTIVATIONS = new Set(['purchase', 'first'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const isNullableTime = value => value === null || parseTimestamp(value) !== null

function hasKeys(record, keys) {
  if (!isRecord(record)) return false
  for (let i = 0; i < keys.length; i += 1) {
    if (!hasOwn(record, keys[i])) return false
  }
  return true
}

function projectNonEmptyStrings(raw) {
  if (!Array.isArray(raw) || raw.length === 0) return null
  const out = []
  for (let i = 0; i < raw.length; i += 1) {
    if (!(i in raw) || !nonEmptyText(raw[i])) return null
    out.push(raw[i])
  }
  return out
}

function projectUniquePositiveInts(raw) {
  if (!Array.isArray(raw) || raw.length === 0) return null
  const seen = new Set()
  const out = []
  for (let i = 0; i < raw.length; i += 1) {
    if (!(i in raw)) return null
    const id = raw[i]
    if (!positiveInt(id) || seen.has(id)) return null
    seen.add(id)
    out.push(id)
  }
  return out
}

function projectMembershipBenefits(row, expectedAreaId, beforeId) {
  if (!hasKeys(row, ['area_id', 'level', 'items', 'next_before_id'])) return null
  if (row.area_id !== expectedAreaId || !hasKeys(row.level, ['name', 'minimum', 'discount'])) return null
  if (!nonEmptyText(row.level.name)) return null

  const { minimum, discount } = row.level
  const noDefault = minimum === null && discount === null
  if (!noDefault && (!positiveInt(minimum) || !positiveInt(discount) || discount > minimum)) return null

  if (!Array.isArray(row.items) || row.items.length > PAGE_SIZE) return null
  let previous = beforeId
  const items = []
  for (let i = 0; i < row.items.length; i += 1) {
    if (!(i in row.items)) return null
    const entry = row.items[i]
    if (!hasKeys(entry, ['id', 'name', 'minimum', 'discount'])) return null
    if (!positiveInt(entry.id) || (previous !== null && entry.id >= previous)) return null
    if (!nonEmptyText(entry.name) || !positiveInt(entry.minimum) || !positiveInt(entry.discount)) return null
    if (entry.discount > entry.minimum) return null
    previous = entry.id
    items.push({ id: entry.id, name: entry.name, minimum: entry.minimum, discount: entry.discount })
  }

  if (row.next_before_id !== null && (items.length !== PAGE_SIZE || row.next_before_id !== previous)) return null
  return {
    area_id: row.area_id,
    level: { name: row.level.name, minimum, discount },
    items,
    next_before_id: row.next_before_id,
  }
}

function projectCouponScope(row, expectedId) {
  if (!hasKeys(row, ['id', 'name', 'minimum', 'discount', 'scope', 'points', 'status', 'starts_at', 'expires_at', 'scope_names', 'plan_ids'])) {
    return null
  }
  if (row.id !== expectedId || !nonEmptyText(row.name)) return null
  if (!nonNegativeInt(row.minimum) || !positiveInt(row.discount) || typeof row.points !== 'boolean') return null
  if (typeof row.scope !== 'string' || !COUPON_SCOPES.has(row.scope)) return null
  if (typeof row.status !== 'string' || !COUPON_STATUSES.has(row.status)) return null

  const startsMs = parseTimestamp(row.starts_at)
  const expiresMs = parseTimestamp(row.expires_at)
  if (startsMs === null || expiresMs === null || startsMs >= expiresMs) return null

  let scopeNames
  let planIds
  if (row.scope === 'plans') {
    if (!Array.isArray(row.scope_names) || row.scope_names.length !== 0) return null
    planIds = projectUniquePositiveInts(row.plan_ids)
    if (!planIds) return null
    scopeNames = []
  } else {
    if (!Array.isArray(row.plan_ids) || row.plan_ids.length !== 0) return null
    scopeNames = projectNonEmptyStrings(row.scope_names)
    if (!scopeNames) return null
    planIds = []
  }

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
    scope_names: scopeNames,
    plan_ids: planIds,
  }
}

function projectPassCardScope(row, expectedId) {
  if (!hasKeys(row, ['id', 'name', 'status', 'activation', 'days', 'activate_by', 'activated_at', 'expires_at', 'groups'])) {
    return null
  }
  if (row.id !== expectedId || !nonEmptyText(row.name)) return null
  if (typeof row.status !== 'string' || !PASS_STATUSES.has(row.status)) return null
  if (typeof row.activation !== 'string' || !PASS_ACTIVATIONS.has(row.activation)) return null
  if (!positiveInt(row.days)) return null
  if (!isNullableTime(row.activate_by) || !isNullableTime(row.activated_at) || !isNullableTime(row.expires_at)) return null
  if (!Array.isArray(row.groups) || row.groups.length === 0) return null

  const seenTitles = new Set()
  const groups = []
  for (let i = 0; i < row.groups.length; i += 1) {
    if (!(i in row.groups)) return null
    const group = row.groups[i]
    if (!hasKeys(group, ['title', 'units', 'remaining', 'held', 'used', 'refunded', 'duration_minutes', 'services'])) {
      return null
    }
    if (!nonEmptyText(group.title) || seenTitles.has(group.title)) return null
    if (!positiveInt(group.units) || !nonNegativeInt(group.remaining) || !nonNegativeInt(group.held)) return null
    if (!nonNegativeInt(group.used) || !nonNegativeInt(group.refunded)) return null

    let left = group.units
    if (group.remaining > left) return null
    left -= group.remaining
    if (group.held > left) return null
    left -= group.held
    if (group.used > left) return null
    left -= group.used
    if (group.refunded !== left) return null

    if (group.duration_minutes !== null && !positiveInt(group.duration_minutes)) return null
    if (!Array.isArray(group.services) || group.services.length === 0) return null
    const services = []
    for (let j = 0; j < group.services.length; j += 1) {
      if (!(j in group.services)) return null
      const svc = group.services[j]
      if (!hasKeys(svc, ['name', 'duration_minutes'])) return null
      if (!nonEmptyText(svc.name) || !positiveInt(svc.duration_minutes)) return null
      if (group.duration_minutes !== null && svc.duration_minutes !== group.duration_minutes) return null
      services.push({ name: svc.name, duration_minutes: svc.duration_minutes })
    }

    seenTitles.add(group.title)
    groups.push({
      title: group.title,
      units: group.units,
      remaining: group.remaining,
      held: group.held,
      used: group.used,
      refunded: group.refunded,
      duration_minutes: group.duration_minutes,
      services,
    })
  }

  return {
    id: row.id,
    name: row.name,
    status: row.status,
    activation: row.activation,
    days: row.days,
    activate_by: row.activate_by,
    activated_at: row.activated_at,
    expires_at: row.expires_at,
    groups,
  }
}

export async function readMembershipBenefits(areaId, beforeId = null) {
  if (arguments.length < 1 || arguments.length > 2 || !positiveInt(areaId) || (beforeId !== null && !positiveInt(beforeId))) {
    throw new Error('会员权益参数无效')
  }
  const path = 'membership/benefits?area_id=' + areaId + (beforeId === null ? '' : '&before_id=' + beforeId)
  return readAccountItem(path, '会员权益', row => projectMembershipBenefits(row, areaId, beforeId))
}

export async function readCouponScope(id) {
  if (arguments.length !== 1 || !positiveInt(id)) throw new Error('优惠券编号无效')
  return readAccountItem('coupons/' + id, '优惠券范围', row => projectCouponScope(row, id))
}

export async function readPassCardScope(id) {
  if (arguments.length !== 1 || !positiveInt(id)) throw new Error('次卡编号无效')
  return readAccountItem('pass_cards/' + id, '次卡适用范围', row => projectPassCardScope(row, id))
}
