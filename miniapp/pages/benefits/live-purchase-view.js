// 只做展示转换。应付金额全部取自后台返回的整数分，页面不计算应付。
export function yuan(cents) {
  const digits = String(cents).padStart(3, '0')
  return '¥' + digits.slice(0, -2) + (digits.endsWith('00') ? '' : '.' + digits.slice(-2))
}
const MODES = { difference: '补差价升级', full: '全价办理' }
export function memberPlan(offer) {
  return {
    key: offer.target,
    name: offer.title,
    price: yuan(offer.price),
    due: offer.due === 0 ? '无需付款' : '应付 ' + yuan(offer.due),
    lines: [
      MODES[offer.mode] + '：会员价 ' + yuan(offer.price) + (offer.credit ? '，已抵 ' + yuan(offer.credit) : ''),
      '会员权益与有效期以会员中心说明为准',
    ],
  }
}
// 单独购买总价只在各组所有可选服务单价、时长完全一致时才有唯一答案，否则不对比。
function passComparison(offer) {
  const services = offer.groups.flatMap(group => group.services)
  const { price_cents: price, duration_minutes: minutes } = services[0]
  if (!services.every(service => service.price_cents === price && service.duration_minutes === minutes)) return ''
  const units = offer.groups.reduce((sum, group) => sum + group.units, 0)
  const total = price * units
  const saved = total - offer.price_cents
  if (!Number.isSafeInteger(total) || saved <= 0) return ''
  const each = offer.price_cents / units
  return '单独购买合计 ' + yuan(total) + '，套餐每次' + (Number.isInteger(each) ? ' ' : '约 ') + yuan(Math.round(each)) +
    '，节省 ' + yuan(saved)
}
export function passPlan(offer) {
  const validity = offer.activation === 'purchase'
    ? '购买后即生效，有效期 ' + offer.days + ' 天'
    : '首次使用时生效，有效期 ' + offer.days + ' 天' +
      (offer.activate_days === null ? '' : '，须在 ' + offer.activate_days + ' 天内激活')
  return {
    key: offer.id,
    name: offer.name,
    price: yuan(offer.price_cents),
    due: '',
    compare: passComparison(offer),
    lines: [
      validity,
      ...offer.groups.map(group => group.title + ' 共 ' + group.units + ' 次，可用于：' +
        group.services.map(service => service.name + '（' + service.duration_minutes + ' 分钟）').join('、')),
      offer.gift ? '支持赠送亲友' : '不支持赠送',
    ],
  }
}
export function couponOption(row) {
  return {
    id: row.id,
    name: row.name,
    detail: (row.minimum ? '满 ' + yuan(row.minimum) + ' 可用' : '无门槛') + '，减 ' + yuan(row.discount) +
      (row.points ? '' : '，不可与积分同用'),
  }
}
export function memberCost(offer) {
  return {
    name: offer.title,
    rows: [
      ['会员价', yuan(offer.price)],
      ...(offer.credit ? [['原会员费抵扣', yuan(offer.credit)]] : []),
    ],
    due: yuan(offer.due),
    action: offer.due === 0 ? '确认办理（无需付款）' : '确认办理（暂不扣款）',
  }
}
export function passCost(quote) {
  return {
    name: quote.offer.name,
    rows: [
      ['套餐价', yuan(quote.offer.price_cents)],
      ['优惠券抵扣', yuan(quote.discount_cents)],
      ['积分抵扣（' + quote.points + ' 分）', yuan(quote.offset_cents)],
    ],
    due: yuan(quote.due_cents),
    action: quote.due_cents === 0 ? '确认用权益抵扣并发卡' : '确认购卡（暂不扣款）',
  }
}
const STATES = {
  member: {
    created: '待付款', paying: '付款确认中', active: '已支付，会员已生效',
    closed: '已关闭', ended: '已结束', reconcile: '待核账',
  },
  pass: {
    reserved: '待付款', paid: '已支付', closed: '已关闭',
    retired: '已结束', refunded: '已退款', reconcile: '待核账',
  },
}
const PAYABLE = { member: ['created', 'paying'], pass: ['reserved'] }
export const successState = kind => (kind === 'member' ? 'active' : 'paid')
export function purchaseCard(kind, target, mustQuery) {
  const open = PAYABLE[kind].includes(target.state)
  return {
    name: target.name,
    number: target.number,
    state: STATES[kind][target.state],
    due: yuan(target.due),
    canPay: open && target.due > 0 && !mustQuery,
    canQuery: open || target.state === 'reconcile',
  }
}
