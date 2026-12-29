import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { readAccountPage, readAccountItem, positiveInt, nonNegativeInt, nonEmptyText, parseTimestamp } from './account-page.js'

const WITHDRAWAL_NUMBER = /^[0-9]{20}$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const REQUIRED_KEYS = [
  'id', 'version', 'number', 'status', 'amount', 'fee', 'net',
  'channel', 'account', 'created_at', 'paid_at', 'withdrawn_at', 'reason',
]

const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function isValidMaskedAccount(value) {
  if (typeof value !== 'string') return false
  if (value === '••••') return true
  if (!value.startsWith('•••• ')) return false
  const tail = value.slice(5)
  if (CONTROL_CHAR.test(tail)) return false
  const chars = Array.from(tail)
  if (chars.length !== 4) return false
  for (let i = 0; i < chars.length; i += 1) {
    const cp = chars[i].codePointAt(0)
    if (cp >= 0xD800 && cp <= 0xDFFF) return false
  }
  return true
}

function projectWithdrawal(row, expectedNumber) {
  for (let i = 0; i < REQUIRED_KEYS.length; i += 1) {
    if (!hasOwn(row, REQUIRED_KEYS[i])) return null
  }
  if (!positiveInt(row.id) || !nonNegativeInt(row.version)) return null
  if (typeof row.number !== 'string' || !WITHDRAWAL_NUMBER.test(row.number)) return null
  if (expectedNumber !== null && row.number !== expectedNumber) return null
  if (!nonNegativeInt(row.status) || row.status > 6) return null
  if (!positiveInt(row.amount) || !nonNegativeInt(row.fee) || row.fee >= row.amount) return null

  const { status } = row
  if (status === 3 || status === 4 || status === 6) {
    if (row.fee !== 0 || row.net !== null) return null
  } else if (!positiveInt(row.net) || row.net !== row.amount - row.fee) {
    return null
  }

  if (row.channel !== 'wechat' && row.channel !== 'bank') return null
  if (!isValidMaskedAccount(row.account)) return null
  if (parseTimestamp(row.created_at) === null) return null

  if (status === 2) {
    if (parseTimestamp(row.paid_at) === null) return null
  } else if (row.paid_at !== null) {
    return null
  }

  if (status === 6) {
    if (parseTimestamp(row.withdrawn_at) === null) return null
  } else if (row.withdrawn_at !== null) {
    return null
  }

  if (status === 3 || status === 4) {
    if (!nonEmptyText(row.reason)) return null
  } else if (row.reason !== null) {
    return null
  }

  return {
    id: row.id,
    version: row.version,
    number: row.number,
    status,
    amount: row.amount,
    fee: row.fee,
    net: row.net,
    channel: row.channel,
    account: row.account,
    created_at: row.created_at,
    paid_at: row.paid_at,
    withdrawn_at: row.withdrawn_at,
    reason: row.reason,
  }
}

export async function readWithdrawals(beforeId = null) {
  if (arguments.length > 1) throw new Error('不接受额外参数')
  return readAccountPage('withdrawals', '提现记录', beforeId, row => projectWithdrawal(row, null))
}

export async function readWithdrawal(number) {
  if (arguments.length !== 1 || typeof number !== 'string' || !WITHDRAWAL_NUMBER.test(number)) {
    throw new Error('提现单号无效')
  }
  return readAccountItem('withdrawals/' + number, '提现记录', row => projectWithdrawal(row, number))
}

const drafts = new WeakMap()
const pending = new Set()
const isRecord = value => !!value && typeof value === 'object' && !Array.isArray(value)
const channelFields = channel => channel === 'bank' ? ['account', 'name', 'bank'] : channel === 'wechat' ? ['account', 'name'] : null

function projectRules(row) {
  const { available, applied, min_cents, fee_cents, daily_limit } = row
  if (!['available', 'applied', 'min_cents', 'fee_cents', 'daily_limit', 'channels'].every(key => hasOwn(row, key)) ||
      ![available, applied, min_cents, fee_cents, daily_limit].every(nonNegativeInt) || !isRecord(row.channels)) return null
  const channels = {}
  for (const [key, required] of Object.entries(row.channels)) {
    const fields = channelFields(key)
    if (!fields || !Array.isArray(required) || !required.includes('account') ||
        new Set(required).size !== required.length || !Array.from(required).every(name => fields.includes(name))) return null
    channels[key] = required.slice()
  }
  return { available, applied, min_cents, fee_cents, daily_limit, channels }
}

export async function readWithdrawalRules() {
  if (arguments.length) throw new Error('请重新获取提现规则')
  return readAccountItem('withdrawals/rules', '提现规则', projectRules)
}

function requireValid(value) {
  if (!value) throw new Error('请重新核对提现信息')
}

function verify(context) {
  requireValid(context && !demoMode && signedIn.value && isSessionAppCurrent() && configurationStatus.value === 'ready' &&
    nonEmptyText(context.owner) && profile.value?.user_no === context.owner && context.renewal === unverifiedRenewals.value)
}

async function submit(context, path, data, project) {
  verify(context)
  const { owner } = context
  if (pending.has(owner)) throw new Error('提现正在处理，请稍候')
  pending.add(owner)
  try {
    const receipt = await requestForUser(path, { method: 'POST', data, expectedStatus: 200 }, owner)
    verify(context)
    const value = isRecord(receipt) && project(receipt)
    if (value) return value
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
  } finally {
    pending.delete(owner)
  }
  throw new Error('结果未确认，请先核对提现记录')
}

// Keep the unmasked destination and confirmation only for the original
// preview. Never put either into a page URL, the result, or local storage.
export async function previewWithdrawal(details) {
  requireValid(arguments.length === 1 && isRecord(details) &&
    Object.keys(details).length === 5 && ['owner', 'key', 'amount', 'channel', 'account'].every(k => hasOwn(details, k)))
  const { owner, key, amount, channel } = details
  const context = { owner, renewal: unverifiedRenewals.value }
  const fields = channelFields(channel)
  requireValid(typeof key === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(key) && positiveInt(amount) && fields &&
    isRecord(details.account) && hasOwn(details.account, 'account'))
  const account = {}
  for (const [name, value] of Object.entries(details.account)) {
    requireValid(fields.includes(name) && nonEmptyText(value) && value.length <= 1024 && value === value.trim() && !CONTROL_CHAR.test(value))
    account[name] = value
  }
  const chars = Array.from(account.account)
  const masked = chars.length > 4 ? '•••• ' + chars.slice(-4).join('') : '••••'
  return submit(context, 'withdrawals/preview', { amount, key, channel, account: { ...account } }, result => {
    const { fee, net, available, ticket } = result
    if (!['amount', 'fee', 'net', 'channel', 'account', 'available', 'ticket'].every(k => hasOwn(result, k)) ||
        result.channel !== channel || result.amount !== amount || !nonNegativeInt(fee) || !positiveInt(net) ||
        amount - fee !== net || result.account !== masked || !isValidMaskedAccount(masked) ||
        !nonNegativeInt(available) || amount > available || !nonEmptyText(ticket) || ticket.length > 32768) return null
    const preview = Object.freeze({ amount, fee, net, channel, account: masked, available })
    drafts.set(preview, { context, account, ticket })
    return preview
  })
}

export async function confirmWithdrawal(preview) {
  const draft = drafts.get(preview)
  requireValid(arguments.length === 1 && draft)
  drafts.delete(preview)
  const { context, account, ticket } = draft
  return submit(context, 'withdrawals', { ticket, account }, row => {
    const receipt = projectWithdrawal(row, null)
    if (!receipt || receipt.amount !== preview.amount || receipt.channel !== preview.channel || receipt.account !== preview.account ||
        (receipt.net !== null && receipt.fee !== preview.fee)) return null
    return receipt
  })
}

export async function cancelWithdrawal(target) {
  requireValid(arguments.length === 1 && isRecord(target) && Object.keys(target).length === 3 &&
    ['owner', 'number', 'version'].every(k => hasOwn(target, k)))
  const { owner, number, version } = target
  requireValid(typeof number === 'string' && WITHDRAWAL_NUMBER.test(number) && nonNegativeInt(version))
  return submit({ owner, renewal: unverifiedRenewals.value }, 'withdrawals/' + number + '/cancel', { version }, row => {
    const receipt = projectWithdrawal(row, number)
    if (receipt?.status === 6 && receipt.version >= version) return receipt
    return null
  })
}
