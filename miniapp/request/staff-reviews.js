import { requestForStaff } from '../store/session.js'

const COMPLETED = 'staff/completed_orders'
const RECEIVED = 'staff/reviews'
const INTERNAL_STATES = new Set(['待检测', '已通过', '检测异常', '已隐藏'])
const pending = new Set()
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const owns = (row, key) => Object.prototype.hasOwnProperty.call(row, key)
const fields = (row, keys) => record(row) && keys.every(key => owns(row, key))
const integer = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positive = value => Number.isSafeInteger(value) && value > 0
const numberString = value => typeof value === 'string' && /^\d{12}$/.test(value)
const text = value => typeof value === 'string' && value.trim().length > 0
const stars = value => positive(value) && value <= 5

function timestamp(value) {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/.test(value) &&
    Number.isFinite(Date.parse(value)) && new Date(value).toISOString() === value
}

function check(value) {
  if (!value) throw new Error('请重新核对完单和评价')
}

function staffVersion(role) {
  if (!fields(role, ['role', 'role_version', 'status', 'can_enter']) || role.role !== 'staff' ||
      role.can_enter !== true || ![1, 4].includes(role.status) ||
      typeof role.role_version !== 'string' || !/^[0-9a-f]{64}$/.test(role.role_version)) {
    throw new Error('请重新进入人员工作台')
  }
  return role.role_version
}

async function request(role, path, options) {
  const version = staffVersion(role)
  const result = await requestForStaff(role, path, { expectedStatus: 200, ...options })
  if (staffVersion(role) !== version) throw new Error('身份已切换，请刷新')
  return result
}

function target(input, keys = []) {
  const required = ['number', 'attempt_no', ...keys]
  check(fields(input, required) && Object.keys(input).length === required.length &&
    numberString(input.number) && numberString(input.attempt_no))
  return { number: input.number, attempt_no: input.attempt_no }
}

function receipt(row, expected) {
  check(fields(row, ['number', 'attempt_no', 'version']) && numberString(row.number) &&
    numberString(row.attempt_no) && integer(row.version))
  if (expected) check(row.number === expected.number && row.attempt_no === expected.attempt_no)
  return { number: row.number, attempt_no: row.attempt_no, version: row.version }
}

// Even the author only receives the internal review's status and correction hints.
function internal(row, expected) {
  const reference = receipt(row, expected)
  check(fields(row, ['review_version', 'status', 'issues']) && integer(row.review_version) &&
    (row.review_version === 0 ? row.status === null : INTERNAL_STATES.has(row.status)) && Array.isArray(row.issues))
  const issues = Array.from(row.issues)
  check(issues.every(item => typeof item === 'string' && /^(?:文字|第 [1-9]\d* 张图片)$/.test(item)) &&
    new Set(issues).size === issues.length)
  if (row.status !== '已隐藏') check((row.status === '检测异常') === (issues.length > 0))
  return { ...reference, review_version: row.review_version, status: row.status, issues }
}

function progress(row) {
  check(fields(row, ['no', 'version', 'status', 'photo_count', 'submitted_at', 'accepted_at', 'closed_at', 'reply']))
  const { no, version, status, photo_count, submitted_at, accepted_at, closed_at, reply } = row
  check(numberString(no) && positive(version) && integer(photo_count) && ['pending', 'processing', 'closed'].includes(status))
  check(timestamp(submitted_at) && (status === 'pending' ? accepted_at === null :
    timestamp(accepted_at) && accepted_at >= submitted_at))
  check(status === 'closed' ? timestamp(closed_at) && closed_at >= accepted_at && text(reply) :
    closed_at === null && reply === null)
  return { no, version, status, photo_count, submitted_at, accepted_at, closed_at, reply }
}

function received(row) {
  check(fields(row, ['review_id', 'review', 'appeal']) && positive(row.review_id))
  const appeal = row.appeal === null ? null : progress(row.appeal)
  let review = null
  if (row.review !== null) {
    check(fields(row.review, ['version', 'rating', 'content', 'photo_count']))
    const { version, rating, content, photo_count } = row.review
    check(positive(version) && stars(rating) && (content === null || text(content)) && integer(photo_count))
    if (appeal) check(appeal.version <= version)
    review = { version, rating, content, photo_count }
  }
  check(review || appeal)
  return { review_id: row.review_id, review, appeal }
}

async function page(role, path, beforeId) {
  check(beforeId === null || positive(beforeId))
  const data = await request(role, path, beforeId === null ? {} : { data: { before_id: beforeId } })
  check(fields(data, ['items', 'next_before_id']) && Array.isArray(data.items) && data.items.length <= 20)
  let previous = beforeId
  const numbers = new Set()
  const items = Array.from(data.items, row => {
    const reference = receipt(row)
    check(fields(row, ['id', 'service_name', 'completed_at']) && positive(row.id) && (previous === null || row.id < previous) &&
      !numbers.has(row.number) && text(row.service_name) && timestamp(row.completed_at))
    previous = row.id
    numbers.add(row.number)
    const summary = { ...reference, id: row.id, service_name: row.service_name, completed_at: row.completed_at }
    return path === RECEIVED ? { ...summary, ...received(row) } : summary
  })
  check(data.next_before_id === null || (items.length === 20 && data.next_before_id === previous))
  return { items, next_before_id: data.next_before_id }
}

export async function readCompletedStaffOrders(role, beforeId = null) {
  check(arguments.length <= 2)
  return page(role, COMPLETED, beforeId)
}

export async function readStaffReviews(role, beforeId = null) {
  check(arguments.length <= 2)
  return page(role, RECEIVED, beforeId)
}

export async function readStaffOrderReview(role, input) {
  check(arguments.length === 2)
  const expected = target(input)
  const row = await request(role, COMPLETED + '/' + expected.number + '/review', { data: { attempt_no: expected.attempt_no } })
  return internal(row, expected)
}

export async function readReceivedReview(role, input) {
  check(arguments.length === 2)
  const expected = target(input)
  const row = await request(role, RECEIVED + '/' + expected.number, { data: { attempt_no: expected.attempt_no } })
  return { ...receipt(row, expected), ...received(row) }
}

// A timeout or stale role leaves the outcome unknown. Never retry a submission here.
async function write(role, expected, path, data, project) {
  check(integer(data.version))
  staffVersion(role)
  if (pending.has(expected.number)) throw new Error('本单正在办理，请稍候')
  pending.add(expected.number)
  try {
    const result = await request(role, path, { method: 'POST', data })
    const reference = receipt(result, expected)
    check(reference.version >= data.version)
    return project(result, reference)
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('办理结果未确认，请先刷新原单')
  } finally {
    pending.delete(expected.number)
  }
}

export async function submitStaffOrderReview(role, input) {
  check(arguments.length === 2 && record(input))
  const keys = ['version', 'review_version', 'key', 'rating']
  if (owns(input, 'content')) keys.push('content')
  const expected = target(input, keys)
  const { attempt_no, version, review_version, key, rating } = input
  check(integer(review_version) && review_version < Number.MAX_SAFE_INTEGER && stars(rating) &&
    typeof key === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(key))
  const data = { attempt_no, version, review_version, key, rating }
  if (owns(input, 'content')) {
    check(typeof input.content === 'string')
    if (input.content.trim()) data.content = input.content.trim()
  }
  return write(role, expected, COMPLETED + '/' + expected.number + '/review', data, row => {
    check(row.review_version === review_version + 1)
    return internal(row, expected)
  })
}

export async function appealStaffReview(role, input) {
  check(arguments.length === 2)
  const expected = target(input, ['version', 'review_version', 'review_id', 'reason'])
  const { attempt_no, version, review_version, review_id, reason } = input
  check(positive(review_version) && positive(review_id) && text(reason) &&
    Array.from(reason).length <= 300 && !/(?:\d[\s-]*){7}/.test(reason))
  const data = { attempt_no, version, review_version, review_id, reason: reason.trim() }
  return write(role, expected, RECEIVED + '/' + expected.number + '/appeal', data, (row, reference) => {
    check(fields(row, ['review_id', 'appeal']) && row.review_id === review_id)
    const appeal = progress(row.appeal)
    check(appeal.version === review_version && appeal.photo_count === 0)
    return { ...reference, review_id, appeal }
  })
}
