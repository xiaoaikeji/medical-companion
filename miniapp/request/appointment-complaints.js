import { nonEmptyText, positiveInt, postAppointmentAction } from './account-page.js'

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

export async function requestAppointmentComplaint(target, details) {
  if (arguments.length > 2) throw new Error('不接受额外参数')
  if (!isRecord(details) || Object.keys(details).length !== 3) throw new Error('投诉参数无效')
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
  return postAppointmentAction(target, 'complaints', data, row => projectReceipt(row, null, 0, COMPLAINT_STATES))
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
  return postAppointmentAction(
    target,
    'complaints/withdraw',
    data,
    row => projectReceipt(row, expectedNo, originalComplaintVersion, WITHDRAWN_ONLY),
  )
}
