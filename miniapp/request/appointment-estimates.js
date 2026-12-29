import { nonEmptyText, nonNegativeInt, parseTimestamp, positiveInt, postAppointmentAction, readAccountItem } from './account-page.js'

const LABEL = '退款试算'
const ORDER_NUMBER = /^\d{12}$/
const REQUIRED_KEYS = [
  'number', 'segment_number', 'version',
  'paid_cents', 'refunded_cents', 'reserved_cents', 'ceiling_cents',
  'requested_cents', 'amount_cents', 'suggested_cents', 'basis',
]

const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const isOrderNumber = value => typeof value === 'string' && ORDER_NUMBER.test(value)

function assertOrderNumber(number) {
  if (!isOrderNumber(number)) throw new Error('预约编号无效，请重新进入')
}

function assertSegmentNumber(number, segmentNumber) {
  if (!isOrderNumber(segmentNumber) || segmentNumber === number) {
    throw new Error('加时段编号无效，请重新进入')
  }
}

function assertRequestedCents(value) {
  if (value !== null && !positiveInt(value)) throw new Error('试算金额无效，请重新输入')
}

function validBasis(isSupplement, requested, ceiling, amount, suggested, basis) {
  if (typeof basis !== 'string') return false
  if (basis === 'unused') return isSupplement && amount === ceiling && suggested === ceiling
  if (requested !== null) {
    if (basis === 'request') return requested <= ceiling && amount === requested && suggested === requested
    if (basis === 'limit') return requested > ceiling && amount === ceiling && suggested === ceiling
    return false
  }
  if (amount !== ceiling) return false
  if (basis === 'manual') return suggested === null
  if (basis === 'partial') return !isSupplement && suggested !== null && suggested <= ceiling
  if (basis === 'agreed') return isSupplement && suggested !== null && suggested <= ceiling
  return false
}

function projectEstimate(data, expectedNumber, expectedSegment, expectedRequested) {
  for (let i = 0; i < REQUIRED_KEYS.length; i += 1) {
    if (!hasOwn(data, REQUIRED_KEYS[i])) return null
  }
  if (data.number !== expectedNumber || data.segment_number !== expectedSegment) return null
  if (!nonNegativeInt(data.version)) return null
  if (!positiveInt(data.paid_cents) || !nonNegativeInt(data.refunded_cents) || !nonNegativeInt(data.reserved_cents)) {
    return null
  }
  if (!positiveInt(data.ceiling_cents)) return null
  if (data.refunded_cents > data.paid_cents || data.reserved_cents > data.paid_cents - data.refunded_cents) {
    return null
  }
  if (data.ceiling_cents !== data.paid_cents - data.refunded_cents - data.reserved_cents) return null
  if (data.requested_cents !== expectedRequested) return null
  if (!positiveInt(data.amount_cents)) return null
  if (data.suggested_cents !== null && !positiveInt(data.suggested_cents)) return null
  if (!validBasis(expectedSegment !== null, data.requested_cents, data.ceiling_cents, data.amount_cents, data.suggested_cents, data.basis)) {
    return null
  }

  return {
    number: data.number,
    segment_number: data.segment_number,
    version: data.version,
    paid_cents: data.paid_cents,
    refunded_cents: data.refunded_cents,
    reserved_cents: data.reserved_cents,
    ceiling_cents: data.ceiling_cents,
    requested_cents: data.requested_cents,
    amount_cents: data.amount_cents,
    suggested_cents: data.suggested_cents,
    basis: data.basis,
  }
}

export async function readAppointmentRefundEstimate(number, requestedCents = null) {
  assertOrderNumber(number)
  assertRequestedCents(requestedCents)
  const path = 'appointments/' + number + '/refund_estimate' + (requestedCents === null ? '' : '?requested_cents=' + requestedCents)
  return readAccountItem(path, LABEL, data => projectEstimate(data, number, null, requestedCents))
}

export async function readAppointmentSupplementRefundEstimate(number, segmentNumber, requestedCents = null) {
  assertOrderNumber(number)
  assertSegmentNumber(number, segmentNumber)
  assertRequestedCents(requestedCents)
  const path = 'appointments/' + number + '/supplements/' + segmentNumber + '/refund_estimate'
    + (requestedCents === null ? '' : '?requested_cents=' + requestedCents)
  return readAccountItem(path, LABEL, data => projectEstimate(data, number, segmentNumber, requestedCents))
}

// A read-only estimate cannot submit a refund. The buyer must confirm a fresh
// preview of this exact payment. A supplement uses its own payment version.
function refundPath(segment) {
  if (segment === null) return 'refunds'
  return 'supplements/' + segment + '/refunds'
}

function checkedPreview(row, number, segment, version, cents) {
  if (!row || typeof row !== 'object' || Array.isArray(row) || row.version !== version ||
      !hasOwn(row, 'confirmation') || typeof row.confirmation !== 'string' || !/^[0-9a-f]{64}$/.test(row.confirmation)) return null
  const estimate = projectEstimate(row, number, segment, cents)
  return estimate && Object.freeze({ ...estimate, confirmation: row.confirmation })
}

function previewRefund(target, segment, cents) {
  const number = target?.number
  assertRequestedCents(cents)
  const path = refundPath(segment) + '/preview'
  return postAppointmentAction(target, path, { requested_cents: cents },
    (row, version) => checkedPreview(row, number, segment, version, cents))
}

function submitRefund(target, segment, preview, reason) {
  const path = refundPath(segment)
  const cents = preview?.requested_cents
  assertRequestedCents(cents)
  const quote = checkedPreview(preview, target?.number, segment, target?.version, cents)
  if (!quote || Object.keys(preview).length !== REQUIRED_KEYS.length + 1) throw new Error('请重新核对本笔退款试算')
  if (!nonEmptyText(reason)) throw new Error('请填写退款原因')
  const note = reason.trim()
  if (Array.from(note).length > 300 || /\d(?:[\s-]*\d){6}/.test(note)) throw new Error('退款原因不符合要求')

  const body = { requested_cents: cents, confirmation: quote.confirmation, reason: note }
  return postAppointmentAction(target, path, body, (row, version) => {
    if (!['segment_number', 'status', 'requested_at', 'requested_cents', 'amount_cents'].every(key => hasOwn(row, key))) return null
    if (row.version <= version || row.segment_number !== segment || row.status !== 'requested' ||
        row.requested_cents !== cents || row.amount_cents !== quote.amount_cents ||
        parseTimestamp(row.requested_at) === null) return null
    return {
      number: row.number, segment_number: segment, version: row.version, status: row.status,
      requested_at: row.requested_at, requested_cents: cents, amount_cents: row.amount_cents,
    }
  })
}

export async function previewAppointmentRefund(target, requestedCents = null) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  return previewRefund(target, null, requestedCents)
}

export async function previewAppointmentSupplementRefund(target, segmentNumber, requestedCents = null) {
  if (arguments.length > 3) throw new Error('不接受额外参数')
  assertSegmentNumber(target?.number, segmentNumber)
  return previewRefund(target, segmentNumber, requestedCents)
}

export async function requestAppointmentRefund(target, preview, reason) {
  if (arguments.length > 3) throw new Error('不接受额外参数')
  return submitRefund(target, null, preview, reason)
}

export async function requestAppointmentSupplementRefund(target, segmentNumber, preview, reason) {
  if (arguments.length > 4) throw new Error('不接受额外参数')
  assertSegmentNumber(target?.number, segmentNumber)
  return submitRefund(target, segmentNumber, preview, reason)
}
