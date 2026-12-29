import { nonNegativeInt, parseTimestamp, positiveInt, postAppointmentAction } from './account-page.js'
import { isSessionAppCurrent, profile, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { requestWechatPayment } from '../utils/wechat-pay.js'

const processing = new Set()
const orderStates = new Set([
  'coordinating', 'pending_payment', 'pending_settlement', 'pending_confirmation',
  'scheduled', 'in_service', 'pending_completion', 'completed', 'cancelled',
])
const businessNumber = value => typeof value === 'string' && /^[0-9]{12}$/.test(value)

function cashierParams(row) {
  if (!row || typeof row !== 'object' || Array.isArray(row)) return null
  const { timeStamp, nonceStr, package: prepay, signType, paySign } = row
  if (![timeStamp, nonceStr, prepay, signType, paySign].every(value => typeof value === 'string') ||
      !/^[1-9][0-9]{0,15}$/.test(timeStamp) || !positiveInt(Number(timeStamp)) ||
      !/^[a-f0-9]{32}$/.test(nonceStr) || !/^prepay_id=[A-Za-z0-9_-]{1,128}$/.test(prepay)) return null
  if (signType === 'RSA' ? !/^[A-Za-z0-9+/]{342}==$/.test(paySign) :
      signType !== 'HMAC-SHA256' || !/^[A-F0-9]{64}$/.test(paySign)) return null
  return { timeStamp, nonceStr, package: prepay, signType, paySign }
}

function receipt(row) {
  const { number, segment_number, version, status, payment_status, amount_due, paid, paid_at, expires_at,
    review, extension_review } = row
  if (!orderStates.has(status) || !['unpaid', 'paying', 'paid', 'closed', 'review'].includes(payment_status) ||
      review !== (payment_status === 'review') || typeof extension_review !== 'boolean' ||
      (extension_review && segment_number === null) ||
      (paid_at !== null && parseTimestamp(paid_at) === null)) return null
  if (payment_status === 'review') {
    if (paid_at === null ? paid !== null : paid !== amount_due) return null
  } else if (payment_status === 'paid') {
    if (paid !== amount_due || paid_at === null) return null
  } else if (paid_at !== null || (payment_status === 'paying' ? paid !== null : paid !== 0)) return null
  return { number, segment_number, version, status, payment_status, amount_due, paid, paid_at, expires_at,
    review, extension_review }
}

// The amount is the buyer's last displayed amount, never a payment instruction.
// Only the bound order version goes to the server. Hold the guard across the
// cashier as well as both requests, even on cancellation or an ambiguous result.
async function run(target, segment, openCashier) {
  const { owner, number, version, amount_due } = target ?? {}
  const renewal = unverifiedRenewals.value
  if (!businessNumber(number) || (segment !== null && (!businessNumber(segment) || segment === number)) ||
      !positiveInt(amount_due) || !nonNegativeInt(version)) throw new Error('请核对付款订单和应付金额')
  if (processing.has(number)) throw new Error('正在核对付款，请稍候')
  const path = (segment === null ? '' : 'supplements/' + segment + '/') + 'payment/'
  function request(action, current, project) {
    return postAppointmentAction({ owner, number, version: current }, path + action, {}, row =>
      row.segment_number === segment && row.amount_due === amount_due &&
      parseTimestamp(row.expires_at) !== null && project(row))
  }
  function verify() {
    if (!signedIn.value || !isSessionAppCurrent() || configurationStatus.value !== 'ready' ||
        renewal !== unverifiedRenewals.value || profile.value?.user_no !== owner ||
        target.owner !== owner || target.number !== number || target.version !== version || target.amount_due !== amount_due) {
      throw new Error('付款信息已变化，请先刷新原预约')
    }
  }
  async function query(current) {
    verify()
    const result = await request('query', current, receipt)
    verify()
    return result
  }
  processing.add(number)
  try {
    if (!openCashier) return await query(version)
    const prepared = await request('checkout', version, row => {
      const params = cashierParams(row.payment_params)
      if (!params || Number(params.timeStamp) * 1000 >= parseTimestamp(row.expires_at)) return null
      return { version: row.version, params }
    })
    verify()
    return await requestWechatPayment(segment ?? number, prepared.params, () => query(prepared.version))
  } finally {
    processing.delete(number)
  }
}

export function payAppointment(target) {
  return run(target, null, true)
}

export function queryAppointmentPayment(target) {
  return run(target, null, false)
}

export function payAppointmentSupplement(target, segmentNumber) {
  return run(target, segmentNumber ?? '', true)
}

export function queryAppointmentSupplementPayment(target, segmentNumber) {
  return run(target, segmentNumber ?? '', false)
}

// Only after the buyer has explicitly confirmed a pending zero-cash order.
// Neither a booking receipt nor the absence of a price implies settlement.
export async function coverAppointment(target) {
  if (arguments.length !== 1 || !businessNumber(target?.number) || !nonNegativeInt(target.amount_due) ||
      target.amount_due !== 0 || target.status !== 'pending_settlement' || target.payment_status !== 'settling' ||
      target.segment_number != null || target.parent_number != null || processing.has(target.number)) {
    throw new Error('请核对待结清的原预约')
  }
  return postAppointmentAction(target, 'payment/cover', {}, (row, before) => {
    const { number, segment_number, version, status, payment_status, amount_due, paid, paid_at, expires_at,
      review, extension_review } = row
    if (segment_number !== null || version <= before || status !== 'pending_confirmation' ||
        payment_status !== 'covered' || !nonNegativeInt(amount_due) || amount_due !== 0 ||
        !nonNegativeInt(paid) || paid !== 0 || paid_at !== null || expires_at !== null ||
        review !== false || extension_review !== false) return null
    return { number, segment_number, version, status, payment_status, amount_due, paid, paid_at, expires_at,
      review, extension_review }
  })
}
