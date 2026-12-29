import { requestForStaff } from '../store/session.js'
import { nonNegativeInt } from './account-page.js'

const active = new Map()
const opening = new Set()
const numberString = value => typeof value === 'string' && /^\d{12}$/.test(value)
const documentType = value => value === 1 || value === 2
const has = (row, keys) => row !== null && typeof row === 'object' && !Array.isArray(row) &&
  keys.every(key => Object.prototype.hasOwnProperty.call(row, key))

function check(ok) {
  if (!ok) throw new Error('请重新核对本轮服务和资料授权')
}

function types(list) {
  check(Array.isArray(list) && list.length <= 2 && new Set(list).size === list.length && Array.from(list).every(documentType))
  return Object.freeze([...list])
}

function checklist(reference, row) {
  check(has(row, ['confirmed', 'authorized', 'pending']) && typeof row.confirmed === 'boolean')
  const authorized = types(row.authorized)
  const pending = types(row.pending)
  check(authorized.every(type => !pending.includes(type)) && (row.confirmed || !(authorized.length || pending.length)))
  return Object.freeze({ ...reference, confirmed: row.confirmed, authorized, pending })
}

// Retain only a marker while the request is in flight. Refreshing the same
// order invalidates a slower response, including after a revocation.
async function load(role, target, type) {
  check(has(target, ['number', 'attempt_no', 'version']))
  const { number, attempt_no, version } = target
  check(numberString(number) && numberString(attempt_no) && nonNegativeInt(version))
  const path = 'staff/appointments/' + number + '/' + attempt_no + '/materials'
  const marker = {}
  const reading = type !== undefined
  if (reading) {
    check(!opening.has(number))
    opening.add(number)
  }
  active.set(number, marker)
  try {
    const options = reading ? { method: 'POST', data: { version, type } } : { data: { version } }
    const row = await requestForStaff(role, path + (reading ? '/read' : ''), { ...options, expectedStatus: 200 })
    check(active.get(number) === marker && has(row, ['number', 'attempt_no', 'version']) &&
      row.number === number && row.attempt_no === attempt_no && nonNegativeInt(row.version) && row.version === version)
    const reference = { number, attempt_no, version }
    if (!reading) return checklist(reference, row)
    check(has(row, ['type', 'value']) && row.type === type && typeof row.value === 'string' &&
      row.value.trim().length && Array.from(row.value).length <= 32 && !/[\u0000-\u001f\u007f-\u009f]/.test(row.value))
    return Object.freeze({ ...reference, type, value: row.value })
  } catch (cause) {
    // Do not echo server messages, transport errors or document contents.
    const error = new Error('本单资料暂不可查看，请刷新后核对')
    if (Number.isInteger(cause?.statusCode)) error.statusCode = cause.statusCode
    if (['session_expired', 'role_changed', 'role_unavailable', 'account_disabled', 'demo_submission_blocked',
      'invalid_staff_request', 'staff_action_unavailable'].includes(cause?.code)) error.code = cause.code
    throw error
  } finally {
    if (active.get(number) === marker) active.delete(number)
    if (reading) opening.delete(number)
  }
}

export async function readStaffMaterials(role, target) {
  check(arguments.length === 2)
  return load(role, target)
}

export async function readStaffMaterial(role, target, type) {
  check(arguments.length === 3 && documentType(type))
  return load(role, target, type)
}
