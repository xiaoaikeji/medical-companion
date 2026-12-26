import { isSessionAppCurrent, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

function checkContext() {
  if (!isSessionAppCurrent()) throw new Error('应用已切换，请重新打开小程序')
  if (configurationStatus.value !== 'ready') throw new Error('应用状态已变化，请重新加载')
  if (!signedIn.value) throw new Error('请先登录')
}

function invalid() {
  throw new Error('家庭档案信息未获确认，请重新加载')
}

// 不接收账号或档案筛选条件，不做游客回退，也不在本地保存档案。
export async function readPatients() {
  checkContext()
  const data = await requestForUser('patients', { expectedStatus: 200 })
  checkContext()
  if (!Array.isArray(data?.items)) invalid()
  const ids = new Set()
  return data.items.map(row => {
    if (!Number.isSafeInteger(row?.id) || row.id <= 0 || ids.has(row.id) ||
        !Number.isSafeInteger(row.version) || row.version < 0 ||
        typeof row.name !== 'string' || !row.name.trim() ||
        !(row.relationship === null || typeof row.relationship === 'string') ||
        !(row.year === null || Number.isSafeInteger(row.year)) ||
        !(row.phone_tail === null || (typeof row.phone_tail === 'string' && /^\d{4}$/.test(row.phone_tail)))) invalid()
    ids.add(row.id)
    return { id: row.id, version: row.version, name: row.name, relation: row.relationship,
      year: row.year, phoneTail: row.phone_tail }
  })
}
