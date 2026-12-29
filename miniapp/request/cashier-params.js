import { positiveInt } from './account-page.js'

export function cashierParams(row) {
  if (!row || typeof row !== 'object' || Array.isArray(row)) return null
  const { timeStamp, nonceStr, package: prepay, signType, paySign } = row
  if (![timeStamp, nonceStr, prepay, signType, paySign].every(value => typeof value === 'string') ||
      !/^[1-9][0-9]{0,15}$/.test(timeStamp) || !positiveInt(Number(timeStamp)) ||
      !/^[a-f0-9]{32}$/.test(nonceStr) || !/^prepay_id=[A-Za-z0-9_-]{1,128}$/.test(prepay)) return null
  if (signType === 'RSA' ? !/^[A-Za-z0-9+/]{342}==$/.test(paySign) :
      signType !== 'HMAC-SHA256' || !/^[A-F0-9]{64}$/.test(paySign)) return null
  return { timeStamp, nonceStr, package: prepay, signType, paySign }
}
