import { nonEmptyText, nonNegativeInt, parseTimestamp, readAccountItem } from './account-page.js'

const ORDER_NUMBER = /^\d{12}$/
const BENEFIT_STATUSES = new Set(['requested', 'pending', 'succeeded', 'rejected'])
const COUPON_ACTIONS = new Set(['return', 'reissue'])
const PASS_RETURN_STATUSES = new Set(['requested', 'succeeded', 'rejected'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const validTime = value => parseTimestamp(value) !== null
const validNullableTime = value => value === null || validTime(value)

function assertOrderNumber(number) {
  if (typeof number !== 'string' || !ORDER_NUMBER.test(number)) {
    throw new Error('预约编号无效，请重新进入')
  }
}

function projectList(data, expectedNumber, projectItem) {
  if (!hasOwn(data, 'number') || !hasOwn(data, 'items')) return null
  if (data.number !== expectedNumber || !Array.isArray(data.items)) return null

  const items = []
  for (let i = 0; i < data.items.length; i += 1) {
    if (!(i in data.items)) return null
    const row = data.items[i]
    if (!isRecord(row)) return null
    if (!hasOwn(row, 'requested_at') || !hasOwn(row, 'reviewed_at') || !hasOwn(row, 'status')) return null
    if (!validTime(row.requested_at) || !validNullableTime(row.reviewed_at)) return null
    if ((row.status === 'requested') !== (row.reviewed_at === null)) return null
    const item = projectItem(row)
    if (!item) return null
    items.push(item)
  }

  return { number: data.number, items }
}

function projectBenefit(row) {
  if (!hasOwn(row, 'credited') || !hasOwn(row, 'coupon')) return null
  if (typeof row.status !== 'string' || !BENEFIT_STATUSES.has(row.status)) return null
  if (row.credited !== null && !nonNegativeInt(row.credited)) return null
  if (row.coupon !== null && (typeof row.coupon !== 'string' || !COUPON_ACTIONS.has(row.coupon))) return null

  const applied = row.credited !== null || row.coupon !== null
  if (applied && (row.status === 'requested' || row.status === 'rejected')) return null
  if (!applied && row.status === 'succeeded') return null

  return {
    requested_at: row.requested_at,
    reviewed_at: row.reviewed_at,
    status: row.status,
    credited: row.credited,
    coupon: row.coupon,
  }
}

function projectPassReturn(row) {
  if (!hasOwn(row, 'name') || !hasOwn(row, 'group')) return null
  if (typeof row.status !== 'string' || !PASS_RETURN_STATUSES.has(row.status)) return null
  if (!nonEmptyText(row.name) || !nonEmptyText(row.group)) return null

  return {
    requested_at: row.requested_at,
    reviewed_at: row.reviewed_at,
    status: row.status,
    name: row.name,
    group: row.group,
  }
}

export async function readAppointmentBenefits(number) {
  assertOrderNumber(number)
  return readAccountItem('appointments/' + number + '/benefit_requests', '退分退券', data => projectList(data, number, projectBenefit))
}

export async function readAppointmentPassReturns(number) {
  assertOrderNumber(number)
  return readAccountItem('appointments/' + number + '/pass_returns', '退次', data => projectList(data, number, projectPassReturn))
}
