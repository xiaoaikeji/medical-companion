import { requestForStaff } from '../store/session.js'
import { nonEmptyText, nonNegativeInt, parseTimestamp } from './account-page.js'
import { quantity, validTime, planKeys, readPlan } from './overtime-plan.js'

const proofs = new WeakMap()
const busy = new Set()
const numberLike = v => typeof v === 'string' && /^\d{12}$/.test(v)
const token = v => typeof v === 'string' && /^[0-9a-f]{64}$/.test(v)
const samePlan = (a, b) => a === b || (a && b && planKeys.every(k => a[k] === b[k]))
const live = new Set(['scheduled', 'in_service', 'pending_completion', 'completed'])

function check(ok) {
  if (!ok) throw new Error('请刷新本轮加时安排')
}

function reference(target) {
  const { number, attempt_no, version } = target || {}
  check(numberLike(number) && numberLike(attempt_no) && nonNegativeInt(version))
  return { number, attempt_no, version }
}

function segmentsFor(raw) {
  check(Array.isArray(raw.segments))
  const seen = new Set([raw.number])
  let cursor = null
  const segments = []
  for (const row of raw.segments) {
    const { segment_number, segment_version, status, minutes, start_at, end_at, started_at, ended_at, partial } = row || {}
    check(numberLike(segment_number) && !seen.has(segment_number) && nonNegativeInt(segment_version) &&
      live.has(status) && quantity(minutes) && validTime(start_at) && validTime(end_at) &&
      parseTimestamp(end_at) - parseTimestamp(start_at) === minutes * 60000 && (!cursor || start_at === cursor) &&
      typeof partial === 'boolean')
    if (status === 'scheduled') check(started_at === null && ended_at === null && !partial)
    else {
      check(validTime(started_at))
      if (status === 'in_service') check(ended_at === null && !partial)
      else check(validTime(ended_at) && ended_at >= started_at)
    }
    seen.add(segment_number)
    segments.push(Object.freeze({ segment_number, segment_version, status, minutes, start_at, end_at, started_at, ended_at, partial }))
    cursor = end_at
  }
  check(!cursor || cursor === raw.expected_end)
  return Object.freeze(segments)
}

function remember(role, row, stage) {
  proofs.set(row, { role, stage })
  return Object.freeze(row)
}

function progress(role, raw) {
  const { expected_end, from, approved, confirmation } = raw
  check(validTime(expected_end) && typeof approved === 'boolean')
  let plan = null
  if (from === null) check(!approved && confirmation === null && raw.plan === null)
  else {
    check((from === 'buyer' || from === 'worker') && token(confirmation))
    plan = readPlan(raw.plan)
    check(plan.start_at === expected_end)
  }
  return remember(role, { ...reference(raw), expected_end, from, approved, plan, confirmation, segments: segmentsFor(raw) }, 'current')
}

function verifySource(role, source, stage) {
  const proof = proofs.get(source)
  check(proof && proof.role === role && proof.stage === stage)
}

// A preview is not a paid segment. Writes consume the exact object reviewed
// by this login, even if the network later loses the acknowledgement.
async function call(role, target, suffix, fields, project) {
  const ref = reference(target)
  const path = 'staff/appointments/' + ref.number + '/' + ref.attempt_no + '/' + suffix
  const options = { expectedStatus: 200 }
  const write = fields !== null && suffix !== 'overtime/preview'
  if (fields !== null) Object.assign(options, { method: 'POST', data: { version: ref.version, ...fields } })
  if (write) {
    check(!busy.has(ref.number))
    busy.add(ref.number)
    proofs.delete(target)
  }
  try {
    const raw = await requestForStaff(role, path, options)
    const got = reference(raw)
    check(got.number === ref.number && got.attempt_no === ref.attempt_no &&
      (write ? got.version > ref.version : got.version === ref.version))
    return project(raw)
  } catch (error) {
    if (!write || error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('办理结果未确认，请先刷新本轮服务')
  } finally {
    if (write) busy.delete(ref.number)
  }
}

export function readStaffOvertime(role, target) {
  return call(role, target, 'overtime', null, raw => progress(role, raw))
}

export async function previewStaffOvertime(role, target, minutes) {
  check(quantity(minutes))
  return call(role, target, 'overtime/preview', { minutes }, raw => {
    const plan = readPlan(raw.plan)
    check(token(raw.confirmation) && Math.ceil(minutes / plan.unit_minutes) === plan.units)
    return remember(role, { ...reference(raw), plan, confirmation: raw.confirmation }, 'preview')
  })
}

function offer(role, row, decision) {
  const propose = decision === undefined
  verifySource(role, row, propose ? 'preview' : 'current')
  check(row.plan && (propose || decision === 'decline' || (decision === 'agree' && row.from === 'buyer' && !row.approved)))
  const fields = { minutes: row.plan.minutes, payable: row.plan.payable, confirmation: row.confirmation }
  if (!propose) fields.decision = decision
  return call(role, row, propose ? 'overtime/proposal' : 'overtime/response', fields, raw => {
    const result = progress(role, raw)
    check(result.expected_end === row.plan.start_at)
    if (decision === 'decline') check(result.from === null)
    else check(result.from === (propose ? 'worker' : 'buyer') && result.approved === !propose && samePlan(result.plan, row.plan))
    return result
  })
}

export async function proposeStaffOvertime(role, preview) {
  check(arguments.length === 2)
  return offer(role, preview)
}

export async function respondStaffOvertime(role, current, decision) {
  check(decision === 'agree' || decision === 'decline')
  return offer(role, current, decision)
}

export async function updateStaffSegment(role, current, number, step) {
  verifySource(role, current, 'current')
  const item = current.segments.find(s => s.segment_number === number)
  const enter = step === 'enter'
  check(item && (enter ? item.status === 'scheduled' : step === 'finish' && item.status === 'in_service'))
  const path = 'supplements/' + item.segment_number + '/' + step
  return call(role, current, path, { segment_version: item.segment_version }, raw => {
    const result = progress(role, raw)
    check(result.expected_end === current.expected_end && result.from === current.from &&
      result.approved === current.approved && samePlan(result.plan, current.plan))
    const updated = result.segments.find(s => s.segment_number === number)
    check(updated && updated.segment_version > item.segment_version && updated.start_at === item.start_at &&
      updated.end_at === item.end_at && updated.status === (enter ? 'in_service' : 'pending_completion') &&
      (enter || updated.started_at === item.started_at))
    return result
  })
}

export async function interruptStaffService(role, target, reason) {
  check(nonEmptyText(reason) && Array.from(reason.trim()).length <= 300 && !reason.includes('\0'))
  return call(role, target, 'interrupt', { reason: reason.trim() }, raw => {
    check(raw.status === 'pending_completion' && raw.state === 'interrupted')
    return { ...reference(raw), status: raw.status, state: raw.state }
  })
}
