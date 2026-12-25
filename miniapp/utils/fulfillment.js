import { block } from './disputes.js'
export { block, resolve, confirmCompletion } from './disputes.js'
import { redeem } from './benefits.js'
import { checkSlot, finish, paymentId, terminal } from './booking.js'
import { settled, updateStatus, closeOrder } from './settlement.js'
import { qualified, roster } from './schedule.js'
import { minute } from './format.js'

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
  if (o.quote.pass) {
    const err = redeem(a, o, actual)
    if (err) return err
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

// 人员端也传入原单所属账号。旧页不能操作已替换或不属于该账号的订单。
function currentOrder(a, o) {
  return !!a?.id && o?.owner === a.id && a.orders?.includes(o)
}

export function extraBlockReason(a, o) {
  if (!currentOrder(a, o)) return '请返回原单核实'
  if (o.status !== '服务中' || !o.started || o.ended) return '当前不在服务中，不能加时'
  if (o.handover?.status === '待客服交接') return '服务交接中，暂不能加时'
  const x = o.extra
  const person = roster(a).find((p) => p.id === o.assigned)
  const end = finish(o) + (x?.minutes || 0) * minute
  if (
    !settled(o) ||
    !o.item.extra ||
    o.restricted ||
    person?.user === a.id ||
    (x?.version != null && (x.version !== o.version || x.assigned !== o.assigned)) ||
    !qualified(person, o, Math.max(end, a.time?.() || 0), true)
  ) return '当前服务安排需核实，暂不能加时'
  return ''
}

export function requestExtra(a, o, units, by) {
  const blocked = extraBlockReason(a, o)
  if (blocked) return blocked
  const unit = o.item.extraUnitMinutes ?? 60
  if (
    o.extra ||
    !Number.isSafeInteger(units) ||
    units <= 0 ||
    !['人员', '下单人'].includes(by) ||
    !Number.isSafeInteger(unit) ||
    unit < 1
  )
    return '当前不可加时'
  const minutes = units * unit
  if (!Number.isSafeInteger(minutes) || minutes > (Number.MAX_SAFE_INTEGER - finish(o)) / minute)
    return '请核对加时时长'
  if (!checkSlot(a, o, minutes, true).person) return '时段冲突，原结束时间不变'
  o.extra = {
    minutes,
    by,
    amount: units * Math.round(o.item.extra * 100),
    status: '待双方确认',
    version: o.version,
    assigned: o.assigned,
  }
}
export function approveExtra(a, o, by) {
  const blocked = extraBlockReason(a, o)
  if (blocked) return blocked
  const x = o.extra
  if (
    !['人员', '下单人'].includes(by) ||
    !x ||
    x.by === by ||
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
export function payExtra(a, o, result, query = false, paymentNo = o?.extra?.paymentNo) {
  const x = o?.extra
  if (!currentOrder(a, o) || !paymentNo || x?.paymentNo !== paymentNo) return '请查询原补款'
  const blocked = extraBlockReason(a, o)
  // 模拟发起补款和查询原交易分开。受限后仍接收原笔回执，不能把旧付款点击当成到账。
  if (query) {
    if (x.status !== '核实中' && !(blocked && x.status === '待补款')) return '请查询原补款'
  } else {
    if (x.status !== '待补款') return '请查询原补款'
    if (blocked && result !== '关单') return blocked
  }
  if (!['成功', '关单', '核实中'].includes(result)) return '请查询原补款'
  if (result === '核实中') {
    x.status = result
    return
  }
  if (result === '关单') {
    x.status = '未付已关闭'
  } else if (blocked || !checkSlot(a, o, x.minutes, true).person) {
    x.status = '款项待客服核实'
    o.review = '加时冲突，款项转客服核实，原结束时间不变'
  } else {
    x.staff = o.assigned
    x.staffAccount = a.team?.find((p) => p.id === x.staff)?.user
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
  o.finishedBy = o.assigned
  o.finishedAccount = a.team?.find((p) => p.id === o.assigned)?.user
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
  if (o.complaints?.some((c) => !c.closed)) block(o, '投诉', time)
  if ([o, ...o.segments].some((x) => x.refunds?.some((r) => !r.closed))) block(o, '退款', time)
  if (early) block(o, '提前中断', time)
}
export function cancel(a, o, reason, reviewed = false) {
  if (!a.orders.includes(o) || o.owner !== a.id) return '订单已失效'
  if (!reason?.trim() || terminal(o)) return '请选择取消原因'
  if (o.payment === '核实中') return '款项核实中，请先查原单'
  if (o.started || o.status === '待用户确认完成') {
    o.review = '服务已开始，已提交客服核实，不自动退款'
    if (o.status === '待用户确认完成') block(o, '退款')
    return
  }
  o.cancelReason = reason
  o.cancelActor ??= a.id
  o.arrivalReview ||= !!(o.arrived || o.checkin || o.help || o.compensation)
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
