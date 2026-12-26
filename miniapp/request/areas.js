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

// 只查询已登录用户指定的服务地区。院区的实际区县可能是该地区的下级。
export async function readHospitals({ areaId, keyword = '', page = 1 }) {
  if (!Number.isSafeInteger(areaId) || areaId <= 0) throw new Error('请先选择服务地区')
  if (!Number.isInteger(page) || page < 1 || page > 1000000) throw new Error('请重新查询医院')
  const q = Array.from(keyword.trim()).slice(0, 200).join('')
  const data = await requestForUser('hospitals', {
    data: { area_id: areaId, q, page }, expectedStatus: 200,
  })
  const invalid = () => { throw new Error('院区信息未获确认，请重新加载') }
  if (!Array.isArray(data?.items) || typeof data.has_more !== 'boolean' || data.items.length > 20) invalid()
  const { status, items, has_more: hasMore } = data
  if (status !== 'closed' && data.page !== page) invalid()
  const result = { areaId, keyword: q, page, status, hasMore }
  if (status === 'closed' || status === 'empty') {
    if (items.length || hasMore) invalid()
    const fallback = status === 'closed' ? '医院列表暂未开启，请联系客服核实' : '找不到医院，可手动填写医院全名和院区信息'
    return { ...result, items: [], message: data.message || fallback }
  }
  if (status !== 'open' || !items.length || (hasMore && items.length !== 20)) invalid()
  const ids = new Set()
  const rows = items.map(item => {
    if (!item || !Number.isSafeInteger(item.id) || item.id <= 0 || ids.has(item.id) ||
        !Number.isSafeInteger(item.area_id) || item.area_id <= 0 ||
        ![item.name, item.address, item.area_name].every(value => typeof value === 'string' && value.trim())) invalid()
    ids.add(item.id)
    return { id: item.id, name: item.name, address: item.address, areaId: item.area_id, areaName: item.area_name }
  })
  return { ...result, items: rows, message: '' }
}
