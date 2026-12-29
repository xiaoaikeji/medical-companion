import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { nonEmptyText, positiveInt, nonNegativeInt, postAppointmentAction } from './account-page.js'

const BUSINESS_NUMBER = /^\d{12}$/
const COMPLAINT_KEY = /^[A-Za-z0-9_-]{1,64}$/
const SENSITIVE_DIGITS = /\d(?:[\s-]*\d){6}/
const COMPLAINT_TYPES = new Set(['服务过程', '收费问题', '隐私安全', '其他'])
const COMPLAINT_STATES = new Set(['pending', 'processing', 'withdrawn', 'closed'])
const WITHDRAWN_ONLY = new Set(['withdrawn'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function projectReceipt(row, expectedNo, minComplaintVersion, allowedStates) {
  if (!hasOwn(row, 'no')) return null
  if (!hasOwn(row, 'complaint_version') || !hasOwn(row, 'status')) return null
  if (typeof row.no !== 'string' || !BUSINESS_NUMBER.test(row.no)) return null
  if (expectedNo !== null && row.no !== expectedNo) return null
  if (!positiveInt(row.complaint_version) || row.complaint_version < minComplaintVersion) return null
  if (typeof row.status !== 'string' || !allowedStates.has(row.status)) return null

  return {
    number: row.number,
    version: row.version,
    no: row.no,
    complaint_version: row.complaint_version,
    status: row.status,
  }
}

const handling = new Set()
const MAX_IMAGE_BYTES = 10 * 1024 * 1024
const businessNo = value => typeof value === 'string' && BUSINESS_NUMBER.test(value)

function check(value) {
  if (!value) throw new Error('请核对本人订单、投诉范围及图片')
}

function scopeOf(scope, number) {
  check(isRecord(scope) && Object.keys(scope).length === 2 && hasOwn(scope, 'original') && hasOwn(scope, 'segments') &&
    typeof scope.original === 'boolean' && Array.isArray(scope.segments) && (scope.original || scope.segments.length > 0))
  const seen = new Set([number])
  const segments = Array.from(scope.segments, row => {
    check(isRecord(row) && Object.keys(row).length === 2 && hasOwn(row, 'number') && hasOwn(row, 'version') &&
      businessNo(row.number) && !seen.has(row.number) && nonNegativeInt(row.version))
    seen.add(row.number)
    return { number: row.number, version: row.version }
  })
  return { original: scope.original, segments }
}

function filesOf(photos) {
  check(Array.isArray(photos) && photos.length)
  return Array.from(photos, value => {
    check(nonEmptyText(value) && value.trim() === value && /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/(?!\/))/.test(value) &&
      !/[\x00-\x1f\x7f]/.test(value) && !value.split('/').includes('..'))
    return value
  })
}

function materialReceipt(row, expectedNo, number) {
  check(isRecord(row) && row.number === number && nonNegativeInt(row.version))
  const receipt = projectReceipt(row, expectedNo, 1, COMPLAINT_STATES)
  check(receipt && nonNegativeInt(row.photo_count))
  return { ...receipt, scope: scopeOf(row.scope, number), photo_count: row.photo_count }
}

function checkBuyer(owner) {
  check(!demoMode && signedIn.value && configurationStatus.value === 'ready' && isSessionAppCurrent() &&
    nonEmptyText(owner) && owner === profile.value?.user_no)
}

async function protectedRequest(target, suffix, options) {
  const { owner, number, version } = target ?? {}
  checkBuyer(owner)
  check(businessNo(number) && nonNegativeInt(version))
  const result = await requestForUser('appointments/' + number + '/complaints' + suffix, options, owner)
  checkBuyer(owner)
  check(isRecord(result) && result.number === number && nonNegativeInt(result.version) && result.version >= version)
  return result
}

async function once(number, action) {
  if (handling.has(number)) throw new Error('正在处理本次投诉，请稍候')
  handling.add(number)
  try {
    return await action()
  } finally {
    handling.delete(number)
  }
}

async function sendWithMaterials(target, data, photos) {
  const { number, version } = target ?? {}
  const expected = data.scope ?? { original: true, segments: [] }
  const options = { method: 'POST', expectedStatus: 200, data: { ...data, version } }
  if (photos.length) {
    options.upload = { name: 'photos[]', filePaths: photos }
    options.data = { payload: JSON.stringify(options.data) }
  }
  try {
    const row = await protectedRequest(target, '', options)
    const receipt = materialReceipt(row, null, number)
    check(receipt.photo_count === photos.length && receipt.scope.original === expected.original &&
      receipt.scope.segments.length === expected.segments.length &&
      expected.segments.every(segment => receipt.scope.segments.some(item =>
        item.number === segment.number && item.version >= segment.version)))
    return receipt
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('投诉提交结果未确认，请先刷新原单核对。图片总计不超过 10 MB，超限请压缩')
  }
}

export async function requestAppointmentComplaint(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  if (!isRecord(details) || Object.keys(details).some(key => !['key', 'type', 'description', 'scope', 'photos'].includes(key))) {
    throw new Error('投诉参数无效')
  }
  if (!hasOwn(details, 'key') || !hasOwn(details, 'type') || !hasOwn(details, 'description')) {
    throw new Error('投诉参数无效')
  }
  if (typeof details.key !== 'string' || !COMPLAINT_KEY.test(details.key)) throw new Error('投诉请求键无效')
  if (typeof details.type !== 'string' || !COMPLAINT_TYPES.has(details.type)) throw new Error('投诉类型无效')
  if (!nonEmptyText(details.description)) throw new Error('投诉说明无效')
  const description = details.description.trim()
  if (Array.from(description).length > 300 || SENSITIVE_DIGITS.test(description)) {
    throw new Error('投诉说明不符合要求')
  }

  const data = { key: details.key, type: details.type, description }
  if (hasOwn(details, 'scope')) data.scope = scopeOf(details.scope, target?.number)
  const photos = hasOwn(details, 'photos') ? filesOf(details.photos) : []
  return once(target?.number, () => data.scope || photos.length
    ? sendWithMaterials(target, data, photos)
    : postAppointmentAction(target, 'complaints', data, row => projectReceipt(row, null, 0, COMPLAINT_STATES)))
}

export async function withdrawAppointmentComplaint(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  if (!isRecord(details) || Object.keys(details).length !== 2) throw new Error('撤销参数无效')
  if (!hasOwn(details, 'no') || !hasOwn(details, 'complaint_version')) throw new Error('撤销参数无效')
  if (typeof details.no !== 'string' || !BUSINESS_NUMBER.test(details.no)) throw new Error('投诉编号无效')
  if (!positiveInt(details.complaint_version)) throw new Error('投诉版本无效')

  const expectedNo = details.no
  const originalComplaintVersion = details.complaint_version
  const data = { no: expectedNo, complaint_version: originalComplaintVersion }
  return once(target?.number, () => postAppointmentAction(
    target,
    'complaints/withdraw',
    data,
    row => projectReceipt(row, expectedNo, originalComplaintVersion, WITHDRAWN_ONLY),
  ))
}

export async function readAppointmentComplaintMaterials(target, no) {
  check(arguments.length === 2 && businessNo(no))
  const number = target?.number
  const row = await protectedRequest(target, '/' + no + '/materials', { expectedStatus: 200 })
  return materialReceipt(row, no, number)
}

function photoData(type, data) {
  check(typeof data === 'string' && data.length >= 16 && data.length <= Math.ceil(MAX_IMAGE_BYTES / 3) * 4 &&
    data.length % 4 === 0 && /^[a-zA-Z0-9+/]+={0,2}$/.test(data))
  const padding = data.endsWith('==') ? 2 : data.endsWith('=') ? 1 : 0
  check(data.length / 4 * 3 - padding <= MAX_IMAGE_BYTES)
  check((type === 'image/png' && data.startsWith('iVBORw0KGg')) ||
    (type === 'image/jpeg' && data.startsWith('/9j/')) ||
    (type === 'image/webp' && data.startsWith('UklGR') && data.slice(12, 16) === 'RUJQ'))
  return data
}

// Explicit access only. No saved file, URL, prefetch or retry on renewal.
export async function readAppointmentComplaintPhoto(target, details) {
  check(arguments.length === 2 && isRecord(details) && Object.keys(details).length === 3 &&
    ['no', 'complaint_version', 'position'].every(key => hasOwn(details, key)))
  const { no, complaint_version, position } = details
  const { number, version } = target ?? {}
  check(businessNo(no) && positiveInt(complaint_version) && positiveInt(position))
  return once(number, async () => {
    const row = await protectedRequest(target, '/' + no + '/materials/read', {
      method: 'POST', expectedStatus: 200, data: { version, complaint_version, position },
    })
    const receipt = projectReceipt(row, no, complaint_version, COMPLAINT_STATES)
    check(receipt && row.number === number && row.version === version && row.complaint_version === complaint_version &&
      row.position === position)
    return { ...receipt, position, image_type: row.image_type, image_base64: photoData(row.image_type, row.image_base64) }
  })
}
