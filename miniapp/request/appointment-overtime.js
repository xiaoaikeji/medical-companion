import { nonEmptyText, nonNegativeInt, positiveInt, parseTimestamp, postAppointmentAction, readAccountItem } from './account-page.js'
import { profile, unverifiedRenewals } from '../store/session.js'

const proofs = new WeakMap()
const orderNumber = value => typeof value === 'string' && /^\d{12}$/.test(value)
const quantity = value => positiveInt(value) && value <= 2147483647
const validTime = value => parseTimestamp(value) !== null
const planKeys = ['minutes', 'unit_minutes', 'unit_cents', 'units', 'payable', 'start_at', 'end_at']

function check(value) {
  if (!value) throw new Error('请重新查看原预约和加时安排')
}

function readPlan(raw) {
  check(raw && typeof raw === 'object' && !Array.isArray(raw))
  const plan = {}
  for (const key of planKeys) {
    check(Object.prototype.hasOwnProperty.call(raw, key))
    plan[key] = raw[key]
  }
  const { minutes, unit_minutes, unit_cents, units, payable, start_at, end_at } = plan
  check([minutes, unit_minutes, unit_cents, units, payable].every(quantity) &&
    minutes === unit_minutes * units && payable === unit_cents * units &&
    validTime(start_at) && validTime(end_at) && parseTimestamp(end_at) - parseTimestamp(start_at) === minutes * 60000)
  return Object.freeze(plan)
}

function remember(owner, row, stage) {
  check(typeof row.confirmation === 'string' && /^[a-f0-9]{64}$/.test(row.confirmation))
  proofs.set(row, { owner, stage, renewal: unverifiedRenewals.value })
  return Object.freeze(row)
}

function state(owner, raw) {
  const { number, version, expected_end, from, approved, confirmation } = raw
  check(orderNumber(number) && nonNegativeInt(version) && validTime(expected_end) && typeof approved === 'boolean')
  const row = { number, version, expected_end, from, approved, confirmation, plan: null }
  if (from === null) {
    check(raw.plan === null && !approved && confirmation === null)
    return Object.freeze(row)
  }
  check(from === 'buyer' || from === 'worker')
  row.plan = readPlan(raw.plan)
  check(row.plan.start_at === expected_end)
  return remember(owner, row, 'current')
}

export async function readAppointmentOvertime(number) {
  const owner = profile.value?.user_no
  check(arguments.length === 1 && orderNumber(number) && nonEmptyText(owner))
  return readAccountItem('appointments/' + number + '/overtime', '加时安排', raw =>
    raw.number === number && owner === profile.value?.user_no && state(owner, raw))
}

export async function previewOvertime(target, minutes) {
  check(arguments.length === 2 && quantity(minutes))
  const owner = target?.owner
  return postAppointmentAction(target, 'overtime/preview', { minutes }, (raw, version) => {
    const plan = readPlan(raw.plan)
    check(raw.version === version && Math.ceil(minutes / plan.unit_minutes) === plan.units)
    return remember(owner, { number: raw.number, version, plan, confirmation: raw.confirmation }, 'preview')
  })
}

// All writes use the exact displayed, rounded plan. Once sent, an uncertain
// outcome must be checked on the original appointment before another attempt.
function confirmed(target, source, stage) {
  const proof = proofs.get(source)
  check(proof && proof.owner === target?.owner && proof.renewal === unverifiedRenewals.value &&
    proof.stage === stage && source.number === target.number && source.version === target.version)
  proofs.delete(source)
  return { minutes: source.plan.minutes, payable: source.plan.payable, confirmation: source.confirmation }
}

function submitProposal(target, source, decision) {
  const proposal = decision === undefined
  const data = confirmed(target, source, proposal ? 'preview' : 'current')
  if (!proposal) data.decision = decision
  const owner = target.owner
  return postAppointmentAction(target, proposal ? 'overtime/proposal' : 'overtime/response', data, (raw, version) => {
    const row = state(owner, raw)
    check(row.version > version && row.expected_end === source.plan.start_at)
    if (decision === 'decline') check(row.from === null)
    else check(row.from === (proposal ? 'buyer' : 'worker') && row.approved === !proposal &&
      planKeys.every(key => row.plan[key] === source.plan[key]))
    return row
  })
}

export async function proposeOvertime(target, preview) {
  check(arguments.length === 2)
  return submitProposal(target, preview)
}

export async function respondToOvertime(target, current, decision) {
  check(arguments.length === 3 && (decision === 'decline' ||
    (decision === 'agree' && current?.from === 'worker' && !current.approved)))
  return submitProposal(target, current, decision)
}

export async function createOvertimeSupplement(target, current) {
  check(arguments.length === 2 && current?.approved === true)
  const data = confirmed(target, current, 'current')
  return postAppointmentAction(target, 'overtime/purchase', data, (raw, previous) => {
    const { number, version, segment_number, segment_version, minutes, amount_due, expires_at } = raw
    check(version > previous && orderNumber(segment_number) && segment_number !== number && nonNegativeInt(segment_version) &&
      minutes === data.minutes && amount_due === data.payable && validTime(expires_at))
    return { number, version, segment_number, segment_version, minutes, amount_due, expires_at }
  })
}
