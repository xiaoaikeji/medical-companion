import { nonEmptyText, nonNegativeInt, parseTimestamp, readAccountItem } from './account-page.js'

const ORDER_NUMBER = /^\d{12}$/
const REVIEW_STATUSES = new Set(['待检测', '已公开', '检测异常', '已隐藏'])
const COMPLAINT_TYPES = new Set(['服务过程', '收费问题', '隐私安全', '其他'])
const COMPLAINT_STATES = new Set(['pending', 'processing', 'withdrawn', 'closed'])
const UPDATE_STEPS = new Set(['reply', 'progress', 'close', 'withdrawn'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const validTime = value => parseTimestamp(value) !== null
const validNullableTime = value => value === null || validTime(value)
const validNullableText = value => value === null || typeof value === 'string'

function assertOrderNumber(number, label) {
  if (typeof number !== 'string' || !ORDER_NUMBER.test(number)) {
    throw new Error(label + '编号无效，请重新进入')
  }
}

function projectReview(data, expectedNumber) {
  if (data.number !== expectedNumber) return null
  if (!nonNegativeInt(data.version) || !validTime(data.due_at)) return null
  if (data.review === null) {
    return data.version === 0 ? { number: data.number, version: 0, due_at: data.due_at, review: null } : null
  }
  if (data.version === 0 || !isRecord(data.review)) return null

  const row = data.review
  if (!Number.isSafeInteger(row.rating) || row.rating < 1 || row.rating > 5) return null
  if (!validNullableText(row.content)) return null
  if (!REVIEW_STATUSES.has(row.status)) return null
  if (!nonNegativeInt(row.edits) || row.edits > 1) return null
  if (!validNullableTime(row.edit_until)) return null
  if (!nonNegativeInt(row.photo_count)) return null
  if (!validNullableText(row.message)) return null
  if (!Array.isArray(row.issues)) return null

  const issues = []
  for (let i = 0; i < row.issues.length; i += 1) {
    if (!nonEmptyText(row.issues[i])) return null
    issues.push(row.issues[i])
  }

  return {
    number: data.number,
    version: data.version,
    due_at: data.due_at,
    review: {
      rating: row.rating,
      content: row.content,
      status: row.status,
      edits: row.edits,
      edit_until: row.edit_until,
      photo_count: row.photo_count,
      issues,
      message: row.message,
    },
  }
}

function projectUpdates(raw) {
  if (!Array.isArray(raw)) return null
  const updates = []
  for (let i = 0; i < raw.length; i += 1) {
    const entry = raw[i]
    if (!isRecord(entry) || !UPDATE_STEPS.has(entry.step) || !validTime(entry.at)) return null
    if (!validNullableText(entry.reply) || !validNullableText(entry.next_step)) return null
    updates.push({ step: entry.step, at: entry.at, reply: entry.reply, next_step: entry.next_step })
  }
  return updates
}

function projectComplaints(data, expectedNumber) {
  if (data.number !== expectedNumber || !Array.isArray(data.items)) return null
  const items = [], seen = new Set()
  for (let i = 0; i < data.items.length; i += 1) {
    const row = data.items[i]
    if (!isRecord(row)) return null
    if (typeof row.no !== 'string' || !ORDER_NUMBER.test(row.no) || seen.has(row.no)) return null
    seen.add(row.no)
    if (!COMPLAINT_TYPES.has(row.type) || !COMPLAINT_STATES.has(row.status)) return null
    if (!nonNegativeInt(row.version) || !nonNegativeInt(row.order_version)) return null
    if (!nonEmptyText(row.description)) return null
    if (!validTime(row.submitted_at) || !validTime(row.respond_by) || !validTime(row.resolve_by)) return null
    if (!validNullableTime(row.withdrawn_at) || !validNullableTime(row.closed_at)) return null
    const updates = projectUpdates(row.updates)
    if (!updates) return null
    items.push({
      no: row.no,
      type: row.type,
      version: row.version,
      order_version: row.order_version,
      status: row.status,
      description: row.description,
      submitted_at: row.submitted_at,
      respond_by: row.respond_by,
      resolve_by: row.resolve_by,
      withdrawn_at: row.withdrawn_at,
      closed_at: row.closed_at,
      updates,
    })
  }
  return { number: data.number, items }
}

export async function readAppointmentReview(number) {
  assertOrderNumber(number, '预约评价')
  return readAccountItem('appointments/' + number + '/review', '预约评价', data => projectReview(data, number))
}

export async function readAppointmentComplaints(number) {
  assertOrderNumber(number, '投诉进度')
  return readAccountItem('appointments/' + number + '/complaints', '投诉进度', data => projectComplaints(data, number))
}
