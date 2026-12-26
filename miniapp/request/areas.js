import { requestApp, wechatAppId } from './http.js'
import { requestForUser } from '../store/session.js'

// 服务地区只认后台开放列表的本地 ID。同名区县用完整路径区分，不从文字推断归属。
function directory(data, personal) {
  const invalid = () => { throw new Error('地区信息未获确认，请重新加载') }
  if (!Array.isArray(data?.areas)) invalid()
  const ids = new Set()
  const areas = data.areas.map(({ id, name, path, hot }) => {
    if (!Number.isSafeInteger(id) || id <= 0 || ids.has(id) ||
        typeof name !== 'string' || !name.trim() || typeof path !== 'string' || !path.trim() ||
        typeof hot !== 'boolean') invalid()
    ids.add(id)
    return { id, name, path, hot, parent: path.split(' / ').slice(0, -1).join(' / ') }
  })
  const id = data.current_area_id
  if ((id !== null && !ids.has(id)) || (ids.size === 1 && id === null) ||
      data.can_switch !== (ids.size > 1) || data.needs_selection !== (id === null && ids.size > 0)) invalid()
  const previousUnavailable = personal && data.previous_unavailable === true
  const confirmLocation = personal && data.confirm_service_location === true
  return {
    areas, id, canSwitch: data.can_switch, needsSelection: data.needs_selection,
    previousUnavailable, confirmLocation,
    notice: previousUnavailable || confirmLocation
      ? data.notice || '上次所选地区已暂停预约，新订单请先确认实际服务地点' : '',
    message: areas.length ? '' : data.message || '暂无可预约地区',
  }
}

export async function readServiceAreas(personal) {
  const options = { expectedStatus: 200 }
  const data = personal
    ? await requestForUser('areas', options)
    : await requestApp(wechatAppId(), 'public_areas', options)
  return directory(data, personal)
}

export async function saveServiceArea(id) {
  const data = await requestForUser('area_selection', {
    method: 'PATCH', data: { area_id: id }, expectedStatus: 200,
  })
  const result = directory(data, true)
  if (result.id !== id) throw new Error('地区变更未获确认')
  return result
}
