import { parseTimestamp, positiveInt, readAccountItem } from './account-page.js'

const MEMBERSHIP_NUMBER = /^\d{12}$/
const PASS_NUMBER = /^[A-Za-z0-9._-]{1,96}$/
const CASH_STATUSES = new Set(['requested', 'approved', 'rejected', 'processing', 'unknown', 'succeeded', 'failed'])
const BENEFIT_STATUSES = new Set(['requested', 'rejected', 'succeeded', 'unknown', 'pending'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function assertPurchaseId(id) {
  if (!positiveInt(id)) throw new Error('购买记录编号无效，请重新进入')
}

function projectRefunds(data, expectedId, numberPattern, cashKind, benefitKind) {
  if (!hasOwn(data, 'id') || !hasOwn(data, 'number') || !hasOwn(data, 'items')) return null
  if (data.id !== expectedId || typeof data.number !== 'string' || !numberPattern.test(data.number)) return null
  if (!Array.isArray(data.items)) return null

  const items = []
  for (let i = 0; i < data.items.length; i += 1) {
    if (!(i in data.items)) return null
    const row = data.items[i]
    if (!isRecord(row)) return null
    if (!hasOwn(row, 'kind') || !hasOwn(row, 'status') || !hasOwn(row, 'requested_at') || !hasOwn(row, 'requested_cents')) {
      return null
    }
    if (parseTimestamp(row.requested_at) === null || typeof row.status !== 'string') return null

    if (row.kind === cashKind) {
      if (!CASH_STATUSES.has(row.status)) return null
      if (row.requested_cents !== null && !positiveInt(row.requested_cents)) return null
    } else if (row.kind === benefitKind) {
      if (!BENEFIT_STATUSES.has(row.status) || row.requested_cents !== null) return null
    } else {
      return null
    }

    items.push({
      kind: row.kind,
      status: row.status,
      requested_at: row.requested_at,
      requested_cents: row.requested_cents,
    })
  }

  return { id: data.id, number: data.number, items }
}

export async function readMembershipRefunds(id) {
  assertPurchaseId(id)
  return readAccountItem(
    'membership_purchases/' + id + '/refunds',
    '会费退款进度',
    data => projectRefunds(data, id, MEMBERSHIP_NUMBER, 'fee', 'fee_exit'),
  )
}

export async function readPassRefunds(id) {
  assertPurchaseId(id)
  return readAccountItem(
    'pass_purchases/' + id + '/refunds',
    '购卡退款进度',
    data => projectRefunds(data, id, PASS_NUMBER, 'pass', 'pass_benefit'),
  )
}
