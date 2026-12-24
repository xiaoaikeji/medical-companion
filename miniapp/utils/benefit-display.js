import { money } from './format.js'

// 保留原流水类型和金额，只转换用户看到的说明。
export function pointEntry(row) {
  const type = { 锁定: '冻结', 解锁: '解冻' }[row.type] || row.type
  const quantity = row.spent ? row.spent + ' 分' : (row.amount > 0 ? '+' : '') + row.amount
  const balance = row.balance < 0 ? '待补 ' + -row.balance : '可用余额 ' + row.balance
  return { ...row, type, quantity, balance }
}

export function cardLabel(card) {
  if (card.id === 'heart' || card.id === 'first') return '体验样卡'
  return '卡号 ' + card.id
}

export function pointsUnavailable(plan, item, balance) {
  if (plan.reason) return '请重选结算方式'
  if (plan.pass) return '使用次卡不再抵扣积分'
  if (item.pointsEnabled === false || item.pointsCap === 0 || item.pointsRate === 0)
    return '本项目未开放积分抵扣'
  if (!plan.combine) return '该优惠不能与积分同用'
  if (balance <= 0) return '暂无可用积分'
  if (!plan.max) return plan.amount ? '本次可抵金额不足 0.01 元' : '本次无需支付'
  return ''
}

export const discount = level => level.off
  ? '指定服务满' + money(level.minimum) + '元减' + money(level.off) + '元'
  : '暂无指定服务减免'

export const couponPast = (c, now) => !!c.used || (!c.held && c.expires <= now)
export const couponState = (c, now) =>
  c.used ? '已使用' : c.held ? '已占用' : c.expires <= now ? '已过期' : ''
