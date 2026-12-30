// 分别展示原单的履约、支付和退款。取消不代表退款，权益结清也不等于现金支付。
export const states = {
  coordinating: '待客服协调', pending_payment: '待支付', pending_settlement: '待权益结清',
  pending_confirmation: '待确认', scheduled: '待服务', in_service: '服务中',
  pending_completion: '待用户确认完成', completed: '已完成', cancelled: '已取消',
}
export const payments = {
  unpaid: '未支付', paying: '支付中', paid: '已支付', covered: '权益结清',
  closed: '未付关闭', settling: '待权益结清', review: '待核账',
}
export const refunds = { none: '无退款', processing: '退款中', partial: '部分退款', full: '全部退款' }

// 请求层已核过非负安全整数，直接按分分隔，避免大额浮点舍入。
export function amount(cents) {
  const digits = String(cents).padStart(3, '0')
  return digits.slice(0, -2) + (digits.endsWith('00') ? '' : '.' + digits.slice(-2))
}
