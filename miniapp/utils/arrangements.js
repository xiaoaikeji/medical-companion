import { expirePoints, limitOf } from './benefits.js'
import { workers } from '../mock/booking.js'
import { localTime, day } from './format.js'
import { checkSlot, quote, occupy, samePrice, terminal, previewPlan, confirmPlan } from './booking.js'
import { settle, settled, updateStatus, closeOrder, invite, retire } from './settlement.js'

// 协调沿用申请时售价和基础时长。结算试选只在副本上复核，答复前不锁定资源。
function proposalDraft(a, o) {
  const p = o.offer
  return {
    ...o, item: { ...o.item }, start: p.start, requested: p.requested,
    clockAt: a.time?.() ?? o.clockAt, plan: p.plan || o.quote.id,
    usePoints: p.usePoints ?? o.usePoints,
  }
}
const baseService = o => ({ ...o.item, minutes: o.standardMinutes ?? o.item.minutes })
export function previewOffer(a, o, plan, usePoints) {
  return previewPlan(a, proposalDraft(a, o), baseService(o), plan, usePoints)
}

function offerError(a, o, version) {
  if (o.owner !== a.id || !a.orders.includes(o) || !o.offer ||
    o.status !== '待客服协调' || version !== o.offer.version) return '方案已经更新，请重新查看'
  if (o.offer.until <= Date.now()) {
    closeOrder(a, o)
    return '答复已过期，协调申请已关闭'
  }
}
export function chooseOfferPlan(a, o, version, trial) {
  const error = offerError(a, o, version)
  if (error) return error
  const draft = proposalDraft(a, o)
  const result = confirmPlan(a, draft, baseService(o), trial, draft.clockAt)
  if (result.error) return result.error
  if (o.offer.invalid || !checkSlot(a, draft).person) return '人选或时段已失效，请重新协调'
  Object.assign(o.offer, {
    plan: draft.plan, usePoints: draft.usePoints, minutes: draft.item.minutes,
    price: quote(a, draft), version: ++o.version,
  })
}

export function propose(a, o) {
  if (o.owner !== a.id || !a.orders.includes(o) || o.status !== '待客服协调') return
  const draft = { ...o, clockAt: a.time?.() ?? o.clockAt, requested: '' }
  const start = checkSlot(a, { ...draft, start: o.start + day }).person ? o.start + day : o.start
  const s = checkSlot(a, { ...draft, start })
  if (!s.person) return '此方案不可用，需重新协调'
  const plan = { start, requested: s.person.id, requestedPerson: s.person.name }
  o.offer = {
    ...plan, minutes: o.item.minutes,
    until: Date.now() + 1800000,
    price: quote(a, { ...draft, ...plan, plan: o.quote.id }),
    version: ++o.version,
  }
  o.review = ''
}
export function confirmOffer(a, o, version) {
  const error = offerError(a, o, version)
  if (error) return error
  if (a.market) expirePoints(a)
  const p = o.offer
  const next = proposalDraft(a, o)
  const fresh = previewOffer(a, o)
  next.item.minutes = fresh.minutes
  const s = checkSlot(a, next)
  if (!s.person || p.invalid) {
    o.offer = null
    return '该时段或人选已失效，请重新协调'
  }
  const price = fresh.total
  if (!samePrice(p.price, price) || price.reason || p.minutes !== fresh.minutes) {
    p.minutes = fresh.minutes
    p.price = price
    return price.reason ? '原优惠' + price.reason + '，请重新选择' : '优惠或金额已变化，请重新确认'
  }
  Object.assign(o, {
    start: p.start,
    time: localTime(p.start),
    requested: p.requested,
    requestedPerson: p.requestedPerson,
    plan: price.id,
    item: next.item,
    usePoints: next.usePoints,
    clockAt: next.clockAt,
    coordinated: true,
    offer: null,
    review: '',
  })
  occupy(a, o, price)
  if (!price.amount) settle(a, o)
}
const ownService = (a, o) => !!a && !a.closed && !a.accountDisabled && o?.owner === a.id && a.orders.includes(o)
export const mayAmend = (a, o) => ownService(a, o) && settled(o) && !o.started && !o.ended &&
  !o.cancelReview && ['待确认', '待服务'].includes(o.status)
export function grant(a, o, k, version) {
  if (
    !ownService(a, o) ||
    !o.assigned ||
    o.ended ||
    terminal(o) ||
    version !== o.version ||
    !o.requirements.includes(k)
  )
    return '原安排已失效，请刷新'
  const doc = a.family.find((p) => p.id === o.patientId)?.documents[k]
  if (!doc) return '请先补充对应证件'
  if (o.grants[k]) delete o.grants[k]
  else o.grants[k] = o.assigned
  updateStatus(a, o)
}
export function amend(a, o, values) {
  if (!ownService(a, o)) return '请返回本人订单'
  if (!mayAmend(a, o)) return '本单当前无法修改，请联系客服'
  if (!values.contact?.trim() || !/^1\d{10}$/.test(values.phone)) return '请填写有效联系人和电话'
  // 只在本人原单中保留变更前的本单资料，不送往人员、提醒或订单列表。
  o.originalContact ??= { contact:o.contact, phone:o.phone, remark:o.remark }
  Object.assign(o, { contact: values.contact.trim(), phone: values.phone, remark: values.remark })
  o.changes.push('本单联系人及备注已更新' + (o.assigned ? ' · 已模拟提醒接单人' : ''))
}
export function changeRequest(a, o, kind, patch, reason) {
  if (!ownService(a, o)) return '请返回本人订单'
  const fields = { 改期: ['start'], 换人: ['requested'], 换对象: ['patientId', 'task'], 变更地点: ['region','location','campus','district'] }
  if (!Object.prototype.hasOwnProperty.call(fields, kind)) return '服务项目不可直接变更'
  patch = Object.fromEntries([...fields[kind], 'summary'].filter(k => k in patch).map(k => [k, patch[k]]))
  if (!mayAmend(a, o) || o.change) return '当前不可申请变更'
  if (!reason?.trim()) return '请填写申请原因'
  if (kind === '改期' && (!patch.start || patch.start === o.start)) return '请选择新的服务时间'
  if (kind === '换人' && (!patch.requested || patch.requested === (o.assigned || o.requested)))
    return '请先选择其他人员'
  if (kind === '换对象' && (!patch.patientId || patch.patientId === o.patientId)) return '请选择另一份档案'
  if (kind === '换对象' && o.item.category === 'agency' && !patch.task?.trim()) return '请为新对象填写办理事项'
  if (kind === '变更地点' && (!patch.location?.trim() || patch.location === o.location))
    return '请填写新的地点'
  o.change = { kind, patch: { ...patch }, reason, version: o.version }
  o.review = '申请待客服复核，原安排保留'
}
export function reviewChange(a, o, conflict = false, confirmed = false) {
  if (!ownService(a, o)) return '请返回本人订单'
  const c = o.change
  if (!c || !mayAmend(a, o) || o.version !== c.version) return '申请失效，请查看原单'
  const d = { ...o, ...c.patch, clockAt: a.time?.() ?? o.clockAt }
  if (c.kind === '换人') d.assigned = ''
  if (c.kind === '换对象') {
    if (o.item.category === 'agency' && !c.patch.task?.trim()) return '请撤回后为新对象填写办理事项'
    d.ability = ''
  }
  const s = checkSlot(a, d)
  const family = a.family.find((p) => p.id === d.patientId)
  const card = a.passes.find((p) => p.id === o.quote.pass)
  if (
    !s.person ||
    conflict ||
    !family ||
    (o.quote.pass && !card) ||
    (card && (d.start > limitOf(card) || card.frozen))
  ) {
    o.change = null
    o.review =
      '变更未通过 · ' +
      (!family ? '档案已失效' : card && d.start > limitOf(card) ? '超过卡有效期' : '时段、人员或资格冲突') +
      '，原安排保留'
    o.changes.push(o.review)
    return o.review
  }
  if (!confirmed) {
    c.approved = true
    o.review = '客服已复核，请确认新安排'
    return
  }
  if (!c.approved) return '请先等待客服复核'
  o.changes.push(
    c.kind +
      '已生效 · 原安排 ' +
      o.time +
      ' ' +
      (o.person || o.requestedPerson || '平台安排') +
      ' ' +
      o.patient +
      ' ' +
      o.location,
  )
  retire(o, '已变更')
  Object.assign(o, c.patch)
  if (c.kind === '换人') {
    o.originalRequested ??= o.requested
    o.confirmedWorker = s.person.id
    o.person = o.assigned = ''
    o.exit = null
    o.requestedPerson = s.person.name
  }
  if (c.kind === '换对象') {
    o.patient = family.name
    o.care = {}
    o.remark = ''
    o.task = o.item.category === 'agency' ? c.patch.task.trim() : ''
    o.ability = o.emergency = o.emergencyPhone = ''
    o.reuse = false
  }
  if (c.kind !== '改期') o.grants = {}
  o.hold = o.start ? o.assigned || o.requested : ''
  o.time = localTime(o.start)
  if (o.requirements.length) o.materialDeadline = o.time
  o.change = null
  o.review = '变更已生效，旧验证码失效'
  o.version++
  o.arrived = o.code = ''
  o.checkin = o.help = null
  o.contacts = []
  if (!o.assigned) invite(a, o)
  else updateStatus(a, o)
}
export function lookupNotice(account, message) {
  if (!account || !message || message.owner !== account.id) return { error: '当前账号无权查看这条提醒' }
  const order = account.orders.find((o) => o.no === message.no && o.owner === account.id)
  if (!order || order.version !== message.version) return { error: '原提醒已失效，请在我的订单查看最新安排' }
  return { order }
}
