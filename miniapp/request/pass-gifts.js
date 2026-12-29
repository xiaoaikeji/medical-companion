import { nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp } from './account-page.js'
import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

// Only the latest, exact display may be submitted. No share or confirmation
// is placed on a renderable object, in a URL, or in device storage.
let proofs = new WeakMap()
let busy = false
const opaque = value => typeof value === 'string' && /^[A-Za-z0-9_-]{32,1024}$/.test(value)
const quantity = value => positiveInt(value) && value <= 2147483647
const days = value => quantity(value) && value <= 99999
const cardPath = id => 'pass_cards/' + id + '/gift'

function check(value) {
  if (!value) throw new Error('请重新核对账号、套餐和赠送状态')
}

function fields(value, names) {
  return value !== null && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === names.length && names.every(key => Object.prototype.hasOwnProperty.call(value, key))
}

function verify({ owner, renewal }) {
  check(!demoMode && signedIn.value && isSessionAppCurrent() && configurationStatus.value === 'ready' &&
    nonEmptyText(owner) && owner === profile.value?.user_no && renewal === unverifiedRenewals.value)
}

function context(owner) {
  const ctx = { owner, renewal: unverifiedRenewals.value }
  verify(ctx)
  return ctx
}

function remember(display, ctx, stage, confirmation, share) {
  check(opaque(confirmation))
  const { owner, renewal } = ctx
  proofs.set(display, { owner, renewal, stage, confirmation, share })
  return Object.freeze(display)
}

function proofFor(display, stage) {
  const proof = proofs.get(display)
  check(!busy && proof?.stage === stage)
  verify(proof)
  if (display.expires_at) check(parseTimestamp(display.expires_at) > Date.now())
  return proof
}

async function post(ctx, path, data, project) {
  verify(ctx)
  check(!busy)
  busy = true
  proofs = new WeakMap()
  try {
    const row = await requestForUser(path, { method: 'POST', data, expectedStatus: 200 }, ctx.owner)
    verify(ctx)
    return project(row)
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('办理结果未确认，请先查看赠送记录或我的套餐')
  } finally {
    busy = false
  }
}

function cardTerms(terms) {
  check(fields(terms, ['name', 'activation', 'activate_by', 'days', 'groups']))
  const { name, activation, activate_by } = terms
  check(nonEmptyText(name) && activation === 'first' && days(terms.days) &&
    (activate_by === null || parseTimestamp(activate_by) !== null) && Array.isArray(terms.groups))
  const titles = new Set()
  const groups = Array.from(terms.groups, group => {
    check(fields(group, ['title', 'units', 'remaining', 'duration_minutes', 'services']))
    const { title, units, remaining, duration_minutes } = group
    check(nonEmptyText(title) && !titles.has(title) && quantity(units) && nonNegativeInt(remaining) &&
      remaining <= units && (duration_minutes === null || quantity(duration_minutes)) &&
      Array.isArray(group.services) && group.services.length)
    titles.add(title)
    const services = Array.from(group.services, service => {
      check(fields(service, ['name', 'duration_minutes']) && nonEmptyText(service.name) &&
        quantity(service.duration_minutes) && (duration_minutes === null || duration_minutes === service.duration_minutes))
      return Object.freeze({ name: service.name, duration_minutes: service.duration_minutes })
    })
    return Object.freeze({ title, units, remaining, duration_minutes, services: Object.freeze(services) })
  })
  check(groups.some(group => group.remaining > 0))
  return Object.freeze({ name, activation, activate_by, days: terms.days, groups: Object.freeze(groups) })
}

function giftState(row, ctx, cardId, expected, purchaseId) {
  const keys = ['id', 'status', 'expires_at', 'share', 'confirmation']
  if (purchaseId) keys.push('purchase_id')
  check(fields(row, keys) && positiveInt(row.id) && (purchaseId ? row.purchase_id === purchaseId : row.id === cardId))
  const { id, status, expires_at, share, confirmation } = row
  check(parseTimestamp(expires_at) !== null && (!expected || status === expected))
  const display = { id, status, expires_at }
  if (purchaseId) display.purchase_id = purchaseId
  if (status === 'pending') {
    check(opaque(share) && share !== confirmation)
    return remember(display, ctx, 'withdraw', confirmation, share)
  }
  check(['claimed', 'revoked', 'expired'].includes(status) && share === null && confirmation === null)
  return Object.freeze(display)
}

function claimed(row) {
  check(fields(row, ['id', 'status']) && positiveInt(row.id) && row.status === 'claimed')
  return Object.freeze({ id: row.id, status: 'claimed' })
}

export async function previewPassGift(target) {
  check(arguments.length === 1 && fields(target, ['owner', 'id']) && positiveInt(target.id))
  const { owner, id } = target
  const ctx = context(owner)
  return post(ctx, cardPath(id) + '/preview', {}, row => {
    check(target.owner === owner && target.id === id && fields(row, ['id', 'terms', 'gift_hours', 'confirmation']) &&
      row.id === id && days(row.gift_hours))
    const terms = cardTerms(row.terms)
    return remember({ id, terms, gift_hours: row.gift_hours }, ctx, 'give', row.confirmation)
  })
}

export async function confirmPassGift(display) {
  check(arguments.length === 1)
  const ctx = proofFor(display, 'give')
  const limit = display.terms.activate_by
  check(limit === null || parseTimestamp(limit) > Date.now())
  return post(ctx, cardPath(display.id), { confirmation: ctx.confirmation }, row => {
    const state = giftState(row, ctx, display.id, 'pending')
    check(limit === null || parseTimestamp(state.expires_at) <= parseTimestamp(limit))
    return state
  })
}

export async function readPassGift(target) {
  check(arguments.length === 1 && fields(target, ['owner', 'id']) && positiveInt(target.id))
  const { owner, id } = target
  const ctx = context(owner)
  return post(ctx, cardPath(id) + '/status', {}, row => {
    check(target.owner === owner && target.id === id)
    return giftState(row, ctx, id)
  })
}

export async function readPurchaseGift(target) {
  check(arguments.length === 1 && fields(target, ['owner', 'purchase_id']) && positiveInt(target.purchase_id))
  const { owner, purchase_id } = target
  const ctx = context(owner)
  return post(ctx, 'pass_purchases/' + purchase_id + '/gift/status', {}, row => {
    check(target.owner === owner && target.purchase_id === purchase_id)
    return giftState(row, ctx, null, null, purchase_id)
  })
}

// Explicit handoff only. This function does not share, copy or navigate.
export function passGiftShare(display) {
  check(arguments.length === 1)
  return proofFor(display, 'withdraw').share
}

export async function withdrawPassGift(display) {
  check(arguments.length === 1)
  const ctx = proofFor(display, 'withdraw')
  return post(ctx, cardPath(display.id) + '/withdraw', { confirmation: ctx.confirmation }, row => {
    const state = giftState(row, ctx, display.id, 'revoked')
    check(state.expires_at === display.expires_at)
    return state
  })
}

export async function previewPassGiftReceipt(target) {
  check(arguments.length === 1 && fields(target, ['owner', 'share']) && opaque(target.share))
  const { owner, share } = target
  const ctx = context(owner)
  return post(ctx, 'pass_gifts/preview', { share }, row => {
    check(target.owner === owner && target.share === share && fields(row, ['terms', 'expires_at', 'confirmation']))
    const terms = cardTerms(row.terms)
    const expires = parseTimestamp(row.expires_at)
    check(expires !== null && (terms.activate_by === null || expires <= parseTimestamp(terms.activate_by)) &&
      row.confirmation !== share)
    return remember({ terms, expires_at: row.expires_at }, ctx, 'receive', row.confirmation, share)
  })
}

export async function receivePassGift(display) {
  check(arguments.length === 1)
  const ctx = proofFor(display, 'receive')
  return post(ctx, 'pass_gifts/receive', { share: ctx.share, confirmation: ctx.confirmation }, claimed)
}

export async function readPassGiftReceipt(target) {
  check(arguments.length === 1 && fields(target, ['owner', 'share']) && opaque(target.share))
  const { owner, share } = target
  const ctx = context(owner)
  return post(ctx, 'pass_gifts/status', { share }, row => {
    check(target.owner === owner && target.share === share)
    return claimed(row)
  })
}
