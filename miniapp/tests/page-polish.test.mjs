import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { familyHint, localAccount } from '../utils/family.js'
import { bookingDays, bookingPeriods } from '../utils/booking-time.js'
import { checkSlot, draftError, draftIssues, offers, pickPatient, quote, windowFor } from '../utils/booking.js'
import { initBenefits, addPoints, holdPoints, resolvePoints, claim } from '../utils/benefits.js'
import { cardLabel, pointEntry, pointsUnavailable } from '../utils/benefit-display.js'
import { ownOrders } from '../utils/orders.js'
import { createMarket } from '../mock/benefits.js'
import { services } from '../mock/services.js'
import { orders } from '../mock/orders.js'
import { now } from '../mock/booking.js'
import { day } from '../utils/format.js'

const account = () => initBenefits(localAccount('demo'), createMarket())
function draft(id) {
  const item = services.find((s) => s.id === id)
  return {
    item, price: item.price * 100, region: '北京', patientId: 'p1', start: now + day,
    contact: '体验家属', phone: '10000000000', location: '样例院区',
  }
}

test('会员、积分和券只走一条互斥的页面分支', () => {
  const page = readFileSync(new URL('../pages/benefits/index.vue', import.meta.url), 'utf8')
  const branches = [...page.matchAll(/<template v-(if|else-if)="tab === '([a-z]+)'">/g)]
  assert.deepEqual(branches.map(([, condition, tab]) => [condition, tab]), [
    ['if', 'member'], ['else-if', 'points'], ['else-if', 'coupons'],
  ])
  const [, member, points, coupons] = page.split(/<template v-(?:if|else-if)="tab === '[a-z]+'">/)
  assert.match(member, /购买记录/)
  assert.doesNotMatch(member + points, /领券中心/)
  assert.match(points, /变动明细/)
  assert.match(coupons, /领券中心/)
})

test('同一笔积分冻结后抵扣一次，解冻恢复可用，原始流水可追溯', () => {
  const a = account()
  const source = addPoints(a, 900, '消费样例')
  const order = { no: '订单一' }
  holdPoints(a, order, 300)
  assert.equal(pointEntry(a.pointLog[0]).type, '冻结')
  assert.equal(a.points, 600)
  resolvePoints(a, order, true)
  resolvePoints(a, order, true)
  assert.equal(a.pointLog.length, 3)
  const used = pointEntry(a.pointLog[0])
  assert.equal(used.quantity, '300 分')
  assert.equal(used.balance, '可用余额 600')
  assert.equal(used.source, source.id)
  assert.equal(used.no, order.no)
  assert.equal(a.pointLog[0].balance, 600)
  const cancelled = { no: '订单二' }
  holdPoints(a, cancelled, 50)
  resolvePoints(a, cancelled, false)
  assert.equal(pointEntry(a.pointLog[0]).type, '解冻')
  assert.equal(a.points, 600)
  assert.equal(source.locked, 0)
  assert.equal(pointEntry({ type: '扣回赠分', amount: -700, balance: -100 }).balance, '待补 100')
})

test('新单仅一份档案仍须选人，代办可后补，普通到院不能跳过地点和时间', () => {
  const a = account()
  const d = { ...draft('report'), patientId: '', task: '代取报告', delivery: '当面交接',
    location: '', start: 0, undecided: true }
  assert.equal(a.family.length, 1)
  assert.deepEqual(Object.keys(draftIssues(a, d)), ['patient'])
  pickPatient(d, 'p1')
  assert.equal(draftError(a, d), '')
  assert.deepEqual(Object.keys(draftIssues(a, { ...d, task: '', delivery: '' })), ['task', 'delivery'])
  assert.deepEqual(Object.keys(draftIssues(a, { ...d, item: draft('halfday').item })), ['location', 'time'])
  assert.deepEqual(Object.keys(draftIssues(a, { ...d, phone: '123', contact: ' ' })), ['contact', 'phone'])
})

test('紧急联系按项目核对，换人清除本次确认和授权，保留手填业务联系人', () => {
  const a = account(), d = draft('surgery')
  a.family.push({ id: 'p2', name: '另一位' })
  assert.deepEqual(Object.keys(draftIssues(a, d)), ['emergency', 'emergencyPhone'])
  d.reuse = true
  assert.equal(draftError(a, d), '')
  Object.assign(d, { reuse: false, emergency: '家人', emergencyPhone: '10000000001',
    grants: { identity: 'chen' }, care: { confirmed: true }, ability: '日语' })
  assert.equal(draftError(a, d), '')
  pickPatient(d, 'p1')
  assert.equal(d.care.confirmed, true)
  pickPatient(d, 'p2')
  assert.deepEqual([d.grants, d.care, d.emergency, d.emergencyPhone, d.ability, d.reuse], [{}, {}, '', '', '', false])
  assert.deepEqual([d.phone, d.contact], ['10000000000', '体验家属'])
  assert.match(draftError(a, d), /紧急/)
})

test('同名区分不展示证件和完整生日、电话，样卡隐藏内部键，正式卡号可查', () => {
  const p = { id: 'p1', name: '小艾', relation: '家人', birthday: '1997-03-14', phone: '10000000001' }
  const list = [p, { ...p, id: 'p2' }]
  assert.equal(familyHint(p, [p]), '家人')
  assert.equal(familyHint(p, [p, { ...list[1], relation: '本人' }]), '家人')
  assert.equal(familyHint(p, [p, { ...list[1], birthday: '2000-05-04' }]), '家人 · 1997 年生')
  assert.match(familyHint(p, list), /1997 年生 · 电话尾号 0001/)
  assert.notEqual(familyHint(p, list), familyHint(list[1], list))
  assert.doesNotMatch(familyHint(p, list), /p1|03-14|10000000001/)
  for (const c of account().passes) assert.ok(!cardLabel(c).includes(c.id))
  assert.equal(cardLabel({ id: 'K000002' }), '卡号 K000002')
})

test('切换优惠与积分仅试算，会员、券、次卡和禁用原因匹配原报价', () => {
  const a = account(), d = draft('halfday')
  a.level.rank = 1
  addPoints(a, 3000, '体验积分')
  claim(a, 'service')
  const before = JSON.stringify(a)
  const best = quote(a, d)
  assert.deepEqual([best.points, best.credit, best.amount], [2880, 2880, 25920])
  const coupon = offers(a, d).find((p) => p.coupon)
  assert.match(pointsUnavailable(coupon, d.item, a.points), /不能与积分同用/)
  assert.equal(quote(a, { ...d, plan: coupon.id }).points, 0)
  assert.equal(quote(a, { ...d, usePoints: false }).id, coupon.id)
  const disabled = quote(a, { ...d, plan: best.id, usePoints: false })
  assert.deepEqual([disabled.points, disabled.credit, disabled.amount], [0, 0, 28800])
  assert.deepEqual(quote(a, { ...d, plan: disabled.id, usePoints: true }), best)
  assert.match(pointsUnavailable(offers(a, d).find((p) => p.pass && !p.reason), d.item, a.points), /次卡/)
  for (const rules of [{ pointsEnabled: false }, { pointsCap: 0 }]) {
    const item = { ...d.item, ...rules }
    assert.match(pointsUnavailable(quote(a, { ...d, item }), item, a.points), /未开放/)
  }
  assert.equal(JSON.stringify(a), before)
})

test('订单状态数保留账号范围和全部状态，其他状态不挤进快捷格', () => {
  assert.equal(ownOrders(orders, 'demo').length, 8)
  assert.equal(ownOrders(orders, 'other').length, 1)
  assert.equal(ownOrders(orders, '').length, 0)
  for (const n of [0, 1, 9, 10, 99, 100, 158]) {
    const rows = Array.from({ length: n }, () => ({ owner: 'demo', status: '服务中' }))
    assert.equal(ownOrders([...orders, ...rows], 'demo', '服务中').length, n)
  }
})

test('选时仅展示开放日期，按北京时间标出今天、明天与星期，保留提前预约限制', () => {
  const d = { ...draft('surgery'), days: 7, start: 0 }
  const days = bookingDays(d)
  assert.equal(days.length, 8)
  assert.deepEqual(days.slice(0, 3).map((x) => [x.label, x.date, x.disabled]), [
    ['今天', '12/17', true], ['明天', '12/18', true], ['周六', '12/19', false],
  ])
  assert.equal(days.at(-1).start + day, windowFor(d).end)
  assert.deepEqual(bookingDays({ ...d, days: 0 }), [])
  assert.deepEqual(bookingDays({ ...d, days: 1 }), [])
})

test('日间与跨午夜按开始时间分组，可约状态逐项沿用原校验', () => {
  const a = account()
  for (const id of ['halfday', 'emergency']) {
    const d = { ...draft(id), days: 7, start: 0 }
    const { earliest } = windowFor(d)
    const groups = bookingPeriods(a, d, bookingDays(d)[0], earliest)
    const night = id === 'emergency'
    assert.deepEqual(groups.map((group) => group.label), night ? ['凌晨', '晚间'] : ['上午', '下午'])
    const slots = groups.flatMap((group) => group.slots)
    assert.equal(slots.length, night ? 5 : 10)
    assert.equal(slots.filter((slot) => slot.start === earliest).length, 1)
    assert.equal(slots.find((slot) => !slot.disabled).label, night ? '22:00' : '11:00')
    for (const slot of slots) {
      const result = checkSlot(a, { ...d, start: slot.start })
      assert.equal(slot.disabled, !!(result.error || result.empty))
    }
    assert.equal(d.start, 0)
  }
})

test('非整点最早时间保留且按序排列，无可接人员时全部禁选', () => {
  const d = { ...draft('halfday'), days: 7, start: 0, offset: 1 }
  const a = account(), date = bookingDays(d)[0], { earliest } = windowFor(d)
  const groups = bookingPeriods(a, d, date, earliest)
  assert.deepEqual(groups[0].slots.map((slot) => slot.label), ['08:00', '09:00', '10:00', '11:00', '11:01'])
  const none = bookingPeriods({ ...a, team: [] }, d, date, earliest)
  assert.ok(none.flatMap((group) => group.slots).every((slot) => slot.disabled))
})
