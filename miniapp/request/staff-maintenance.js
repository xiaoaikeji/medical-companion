import { requestForStaff } from '../store/session.js'
import { nonNegativeInt, positiveInt, parseTimestamp } from './account-page.js'

const DETAILS = 'staff/maintenance'
const PROJECTS = 'staff/projects'
const rules = ['review_required', 'proof_required', 'expiry_required']
const busy = new Set()
const owns = (row, name) => Object.prototype.hasOwnProperty.call(row, name)
const has = (row, keys) => row !== null && typeof row === 'object' && !Array.isArray(row) && keys.every(key => owns(row, key))
const text = value => typeof value === 'string' && value.trim().length > 0 && !value.includes('\0')
const revision = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)

function check(value) {
  if (!value) throw Object.assign(new Error('请刷新并核对本人资料和项目条件'), { code: 'invalid_staff_maintenance' })
}

function area(row) {
  check(has(row, ['id', 'name']) && positiveInt(row.id) && text(row.name))
  return { id: row.id, name: row.name }
}

function skill(row) {
  check(has(row, ['id', 'name', 'kind', 'status', 'effective', 'enabled', 'can_submit', 'expires_at', 'renewal']))
  const { id, name, kind, status, effective, enabled, can_submit, expires_at, renewal } = row
  check(positiveInt(id) && text(name) && [1, 2].includes(kind) && nonNegativeInt(status) && status <= 3 &&
    [effective, enabled, can_submit].every(value => typeof value === 'boolean') &&
    (!effective || (enabled && status === 1)) && (expires_at === null || parseTimestamp(expires_at) !== null) &&
    (renewal === null || ([1, 3].includes(status) && ['pending', 'approved', 'rejected'].includes(renewal))))
  const result = { id, name, kind, status, effective, enabled, can_submit, expires_at, renewal }
  if (can_submit) {
    const requirements = row.requirements
    check(enabled && [1, 2].includes(status) && renewal !== 'pending' &&
      has(requirements, rules) && rules.every(key => typeof requirements[key] === 'boolean'))
    result.requirements = { review_required: requirements.review_required, proof_required: requirements.proof_required,
      expiry_required: requirements.expiry_required }
  }
  if ((status === 2 || renewal === 'rejected') && owns(row, 'reason')) {
    check(text(row.reason) && !/:\/\/|\/rails\/|[\x00-\x1f\x7f]|(?:\d[ ()-]*){7}|\S+@\S+\.\S+/i.test(row.reason))
    result.reason = row.reason
  }
  return result
}

function maintenance(data) {
  check(has(data, ['revision', 'profile', 'skills']) && revision(data.revision) && Array.isArray(data.skills))
  const row = data.profile
  check(has(row, ['nickname', 'title', 'intro', 'years', 'tags', 'area', 'areas']) && text(row.nickname) &&
    [row.title, row.intro].every(value => value === null || text(value)) && (row.years === null || nonNegativeInt(row.years)) &&
    Array.isArray(row.tags) && Array.from(row.tags).every(text) && Array.isArray(row.areas))
  const profile = { nickname: row.nickname, title: row.title, intro: row.intro, years: row.years,
    tags: [...row.tags], area: area(row.area), areas: Array.from(row.areas, area) }
  const skills = Array.from(data.skills, skill)
  check(new Set([profile.area.id, ...profile.areas.map(value => value.id)]).size === profile.areas.length + 1 &&
    new Set(skills.map(item => item.id)).size === skills.length)
  return { revision: data.revision, profile, skills }
}

function project(row) {
  check(has(row, ['id', 'name', 'state', 'accepting', 'blocked', 'can_change', 'revision']))
  const { id, name, state, accepting, blocked, can_change } = row
  check(positiveInt(id) && text(name) && ['selling', 'closed'].includes(state) && revision(row.revision) &&
    [accepting, blocked, can_change].every(value => typeof value === 'boolean') && !(blocked && can_change))
  return { id, name, state, accepting, blocked, can_change, revision: row.revision }
}

export async function readStaffMaintenance(role) {
  check(arguments.length === 1)
  return maintenance(await requestForStaff(role, DETAILS, { expectedStatus: 200 }))
}

export async function readStaffProjects(role, beforeId = null) {
  check(arguments.length <= 2 && (beforeId === null || positiveInt(beforeId)))
  const options = { expectedStatus: 200 }
  if (beforeId !== null) options.data = { before_id: beforeId }
  const page = await requestForStaff(role, PROJECTS, options)
  check(has(page, ['items', 'next_before_id']) && Array.isArray(page.items) && page.items.length <= 20)
  let previous = beforeId
  const items = Array.from(page.items, row => {
    const item = project(row)
    check(previous === null || item.id < previous)
    previous = item.id
    return item
  })
  check(page.next_before_id === null || (items.length === 20 && page.next_before_id === previous))
  return { items, next_before_id: page.next_before_id }
}

async function submit(role, path, data, photo, confirm) {
  if (busy.has(role)) throw new Error('正在办理，请稍候')
  busy.add(role)
  try {
    const options = { method: 'POST', expectedStatus: 200, data }
    if (photo) {
      options.upload = { name: 'photo', filePath: photo }
      options.data = { payload: JSON.stringify(data) }
    }
    return confirm(await requestForStaff(role, path, options))
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('提交结果未确认，请先刷新后核对')
  } finally {
    busy.delete(role)
  }
}

// A single protected photo is transported only through uni.uploadFile.
// No filename, attachment ID, reviewer, status or raw credential goes in JSON.
export async function submitStaffSkill(role, input) {
  check(arguments.length === 2 && has(input, ['skill_id', 'revision']) &&
    Object.keys(input).every(key => ['revision', 'skill_id', 'expires_at', 'effective', 'photo'].includes(key)))
  const { skill_id, expires_at } = input
  const effective = owns(input, 'effective') && input.effective
  const photo = owns(input, 'photo') && input.photo
  check(positiveInt(skill_id) && revision(input.revision))
  const data = { revision: input.revision, skill_id }
  if (owns(input, 'expires_at')) {
    check(parseTimestamp(expires_at) !== null && expires_at.endsWith(':00.000Z'))
    data.expires_at = expires_at
  }
  if (owns(input, 'effective')) {
    check(effective === true)
    data.effective = true
  }
  if (owns(input, 'photo')) {
    check(text(photo) && photo.trim() === photo && /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/(?!\/))/.test(photo) &&
      !/[\u0000-\u001f\u007f]/.test(photo) && !photo.split('/').includes('..'))
  }
  return submit(role, DETAILS + '/skills', data, photo, raw => {
    const result = maintenance(raw)
    const item = result.skills.find(entry => entry.id === skill_id)
    check(result.revision !== data.revision && item?.enabled)
    if (effective) check(item.effective && item.status === 1 && [null, 'approved'].includes(item.renewal))
    else check(!item.can_submit && (item.status === 0 || item.renewal === 'pending'))
    return result
  })
}

export async function setStaffProjectPreference(role, input) {
  check(arguments.length === 2 && has(input, ['id', 'revision', 'accepting']) && Object.keys(input).length === 3)
  const { id, accepting } = input
  check(positiveInt(id) && revision(input.revision) && typeof accepting === 'boolean')
  const data = { revision: input.revision, accepting }
  return submit(role, PROJECTS + '/' + id + '/preference', data, null, raw => {
    const result = project(raw)
    check(result.id === id && result.can_change && result.accepting === accepting && result.revision !== data.revision)
    return result
  })
}
