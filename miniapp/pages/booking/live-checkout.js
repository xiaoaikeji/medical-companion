import { amount } from '../orders/display.js'
import { localTime } from '@/utils/format.js'

export const currency = cents => '¥' + amount(cents)

const messages = new Set([
  '本次不能同时使用该券和积分', '本次暂无可抵扣的积分', '请核对卡的有效期、项目和余次',
  '用卡前请先确定服务开始时间', '请核对券的使用范围、门槛和有效期', '本次不满足会员减免条件',
])
const explanation = text => messages.has(text) ? text : '该选项暂不可用'

export function bookingKey() {
  const part = () => Math.random().toString(36).slice(2, 12).padEnd(10, '0')
  return 'appt_' + Date.now().toString(36) + '_' + part() + part()
}

function label(selection, quote) {
  switch (selection.choice) {
    case 'card': return quote ? quote.card_name + ' · ' + quote.group : '次卡'
    case 'coupon': return quote ? quote.coupon_name : '优惠券'
    case 'member': return '会员优惠'
    default: return '单次付费'
  }
}

function display(entry, id) {
  const { selection: s, quote: q } = entry
  const name = label(s, q)
  if (!q) return { id, label: name, reason: explanation(entry.error), info: explanation(entry.error) }
  const pass = s.choice === 'card'
  const info = []
  if (pass) info.push('剩余 ' + q.remaining + ' 次，本次使用 1 次')
  if (q.discount_cents) info.push('优惠 ' + currency(q.discount_cents))
  if (q.points) info.push(q.points + ' 积分抵 ' + currency(q.offset_cents))
  if (q.expires_at) info.push((pass && !q.activated ? '激活期限 ' : '有效期至 ') + localTime(Date.parse(q.expires_at)))
  if (q.payment_minutes) info.push('付款时限 ' + q.payment_minutes + ' 分钟')
  return {
    id, label: name, info: info.join(' · '), reason: '', pass, coupon: s.choice === 'coupon',
    amount: q.payable_cents, off: q.discount_cents, credit: q.offset_cents,
    points: q.points, available: q.available_points,
  }
}

// 服务器可能按应付排序。积分开关只能在同一结算项的两份真实报价之间切换。
export function checkoutPlans(options, price) {
  const groups = new Map()
  for (const entry of [...options.cash, ...options.cards]) {
    const s = entry.selection
    const key = JSON.stringify([s.choice, s.coupon_id, s.card_id, s.bucket])
    if (entry.quote && entry.quote.price_cents !== price) throw Error()
    if (!groups.has(key)) groups.set(key, { id: groups.size + 1 })
    const plan = groups.get(key)
    const field = s.use_points ? 'points' : 'base'
    if (plan[field]) throw Error()
    plan[field] = entry
  }
  const plans = [...groups.values()]
  if (plans.some(plan => !plan.base || (plan.points && !plan.base.quote))) throw Error()
  return plans
}

export function trialView(plans, selected = null, usePoints = false) {
  const choices = plans.map(plan => display(plan.base, plan.id))
  const option = selected && (usePoints ? selected.points : selected.base)
  const total = option ? display(option, selected.id) : { reason: '请选择结算方式' }
  return { choices, total, usePoints, canToggle: !!selected?.points?.quote,
    pointReason: selected?.points?.error ? explanation(selected.points.error) : '' }
}

export function verifiedPreview(preview, entry, id) {
  // The request layer projects both quotes in the same field order.
  if (!entry?.quote || preview.coordinating || JSON.stringify(preview.quote) !== JSON.stringify(entry.quote)) {
    throw Error()
  }
  return display(entry, id)
}

// 本页只发首次提交。服务端允许同键重读后续状态，但本页不会重放这笔请求。
export function initialReceipt(result, draft, preview) {
  const due = preview.quote.payable_cents
  if (result.scheduled_at !== draft.values.at || result.amount_due !== due ||
      (due > 0 ? result.status !== 'pending_payment' || result.payment_status !== 'unpaid' || !result.expires_at :
        result.status !== 'pending_settlement' || result.payment_status !== 'settling' || result.expires_at !== null)) {
    throw Error()
  }
  return { number: result.number, title: due > 0 ? '预约已提交，待支付' : '预约已提交，待权益结清' }
}
