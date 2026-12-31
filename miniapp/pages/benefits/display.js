import { day, localTime, money } from '@/utils/format.js'

const sources = { basic: '注册获得', auto: '自动升级', paid: '付费升级', gift: '赠送获得', manual: '人工调整' }
const purchases = { created: '待付款', paying: '支付中', active: '已生效', closed: '已关闭', ended: '已结束', reconcile: '待核账' }
const refunds = { none: '暂无退款', processing: '退款处理中', partial: '已部分退款', full: '已全额退款' }
const operations = {
  grant: '赠送', manual_add: '人工增加', manual_sub: '人工扣减', hold: '冻结', release: '解冻',
  spend: '冻结转抵扣', return: '退回', revoke: '扣回', expire: '过期',
}
const scopes = { all: '全部单次服务', category: '指定服务分类', items: '指定服务', plans: '指定套餐' }
const statuses = { available: '可使用', future: '未生效', expired: '已过期', held: '已占用', used: '已使用', replaced: '已补发替换' }

const time = value => localTime(Date.parse(value))
const signed = value => value > 0 ? '+' + value : String(value)

export function membershipView(row) {
  const { progress, basis, next_level: next } = row
  const amount = basis === 'amount'
  if (next && row.remaining !== Math.max(0, next[basis] - progress[basis])) throw Error()
  return {
    name: row.level.name, source: sources[row.source],
    stats: '有效服务 ' + progress.count + ' 次 · 累计消费 ¥' + money(progress.amount) + ' · 按' + (amount ? '消费' : '次数') + '升级',
    distance: next ? '距' + next.name + '还差 ' + (amount ? '¥' + money(row.remaining) : row.remaining + ' 次有效服务')
      : '当前没有更高的自动升级等级',
    percent: next ? Math.min(100, progress[basis] * 100 / next[basis]) : null,
    offers: row.offers.map(item => ({
      key: item.target, title: item.title, due: '¥' + money(item.due),
      terms: item.mode === 'full' ? '全价升级' : '原价 ¥' + money(item.price) + ' · 已抵 ¥' + money(item.credit),
    })),
  }
}

export function purchaseView(row) {
  return {
    id: row.id, number: row.number, title: row.title, created: time(row.created_at),
    status: purchases[row.state], state: row.state, due: '¥' + money(row.due),
    action: row.state === 'created' ? '继续付款' : ['paying', 'reconcile'].includes(row.state) ? '核对付款结果' : '',
    pricing: '原价 ¥' + money(row.price) + ' · 抵扣 ¥' + money(row.credit) + ' · 应付 ¥' + money(row.due),
    paid: row.paid === null ? '暂无实付记录' : '实付 ¥' + money(row.paid),
    refund: refunds[row.refund_status] + (row.refunded ? ' · 已退 ¥' + money(row.refunded) : ''),
  }
}

export function operationView(row) {
  return {
    id: row.id, name: operations[row.kind], at: time(row.created_at), kind: row.kind, amount: row.amount,
    change: '账面积分变动 ' + signed(row.balance_delta) + ' · 冻结变动 ' + signed(row.held_delta),
    note: row.kind === 'spend' ? '从冻结积分抵扣，不重复减少可用积分。' :
      row.kind === 'return' && row.amount > row.balance_delta ? '本次实际入账 ' + row.balance_delta + ' 分' : '',
  }
}

export function batchView(row) {
  return {
    id: row.id, name: operations[row.kind], at: time(row.created_at), available: row.available, held: row.held,
    expires: row.expires_at ? Date.parse(row.expires_at) : null,
    period: row.expires_at ? time(row.expires_at) + ' 到期' : '长期有效',
  }
}

export function dueSoon(row, now) {
  return row.available > 0 && row.expires > now && row.expires - now <= 30 * day
}

export function couponView(row) {
  return {
    id: row.id, name: row.name, scope: scopes[row.scope],
    threshold: row.minimum ? '满 ' + money(row.minimum) + ' 元' : '无门槛',
    discount: money(row.discount), points: row.points ? '可与积分同用' : '不可叠加积分',
    period: row.days ? '领取后 ' + row.days + ' 天有效' : time(row.starts_at) + ' 至 ' + time(row.expires_at),
    claimPeriod: [row.days && '预计 ' + time(row.expires_at) + ' 到期', row.claim_from && time(row.claim_from) + ' 起领',
      row.claim_until && time(row.claim_until) + ' 截止领取']
      .filter(Boolean).join(' · '),
    names: row.scope_names?.join('、') || '', state: row.status, status: statuses[row.status],
  }
}
