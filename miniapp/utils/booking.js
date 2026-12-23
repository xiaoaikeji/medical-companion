import {
  memberOffer,
  couponReason,
  passOffers,
  groupFor,
  holdPoints,
  resolvePoints,
  when,
  expirePoints,
} from './benefits.js'
import { covers, qualified, roster, heldBy } from './schedule.js'
import { bookingWindow } from './catalog.js'
import { now, labels } from '../mock/booking.js'
import { day, minute, localTime } from './format.js'

export const terminal = (o) => ['已完成', '已取消'].includes(o.status)
const overlaps = (a, b, c, d) => a < d && b > c
export const finish = (o) => (o.started || o.start) + (o.item.minutes + (o.extended || 0)) * minute
export const clock = (d) => (d.clockAt ?? now) + (d.offset || 0) * minute
// 停售项目只给旧卡排期，结算与提交仍逐次检查卡及所选时间。
export const windowFor = (d) => bookingWindow(
  d.item?.offSale && d.plan ? { ...d.item, offSale: false } : d.item, d.region, d.days, clock(d)
)
export function redemptionChoices(a, item, region, days, at) {
  if (!a || !item?.offSale || item.stopped) return []
  const limit = bookingWindow({ ...item, offSale: false }, region, days, at)
  if (limit.reason) return []
  const d = { item, price: Math.round(item.price * 100), start: limit.earliest }
  return passOffers(a, d, Math.max(at, when(a))).filter(p => !p.reason)
}

// 服务地属于本单，换城不写首页偏好，也不沿用上个地区的排班与授权。
export function changeBookingRegion(d, region) {
  if (!region || d.region === region) return false
  // 换城清掉原地区的人选，但指定意向不能默认为同意平台安排。
  if (d.requested) d.staffRequired = true
  Object.assign(d, {
    region, location: '', campus: '', district: '', requested: '',
    start: 0, undecided: false, grants: {}, reuse: false, emergency: '', emergencyPhone: '',
  })
  return true
}

export function applyBookingPlace(d, next) {
  const moved = changeBookingRegion(d, next.region)
  if (!moved && d.location === next.location && d.campus === next.campus && d.district === next.district) return false
  Object.assign(d, { start: 0, undecided: false, grants: {} })
  Object.assign(d, { location: next.location, campus: next.campus, district: next.district })
  return true
}

// 只在替换已有对象时返回 true，页面据此同步清掉该对象的临时填写和核对状态。
export function pickPatient(d, id) {
  if (!id || id === d.patientId) return false
  const replacing = !!d.patientId
  d.patientId = id
  if (!replacing) return false
  Object.assign(d, {
    remark: '',
    task: '',
    care: {},
    emergency: '',
    emergencyPhone: '',
    reuse: false,
    grants: {},
    ability: '',
  })
  return true
}
export const needsEmergency = (item) => item.category === 'nursing' || item.id === 'surgery'

// 表单提示和提交共用同一组条件，按原有校验顺序返回。
export function draftIssues(a, d) {
  const issues = {}
  const agency = d.item.category === 'agency'
  if (!a.family.some((p) => p.id === d.patientId)) issues.patient = '请选择服务对象'
  if (!d.contact?.trim()) issues.contact = '请填写本单联系人'
  if (!/^1\d{10}$/.test(d.phone)) issues.phone = '请填写有效的 11 位联系电话'
  if (agency) {
    if (!d.task?.trim()) issues.task = '请填写办理事项'
    if (!d.delivery) issues.delivery = '请选择交接方式'
  } else if (!d.location?.trim()) issues.location = '请确认本次服务地点'
  if (needsEmergency(d.item) && !d.reuse) {
    if (!d.emergency?.trim()) issues.emergency = '请填写紧急联系人或沿用本单联系人'
    if (!/^1\d{10}$/.test(d.emergencyPhone)) issues.emergencyPhone = '请填写有效的 11 位紧急电话'
  }
  if (!d.start && !(agency && d.undecided)) issues.time = '请选择服务时间'
  if (d.staffRequired) issues.staff = '请重新指定服务人员或选择平台安排'
  return issues
}

export function draftError(a, d) {
  return Object.values(draftIssues(a, d))[0] || ''
}

export function available(a, d, person, extra = 0, existing = false) {
  const { scenario } = d
  if (
    !person ||
    person.user === a.id ||
    !qualified(person, d, d.start ? finish(d) + extra * minute : clock(d), existing)
  )
    return false
  if (
    ['无人可接', '仅有下单人本人', '资质提前到期'].includes(scenario) ||
    (scenario === '指定人员临时无空' && person.id === (d.unavailableId || d.requested))
  )
    return false
  if (!d.start) return true
  const start = d.started || d.start,
    end = finish(d) + extra * minute
  if ((!existing || extra) && !covers(person, d, start, end)) return false
  if (scenario === '前单赶路不足' || scenario === '下一单占用') return false
  return !(a.agenda?.() || a.orders).some((o) => {
    if ((d.no && o.no === d.no) || !heldBy(o, person.id)) return false
    const gap =
      (d.campus && o.campus === d.campus ? (a.sameCampusMinutes ?? 10) : (a.travelMinutes ?? 30)) * minute
    return overlaps(start, end, (o.started || o.start) - gap, finish(o) + gap + (o.reserved || 0) * minute)
  })
}
export function checkSlot(a, d, extra = 0, live = false) {
  const w = windowFor(d)
  const start = d.started || d.start
  if (!live) {
    if (w.reason) return { error: w.reason }
    if (start && (start < w.earliest || start >= w.end || start % minute))
      return { error: '不在可约时间内，请重选' }
    if (start && d.item.nightWindow) {
      const time = (start / minute + 480) % 1440,
        { from, until } = d.item.nightWindow
      if ((time < from ? time + 1440 : time) + d.item.minutes > 1440 + until)
        return { error: '请选择完整夜间时段' }
    }
  }
  let duplicate
  if (start)
    for (const o of a.orders) {
      if (!o.start || o.ended || terminal(o) || (d.no && o.no === d.no) || o.patientId !== d.patientId)
        continue
      if (
        !overlaps(
          start,
          finish(d) + extra * minute,
          o.started || o.start,
          finish(o) + (o.reserved || 0) * minute,
        )
      )
        continue
      if (
        (d.item.requiresPresence ?? d.item.category !== 'agency') &&
        (o.item.requiresPresence ?? o.item.category !== 'agency')
      )
        return { error: '服务对象已有需要到场的预约，请重选时段' }
      if (o.item.id === d.item.id) duplicate = o.no
    }
  const pool = roster(a).filter((p) => available(a, d, p, extra, live && p.id === d.assigned))
  const id = d.assigned || d.requested
  const person = id ? pool.find((p) => p.id === id) : pool[0]
  if (!person && (pool.length || !start)) return { staffConflict: true, error: '人员暂不可用，请换人、改期或补全时间' }
  return { person, duplicate, empty: !person, pool }
}

// 所有成交价及抵扣额均为整数分。试算不改余额。
export function offers(a, d) {
  const price = d.price
  if (!d.kind && d.item.offSale) {
    const closed = { id: 'cash', label: '单次付费', reason: '已停售，仅限有效旧卡兑换' }
    return [closed, ...passOffers(a, d, Math.max(clock(d), when(a)))]
  }
  const plans = [{ id: 'cash', label: d.kind ? '按套餐价' : '单次付费', off: 0, combine: true }]
  const member = memberOffer(a, d)
  if (member) plans.push(member)
  for (const c of a.coupons)
    plans.push({
      id: c.id,
      label: c.name,
      off: Math.min(c.off, price),
      coupon: c.id,
      combine: c.combine,
      reason: couponReason(c, d, Math.max(clock(d), when(a))),
    })
  const result = plans
    .map((p) => {
      const rest = price - p.off
      const rate = d.item.pointsRate ?? 100,
        limit = d.item.pointsCap ?? 10
      const can = p.combine && d.item.pointsEnabled !== false && rate > 0 && limit > 0
      const max = can
        ? Math.min(Math.floor((rest * limit) / 100), Math.floor((Math.max(a.points, 0) * 100) / rate), rest)
        : 0
      const credit = d.usePoints === false ? 0 : max
      return {
        ...p,
        max,
        price,
        credit,
        points: Math.ceil((credit * rate) / 100),
        amount: rest - credit,
        combine: can,
      }
    })
    .sort((x, y) => Number(!!x.reason) - Number(!!y.reason) || x.amount - y.amount)
  if (!d.kind) result.push(...passOffers(a, d, Math.max(clock(d), when(a))))
  return result
}
function selectedPlan(list, id) {
  return id ? list.find((x) => x.id === id) || { reason: '权益已变更，请重新选择' } : list[0]
}
export const quote = (a, d) => selectedPlan(offers(a, d), d.plan)
export const samePrice = (x, y) =>
  x &&
  y &&
  [
    'id',
    'source',
    'level',
    'from',
    'prior',
    'mode',
    'rank',
    'price',
    'amount',
    'points',
    'credit',
    'off',
    'reason',
  ].every((k) => x[k] === y[k])

// 弹层只持有试算快照。单次时长来自原项目，不能沿用上一张卡的时长。
export function previewPlan(a, d, base, plan = d.plan, usePoints = d.usePoints) {
  const trial = { ...d, plan, usePoints }
  const choices = offers(a, trial)
  const total = selectedPlan(choices, plan)
  const group = groupFor(a.passes.find(c => c.id === total.pass), total.group)
  return { choices, total, plan: total.id || plan, usePoints, minutes: group?.minutes || base.minutes }
}

export function confirmPlan(a, d, base, trial, clockAt) {
  const { plan, usePoints } = trial
  if (a.market) expirePoints(a)
  const current = previewPlan(a, { ...d, clockAt }, base, plan, usePoints)
  const { total, minutes } = current
  if (total.reason) return { error: total.reason }
  if (!samePrice(total, trial.total) || minutes !== trial.minutes)
    return { error: '费用或服务时长已变化，请重新核对' }

  if (d.start) {
    const slot = checkSlot(a, { ...d, clockAt, item: { ...d.item, minutes } })
    if (slot.error) return { error: slot.error }
    if (slot.empty && minutes !== d.item.minutes)
      return { error: '该时段无法安排此服务时长，请先改选时间' }
  }
  const changed = !samePrice(quote(a, d), total) || d.usePoints !== usePoints || d.item.minutes !== minutes
  Object.assign(d, { plan, usePoints, clockAt })
  d.item.minutes = minutes
  return { changed }
}

export function occupy(a, o, q) {
  const pass = groupFor(
    a.passes.find((p) => p.id === q.pass),
    q.group,
  )
  if (pass) {
    pass.count--
    pass.held++
  }
  const coupon = a.coupons.find((p) => p.id === q.coupon)
  if (coupon) coupon.held = o.no
  holdPoints(a, o, q.points)
  Object.assign(o, {
    quote: { ...q },
    amount: q.amount,
    status: '待付款',
    payment: '未付',
    deadline: q.amount ? Date.now() + 900000 : 0,
    hold: o.start ? o.requested : '',
    occupied: true,
  })
  delete o.estimate
}
export function release(a, o) {
  o.hold = ''
  if (!o.occupied) return
  const pass = groupFor(
    a.passes.find((p) => p.id === o.quote.pass),
    o.quote.group,
  )
  if (pass && !o.used) {
    pass.count++
    pass.held--
  }
  o.occupied = false
  if (a.market && o.pointsResolved) return
  const coupon = a.coupons.find((p) => p.held === o.no)
  if (coupon) coupon.held = ''
  resolvePoints(a, o, false)
}
export const paymentId = (a) => '20261217090000' + String(a.nextNumber?.() ?? ++a.sequence).padStart(6, '0')
export function submit(a, d, shown, opts = {}) {
  const existing = a.orders.find((o) => o.key === d.key)
  if (existing) return { order: existing }
  if (a.market) expirePoints(a)
  const error = draftError(a, d)
  if (error) return { error }
  const s = checkSlot(a, d)
  if (s.error) return s
  if (s.duplicate && !opts.duplicate) return { duplicate: s.duplicate }
  if (opts.coordinate && !s.empty) return { error: '已有可用人选，请重新核对后提交预约' }
  if (s.empty && !opts.coordinate) return { empty: true }
  const q = quote(a, d)
  if (q.reason || !samePrice(shown, q)) return { error: q.reason || '金额已变化，请重新确认' }
  const o = {
    ...JSON.parse(JSON.stringify(d)),
    owner: a.id,
    app: '小艾陪诊',
    no: 'XA261217' + String(a.nextNumber?.() ?? ++a.sequence).padStart(5, '0'),
    name: d.item.name,
    type: labels[d.item.category],
    patient: a.family.find((p) => p.id === d.patientId).name,
    created: localTime(clock(d)),
    time: localTime(d.start),
    requestedPerson: roster(a).find((p) => p.id === d.requested)?.name,
    commission: { percent: 80, extraPercent: 100, days: 3, ...d.item.commission },
    version: 1,
    grants: {},
    requirements: [],
    segments: [],
    issues: [],
    changes: [],
    quote: q,
    payment: '未付',
    location: d.location || d.region + ' · 待核实',
    scenario: '',
    standardMinutes: opts.standardMinutes ?? d.item.minutes,
    status: '待客服协调',
    estimate: q.amount,
  }
  delete o.unavailableId
  if (!s.empty) occupy(a, o, q)
  a.orders.unshift(o)
  return { order: a.orders[0] }
}
