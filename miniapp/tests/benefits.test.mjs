import test from 'node:test'
import assert from 'node:assert/strict'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { day, minute } from '../utils/format.js'
import {
  initBenefits,
  progress,
  feeQuote,
  upgrade,
  addPoints,
  expirePoints,
  claim,
  recover,
  gift,
  transfer,
  remaining,
  refreshAccount,
  availability,
} from '../utils/benefits.js'
import { quote, submit } from '../utils/booking.js'
import { purchase, accept, checkout, settle } from '../utils/settlement.js'
import { arrive, cancel, startService, complete, confirmCompletion } from '../utils/fulfillment.js'
const account = (id = 'demo', m = createMarket()) => initBenefits(localAccount(id), m)
function buy(a, id = 'three', key = 'one') {
  const item = a.market.plans.find((p) => p.id === id)
  return purchase(a, 'card', id, quote(a, { kind: 'card', item, price: item.price }), key)
}
function visit(a, c) {
  const item = services[0],
    d = {
      item,
      key: 'care',
      price: 29800,
      patientId: 'p1',
      location: '样例',
      region: '上海',
      days: 7,
      start: now + 120 * minute,
      requested: 'chen',
      contact: '家属',
      phone: '10000000000',
      plan: c.id + '-care',
    }
  const { order: o } = submit(a, d, quote(a, d))
  settle(a, o)
  accept(a, o, 'chen', o.invitation.id)
  return o
}
test('E01 按净额与次数跨级，退单进入复核，不追降', () => {
  const a = account()
  a.market.basis = 'amount'
  const o = buy(a, 'year').order
  settle(a, o)
  assert.deepEqual(progress(a), { amount: 109800, count: 0 })
  assert.equal(a.level.rank, 2)
  o.refunded = 105000
  upgrade(a, true)
  assert.ok(a.qualificationReview)
  a.market.basis = 'count'
  upgrade(a)
  assert.equal(a.level.rank, 2)
})
test('E02 连续补差、切换全价、会费不送分或产生预约', () => {
  const a = account()
  for (const [n, due] of [
    [1, 3900],
    [2, 6000],
    [3, 10000],
  ]) {
    const q = feeQuote(a, n)
    assert.equal(q.amount, due)
    const { order: o } = purchase(a, 'fee', n, q, 'm' + n)
    settle(a, o)
    settle(a, o)
    assert.equal(a.level.rank, n)
  }
  assert.equal(a.orders.length + a.points, 0)
  const b = account()
  b.market.mode = '全价'
  settle(b, purchase(b, 'fee', 1, feeQuote(b, 1), 'x').order)
  assert.equal(feeQuote(b, 2).amount, 9900)
})
test('E02 零差额要确认，付款中已达标须查账', () => {
  const a = account()
  settle(a, purchase(a, 'fee', 1, feeQuote(a, 1), 'm').order)
  a.market.levels[2].price = a.market.levels[1].price
  const q = feeQuote(a, 2)
  assert.equal(q.amount, 0)
  assert.equal(a.level.rank, 1)
  purchase(a, 'fee', 2, q, 'g')
  assert.equal(a.level.rank, 2)
  const o = purchase(a, 'fee', 3, feeQuote(a, 3), 'd').order
  a.level = { rank: 3, source: '自动升级' }
  settle(a, o)
  assert.equal(o.payment, '核实中')
  assert.equal(a.level.rank, 3)
})
test('E03 负分补足后到期只清本批剩余，过期事件幂等', () => {
  const a = account()
  addPoints(a, 20, 'A')
  recover(a, 100, 'A')
  assert.equal(a.points, -80)
  addPoints(a, 120, 'B')
  addPoints(a, 500, 'C', '赠送', 0)
  a.time = () => now + 366 * day
  expirePoints(a)
  expirePoints(a)
  assert.equal(a.points, 500)
})
test('E03 跨日先到期批次已锁部分按原单抵扣，购卡只赠一次', () => {
  const a = account()
  addPoints(a, 100, 'A', '赠送', now + minute)
  const o = buy(a).order
  assert.equal(a.batches[0].locked, 100)
  a.time = () => now + day
  expirePoints(a)
  settle(a, o)
  settle(a, o)
  assert.equal(a.points, 597)
  assert.equal(a.batches[0].locked, 0)
})
test('E04 多渠道共用领券额度，购卡只抵指定套餐券', () => {
  const a = account(),
    b = account('other', a.market)
  claim(a, 'service')
  assert.match(claim(a, 'service', '指定发放'), /上限/)
  a.market.activities[1].stock = 1
  claim(a, 'pass')
  assert.match(claim(b, 'pass'), /领光/)
  const o = buy(a).order
  assert.equal(o.amount, 58800)
  assert.equal(a.coupons[1].held, o.no)
  assert.ok(!a.coupons[0].held)
})
test('E05–07 最后一张，支付未知、核实关单、重试与重复成功', async () => {
  const a = account(),
    b = account('other', a.market)
  a.market.plans[1].stock = 1
  const o = buy(a).order
  await checkout(a, o, 4)
  assert.match(buy(b).error, /售罄/)
  assert.equal(buy(a).order, o)
  await checkout(a, o, 5, true)
  const next = buy(b).order
  await checkout(b, next, 6)
  await checkout(b, next, 0)
  assert.equal(b.passes.length, 1)
  assert.equal(b.orders.length, 0)
  a.market.plans[1].enabled = false
  assert.equal(availability(a, a.market.plans[1]).reason, '已停售')
})
test('E08–09 购卡、占次、签到、验证激活、正式完成逐步核对同一卡号', () => {
  const a = account(),
    o = buy(a).order
  settle(a, o)
  const c = a.passes[0],
    g = c.groups[0],
    state = () => [remaining(c), g.held, g.used]
  assert.deepEqual(state(), [3, 0, 0])
  const v = visit(a, c)
  assert.deepEqual(state(), [2, 1, 0])
  arrive(a, v)
  assert.deepEqual(state(), [2, 1, 0])
  assert.ok(!c.activated)
  startService(a, v, v.version, v.code)
  startService(a, v, v.version, v.code)
  assert.deepEqual(state(), [2, 0, 1])
  assert.equal(c.activated, v.start)
  complete(a, v)
  confirmCompletion(v)
  refreshAccount(a)
  assert.deepEqual(progress(a), { amount: 59800, count: 1 })
  assert.equal(a.points, 598)
})
test('E09 取消释放占用不激活，不退购卡款', () => {
  const a = account(),
    o = buy(a).order
  settle(a, o)
  const c = a.passes[0],
    v = visit(a, c)
  assert.ok(gift(a, c).error)
  cancel(a, v, '取消')
  assert.equal(remaining(c), 3)
  assert.ok(!c.activated)
  assert.equal(a.points, 598)
  assert.equal(o.status, '已完成')
})
test('E10–11 撤回与领取互斥，旧轮次失效，转赠不改激活与付款人', () => {
  const a = account(),
    b = account('other', a.market)
  settle(a, buy(a).order)
  const c = a.passes[0],
    first = gift(a, c)
  assert.equal(first.end, now + day)
  transfer(a, a, first.key, '撤回')
  const r = gift(a, c)
  assert.ok(transfer(a, b, first.key, '领取'))
  assert.equal(c.gift, r.no)
  assert.equal(transfer(a, b, r.key, '领取'), undefined)
  assert.ok(transfer(a, a, r.key, '撤回'))
  assert.ok(transfer(a, b, r.key, '领取'))
  assert.ok(gift(b, c).error)
  assert.equal(b.passes.length, 1)
  assert.equal(c.buyer, a.id)
  assert.equal(c.owner, b.id)
  assert.ok(!c.activated)
  assert.equal(b.points, 0)
})
test('E10 截止时间取更早者，旧超时不能解冻新一轮', () => {
  const a = account()
  settle(a, buy(a).order)
  const c = a.passes[0]
  c.activateBy = now + minute
  const r = gift(a, c)
  assert.equal(r.end, c.activateBy)
  a.time = () => now + minute
  assert.equal(transfer(a, a, r.key, '撤回'), '已超时')
  assert.ok(!c.gift)
})
