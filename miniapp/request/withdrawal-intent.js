import { API_ORIGIN, wechatAppId } from './http.js'

// 提现提交前记下幂等意图，页面销毁或回执丢失后仍能找回原键。
// 按后台、应用和本人编号隔离。只存随机键、金额分、渠道和提现单号，账号与姓名不落盘。
const KEY = /^[a-zA-Z0-9_-]{1,128}$/
const NUMBER = /^[0-9]{20}$/
const sending = new Map()
const slotFor = owner => 'peizhen-withdraw-intent:' + API_ORIGIN + ':' + wechatAppId() + ':' + owner

function read(slot) {
  const row = uni.getStorageSync(slot)
  if (!row || !KEY.test(row.key) || !Number.isSafeInteger(row.amount) || row.amount <= 0 ||
      !['wechat', 'bank'].includes(row.channel)) return null
  return {
    key: row.key,
    amount: row.amount,
    channel: row.channel,
    number: NUMBER.test(row.number) ? row.number : '',
    open: row.open !== false,
    release: row.release === true,
    seen: Array.isArray(row.seen) ? row.seen.filter(value => NUMBER.test(value)).slice(0, 20) : [],
  }
}

// 只更新同一个键的记录，迟到回复不能改写后来的意图。
function update(slot, key, change) {
  const row = read(slot)
  if (row?.key !== key) return
  if (change) uni.setStorageSync(slot, { ...row, ...change })
  else uni.removeStorageSync(slot)
}

export function readIntent(owner) {
  return read(slotFor(owner))
}

export function intentSending(owner) {
  return sending.has(slotFor(owner))
}

// 回复在这里结算，原页面已经关闭时也不会丢失。
export function submitIntent(owner, attempt, send) {
  const slot = slotFor(owner)
  const { key, amount, channel, reused, seen } = attempt
  try {
    uni.setStorageSync(slot, { key, amount, channel, number: '', open: true, release: false, seen })
  } catch {
    const error = new Error('本机暂时无法记录提现状态')
    error.code = 'intent_unsaved'
    throw error
  }
  const sent = send()
  sending.set(slot, sent)
  const settle = change => {
    sending.delete(slot)
    // 存储暂时失败时保留原记录，下次仍须核对。
    try { if (change !== undefined) update(slot, key, change) } catch {}
  }
  sent.then(
    receipt => settle({ number: receipt.number }),
    error => {
      if (reused) settle([400, 409, 422].includes(error?.statusCode) ? { release: true } : undefined)
      // 首次提交的参数拒绝是明确失败；其他错误都按结果未知处理。
      else settle([400, 422].includes(error?.statusCode) ? null : undefined)
    },
  )
  return sent
}

// 原键被拒绝时要求重新核对记录，核对后才允许换新键。
export function releaseIntent(owner, key) {
  update(slotFor(owner), key, { open: true, release: true })
}

export function resolveIntent(owner, key) {
  update(slotFor(owner), key, null)
}

// 用户核对最新记录后调用。未能确认对应单号时保留原键，同额同渠道重试不会重复冻结。
export function reconcileIntent(owner, seen) {
  const slot = slotFor(owner)
  const row = read(slot)
  if (!row?.open) return
  update(slot, row.key, row.number || row.release ? null : { open: false, seen: seen.slice(0, 20) })
}
