import { requestCancellationCheck, signedIn, demoMode, profile, isSessionAppCurrent, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { nonNegativeInt, positiveInt, parseTimestamp, nonEmptyText } from './account-page.js'

const benefits = ['coupons', 'held_coupons', 'points', 'available_points', 'held_points', 'cards', 'remaining_units', 'paid_memberships']
const funds = ['pending_cents', 'paused_cents', 'review_count', 'balance_cents', 'available_cents', 'frozen_cents',
  'withdrawal_cents', 'recovery_cents', 'minimum_cents']
const levels = {
  review: ['request_review', 'request_unknown', 'order_review', 'payment_review', 'refund_review',
    'purchase_review', 'paid_membership', 'remaining_pass', 'negative_points', 'benefits_unknown',
    'commission_paused', 'commission_review', 'low_balance', 'recovery_due', 'funds_unknown', 'unknown'],
  pending: ['request_pending', 'buyer_orders', 'staff_orders', 'refund_pending', 'case_pending',
    'compensation_pending', 'purchase_pending', 'pass_held', 'coupon_held', 'points_held',
    'commission_pending', 'balance', 'frozen', 'withdrawal_pending'],
  needs_waiver: ['positive_points', 'free_coupons'],
}
const withNumbers = ['buyer_orders', 'order_review', 'payment_review', 'refund_review', 'refund_pending', 'case_pending']
const reasons = { none: null, pending: 'pending', review: 'review', rejected: 'rejected', done: 'status_mismatch', unknown: 'unknown' }
const number = value => typeof value === 'string' && /^\d{12}$/.test(value)
const has = (row, keys) => !!row && typeof row === 'object' && !Array.isArray(row) &&
  keys.every(key => Object.prototype.hasOwnProperty.call(row, key))

function verify(ok) {
  if (!ok) throw new Error('注销事项暂时无法核实，请刷新后重试')
}

// An application can have ended while the account is still active.
function progress(row) {
  verify(has(row, ['account_status', 'request_status', 'number', 'requested_at', 'reason_code', 'can_submit']))
  const { account_status, request_status, requested_at, reason_code } = row
  verify(account_status === 'active' && row.can_submit === false && typeof request_status === 'string' &&
    Object.prototype.hasOwnProperty.call(reasons, request_status) && reason_code === reasons[request_status])
  if (request_status === 'none' || request_status === 'unknown') {
    verify(row.number === null && requested_at === null)
  } else {
    verify(number(row.number) && parseTimestamp(requested_at) !== null)
  }
  return { account_status, request_status, number: row.number, requested_at, reason_code, can_submit: false }
}

function amounts(row, fields, unresolved) {
  verify(has(row, fields))
  const out = {}
  for (const key of fields) {
    const n = row[key]
    verify((n === null && unresolved) || nonNegativeInt(n) || (key === 'points' && Number.isSafeInteger(n) && n < 0))
    out[key] = n
  }
  return out
}

function summary(row) {
  verify(has(row, ['progress', 'issues', 'screen', 'benefits', 'funds']) && Array.isArray(row.issues))
  const state = progress(row.progress)
  const seen = new Set()
  const issues = Array.from(row.issues, item => {
    verify(has(item, ['code', 'level', 'count', 'numbers']))
    const { code, level, count, numbers } = item
    verify(typeof level === 'string' && Object.prototype.hasOwnProperty.call(levels, level) &&
      levels[level].includes(code) && !seen.has(code) && positiveInt(count))
    seen.add(code)
    verify(Array.isArray(numbers) && numbers.length <= Math.min(count, 20) &&
      (!numbers.length || withNumbers.includes(code)) && new Set(numbers).size === numbers.length &&
      Array.from(numbers).every(number))
    return { code, level, count, numbers: Array.from(numbers) }
  })
  const request = { pending: 'request_pending', review: 'request_review', unknown: 'request_unknown', done: 'request_unknown' }
  for (const code of ['request_pending', 'request_review', 'request_unknown']) {
    verify(seen.has(code) === (request[state.request_status] === code))
  }
  const screen = Object.keys(levels).find(level => issues.some(item => item.level === level)) || 'none_seen'
  verify(row.screen === screen)
  return { progress: state, screen, issues, benefits: amounts(row.benefits, benefits, seen.has('benefits_unknown')),
    funds: amounts(row.funds, funds, seen.has('funds_unknown')) }
}

export async function readAccountCancellationProgress(role) {
  verify(arguments.length === 1)
  previews.delete(role)
  return progress(await requestCancellationCheck(role, 'progress'))
}

export async function readAccountCancellationCheck(role) {
  verify(arguments.length === 1)
  previews.delete(role)
  return summary(await requestCancellationCheck(role, 'check'))
}

// The comparison digest belongs to one live role and never enters the display
// data. Checking the list does not apply for closure or surrender anything.
const previews = new WeakMap()
const pending = new WeakSet()

function context(role) {
  const owner = profile.value?.user_no
  const renewal = unverifiedRenewals.value
  const version = role?.role_version
  const name = role?.role
  verify(['user', 'staff'].includes(name) && typeof version === 'string' && /^[0-9a-f]{64}$/.test(version))
  const check = () => verify(!demoMode && isSessionAppCurrent() && configurationStatus.value === 'ready' &&
    signedIn.value && nonEmptyText(owner) && owner === profile.value?.user_no &&
    renewal === unverifiedRenewals.value && role.role === name && role.role_version === version)
  check()
  return check
}

function freeCoupons(rows, count) {
  if (rows === null) return null
  verify(Array.isArray(rows) && rows.length === count)
  let previous = 0
  return Array.from(rows, row => {
    verify(has(row, ['id', 'name', 'minimum', 'discount', 'scope', 'points', 'status', 'starts_at', 'expires_at']))
    const { id, name, minimum, discount, scope, points, status, starts_at, expires_at } = row
    const start = parseTimestamp(starts_at)
    const end = parseTimestamp(expires_at)
    verify(positiveInt(id) && id > previous && nonEmptyText(name) && nonNegativeInt(minimum) && positiveInt(discount) &&
      ['all', 'category', 'items', 'plans'].includes(scope) && typeof points === 'boolean' &&
      ['available', 'future'].includes(status) && start !== null && end !== null && start < end)
    previous = id
    return { id, name, minimum, discount, scope, points, status, starts_at, expires_at }
  })
}

function checkFreeOnly(check, coupons) {
  const balance = check.benefits
  const count = code => check.issues.find(item => item.code === code)?.count || 0
  verify(Array.isArray(coupons) && nonNegativeInt(balance.available_points) && balance.points === balance.available_points &&
    count('free_coupons') === coupons.length && count('positive_points') === (balance.available_points > 0 ? 1 : 0) &&
    ['held_coupons', 'held_points', 'cards', 'remaining_units', 'paid_memberships'].every(k => balance[k] === 0) &&
    funds.every(k => k === 'minimum_cents' ? nonNegativeInt(check.funds[k]) : check.funds[k] === 0))
}

function projectPreview(row, checked) {
  verify(has(row, ['check', 'free_coupons', 'next_step', 'confirmation', 'selection_checked', 'submitted', 'waived', 'can_withdraw']) &&
    row.selection_checked === checked && row.submitted === false && row.waived === false && row.can_withdraw === false)
  const check = summary(row.check)
  const coupons = freeCoupons(row.free_coupons, check.benefits.coupons)
  const step = row.next_step
  const status = check.progress.request_status
  if (checked || step === 'review_benefits') {
    verify(['none', 'rejected'].includes(status) && check.screen === 'needs_waiver' &&
      step === (checked ? 'unavailable' : 'review_benefits'))
    checkFreeOnly(check, coupons)
  } else if (['pending', 'review'].includes(status)) {
    verify(step === 'progress')
  } else if (step !== 'support') {
    verify(['none', 'rejected'].includes(status) && coupons !== null)
    if (step === 'unavailable') {
      verify(check.screen === 'none_seen')
      checkFreeOnly(check, coupons)
    } else {
      verify(step === 'resolve' && check.screen === 'pending')
    }
  }
  verify(step === 'review_benefits'
    ? typeof row.confirmation === 'string' && /^[a-f0-9]{64}$/.test(row.confirmation)
    : row.confirmation === null)
  return { check, next_step: step, free_coupons: coupons, selection_checked: checked,
    submitted: false, waived: false, can_withdraw: false }
}

export async function previewAccountCancellation(role) {
  verify(arguments.length === 1 && !pending.has(role))
  const current = context(role)
  const entry = { current }
  previews.set(role, entry)
  pending.add(role)
  try {
    const raw = await requestCancellationCheck(role, 'preview', {})
    current()
    verify(previews.get(role) === entry)
    const result = projectPreview(raw, false)
    if (result.next_step === 'review_benefits') {
      entry.display = result
      entry.snapshot = JSON.stringify(result)
      entry.confirmation = raw.confirmation
    }
    return result
  } finally {
    if (!entry.display) previews.delete(role)
    pending.delete(role)
  }
}

function listFor(display, selection) {
  verify(has(selection, ['coupon_ids', 'points']) && Object.keys(selection).length === 2)
  const { coupon_ids, points } = selection
  verify(nonNegativeInt(points) && points === display.check.benefits.available_points &&
    Array.isArray(coupon_ids) && coupon_ids.length === display.free_coupons.length)
  const ids = Array.from(coupon_ids)
  verify(ids.every((id, index) => id === display.free_coupons[index].id))
  return { coupon_ids: ids, points }
}

export async function confirmAccountCancellationBenefits(role, display, selection) {
  const entry = previews.get(role)
  verify(arguments.length === 3 && entry && entry.display === display && !pending.has(role))
  const verifyDisplay = () => {
    entry.current()
    verify(JSON.stringify(display) === entry.snapshot)
    return listFor(display, selection)
  }
  const data = { ...verifyDisplay(), confirmation: entry.confirmation }
  // Retire this comparison before sending. A new read also invalidates it.
  entry.display = null
  pending.add(role)
  try {
    const raw = await requestCancellationCheck(role, 'benefits/confirm', data)
    verifyDisplay()
    verify(previews.get(role) === entry)
    const result = projectPreview(raw, true)
    verify(JSON.stringify(result.check) === JSON.stringify(display.check) &&
      JSON.stringify(result.free_coupons) === JSON.stringify(display.free_coupons))
    return result
  } finally {
    previews.delete(role)
    pending.delete(role)
  }
}
