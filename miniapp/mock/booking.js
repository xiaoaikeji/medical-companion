import { staff } from './home.js'

// 联合验收使用固定业务时钟。支付倒计时只使用实际经过的秒数。
export const now = Date.parse('2026-12-17T09:00:00+08:00')
export const minute = 60000
export const day = 1440 * minute
export const localTime = (ms) =>
  ms ? new Date(ms + 480 * minute).toISOString().slice(0, 16).replace('T', ' ') : '时间待补'
export const money = (cents) => (cents / 100).toFixed(2).replace(/\.00$/, '')
export const formatTime = (ms) => localTime(ms).slice(5)
const districtFor = (region, index) => ({
  上海: ['浦东新区','徐汇区'],
  北京: ['朝阳区','海淀区'],
}[region]?.[index] || '')
export const hospitalList = (region) =>
  ['东', '西'].map((side, i) => ({
    id: region + side,
    name: '市第一人民医院 · ' + side + '院区',
    district: districtFor(region,i),
    address: region + ' · ' + districtFor(region,i) + (i ? ' 文康路' : ' 安康路') + '（模拟）',
  }))
export const workers = [
  ...staff.map((p) => ({
    ...p,
    languages: p.id === 'lin' ? ['日语'] : ['英语'],
    user: 'staff-' + p.id,
    district: p.id === 'zhao' ? '浦东新区' : '',
    districts: p.id === 'zhao' ? {上海:'浦东新区',北京:'朝阳区'} : undefined,
    daily: [[480, 1200]],
  })),
  {
    id: 'lu',
    name: '卢老师',
    user: 'staff-lu',
    daily: [[0, 1440]],
    languages: ['英语'],
    medical: true,
    projects: [
      'fullday',
      'emergency',
      'specialist',
      'booking',
      'medicine',
      'home-nursing',
      'post-op',
      'elder-care',
      'chronic-care',
      'sc-talk',
      'sc-deep',
      'sc-hobby',
      'sc-festival',
      'sc-cognitive',
      'sc-nursing',
    ],
  },
]
export const simulation = [
  '正常排班',
  '填入虚构联系人与事项',
  '无人可接',
  '指定人员临时无空',
  '资质提前到期',
  '前单赶路不足',
  '仅有下单人本人',
  '模拟会员、券和积分',
  '原券失效',
  '提交时变价',
  '提交超时',
  '当前时间前进一分钟',
  '次卡过期',
  '提交失败',
  '慢响应',
  '下一单占用',
  '资料加载失败',
  '要求验证账号手机',
  '不要求验证账号手机',
]
export const labels = { accompany: '就医陪诊', agency: '代办服务', nursing: '护理服务', sharedchild: '长者陪伴' }
export const documents = { identity: '身份证', medical: '医保卡' }
export function benefits(a) {
  a.member = true
  a.points = 3000
  if (!a.coupons.length)
    a.coupons.push({ id: 'c30', name: '服务券减30元', off: 3000, combine: false, expires: now + day })
}
export function demoPasses() {
  return [
    {
      id: 'heart',
      name: '孝心6次卡',
      group: '半天陪诊组',
      ids: ['halfday'],
      count: 4,
      used: 2,
      held: 0,
      expires: now + 6 * day,
    },
    {
      id: 'first',
      name: '体验卡',
      group: '体验组',
      ids: ['trial'],
      count: 1,
      held: 0,
      used: 0,
      expires: now + 4 * day,
    },
  ]
}
