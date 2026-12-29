import { nonEmptyText, positiveInt, nonNegativeInt } from './account-page.js'
import { currentBuyerRole, demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

// Only the exact offer shown by this flow may be confirmed. Do not expose the
// opaque credential to templates, persistent storage, or legacy membership APIs.
let quotes = new WeakMap()
let inFlight = false

function verify(owner, renewal) {
  if (demoMode || !signedIn.value || !isSessionAppCurrent() || configurationStatus.value !== 'ready' ||
      !nonEmptyText(owner) || owner !== profile.value?.user_no || renewal !== unverifiedRenewals.value) {
    throw new Error('请重新核对账号和会员等级')
  }
}

async function post(owner, renewal, path, data, project) {
  verify(owner, renewal)
  if (inFlight) throw new Error('会员购买正在处理，请稍候')
  inFlight = true
  quotes = new WeakMap()
  try {
    const result = await requestForUser(path, { method: 'POST', data, expectedStatus: 200 }, owner)
    verify(owner, renewal)
    return project(result)
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('会员办理结果未确认，请查看会员购买记录')
  } finally {
    inFlight = false
  }
}

function fields(value, names) {
  return value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === names.length && names.every(key => Object.prototype.hasOwnProperty.call(value, key))
}

export async function quoteMembershipFee(owner, target) {
  if (arguments.length !== 2 || typeof target !== 'string' || !/^[A-Za-z0-9_.-]{1,100}$/.test(target)) {
    throw new Error('请选择有效的会员等级')
  }
  const renewal = unverifiedRenewals.value
  return post(owner, renewal, 'membership_purchases/quote', { target }, result => {
    const offer = result?.offer
    if (!fields(result, ['offer', 'confirmation']) || !fields(offer, ['target', 'title', 'mode', 'price', 'credit', 'due']) ||
        offer.target !== target || !nonEmptyText(offer.title) || !['difference', 'full'].includes(offer.mode) ||
        !positiveInt(offer.price) || !nonNegativeInt(offer.credit) || !nonNegativeInt(offer.due) ||
        offer.price - offer.credit !== offer.due || (offer.mode === 'full' && offer.credit !== 0) ||
        typeof result.confirmation !== 'string' || !/^[!-~]{1,8192}$/.test(result.confirmation)) {
      throw new Error('会员报价未获确认，请重新核对')
    }
    const display = Object.freeze({ ...offer })
    quotes.set(display, { owner, renewal, role: currentBuyerRole(), confirmation: result.confirmation })
    return display
  })
}

export async function confirmMembershipFee(offer) {
  const proof = quotes.get(offer)
  if (arguments.length !== 1 || !proof || proof.role !== currentBuyerRole()) throw new Error('请先重新核对会员报价')
  const { owner, renewal, confirmation } = proof
  return post(owner, renewal, 'membership_purchases', { confirmation }, row => {
    if (!fields(row, ['id', 'number', 'title', 'state', 'price', 'credit', 'due']) ||
        !positiveInt(row.id) || typeof row.number !== 'string' || !/^[0-9]{12}$/.test(row.number) ||
        row.title !== offer.title || row.price !== offer.price || row.credit !== offer.credit || row.due !== offer.due ||
        row.state !== (offer.due === 0 ? 'active' : 'created')) {
      throw new Error('购买结果未确认，请先查看会员购买记录')
    }
    return { ...row }
  })
}
