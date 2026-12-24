import { money } from './format.js'

// 只调整订单的显示精度，保留以分计的原交易金额。
export const orderMoney = cents => Number.isSafeInteger(cents)
  ? money(cents).replace(/(\.\d)0$/, '$1') : '待核实'
export const badgeText = count => count > 99 ? '99+' : count > 0 ? String(count) : ''
export const filters = ['全部', '待付款', '待服务', '服务中', '已完成', '待客服协调', '待确认', '待用户确认完成', '已取消']
export function ownOrders(orders, owner, filter = '全部') {
  return owner ? orders.filter(order => order.owner === owner && (filter === '全部' || order.status === filter)) : []
}

// 支付前的指定意向不等于人员已收到邀请。
export function orderCard(row) {
  const coordinating = row.status === '待客服协调'
  const canPay = row.status === '待付款'
  let arrangement = row.person
  if (coordinating) arrangement = '客服正在协调人员'
  else if (canPay) arrangement = row.requestedPerson
    ? '已指定' + row.requestedPerson + '，付款后通知接单'
    : '付款后由客服派单'
  else if (row.status === '待确认' && !row.person) arrangement = '已付款，待客服派单'
  if (canPay && row.item && !row.start) arrangement='结清后补时间，再确认人员'
  if (row.status==='待确认' && row.item) {
    arrangement = row.assigned ? row.person+'已接单 · 待补材料' : !row.start ? '待补服务时间' :
      row.hold ? (row.invitation?.name || row.requestedPerson)+' · 已邀请，待接单' : '已结清，待客服派单'
  }
  if (row.status==='已取消') arrangement=row.withdrawn?'协调已关闭，未收费':'安排已取消'
  const cents = coordinating ? row.estimate : row.amount
  // 列表只接收摘要，不暴露家庭档案、联系方式、验证码、门牌、反馈或授权。
  const { no, status, name, type, time, created, payment, refund, region } = row
  const atHome = ['nursing', 'sharedchild'].includes(row.item?.category) || row.item?.id === 'chronic'
  const location = atHome ? (region || '') + ' · 上门服务' : row.location
  const patient = row.patient ? Array.from(row.patient)[0] + (row.patient.length > 1 ? '＊' : '') : ''
  const pending = row.refunds?.find(r => !r.closed)
  const extra = row.segments?.find(x => x.refund)
  const base = pending?.status || refund
  const progress = [pending ? (row.quote?.pass ? '退次 · ' : row.amount ? '退款 · ' : '权益 · ') + base : refund,
    extra && '加时 · ' + extra.refund].filter(Boolean).join(' / ')
  return {
    no, status, name, type, time, created, payment, refund, progress, location, patient,
    coordinating, canPay, arrangement, deadline: row.deadline, amountLabel: orderMoney(cents),
    next: nextAction(row),
  }
}

function nextAction(o) {
  if (o.cancelReview) return '取消核实中'
  if (o.status === '待客服协调') return o.offer ? '答复方案' : '查看协调'
  if (o.change) return o.change.approved ? '确认变更' : '查看变更'
  if (o.status === '待确认' && o.assigned && o.requirements?.length) return '核对材料'
  if (o.status === '待服务' && o.arrived) return '核实到场'
  if (o.status === '服务中') return o.extra ? '查看加时' : '服务进度'
  if (o.status === '待用户确认完成') return o.issues?.length ? '查看进度' : '确认完成'
  if (o.refund || o.segments?.some(s => s.refund)) return '查看退款'
  if (o.status === '已完成' && o.finishedBy && !o.rating) return '查看评价'
  return '查看详情'

}

export function identityMenu(app, open, allowed) {
  if (allowed) return { income: true, badge: app.rest ? '休息中' : '接单中' }
  if (!app) return open ? { title: '服务人员入驻', badge: '招募中' } : {}
  if (app.deleted) return { income: !!app.week }
  if (app.disabled) return { title: '服务人员资格', badge: '已停用', income: true }
  if (app.status === '已驳回') return { title: '补交入驻资料', badge: '已驳回' }
  return { title: '申请进度', badge: app.bound ? app.status : '待绑定' }
}
