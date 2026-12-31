import { nonNegativeInt, parseTimestamp, positiveInt, readAccountItem } from './account-page.js'

const LABEL = '退款进度'
const ORDER_NUMBER = /^\d{12}$/
const REFUND_NUMBER = /^\d{20}$/
const REFUND_STATUSES = new Set(['requested', 'approved', 'rejected', 'processing', 'unknown', 'succeeded', 'failed'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const isOrderNumber = value => typeof value === 'string' && ORDER_NUMBER.test(value)

function assertOrderNumber(number) {
  if (!isOrderNumber(number)) throw new Error('预约编号无效，请重新进入')
}

function assertSegmentNumbers(number, segmentNumber) {
  assertOrderNumber(number)
  if (!isOrderNumber(segmentNumber) || number === segmentNumber) {
    throw new Error('加时段编号无效，请重新进入')
  }
}

// 取消退款与服务售后分开。null 表示没有记录，undefined 表示数据不合法。
// 实际退款金额只接收服务端在成功状态下给出的值，不用申请金额代替。
function projectCancellation(row) {
  if (row === null) return null
  if (!isRecord(row)) return undefined
  if (!['refund_no', 'status', 'requested_cents', 'refunded_cents'].every(key => hasOwn(row, key))) return undefined
  if (typeof row.refund_no !== 'string' || !REFUND_NUMBER.test(row.refund_no)) return undefined
  if (typeof row.status !== 'string' || !REFUND_STATUSES.has(row.status)) return undefined
  if (row.requested_cents !== null && !positiveInt(row.requested_cents)) return undefined
  // 成功退款的实退现金可以为 0。
  if (row.refunded_cents !== null && (row.status !== 'succeeded' || !nonNegativeInt(row.refunded_cents))) return undefined
  return {
    refund_no: row.refund_no,
    status: row.status,
    requested_cents: row.requested_cents,
    refunded_cents: row.refunded_cents,
  }
}

function projectRefunds(data, expectedNumber, expectedSegment) {
  if (!hasOwn(data, 'number') || !hasOwn(data, 'segment_number') || !hasOwn(data, 'items')) return null
  if (data.number !== expectedNumber || data.segment_number !== expectedSegment || !Array.isArray(data.items)) {
    return null
  }

  const seen = new Set()
  const items = []
  for (let i = 0; i < data.items.length; i += 1) {
    if (!(i in data.items)) return null
    const row = data.items[i]
    if (!isRecord(row)) return null
    if (!hasOwn(row, 'refund_no') || !hasOwn(row, 'requested_at') || !hasOwn(row, 'requested_cents') || !hasOwn(row, 'status')) {
      return null
    }
    if (typeof row.refund_no !== 'string' || !REFUND_NUMBER.test(row.refund_no) || seen.has(row.refund_no)) return null
    if (parseTimestamp(row.requested_at) === null) return null
    if (row.requested_cents !== null && !positiveInt(row.requested_cents)) return null
    if (typeof row.status !== 'string' || !REFUND_STATUSES.has(row.status)) return null

    seen.add(row.refund_no)
    items.push({
      refund_no: row.refund_no,
      requested_at: row.requested_at,
      requested_cents: row.requested_cents,
      status: row.status,
    })
  }

  const result = { number: data.number, segment_number: data.segment_number, items }
  // 仅原单响应可附带取消退款；旧响应没有该字段时保持原结构。
  if (expectedSegment === null && hasOwn(data, 'cancellation')) {
    const cancellation = projectCancellation(data.cancellation)
    if (cancellation === undefined) return null
    result.cancellation = cancellation
  }
  return result
}

export async function readAppointmentRefunds(number) {
  assertOrderNumber(number)
  return readAccountItem('appointments/' + number + '/refunds', LABEL, data => projectRefunds(data, number, null))
}

export async function readAppointmentSupplementRefunds(number, segmentNumber) {
  assertSegmentNumbers(number, segmentNumber)
  return readAccountItem(
    'appointments/' + number + '/supplements/' + segmentNumber + '/refunds',
    LABEL,
    data => projectRefunds(data, number, segmentNumber),
  )
}
