import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)

function checkContext() {
  if (demoMode) throw new Error('预览模式不支持读取积分信息')
  if (!isSessionAppCurrent()) throw new Error('应用已切换，请重新打开小程序')
  if (configurationStatus.value !== 'ready') throw new Error('应用状态已变化，请重新加载')
  if (!signedIn.value) throw new Error('请先登录')
}

function invalid() {
  throw new Error('积分信息未获确认，请重新加载')
}

function parsePoints(data) {
  if (!isRecord(data) || !nonNegativeInt(data.available)) invalid()
  return { available: data.available }
}

// 仅以当前登录会话只读本人可用积分，不接收账号或筛选参数，不做游客或预览回退，也不在本地保存。
export async function readPoints() {
  checkContext()
  const owner = profile.value?.user_no
  const data = await requestForUser('points', { expectedStatus: 200 })
  checkContext()
  if (owner && owner !== profile.value?.user_no) throw new Error('账号已切换，请重新读取积分信息')
  return parsePoints(data)
}
