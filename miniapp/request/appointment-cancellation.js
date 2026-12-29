import { parseTimestamp, postAppointmentAction } from './account-page.js'

const CANCEL_REASONS = new Set(['time', 'price', 'staff', 'unneeded', 'other'])
const SENSITIVE_DIGITS = /\d(?:[\s-]*\d){6}/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

export async function cancelAppointment(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  if (!isRecord(details) || !hasOwn(details, 'reason')) throw new Error('取消参数无效')
  if (Object.keys(details).some(key => key !== 'reason' && key !== 'note')) throw new Error('取消参数无效')
  if (typeof details.reason !== 'string' || !CANCEL_REASONS.has(details.reason)) {
    throw new Error('取消原因无效')
  }

  const data = { reason: details.reason }
  if (hasOwn(details, 'note') && details.note !== undefined) {
    if (typeof details.note !== 'string') throw new Error('取消说明无效')
    const trimmed = details.note.trim()
    if (trimmed.length > 0) {
      if (Array.from(trimmed).length > 300 || SENSITIVE_DIGITS.test(trimmed)) {
        throw new Error('取消说明不符合要求')
      }
      data.note = trimmed
    }
  }

  return postAppointmentAction(target, 'cancellation', data, (row, originalVersion) => {
    if (row.version <= originalVersion || !hasOwn(row, 'state')) return null
    if (!hasOwn(row, 'requested_at') || !hasOwn(row, 'closed_at')) return null

    const requestedMs = parseTimestamp(row.requested_at)
    if (requestedMs === null) return null
    if (row.state === 'closing') {
      if (row.closed_at !== null) return null
    } else if (row.state === 'cancelled') {
      const closedMs = parseTimestamp(row.closed_at)
      if (closedMs === null || closedMs < requestedMs) return null
    } else {
      return null
    }

    return {
      number: row.number,
      version: row.version,
      state: row.state,
      requested_at: row.requested_at,
      closed_at: row.closed_at,
    }
  })
}
