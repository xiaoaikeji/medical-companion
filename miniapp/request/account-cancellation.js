import { requestCancellationCheck } from '../store/session.js'
import { nonNegativeInt, positiveInt, parseTimestamp } from './account-page.js'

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
  return progress(await requestCancellationCheck(role, 'progress'))
}

export async function readAccountCancellationCheck(role) {
  verify(arguments.length === 1)
  return summary(await requestCancellationCheck(role, 'check'))
}
