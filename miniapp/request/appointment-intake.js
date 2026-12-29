import { nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp, postAppointmentAction } from './account-page.js'
import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const inFlight = new Set()
const previews = new WeakMap()
const valuesKeys = ['service_id', 'service_version', 'patient_id', 'patient_version', 'area_id', 'hospital_id',
  'hospital_name', 'address', 'at', 'selected_skill_ids', 'requested_taker_id', 'contact', 'emergency_contact', 'accept_coordination']
const selectionKeys = ['choice', 'use_points', 'coupon_id', 'card_id', 'bucket']
const quoteKeys = ['price_cents', 'discount_cents', 'points', 'available_points', 'offset_cents', 'payable_cents',
  'payment_minutes', 'coupon_name', 'card_name', 'group', 'remaining', 'units', 'activated', 'expires_at']
const receiptKeys = ['number', 'version', 'status', 'payment_status', 'amount_due', 'scheduled_at', 'expires_at']
const orderStates = ['coordinating', 'pending_payment', 'pending_settlement', 'pending_confirmation',
  'scheduled', 'in_service', 'pending_completion', 'completed', 'cancelled']
const paymentStates = ['unpaid', 'paying', 'paid', 'covered', 'closed', 'settling', 'review']

const orderNumber = value => typeof value === 'string' && /^\d{12}$/.test(value)
const validKey = key => typeof key === 'string' && /^[a-zA-Z0-9_-]{1,64}$/.test(key)
const confirmation = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)
const text = (value, limit) => nonEmptyText(value) && !value.includes('\0') && Array.from(value.trim()).length <= limit
const hasOwn = (item, key) => Object.prototype.hasOwnProperty.call(item, key)
const optionalTime = value => value === null || parseTimestamp(value) !== null

function requireValid(valid) {
  if (!valid) throw new Error('请重新核对预约资料和结算选择')
}

function fields(record, keys, strict = false) {
  requireValid(record && typeof record === 'object' && !Array.isArray(record))
  if (strict) requireValid(Object.keys(record).length === keys.length)
  const result = {}
  for (const key of keys) {
    requireValid(hasOwn(record, key))
    result[key] = record[key]
  }
  return result
}

function checkedList(raw, project) {
  requireValid(Array.isArray(raw))
  const list = []
  for (let i = 0; i < raw.length; i++) {
    requireValid(hasOwn(raw, i))
    list.push(project(raw[i]))
  }
  return list
}

function contact(input) {
  const person = fields(input, ['name', 'phone'], true)
  requireValid(text(person.name, 100) && text(person.phone, 30))
  const digits = person.phone.replace(/\D/g, '')
  requireValid(/^\+?\d[\d ()-]*\d$/.test(person.phone.trim()) && digits.length >= 5 && digits.length <= 15)
  return person
}

function booking(input) {
  const { owner, key, values, duplicate } = fields(input, ['owner', 'key', 'values', 'duplicate'], true)
  requireValid(nonEmptyText(owner) && validKey(key))
  const row = fields(values, valuesKeys, true)
  requireValid(positiveInt(row.service_id) && positiveInt(row.patient_id) && positiveInt(row.area_id) &&
    nonNegativeInt(row.service_version) && nonNegativeInt(row.patient_version) && typeof row.accept_coordination === 'boolean')
  requireValid(row.requested_taker_id === null || positiveInt(row.requested_taker_id))
  requireValid([row.hospital_id, row.hospital_name, row.address].filter(item => item !== null).length === 1)
  if (row.hospital_id !== null) requireValid(positiveInt(row.hospital_id))
  if (row.hospital_name !== null) requireValid(text(row.hospital_name, 100))
  if (row.address !== null) requireValid(text(row.address, 500) && row.at !== null)
  if (row.at !== null) requireValid(parseTimestamp(row.at) !== null && row.at.endsWith(':00.000Z'))
  row.contact = contact(row.contact)
  if (row.emergency_contact !== null) row.emergency_contact = contact(row.emergency_contact)
  row.selected_skill_ids = checkedList(row.selected_skill_ids, id => {
    requireValid(positiveInt(id))
    return id
  })
  requireValid(new Set(row.selected_skill_ids).size === row.selected_skill_ids.length)
  const prior = duplicate === null ? null : fields(duplicate, ['key', 'confirmation'], true)
  if (prior) requireValid(validKey(prior.key) && prior.key !== key && confirmation(prior.confirmation))
  return { owner, body: { key, values: row, duplicate: prior } }
}

function choice(input, strict = false) {
  const result = fields(input, selectionKeys, strict)
  const { choice, use_points, coupon_id, card_id, bucket } = result
  requireValid(typeof use_points === 'boolean' && ['none', 'member', 'coupon', 'card'].includes(choice))
  requireValid(choice === 'coupon' ? positiveInt(coupon_id) : coupon_id === null)
  if (choice === 'card') requireValid(positiveInt(card_id) && nonEmptyText(bucket) && !bucket.includes('\0') && !use_points)
  else requireValid(card_id === null && bucket === null)
  return result
}

function price(input, selection) {
  const q = fields(input, quoteKeys)
  const { price_cents, discount_cents, points, offset_cents, payable_cents, available_points, payment_minutes } = q
  requireValid([price_cents, discount_cents, points, offset_cents, payable_cents].every(nonNegativeInt))
  requireValid(available_points === null || (nonNegativeInt(available_points) && available_points >= points))
  requireValid((points > 0) === selection.use_points && optionalTime(q.expires_at))
  requireValid(payable_cents > 0 ? positiveInt(payment_minutes) : payment_minutes === null)
  if (selection.choice === 'card') {
    requireValid(discount_cents === 0 && points === 0 && offset_cents === 0 && payable_cents === 0 &&
      q.coupon_name === null && nonEmptyText(q.card_name) && nonEmptyText(q.group) &&
      q.units === 1 && positiveInt(q.remaining) && typeof q.activated === 'boolean')
  } else {
    requireValid(price_cents - discount_cents - offset_cents === payable_cents &&
      [q.card_name, q.group, q.remaining, q.units, q.activated].every(value => value === null))
    requireValid(selection.choice === 'coupon' ? nonEmptyText(q.coupon_name) && q.expires_at !== null :
      q.coupon_name === null && q.expires_at === null)
  }
  return Object.freeze(q)
}

function option(input, card) {
  const entry = fields(input, ['selection', 'quote', 'error'])
  const selection = choice(entry.selection)
  requireValid((selection.choice === 'card') === card)
  if (entry.error === null) return { selection, quote: price(entry.quote, selection), error: null }
  requireValid(nonEmptyText(entry.error) && entry.quote === null)
  return { selection, quote: null, error: entry.error }
}

function duplicateWarning(input, key) {
  const warning = fields(input, ['duplicates', 'duplicate_confirmation'])
  const seen = new Set()
  const duplicates = checkedList(warning.duplicates, item => {
    const row = fields(item, ['number', 'version'])
    requireValid(orderNumber(row.number) && !seen.has(row.number) && nonNegativeInt(row.version))
    seen.add(row.number)
    return row
  })
  requireValid(duplicates.length && confirmation(warning.duplicate_confirmation))
  return { duplicates, duplicate: { key, confirmation: warning.duplicate_confirmation } }
}

function verifyBuyer(owner) {
  if (demoMode || !isSessionAppCurrent() || configurationStatus.value !== 'ready' ||
      !signedIn.value || owner !== profile.value?.user_no) throw new Error('请重新核对当前账号和预约资料')
}

// One outstanding operation per submission key. The caller must explicitly
// choose a new key for an additional appointment after a duplicate warning.
async function send({ owner, body }, path, project) {
  verifyBuyer(owner)
  const key = body.key
  if (inFlight.has(key)) throw new Error('该次预约正在处理，请稍候')
  inFlight.add(key)
  const renewal = unverifiedRenewals.value
  let warning
  try {
    const result = await requestForUser(path, {
      method: 'POST', data: body, expectedStatus: 200,
      onConflict: data => {
        if (data?.code === 'duplicate_appointment') warning = duplicateWarning(data, key)
      },
    }, owner)
    verifyBuyer(owner)
    requireValid(renewal === unverifiedRenewals.value)
    return project(result)
  } catch (error) {
    if (warning && error?.statusCode === 409 && error.code === 'duplicate_appointment') {
      verifyBuyer(owner)
      requireValid(renewal === unverifiedRenewals.value)
      const conflict = new Error('预约时间重叠，请查看原单并确认是否另约')
      throw Object.assign(conflict, { statusCode: 409, code: error.code }, warning)
    }
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error(path === 'appointments' ? '提交结果未确认，请先查看原预约' : '预约试算未确认，请重新核对')
  } finally {
    inFlight.delete(key)
  }
}

export async function readAppointmentOptions(input) {
  requireValid(arguments.length === 1)
  const draft = booking(input)
  return send(draft, 'appointments/options', result => {
    const { coordinating, cash, cards } = fields(result, ['coordinating', 'cash', 'cards'])
    requireValid(coordinating === draft.body.values.accept_coordination)
    const options = { coordinating, cash: checkedList(cash, item => option(item, false)), cards: checkedList(cards, item => option(item, true)) }
    if (coordinating) requireValid(!cash.length && !cards.length)
    return options
  })
}

export async function previewAppointment(input, selection) {
  requireValid(arguments.length === 2)
  const draft = booking(input)
  const coordinating = draft.body.values.accept_coordination
  if (coordinating) requireValid(selection === null)
  const selected = coordinating ? null : choice(selection, true)
  draft.body.selection = selected
  return send(draft, 'appointments/preview', result => {
    const row = fields(result, ['coordinating', 'selection', 'quote', 'confirmation'])
    requireValid(row.coordinating === coordinating && confirmation(row.confirmation))
    if (coordinating) requireValid(row.selection === null && row.quote === null)
    else {
      const offered = choice(row.selection)
      requireValid(selectionKeys.every(key => offered[key] === selected[key]))
      row.selection = Object.freeze(offered)
      row.quote = price(row.quote, offered)
    }
    // Keep the preview tied to the exact in-memory draft, never to local storage.
    const preview = Object.freeze(row)
    previews.set(preview, { input: JSON.stringify(draft), renewal: unverifiedRenewals.value })
    return preview
  })
}

function receipt(result, preview) {
  const row = fields(result, receiptKeys)
  requireValid(orderNumber(row.number) && nonNegativeInt(row.version) && orderStates.includes(row.status) &&
    paymentStates.includes(row.payment_status) && (row.amount_due === null || nonNegativeInt(row.amount_due)) &&
    optionalTime(row.scheduled_at) && optionalTime(row.expires_at))
  // A same-key lookup can return an order which has since advanced.
  if (row.status === 'coordinating') requireValid(preview.coordinating && row.amount_due === null && row.expires_at === null)
  if (row.status === 'pending_settlement') requireValid(row.payment_status === 'settling' && row.amount_due === 0 && row.expires_at === null)
  if (row.status === 'pending_payment') requireValid(positiveInt(row.amount_due) && row.expires_at !== null)
  if (!preview.coordinating) requireValid(row.amount_due === preview.quote.payable_cents)
  return row
}

export async function submitAppointment(input, preview) {
  requireValid(arguments.length === 2)
  const draft = booking(input)
  const proof = previews.get(preview)
  requireValid(proof && proof.renewal === unverifiedRenewals.value)
  draft.body.selection = preview.selection
  requireValid(proof.input === JSON.stringify(draft))
  draft.body.confirmation = preview.confirmation
  return send(draft, 'appointments', result => receipt(result, preview))
}

// Coordination has its own confirmation step on an existing order. A booking
// preview cannot be reused here, even if both quotes are identical.
const coordinatedPreviews = new WeakMap()

export async function readCoordinationOptions(target) {
  requireValid(arguments.length === 1)
  return postAppointmentAction(target, 'coordination/checkout/options', {}, (result, version) => {
    const row = fields(result, ['number', 'version', 'cash', 'cards'])
    requireValid(row.version === version)
    row.cash = checkedList(row.cash, item => option(item, false))
    row.cards = checkedList(row.cards, item => option(item, true))
    return row
  })
}

export async function previewCoordinationCheckout(target, selection) {
  requireValid(arguments.length === 2)
  const selected = choice(selection, true)
  const owner = target?.owner
  return postAppointmentAction(target, 'coordination/checkout/preview', { selection: selected }, (result, version) => {
    const row = fields(result, ['number', 'version', 'selection', 'quote', 'confirmation'])
    const offered = choice(row.selection)
    requireValid(row.version === version && confirmation(row.confirmation) && selectionKeys.every(key => offered[key] === selected[key]))
    row.selection = Object.freeze(offered)
    row.quote = price(row.quote, offered)
    coordinatedPreviews.set(row, { owner, renewal: unverifiedRenewals.value })
    return Object.freeze(row)
  })
}

export async function confirmCoordinationCheckout(target, preview) {
  const proof = coordinatedPreviews.get(preview)
  requireValid(arguments.length === 2 && proof && proof.owner === target?.owner && proof.renewal === unverifiedRenewals.value &&
    preview.number === target.number && preview.version === target.version)
  coordinatedPreviews.delete(preview)
  const data = { selection: preview.selection, confirmation: preview.confirmation }
  return postAppointmentAction(target, 'coordination/checkout/confirm', data, (result, version) => {
    const row = receipt(result, preview)
    requireValid(row.version > version && row.scheduled_at !== null && (row.amount_due === 0 ?
      row.status === 'pending_settlement' : row.status === 'pending_payment' && row.payment_status === 'unpaid'))
    return row
  })
}
