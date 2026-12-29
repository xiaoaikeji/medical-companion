import { nonEmptyText, positiveInt, readAccountItem } from './account-page.js'

const INPUT_KEYS = ['id', 'service_id', 'area_id', 'date', 'hospital_id', 'selected_skill_ids']
const RESPONSE_KEYS = ['id', 'nickname', 'service_id', 'area_id', 'hospital_id', 'date', 'selected_skill_ids', 'duration_minutes', 'ranges']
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

function parseMinuteOfDay(value) {
  if (typeof value !== 'string') return null
  const match = TIME_PATTERN.exec(value)
  if (!match) return null
  const hours = Number(match[1])
  const minutes = Number(match[2])
  if (hours > 23 || minutes > 59) return null
  return hours * 60 + minutes
}

function projectSkillIds(value) {
  if (!Array.isArray(value)) return null
  const seen = new Set()
  const ids = []
  for (let i = 0; i < value.length; i += 1) {
    if (!hasOwn(value, i)) return null
    const id = value[i]
    if (!positiveInt(id) || seen.has(id)) return null
    seen.add(id)
    ids.push(id)
  }
  return ids
}

function sameIds(a, b) {
  if (a.length !== b.length) return false
  for (let i = 0; i < a.length; i += 1) {
    if (a[i] !== b[i]) return false
  }
  return true
}

function projectRanges(raw) {
  if (!Array.isArray(raw)) return null
  let prevLast = -1
  const ranges = []
  for (let i = 0; i < raw.length; i += 1) {
    if (!hasOwn(raw, i)) return null
    const entry = raw[i]
    if (!isRecord(entry) || !hasOwn(entry, 'first') || !hasOwn(entry, 'last')) return null
    const firstMin = parseMinuteOfDay(entry.first)
    const lastMin = parseMinuteOfDay(entry.last)
    if (firstMin === null || lastMin === null || firstMin > lastMin || firstMin <= prevLast) return null
    prevLast = lastMin
    ranges.push({ first: entry.first, last: entry.last })
  }
  return ranges
}

function projectAvailability(row, snap) {
  for (let i = 0; i < RESPONSE_KEYS.length; i += 1) {
    if (!hasOwn(row, RESPONSE_KEYS[i])) return null
  }
  if (row.id !== snap.id || row.service_id !== snap.serviceId || row.area_id !== snap.areaId) return null
  if (row.hospital_id !== snap.hospitalId || row.date !== snap.date) return null
  const selectedSkillIds = projectSkillIds(row.selected_skill_ids)
  if (!selectedSkillIds || !sameIds(selectedSkillIds, snap.selectedSkillIds)) return null
  if (!nonEmptyText(row.nickname) || Array.from(row.nickname).length > 100) return null
  if (!positiveInt(row.duration_minutes)) return null
  const ranges = projectRanges(row.ranges)
  if (!ranges) return null

  return {
    id: row.id,
    nickname: row.nickname,
    service_id: row.service_id,
    area_id: row.area_id,
    hospital_id: row.hospital_id,
    date: row.date,
    selected_skill_ids: selectedSkillIds,
    duration_minutes: row.duration_minutes,
    ranges,
  }
}

export async function readPersonAvailability(input) {
  if (arguments.length !== 1 || !isRecord(input) || Object.keys(input).length !== INPUT_KEYS.length) {
    throw new Error('查询参数无效')
  }
  for (let i = 0; i < INPUT_KEYS.length; i += 1) {
    if (!hasOwn(input, INPUT_KEYS[i])) throw new Error('查询参数无效')
  }
  if (!positiveInt(input.id) || !positiveInt(input.service_id) || !positiveInt(input.area_id)) {
    throw new Error('查询编号无效')
  }
  if (input.hospital_id !== null && !positiveInt(input.hospital_id)) {
    throw new Error('医院编号无效')
  }
  if (!isValidDate(input.date)) throw new Error('查询日期无效')
  const selectedSkillIds = projectSkillIds(input.selected_skill_ids)
  if (!selectedSkillIds) throw new Error('技能参数无效')

  const snap = {
    id: input.id,
    serviceId: input.service_id,
    areaId: input.area_id,
    hospitalId: input.hospital_id,
    date: input.date,
    selectedSkillIds,
  }
  const query = [
    'service_id=' + snap.serviceId,
    'area_id=' + snap.areaId,
    'date=' + snap.date,
  ]
  if (snap.hospitalId !== null) query.push('hospital_id=' + snap.hospitalId)
  if (snap.selectedSkillIds.length > 0) {
    query.push('selected_skill_ids=' + encodeURIComponent(snap.selectedSkillIds.join(',')))
  }
  return readAccountItem('people/' + snap.id + '/availability?' + query.join('&'), '可约时段', row => projectAvailability(row, snap))
}
