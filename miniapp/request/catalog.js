import { services, packages } from '../mock/services.js'
import { banner, channels, staff, regions } from '../mock/home.js'
import { availability } from '../utils/catalog.js'

export const scenarios = ['标准', '零地区', '单地区', '无默认', '长地名', '空分类', '停售', '停止履约', '未设天数', '缺图', '慢响应', '加载失败', '无推荐', '零天数', '未设时长', '分钟预约', '无需提前', '提前量超出范围', '无效提前量']
export function regionOptions(scene) {
  switch (scene) {
    case '零地区': return []
    case '单地区': return ['上海']
    case '长地名': return ['黔西南布依族苗族自治州', ...regions, ...Array.from({ length: 40 }, (_, i) => '示例区' + (i + 1))]
    default: return regions
  }
}

export async function previewRequest(scene) {
  await new Promise(resolve => setTimeout(resolve, scene === '慢响应' ? 1600 : 130))
  if (scene === '加载失败') throw new Error('加载失败')
}

export async function loadCatalog(region, scene) {
  await previewRequest(scene)
  const days = scene === '未设天数' ? null : scene === '零天数' ? 0 : 7
  const overrides = {
    '未设时长': { minutes: null },
    '分钟预约': { minutes: 90, lead: 45 },
    '无需提前': { lead: 0 },
    '提前量超出范围': { lead: 8 * 24 * 60 },
    '无效提前量': { lead: -1 },
  }
  const items = services.map(item => ({
    ...item, ...overrides[scene],
    feedbackRequired: ['sc-nursing','halfday'].includes(item.id),
    extra: item.id === 'halfday' ? 50 : 0,
    extraUnitMinutes: 60,
    photo: scene === '缺图' ? '' : item.photo,
    stopped: scene === '停止履约', offSale: scene === '停售',
  }))
  const categories = ['accompany','nursing','agency','sharedchild'].map((id, index) => {
    const ids = items.filter(item => item.category === id).map(item => item.id)
    return {
      id, name: ['就医陪诊','护理服务','代办服务','长者陪伴'][index],
      ids: scene === '空分类' ? [] : ids.slice(0, 1),
      children: scene === '空分类' ? [] : [{ ids }],
    }
  })
  const people = region ? staff.flatMap(person => {
    if (person.cities && !person.cities.includes(region)) return []
    if (region !== '北京' && region !== '上海' && person.avatar === 'wang') return []
    const prices = items.filter(item => person.projects.includes(item.id) && !availability(item, region, days))
    return prices.length ? [{ ...person, price: Math.min(...prices.map(item => item.price)) }] : []
  }) : []
  const home = scene === '无推荐' ? {} : { banner, channels, packages, people }
  return { region, days, categories, items, people, home }
}
