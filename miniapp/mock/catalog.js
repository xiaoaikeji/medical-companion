import { services, packages } from './services.js'
import { banner, channels, regions, staff } from './home.js'

export const scenarios = ['标准', '零地区', '单地区', '无默认', '长地名', '空分类', '停售', '停止履约', '未设天数', '缺图', '慢响应', '加载失败', '无推荐', '零天数', '未设时长', '分钟预约', '无需提前', '提前量超出范围', '无效提前量', '长姓名与项目', '无可指定人员', '人员休息']
// 只给预览的两级选择器分组。没有开放的城市不能加入可选择列表。
export const cityProvinces = {
  北京: '北京', 上海: '上海', 广州: '广东', 深圳: '广东', 成都: '四川', 西安: '陕西',
  杭州: '浙江', 郑州: '河南', 武汉: '湖北', 长沙: '湖南', 重庆: '重庆', 黔西南布依族苗族自治州: '贵州',
}
export const unopenedCity = '苏州'

export function regionOptions(scene) {
  switch (scene) {
    case '零地区': return []
    case '单地区': return ['上海']
    case '长地名': return ['黔西南布依族苗族自治州', ...regions, ...Array.from({ length: 40 }, (_, i) => '示例区' + (i + 1))]
    default: return regions
  }
}

export function catalogSample(region, scene) {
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
    name: scene === '长姓名与项目' && item.id === 'halfday' ? '半天陪诊（院内多科室检查与就医流程引导）' : item.name,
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
  const home = scene === '无推荐' ? null : { banner, channels, packages }
  const candidates = staff.filter(person =>
    person.avatar !== 'wang' || region === '北京' || region === '上海').map(person => ({
      ...person,
      ...(scene === '缺图' ? { avatar: '' } : {}),
      ...(scene === '长姓名与项目' && person.id === 'chen'
        ? { name: '阿依古丽·阿卜杜热合曼', title: '老年人多科室就医陪同服务专员' } : {}),
    }))
  return { days, items, categories, home, candidates }
}
