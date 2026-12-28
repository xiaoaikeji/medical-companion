import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const PAGE_SIZE = 20
const SCOPES = new Set(['all', 'items', 'category', 'plans'])
const STATUSES = new Set(['available', 'future', 'expired', 'held', 'used', 'replaced'])
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)

function checkContext() {
  if (demoMode) throw new Error('预览模式不支持读取优惠券信息')
  if (!isSessionAppCurrent()) throw new Error('应用已切换，请重新打开小程序')
  if (configurationStatus.value !== 'ready') throw new Error('应用状态已变化，请重新加载')
  if (!signedIn.value) throw new Error('请先登录')
}

function invalid() {
  throw new Error('优惠券信息未获确认，请重新加载')
}

function parseTimestamp(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return null
  const ms = Date.parse(value)
  if (!Number.isFinite(ms) || new Date(ms).toISOString() !== value) return null
  return ms
}

function parseCoupons(data, beforeId) {
  if (!isRecord(data) || !Array.isArray(data.items) || data.items.length > PAGE_SIZE) invalid()
  if (data.next_before_id !== null && !positiveInt(data.next_before_id)) invalid()

  let prevId = beforeId
  const items = Array.from(data.items, row => {
    if (!isRecord(row) || !positiveInt(row.id) || (prevId !== null && row.id >= prevId) ||
        !nonEmptyText(row.name) || !nonNegativeInt(row.minimum) || !positiveInt(row.discount) ||
        !SCOPES.has(row.scope) || typeof row.points !== 'boolean' || !STATUSES.has(row.status)) invalid()
    const startMs = parseTimestamp(row.starts_at)
    const endMs = parseTimestamp(row.expires_at)
    if (startMs === null || endMs === null || startMs >= endMs) invalid()
    prevId = row.id
    return {
      id: row.id,
      name: row.name,
      minimum: row.minimum,
      discount: row.discount,
      scope: row.scope,
      points: row.points,
      status: row.status,
      starts_at: row.starts_at,
      expires_at: row.expires_at,
    }
  })

  if (data.next_before_id !== null) {
    if (items.length !== PAGE_SIZE || data.next_before_id !== items[items.length - 1].id) invalid()
  }

  return { items, next_before_id: data.next_before_id }
}

// 仅以当前登录会话只读本人已领优惠券分页，不传账号或业务筛选参数，不做游客或预览回退，也不在本地保存。
export async function readCoupons(beforeId = null) {
  if (beforeId !== null && !positiveInt(beforeId)) throw new Error('优惠券列表已变化，请重新加载')
  checkContext()
  const owner = profile.value?.user_no
  const options = beforeId === null ? { expectedStatus: 200 } : { expectedStatus: 200, data: { before_id: beforeId } }
  const data = await requestForUser('coupons', options)
  checkContext()
  if (owner && owner !== profile.value?.user_no) throw new Error('账号已切换，请重新读取优惠券信息')
  return parseCoupons(data, beforeId)
}
