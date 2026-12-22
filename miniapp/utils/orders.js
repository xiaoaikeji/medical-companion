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
  return { ...row, coordinating, canPay, arrangement, amountLabel: (cents / 100).toFixed(2) }
}

export function identityMenu(app, open, allowed) {
  if (allowed) return { income: true, badge: app.rest ? '休息中' : '接单中' }
  if (!app) return open ? { title: '服务人员入驻', badge: '招募中' } : {}
  if (app.deleted) return { income: !!app.week }
  if (app.disabled) return { title: '服务人员资格', badge: '已停用', income: true }
  if (app.status === '已驳回') return { title: '补交入驻资料', badge: '已驳回' }
  return { title: '申请进度', badge: app.bound ? app.status : '待绑定' }
}
