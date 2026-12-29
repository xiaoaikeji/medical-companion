import { requestForStaff } from '../store/session.js'
import { nonNegativeInt, positiveInt, parseTimestamp } from './account-page.js'

const LEAVES = 'staff/leaves'
const AVAILABILITY = 'staff/availability'
const kinds = ['invited', 'accepted', 'serving', 'held', 'payment_unknown']
const states = ['pending', 'approved', 'rejected', 'withdrawn', 'ended']
const previews = new WeakMap()
const leaves = new WeakMap()
const preferences = new WeakMap()
const submitting = new Set()

const object = item => item !== null && typeof item === 'object' && !Array.isArray(item)
const exact = (item, keys) => object(item) && Object.keys(item).length === keys.length &&
  keys.every(key => Object.prototype.hasOwnProperty.call(item, key))
const number = item => typeof item === 'string' && /^[0-9]{12}$/.test(item)
const token = item => typeof item === 'string' && /^[0-9a-f]{64}$/.test(item)
const note = item => typeof item === 'string' && item.trim().length > 0 && Array.from(item).length <= 300 &&
  !/(?:\d[\s-]*){7}|\u0000/.test(item)
const period = item => parseTimestamp(item.start_at) !== null && parseTimestamp(item.end_at) !== null &&
  item.start_at < item.end_at

function check(condition) {
  if (!condition) throw new Error('请刷新后重新核对安排')
}

// Corresponding permissions and headers are checked by the shared staff session.
// Do not rebuild the role from local data or retry an uncertain write.
async function ask(role, path, data) {
  check(object(role))
  const options = { expectedStatus: 200 }
  if (data !== undefined) Object.assign(options, { method: 'POST', data })
  return requestForStaff(role, path, options)
}

async function submit(role, path, data, project) {
  check(!submitting.has(path))
  submitting.add(path)
  try {
    return project(await ask(role, path, data))
  } catch (error) {
    if (error?.code || error?.statusCode || error?.stage) throw error
    throw new Error('办理结果未确认，请先刷新核对')
  } finally {
    submitting.delete(path)
  }
}

function leave(role, row) {
  check(exact(row, ['no', 'version', 'status', 'start_at', 'end_at', 'reason', 'pending_orders', 'opinion']) &&
    number(row.no) && positiveInt(row.version) && states.includes(row.status) && period(row) &&
    note(row.reason) && nonNegativeInt(row.pending_orders) && (row.opinion === null || note(row.opinion)))
  const result = Object.freeze({ ...row })
  if (row.status === 'pending' || row.status === 'approved') leaves.set(result, role)
  return result
}

export async function readStaffLeaves(role) {
  check(arguments.length === 1)
  const data = await ask(role, LEAVES)
  check(exact(data, ['items']) && Array.isArray(data.items))
  const items = Array.from(data.items, row => leave(role, row))
  check(new Set(items.map(item => item.no)).size === items.length)
  return Object.freeze({ items: Object.freeze(items) })
}

export async function previewStaffLeave(role, span) {
  check(arguments.length === 2 && exact(span, ['start_at', 'end_at']) && period(span))
  const { start_at, end_at } = span
  const data = await ask(role, LEAVES + '/preview', { start_at, end_at })
  check(exact(data, ['start_at', 'end_at', 'items', 'confirmation']) && data.start_at === start_at &&
    data.end_at === end_at && token(data.confirmation) && Array.isArray(data.items))
  const items = Array.from(data.items, item => {
    check(exact(item, ['at', 'kind']) && parseTimestamp(item.at) !== null && kinds.includes(item.kind))
    return Object.freeze({ at: item.at, kind: item.kind })
  })
  const result = Object.freeze({ start_at, end_at, items: Object.freeze(items) })
  previews.set(result, { role, confirmation: data.confirmation })
  return result
}

export async function submitStaffLeave(role, preview, details) {
  const source = previews.get(preview)
  check(arguments.length === 3 && source && source.role === role && exact(details, ['key', 'reason']) &&
    typeof details.key === 'string' && /^[A-Za-z0-9_-]{1,100}$/.test(details.key) && note(details.reason))
  const { start_at, end_at } = preview
  const data = { start_at, end_at, key: details.key, reason: details.reason.trim(), confirmation: source.confirmation }
  previews.delete(preview)
  return submit(role, LEAVES, data, row => {
    const result = leave(role, row)
    check(result.status === 'pending' && result.version === 1 && result.opinion === null &&
      result.start_at === start_at && result.end_at === end_at && result.reason === data.reason &&
      result.pending_orders === preview.items.length)
    return result
  })
}

export async function withdrawStaffLeave(role, item) {
  check(arguments.length === 2 && leaves.has(item) && leaves.get(item) === role)
  leaves.delete(item)
  return submit(role, LEAVES + '/' + item.no + '/withdraw', { version: item.version }, row => {
    const result = leave(role, row)
    check(result.no === item.no && result.version === item.version + 1 && result.status === 'withdrawn' &&
      result.reason === item.reason && result.start_at === item.start_at && result.end_at === item.end_at &&
      result.pending_orders === item.pending_orders && result.opinion === item.opinion)
    return result
  })
}

function preference(role, data) {
  check(exact(data, ['status', 'version']) && [1, 4].includes(data.status) && token(data.version))
  const result = Object.freeze({ status: data.status })
  preferences.set(result, { role, version: data.version })
  return result
}

export async function readStaffAvailability(role) {
  check(arguments.length === 1)
  return preference(role, await ask(role, AVAILABILITY))
}

export async function changeStaffAvailability(role, state, status) {
  const source = preferences.get(state)
  check(arguments.length === 3 && source && source.role === role && [1, 4].includes(status) && status !== state.status)
  preferences.delete(state)
  return submit(role, AVAILABILITY, { status, version: source.version }, data => {
    const result = preference(role, data)
    check(result.status === status && data.version !== source.version)
    return result
  })
}

function exitTarget(target, write) {
  check(exact(target, write ? ['number', 'attempt_no', 'version'] : ['number', 'attempt_no']) &&
    number(target.number) && number(target.attempt_no) && (!write || nonNegativeInt(target.version)))
  return 'staff/appointments/' + target.number + '/' + target.attempt_no + '/exit'
}

function outcome(row, order, attempt) {
  check(row.number === order && row.attempt_no === attempt && ['pending', 'approved', 'rejected'].includes(row.status) &&
    (row.status === 'pending' ? row.opinion === null : note(row.opinion)))
  return Object.freeze({ ...row })
}

export async function requestStaffExit(role, target, reason) {
  check(arguments.length === 3 && note(reason))
  const path = exitTarget(target, true)
  const { number: order, attempt_no, version } = target
  return submit(role, path, { version, reason: reason.trim() }, data => {
    check(exact(data, ['number', 'attempt_no', 'version', 'status', 'opinion']) && data.status === 'pending' &&
      nonNegativeInt(data.version) && data.version === version + 1)
    return outcome(data, order, attempt_no)
  })
}

export async function readStaffExitResult(role, target) {
  check(arguments.length === 2)
  const path = exitTarget(target, false) + '_result'
  const { number: order, attempt_no } = target
  const data = await ask(role, path)
  check(exact(data, ['number', 'attempt_no', 'status', 'opinion']))
  return outcome(data, order, attempt_no)
}
