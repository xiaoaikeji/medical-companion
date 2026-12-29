import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const path = 'staff/application'
const opened = new WeakMap()
const submitting = new Set()
const positive = value => Number.isSafeInteger(value) && value > 0
const record = value => value && typeof value === 'object' && !Array.isArray(value)
const text = value => typeof value === 'string' && value.trim().length > 0 && !value.includes('\0')
const fields = (value, names) => record(value) && Object.keys(value).every(key => names.includes(key))
const requirements = ['review_required', 'proof_required', 'expiry_required']

function check(valid) {
  if (!valid) throw new Error('请重新核对本人入驻申请和材料要求')
}

function instant(value) {
  check(typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value))
  const ms = Date.parse(value)
  check(Number.isFinite(ms) && new Date(ms).toISOString() === value)
  return value
}

function reason(value) {
  if (value == null) return null
  check(text(value) && !/:\/\/|\/rails\/|[\x00-\x1f]|(?:\d[ ()-]*){7}|\S+@\S+\.\S+/i.test(value))
  return value.trim()
}

function ranges(main, ids) {
  check(positive(main) && Array.isArray(ids) && new Set(ids).size === ids.length)
  return Object.freeze(Array.from(ids, id => {
    check(positive(id) && id !== main)
    return id
  }))
}

function projectSkill(entry) {
  check(record(entry))
  const { id, name, kind, status, enabled, can_submit, effective, expires_at, renewal } = entry
  check(positive(id) && text(name) && [1, 2].includes(kind) && [null, 0, 1, 2, 3].includes(status) &&
    typeof enabled === 'boolean' && typeof can_submit === 'boolean' && typeof effective === 'boolean' &&
    (!effective || (enabled && status === 1)) &&
    [null, 'pending', 'approved', 'rejected'].includes(renewal))
  const item = { id, name, kind, status, enabled, can_submit, effective, expires_at: expires_at === null ? null : instant(expires_at), renewal }
  if (status === 2 || renewal === 'rejected') item.reason = reason(entry.reason)
  if (can_submit) {
    check(enabled && [null, 1, 2].includes(status) && renewal !== 'pending')
    const rules = entry.requirements
    check(record(rules) && requirements.every(key => typeof rules[key] === 'boolean'))
    item.requirements = Object.freeze(Object.fromEntries(requirements.map(key => [key, rules[key]])))
  } else check(status !== null)
  return Object.freeze(item)
}

function project(raw) {
  check(record(raw))
  const { status, entry, can_apply, can_enter, can_resubmit } = raw
  check(can_apply === (entry === 'open') && typeof can_resubmit === 'boolean' && can_enter === [1, 4].includes(status))
  const page = { status, can_enter, can_apply, can_resubmit, entry }
  if (entry !== 'existing') {
    check(['archived', 'closed', 'agreement_unavailable', 'catalog_unavailable', 'open'].includes(entry) && status === null && !can_resubmit && !raw.revision)
    return Object.freeze(page)
  }
  check([0, 1, 2, 3, 4].includes(status))
  page.applied_at = raw.applied_at === null ? null : instant(raw.applied_at)
  if (raw.revision !== undefined) {
    check([0, 2].includes(status) && page.applied_at && can_resubmit === (status === 2) &&
      typeof raw.revision === 'string' && /^[0-9a-f]{64}$/.test(raw.revision) && Array.isArray(raw.skills))
    page.revision = raw.revision
    page.area_id = raw.area_id
    page.area_ids = ranges(raw.area_id, raw.area_ids)
    page.skills = Object.freeze(Array.from(raw.skills, projectSkill))
    check(new Set(page.skills.map(skill => skill.id)).size === page.skills.length)
    if (can_resubmit) page.reason = reason(raw.reason)
  } else check(!can_resubmit)
  return Object.freeze(page)
}

function context() {
  const owner = profile.value?.user_no
  check(!demoMode && isSessionAppCurrent() && signedIn.value && configurationStatus.value === 'ready' && text(owner))
  return { owner, epoch: unverifiedRenewals.value }
}

function verify(previous) {
  const current = context()
  check(previous && previous.owner === current.owner && previous.epoch === current.epoch)
}

export async function readStaffApplication() {
  check(arguments.length === 0)
  const account = context()
  const raw = await requestForUser(path, { expectedStatus: 200 }, account.owner)
  verify(account)
  const page = project(raw)
  if (page.revision) opened.set(page, account)
  return page
}

async function write(page, action, data, filePath) {
  const account = opened.get(page)
  verify(account)
  check(!submitting.has(account.owner))
  opened.delete(page)
  submitting.add(account.owner)
  try {
    const body = { revision: page.revision, ...data }
    const options = { method: 'POST', expectedStatus: 200, data: body }
    if (filePath) {
      options.data = { payload: JSON.stringify(body) }
      options.upload = { name: 'photo', filePath }
    }
    const result = await requestForUser(path + '/' + action, options, account.owner)
    verify(account)
    const updated = project(result)
    check(updated.revision && updated.revision !== page.revision && updated.applied_at === page.applied_at)
    if (action === 'resubmit') {
      check(updated.status === 0 && !updated.can_resubmit)
    } else {
      const before = page.skills.find(skill => skill.id === data.skill_id)
      const after = updated.skills.find(skill => skill.id === data.skill_id)
      check(updated.status === page.status && after)
      if (before.status === 1) {
        check(after.status === 1 && after.renewal === (before.requirements.review_required ? 'pending' : 'approved'))
      } else check(after.status === (before.requirements.review_required ? 0 : 1))
    }
    // Each subsequent write starts with a fresh read. Never replay a draft
    // after renewal, conflicting evidence, or an indeterminate upload.
    return updated
  } catch (error) {
    if (error?.statusCode || error?.code || error?.stage) throw error
    throw new Error('申请结果未确认，请先重读本人申请')
  } finally {
    submitting.delete(account.owner)
  }
}

export async function resubmitStaffApplication(page, form) {
  check(arguments.length === 2 && opened.has(page) && page.can_resubmit &&
    fields(form, ['confirm', 'name', 'phone', 'area_id', 'area_ids']) && form.confirm === true)
  const data = { confirm: true }
  if ('name' in form) {
    check(text(form.name) && Array.from(form.name.trim()).length <= 100)
    data.name = form.name.trim()
  }
  if ('phone' in form) {
    check(text(form.phone) && form.phone.trim().length <= 30 && /^\+?\d[\d ()-]*\d$/.test(form.phone.trim()))
    data.phone = form.phone.trim()
  }
  if ('area_id' in form || 'area_ids' in form) {
    data.area_id = form.area_id
    data.area_ids = ranges(form.area_id, form.area_ids)
  }
  return write(page, 'resubmit', data)
}

export async function submitStaffApplicationSkill(page, form) {
  check(arguments.length === 2 && opened.has(page) && fields(form, ['skill_id', 'expires_at', 'filePath']))
  const item = page.skills.find(skill => skill.id === form.skill_id)
  check(item?.can_submit)
  const data = { skill_id: item.id }
  if ('expires_at' in form || item.requirements.expiry_required) {
    data.expires_at = instant(form.expires_at)
    check(data.expires_at.endsWith(':00.000Z'))
  }
  if ('filePath' in form || item.requirements.proof_required) check(text(form.filePath))
  return write(page, 'skill', data, form.filePath)
}
