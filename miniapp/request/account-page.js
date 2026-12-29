import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const PAGE_SIZE = 20
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
export const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
export const positiveInt = value => Number.isSafeInteger(value) && value > 0
export const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)

function checkContext(label) {
  if (demoMode) throw new Error('预览模式不支持读取' + label)
  if (!isSessionAppCurrent()) throw new Error('应用已切换，请重新打开小程序')
  if (configurationStatus.value !== 'ready') throw new Error('应用状态已变化，请重新加载')
  if (!signedIn.value) throw new Error('请先登录')
}

export function parseTimestamp(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return null
  const ms = Date.parse(value)
  if (!Number.isFinite(ms) || new Date(ms).toISOString() !== value) return null
  return ms
}

// Never carry a response across a session or app change.
async function readForOwner(path, label, beforeId = null) {
  checkContext(label)
  const owner = profile.value?.user_no
  const options = { expectedStatus: 200 }
  if (beforeId !== null) options.data = { before_id: beforeId }
  const data = await requestForUser(path, options)
  checkContext(label)
  if (owner && owner !== profile.value?.user_no) throw new Error('账号已切换，请重新读取' + label)
  return data
}

export async function readAccountItem(path, label, project) {
  const data = await readForOwner(path, label)
  const item = isRecord(data) && project(data)
  if (!item) throw new Error(label + '未获确认，请重新加载')
  return item
}

export async function readAccountPage(path, label, beforeId, project) {
  if (beforeId !== null && !positiveInt(beforeId)) throw new Error(label + '列表已变化，请重新加载')
  const data = await readForOwner(path, label, beforeId)
  function invalid() {
    throw new Error(label + '未获确认，请重新加载')
  }

  if (!isRecord(data) || !Array.isArray(data.items) || data.items.length > PAGE_SIZE) invalid()
  let previous = beforeId
  const items = Array.from(data.items, row => {
    if (!isRecord(row) || !positiveInt(row.id) || (previous !== null && row.id >= previous)) invalid()
    previous = row.id
    const item = project(row)
    if (!item) invalid()
    return item
  })
  if (data.next_before_id !== null && (items.length !== PAGE_SIZE || data.next_before_id !== previous)) invalid()
  return { items, next_before_id: data.next_before_id }
}

const appointmentWrites = new Set()
const appointmentActions = new Set([
  'change/request', 'change/receipt', 'change/response',
  'coordination/receipt', 'coordination/response',
  'coordination/checkout/options', 'coordination/checkout/preview', 'coordination/checkout/confirm',
  'overtime/preview', 'overtime/proposal', 'overtime/response', 'overtime/purchase',
  'materials/supply', 'materials/consent', 'contact',
  'start_code', 'completion/early_agreement', 'completion/confirm',
  'complaints', 'complaints/withdraw', 'cancellation', 'review',
  'refunds/preview', 'refunds', 'payment/checkout', 'payment/query', 'payment/cover',
  'benefit_requests/preview', 'benefit_requests', 'pass_returns/preview', 'pass_returns',
])

function allowedAppointmentAction(action, number) {
  if (appointmentActions.has(action)) return true
  const match = typeof action === 'string' && /^supplements\/([0-9]{12})\/(?:refunds(?:\/preview)?|payment\/(?:checkout|query))$/.exec(action)
  return !!match && match[1] !== number
}

// A draft belongs to the buyer who read the order. Never send the local owner
// or replay a write after renewal. An ambiguous result must be read back first.
export async function postAppointmentAction(target, action, data, project) {
  const { owner, number, version } = target ?? {}
  function verifyBuyer() {
    checkContext('预约办理')
    if (!nonEmptyText(owner) || owner !== profile.value?.user_no) throw new Error('请重新核对账号和原预约')
  }

  verifyBuyer()
  if (!isRecord(target) || typeof number !== 'string' || !/^\d{12}$/.test(number) ||
      !nonNegativeInt(version) || !allowedAppointmentAction(action, number)) throw new Error('请重新核对原预约')
  if (appointmentWrites.has(number)) throw new Error('原预约正在处理，请稍候')
  appointmentWrites.add(number)
  try {
    const result = await requestForUser('appointments/' + number + '/' + action, {
      method: 'POST', data: { ...data, version }, expectedStatus: 200,
    }, owner)
    verifyBuyer()
    const confirmed = isRecord(result) && Object.prototype.hasOwnProperty.call(result, 'number') &&
      Object.prototype.hasOwnProperty.call(result, 'version') && result.number === number &&
      nonNegativeInt(result.version) && result.version >= version && project(result, version)
    if (!confirmed) throw new Error('办理结果未确认，请先刷新原预约')
    return confirmed
  } catch (error) {
    if (error?.statusCode || error?.stage || error?.code) throw error
    throw new Error('办理结果未确认，请先刷新原预约')
  } finally {
    appointmentWrites.delete(number)
  }
}
