import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { pointsUnavailable } from '../utils/benefit-display.js'
import assert from 'node:assert/strict'
import { localAccount, saveFamily, setDocument } from '../utils/family.js'
import { addPoints, initBenefits } from '../utils/benefits.js'
import { createMarket } from '../mock/benefits.js'
import { services } from '../mock/services.js'
import { now, benefits, workers } from '../mock/booking.js'
import { minute, day } from '../utils/format.js'
import {
  applyBookingPlace,
  draftIssues,
  changeBookingRegion,
  checkSlot,
  available,
  submit,
  draftError,
  pickPatient,
  quote,
  previewPlan,
  confirmPlan,
  offers,
  finish,
  windowFor,
} from '../utils/booking.js'
import { homeAddress } from '../utils/native.js'
import { workerOptions } from '../utils/people.js'
import { bookingDays, bookingPeriods } from '../utils/booking-time.js'
import { staffAction, staffView } from '../utils/staff.js'
import { createTeam, heldBy } from '../utils/schedule.js'
import { accept, dispatch, settle, checkout, queryOriginal, updateStatus } from '../utils/settlement.js'
import {
  grant,
  propose,
  previewOffer,
  chooseOfferPlan,
  confirmOffer,
  amend,
  changeRequest,
  reviewChange,
  lookupNotice,
} from '../utils/arrangements.js'
import {
  arrive,
  startService,
  extraBlockReason,
  requestExtra,
  approveExtra,
  payExtra,
  complete,
  confirmCompletion,
  block,
  resolve,
  cancel,
} from '../utils/fulfillment.js'
const sample = (id = 'report') => {
  const a = localAccount('demo')
  const item = { ...services.find((x) => x.id === id), extra: id === 'halfday' ? 50 : 0 }
  const d = {
    key: '1',
    region: '上海',
    days: 7,
    item,
    price: item.price * 100,
    patientId: 'p1',
    location: '体验医院',
    campus: '东',
    requested: id === 'report' ? 'lin' : '',
    start: now + 120 * minute,
    contact: '测试',
    phone: '10000000000',
    task: '取报告',
    delivery: '交接',
    reuse: true,
  }
  return { a, d }
}
const create = (a, d, opts) => submit(a, d, quote(a, d), opts).order
function paidCard() {
  const { a, d } = sample('halfday')
  const o = create(a, { ...d, plan: 'heart' })
  settle(a, o)
  if (!o.invitation) dispatch(a, o, checkSlot(a, o).person?.id)
  accept(a, o, o.invitation?.staff, o.invitation?.id)
  return { a, d, o }
}
test('C01–04 select per draft, contacts and preferences isolated', () => {
  const { a, d } = sample()
  assert.match(draftError(a, { ...d, patientId: '' }), /对象/)
  assert.match(draftError(a, { ...d, task: '' }), /事项/)
  assert.match(draftError(a, { ...d, phone: '' }), /电话/)
  Object.assign(d, { emergency: '体验', ability: '日语', grants: { medical: 'lin' }, care: { language: '日语' } })
  pickPatient(d, 'p2')
  assert.deepEqual(d.grants, {})
  assert.equal(d.emergency + d.ability, '')
  assert.equal(a.family[0].language, '普通话')
  assert.equal(d.contact, '测试')
  const p = workers.find((x) => x.id === 'zhao')
  assert.equal(available(a, d, p), false)
  assert.ok(available(a, { ...d, district: p.district }, p))
  assert.ok(!available(a, { ...d, district: p.district, ability: '日语' }, p))
  assert.ok(!available(a, { ...d, district: p.district }, { ...p, user: a.id }))
})
test('C05 minute boundary, today +7, time pending and overnight continuous duty', () => {
  const { a, d } = sample('surgery')
  assert.equal(windowFor(d).earliest, now + day * 2)
  assert.match(checkSlot(a, { ...d, start: now + day * 2 - minute }).error, /时间/)
  assert.ok(checkSlot(a, { ...d, start: now + day * 7 }).person)
  assert.ok(checkSlot(a, { ...d, start: now + day * 8 }).error)
  const night = sample('emergency').d
  night.start = now + 13 * 60 * minute
  const p = checkSlot(a, night).person
  assert.ok(p)
  assert.equal(available(a, night, { ...p, until: finish(night) - minute }), false)
  assert.equal(available(a, night, { ...p, dates: { '2026-12-18': [] } }), false)
  assert.equal(available(a, night, { ...p, leave: [[night.start + minute, night.start + 2 * minute]] }), false)
  const r = sample().d
  const o = create(a, { ...r, start: 0, undecided: true })
  assert.equal(o.hold, '')
  assert.equal(o.status, '待付款')
})
test('C05/07 travel margins, attendance and duplicate alert are separate', () => {
  const { a, d } = sample()
  const o = create(a, d)
  assert.equal(o.hold, 'lin')
  const next = (t) => checkSlot(a, { ...d, start: finish(o) + t * minute })
  assert.ok(next(9).empty)
  assert.ok(next(10).person)
  d.campus = ''
  assert.ok(next(29).empty)
  assert.ok(next(30).person)
  assert.equal(checkSlot(a, d).duplicate, o.no)
  const m = sample('halfday').d
  const z = create(a, { ...m, key: '2' })
  assert.ok(z)
  assert.match(checkSlot(a, m).error, /到场/)
  assert.ok(!checkSlot(a, { ...m, start: finish(z) }).error)
})
test('C06 lowest net cents, explicit zero caps, locked coupon, invalidated pass', () => {
  const { a, d } = sample()
  benefits(a)
  assert.equal(quote(a, d).amount, 15228)
  assert.equal(quote(a, d).points, 1692)
  const q = quote(a, { ...d, plan: 'c30' })
  assert.equal(q.points, 0)
  assert.equal(q.amount, 15800)
  assert.equal(a.points, 3000)
  assert.equal(quote(a, { ...d, item: { ...d.item, pointsCap: 0 } }).points, 0)
  assert.match(quote(a, { ...d, plan: 'heart' }).reason, /不适用/)
  assert.ok(quote(a, { ...sample('halfday').d, plan: 'heart', start: now + 7 * day }).reason)
  assert.equal(a.passes[0].count, 4)
  const old = quote(a, d)
  assert.match(submit(a, { ...d, price: 19000 }, old).error, /金额/)
  const o = create(a, { ...d, plan: 'c30' })
  assert.equal(a.coupons[0].held, o.no)
  assert.ok(offers(a, d).find((p) => p.coupon).reason)
  cancel(a, o, '时间')
  assert.equal(a.coupons[0].held, '')
})
test('C07/08 coordination is opt-in, same id and price, eligibility rechecked', () => {
  const { a, d } = sample()
  benefits(a)
  Object.assign(d, { plan: 'c30', scenario: '无人可接' })
  assert.equal(submit(a, d, quote(a, d)).empty, true)
  const o = create(a, d, { coordinate: true })
  assert.equal(o.status, '待客服协调')
  assert.equal(o.estimate, 15800)
  assert.equal(o.hold || o.deadline || a.coupons[0].held, undefined)
  assert.equal(create(a, d), o)
  assert.equal(a.orders.length, 1)
  propose(a, o)
  const old = o.offer.version
  propose(a, o)
  assert.ok(confirmOffer(a, o, old))
  a.coupons[0].expires = 0
  assert.ok(confirmOffer(a, o, o.offer.version))
  assert.equal(o.payment, '未付')
  o.offer.plan = 'cash'
  o.offer.usePoints = false
  assert.ok(confirmOffer(a, o, o.offer.version))
  assert.equal(o.price, 18800)
  assert.equal(confirmOffer(a, o, o.offer.version), undefined)
  assert.equal(o.amount, 18800)
  assert.ok(o.deadline)
  assert.equal(o.hold, 'lin')
})
test('C09–11 ambiguous payment retains time and transaction until queried', async () => {
  const { a, d } = sample()
  const o = create(a, d),
    deadline = o.deadline
  await checkout(a, o, 1)
  assert.equal(o.payment, '未付')
  assert.equal(o.deadline, deadline)
  const no = o.paymentNo
  await checkout(a, o, 4)
  cancel(a, o, '时间')
  await checkout(a, o, 0)
  assert.equal(o.payment, '核实中')
  assert.equal(o.hold, 'lin')
  await checkout(a, o, 6, true)
  assert.equal(o.paymentNo, no)
  assert.equal(o.payment, '已付款')
  assert.ok(!o.assigned)
  cancel(a, o, '时间')
  assert.equal(o.refund, '退款处理中')
  assert.equal(o.hold, '')
  const z = create(a, { ...d, key: '2' })
  z.deadline = Date.now() - 1
  await checkout(a, z, 0)
  assert.equal(z.payment, '已关闭')
  assert.equal(z.status, '已取消')
})
test('C12–14 变更仅接收对应字段，客服通过不等于已改，更换对象清空旧资料且不可重放', () => {
  const { a, d } = sample()
  const o = create(a, d)
  settle(a, o)
  if (!o.invitation) dispatch(a, o, checkSlot(a, o).person?.id)
  accept(a, o, o.invitation.staff, o.invitation.id)
  const prev = o.version
  a.family.push({ id: 'p2', name: '另一位家人', documents: {} })
  setDocument(a, 'p1', 'identity', 'DEMO')
  assert.equal(grant(a, o, 'identity', prev), undefined)
  Object.assign(o, { remark: '旧需求', emergency: '旧紧急联系人', emergencyPhone: '10000000001', care: { language: '日语' } })
  assert.match(changeRequest(a, o, '换项目', {}, '测试'), /项目/)
  assert.match(changeRequest(a, o, '换对象', { patientId: 'p2' }, '测试'), /办理事项/)
  const patch = { patientId:'p2', task:'取新报告', owner:'other', amount:0, contact:'不能注入', grants:{ identity:'lin' } }
  assert.equal(changeRequest(a, o, '换对象', patch, '改由家人办理'), undefined)
  const original = o.amount
  assert.ok(reviewChange(a, o, false, true))
  assert.ok(changeRequest(a, o, '换对象', patch, '重复'))
  assert.equal(reviewChange(a, o), undefined)
  assert.equal(o.patientId, d.patientId)
  assert.equal(o.task, d.task)
  assert.ok(o.grants.identity)
  assert.equal(reviewChange(a, o, false, true), undefined)
  assert.equal(o.patient, '另一位家人')
  assert.equal(o.task, '取新报告')
  assert.equal(o.owner, a.id)
  assert.equal(o.amount, original)
  assert.equal(o.contact, d.contact)
  assert.deepEqual(o.care, {})
  assert.deepEqual(o.grants, {})
  assert.equal(o.emergency + o.emergencyPhone + o.remark, '')
  assert.equal(o.status, '待确认')
  assert.ok(grant(a, o, 'identity', prev))
  assert.ok(reviewChange(a, o, false, true))
})
test('C12 / E12 已取消的订单不再提示确认旧变更，拒绝迟到的客服复核', () => {
  const { a, o } = paidCard()
  assert.equal(changeRequest(a, o, '改期', { start:o.start + day }, '改期'), undefined)
  assert.equal(reviewChange(a, o), undefined)
  assert.equal(o.change.approved, true)
  cancel(a, o, '不再需要')
  assert.equal(o.status, '已取消')
  assert.ok(!o.change)
  assert.ok(!o.review)
  assert.ok(reviewChange(a, o, false, true))
})

test('C12–14 非本人、退出账号及同号副本不可修改或授权', () => {
  const { a, o } = paidCard()
  const other = localAccount('other')
  const form = { contact: '家属', phone:'10000000001', remark:'只更新本单' }
  for (const [viewer, order] of [[other,o],[{ ...a, closed:true },o],[a,{ ...o }]]) {
    assert.ok(amend(viewer, order, form))
    assert.ok(changeRequest(viewer, order, '改期', {start:o.start+day}, '测试'))
    assert.ok(reviewChange(viewer, order))
    assert.ok(grant(viewer, order, 'identity', o.version))
  }
  assert.notEqual(o.contact, form.contact)
  assert.ok(!o.change)
  const { contact, phone, remark } = o
  assert.equal(amend(a, o, form), undefined)
  assert.deepEqual(o.originalContact, { contact, phone, remark })
  o.cancelReview = true
  assert.ok(amend(a, o, form))
  assert.ok(changeRequest(a, o, '改期', { start:o.start+day }, '改期'))
  assert.ok(!o.change)
})

test('C12–14 and C17 acceptance, per person grant, change conflict, stale authorization and reminders', () => {
  const { a, d } = sample()
  const o = create(a, d)
  settle(a, o)
  if (!o.invitation) dispatch(a, o, checkSlot(a, o).person?.id)
  accept(a, o, o.invitation?.staff, o.invitation?.id)
  const msg = { owner: a.id, no: o.no, version: o.version }
  assert.equal(o.status, '待确认')
  assert.ok(arrive(a, o))
  setDocument(a, 'p1', 'identity', 'DEMO')
  updateStatus(a, o)
  assert.equal(o.status, '待确认')
  grant(a, o, 'identity', o.version)
  assert.equal(o.status, '待服务')
  setDocument(a, 'p1', 'identity', 'UPDATED')
  assert.ok(arrive(a, o))
  grant(a, o, 'identity', o.version)
  arrive(a, o)
  const code = o.code
  amend(a, o, { contact: '家属', phone: '10000000001' })
  assert.equal(a.family[0].phone, undefined)
  const start = o.start + day
  changeRequest(a, o, '改期', { start }, '时间')
  reviewChange(a, o, true)
  assert.equal(o.start, d.start)
  changeRequest(a, o, '改期', { start }, '时间')
  reviewChange(a, o)
  assert.equal(o.start, d.start)
  reviewChange(a, o, false, true)
  assert.equal(o.start, start)
  assert.ok(lookupNotice(a, msg).error)
  assert.ok(lookupNotice(localAccount('other'), msg).error)
  assert.ok(grant(a, o, 'identity', msg.version))
  arrive(a, o)
  assert.ok(startService(a, o, msg.version, code))
  assert.ok(!o.started)
  startService(a, o, o.version, '', true)
  assert.equal(o.status, '服务中')
})
test('C14–16 held, redeemed once, independent extensions and pending completion', () => {
  const { a, o } = paidCard()
  const p = a.passes[0]
  assert.equal(o.paymentNo, undefined)
  arrive(a, o)
  assert.equal(p.held, 1)
  assert.equal(o.started, undefined)
  startService(a, o, o.version, o.code)
  assert.equal(p.used, 3)
  assert.ok(startService(a, o, o.version, ''))
  const end = finish(o)
  requestExtra(a, o, 1, '人员')
  assert.ok(approveExtra(a, o, '人员'))
  approveExtra(a, o, '下单人')
  payExtra(a, o, '核实中')
  assert.equal(finish(o), end)
  assert.ok(payExtra(a, o, '成功'))
  payExtra(a, o, '成功', true)
  assert.equal(finish(o), end + 60 * minute)
  requestExtra(a, o, 1, '下单人')
  approveExtra(a, o, '人员')
  payExtra(a, o, '成功')
  assert.equal(o.segments.length, 2)
  assert.notEqual(o.segments[0].paymentNo, o.segments[1].paymentNo)
  assert.equal(o.amount, 0)
  assert.equal(a.orders.length, 1)
  assert.equal(p.held, 0)
  complete(a, o, false, now)
  block(o, '投诉', now + minute)
  block(o, '退款', now + 2 * minute)
  resolve(o, '投诉', now + 3 * minute)
  assert.equal(o.completeAt, 0)
  assert.ok(confirmCompletion(o))
  resolve(o, '退款', now + 4 * minute)
  assert.equal(o.completeAt, now + day + 3 * minute)
  confirmCompletion(o)
  assert.equal(o.status, '已完成')
})
test('C11/16 cancellation at arrival needs review, interruption is not a refund', () => {
  const first = paidCard()
  arrive(first.a, first.o)
  cancel(first.a, first.o, '不需要')
  assert.equal(first.o.status, '待服务')
  cancel(first.a, first.o, '不需要', true)
  assert.equal(first.a.passes[0].count, 4)
  const { a, o } = paidCard()
  arrive(a, o)
  startService(a, o, o.version, o.code)
  complete(a, o, true)
  assert.ok(o.issues.length)
  resolve(o, '提前中断')
  assert.equal(o.status, '已完成')
  assert.equal(o.refund, undefined)
})
test('C07/08 withdraw closes with zero charge, no reservation or discount consumption', () => {
  const { a, d } = sample()
  benefits(a)
  d.scenario = '无人可接'
  d.plan = 'c30'
  const o = create(a, d, { coordinate: true })
  cancel(a, o, '不再需要')
  assert.equal(o.amount, 0)
  assert.ok(o.withdrawn)
  assert.equal(o.hold, '')
  assert.equal(a.coupons[0].held, undefined)
  assert.equal(a.points, 3000)
  assert.equal(o.refund, undefined)
})
test('C07 named staff cannot silently change when someone else could serve', () => {
  const { a, d } = sample()
  d.district = '浦东新区'
  d.scenario = '指定人员临时无空'
  assert.match(checkSlot(a, d).error, /换人/)
  assert.ok(checkSlot(a, { ...d, requested: '' }).person)
})
test('C08 rejected stale offer retains the original application', () => {
  const { a, d } = sample()
  const o = create(a, { ...d, scenario: '无人可接' }, { coordinate: true })
  propose(a, o)
  o.offer.invalid = true
  assert.ok(confirmOffer(a, o, o.offer.version))
  assert.equal(o.status, '待客服协调')
  assert.equal(o.deadline, undefined)
  propose(a, o)
  o.offer.until = 0
  confirmOffer(a, o, o.offer.version)
  assert.equal(o.status, '已取消')
})
test('C09 different cashier returns always respect original order inquiry', async () => {
  for (const [i, payment] of ['已付款', '未付', '未付', '未付', '核实中', '已关闭', '已付款'].entries()) {
    const { a, d } = sample()
    const o = create(a, d)
    await checkout(a, o, i)
    assert.equal(o.payment, payment)
    assert.notEqual(o.paymentNo, o.no)
    assert.equal(a.orders.length, 1)
  }
})
test('C12/13 reassignment invalidates current grant, code, notice and old pages', () => {
  const { a, d } = sample()
  d.district = '浦东新区'
  const o = create(a, d)
  settle(a, o)
  if (!o.invitation) dispatch(a, o, checkSlot(a, o).person?.id)
  accept(a, o, o.invitation?.staff, o.invitation?.id)
  setDocument(a, 'p1', 'identity', 'DEMO')
  grant(a, o, 'identity', o.version)
  arrive(a, o)
  const v = o.version
  changeRequest(a, o, '换人', { requested: 'zhao' }, '时间')
  reviewChange(a, o)
  assert.equal(o.assigned, 'lin')
  reviewChange(a, o, false, true)
  assert.equal(o.code, '')
  assert.equal(o.arrived, '')
  if (!o.invitation) dispatch(a, o, checkSlot(a, o).person?.id)
  accept(a, o, o.invitation?.staff, o.invitation?.id)
  assert.equal(o.assigned, 'zhao')
  assert.equal(o.status, '待确认')
  assert.ok(grant(a, o, 'identity', v))
  assert.deepEqual(o.grants, {})
  assert.ok(lookupNotice(a, { owner: a.id, no: o.no, version: v }).error)
})
test('C15 charge still being checked and payment conflict never extend duration', () => {
  const { a, o } = paidCard()
  arrive(a, o)
  startService(a, o, o.version, o.code)
  const end = finish(o)
  requestExtra(a, o, 1, '人员')
  approveExtra(a, o, '下单人')
  payExtra(a, o, '核实中')
  assert.equal(o.reserved, 60)
  o.scenario = '下一单占用'
  payExtra(a, o, '成功', true)
  assert.equal(finish(o), end)
  assert.equal(o.segments[0].status, '款项待客服核实')
  assert.ok(requestExtra(a, o, 1, '人员'))
  assert.equal(a.passes[0].used, 3)
})

test('C01 time window uses the live booking clock and still supports preview advance', () => {
  const { d } = sample('halfday')
  const baseline = windowFor(d).earliest
  d.clockAt = now + day
  assert.equal(windowFor(d).earliest, baseline + day)
  d.offset = 1
  assert.equal(windowFor(d).earliest, baseline + day + minute)
})

test('C01 switching booking city preserves the patient and caller but resets local selections', () => {
  const { d, a } = sample('halfday')
  Object.assign(d, { district: '浦东新区', requested: 'zhao', emergency: '家属', emergencyPhone: d.phone,
    grants: { medical: 'zhao' }, plan: 'heart', remark: '行动缓慢' })
  const before = { ...d }
  assert.equal(changeBookingRegion(d, d.region), false)
  assert.deepEqual(d, before)
  assert.equal(changeBookingRegion(d, '北京'), true)
  assert.deepEqual(d, { ...before, region: '北京', location: '', campus: '', district: '', start: 0,
    requested: '', staffRequired: true, emergency: '', emergencyPhone: '', reuse: false, undecided: false, grants: {} })
  assert.match(draftError(a, d), /地点/)
  assert.match(draftError(a, { ...d, location: '北京东院' }), /时间/)
})

test('C01 retrying a confirmed draft never holds a second pass use or creates a second order', () => {
  const { a, d } = sample('halfday')
  benefits(a)
  d.plan = 'heart'
  const before = a.passes.find(p => p.id === 'heart').count
  const shown = quote(a, d)
  assert.equal(shown.amount, 0)
  const original = submit(a, d, shown).order
  assert.ok(original)
  assert.equal(submit(a, { ...d }, shown).order, original)
  assert.equal(a.orders.filter(o => o.key === d.key).length, 1)
  assert.equal(a.passes.find(p => p.id === 'heart').count, before - 1)
})

test('C01 an account cannot submit another family’s patient or reuse an unconfirmed emergency contact', () => {
  const { a, d } = sample('elder-care')
  d.patientId = 'other-family'
  assert.match(submit(a, d, quote(a, d)).error, /服务对象/)
  pickPatient(d, 'p1')
  assert.match(draftError(a, d), /紧急联系人/)
  d.reuse = true
  assert.equal(draftError(a, d), '')
  pickPatient(d, 'p2')
  assert.equal(d.reuse, false)
  assert.deepEqual(d.grants, {})
})

test('C01 first selection, reselect, cancel and region change keep the caller’s entries', () => {
  const { d } = sample()
  Object.assign(d, { patientId: '', remark: '请带轮椅', task: '取检验报告', ability: '日语' })
  const initial = { ...d }
  assert.equal(pickPatient(d, 'p1'), false)
  assert.equal(pickPatient(d, 'p1'), false)
  assert.equal(pickPatient(d, ''), false)
  assert.deepEqual(d, { ...initial, patientId: 'p1' })
  changeBookingRegion(d, '北京')
  assert.deepEqual([d.patientId, d.contact, d.phone, d.remark, d.task],
    ['p1', initial.contact, initial.phone, initial.remark, initial.task])
})

for (const service of ['halfday', 'report']) {
  test('C01 a different patient cannot inherit service requests in the submitted ' + service + ' order', () => {
    const { a, d } = sample(service)
    const { id } = saveFamily(a, { name: '体验乙', relation: '家人' })
    Object.assign(d, { remark: '甲要轮椅', task: service === 'report' ? '代取甲的报告' : '',
      emergency: '甲家属', emergencyPhone: d.phone, care: { confirmed: true, needs: '甲的照护' },
      ability: '日语', grants: { medical: '甲' } })
    assert.equal(pickPatient(d, id), true)
    assert.equal(d.patientId, id)
    if (service === 'report') {
      assert.match(submit(a, d, quote(a, d)).error, /办理事项/)
      assert.equal(a.orders.length, 0)
      d.task = '代取乙的报告'
    } else d.plan = 'heart'
    const order = create(a, d)
    assert.equal(order.patient, '体验乙')
    assert.equal(order.remark, '')
    assert.equal(order.task, service === 'report' ? '代取乙的报告' : '')
    assert.equal(order.emergency + order.emergencyPhone + order.ability, '')
    assert.equal(order.reuse, false)
    assert.deepEqual(order.grants, {})
    assert.deepEqual(order.care, {})
    assert.equal(JSON.stringify(order).includes('甲'), false)
    if (service === 'halfday') assert.equal(order.quote.pass, 'heart')
  })
}

function trialBooking() {
  const { a, d } = sample('halfday')
  const card = a.passes.find(c => c.id === 'first')
  Object.assign(card, { ids: ['halfday'], minutes: 120 })
  Object.assign(d, { plan: '', usePoints: true })
  return { a, d, card, base: { ...d.item } }
}

test('C06 preview and dismiss are read-only, even after a points toggle or a pass preview', () => {
  const { a, d, card, base } = trialBooking()
  const initial = structuredClone(d)
  const trial = previewPlan(a, d, base, 'first', true)
  assert.deepEqual([trial.total.amount, trial.minutes], [0, 120])
  assert.deepEqual(d, initial)
  assert.equal(card.count, 1)
  assert.equal(quote(a, d).amount, 29800)
  benefits(a)
  a.level = { rank: 1 }
  const member = previewPlan(a, d, base, 'member', true)
  assert.equal(member.total.amount, 25920)
  const pointsOff = previewPlan(a, d, base, member.plan, false)
  assert.equal(pointsOff.total.amount, 28800)
  assert.deepEqual(d, initial)
  assert.equal(a.points, 3000)
  assert.equal(a.coupons[0].held, undefined)
})

test('C06 confirm applies one choice and rechecks duration, points, coupons and order snapshot', () => {
  const { a, d, card, base } = trialBooking()
  const apply = (id, points = true) => confirmPlan(a, d, base, previewPlan(a, d, base, id, points), now)
  assert.equal(apply('cash').changed, false)
  assert.equal(apply('first').changed, true)
  assert.deepEqual([d.plan, d.item.minutes, quote(a, d).amount], ['first', 120, 0])
  assert.equal(card.count, 1)
  assert.equal(apply('cash').changed, true)
  assert.equal(d.item.minutes, 240)
  benefits(a)
  a.level = { rank: 1 }
  assert.equal(apply('c30').changed, true)
  assert.equal(quote(a, d).points, 0)
  assert.equal(apply('member', false).changed, true)
  assert.equal(quote(a, d).amount, 28800)
  assert.equal(apply('member').changed, true)
  assert.equal(a.points, 3000)
  assert.equal(a.coupons[0].held, undefined)
  const order = create(a, d)
  assert.deepEqual([order.quote.id, order.item.minutes, order.quote.points, order.amount], ['member', 240, 2880, 25920])
})

test('C06 stale card, coupon, price or slot cannot overwrite the confirmed booking', () => {
  for (const reason of ['card', 'coupon', 'price', 'slot', 'points']) {
    const { a, d, card, base } = trialBooking()
    benefits(a)
    const id = reason === 'coupon' ? 'c30' : reason === 'points' ? 'cash' : 'first'
    const trial = previewPlan(a, d, base, id, true)
    if (reason === 'card') card.expires = 0
    if (reason === 'coupon') a.coupons[0].expires = 0
    if (reason === 'price') d.price += 1000
    if (reason === 'points') a.points = 0
    const before = structuredClone(d)
    const result = confirmPlan(a, d, base, trial, reason === 'slot' ? now + minute : now)
    assert.ok(result.error, reason)
    assert.deepEqual(d, before)
    assert.equal(card.count, 1)
  }
})

test('C06 returning from a two-hour card to four-hour cash checks the full service interval', () => {
  const { a, d, base } = trialBooking()
  d.start = now + 480 * minute
  const card = previewPlan(a, d, base, 'first')
  assert.equal(confirmPlan(a, d, base, card, now).changed, true)
  assert.equal(checkSlot(a, d).empty, false)
  const before = structuredClone(d)
  const cash = previewPlan(a, d, base, 'cash')
  assert.match(confirmPlan(a, d, base, cash, now).error, /时段/)
  assert.deepEqual(d, before)
  const order = create(a, d)
  assert.deepEqual([order.start, order.item.minutes, order.amount], [before.start, 120, 0])
})

test('C06 points expiring while the sheet is open require a new confirmation', () => {
  const { a, d, base } = trialBooking()
  initBenefits(a, createMarket())
  addPoints(a, 3000, '体验积分', '活动赠分', now + minute)
  const before = structuredClone(d)
  const trial = previewPlan(a, d, base)
  assert.equal(trial.total.points, 2980)
  a.time = () => now + minute
  assert.match(confirmPlan(a, d, base, trial, now + minute).error, /费用/)
  assert.deepEqual(d, before)
  assert.equal(a.points, 0)
  assert.equal(a.batches[0].locked, 0)
  assert.equal(a.pointLog[0].type, '到期')
})

test('C06 the shared sheet keeps the reviewed draft intact until the confirm action', () => {
  const { a, d, base } = trialBooking()
  const source = readFileSync(new URL('../pages/booking/index.vue', import.meta.url), 'utf8')
  const script = source.split('<script setup>')[1].split('</script>')[0].replace(/^import .*$/gm, '')
  const ref = value => ({ value })
  const page = runInNewContext(script + `
    ;({ d, openPlans, choosePlan, togglePoints, savePlan, closePanel, reviewed, trial, panel })
  `, {
    ref, reactive: value => value, computed: read => ({ get value() { return read() } }),
    onLoad: load => load({ id: base.id }), onShow() {}, onUnload() {}, watch() {},
    privatePage: () => ref(true), user: ref(a), region: ref(d.region), businessTime: () => now,
    catalog: ref({ items: [base], days: d.days }), previewPlan, confirmPlan, pointsUnavailable, quote,
  })
  Object.assign(page.d, d)
  page.reviewed.value = true
  const before = structuredClone(page.d)
  page.openPlans()
  page.choosePlan(page.trial.value.choices.find(p => p.id === 'first'))
  assert.equal(page.trial.value.total.amount, 0)
  page.closePanel()
  assert.equal(page.trial.value, null)
  assert.deepEqual(structuredClone(page.d), before)
  assert.equal(page.reviewed.value, true)

  benefits(a)
  a.level = { rank: 1 }
  page.panel.value = '费用明细'
  page.openPlans()
  page.togglePoints()
  assert.equal(page.trial.value.total.amount, 28800)
  page.closePanel()
  assert.deepEqual(structuredClone(page.d), before)
  assert.equal(page.reviewed.value, true)
  page.openPlans()
  assert.equal(page.trial.value.total.amount, 25920)
  page.savePlan()
  page.closePanel()
  assert.equal(page.reviewed.value, true)
  page.openPlans()
  page.togglePoints()
  page.savePlan()
  assert.equal(quote(a, page.d).amount, 28800)
  assert.equal(page.reviewed.value, false)
})

function bookingReturn(style, person) {
  const { a, d } = sample('halfday')
  a.team = createTeam()
  const place = {}, selection = {}, routes = [], waits = []
  const ref = value => ({ value })
  let show
  const source = readFileSync(new URL('../pages/booking/index.vue', import.meta.url), 'utf8')
  const script = source.split('<script setup>')[1].split('</script>')[0].replace(/^import .*$/gm, '')
  const page = runInNewContext(script + `
    ;({ d, selectWorker, staffWarning, reviewed, send, mode, busy, closePanel, switchCity, calendar, selectTime, dayIndex, chooseDay })
  `, {
    ref, reactive: value => value, computed: read => ({ get value() { return read() } }),
    onLoad: load => load({ id: d.item.id, person }), onShow: cb => { show = cb }, onUnload() {}, watch() {},
    privatePage: () => ref(true), secondAppearance: ref(style === 'B'), thirdAppearance: ref(style === 'C'), user: ref(a), businessTime: () => now,
    region: ref(d.region), regions: ref([d.region, '北京']), catalog: ref({ items: [d.item], days: d.days }),
    bookingTeam: ref(a.team), selectableWorkers: (draft, account) => workerOptions(account, draft),
    refreshAccount() {}, selection, place, pickPatient, changeBookingRegion, applyBookingPlace, checkSlot,
    windowFor, bookingDays, day, previewPlan, quote, toast: assert.fail,
    draftIssues, submit, needsMobile: ref(false), go: (path, query) => routes.push([path, query.no]),
    setTimeout: resolve => waits.push(resolve),
  })
  assert.equal(page.d.patientId, '')
  Object.assign(page.d, d, { requested: person, district: '浦东新区', grants: { medical: person } })
  page.reviewed.value = true
  return { a, d: page.d, page, show, place, selection, routes, waits }
}

for (const style of ['A', 'B', 'C']) {
  test(style + ' C07 repeated submit while waiting goes to one order and rechecks the requested worker', async () => {
    for (const lost of [true, false]) {
      const { a, d, page, routes, waits } = bookingReturn(style, 'chen')
      page.mode.value = '慢响应'
      const first = page.send(false, true)
      await page.send(false, true)
      assert.equal(page.busy.value, true)
      assert.equal(waits.length, 1)
      if (lost) Object.assign(d, { scenario: '指定人员临时无空', unavailableId: 'chen' })
      waits[0]()
      await first
      assert.equal(a.orders.length, lost ? 0 : 1)
      assert.equal(d.requested, 'chen')
      assert.deepEqual(routes, lost ? [] : [['booking/pay', a.orders[0].no]])
      if (!lost) assert.equal(a.orders[0].amount, 29800)
    }
  })

  test(style + ' C01/03 returning from a campus cannot silently opt into platform dispatch', () => {
    const { a, d, page, show, place } = bookingReturn(style, 'zhao')
    const start = d.start
    Object.assign(place, { key: d.key, result: { ...d } })
    show()
    assert.equal(d.start, start)
    assert.equal(page.reviewed.value, true)
    place.result = { region: d.region, location: '体验医院西院', campus: '西', district: '徐汇区' }
    show()
    assert.equal(d.requested, 'zhao')
    assert.equal(d.start, 0)
    assert.equal(page.reviewed.value, false)
    assert.deepEqual(Object.keys(d.grants), [])
    assert.match(page.staffWarning.value, /换人/)
    d.start = start
    assert.match(submit(a, d, quote(a, d)).error, /换人/)
    show()
    assert.equal(d.requested, 'zhao')
    page.selectWorker('')
    assert.equal(page.staffWarning.value, '')
    const o = create(a, d)
    assert.equal(o.requested, '')
    assert.equal(o.hold, '')
    assert.equal(o.location, '体验医院西院')
  })

  test(style + ' C01/05 selected worker is rechecked after return, city and calendar changes', () => {
    const { a, d, page, show } = bookingReturn(style, 'chen')
    const start = d.start
    page.calendar()
    const original = page.dayIndex.value
    page.chooseDay({ i: original + 1 })
    page.closePanel()
    page.calendar()
    assert.equal(page.dayIndex.value, original)
    assert.equal(d.start, start)
    page.closePanel()
    Object.assign(d, { scenario: '指定人员临时无空', unavailableId: d.requested })
    show()
    assert.equal(d.requested, 'chen')
    assert.match(page.staffWarning.value, /换人/)
    assert.ok(checkSlot(a, { ...d, requested: '' }).person)
    assert.ok(submit(a, d, quote(a, d)).error)
    page.switchCity('北京')
    assert.equal(d.patientId, 'p1')
    assert.equal(d.phone, '10000000000')
    assert.equal(d.requested, '')
    assert.equal(d.start, 0)
    Object.assign(d, { scenario: '', start, location: '北京手填医院' })
    assert.match(draftError(a, d), /指定|安排/)
    page.closePanel()
    page.selectWorker('chen')
    assert.equal(create(a, d).hold, 'chen')
  })
}

test('C05/07 only genuinely unstaffed slots allow coordination, not conflicts or recovered supply', () => {
  const { a, d } = sample('halfday')
  const slots = () => bookingPeriods(a, d, bookingDays(d)[0], windowFor(d).earliest).flatMap(p => p.slots)
  const slot = () => slots().find(x => x.start === d.start)
  d.scenario = '无人可接'
  assert.equal(slot().unstaffed, true)
  assert.equal(slot().disabled, true)
  d.scenario = ''
  assert.match(submit(a, d, quote(a, d), { coordinate: true }).error, /重新核对/)
  assert.equal(a.orders.length, 0)
  assert.equal(slot().disabled, false)
  create(a, d)
  assert.equal(slot().disabled, true)
  assert.equal(slot().unstaffed, false)
  assert.match(submit(a, { ...d, key: 'other' }, quote(a, d), { coordinate: true }).error, /到场/)
})

test('C08 changing a proposal is reversible, time and pass are held only on final acceptance', () => {
  const { a, d, card, base } = trialBooking()
  d.scenario = '无人可接'
  const o = create(a, d, { coordinate: true, standardMinutes: base.minutes })
  propose(a, o)
  const before = structuredClone(o)
  const count = card.count
  const trial = previewOffer(a, o, 'first')
  assert.equal(trial.minutes, 120)
  assert.equal(trial.total.amount, 0)
  assert.deepEqual(o, before)
  assert.equal(chooseOfferPlan(a, o, o.offer.version, trial), undefined)
  assert.equal(o.offer.minutes, 120)
  assert.equal(o.estimate, 29800)
  assert.equal(o.item.minutes, 240)
  assert.equal(o.deadline || o.hold, undefined)
  assert.equal(card.count, count)
  assert.match(confirmOffer(a, o, before.offer.version), /更新/)
  assert.equal(previewOffer(a, o, 'cash').minutes, 240)
  assert.equal(confirmOffer(a, o, o.offer.version), undefined)
  assert.equal(o.item.minutes, 120)
  assert.equal(o.payment, '权益结清')
  assert.equal(o.deadline, 0)
  assert.equal(card.count, count - 1)
  assert.equal(o.no, before.no)
  assert.equal(a.orders.length, 1)
  assert.ok(confirmOffer(a, o, before.offer.version))
  assert.equal(card.count, count - 1)
})

test('C08 stale choices cannot consume a pass or accept a changed proposal', () => {
  const { a, d, card } = trialBooking()
  const o = create(a, { ...d, scenario: '无人可接' }, { coordinate: true })
  propose(a, o)
  const trial = previewOffer(a, o, 'first')
  card.expires = 0
  assert.ok(chooseOfferPlan(a, o, o.offer.version, trial))
  assert.equal(o.offer.price.amount, 29800)
  o.offer.invalid = true
  assert.ok(chooseOfferPlan(a, o, o.offer.version, previewOffer(a, o, 'cash')))
  assert.ok(confirmOffer(a, o, o.offer.version))
  assert.equal(o.status, '待客服协调')
  assert.equal(o.occupied, undefined)
})

test('C09/10 queries retain payment identity and schedule until the original transaction is resolved', async () => {
  for (const result of [1, 3]) {
    const { a, d } = sample()
    const o = create(a, d)
    await Promise.all([checkout(a, o, 4), checkout(a, o, 0)])
    const id = o.paymentNo
    assert.ok(id)
    o.deadline = Date.now() - 100
    const deadline = o.deadline
    await queryOriginal(a, o)
    assert.equal(o.payment, '核实中')
    assert.ok(heldBy(o, 'lin'))
    await queryOriginal(a, o, 2)
    assert.equal(o.payment, '未付')
    await checkout(a, o, 0)
    assert.equal(o.payment, '核实中')
    assert.equal(o.deadline, deadline)
    assert.equal(o.paymentNo, id)
    await queryOriginal(a, o, result)
    assert.equal(o.payment, result === 1 ? '已付款' : '已关闭')
    assert.equal(o.paymentNo, id)
    assert.equal(!!heldBy(o, 'lin'), result === 1)
    assert.equal(a.orders.length, 1)
  }
})

test('C09 an expired order without a cashier attempt cannot gain a payment number or be marked paid', async () => {
  const { a, d } = sample()
  const o = create(a, d)
  o.deadline = Date.now() - 1
  await queryOriginal(a, o, 1)
  assert.equal(o.payment, '已关闭')
  assert.equal(o.paymentNo, undefined)
  assert.equal(heldBy(o, 'lin'), false)
})
test('C09/10 only the signed-in owner can resolve an existing payment attempt', async () => {
  const { a, d } = sample()
  const o = create(a, d)
  await checkout(a, o, 0, true)
  assert.equal(o.payment, '未付')
  await checkout(a, o, 4)
  await queryOriginal(localAccount('other'), o, 1)
  await queryOriginal({ ...a, orders: [] }, o, 1)
  assert.equal(o.payment, '核实中')
  await queryOriginal(a, o, 1)
  assert.equal(o.payment, '已付款')
})

function extraCase() {
  const { a, o } = paidCard()
  a.team = createTeam()
  arrive(a, o)
  assert.equal(startService(a, o, o.version, o.code), undefined)
  const p = a.team.find(w => w.id === o.assigned)
  const act = (name, data) => staffAction(a, o, p, staffView(a, o, p), name, data, o.started)
  assert.equal(act('申请加时', { units: 1 }), undefined)
  const handover = () => assert.equal(act('申请交接', { reason: '内部测试原因' }), undefined)
  return { a, o, p, handover, end: finish(o) }
}

function extraPage(a, o) {
  const source = readFileSync(new URL('../pages/orders/extra.vue', import.meta.url), 'utf8')
  const script = source.split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '').replace(/^import .*$/gm, '')
  let sync
  const page = runInNewContext(script + ';({ submit, simulate, dismiss, action, blocked, step, phase })', {
    ref: value => ({ value }), computed: read => ({ get value() { return read() } }),
    watch(read, changed) {
      let old = read()
      sync = () => {
        const current = read()
        if (current.some((value, i) => value !== old[i])) changed()
        old = current
      }
    },
    currentOrder: () => ({ order: { value: o } }), user: { value: a },
    payExtra, approveExtra, requestExtra, extraBlockReason,
  })
  const event = timeStamp => {
    sync()
    return { currentTarget: { dataset: { step: page.step.value, phase: page.phase.value } }, timeStamp }
  }
  return {
    ...page, event,
    tap(e = event()) { sync(); page.submit(e) },
    choose(value) { page.simulate({ ...event(), detail: { value } }) },
  }
}

test('C10 querying an uncertain extension twice cannot settle or extend the original order', () => {
  const { a, o, end } = extraCase()
  let page = extraPage(a, o)
  const consent = page.event(1)
  page.tap(consent)
  const id = o.extra.paymentNo
  assert.ok(id)
  page.tap(page.event(100))
  page.tap({ ...consent, timeStamp: 600 })
  assert.equal(o.extra.status, '待补款')
  assert.equal(finish(o), end)
  page.choose(2)
  page.tap()
  page.tap()
  page = extraPage(a, o)
  page.tap()
  assert.equal(o.extra.status, '核实中')
  assert.equal(o.extra.paymentNo, id)
  assert.equal(finish(o), end)
  page.choose(1)
  page.tap()
  assert.equal(o.segments.at(-1).paymentNo, id)
  assert.equal(finish(o), end + 60 * minute)
})

test('D13 → C15 交接不接受旧提议，只有未生成补款的本次申请可放弃', () => {
  const { a, o, handover, end } = extraCase()
  const page = extraPage(a, o)
  const old = page.event()
  const proposal = o.extra
  handover()
  assert.ok(approveExtra(a, o, '下单人'))
  assert.ok(payExtra(a, o, '成功'))
  page.tap(old)
  assert.equal(page.action.value, '')
  assert.match(page.blocked.value, /交接中/)
  assert.doesNotMatch(page.blocked.value, /内部测试原因/)
  assert.equal(o.extra, proposal)
  assert.equal(o.extra.status, '待双方确认')
  assert.ok(!o.extra.paymentNo && !o.reserved)
  assert.equal(finish(o), end)
  page.dismiss(page.event())
  assert.equal(o.extra, null)
  for (const by of ['人员', '下单人']) assert.ok(requestExtra(a, o, 1, by))
  assert.equal(o.extra, null)
})

test('C15 旧申请、旧账号和旧付款事件不能处置同状态的新一笔', () => {
  const { a, o } = extraCase()
  const page = extraPage(a, o)
  const old = page.event()
  page.dismiss(old)
  assert.equal(requestExtra(a, o, 1, '人员'), undefined)
  page.tap(old)
  page.dismiss(old)
  assert.equal(o.extra.status, '待双方确认')
  assert.ok(approveExtra(a, { ...o }, '下单人'))
  assert.ok(approveExtra({ ...a, id: 'other' }, o, '下单人'))
  page.tap()
  const payment = page.event()
  const id = o.extra.paymentNo
  page.dismiss(old)
  assert.ok(payExtra(a, o, '失败'))
  assert.equal(o.extra.paymentNo, id)
  assert.equal(o.reserved, 60)
  assert.equal(payExtra(a, o, '关单'), undefined)
  requestExtra(a, o, 1, '人员')
  approveExtra(a, o, '下单人')
  page.tap(payment)
  assert.ok(payExtra(a, o, '成功', false, id))
  assert.equal(o.extra.status, '待补款')
  assert.notEqual(o.extra.paymentNo, id)
  assert.equal(o.segments.length, 1)
})

test('C15 交接或资格变化拦截新补款，原笔未明确时保留预留，确认未付关单才释放', () => {
  for (const change of ['交接', '受限', '到期']) {
    const { a, o, p, handover, end } = extraCase()
    assert.equal(approveExtra(a, o, '下单人'), undefined)
    const page = extraPage(a, o)
    const pay = page.event()
    const before = { ...o.extra }
    if (change === '交接') handover()
    if (change === '受限') o.restricted = true
    if (change === '到期') p.until = end + 59 * minute
    page.tap(pay)
    assert.equal(page.action.value, '查询原补款')
    assert.ok(payExtra(a, o, '成功'))
    assert.ok(payExtra(a, o, '核实中'))
    assert.deepEqual(o.extra, before)
    assert.equal(o.reserved, 60)
    page.choose(2)
    page.tap()
    assert.equal(o.reserved, 0)
    assert.equal(finish(o), end)
    assert.deepEqual(o.segments, [{ ...before, status: '未付已关闭' }])
  }
})

test('C15 承接轮次已变不可继续确认，待补款也能按原号核对交接期间的明确到账', () => {
  const stale = extraCase()
  stale.o.version++
  assert.ok(approveExtra(stale.a, stale.o, '下单人'))
  assert.equal(stale.o.extra.status, '待双方确认')
  const { a, o, handover, end } = extraCase()
  approveExtra(a, o, '下单人')
  const id = o.extra.paymentNo
  handover()
  assert.ok(payExtra(a, o, '成功'))
  assert.equal(payExtra(a, o, '成功', true, id), undefined)
  assert.equal(o.segments[0].paymentNo, id)
  assert.equal(o.segments[0].status, '款项待客服核实')
  assert.equal(finish(o), end)
})

test('D13 → C15 核实中交接、失去资格或中断后，迟到成功仅原笔转客服，不延长不重扣', () => {
  for (const change of ['交接', '受限', '中断']) {
    const { a, o, handover, end } = extraCase()
    approveExtra(a, o, '下单人')
    payExtra(a, o, '核实中')
    const before = { ...o.extra }
    if (change === '交接') handover()
    if (change === '受限') o.restricted = true
    if (change === '中断') complete(a, o, true)
    const page = extraPage(a, o)
    assert.equal(page.action.value, '查询原补款')
    page.tap()
    assert.ok(payExtra(a, o, '成功'))
    assert.ok(payExtra(a, o, '成功', true, '上一笔'))
    assert.deepEqual(o.extra, before)
    assert.equal(o.reserved, 60)
    const query = page.event()
    page.choose(1)
    page.tap(query)
    page.tap(query)
    assert.ok(payExtra(a, o, '成功', true))
    assert.equal(o.extra, null)
    assert.equal(o.reserved, 0)
    assert.equal(finish(o), end)
    assert.deepEqual(o.segments, [{ ...before, status: '款项待客服核实' }])
    assert.match(o.review, /客服核实/)
  }
})

test('C03 refusing an address or receiving an unsupported city keeps the typed address and return key', async () => {
  const source = readFileSync(new URL('../pages/booking/place.vue', import.meta.url), 'utf8')
  const script = source.split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '').replace(/^import .*$/gm, '')
  const place = { key: 'owner-booking' }
  let returns = 0
  const uni = { chooseAddress: async () => { throw { errMsg: 'cancel' } } }
  const page = runInNewContext(script + ';({ value, message, chooseHome, choose })', {
    ref: value => ({ value }), computed: read => ({ get value() { return read() } }),
    onLoad: cb => cb({ region: '北京', home: '1' }), privatePage: () => ({ value: true }),
    place, uni, homeAddress, regions: { value: ['北京'] }, back() { returns++ },
  })
  page.value.value = '模拟路 5 号'
  await page.chooseHome()
  assert.match(page.message.value, /手动/)
  uni.chooseAddress = async () => ({ cityName: '未开通市', detailInfo: '其他地址' })
  await page.chooseHome()
  assert.match(page.message.value, /未开通/)
  assert.equal(page.value.value, '模拟路 5 号')
  page.choose()
  page.choose()
  assert.equal(returns, 1)
  assert.equal(place.key, 'owner-booking')
  assert.equal(place.result.location, '北京 · 模拟路 5 号')
})

test('C08 rejecting a proposal after a schedule change leaves the application unpaid', () => {
  const { a, d } = sample()
  let at = now
  a.time = () => at
  const o = create(a, { ...d, scenario: '无人可接' }, { coordinate: true })
  propose(a, o)
  at = o.offer.start
  assert.match(confirmOffer(a, o, o.offer.version), /失效/)
  assert.equal(o.status, '待客服协调')
  assert.equal(o.offer, null)
  assert.equal(o.hold || o.deadline || o.occupied, undefined)
  assert.match(propose(a, o), /不可用/)
})
