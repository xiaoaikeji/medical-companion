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
