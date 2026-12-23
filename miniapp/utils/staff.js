import { documents } from '../mock/booking.js'
import { localTime, minute } from './format.js'
import { finish, terminal, available } from './booking.js'
import { accept, settled, withdraw, expireInvitation } from './settlement.js'
import {
  arrive,
  startService,
  requestExtra,
  approveExtra,
  complete,
  confirmCompletion,
} from './fulfillment.js'
import { qualified, roster, workEnd } from './schedule.js'

export function synchronize(a, o, at = Date.now(), businessTime) {
  if (o.legacy) return
  expireInvitation(o, at)
  if (o.completeAt && at >= o.completeAt) confirmCompletion(o)
  if (o.started && !o.ended) {
    for (const x of o.segments)
      if (x.status === '已付待履行' && businessTime >= x.from) {
        x.status = '履行中'
        x.started = x.from
      }
  }
  if (o.assigned && !o.ended && !terminal(o) && o.start) {
    const p = roster(a).find((w) => w.id === o.assigned)
    o.restricted = !qualified(p, o, Math.max(workEnd(o), businessTime || 0), true)
    if (o.restricted)
      o.qualificationReview = o.started
        ? '资格失效，请停止受限服务，客服协调交接中'
        : '资格需客服复核，暂不能开始'
    else o.qualificationReview = ''
  }
}
export function relation(a, o, p, at = Date.now()) {
  if (
    !p ||
    !p.user ||
    p.disabled ||
    p.deleted ||
    p.accountDisabled ||
    !p.bound ||
    p.status !== '已通过' ||
    !o ||
    o.legacy ||
    !roster(a).includes(p) ||
    o.owner !== a.id ||
    o.owner === p.user ||
    !o.start ||
    !settled(o)
  )
    return ''
  if (o.assigned === p.id) {
    if (o.status === '已取消') return !o.started && o.cancelReason ? 'compensation' : ''
    return o.ended || ['待用户确认完成', '已完成'].includes(o.status) ? 'history' : 'active'
  }
  const r = o.invitation
  if (!o.assigned && o.status === '待确认' && r?.staff === p.id && r.until > at && o.hold === p.id)
    return 'invite'
  return ''
}
export const reportAfter = (o) => Math.max(o.arrived, o.start) + (o.waitMinutes ?? 30) * minute
export function staffView(a, o, p, at = Date.now()) {
  const stage = relation(a, o, p, at)
  if (!stage) return
  const active = stage === 'active',
    invited = stage === 'invite'
  const rules = o.commission || { percent: 80, days: 3 }
  const commission = rules.fixed ?? Math.round((o.price * rules.percent) / 100)
  const area = [o.region, o.district].filter(Boolean).join(' · ')
  const title = invited ? '待接单' : o.status === '待确认' ? '待补材料' : o.status
  const common = {
    stage,
    title,
    no: o.no,
    version: o.version,
    name: o.name,
    time: o.time,
    type: o.type,
    start: o.start,
    end: o.ended || finish(o),
    slotEnd: workEnd(o),
    area: o.campus ? o.location : area,
    person: Array.from(o.patient || '')[0] ? Array.from(o.patient)[0] + '＊＊' : '服务对象',
    until: invited ? o.invitation.until : 0,
    round: invited ? o.invitation.id : 0,
    status: o.status,
    estimate: commission,
    formula:
      (rules.fixed != null ? '固定金额' : '优惠前售价 × ' + rules.percent + '%') +
      ' · 完单后 ' +
      rules.days +
      ' 天结算',
    compensation: o.compensation?.status,
    result: o.compensation?.result,
    compensationAmount:o.compensation?.amount,
    compensationFund:o.compensation?.fund,
    paused: !!(o.issues?.length||o.complaints?.some(c=>!c.closed)||o.refunds?.some(r=>!r.closed)),
    early: o.early,
    completeAt: o.completeAt,
  }
  if (!active) return common
  return {
    ...common,
    restricted: o.qualificationReview,
    warning: o.scheduleReview || (o.cancelReview ? '取消待核实，暂不能开始' : ''),
    exit: o.exit?.status,
    exitResult: o.exit?.result,
    handover: o.handover?.status,
    urgent: o.item.category === 'nursing' || o.item.id === 'surgery',
    task: o.task,
    delivery: o.delivery,
    ability: o.ability,
    arrived: o.arrived,
    late: o.late,
    checkin: o.checkin?.status,
    checkinResult: o.checkin?.result,
    started: o.started,
    rate: o.item.extra,
    unit: o.item.extraUnitMinutes ?? 60,
    extraPercent: rules.extraPercent,
    required: o.item.feedbackRequired,
    missing: o.requirements.filter((k) => o.grants[k] !== p.id).map((k) => documents[k]),
    help: o.help?.status,
    contacts: o.contacts?.map((c) => localTime(c.at) + ' · ' + c.result),
    reportAt: o.arrived ? reportAfter(o) : 0,
    extra: o.extra && {
      by: o.extra.by,
      minutes: o.extra.minutes,
      status: o.extra.status,
      amount: o.extra.amount,
    },
    segments: o.segments.map(({ no, minutes, status, amount }) => ({ no, minutes, status, amount })),
  }
}

// Resolve each field from the live order. No document number is copied to the order or audit.
export function fieldsFor(a, o, p, emergency = false) {
  if (relation(a, o, p) !== 'active' || o.restricted || !qualified(p, o, workEnd(o), true)) return []
  const fields = [
    ['服务对象', o.patient],
    ['本单联系人', o.contact],
    ['联系电话', o.phone],
    ['本次地点', o.location],
  ]
  if (o.care?.confirmed)
    fields.push(['沟通语言', o.care.language], ['行动情况', o.care.mobility], ['照护需求', o.care.needs])
  if (emergency && (o.item.category === 'nursing' || o.item.id === 'surgery'))
    fields.push(
      ['紧急联系人', o.reuse ? o.contact : o.emergency],
      ['紧急电话', o.reuse ? o.phone : o.emergencyPhone],
    )
  for (const k of o.requirements)
    if (documents[k] && o.grants[k] === p.id) {
      const v = a.family.find((x) => x.id === o.patientId)?.documents[k]
      if (v) fields.push([documents[k], v])
    }
  return fields.filter((row) => row[1])
}
function checkIn(a, o, data, time) {
  if (o.checkin?.status === '客服核实中' || o.arrived || o.cancelReview || o.status !== '待服务')
    return '请先核对到场状态与材料'
  const { note, reason, photo, point } = data
  const located = Number.isFinite(point?.latitude) && Number.isFinite(point?.longitude)
  if (!note?.trim()) return '请填写到场位置及现场情况'
  if (!located || !photo) {
    if (!reason?.trim()) return '缺少定位或照片，请选择异常签到并说明原因'
    o.checkin = { staff: o.assigned, note, reason, photo, point, reportedAt: time, status: '客服核实中' }
    return
  }
  const error = arrive(a, o, time)
  if (error) return error
  o.checkin = { staff: o.assigned, note, photo, point, reportedAt: time, status: '已签到' }
}
export function reviewCheckIn(a, o, approved, actual, time) {
  const c = o.checkin
  if (!c || c.staff !== o.assigned || c.status !== '客服核实中' || o.started || terminal(o))
    return '没有待核实的签到'
  if (approved) {
    if (!(actual > 0 && actual <= time)) return '需核实真实到场时间'
    const error = arrive(a, o, actual)
    if (error) return error
  }
  Object.assign(c, {
    status: approved ? '已签到' : '需补充',
    result: approved ? '已核实到场' : '请补充所在区域及附近标识',
    reviewedAt: time,
    by: '本地客服',
  })
}
export function reviewExit(o, approved) {
  if (!o.assigned || o.started || terminal(o) || o.exit?.status !== '待审核') return '已无待审核申请'
  Object.assign(o.exit, {
    status: approved ? '已批准' : '已驳回',
    result: approved ? '解除安排' : '请补充无法到场的原因',
  })
  if (!approved) return
  o.previousWorker = o.assigned
  o.assigned = o.hold = o.person = o.arrived = o.code = ''
  o.checkin = o.help = null
  o.contacts = []
  o.grants = {}
  o.needsConsent = true
  o.confirmedWorker = ''
  o.version++
  o.status = '待确认'
  o.review = '原人员已退出，待您确认新安排'
}
export function decideLeave(p, l, entry, o, approved) {
  if (l.status !== '待处理' || !l.cases.includes(entry) || entry.result !== '待协调' || entry.no !== o?.no)
    return '请假记录已更新'
  if (!approved) entry.result = '驳回，原安排保留'
  else if (entry.version !== o.version || terminal(o) || o.ended) entry.result = '原安排已变化'
  else if (o.assigned === p.id && o.started) {
    o.handover = { status: '待客服交接', at: Date.now() }
    entry.result = '交接处理中'
  } else if (o.assigned === p.id) {
    o.exit = { status: '待审核', reason: l.reason, leaveNo: l.no }
    reviewExit(o, true)
    entry.result = '退出已批准，待用户确认新安排'
  } else if (o.invitation?.staff === p.id && o.invitation.id === entry.round) {
    withdraw(o, entry.round)
    entry.result = '邀请已撤回'
  } else if (o.hold === p.id) return '原占位已变化，请重新核对'
  else entry.result = '安排已解除'
  if (l.cases.every((c) => !['待协调', '交接处理中'].includes(c.result)))
    l.status = l.cases.some((c) => c.result.startsWith('驳回')) ? '已驳回' : '已批准'
}

// Local operator result. A handover cannot replace the original start or re-use a prior document grant.
export function handoverCandidates(a, o, time) {
  if (
    o.status !== '服务中' ||
    o.handover?.status !== '待客服交接' ||
    o.extra ||
    time < o.started ||
    time >= finish(o)
  )
    return []
  const rest = {
    ...o,
    start: time,
    started: time,
    item: { ...o.item, minutes: (finish(o) - time) / minute },
    extended: 0,
  }
  return roster(a).filter((w) => w.id !== o.assigned && available(a, rest, w))
}
export function coordinateHandover(a, o, person, version, time, confirmed) {
  const next = handoverCandidates(a, o, time).find((w) => w.id === person)
  if (!next || !confirmed || version !== o.version || !a.orders.includes(o))
    return '须经客服核实各方同意、人员资格及剩余时段'
  const previous = o.assigned
  const history = (o.serviceHistory ||= [])
  history.push({
    from: o.lastTransfer || o.started,
    to: time,
    staff: previous,
    reason: o.handover.reason,
    by: '本地客服',
  })
  o.lastTransfer = time
  o.handover = null
  o.assigned = o.hold = next.id
  o.person = next.name
  o.grants = {}
  o.code = ''
  o.contacts = []
  o.help = o.exit = null
  o.version++
  o.scheduleReview = ''
  o.review = '已交接，相关费用待客服逐段核实'
  o.commissionReview = true
  const former = roster(a).find((w) => w.id === previous)
  for (const l of former?.leaves || []) {
    const entry = l.cases.find((c) => c.no === o.no && c.result === '交接处理中')
    if (!entry) continue
    entry.result = '已交接'
    if (l.status === '待处理' && l.cases.every((c) => !['待协调', '交接处理中'].includes(c.result)))
      l.status = l.cases.some((c) => c.result.startsWith('驳回')) ? '已驳回' : '已批准'
  }
  synchronize(a, o, Date.now(), time)
}

export function staffAction(a, o, p, view, action, data = {}, time, at = Date.now()) {
  const stage = relation(a, o, p, at)
  if (
    !stage ||
    view?.version !== o.version ||
    view.no !== o.no ||
    view.stage !== stage ||
    !a.orders.includes(o)
  )
    return '安排已变化，请重新打开'
  const reason = data.reason?.trim()
  if (stage === 'invite') {
    if (o.invitation.id !== view.round) return '邀请已过期'
    if (action === '接受') return accept(a, o, p.id, view.round, at)
    if (action === '拒接' && reason) return withdraw(o, view.round, '已拒接', reason, at)
    return '请选择拒接原因'
  }
  if (stage === 'compensation' && action === '申请补偿') {
    if (o.compensation) return '申请已提交，请查看进度'
    if (
      !data.departure ||
      data.departure > (o.cancelledAt || time) ||
      !data.journey?.trim() ||
      !reason ||
      !data.photo
    )
      return '请核对出发时间、行程、原因和凭证'
    o.compensation = { ...data, staff: p.id, user: p.user, status: '待审核', at }
    return
  }
  if (stage !== 'active') return '服务已结束'
  if (['申请退出', '申请交接'].includes(action)) {
    if (!reason) return '请填写原因'
    const field = o.started ? 'handover' : 'exit'
    if ((field === 'exit') !== (action === '申请退出') || o[field]?.status.startsWith('待'))
      return '申请状态已变化'
    o[field] = { reason, status: o.started ? '待客服交接' : '待审核', at }
    return
  }
  if (action === '中断' && o.started && reason) {
    o.interruption = { reason, at: time }
    return complete(a, o, true, at, time, { authorized: false })
  }
  if (!qualified(p, o, Math.max(finish(o), time), true) || o.restricted) return '资格待复核，请联系客服'
  if (action === '查看资料') {
    const fields = fieldsFor(a, o, p, data.emergency)
    if (!fields.length || data.failed) return '读取失败，请重试'
    ;(o.access ||= []).push({ staff: p.id, at, fields: fields.map(([name]) => name) })
    return
  }
  if (action === '签到') return checkIn(a, o, data, time)
  if (action === '求助' && reason) {
    if (o.help || o.started) return '请核实当前进度'
    if (
      reason === '联系不上用户' &&
      (!o.arrived ||
        !o.contacts?.length ||
        o.contacts[o.contacts.length - 1].result === '已联系上' ||
        time < reportAfter(o))
    )
      return '请先记录联系结果并等到上报时间'
    o.help = { reason, at: time, status: reason + ' · 客服核实中' }
    return
  }
  if (action === '联系' && o.arrived && !o.started && reason) {
    ;(o.contacts ||= []).push({ at: time, result: reason })
    return
  }
  if (action === '验证') {
    if (o.help) return '请等待客服处理'
    return startService(a, o, view.version, data.code, false, time)
  }
  if (o.lastTransfer && o.requirements.some((k) => o.grants[k] !== p.id)) return '请先由用户重新授权所需材料'
  if (action === '申请加时') return requestExtra(a, o, data.units, '人员')
  if (action === '同意加时') return approveExtra(a, o, '人员')
  if (action === '放弃加时' && o.extra?.status === '待双方确认') {
    o.extra = null
    return
  }
  if (action === '完成' && o.started) {
    if (o.handover?.status === '待客服交接') return '请先由客服核实交接进度'
    const text = data.text?.trim() || '',
      images = data.images || []
    if (o.item.feedbackRequired && !text && !images.length) return '本项目须先填写反馈或添加图片'
    if (time < finish(o) && !data.confirmed) return '请确认用户已同意提前结束'
    return complete(a, o, false, at, time, { text, images, authorized: !!o.feedbackGrant })
  }
  return '请核对当前状态和填写内容'
}
