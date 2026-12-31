import { wechatAppId } from '@/request/http.js'

// 补款支付发出后，拿到确定结果前只能查原单。记录绑定账号、应用、原单和补款单；
// 一张补款单只对应一个付款编号。这里只存布尔值，不存金额、收银参数或登录凭证。
const activePayments = new Set()
// 本机存储写入失败时，本次运行内仍以这里为准。
const overrides = new Map()
const key = ({ owner, number }, segment) =>
  ['peizhen-supplement-check', wechatAppId(), owner, number, segment].join(':')

export function needsPaymentCheck(target, segment) {
  const name = key(target, segment)
  if (overrides.has(name)) return overrides.get(name)
  try {
    return uni.getStorageSync(name) === true
  } catch {
    return true
  }
}

export function requirePaymentCheck(target, segment) {
  const name = key(target, segment)
  try {
    uni.setStorageSync(name, true)
    overrides.delete(name)
  } catch {
    overrides.set(name, true)
  }
}

export function clearPaymentCheck(target, segment) {
  if (!needsPaymentCheck(target, segment)) return
  const name = key(target, segment)
  try {
    uni.removeStorageSync(name)
    overrides.delete(name)
  } catch {
    overrides.set(name, false)
  }
}

// 先落记录再发起支付；返回值在支付流程结束时调用，页面隐藏或重建不影响在途状态。
export function beginSupplementPayment(target, segment) {
  const name = key(target, segment)
  requirePaymentCheck(target, segment)
  activePayments.add(name)
  return () => activePayments.delete(name)
}

export function isSupplementPaymentActive(target, segment) {
  return activePayments.has(key(target, segment))
}
