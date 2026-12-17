import { checkSlot, finish, paymentId, terminal } from './booking.js'
import { settled, updateStatus, closeOrder } from './settlement.js'
import { minute } from '../mock/booking.js'

export function arrive(a, o, actual = o.start) {
  updateStatus(a, o)
  if (o.status !== '待服务' || !o.assigned || o.cancelReview) return '先确认人员、时间和材料'
  if (!o.arrived) {
    o.arrived = actual
    o.late = Math.max(0, Math.floor((actual - o.start) / minute))
    o.code = String(100000 + Math.floor(Math.random() * 900000))
  }
}
export function startService(a, o, version, code, assisted = false, actual = o.arrived) {
  updateStatus(a, o)
  if (o.status !== '待服务' || !o.arrived || o.cancelReview || !o.assigned || !o.location || !settled(o))
    return '未达到开始条件，请核对签到及所需资料'
  if (version !== o.version || !o.code || (!assisted && o.code !== code))
    return '本次验证未通过，原安排验证码无效'
  if (actual < o.arrived || !checkSlot(a, { ...o, started: actual }, 0, true).person)
    return '履约人员或时段已失效，请联系客服'
  const pass = a.passes.find((p) => p.id === o.quote.pass)
  if (o.quote.pass) {
    if (!pass || pass.held < 1 || pass.frozen || o.start > pass.expires) return '次卡需重新核实'
    pass.held--
    pass.used++
    o.used = true
  }
  if (assisted) o.assistance = { at: actual, by: '本地客服', reason: o.help?.reason || '无法取得验证码' }
  o.code = ''
  o.started = actual
  o.help = null
  o.exit = null
  o.status = '服务中'
  o.method = assisted ? '客服核实双方身份及到场后协助开始' : '验证码验证通过'
  o.change = null
}
export function requestExtra(a, o, units, by) {
  const unit = o.item.extraUnitMinutes ?? 60
  if (
    o.status !== '服务中' ||
    !o.item.extra ||
    o.extra ||
    !Number.isSafeInteger(units) ||
    units <= 0 ||
    !['人员', '下单人'].includes(by) ||
    !Number.isSafeInteger(unit) ||
    unit < 1 ||
    o.handover?.status === '待客服交接'
  )
    return '当前不可加时'
  const minutes = units * unit
  if (!Number.isSafeInteger(minutes) || minutes > (Number.MAX_SAFE_INTEGER - finish(o)) / minute)
    return '请核对加时时长'
  if (!checkSlot(a, o, minutes, true).person) return '时段冲突，原结束时间不变'
  o.extra = { minutes, by, amount: units * Math.round(o.item.extra * 100), status: '待双方确认' }
}
export function approveExtra(a, o, by) {
  const x = o.extra
  if (
    !['人员', '下单人'].includes(by) ||
    !x ||
    x.by === by ||
    o.status !== '服务中' ||
    x.status !== '待双方确认'
  )
    return '等待另一方确认'
  if (!checkSlot(a, o, x.minutes, true).person) {
    o.extra = null
    return '新增时段冲突，请重新申请'
  }
  x.status = '待补款'
  x.no = o.no + '-E' + ++a.sequence
  x.paymentNo = paymentId(a)
  o.reserved = x.minutes
}
export function payExtra(a, o, result, query = false) {
  const x = o.extra
  if (!x || x.status !== (query ? '核实中' : '待补款')) return '请查询原补款'
  if (!['成功', '关单', '核实中'].includes(result)) return '请查询原补款'
  if (result === '核实中') {
    x.status = result
    return
  }
  if (result === '关单') {
    x.status = '未付已关闭'
  } else if (o.status !== '服务中' || !checkSlot(a, o, x.minutes, true).person) {
    x.status = '款项待客服核实'
    o.review = '加时冲突，款项转客服核实，原结束时间不变'
  } else {
    x.staff = o.assigned
    x.from = finish(o)
    x.to = x.from + x.minutes * minute
    x.status = '已付待履行'
    o.extended = (o.extended || 0) + x.minutes
  }
  o.reserved = 0
  o.segments.push(x)
  o.extra = null
}
export function complete(a, o, early = false, time = Date.now(), actualEnd, feedback) {
  if (o.status !== '服务中') return '请先验证开始'
  if (o.extra && !early) return '先核实进行中的加时申请'
  o.ended = actualEnd ?? (early ? o.started + minute : finish(o))
  if (o.extra?.status === '待双方确认') o.extra = null
  if (early && o.handover) o.handover.status = '已中断，待核实'
  o.status = '待用户确认完成'
  o.report = feedback
  o.feedback = feedback
    ? feedback.authorized
      ? feedback.text
      : ''
    : '服务记录已提交，已向联系人反馈本次进度。'
  o.completeAt = time + (a.completeHours ?? 24) * 60 * minute
  o.hold = o.code = ''
  o.grants = {}
  o.early = early
  for (const x of o.segments)
    if (['已付待履行', '履行中'].includes(x.status)) {
      if (o.ended <= x.from) {
        x.status = '未履行待核退'
        continue
      }
      x.started = x.from
      x.ended = Math.min(o.ended, x.to)
      x.status = x.ended < x.to ? '部分履约待核实' : '待确认完成'
    }
  if (early) block(o, '提前中断', time)
}
export function block(o, reason, time = Date.now()) {
  if (o.status !== '待用户确认完成' || o.issues.includes(reason)) return
  if (!o.issues.length) o.left = Math.max(0, o.completeAt - time)
  o.completeAt = 0
  o.issues.push(reason)
}
export function resolve(o, reason, time = Date.now()) {
  if (o.status !== '待用户确认完成' || !o.issues.includes(reason)) return
  o.issues = o.issues.filter((x) => x !== reason)
  if (o.issues.length) return
  o.completeAt = time + o.left
  if (o.early) confirmCompletion(o)
}
export function confirmCompletion(o) {
  if (o.status !== '待用户确认完成' || o.issues.length) return '仍有未处理的异议'
  o.status = '已完成'
  o.completeAt = 0
  o.completedAt = Date.now()
  o.version++
  for (const x of o.segments)
    if (x.status === '待确认完成') {
      x.status = '已完成'
      x.completedAt = o.completedAt
    }
}
export function cancel(a, o, reason, reviewed = false) {
  if (!reason || terminal(o)) return '请选择取消原因'
  if (o.payment === '核实中') return '款项核实中，请先查原单'
  if (o.started || o.status === '待用户确认完成') {
    o.review = '服务已开始，已提交客服核实，不自动退款'
    if (o.status === '待用户确认完成') block(o, '退款')
    return
  }
  o.cancelReason = reason
  if ((o.arrived || o.checkin || o.compensation) && !reviewed) {
    o.cancelReview = true
    o.review = '已到场，待客服核实未开始后全退'
    return
  }
  if (closeOrder(a, o)) {
    o.cancelReview = false
    o.review = ''
  }
}
