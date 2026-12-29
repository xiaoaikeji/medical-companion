import { readAccountItem, readAccountPage, nonNegativeInt, positiveInt, parseTimestamp } from './account-page.js'

const ORDER_NUMBER = /^[0-9]{12}$/
const WITHDRAWAL_NUMBER = /^[0-9]{20}$/
const INCOME_KEYS = ['balance', 'frozen', 'available', 'pending', 'paused', 'review_count', 'recovery_due', 'can_apply']
const ENTRY_KEYS = ['id', 'kind', 'amount', 'frozen_change', 'balance', 'frozen_balance', 'order_number', 'withdrawal_number', 'created_at']

const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const safeInt = value => Number.isSafeInteger(value) && !Object.is(value, -0)

function projectIncome(row) {
  for (let i = 0; i < INCOME_KEYS.length; i += 1) {
    if (!hasOwn(row, INCOME_KEYS[i])) return null
  }
  if (!nonNegativeInt(row.balance) || !nonNegativeInt(row.frozen) || !nonNegativeInt(row.available)) return null
  if (!nonNegativeInt(row.pending) || !nonNegativeInt(row.paused) || !nonNegativeInt(row.review_count)) return null
  if (!nonNegativeInt(row.recovery_due)) return null
  const expectedAvailable = row.balance > row.recovery_due ? row.balance - row.recovery_due : 0
  if (row.available !== expectedAvailable || typeof row.can_apply !== 'boolean') return null

  return {
    balance: row.balance,
    frozen: row.frozen,
    available: row.available,
    pending: row.pending,
    paused: row.paused,
    review_count: row.review_count,
    recovery_due: row.recovery_due,
    can_apply: row.can_apply,
  }
}

function projectEntry(row) {
  for (let i = 0; i < ENTRY_KEYS.length; i += 1) {
    if (!hasOwn(row, ENTRY_KEYS[i])) return null
  }
  if (!positiveInt(row.id) || !positiveInt(row.kind) || row.kind > 7) return null
  if (!safeInt(row.amount) || !safeInt(row.frozen_change)) return null
  if (!nonNegativeInt(row.balance) || !nonNegativeInt(row.frozen_balance)) return null
  if (parseTimestamp(row.created_at) === null) return null

  const { kind, amount, frozen_change: frozenChange } = row
  if (kind === 1 || kind === 6 || kind === 7) {
    if (amount <= 0 || frozenChange !== 0) return null
    if (typeof row.order_number !== 'string' || !ORDER_NUMBER.test(row.order_number) || row.withdrawal_number !== null) {
      return null
    }
  } else if (kind === 5) {
    if (amount >= 0 || frozenChange !== 0) return null
    if (typeof row.order_number !== 'string' || !ORDER_NUMBER.test(row.order_number) || row.withdrawal_number !== null) {
      return null
    }
  } else {
    if (row.order_number !== null || typeof row.withdrawal_number !== 'string' || !WITHDRAWAL_NUMBER.test(row.withdrawal_number)) {
      return null
    }
    if (kind === 2 && (amount >= 0 || frozenChange !== -amount)) return null
    if (kind === 3 && (amount <= 0 || frozenChange !== -amount)) return null
    if (kind === 4 && (amount !== 0 || frozenChange >= 0)) return null
  }

  return {
    id: row.id,
    kind,
    amount,
    frozen_change: frozenChange,
    balance: row.balance,
    frozen_balance: row.frozen_balance,
    order_number: row.order_number,
    withdrawal_number: row.withdrawal_number,
    created_at: row.created_at,
  }
}

export async function readIncome() {
  if (arguments.length > 0) throw new Error('不接受额外参数')
  return readAccountItem('income', '我的收入', projectIncome)
}

export async function readIncomeEntries(beforeId = null) {
  if (arguments.length > 1) throw new Error('不接受额外参数')
  return readAccountPage('income/entries', '收支明细', beforeId, projectEntry)
}
