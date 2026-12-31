import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { nonEmptyText, positiveInt, nonNegativeInt } from './account-page.js'

const membership = {
  path: 'membership_purchases', number: /^[0-9]{12}$/,
  states: ['created', 'paying', 'active', 'closed', 'ended', 'reconcile'],
  retryStates: ['created', 'paying'],
}
const pass = {
  path: 'pass_purchases', number: /^[A-Za-z0-9._-]{1,96}$/,
  states: ['reserved', 'paid', 'closed', 'retired', 'refunded', 'reconcile'],
  retryStates: ['reserved'],
}
const pending = new Set()

function fields(row, keys) {
  return row !== null && typeof row === 'object' && !Array.isArray(row) && Object.keys(row).length === keys.length &&
    keys.every(key => Object.prototype.hasOwnProperty.call(row, key))
}

function verify(owner, renewal) {
  if (demoMode || !isSessionAppCurrent() || !signedIn.value || configurationStatus.value !== 'ready' ||
      !nonEmptyText(owner) || profile.value?.user_no !== owner || unverifiedRenewals.value !== renewal) {
    throw new Error('请用原购买账号重新核对')
  }
}

// Query only. Never accept channel parameters, attempt collection or replay
// an uncertain result. Keep the first call synchronous for asBuyer.
async function query(type, target) {
  if (!fields(target, ['owner', 'id', 'number'])) throw new Error('请核对原购买记录')
  const { owner, id, number } = target
  const revision = unverifiedRenewals.value
  verify(owner, revision)
  if (!positiveInt(id) || typeof number !== 'string' || !type.number.test(number)) throw new Error('请核对原购买记录')
  const path = type.path + '/' + id + '/payment/query'
  if (pending.has(path)) throw new Error('正在核对原购买记录')
  pending.add(path)
  try {
    const row = await requestForUser(path, { method: 'POST', data: { number }, expectedStatus: 200 }, owner)
    verify(owner, revision)
    if (!fields(row, ['id', 'number', 'due', 'state', 'retry_allowed']) || row.id !== id || row.number !== number ||
        !nonNegativeInt(row.due) || !type.states.includes(row.state) || typeof row.retry_allowed !== 'boolean' ||
        (row.retry_allowed && (!type.retryStates.includes(row.state) || row.due === 0)) ||
        (type === membership && ['created', 'paying'].includes(row.state) && row.due === 0)) {
      throw new Error('购买记录待核实')
    }
    return Object.freeze({ id, number, due: row.due, state: row.state, retry_allowed: row.retry_allowed })
  } catch (error) {
    if (error?.statusCode || error?.code || error?.stage) throw error
    throw new Error('付款状态未确认，请稍后查看原购买记录')
  } finally {
    pending.delete(path)
  }
}

export async function queryMembershipPayment(target) {
  if (arguments.length !== 1) throw new Error('请核对原购买记录')
  return query(membership, target)
}

export async function queryPassPayment(target) {
  if (arguments.length !== 1) throw new Error('请核对原购买记录')
  return query(pass, target)
}
