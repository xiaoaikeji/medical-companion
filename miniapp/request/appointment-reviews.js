import { nonNegativeInt, postAppointmentAction } from './account-page.js'

const REVIEW_KEY = /^[A-Za-z0-9_-]{1,64}$/
const REVIEW_STATUSES = new Set(['待检测', '已公开', '检测异常', '已隐藏'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

export async function submitAppointmentReview(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  if (!isRecord(details)) throw new Error('评价参数无效')
  if (!hasOwn(details, 'review_version') || !hasOwn(details, 'key') || !hasOwn(details, 'rating')) {
    throw new Error('评价参数无效')
  }
  if (Object.keys(details).some(key => !['review_version', 'key', 'rating', 'content'].includes(key))) {
    throw new Error('评价参数无效')
  }
  if (!nonNegativeInt(details.review_version) || details.review_version >= Number.MAX_SAFE_INTEGER) {
    throw new Error('评价版本无效')
  }
  if (typeof details.key !== 'string' || !REVIEW_KEY.test(details.key)) {
    throw new Error('评价请求键无效')
  }
  if (!Number.isSafeInteger(details.rating) || details.rating < 1 || details.rating > 5) {
    throw new Error('评价星级无效')
  }

  const expectedReviewVersion = details.review_version + 1
  const expectedRating = details.rating
  const data = { review_version: details.review_version, key: details.key, rating: expectedRating }
  if (hasOwn(details, 'content') && details.content !== undefined) {
    if (typeof details.content !== 'string') throw new Error('评价内容无效')
    const trimmed = details.content.trim()
    if (trimmed.length > 0) data.content = trimmed
  }

  return postAppointmentAction(target, 'review', data, row => {
    if (!['review_version', 'rating', 'status', 'edits'].every(key => hasOwn(row, key))) return null
    if (row.review_version !== expectedReviewVersion) return null
    if (row.rating !== expectedRating) return null
    if (typeof row.status !== 'string' || !REVIEW_STATUSES.has(row.status)) return null
    if (!nonNegativeInt(row.edits) || row.edits > 1 || row.edits >= row.review_version) return null

    return {
      number: row.number,
      version: row.version,
      review_version: row.review_version,
      rating: row.rating,
      status: row.status,
      edits: row.edits,
    }
  })
}
