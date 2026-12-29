import { nonEmptyText, nonNegativeInt, positiveInt, postAppointmentAction, readAccountItem } from './account-page.js'
import { profile, unverifiedRenewals } from '../store/session.js'

const reviews = new WeakMap()
const documentType = value => value === 1 || value === 2

function check(ok) {
  if (!ok) throw new Error('请重新核对原预约、档案和材料清单')
}

function types(raw) {
  check(Array.isArray(raw) && raw.length <= 2 && new Set(raw).size === raw.length && Array.from(raw).every(documentType))
  return Object.freeze([...raw])
}

// Keep the short-lived confirmation in memory only. A copied, edited, stale
// or already submitted review cannot authorize another action.
export async function readAppointmentMaterialReview(number) {
  const owner = profile.value?.user_no, renewal = unverifiedRenewals.value
  check(arguments.length === 1 && typeof number === 'string' && /^\d{12}$/.test(number) && nonEmptyText(owner))
  return readAccountItem('appointments/' + number + '/materials/review', '预约材料', raw => {
    const { version, patient_id, patient_version, can_supply, confirmation } = raw
    check(raw.number === number && nonNegativeInt(version) && positiveInt(patient_id) && nonNegativeInt(patient_version) &&
      typeof can_supply === 'boolean' && nonEmptyText(confirmation) && confirmation.length <= 8192 &&
      /^[A-Za-z0-9_-]+$/.test(confirmation) && owner === profile.value?.user_no && renewal === unverifiedRenewals.value)
    const required = types(raw.required), missing = types(raw.missing), pending = types(raw.pending), authorized = types(raw.authorized)
    check(required.length && [...missing, ...pending, ...authorized].every(type => required.includes(type)) &&
      authorized.every(type => !missing.includes(type) && !pending.includes(type)) && (!can_supply || missing.length))
    let assignee = null
    if (raw.assignee !== null) {
      check(positiveInt(raw.assignee?.id) && nonEmptyText(raw.assignee.nickname) && (pending.length || authorized.length))
      assignee = Object.freeze({ id: raw.assignee.id, nickname: raw.assignee.nickname })
    } else check(!authorized.length)
    const row = Object.freeze({ number, version, patient_id, patient_version, required, missing, pending, authorized, assignee, can_supply })
    reviews.set(row, { confirmation, owner, renewal })
    return row
  })
}

function submit(target, row, type, action, data) {
  const proof = reviews.get(row)
  check(proof && proof.owner === target?.owner && proof.renewal === unverifiedRenewals.value &&
    row.number === target.number && row.version === target.version && documentType(type))
  reviews.delete(row)
  const { patient_id, patient_version } = row
  return postAppointmentAction(target, 'materials/' + action, {
    patient_id, patient_version, confirmation: proof.confirmation, ...data,
  }, (raw, previous) => {
    check(raw.version > previous && raw.patient_id === patient_id && nonNegativeInt(raw.patient_version) && raw.type === type &&
      proof.renewal === unverifiedRenewals.value)
    const receipt = { number: row.number, version: raw.version, patient_id, patient_version: raw.patient_version, type }
    if (action === 'supply') {
      check(raw.patient_version > patient_version && raw.saved === true)
      return { ...receipt, saved: true }
    }
    check(raw.patient_version === patient_version && raw.allowed === data.allow)
    return { ...receipt, allowed: data.allow }
  })
}

export async function supplyAppointmentMaterial(target, review, type, value) {
  check(arguments.length === 4 && reviews.has(review) && review.can_supply && review.missing.includes(type) &&
    nonEmptyText(value) && Array.from(value).length <= 32 && !/[\u0000-\u001f\u007f-\u009f]/.test(value))
  return submit(target, review, type, 'supply', { [type === 1 ? 'id_number' : 'insurance_number']: value })
}

export async function decideAppointmentMaterial(target, review, type, allow) {
  check(arguments.length === 4 && reviews.has(review) && review.assignee && typeof allow === 'boolean')
  check(allow ? review.pending.includes(type) && !review.missing.includes(type) : review.authorized.includes(type))
  return submit(target, review, type, 'consent', { type, allow })
}
