import { nonEmptyText, positiveInt, readAccountItem } from './account-page.js'

const DATE_PATTERN = /^([1-9]\d{3})-(\d{2})-(\d{2})$/
const TIME_PATTERN = /^(\d{2}):(\d{2})$/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function isValidDate(value) {
  if (typeof value !== 'string') return false
  const match = DATE_PATTERN.exec(value)
  if (!match) return false
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  if (month < 1 || month > 12 || day < 1 || day > 31) return false
  const check = new Date(Date.UTC(year, month - 1, day))
  return check.getUTCFullYear() === year && check.getUTCMonth() === month - 1 && check.getUTCDate() === day
}

function parseSlotMinutes(value, allow24) {
  if (typeof value !== 'string') return null
  if (value === '24:00') return allow24 ? 1440 : null
  const match = TIME_PATTERN.exec(value)
  if (!match) return null
  const hours = Number(match[1])
  const minutes = Number(match[2])
  if (hours > 23 || minutes > 59) return null
  return hours * 60 + minutes
}

function projectServiceIds(value) {
  if (value === null) return null
  if (!Array.isArray(value) || value.length === 0) return undefined
  let prev = 0
  const ids = []
  for (let i = 0; i < value.length; i += 1) {
    if (!hasOwn(value, i)) return undefined
    const id = value[i]
    if (!positiveInt(id) || id <= prev) return undefined
    prev = id
    ids.push(id)
  }
  return ids
}

function projectSlots(rawSlots) {
  if (!Array.isArray(rawSlots)) return null
  let prevEnd = 0
  const slots = []
  for (let i = 0; i < rawSlots.length; i += 1) {
    if (!hasOwn(rawSlots, i)) return null
    const slot = rawSlots[i]
    if (!isRecord(slot)) return null
    if (!hasOwn(slot, 'start') || !hasOwn(slot, 'end') || !hasOwn(slot, 'service_ids')) return null
    const startMin = parseSlotMinutes(slot.start, false)
    const endMin = parseSlotMinutes(slot.end, true)
    if (startMin === null || endMin === null || startMin >= endMin || startMin < prevEnd) return null
    const serviceIds = projectServiceIds(slot.service_ids)
    if (serviceIds === undefined) return null
    prevEnd = endMin
    slots.push({ start: slot.start, end: slot.end, service_ids: serviceIds })
  }
  return slots
}

function projectProfile(row) {
  if (!hasOwn(row, 'status') || !hasOwn(row, 'can_enter') || !hasOwn(row, 'nickname')) return null
  const status = row.status
  if (status !== null && (!Number.isSafeInteger(status) || Object.is(status, -0) || status < 0 || status > 4)) {
    return null
  }
  if (status === 1 || status === 4) {
    if (row.can_enter !== true || !nonEmptyText(row.nickname) || Array.from(row.nickname).length > 100) return null
  } else if (row.can_enter !== false || row.nickname !== null) {
    return null
  }
  return { status, can_enter: row.can_enter, nickname: row.nickname }
}

function projectSchedule(row, expectedDate) {
  if (!hasOwn(row, 'date') || !hasOwn(row, 'source') || !hasOwn(row, 'state') || !hasOwn(row, 'slots')) {
    return null
  }
  if (row.date !== expectedDate || !Array.isArray(row.slots)) return null
  const { source, state } = row
  const validEmpty = (source === 'none' && state === 'unset') || ((source === 'weekly' || source === 'date') && state === 'rest')
  const validScheduled = (source === 'weekly' || source === 'date') && state === 'scheduled'
  if (validEmpty) {
    if (row.slots.length !== 0) return null
  } else if (validScheduled) {
    if (row.slots.length === 0) return null
  } else {
    return null
  }
  const slots = projectSlots(row.slots)
  if (!slots) return null
  return { date: row.date, source, state, slots }
}

export async function readStaffProfile() {
  if (arguments.length > 0) throw new Error('不接受额外参数')
  return readAccountItem('staff/profile', '服务人员身份', projectProfile)
}

export async function readStaffSchedule(date) {
  if (arguments.length > 1) throw new Error('不接受额外参数')
  if (!isValidDate(date)) throw new Error('排班日期无效')
  return readAccountItem('staff/schedule?date=' + date, '排班信息', row => projectSchedule(row, date))
}
