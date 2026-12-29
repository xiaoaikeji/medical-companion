import { nonEmptyText, nonNegativeInt, parseTimestamp, positiveInt, postAppointmentAction } from './account-page.js'

const CONFIRMATION = /^[0-9a-f]{64}$/
const SENSITIVE_DIGITS = /\d(?:[\s-]*\d){6}/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function hasValidPreviewHead(row, originalVersion) {
  return row.version === originalVersion && hasOwn(row, 'confirmation') &&
    typeof row.confirmation === 'string' && CONFIRMATION.test(row.confirmation)
}

function projectCoupon(value) {
  if (value === null) return null
  if (!isRecord(value)) return undefined
  if (!hasOwn(value, 'name') || !hasOwn(value, 'expired') || !hasOwn(value, 'handled')) return undefined
  if (!nonEmptyText(value.name) || typeof value.expired !== 'boolean' || typeof value.handled !== 'boolean') {
    return undefined
  }
  return { name: value.name, expired: value.expired, handled: value.handled }
}

function validateRequestDetails(details) {
  if (!isRecord(details) || Object.keys(details).length !== 2) throw new Error('申请参数无效')
  if (!hasOwn(details, 'confirmation') || !hasOwn(details, 'reason')) throw new Error('申请参数无效')
  if (typeof details.confirmation !== 'string' || !CONFIRMATION.test(details.confirmation)) {
    throw new Error('确认凭据无效')
  }
  if (!nonEmptyText(details.reason)) throw new Error('申请理由无效')
  const reason = details.reason.trim()
  if (Array.from(reason).length > 300 || SENSITIVE_DIGITS.test(reason)) {
    throw new Error('申请理由不符合要求')
  }
  return { confirmation: details.confirmation, reason }
}

function projectRequest(row, originalVersion) {
  if (row.version <= originalVersion || !hasOwn(row, 'status') || !hasOwn(row, 'requested_at')) return null
  if (row.status !== 'requested' || parseTimestamp(row.requested_at) === null) return null
  return {
    number: row.number,
    version: row.version,
    status: 'requested',
    requested_at: row.requested_at,
  }
}

export async function previewAppointmentBenefits(target) {
  if (arguments.length > 1) throw new Error('不接受额外参数')
  return postAppointmentAction(target, 'benefit_requests/preview', {}, (row, originalVersion) => {
    if (!hasValidPreviewHead(row, originalVersion)) return null
    if (!hasOwn(row, 'points') || !hasOwn(row, 'coupon')) return null
    if (row.points !== null && !nonNegativeInt(row.points)) return null
    const coupon = projectCoupon(row.coupon)
    if (coupon === undefined || (!positiveInt(row.points) && coupon?.handled !== false)) return null
    return {
      number: row.number,
      version: row.version,
      confirmation: row.confirmation,
      points: row.points,
      coupon,
    }
  })
}

export async function previewAppointmentPassReturn(target) {
  if (arguments.length > 1) throw new Error('不接受额外参数')
  return postAppointmentAction(target, 'pass_returns/preview', {}, (row, originalVersion) => {
    if (!hasValidPreviewHead(row, originalVersion)) return null
    if (!hasOwn(row, 'name') || !hasOwn(row, 'group')) return null
    if (!hasOwn(row, 'remaining') || !hasOwn(row, 'units') || !hasOwn(row, 'expired')) return null
    if (!nonEmptyText(row.name) || !nonEmptyText(row.group)) return null
    if (!nonNegativeInt(row.remaining) || !positiveInt(row.units) || row.remaining >= row.units) return null
    if (typeof row.expired !== 'boolean') return null
    return {
      number: row.number,
      version: row.version,
      confirmation: row.confirmation,
      name: row.name,
      group: row.group,
      remaining: row.remaining,
      units: row.units,
      expired: row.expired,
    }
  })
}

export async function requestAppointmentBenefits(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  const data = validateRequestDetails(details)
  return postAppointmentAction(target, 'benefit_requests', data, projectRequest)
}

export async function requestAppointmentPassReturn(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  const data = validateRequestDetails(details)
  return postAppointmentAction(target, 'pass_returns', data, projectRequest)
}
