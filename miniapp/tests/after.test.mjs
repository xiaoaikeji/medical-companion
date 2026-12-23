import test from 'node:test'
import assert from 'node:assert/strict'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import { now } from '../mock/booking.js'
import { day } from '../utils/format.js'
import {
  initBenefits,
  addPoints,
  accrue,
  claim,
  feeQuote,
  gift,
  transfer,
  remaining,
  expirePoints,
  net,
} from '../utils/benefits.js'
import { occupy, quote } from '../utils/booking.js'
import { purchase, settle } from '../utils/settlement.js'
import { cancel, confirmCompletion, complete, startService } from '../utils/fulfillment.js'
import { applyRefund, available, held, refundEvent } from '../utils/refunds.js'
import {
  appeal,
  appealResult,
  moderate,
  rate,
  publicRating,
  complain,
  complaintEvent,
  score,
} from '../utils/reviews.js'
const account = (id = 'demo', m = createMarket()) => initBenefits(localAccount(id), m)
function service(amount = 30000, status = '已完成') {
  const a = account(),
    o = {
      no: 'O',
      owner: a.id,
      price: amount,
      amount,
      status,
      assigned: 'li',
      finishedBy: 'li',
      started: now,
      completedAt: now + day,
      payment: '已付款',
      item: {},
      quote: {},
      issues: [],
      version: 1,
      segments: [],
    }
  a.orders.push(o)
  return { a, o }
}
function request(a, o, amount, options = {}, x = o) {
  const { row, error } = applyRefund(a, o, x, {
    amount,
    reason: '申请核实',
    key: 'R' + (x.refunds?.length || 0),
    ...options,
  })
  assert.ok(row, error)
  return (e, p) => refundEvent(a, o, x, row.no, e, p)
}
function buy(a, id = 'mix') {
  const item = a.market.plans.find((p) => p.id === id)
  const o = purchase(a, 'card', id, quote(a, { kind: 'card', item, price: item.price }), 'K').order
  settle(a, o)
  return o
}
test('E12 取消确认后才退券分，开始与取消互斥，禁止他人操作', () => {
  const { a, o } = service(30000, '待服务')
  o.started = 0
  o.occupied = true
  o.pointsResolved = true
  claim(a, 'service')
  const v = a.coupons[0]
  v.held = o.no
  v.used = true
  o.quote.coupon = v.id
  assert.ok(cancel(account('other'), o, '时间变化'))
  assert.ok(cancel(a, o, ''))
  cancel(a, o, '时间变化')
  assert.equal(o.status, '已取消')
  assert.equal(v.held, o.no)
  assert.ok(startService(a, o, 1, ''))
  assert.equal(o.refunds[0].status, '处理中')
  refundEvent(a, o, o, o.refunds[0].no, '成功')
  assert.equal(v.held, '')
  const b = service(30000, '服务中')
  cancel(b.a, b.o, '时间变化')
  assert.equal(b.o.status, '服务中')
  assert.equal(b.o.refunds, undefined)
})
test('E12 到场先核实，未明确的款项不关闭，确认后仍全额', () => {
  const { a, o } = service(30000, '待服务')
  o.started = 0
  o.payment = '核实中'
  assert.ok(cancel(a, o, '时间变化'))
  o.payment = '已付款'
  o.arrived = now
  cancel(a, o, '时间变化')
  assert.ok(o.cancelReview)
  cancel(a, o, '时间变化', true)
  assert.equal(o.refunds[0].status, '待审核')
  assert.ok(refundEvent(a, o, o, o.refunds[0].no, '核准', { amount: 2000, reason: '少退' }))
})
test('E13–14 300 已退 50、在途 100、余 150，重放、失败和冲突凭证均保留历史', () => {
  const { a, o } = service()
  const cb = request(a, o, 5000)
  cb('核准')
  cb('成功', { receipt: 'a' })
  cb('成功')
  const busy = request(a, o, 10000)
  busy('核准')
  busy('未明')
  assert.equal(available(o), 15000)
  assert.equal(held(o), 10000)
  const next = request(a, o, 2000)
  assert.ok(next('核准'))
  assert.ok(busy('成功', { receipt: 'a' }))
  busy('核实失败')
  next('核准')
  next('本地写入失败')
  assert.equal(o.refunded, 5000)
  assert.ok(next('成功'))
  next('补记')
  next('补记')
  assert.equal(o.refunded, 7000)
  assert.equal(held(o), 0)
  assert.equal(o.status, '已完成')
})
test('E14 第七章 250、2000 分、券、分次赠分及一次返还', () => {
  const { a, o } = service(25000)
  claim(a, 'service')
  const v = a.coupons[0]
  addPoints(a, 2000, 'orig')
  occupy(a, o, { amount: 25000, coupon: v.id, points: 2000 })
  settle(a, o)
  o.status = '已完成'
  accrue(a, o)
  assert.equal(a.points, 250)
  const one = request(a, o, 5000)
  one('核准')
  one('成功')
  assert.equal(a.points, 200)
  assert.equal(v.held, o.no)
  const two = request(a, o, 20000)
  two('核准')
  two('成功')
  two('成功')
  assert.equal(o.recovered, 250)
  assert.equal(a.points, 2000)
  assert.equal(v.held, '')
  assert.equal(o.allocations[0].returned, 2000)
})
test('E14 §5.40 部分返券后再次占用、人工提前返分与已豁免不得重复', () => {
  const { a, o } = service(25000)
  claim(a, 'service')
  const v = a.coupons[0]
  addPoints(a, 2000, 'orig')
  occupy(a, o, { amount: 25000, coupon: v.id, points: 2000 })
  settle(a, o)
  o.status = '已完成'
  accrue(a, o)
  const one = request(a, o, 5000)
  one('核准', { credit: 500, voucher: '返原券', recover: 0, reason: '客服核实' })
  one('成功')
  v.held = 'new'
  const two = request(a, o, 20000)
  two('核准')
  two('成功')
  assert.equal(o.recovered, 200)
  assert.equal(o.waived, 50)
  assert.equal(v.held, 'new')
  assert.equal(a.points, 2050)
})
test('E14 原批次首次补期后再退不延长，赠分自然过期不重复扣', () => {
  const { a, o } = service(10000)
  addPoints(a, 100, 'original', '赠送', now + day)
  occupy(a, o, { amount: 10000, points: 100 })
  settle(a, o)
  o.status = '已完成'
  accrue(a, o)
  a.time = () => now + 366 * day
  expirePoints(a)
  const cb = request(a, o, 10000)
  cb('核准')
  cb('成功')
  assert.equal(a.points, 100)
  assert.equal(a.batches.at(-1).expires, now + 373 * day)
  const b = { ...service(10000).o, no: 'reused' }
  a.orders.push(b)
  occupy(a, b, { amount: 10000, points: 100 })
  settle(a, b)
  b.status = '已完成'
  a.time = () => now + 374 * day
  const second = request(a, b, 10000)
  second('核准')
  second('成功')
  assert.equal(a.points, 0)
})
test('E13 §5.48 两次代取报告建议 90，未选组仍有3次，手调不改分摊', () => {
  const a = account(),
    o = buy(a),
    c = a.passes[0]
  const cb = request(a, o, 9000, { shares: [{ key: 'report', n: 2 }] })
  assert.equal(o.refunds[0].reference, 9000)
  assert.equal(remaining(c), 3)
  cb('核准', { amount: 8000, reason: '已协商' })
  cb('成功')
  assert.equal(remaining(c), 3)
  assert.equal(net(o), 82000)
  const two = request(a, o, 82000)
  assert.equal(o.refunds[1].reference, 81000)
  two('核准', { amount: 82000, reason: '按实际余款核准' })
  two('成功')
  assert.equal(remaining(c), 0)
  assert.equal(o.stockReleased, true)
})
test('E13 未用整卡自动退，已领必须人工，缺参考不填金额', () => {
  const a = account(),
    o = buy(a)
  delete a.passes[0].groups[1].reference
  const r = request(a, o, 9000, { shares: [{ key: 'report', n: 2 }] })
  assert.ok(r('核准'))
  r('驳回')
  const b = account(),
    s = buy(b, 'three')
  request(b, s, 59800)
  assert.equal(s.refunds[0].status, '处理中')
  const p = account(),
    q = account('other', p.market),
    t = buy(p, 'three'),
    round = gift(p, p.passes[0])
  p.lookup = () => q
  assert.ok(applyRefund(p, t, t, { reason: '退卡', key: 'k' }).error)
  transfer(p, q, round.key, '领取')
  request(p, t, 59800)
  assert.equal(t.refunds[0].status, '待审核')
  assert.ok(q.passes[0].frozen)
})
test('E13 升级依赖、退差额、独立新资格不覆盖', () => {
  const a = account()
  const upgrade = (n) => {
    const o = purchase(a, 'fee', n, feeQuote(a, n), 'M' + n).order
    settle(a, o)
    return o
  }
  const silver = upgrade(1),
    gold = upgrade(2)
  assert.ok(applyRefund(a, silver, silver, { key: 'W', reason: '退会' }).error)
  const one = request(a, gold, 1000, { keep: true })
  one('核准')
  one('成功')
  assert.equal(a.level.rank, 2)
  assert.equal(feeQuote(a, 3).off, 8900)
  const two = request(a, gold, 5000)
  two('核准')
  a.level = { rank: 3, source: '自动升级' }
  two('成功')
  assert.equal(a.level.rank, 3)
})
test('E13 独立补款只退当前未用段，不减基础服务实付', () => {
  const { a, o } = service()
  o.extended = 60
  const x = { no: 'E1', amount: 10000, status: '未履行待核退', minutes: 60 }
  o.segments.push(x)
  const cb = request(a, o, 50, {}, x)
  cb('核准')
  cb('成功')
  assert.equal(x.refunded, 10000)
  assert.equal(net(o), 30000)
  assert.equal(o.extended, 0)
})
test('E15 检测拒绝可纠正，首发后只改一次，隐藏及旧回调不会恢复已撤版', () => {
  const { a, o } = service(),
    t = o.completedAt
  assert.ok(rate(a, o, a, { stars: 6 }, t))
  rate(a, o, a, { stars: 4, text: '准时', images: ['one', 'two'] }, t)
  moderate(o, 1, '文字通过', t)
  assert.equal(publicRating(o), undefined)
  moderate(o, 1, '图片未通过', t)
  rate(a, o, a, { stars: 5, version: 1 }, t)
  assert.equal(score([{ order: o }], 'li'), '5.0 分')
  rate(a, o, a, { stars: 2, version: 2, text: '说明' }, t + 1)
  moderate(o, 2, '全部通过')
  assert.equal(publicRating(o), undefined)
  moderate(o, 3, '文字未通过')
  rate(a, o, a, { stars: 2, version: 3 }, t + day * 2)
  assert.equal(publicRating(o).stars, 2)
  assert.ok(o.lowScore)
  moderate(o, 4, '隐私隐藏')
  moderate(o, 4, '全部通过')
  assert.equal(publicRating(o), undefined)
  moderate(o, 4, '复核恢复')
  assert.ok(rate(a, o, a, { stars: 3, version: 4 }, t + 1))
})
test('E15 正式完单起 15 天首评、公开后 24 小时改评', () => {
  const { a, o } = service()
  const t = o.completedAt
  assert.ok(rate(a, o, a, { stars: 4 }, t + day * 15))
  assert.ok(!o.rating)
  rate(a, o, a, { stars: 4 }, t + day * 14)
  assert.ok(rate(a, o, a, { stars: 5, version: 1 }, t + day * 15))
})
test('E16 交接以实际结束人为准，不跟随计佣收款人、邀请或未生效申请', () => {
  for (const id of ['li', 'zhang']) {
    const { a, o } = service(30000, '服务中'),
      zhang = account('zhang'),
      li = account('li')
    a.team = [zhang, li].map((p) => ({ id: p.id, user: p.id, status: '已通过', bound: true }))
    o.assigned = id
    o.payee = 'zhang'
    o.requested = 'zhang'
    o.handover = id === 'zhang' ? { status: '待客服交接' } : null
    complete(a, o, false, now, now + 1000)
    assert.ok(rate(a, o, a, { stars: 4 }))
    confirmCompletion(o)
    const right = id === 'li' ? li : zhang,
      old = right === li ? zhang : li
    rate(a, o, a, { stars: 4 })
    assert.ok(rate(a, o, old, { stars: 5 }))
    assert.ok(!rate(a, o, right, { stars: 3, text: '内部' }))
    const d = { text: '请核实', version: 1 }
    assert.ok(appeal(a, o, old, d))
    assert.ok(!appeal(a, o, right, d))
    assert.equal(publicRating(o).stars, 4)
    assert.doesNotMatch(JSON.stringify(publicRating(o)), /内部|请核实|owner/)
    appealResult(o, false)
    assert.equal(o.issues.length, 0)
  }
})
test('E17 同单投诉退款撤一项仍暂停，最后恢复剩余时长，完单不重启', () => {
  const { a, o } = service(30000, '待用户确认完成')
  const t = Date.now()
  o.completeAt = t + 12345
  complain(a, o, { type: '服务', text: '需核实', key: 'A' }, t)
  const c = o.complaints[0]
  assert.equal(c.due - c.at, day * 3)
  assert.equal(c.first - c.at, day)
  const cb = request(a, o, 500)
  complaintEvent(a, o, c.no, '响应')
  complaintEvent(a, o, c.no, '撤销')
  assert.equal(o.completeAt, 0)
  assert.ok(complaintEvent(a, o, c.no, '结案'))
  cb('驳回')
  assert.ok(Math.abs(o.completeAt - Date.now() - 12345) < 1000)
  confirmCompletion(o)
  complain(a, o, { type: '服务', text: '需核实', key: 'B' })
  complaintEvent(a, o, o.complaints[0].no, '结案')
  assert.equal(o.completeAt, 0)
})
