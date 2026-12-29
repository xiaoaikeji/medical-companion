import { requestForStaff } from '../store/session.js'
import { nonEmptyText, nonNegativeInt, positiveInt, postAppointmentAction } from './account-page.js'
import { projectInvitation, projectAssignment, projectStaffPage } from './staff-projection.js'

const busy = new Set()
const businessNumber = value => typeof value === 'string' && /^\d{12}$/.test(value)
const record = row => row !== null && typeof row === 'object' && !Array.isArray(row)
const has = (row, keys) => record(row) && keys.every(k => Object.prototype.hasOwnProperty.call(row, k))
const exactly = (row, keys) => has(row, keys) && Object.keys(row).length === keys.length

function verify(ok) {
  if (!ok) throw new Error('请刷新并核对本轮服务')
}

function route(invited, target) {
  const path = invited ? 'staff/invitations' : 'staff/appointments'
  if (!target) return path
  verify(has(target, ['number', 'attempt_no']) && businessNumber(target.number) && businessNumber(target.attempt_no))
  return path + '/' + target.number + '/' + target.attempt_no
}

async function page(role, invited, before) {
  verify(before === null || positiveInt(before))
  const options = { expectedStatus: 200 }
  if (before !== null) options.data = { before_id: before }
  const data = await requestForStaff(role, route(invited), options)
  const result = projectStaffPage(data, invited, before)
  verify(result)
  return result
}

export function readStaffInvitations(role, before = null) { return page(role, true, before) }
export function readStaffAppointments(role, before = null) { return page(role, false, before) }

async function detail(role, invited, target) {
  verify(has(target, ['number', 'attempt_no']))
  const { number, attempt_no } = target
  const data = await requestForStaff(role, route(invited, { number, attempt_no }), { expectedStatus: 200 })
  const result = invited ? projectInvitation(data) : projectAssignment(data, true)
  verify(result && result.number === number && result.attempt_no === attempt_no)
  return result
}

export function readStaffInvitation(role, target) { return detail(role, true, target) }
export function readStaffAppointment(role, target) { return detail(role, false, target) }

async function step(role, target, action, fields, expected, upload) {
  verify(has(target, ['number', 'attempt_no', 'version']) && nonNegativeInt(target.version))
  const { number, attempt_no, version } = target
  const answer = action === 'response'
  const path = route(answer, { number, attempt_no }) + '/' + action
  if (busy.has(number)) throw new Error('本次服务正在办理，请稍候')
  busy.add(number)
  try {
    const body = { version, ...fields }
    const options = { method: 'POST', expectedStatus: 200, data: body }
    if (upload) {
      options.upload = upload
      options.data = { payload: JSON.stringify(body) }
    }
    const data = await requestForStaff(role, path, options)
    const receipt = { number, attempt_no, version: data?.version }
    verify(has(data, ['number', 'attempt_no', 'version']) && data.number === number &&
      data.attempt_no === attempt_no && positiveInt(data.version) && data.version > version)
    if (answer) {
      verify(has(data, ['result']) && expected === data.result)
      return { ...receipt, result: expected }
    }
    const [status, state] = expected
    verify(has(data, ['status', 'state']) && data.status === status && data.state === state)
    return { ...receipt, status, state }
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('办理结果未确认，请先刷新本轮服务')
  } finally {
    busy.delete(number)
  }
}

export async function answerStaffInvitation(role, target, decision, reason) {
  if (decision === 'accept') {
    verify(reason === undefined)
    return step(role, target, 'response', { decision }, 'accepted')
  }
  verify(decision === 'decline' && ['time', 'travel', 'personal', 'other'].includes(reason))
  return step(role, target, 'response', { decision, reason }, 'declined')
}

function photoUpload(filePath, name) {
  if (filePath === null) return undefined
  verify(nonEmptyText(filePath) && filePath.trim() === filePath && !/[\u0000-\u001f\u007f]/.test(filePath) &&
    /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/)/.test(filePath) && !filePath.startsWith('//'))
  return { filePath, name }
}

export async function checkInStaffAppointment(role, target, input) {
  verify(exactly(input, ['note', 'location', 'photo', 'reason', 'place']))
  const { note, location, photo, reason, place } = input
  verify(nonEmptyText(note))
  const upload = photoUpload(photo, 'photo')
  const missing = []
  let coordinates = null
  if (location === null) missing.push('location')
  else {
    verify(exactly(location, ['lat', 'lng']) && Number.isFinite(location.lat) && Number.isFinite(location.lng) &&
      Math.abs(location.lat) <= 90 && Math.abs(location.lng) <= 180)
    coordinates = { lat: location.lat, lng: location.lng }
  }
  if (!upload) missing.push('photo')
  verify(missing.length ? nonEmptyText(reason) && nonEmptyText(place) : reason === null && place === null)
  return step(role, target, 'arrival', { note, location: coordinates, missing, reason, place },
    ['scheduled', missing.length ? 'pending' : 'confirmed'], upload)
}

export async function recordStaffContact(role, target, result) {
  verify(result === 'unreachable' || result === 'reached')
  return step(role, target, 'contact', { result }, ['scheduled', 'confirmed'])
}

export function reportStaffAbsence(role, target) {
  return step(role, target, 'absence', {}, ['scheduled', 'confirmed'])
}

export async function startStaffAppointment(role, target, code) {
  verify(typeof code === 'string' && /^[0-9]{6}$/.test(code))
  return step(role, target, 'start', { code }, ['in_service', 'started'])
}

export async function submitStaffCompletion(role, target, feedback, photo = null) {
  verify(feedback === null || (typeof feedback === 'string' && !feedback.includes('\0')))
  return step(role, target, 'completion', { feedback }, ['pending_completion', 'submitted'], photoUpload(photo, 'photos[]'))
}

// This is a separate action requiring the buyer's explicit arrival confirmation.
export async function requestAppointmentStartCode(target, arrived) {
  verify(arrived === true)
  return postAppointmentAction(target, 'start_code', { arrived }, row => {
    if (!has(row, ['code']) || typeof row.code !== 'string' || !/^[0-9]{6}$/.test(row.code)) return null
    return { number: row.number, version: row.version, code: row.code }
  })
}
