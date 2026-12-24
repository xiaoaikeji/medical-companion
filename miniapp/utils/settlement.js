import {
  resolvePoints,
  accrue,
  availability,
  issue,
  feeQuote,
  nextId,
  mine,
  refreshAccount,
  when,
} from './benefits.js'
import { workers, now } from '../mock/booking.js'
import { localTime } from './format.js'
import { quote, occupy, samePrice, checkSlot, paymentId, release, terminal } from './booking.js'
import { queryAfterCashier } from './wechat-pay.js'

import { cancelBenefits } from './refunds.js'
export const settled = (o) => ['已付款', '权益结清'].includes(o.payment)
export function updateStatus(a, o) {
  if (o.kind || !settled(o) || terminal(o) || o.started) return
  const p = a.family.find((x) => x.id === o.patientId)
  const ready = o.requirements.every((k) => p?.documents[k] && o.grants[k] === o.assigned)
  o.status = o.assigned && o.start && ready ? '待服务' : '待确认'
}
export function retire(o, result, reason = '', at = Date.now()) {
  if (!o.invitation) return
  ;(o.rounds ||= []).push({ ...o.invitation, result, reason, at })
  o.invitation = null
  o.hold = ''
}
export function withdraw(o, round, result = '已撤回', reason = '', at = Date.now()) {
  const r = o.invitation
  if (!r || r.id !== round || o.assigned || o.status !== '待确认') return '邀请已失效'
  if (at >= r.until) result = '已超时'
  else if (result === '已超时') return '尚未到期'
  retire(o, result, reason, at)
  o.version++
  o.review = '邀请' + result + '，待客服重新协调'
}
export function expireInvitation(o, at = Date.now()) {
  if (o.invitation && o.invitation.until <= at) withdraw(o, o.invitation.id, '已超时', '', at)
}
export function dispatch(a, o, id, at = Date.now()) {
  expireInvitation(o, at)
  if (!settled(o) || !o.start || o.assigned || o.invitation || o.status !== '待确认' || !id || o.cancelReview)
    return '当前不能派单，请核对付款、时间和邀请状态'
  if ((o.requested && o.requested !== id) || (o.needsConsent && o.confirmedWorker !== id))
    return '需先取得下单人确认'
  const s = checkSlot(a, { ...o, requested: id })
  if (!s.person) return '资格、排班或时段已变化，待客服协调'
  o.hold = id
  o.invitation = {
    id: (o.rounds?.length || 0) + 1,
    staff: id,
    name: s.person.name,
    at,
    until: at + (a.inviteMinutes ?? 15) * 60000,
  }
  o.review = ''
}
export function invite(a, o) {
  if (!settled(o) || terminal(o) || o.assigned || o.invitation) return
  o.hold = ''
  updateStatus(a, o)
  if (o.requested && o.start) o.review = dispatch(a, o, o.requested) || ''
}
export function closeOrder(a, o) {
  if (o.busy) return false
  if (terminal(o) || o.started || o.payment === '核实中') return false
  if (o.status === '待客服协调') {
    o.withdrawn = true
    o.amount = 0
  }
  if (settled(o) && o.amount) o.refund = '退款处理中'
  else if (!settled(o)) o.payment = '已关闭'
  retire(o, '已取消')
  o.cancelledAt = a.time?.() || Date.now()
  o.status = '已取消'
  if (o.change) {
    o.change = null
    o.review = ''
  }
  o.checkin = null
  o.grants = {}
  o.arrived = o.code = ''
  o.version++
  o.offer = null
  release(a, o)
  if (a.market && settled(o) && !o.kind && !o.quote.pass && !o.legacy) cancelBenefits(a, o)
  return true
}
export function settle(a, o) {
  if (o.status !== '待付款') return
  if (o.kind) {
    if (!mine(a).includes(o)) return
    if (o.kind === 'fee' && !samePrice(feeQuote(a, o.item.rank), o.quote)) {
      o.review = '资格或抵扣已变化，原款交客服核实'
      o.payment = '核实中'
      return
    }
    if (o.kind === 'card') issue(a, o)
    else a.level = { rank: o.item.rank, no: o.no, source: '付费升级' }
    o.payment = o.amount ? '已付款' : '权益结清'
    o.status = '已完成'
    o.deadline = 0
    o.completedAt = when(a)
    resolvePoints(a, o, true)
    accrue(a, o)
    return
  }
  resolvePoints(a, o, true)
  o.payment = o.amount ? '已付款' : '权益结清'
  o.status = '待确认'
  o.deadline = 0
  invite(a, o)
}
export const channels = [
  '模拟支付成功',
  '取消收银台',
  '查单未付',
  '支付失败',
  '查款核实中',
  '已确认关单',
  '取消返回但查到已付',
]
// 只查原交易。默认没有新结果，必须有明确的本地查款结果才能变成已付。
export const queryChannels = ['仍在核实', '确认已付', '查到未付', '确认未付并关单']
export function queryOriginal(a, o, choice = 0) {
  const result = [4, 0, 2, 5][choice] ?? 4
  // 从未打开过收银台就不存在可查的微信交易，超时仅关闭本地未付单。
  if (!o?.amount || (!o.paymentNo && Date.now() < o.deadline)) return
  return checkout(a, o, o.paymentNo ? result : 5, true)
}
export async function checkout(a, o, i, isQuery = false) {
  if (!o || o.owner !== a.id || o.status !== '待付款' || o.busy) return
  if (!o.kind && !a.orders.includes(o)) return
  if (isQuery && !o.paymentNo && (i !== 5 || Date.now() < o.deadline)) return
  if (o.payment === '核实中' && !isQuery) return
  if (!o.amount) {
    if (!o.kind && !checkSlot(a, o).person) return
    settle(a, o)
    return
  }
  if (o.kind && !mine(a).includes(o)) return
  if (!isQuery && Date.now() >= o.deadline) return queryOriginal(a, o)
  if (!isQuery && o.kind === 'fee' && !samePrice(feeQuote(a, o.item.rank), o.quote)) {
    o.review = '资格已变化，请核对原单后重新选择'
    return
  }
  if (!o.kind && !isQuery && !checkSlot(a, o).person) {
    o.review = '人员或时段已失效，请返回订单重新安排'
    return
  }
  o.busy = true
  if (!isQuery) o.paymentNo ||= paymentId(a)
  try {
    const { payment, cashier } = await queryAfterCashier(
      // 收银台回调只描述操作，支付状态取模拟查单结果。
      [1, 6].includes(i) ? 'cancelled' : i === 3 ? 'failed' : 'returned',
      o.paymentNo,
      async (id) =>
        id === o.paymentNo
          ? ['paid', 'unpaid', 'unpaid', 'unpaid', 'unknown', 'closed', 'paid'][i]
          : 'unknown',
    )
    if (o.status !== '待付款') return
    if (payment === 'paid') settle(a, o)
    else if (payment === 'closed') {
      o.payment = '未付'
      o.busy = false
      closeOrder(a, o)
    } else o.payment = payment === 'unpaid' ? '未付' : '核实中'
    o.result =
      payment === 'unpaid' ? { cancelled: '已取消支付', failed: '支付失败' }[cashier] || '尚未付款' : ''
  } finally {
    o.busy = false
  }
}
export function accept(a, o, actor, round, at = Date.now()) {
  if (!settled(o) || o.status !== '待确认' || o.assigned || !o.start || o.cancelReview)
    return '请先结清并确认服务时间'
  if (!actor || !round || !a.orders.includes(o) || a.id !== o.owner) return '邀请已失效'
  expireInvitation(o, at)
  const r = o.invitation
  if (!r || r.staff !== actor || r.id !== round) return '邀请已失效'
  const s = checkSlot(a, { ...o, requested: actor })
  if (!s.person) return '当前人选不可用，请联系平台'
  retire(o, '已接单', '', at)
  o.hold = o.assigned = s.person.id
  o.person = s.person.name
  o.acceptedAt = at
  o.needsConsent = false
  o.review = ''
  if (o.item.category === 'agency') {
    if (o.location === o.region + ' · 待核实') o.location = o.region + ' · 客服已核实交接点'
    if (!o.materialsReviewed) o.requirements = ['identity']
    o.materialDeadline = localTime(o.start)
  }
  updateStatus(a, o)
}

// 兼容第一批只含列表字段的历史样例，保留原成交金额及展示时间。
export function restoreSamples(account, services) {
  for (const o of account.orders) {
    if (o.item) continue
    const item = services.find((x) => x.name === o.name || (o.name === '代取报告' && x.id === 'report'))
    if (!item) continue
    const due = ['待客服协调', '待付款'].includes(o.status)
    const amount = o.amount ?? o.estimate
    const id = workers.find((p) => p.name === o.person)?.id
    Object.assign(o, {
      legacy: true,
      item: { ...item, price: amount / 100 },
      price: amount,
      region: '上海',
      days: 7,
      version: 1,
      patient: '小艾',
      start: Date.parse(o.time.replace(' ', 'T') + ':00+08:00'),
      app: '小艾陪诊',
      assigned: id,
      hold: id,
      payment: due ? '未付' : '已付款',
      deadline: o.status === '待付款' ? Date.now() + 900000 : 0,
      grants: {},
      requirements: [],
      segments: [],
      issues: [],
      changes: [],
      quote: { amount, price: amount, off: 0, points: 0, credit: 0 },
      completeAt: o.status === '待用户确认完成' ? Date.now() + 86400000 : 0,
      offset: Math.floor((Date.parse(o.created.replace(' ', 'T') + ':00+08:00') - now) / 60000),
    })
  }
}

// Service orders and non-service purchases share the cashier, but never share scheduling.
export function purchase(a, kind, id, shown, key, plan = '', usePoints = true) {
  const prior = mine(a).find((o) => o.key === key)
  if (prior) return { order: prior }
  refreshAccount(a)
  const m = a.market,
    fee = kind === 'fee'
  const item = fee ? m.levels[id] : m.plans.find((p) => p.id === id)
  if (!item || !key || (!fee && kind !== 'card')) return { error: '方案已变化' }
  const pending = mine(a).find((o) => o.status === '待付款' && o.kind === kind && (fee || o.item.id === id))
  if (pending) return { order: pending }
  const reason = !fee && availability(a, item).reason
  if (reason) return { error: reason }
  const q = fee ? feeQuote(a, +id) : quote(a, { kind, item, price: item.price, plan, usePoints })
  if (q.reason || !samePrice(q, shown)) return { error: q.reason || '金额或资格已变化，请重新确认' }
  const o = {
    kind,
    key,
    owner: a.id,
    name: item.name,
    no: nextId(m, fee ? 'M' : 'T'),
    item: JSON.parse(JSON.stringify(item)),
    previous: { ...a.level },
    price: item.price,
    created: localTime(when(a)),
    grants: {},
    version: 1,
    issues: [],
    segments: [],
  }
  occupy(a, o, q)
  m.sales.unshift(o)
  const order = m.sales[0]
  if (!q.amount) settle(a, order)
  return { order }
}
