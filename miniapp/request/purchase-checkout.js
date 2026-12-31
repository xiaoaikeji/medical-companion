import { requestWechatPayment } from '../utils/wechat-pay.js'
import { cashierParams } from './cashier-params.js'
import { queryMembershipPayment, queryPassPayment } from './purchase-payments.js'
import { profile, demoMode, unverifiedRenewals, signedIn, isSessionAppCurrent, currentBuyerRole, asBuyer, requestForUser } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { positiveInt, parseTimestamp, nonEmptyText } from './account-page.js'

const TARGET_KEYS = ['owner', 'id', 'number', 'due']
const CHECKOUT_KEYS = ['id', 'number', 'state', 'due', 'expires_at', 'payment_params']
const PAYMENT_PARAM_KEYS = ['timeStamp', 'nonceStr', 'package', 'signType', 'paySign']
const QUERY_KEYS = ['id', 'number', 'due', 'state', 'retry_allowed']
const processing = new Set()

const MEMBERSHIP = {
  path: 'membership_purchases',
  number: /^[0-9]{12}$/,
  state: 'paying',
  query: queryMembershipPayment,
}
const PASS = {
  path: 'pass_purchases',
  number: /^[A-Za-z0-9._-]{1,96}$/,
  state: 'reserved',
  query: queryPassPayment,
}

function fields(row, keys) {
  return row !== null && typeof row === 'object' && !Array.isArray(row) &&
    Object.keys(row).length === keys.length &&
    keys.every(key => Object.prototype.hasOwnProperty.call(row, key))
}

async function run(type, role, target) {
  if (!fields(target, TARGET_KEYS)) throw new Error('请核对原购买记录')
  const { owner, id, number, due } = target
  const renewal = unverifiedRenewals.value
  if (!nonEmptyText(owner) || !positiveInt(id) || typeof number !== 'string' || !type.number.test(number) || !positiveInt(due)) {
    throw new Error('请核对原购买记录和应付金额')
  }

  function verify() {
    if (demoMode || !signedIn.value || !isSessionAppCurrent() || configurationStatus.value !== 'ready' ||
        role === null || role === undefined || currentBuyerRole() !== role ||
        profile.value?.user_no !== owner || unverifiedRenewals.value !== renewal ||
        !fields(target, TARGET_KEYS) || target.owner !== owner || target.id !== id ||
        target.number !== number || target.due !== due) {
      throw new Error('付款状态已变化，请先刷新原购买记录')
    }
  }

  verify()
  const lockKey = type.path + '/' + id
  if (processing.has(lockKey)) throw new Error('正在处理该笔付款，请稍候')
  processing.add(lockKey)
  try {
    let row
    try {
      row = await asBuyer(role, requestForUser, type.path + '/' + id + '/payment/checkout', {
        method: 'POST', data: { number }, expectedStatus: 200,
      }, owner)
    } catch (error) {
      if (error?.statusCode || error?.code || error?.stage) throw error
      throw new Error('付款发起未确认，请稍后核对原购买记录')
    }

    verify()
    if (!fields(row, CHECKOUT_KEYS) || row.id !== id || row.number !== number ||
        row.state !== type.state || row.due !== due) {
      throw new Error('预支付结果待核实，请先查看原购买记录')
    }
    const expiresMs = parseTimestamp(row.expires_at)
    if (expiresMs === null || expiresMs <= Date.now()) {
      throw new Error('预支付结果已过期，请刷新原购买记录')
    }
    if (!fields(row.payment_params, PAYMENT_PARAM_KEYS)) {
      throw new Error('预支付参数异常，请刷新原购买记录')
    }
    const safeParams = cashierParams(row.payment_params)
    if (!safeParams || !fields(safeParams, PAYMENT_PARAM_KEYS) || Number(safeParams.timeStamp) * 1000 >= expiresMs) {
      throw new Error('预支付参数异常，请刷新原购买记录')
    }

    verify()
    return await requestWechatPayment(number, safeParams, async () => {
      verify()
      const payment = await asBuyer(role, type.query, { owner, id, number })
      verify()
      if (!fields(payment, QUERY_KEYS) || payment.id !== id || payment.number !== number || payment.due !== due) {
        throw new Error('付款状态未确认，请稍后查看原购买记录')
      }
      return payment
    })
  } finally {
    processing.delete(lockKey)
  }
}

export async function payMembershipPurchase(role, target) {
  if (arguments.length !== 2) throw new Error('请核对原购买记录')
  return run(MEMBERSHIP, role, target)
}

export async function payPassPurchase(role, target) {
  if (arguments.length !== 2) throw new Error('请核对原购买记录')
  return run(PASS, role, target)
}
