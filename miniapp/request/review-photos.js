import { requestForStaff, requestForUser } from '../store/session.js'

const sending = new Set()
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const has = (row, key) => Object.prototype.hasOwnProperty.call(row, key)
const exact = (row, keys) => object(row) && keys.length === Object.keys(row).length && keys.every(key => has(row, key))
const id = value => typeof value === 'string' && /^\d{12}$/.test(value)
const integer = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positive = value => Number.isSafeInteger(value) && value > 0
const text = value => typeof value === 'string' && !!value.trim() && !value.includes('\0')
const staffPath = number => 'staff/completed_orders/' + number + '/review/photos'

export const reviewPhotoWarning = '请勿上传患者姓名、病历、处方、证件或联系方式。'

function check(value) {
  if (!value) throw new Error('请核对原单、评价版本和图片位置')
}

function reviewInput(input, staff) {
  const keys = ['review_version', 'key', 'rating', 'photo_count', 'keep', 'filePaths']
  if (staff) keys.push('number', 'attempt_no', 'version')
  if (object(input) && has(input, 'content')) keys.push('content')
  check(exact(input, keys) && Array.isArray(input.keep) && Array.isArray(input.filePaths))
  const { review_version, key, rating, photo_count } = input
  check(integer(review_version) && review_version < Number.MAX_SAFE_INTEGER &&
    typeof key === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(key) && positive(rating) && rating <= 5 &&
    integer(photo_count) && (!photo_count || review_version) && (photo_count || input.filePaths.length))
  const keep = Array.from(input.keep)
  check(keep.every((index, i) => positive(index) && index <= photo_count && (!i || index > keep[i - 1])))
  const data = { review_version, key, rating, photo_count, keep }
  if (has(input, 'content')) {
    check(typeof input.content === 'string' && !input.content.includes('\0'))
    if (input.content.trim()) data.content = input.content.trim()
  }
  return data
}

function receipt(row, target, staff, extra) {
  const keys = ['number', 'version', 'review_version', 'photo_count', 'status', ...extra]
  if (staff) keys.push('attempt_no')
  check(exact(row, keys) && row.number === target.number && integer(row.version) &&
    integer(row.photo_count) && integer(row.review_version) &&
    (!staff || row.attempt_no === target.attempt_no))
}

function reviewResult(row, target, staff, data) {
  receipt(row, target, staff, ['issues'])
  check(Array.isArray(row.issues))
  const issues = Array.from(row.issues)
  const states = ['待检测', '检测异常', '已隐藏', staff ? '已通过' : '已公开']
  if (data) {
    check(row.version > target.version && row.review_version === data.review_version + 1 &&
      row.photo_count === data.keep.length + data.upload_count && states.includes(row.status))
  } else {
    check(row.review_version === 0 ? row.status === null && !row.photo_count : row.status === '检测异常')
  }
  check(new Set(issues).size === issues.length)
  for (const issue of issues) {
    const match = typeof issue === 'string' && /^第 ([1-9]\d*) 张图片$/.exec(issue)
    check(issue === '文字' || (match && Number(match[1]) <= row.photo_count))
  }
  if (row.status !== '已隐藏') check((row.status === '检测异常') === !!issues.length)
  return Object.freeze({ ...row, issues: Object.freeze(issues) })
}

function appealResult(row, target, data) {
  receipt(row, target, true, ['review_id', 'no'])
  check(row.version > target.version && row.review_id === data.review_id && row.review_version === data.review_version &&
    id(row.no) && row.photo_count === data.upload_count && ['pending', 'processing', 'closed'].includes(row.status))
  return Object.freeze({ ...row })
}

async function submit(role, path, target, body, paths, appeal = false) {
  const staff = role !== null
  const { number, version, attempt_no, owner } = target
  check(id(number) && integer(version) && (staff ? object(role) && id(attempt_no) : text(owner)))
  const filePaths = Array.from(paths)
  check(filePaths.every(path => text(path) && path === path.trim() &&
    !/^(?:data|file|blob):/i.test(path) && (!/^https?:/i.test(path) || /^https?:\/\/tmp\//i.test(path))))
  const data = { version, ...body, upload_count: filePaths.length }
  if (staff) data.attempt_no = attempt_no
  const options = { method: 'POST', expectedStatus: 200, data }
  if (filePaths.length) {
    options.data = { payload: JSON.stringify(data) }
    options.upload = { name: 'photos[]', filePaths }
  }
  if (sending.has(number)) throw new Error('本单正在办理，请稍候')
  sending.add(number)
  try {
    // Keep the shared session check on the initial call stack. It also
    // checks the current role or local owner after the network response.
    const row = staff ? await requestForStaff(role, path, options) : await requestForUser(path, options, owner)
    const expected = { number, version, attempt_no }
    return appeal ? appealResult(row, expected, data) : reviewResult(row, expected, staff, data)
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('提交结果未确认，请先重读原单')
  } finally {
    sending.delete(number)
  }
}

// Keep and removal are both explicit. No old picture is implicitly copied
// from the page, and neither the owner nor a local file path enters JSON.
export async function submitAppointmentReviewPhotos(target, details) {
  check(arguments.length === 2 && exact(target, ['owner', 'number', 'version']))
  const body = reviewInput(details, false)
  return submit(null, 'appointments/' + target.number + '/review/photos', target, body, details.filePaths)
}

export async function readStaffReviewPhotoCorrections(role, target) {
  check(arguments.length === 2 && object(role) && exact(target, ['number', 'attempt_no']) &&
    id(target.number) && id(target.attempt_no))
  const { number, attempt_no } = target
  const row = await requestForStaff(role, staffPath(number), { expectedStatus: 200, data: { attempt_no } })
  return reviewResult(row, { number, attempt_no }, true)
}

export async function submitStaffReviewPhotos(role, input) {
  check(arguments.length === 2 && object(role))
  const body = reviewInput(input, true)
  return submit(role, staffPath(input.number), input, body, input.filePaths)
}

export async function appealStaffReviewPhotos(role, input) {
  check(arguments.length === 2 && object(role) && exact(input,
    ['number', 'version', 'attempt_no', 'review_id', 'review_version', 'reason', 'filePaths']))
  const { review_id, review_version, reason, filePaths } = input
  check(positive(review_id) && positive(review_version) && text(reason) && Array.from(reason).length <= 300 &&
    !/(?:\d[\s-]*){7}/.test(reason) && Array.isArray(filePaths) && filePaths.length)
  return submit(role, 'staff/reviews/' + input.number + '/appeal/photos', input,
    { review_id, review_version, reason: reason.trim() }, filePaths, true)
}
