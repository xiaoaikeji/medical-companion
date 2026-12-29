import { nonEmptyText, nonNegativeInt, positiveInt, parseTimestamp, readAccountPage } from './account-page.js'
import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const snapshots = new WeakMap()
const used = new WeakSet()
const pending = new Set()

function check(ok) {
  if (!ok) throw new Error('请重新读取家庭档案后核对')
}

function account(owner, renewal = unverifiedRenewals.value) {
  check(!demoMode && isSessionAppCurrent() && configurationStatus.value === 'ready' && signedIn.value &&
    nonEmptyText(owner) && owner === profile.value?.user_no && renewal === unverifiedRenewals.value)
}

function active(directory, id) {
  account(directory?.owner)
  check(positiveInt(id) && Array.isArray(directory.items))
  const row = directory.items.find(item => item.id === id)
  check(row && nonNegativeInt(row.version))
  return row
}

function remember(row, owner, renewal, scope) {
  account(owner, renewal)
  snapshots.set(row, { owner, renewal, scope })
  return Object.freeze(row)
}

function verified(row, scope) {
  const proof = snapshots.get(row)
  check(proof && proof.scope === scope)
  account(proof.owner, proof.renewal)
  return proof.owner
}

export async function readArchivedPatients(beforeId = null) {
  const owner = profile.value?.user_no, renewal = unverifiedRenewals.value
  account(owner, renewal)
  check(arguments.length <= 1)
  const page = await readAccountPage('patients/archived', '已删除档案', beforeId, raw => {
    const { id, version, name, relationship, archived_at } = raw
    check(nonNegativeInt(version) && nonEmptyText(name) && (relationship === null || nonEmptyText(relationship)) &&
      parseTimestamp(archived_at) !== null)
    return remember({ id, version, name, relationship, archived_at }, owner, renewal, 'archived')
  })
  account(owner, renewal)
  return page
}

// One attempt per displayed record, including network errors. Re-read before
// another attempt and never send the local account number or a whole record.
async function submit(row, owner, action, data, project) {
  const { id, version } = row, renewal = unverifiedRenewals.value
  account(owner, renewal)
  check(!used.has(row) && !pending.has(id))
  used.add(row)
  pending.add(id)
  try {
    const result = await requestForUser('patients/' + id + '/' + action, {
      method: 'POST', data: { ...data, version }, expectedStatus: 200,
    }, owner)
    account(owner, renewal)
    check(result?.id === id && nonNegativeInt(result.version))
    if (project) return project(result)
    check(result.version > version)
    return { id, version: result.version }
  } catch (error) {
    if (error?.statusCode || error?.code || error?.stage) throw error
    throw new Error('办理结果未确认，请先重新读取档案')
  } finally {
    pending.delete(id)
  }
}

export async function archivePatient(directory, id, reason) {
  check(arguments.length === 3 && ['unused', 'duplicate', 'mistake'].includes(reason))
  const row = active(directory, id)
  return submit(row, directory.owner, 'archive', { reason })
}

export async function restorePatient(directory, archived, reason, replaceSelf) {
  const owner = verified(archived, 'archived')
  check(arguments.length <= 4 && ['needed', 'mistake'].includes(reason) && directory?.owner === owner &&
    positiveInt(directory.limit) && Array.isArray(directory.items) && !directory.items.some(p => p.id === archived.id))
  if (directory.items.length >= directory.limit) throw new Error('已达家庭档案上限，请先管理已有档案')
  const data = { reason }
  if (replaceSelf !== undefined) {
    const old = directory.items.find(row => row.relation === '本人')
    check(archived.relationship === '本人' && positiveInt(old?.id) && nonNegativeInt(old.version) &&
      Array.isArray(replaceSelf) && replaceSelf.length === 2 && old.id === replaceSelf[0] && old.version === replaceSelf[1])
    data.replace_self = [old.id, old.version]
  }
  return submit(archived, owner, 'restore', data)
}

function documentStatus(raw) {
  const { id, version, saved } = raw
  check(positiveInt(id) && nonNegativeInt(version) && Array.isArray(saved) && saved.length <= 2 &&
    new Set(saved).size === saved.length && Array.from(saved).every(type => type === 1 || type === 2))
  return { id, version, saved: Object.freeze([...saved]) }
}

export async function readPatientDocuments(directory, id) {
  check(arguments.length === 2)
  const row = active(directory, id)
  const { owner } = directory, renewal = unverifiedRenewals.value
  const raw = await requestForUser('patients/' + id + '/documents', { expectedStatus: 200 }, owner)
  check(raw?.id === id && raw.version === row.version && active(directory, id).version === row.version)
  return remember(documentStatus(raw), owner, renewal, 'documents')
}

export async function savePatientDocument(record, type, value) {
  const owner = verified(record, 'documents')
  check(arguments.length === 3 && (type === 1 || type === 2))
  const saved = record.saved.includes(type)
  check(value === null ? saved : nonEmptyText(value) && Array.from(value).length <= 32 && !/[\u0000-\u001f\u007f-\u009f]/.test(value))
  const field = type === 1 ? 'id_number' : 'insurance_number'
  return submit(record, owner, 'documents', { [field]: value }, raw => {
    const result = documentStatus(raw)
    const changed = !saved || value === null
    check(result.version >= record.version && (!changed || result.version > record.version) &&
      result.saved.includes(type) === (value !== null) && result.saved.includes(3 - type) === record.saved.includes(3 - type))
    return result
  })
}
