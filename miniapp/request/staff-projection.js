const BUSINESS_NUMBER = /^[0-9]{12}$/
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const MASKED_PATIENT = /^\p{L}?\uFF0A\uFF0A$/u
const ASSIGNMENT_STATUSES = new Set(['pending_confirmation', 'scheduled', 'in_service'])
const ARRIVAL_STATES = new Set(['pending', 'rejected', 'confirmed', 'started'])
const BASE_KEYS = ['number', 'attempt_no', 'version', 'service', 'start_at', 'area', 'hospital']

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const isBusinessNumber = value => typeof value === 'string' && BUSINESS_NUMBER.test(value)
const isText = value => typeof value === 'string' && value.trim().length > 0 && !CONTROL_CHAR.test(value)
// Booking place fields may be multiline: CRLF becomes LF, and LF is the only control character kept.
const PLACE_CONTROL_CHAR = /[\u0000-\u0009\u000B-\u001F\u007F-\u009F]/
const normalizePlace = value => typeof value === 'string' ? value.replace(/\r\n/g, '\n') : value
const isNullablePlace = value => value === null ||
  (typeof value === 'string' && value.trim().length > 0 && !PLACE_CONTROL_CHAR.test(value))

function hasKeys(record, keys) {
  if (!isRecord(record)) return false
  for (let i = 0; i < keys.length; i += 1) {
    if (!hasOwn(record, keys[i])) return false
  }
  return true
}

function isTimestamp(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return false
  const ms = Date.parse(value)
  return Number.isFinite(ms) && new Date(ms).toISOString() === value
}

const isNullableTimestamp = value => value === null || isTimestamp(value)

function projectBase(row) {
  if (!hasKeys(row, BASE_KEYS)) return null
  if (!isBusinessNumber(row.number) || !isBusinessNumber(row.attempt_no) || !nonNegativeInt(row.version)) return null
  const hospital = normalizePlace(row.hospital)
  if (!isText(row.service) || !isTimestamp(row.start_at) || !isText(row.area) || !isNullablePlace(hospital)) {
    return null
  }
  return {
    number: row.number,
    attempt_no: row.attempt_no,
    version: row.version,
    service: row.service,
    start_at: row.start_at,
    area: row.area,
    hospital,
  }
}

function projectCommission(value) {
  if (value === null) return null
  if (!hasKeys(value, ['cents', 'mode', 'rate_bps', 'settle_days'])) return undefined
  if (!nonNegativeInt(value.cents)) return undefined
  if (value.settle_days !== null && !nonNegativeInt(value.settle_days)) return undefined
  if (value.mode === 'fixed') {
    if (value.rate_bps !== null) return undefined
  } else if (value.mode === 'rate') {
    if (!nonNegativeInt(value.rate_bps) || value.rate_bps > 10000) return undefined
  } else {
    return undefined
  }
  return {
    cents: value.cents,
    mode: value.mode,
    rate_bps: value.rate_bps,
    settle_days: value.settle_days,
  }
}

function projectArrival(value) {
  if (value === null) return null
  if (!hasKeys(value, ['state', 'arrived_at', 'late_minutes', 'report_at', 'blocked'])) return undefined
  if (typeof value.state !== 'string' || !ARRIVAL_STATES.has(value.state)) return undefined
  if (!isNullableTimestamp(value.arrived_at) || !isNullableTimestamp(value.report_at)) return undefined
  if (value.late_minutes !== null && !nonNegativeInt(value.late_minutes)) return undefined
  if (typeof value.blocked !== 'boolean') return undefined
  return {
    state: value.state,
    arrived_at: value.arrived_at,
    late_minutes: value.late_minutes,
    report_at: value.report_at,
    blocked: value.blocked,
  }
}

export function projectInvitation(row) {
  const base = projectBase(row)
  if (!base || !hasKeys(row, ['deadline', 'patient', 'commission'])) return null
  if (!isTimestamp(row.deadline) || typeof row.patient !== 'string' || !MASKED_PATIENT.test(row.patient)) return null
  const commission = projectCommission(row.commission)
  if (commission === undefined) return null
  return {
    ...base,
    deadline: row.deadline,
    patient: row.patient,
    commission,
  }
}

export function projectAssignment(row, detail = false) {
  if (typeof detail !== 'boolean') return null
  const base = projectBase(row)
  if (!base || !hasOwn(row, 'status') || typeof row.status !== 'string' || !ASSIGNMENT_STATUSES.has(row.status)) {
    return null
  }
  if (!detail) return { ...base, status: row.status }

  if (!hasKeys(row, ['patient', 'contact', 'address', 'arrival', 'started_at', 'feedback_required'])) return null
  if (!isText(row.patient) || !hasKeys(row.contact, ['name', 'phone'])) return null
  if (!isText(row.contact.name) || !isText(row.contact.phone)) return null
  const address = normalizePlace(row.address)
  if (!isNullablePlace(address) || !isNullableTimestamp(row.started_at)) return null
  if (typeof row.feedback_required !== 'boolean') return null
  const remark = hasOwn(row, 'remark')
  if (remark && (!isText(row.remark) || Array.from(row.remark).length > 300)) return null
  const arrival = projectArrival(row.arrival)
  if (arrival === undefined) return null
  return {
    ...base,
    status: row.status,
    patient: row.patient,
    contact: { name: row.contact.name, phone: row.contact.phone },
    address,
    ...(remark ? { remark: row.remark } : {}),
    arrival,
    started_at: row.started_at,
    feedback_required: row.feedback_required,
  }
}

export function projectStaffPage(data, invited, beforeId = null) {
  if (typeof invited !== 'boolean' || (beforeId !== null && !positiveInt(beforeId))) return null
  if (!hasKeys(data, ['items', 'next_before_id']) || !Array.isArray(data.items) || data.items.length > 20) return null
  if (data.next_before_id !== null) {
    if (!positiveInt(data.next_before_id) || data.items.length !== 20) return null
    if (beforeId !== null && data.next_before_id >= beforeId) return null
  }

  const seen = new Set()
  const items = []
  for (let i = 0; i < data.items.length; i += 1) {
    if (!hasOwn(data.items, i)) return null
    const projected = invited ? projectInvitation(data.items[i]) : projectAssignment(data.items[i], false)
    if (!projected || seen.has(projected.number)) return null
    seen.add(projected.number)
    items.push(projected)
  }
  return { items, next_before_id: data.next_before_id }
}
