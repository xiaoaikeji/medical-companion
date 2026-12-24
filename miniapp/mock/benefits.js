import { packages } from './services.js'
import { now } from './booking.js'
import { day } from '../utils/format.js'

// Preview configuration only. Prices below are cents, except for the existing catalog.
export const levels = [
  { name: '普通会员', rank: 0 },
  ...['白银会员', '黄金会员', '钻石会员'].map((name, i) => ({
    name,
    rank: i + 1,
    purchaseEnabled: true,
    price: [3900, 9900, 19900][i],
    count: [2, 5, 10][i],
    amount: [50000, 100000, 200000][i],
    minimum: i ? 30000 : 20000,
    off: i ? 3000 : 1000,
    enabled: true,
  })),
]
const group = (key, name, ids, total, minutes, reference) => ({ key, name, ids, total, minutes, reference })
const visits = (n) => group('care', '就医陪诊', ['halfday', 'checkup'], n, 240)
const rules = [
  { id: 'trial', groups: [group('short', '体验陪诊', ['halfday'], 1, 120)], limit: 1, days: 30 },
  { id: 'three', groups: [visits(3)], months: 6, giftable: true, activateDays: 30, pointsEnabled: true },
  {
    id: 'six',
    groups: [group('half', '半天陪诊', ['halfday'], 6, 240)],
    months: 12,
    giftable: true,
    activateDays: 60,
  },
  { id: 'year', groups: [group('visit', '定期探访', ['sc-cognitive'], 12, 120)], months: 12 },
]
export function createMarket() {
  return {
    serial: 0,
    basis: 'count',
    pointDays: 365,
    levels: levels.map((x) => ({ ...x })),
    mode: '补差',
    sales: [],
    gifts: [],
    claims: [],
    giftHours: 24,
    plans: [
      ...packages.map((p, i) => ({ ...p, ...rules[i], price: p.price * 100, stock: 100, enabled: true })),
      {
        id: 'mix',
        name: '陪诊与代取报告组合卡',
        desc: '两组独立计次',
        price: 90000,
        photo: packages[2].photo,
        unit: '5次',
        months: 6,
        stock: 20,
        enabled: true,
        groups: [
          group('care', '半天陪诊', ['halfday'], 3, 240, 30000),
          group('report', '代取报告', ['report'], 2, 60, 5000),
        ],
      },
    ],
    activities: [
      {
        id: 'service',
        name: '就医服务满减券',
        scope: '全场单次服务',
        services: true,
        minimum: 20000,
        off: 3000,
        combine: false,
        limit: 1,
        stock: 100,
      },
      {
        id: 'pass',
        name: '陪诊3次卡专享券',
        scope: '仅购陪诊3次卡',
        plans: ['three'],
        minimum: 0,
        off: 1000,
        combine: true,
        limit: 1,
        stock: 20,
      },
    ].map((c) => ({
      ...c,
      channels: ['主动领取', '指定发放', '新人'],
      until: now + 30 * day,
      validDays: 7,
      enabled: true,
    })),
  }
}
