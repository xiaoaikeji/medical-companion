import { nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp, readAccountItem } from './account-page.js'
import { asBuyer, currentBuyerRole, demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const durationDays = value => positiveInt(value) && value <= 99999
const pending = new Set()

function check(condition) {
  if (!condition) throw new Error('请重新核对地区、套餐和抵扣选择')
}

function projectGroup(group, names) {
  check(record(group))
  const { title, units, duration_minutes } = group
  check(nonEmptyText(title) && !names.has(title) && positiveInt(units) &&
    (duration_minutes === null || positiveInt(duration_minutes)) &&
    Array.isArray(group.services) && group.services.length)
  names.add(title)
  const ids = new Set()
  const services = Array.from(group.services, service => {
    check(record(service))
    const { id, name, duration_minutes: minutes, price_cents } = service
    check(positiveInt(id) && !ids.has(id) && nonEmptyText(name) && positiveInt(minutes) &&
      (duration_minutes === null || duration_minutes === minutes) && positiveInt(price_cents))
    ids.add(id)
    return { id, name, duration_minutes: minutes, price_cents }
  })
  // All services in a group draw from the same units. Never sum per service.
  return { title, units, duration_minutes, services }
}

function projectOffer(row) {
  check(record(row))
  const { id, version, name, price_cents, activation, days, activate_days, gift } = row
  check(positiveInt(id) && nonNegativeInt(version) && nonEmptyText(name) && positiveInt(price_cents) &&
    durationDays(days) && typeof gift === 'boolean' && Array.isArray(row.groups) && row.groups.length)
  if (activation === 'purchase') check(activate_days === null && !gift)
  else check(activation === 'first' && (activate_days === null || durationDays(activate_days)))
  const names = new Set()
  const groups = Array.from(row.groups, group => projectGroup(group, names))
  return { id, version, name, price_cents, activation, days, activate_days, gift, groups }
}

export async function readPassOffers(areaId, beforeId = null) {
  check(arguments.length <= 2 && positiveInt(areaId) && (beforeId === null || positiveInt(beforeId)))
  const cursor = beforeId === null ? '' : '&before_id=' + beforeId
  return readAccountItem('pass_offers?area_id=' + areaId + cursor, '可售套餐', page => {
    check(page.area_id === areaId && Array.isArray(page.items) && page.items.length <= 20)
    let last = beforeId
    const items = Array.from(page.items, row => {
      const item = projectOffer(row)
      check(last === null || item.id < last)
      last = item.id
      return item
    })
    check(page.next_before_id === null || (items.length === 20 && page.next_before_id === last))
    return { area_id: areaId, items, next_before_id: page.next_before_id }
  })
}

export async function quotePassOffer(target, selection) {
  check(arguments.length === 2)
  return checkedQuote(target, selection)
}

// A zero-due quote alone never issues a card. Keep the confirmation and
// request key out of the display model and bind them to this login.
const previews = new WeakMap()

export async function previewPassCover(role, target, selection, key) {
  check(arguments.length === 4 && role && role === currentBuyerRole() && typeof key === 'string' &&
    /^[a-zA-Z0-9_-]{1,64}$/.test(key))
  return asBuyer(role, () => checkedQuote(target, selection, { role, key }))
}

async function checkedQuote(target, selection, cover) {
  check(record(target) && record(selection) &&
    Object.keys(selection).every(key => ['use_points', 'coupon_id'].includes(key)))
  const { owner, area_id } = target
  const offer = projectOffer(target.offer)
  const { use_points } = selection
  const couponId = Object.prototype.hasOwnProperty.call(selection, 'coupon_id') ? selection.coupon_id : null
  check(positiveInt(area_id) && typeof use_points === 'boolean' &&
    (!Object.prototype.hasOwnProperty.call(selection, 'coupon_id') || positiveInt(couponId)))
  const data = { area_id, version: offer.version, use_points }
  if (couponId !== null) data.coupon_id = couponId
  const renewal = unverifiedRenewals.value
  function verify() {
    check(!demoMode && isSessionAppCurrent() && configurationStatus.value === 'ready' && signedIn.value &&
      nonEmptyText(owner) && owner === profile.value?.user_no && renewal === unverifiedRenewals.value &&
      target.owner === owner && target.area_id === area_id && selection.use_points === use_points &&
      selection.coupon_id === data.coupon_id && JSON.stringify(projectOffer(target.offer)) === JSON.stringify(offer))
  }

  verify()
  check(!pending.has(offer.id))
  pending.add(offer.id)
  try {
    if (cover) data.key = cover.key
    const endpoint = cover ? '/cover/preview' : '/quote'
    const row = await requestForUser('pass_offers/' + offer.id + endpoint, {
      method: 'POST', data, expectedStatus: 200,
    }, owner)
    verify()
    check(record(row) && row.area_id === area_id && row.coupon_id === couponId)
    const current = projectOffer(row.offer)
    check(JSON.stringify(current) === JSON.stringify(offer))
    const { discount_cents, points, offset_cents, due_cents } = row
    check([discount_cents, points, offset_cents, due_cents].every(nonNegativeInt) &&
      (couponId !== null || discount_cents === 0) && (use_points || points === 0) &&
      (points === 0) === (offset_cents === 0) && offer.price_cents - discount_cents - offset_cents === due_cents)
    const quote = { area_id, offer: current, coupon_id: couponId, discount_cents, points, offset_cents, due_cents }
    if (cover) {
      check(due_cents === 0 && typeof row.confirmation === 'string' && /^[a-f0-9]{64}$/.test(row.confirmation))
      const snapshot = JSON.stringify(quote)
      const verifyPreview = () => {
        verify()
        check(cover.role === currentBuyerRole() && JSON.stringify(quote) === snapshot)
      }
      previews.set(quote, { verifyPreview, owner, data: { ...data, confirmation: row.confirmation } })
    }
    return quote
  } finally {
    pending.delete(offer.id)
  }
}

export async function confirmPassCover(role, quote, confirmed) {
  const original = previews.get(quote)
  check(arguments.length === 3 && confirmed === true && role && role === currentBuyerRole() && original)
  original.verifyPreview()
  const offerId = quote.offer.id
  check(!pending.has(offerId))
  pending.add(offerId)
  // An interrupted commit can already have succeeded. Read the original
  // purchase before another attempt instead of replaying on a new login.
  previews.delete(quote)
  try {
    const row = await asBuyer(role, requestForUser, 'pass_offers/' + offerId + '/cover', {
      method: 'POST', expectedStatus: 200, data: { ...original.data, confirmed: true },
    }, original.owner)
    original.verifyPreview()
    check(record(row))
    const { id, number, offer_id, card_id, version, status, due_cents, paid_cents, covered_at } = row
    check(positiveInt(id) && positiveInt(card_id) && offer_id === offerId && nonNegativeInt(version) &&
      typeof number === 'string' && /^\d{12}$/.test(number) && status === 'covered' &&
      Object.is(due_cents, 0) && Object.is(paid_cents, 0) && parseTimestamp(covered_at) !== null)
    return { id, number, offer_id, card_id, version, status, due_cents, paid_cents, covered_at }
  } finally {
    pending.delete(offerId)
  }
}
