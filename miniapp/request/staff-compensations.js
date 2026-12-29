import { requestForStaff } from '../store/session.js'

const base = 'staff/compensations'
const opened = new WeakMap()
const submitting = new Set()
const numberOf = value => typeof value === 'string' && /^\d{12}$/.test(value)
const positive = value => Number.isSafeInteger(value) && value > 0
const text = value => typeof value === 'string' && value.trim() && Array.from(value).length <= 300 &&
  !/(?:\d[\s-]*){7}/.test(value) && !value.includes('\0')
const statuses = new Set(['available', 'pending', 'approved', 'rejected'])

function check(valid) {
  if (!valid) throw new Error('请重新核对原单补偿进度')
}

function instant(value) {
  check(typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value))
  const ms = Date.parse(value)
  check(Number.isFinite(ms) && new Date(ms).toISOString() === value)
  return ms
}

function departure(row, value) {
  const second = Math.floor(instant(value) / 1000)
  const upper = Math.min(instant(row.cancel_requested_at), row.arrived_at === null ? Infinity : instant(row.arrived_at))
  check(second >= Math.floor(instant(row.accepted_at) / 1000) && second <= Math.floor(upper / 1000))
}

function result(raw, expected) {
  check(raw && raw.number === expected && numberOf(raw.attempt_no) && statuses.has(raw.status))
  const { number, attempt_no, status, accepted_at, arrived_at, cancel_requested_at, cancelled_at } = raw
  const row = { number, attempt_no, status, accepted_at, arrived_at, cancel_requested_at, cancelled_at }
  check(instant(accepted_at) <= instant(cancel_requested_at) && instant(cancel_requested_at) <= instant(cancelled_at))
  if (arrived_at !== null) instant(arrived_at)
  if (status === 'available') {
    check(raw.departed_at === undefined && raw.requested_at === undefined)
  } else {
    departure(row, raw.departed_at)
    check(instant(raw.requested_at) >= instant(cancelled_at))
    row.departed_at = raw.departed_at
    row.requested_at = raw.requested_at
  }
  if (status === 'approved' || status === 'rejected') {
    check(instant(raw.reviewed_at) >= instant(row.requested_at))
    row.reviewed_at = raw.reviewed_at
  } else check(raw.reviewed_at === undefined)
  if (status === 'approved') {
    check(positive(raw.amount_cents))
    row.amount_cents = raw.amount_cents
  } else check(raw.amount_cents === undefined)
  if (status === 'rejected') {
    check(text(raw.reason))
    row.reason = raw.reason
  }
  return Object.freeze(row)
}

export async function readStaffCompensations(role, beforeId = null) {
  check(arguments.length <= 2 && (beforeId === null || positive(beforeId)))
  const options = { expectedStatus: 200 }
  if (beforeId !== null) options.data = { before_id: beforeId }
  const page = await requestForStaff(role, base, options)
  check(Array.isArray(page?.items) && page.items.length <= 20)
  const seen = new Set()
  let previous = beforeId
  const items = Array.from(page.items, raw => {
    check(positive(raw?.id) && (previous === null || raw.id < previous) && numberOf(raw.number) &&
      !seen.has(raw.number) && statuses.has(raw.status))
    instant(raw.cancelled_at)
    seen.add(raw.number)
    previous = raw.id
    return { id: raw.id, number: raw.number, cancelled_at: raw.cancelled_at, status: raw.status }
  })
  // A page can omit historical rows that failed the original-round check.
  const next = page.next_before_id
  check(next === null || (positive(next) && (beforeId === null || next < beforeId) && (!items.length || next <= previous)))
  return { items, next_before_id: next }
}

export async function readStaffCompensation(role, number) {
  check(arguments.length === 2 && numberOf(number))
  const row = result(await requestForStaff(role, base + '/' + number, { expectedStatus: 200 }), number)
  if (row.status === 'available') opened.set(row, role)
  return row
}

export async function requestStaffCompensation(role, row, form) {
  check(arguments.length === 3 && opened.has(row) && opened.get(row) === role && !submitting.has(row.number))
  check(form && typeof form === 'object' && !Array.isArray(form) &&
    Object.keys(form).sort().join(',') === 'departed_at,filePath,journey,reason')
  const { departed_at, journey, reason, filePath } = form
  departure(row, departed_at)
  check(text(journey) && text(reason) && typeof filePath === 'string' && filePath.trim() && !filePath.includes('\0'))
  opened.delete(row)
  submitting.add(row.number)
  try {
    const raw = await requestForStaff(role, base + '/' + row.number, {
      method: 'POST', expectedStatus: 200, upload: { name: 'photo', filePath },
      data: { attempt_no: row.attempt_no, departed_at, journey: journey.trim(), reason: reason.trim() },
    })
    const receipt = result(raw, row.number)
    check(receipt.status !== 'available' && ['attempt_no', 'accepted_at', 'arrived_at', 'cancel_requested_at', 'cancelled_at']
      .every(key => receipt[key] === row[key]))
    return receipt
  } catch (error) {
    if (error?.statusCode || error?.code || error?.stage) throw error
    throw new Error('补偿申请结果未确认，请先重读原单进度')
  } finally {
    submitting.delete(row.number)
  }
}
