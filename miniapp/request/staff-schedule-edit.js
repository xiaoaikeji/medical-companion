import { requestForStaff } from '../store/session.js'
import { positiveInt, parseTimestamp } from './account-page.js'

const root = 'staff/schedule/'
const kinds = ['held', 'payment_unknown', 'invited', 'accepted', 'serving']
const latest = new WeakMap()
const object = row => row !== null && typeof row === 'object' && !Array.isArray(row)
const exact = (row, keys) => object(row) && Object.keys(row).length === keys.length &&
  keys.every(key => Object.prototype.hasOwnProperty.call(row, key))
const token = value => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)
const time = value => typeof value === 'string' && /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(value)
const equal = (left, right) => JSON.stringify(left) === JSON.stringify(right)

function check(value) {
  if (!value) throw new Error('请重新读取排班，核对调整内容')
}

function validDay(day) {
  if (typeof day !== 'string') return false
  if (/^[1-7]$/.test(day)) return true
  return /^[1-9]\d{3}-\d\d-\d\d$/.test(day) && parseTimestamp(day + 'T00:00:00.000Z') !== null
}

// Only submitted values are normalized. Server rows must already be in
// canonical order, including historical restrictions on retired services.
function slots(values, available) {
  check(Array.isArray(values))
  const rows = Array.from(values, row => {
    check(exact(row, ['start', 'end', 'service_ids']))
    const { start, end, service_ids } = row
    check(time(start) && (time(end) || end === '24:00') && start < end)
    let ids = null
    if (service_ids !== null) {
      check(Array.isArray(service_ids) && service_ids.length > 0)
      ids = Array.from(service_ids)
      check(ids.every(id => positiveInt(id) && (!available || available.has(id))))
      if (available) ids.sort((a, b) => a - b)
      check(ids.every((id, i) => !i || id > ids[i - 1]))
      Object.freeze(ids)
    }
    return Object.freeze({ start, end, service_ids: ids })
  })
  if (available) rows.sort((a, b) => a.start < b.start ? -1 : a.start > b.start ? 1 : 0)
  check(rows.every((row, i) => !i || row.start >= rows[i - 1].end))
  return Object.freeze(rows)
}

function schedule(data, day) {
  const { source, state } = data
  const rows = slots(data.slots)
  check(data.day === day && token(data.version) && ['weekly', 'date', 'none'].includes(source))
  check(source !== 'date' || day.length > 1)
  if (source === 'none') check(state === 'unset' && rows.length === 0)
  else check(state === (rows.length ? 'scheduled' : 'rest'))
  return { day, source, state, slots: rows }
}

function review(data, draft, saved = false) {
  const keys = ['day', 'source', 'state', 'slots', 'mode', 'version', 'confirmation', 'affected', 'contact_required']
  if (saved) keys.push('previous_version')
  check(exact(data, keys) && token(data.confirmation) && data.mode === draft.mode)
  const result = schedule(data, draft.day)
  if (draft.mode === 'restore') check(result.source !== 'date')
  else check(result.source === (draft.day.length === 1 ? 'weekly' : 'date') &&
    result.state === (draft.mode === 'work' ? 'scheduled' : 'rest') && equal(result.slots, draft.slots))
  check(Array.isArray(data.affected) && data.contact_required === (data.affected.length > 0))
  const affected = Array.from(data.affected, (row, i) => {
    check(exact(row, ['kind', 'from', 'to']) && kinds.includes(row.kind) &&
      parseTimestamp(row.from) !== null && parseTimestamp(row.to) !== null && row.from < row.to &&
      (!i || row.from >= data.affected[i - 1].from))
    return Object.freeze({ kind: row.kind, from: row.from, to: row.to })
  })
  return Object.freeze({ ...result, mode: data.mode, affected: Object.freeze(affected), contact_required: data.contact_required })
}

// A new read retires the old editor. The role object is issued and
// rechecked by the shared staff session, including after each request.
export async function readStaffScheduleEdit(role, day) {
  check(arguments.length === 2 && object(role) && validDay(day) && !latest.get(role)?.saving)
  const context = {}
  latest.set(role, context)
  const data = await requestForStaff(role, root + 'edit', { expectedStatus: 200, data: { day } })
  check(latest.get(role) === context && exact(data, ['day', 'source', 'state', 'slots', 'version', 'services']) &&
    Array.isArray(data.services))
  const services = Array.from(data.services, row => {
    check(exact(row, ['id', 'name']) && positiveInt(row.id) && typeof row.name === 'string' && row.name.trim())
    return Object.freeze({ id: row.id, name: row.name })
  })
  const ids = new Set(services.map(row => row.id))
  check(ids.size === services.length)
  const editor = Object.freeze({ ...schedule(data, day), services: Object.freeze(services) })
  Object.assign(context, { editor, version: data.version, ids })
  return editor
}

export async function previewStaffScheduleEdit(role, editor, form) {
  const context = latest.get(role)
  check(arguments.length === 3 && object(editor) && context?.editor === editor && !context.saving)
  const request = {}
  context.request = request
  check(exact(form, ['mode', 'slots']) && ['work', 'rest', 'restore'].includes(form.mode))
  const rows = slots(form.slots, context.ids)
  check(form.mode === 'work' ? rows.length > 0 : !rows.length)
  check(form.mode !== 'restore' || editor.source === 'date')
  const draft = { day: editor.day, version: context.version, mode: form.mode, slots: rows }
  const data = await requestForStaff(role, root + 'preview', { method: 'POST', expectedStatus: 200, data: draft })
  check(latest.get(role) === context && context.request === request && data?.version === draft.version)
  const preview = review(data, draft)
  Object.assign(request, { preview, draft, confirmation: data.confirmation })
  return preview
}

export async function confirmStaffScheduleEdit(role, preview) {
  const context = latest.get(role)
  check(arguments.length === 2 && object(preview) && context?.request?.preview === preview && !context.saving)
  const { draft, confirmation } = context.request
  context.saving = true
  try {
    // A restore keeps its original empty input even if the effective week
    // returned in preview contains working hours.
    const data = await requestForStaff(role, root + 'confirm', {
      method: 'POST', expectedStatus: 200, data: { ...draft, confirmation },
    })
    const receipt = review(data, draft, true)
    check(data.confirmation === confirmation && data.previous_version === draft.version &&
      data.version !== draft.version && equal(preview, receipt))
    return receipt
  } catch (error) {
    if (error?.code || error?.statusCode || error?.stage) throw error
    throw new Error('调班结果未确认，请重新读取排班后核对')
  } finally {
    latest.delete(role)
  }
}
