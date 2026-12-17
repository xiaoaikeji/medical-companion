import { workers, now, localTime } from '../mock/booking.js'
import { checkSlot, paymentId, release, terminal } from './booking.js'
import { queryAfterCashier } from './wechat-pay.js'

export const settled = (o) => ['已付款', '权益结清'].includes(o.payment)
export function updateStatus(a, o) {
  if (!settled(o) || terminal(o) || o.started) return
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
  o.checkin = null
  o.grants = {}
  o.arrived = o.code = ''
  o.version++
  o.offer = null
  release(a, o)
  return true
}
export function settle(a, o) {
  if (o.status !== '待付款') return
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
export async function checkout(a, o, i, isQuery = false) {
  if (!o || o.owner !== a.id || o.status !== '待付款' || o.busy) return
  if (o.payment === '核实中' && !isQuery) return
  if (!o.amount) {
    settle(a, o)
    return
  }
  if (!isQuery && !checkSlot(a, o).person) {
    o.review = '人员或时段已失效，请返回订单重新安排'
    return
  }
  if (!isQuery && Date.now() >= o.deadline) i = 5
  o.busy = true
  o.paymentNo ||= paymentId(a)
  try {
    const { payment, cashier } = await queryAfterCashier(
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
