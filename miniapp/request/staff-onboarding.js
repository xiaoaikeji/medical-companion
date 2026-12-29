import { currentBuyerRole, demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const path = 'staff/application'
const opened = new WeakMap()
const documents = new WeakMap()
const pending = new Set()
const rules = ['review_required', 'proof_required', 'expiry_required']
const positive = value => Number.isSafeInteger(value) && value > 0
const record = value => value && typeof value === 'object' && !Array.isArray(value)
const fields = (value, names) => record(value) && Object.keys(value).every(key => names.includes(key))
const text = value => typeof value === 'string' && value.trim() && !/[\x00-\x1f\x7f]/.test(value)
const digest = value => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)
const release = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(value)
const unique = values => new Set(values).size === values.length

function check(condition) {
  if (!condition) throw new Error('请重新核对本人申请、协议和材料要求')
}

function time(value) {
  check(typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}(?:\d{3})?Z$/.test(value))
  const stamp = value.slice(0, 23) + 'Z'
  const ms = Date.parse(stamp)
  check(Number.isFinite(ms) && new Date(ms).toISOString() === stamp)
  return value
}

function account() {
  const owner = profile.value?.user_no
  check(!demoMode && isSessionAppCurrent() && signedIn.value && configurationStatus.value === 'ready' && text(owner))
  return { owner, epoch: unverifiedRenewals.value, role: currentBuyerRole() }
}

function verify(previous) {
  const now = account()
  check(previous && previous.owner === now.owner && previous.epoch === now.epoch && previous.role === now.role)
}

function catalog(raw) {
  check(record(raw) && raw.can_apply === (raw.entry === 'open'))
  const { entry, can_apply, agreement_version, revision, max_photos } = raw
  if (!can_apply) {
    check(['closed', 'existing', 'archived', 'agreement_unavailable', 'catalog_unavailable'].includes(entry))
    return Object.freeze({ entry, can_apply })
  }
  check(release(agreement_version) && digest(revision) && positive(max_photos) && max_photos <= 5 &&
    Array.isArray(raw.skills) && raw.skills.length && Array.isArray(raw.areas) && raw.areas.length)
  const areas = Array.from(raw.areas, item => {
    check(record(item) && positive(item.id) && text(item.name) && Array.isArray(item.ancestors))
    const ancestors = Array.from(item.ancestors)
    check(unique(ancestors) && ancestors.every(id => positive(id) && id !== item.id))
    return Object.freeze({ id: item.id, name: item.name, ancestors: Object.freeze(ancestors) })
  })
  const index = new Map(areas.map(area => [area.id, area]))
  check(index.size === areas.length && areas.every(area => area.ancestors.every((id, i) => {
    const chain = index.get(id)?.ancestors
    return chain?.length === i && chain.every((ancestor, j) => ancestor === area.ancestors[j])
  })))
  const skills = Array.from(raw.skills, item => {
    check(record(item) && positive(item.id) && text(item.name) && [1, 2].includes(item.kind) &&
      record(item.requirements) && rules.every(key => typeof item.requirements[key] === 'boolean'))
    const requirements = Object.freeze(Object.fromEntries(rules.map(key => [key, item.requirements[key]])))
    return Object.freeze({ id: item.id, name: item.name, kind: item.kind, requirements })
  })
  check(unique(skills.map(skill => skill.id)))
  return Object.freeze({ entry, can_apply, agreement_version, revision, max_photos,
    areas: Object.freeze(areas), skills: Object.freeze(skills) })
}

export async function readStaffOnboardingOptions() {
  check(arguments.length === 0)
  const owner = account()
  const result = await requestForUser(path + '/options', { expectedStatus: 200 }, owner.owner)
  verify(owner)
  const page = catalog(result)
  if (page.can_apply) opened.set(page, owner)
  return page
}

function document(raw) {
  check(record(raw) && release(raw.version) && typeof raw.body === 'string' && raw.body.trim() &&
    !/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(raw.body))
  return { version: raw.version, published_at: time(raw.published_at), body: raw.body }
}

export async function readStaffOnboardingAgreement(page) {
  check(arguments.length === 1 && opened.has(page))
  const owner = opened.get(page)
  verify(owner)
  const raw = await requestForUser(path + '/agreement?revision=' + page.revision, { expectedStatus: 200 }, owner.owner)
  verify(opened.get(page))
  const current = Object.freeze(document(raw))
  check(current.version === page.agreement_version && raw.revision === page.revision && digest(raw.confirmation))
  // The read receipt never enters a serializable page model or local storage.
  documents.set(current, { page, confirmation: raw.confirmation })
  return current
}

export async function readAcceptedStaffAgreement() {
  check(arguments.length === 0)
  const owner = account()
  const raw = await requestForUser(path + '/agreement', { expectedStatus: 200 }, owner.owner)
  verify(owner)
  return Object.freeze({ ...document(raw), agreed_at: time(raw.agreed_at) })
}

function file(value) {
  return text(value) && value === value.trim() && /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/(?!\/))/.test(value) &&
    !/[\\?#]|%(?:2e|2f|5c)/i.test(value) && !value.split('/').includes('..')
}

function prepare(page, proof, form) {
  check(fields(form, ['agree', 'name', 'phone', 'area_id', 'area_ids', 'skills']) && form.agree === true &&
    text(form.name) && Array.from(form.name.trim()).length <= 100 &&
    text(form.phone) && form.phone.trim().length <= 30 && /^\+?\d[\d ()-]*\d$/.test(form.phone.trim()) &&
    page.areas.some(area => area.id === form.area_id) && Array.isArray(form.area_ids) &&
    Array.isArray(form.skills) && form.skills.length && form.skills.length <= page.skills.length)
  const area_ids = Array.from(form.area_ids)
  check(unique(area_ids) && area_ids.every(id => page.areas.some(area => area.id === id && area.ancestors.includes(form.area_id))))
  const filePaths = []
  const skills = Array.from(form.skills, choice => {
    check(fields(choice, ['skill_id', 'expires_at', 'filePaths']))
    const option = page.skills.find(skill => skill.id === choice.skill_id)
    check(option && (!('filePaths' in choice) || Array.isArray(choice.filePaths)))
    const photos = Array.from(choice.filePaths || [])
    check(photos.length <= page.max_photos && photos.every(file) && (!option.requirements.proof_required || photos.length))
    const row = { skill_id: option.id, photo_count: photos.length }
    if ('expires_at' in choice || option.requirements.expiry_required) {
      row.expires_at = time(choice.expires_at)
      check(row.expires_at.endsWith(':00.000Z') && Date.parse(row.expires_at) > Date.now())
    }
    filePaths.push(...photos)
    return row
  })
  check(unique(skills.map(skill => skill.skill_id)))
  const data = { revision: page.revision, confirmation: proof.confirmation, agree: true,
    agreement_version: page.agreement_version, name: form.name.trim(), phone: form.phone.trim(),
    area_id: form.area_id, area_ids, skills }
  const options = { method: 'POST', expectedStatus: 201, data }
  if (filePaths.length) {
    options.data = { payload: JSON.stringify(data) }
    options.upload = { name: 'photos[]', filePaths }
  }
  return options
}

export async function submitStaffApplication(page, agreement, form) {
  const proof = documents.get(agreement)
  check(arguments.length === 3 && opened.has(page) && proof?.page === page)
  const owner = opened.get(page)
  verify(owner)
  check(!pending.has(owner.owner))
  const options = prepare(page, proof, form)
  pending.add(owner.owner)
  opened.delete(page)
  documents.delete(agreement)
  try {
    const raw = await requestForUser(path, options, owner.owner)
    verify(owner)
    check(record(raw) && raw.status === 0 && raw.entry === 'existing' && raw.can_enter === false &&
      raw.agreement_version === page.agreement_version)
    // A newly bound pending person changes the server's role revision. The
    // caller refreshes the buyer role before reading existing progress.
    return Object.freeze({ entry: raw.entry, status: 0, can_enter: false,
      agreement_version: raw.agreement_version, applied_at: time(raw.applied_at) })
  } catch (error) {
    if (error?.statusCode || error?.code || error?.stage) throw error
    throw new Error('申请结果未确认，请先重读本人申请')
  } finally {
    pending.delete(owner.owner)
  }
}
