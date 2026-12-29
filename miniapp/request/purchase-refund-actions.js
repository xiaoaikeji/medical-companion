import { nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp } from './account-page.js'
import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const membership = { path: 'membership_purchases/', number: /^[0-9]{12}$/, max: 9999999999 }
const pass = { path: 'pass_purchases/', number: /^[A-Za-z0-9._-]{1,96}$/, max: 999999999999 }
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const owns = (row, key) => Object.prototype.hasOwnProperty.call(row, key)
const optionalCents = value => value === null || nonNegativeInt(value)
const processing = new Set()
const proofs = new WeakMap()

function check(condition) {
  if (!condition) throw new Error('请重新核对购买记录和退款申请')
}

function verify({ owner, renewal }) {
  check(!demoMode && isSessionAppCurrent() && configurationStatus.value === 'ready' && signedIn.value &&
    nonEmptyText(owner) && profile.value?.user_no === owner && unverifiedRenewals.value === renewal)
}

function inputFor(type, input) {
  const card = type === pass
  const fields = card ? ['action', 'requested_cents', 'groups'] : ['intent', 'requested_cents']
  check(record(input) && Object.keys(input).every(key => fields.includes(key)))
  const data = {}
  if (owns(input, 'requested_cents')) {
    check(positiveInt(input.requested_cents) && input.requested_cents <= type.max)
    data.requested_cents = input.requested_cents
  }
  if (!card) {
    check(owns(input, 'intent') && ['end', 'retain', 'balance'].includes(input.intent))
    return { ...data, intent: input.intent }
  }
  check(owns(input, 'action') && ['void', 'keep', 'revoke_groups'].includes(input.action))
  data.action = input.action
  check(owns(input, 'groups') === (data.action === 'revoke_groups'))
  if (data.action === 'revoke_groups') {
    check(Array.isArray(input.groups) && input.groups.length > 0)
    const names = new Set()
    data.groups = Array.from(input.groups, group => {
      check(record(group) && Object.keys(group).length === 2 && owns(group, 'title') && owns(group, 'count'))
      const { title, count } = group
      check(nonEmptyText(title) && positiveInt(count) && !names.has(title))
      names.add(title)
      return { title, count }
    })
  }
  return data
}

function amounts(row, card, input) {
  check(record(row))
  const { paid_cents, refunded_cents, reserved_cents, ceiling_cents, requested_cents, suggested_cents, reference_cents } = row
  check([paid_cents, refunded_cents, reserved_cents, ceiling_cents].every(nonNegativeInt) &&
    paid_cents - refunded_cents - reserved_cents === ceiling_cents &&
    requested_cents === (input.requested_cents ?? null) &&
    (suggested_cents === null || (positiveInt(suggested_cents) && suggested_cents <= ceiling_cents)))
  if (card) check(optionalCents(reference_cents))
  if (paid_cents === 0) {
    check(requested_cents === null && suggested_cents === null && (!card || reference_cents === null) &&
      (card ? input.action === 'void' : input.intent === 'end'))
  }
  const cash = { paid_cents, refunded_cents, reserved_cents, ceiling_cents, requested_cents, suggested_cents }
  if (card) cash.reference_cents = reference_cents
  return Object.freeze(cash)
}

function groupSummary(rows, input) {
  check(Array.isArray(rows) && rows.length)
  const choices = new Map((input.groups || []).map(g => [g.title, g.count]))
  const names = new Set()
  const groups = Array.from(rows, row => {
    check(record(row))
    const { title, remaining, count } = row
    check(nonEmptyText(title) && !names.has(title) && nonNegativeInt(remaining) && nonNegativeInt(count) && count <= remaining)
    check(count === (input.action === 'void' ? remaining : (choices.get(title) ?? 0)))
    names.add(title)
    choices.delete(title)
    return Object.freeze({ title, remaining, count })
  })
  check(choices.size === 0)
  return Object.freeze(groups)
}

async function send(proof, preview, data) {
  const { owner, type, id, number } = proof
  verify(proof)
  const path = type.path + id + '/refunds'
  check(!processing.has(path))
  processing.add(path)
  try {
    const row = await requestForUser(path + (preview ? '/preview' : ''), { method: 'POST', data, expectedStatus: 200 }, owner)
    verify(proof)
    check(record(row) && row.id === id && row.number === number)
    return row
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error(preview ? '退款试算未确认，请重新核对' : '申请结果未确认，请先查看退款进度')
  } finally {
    processing.delete(path)
  }
}

async function preview(type, target, input) {
  const { id, number, owner } = target ?? {}
  check(record(target) && positiveInt(id) && typeof number === 'string' && type.number.test(number))
  const data = inputFor(type, input)
  const proof = { type, id, number, owner, renewal: unverifiedRenewals.value }
  const row = await send(proof, true, data)
  verify(proof)
  check(target.owner === owner && target.id === id && target.number === number)
  const { kind, confirmation } = row
  check(typeof confirmation === 'string' && confirmation.length <= 65536 && /^[!-~]+$/.test(confirmation))
  const cash = amounts(row.cash, type === pass, data)
  const display = { id, number, kind, cash }
  if (type === pass) {
    const { used, occupied, expired, action } = row
    check(kind === (cash.paid_cents === 0 ? 'pass_benefit' : 'pass') && action === data.action)
    check([used, occupied, expired].every(value => typeof value === 'boolean'))
    Object.assign(display, { action, used, occupied, expired, groups: groupSummary(row.groups, data) })
  } else {
    check(kind === (cash.paid_cents === 0 ? 'fee_exit' : 'fee') && row.intent === data.intent && typeof row.blocked === 'boolean')
    Object.assign(display, { intent: row.intent, blocked: row.blocked })
  }
  proofs.set(display, { ...proof, confirmation })
  return Object.freeze(display)
}

async function submit(type, display, reason) {
  const proof = proofs.get(display)
  check(proof && proof.type === type && nonEmptyText(reason) && Array.from(reason).length <= 300 && !/(?:[0-9][\s-]*){7}/.test(reason))
  verify(proof)
  proofs.delete(display)
  const row = await send(proof, false, { confirmation: proof.confirmation, reason: reason.trim() })
  verify(proof)
  const { id, number, kind, status, requested_at, requested_cents } = row
  check(kind === display.kind && parseTimestamp(requested_at) !== null && requested_cents === display.cash.requested_cents)
  const { paid_cents, ceiling_cents } = display.cash
  check(status === 'requested' || (status === 'approved' && kind === 'pass' && display.action === 'void' &&
    !display.used && !display.occupied && !display.expired && paid_cents === ceiling_cents &&
    (requested_cents === null || requested_cents === paid_cents)))
  return { id, number, kind, status, requested_at, requested_cents }
}

export function previewMembershipRefund(target, input) {
  return preview(membership, target, input)
}

export function submitMembershipRefund(display, reason) {
  return submit(membership, display, reason)
}

export function previewPassRefund(target, input) {
  return preview(pass, target, input)
}

export function submitPassRefund(display, reason) {
  return submit(pass, display, reason)
}
