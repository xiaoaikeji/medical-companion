import test from 'node:test'
import assert from 'node:assert/strict'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import { now } from '../mock/booking.js'
import { day } from '../utils/format.js'
import { initBenefits, claim, addPoints } from '../utils/benefits.js'
import {
  wallet,
  totals,
  reconcile,
  commission,
  verifyPayee,
  compensationResult,
  recoverIncome,
  correct,
  cashQuote,
  withdrawFunds,
  withdrawEvent,
} from '../utils/income.js'
import { clearance, closeAccount } from '../utils/closure.js'
const profile = (id = 'u', m = createMarket()) => initBenefits(localAccount(id), m)
function fixture(post = true) {
  const a = profile('staff'),
    w = wallet(a),
    p = { id: 'p', user: a.id, bound: true }
  a.team = [p]
  a.application = p
  w.dest = { method: '微信' }
  const o = {
    owner: 'user',
    assigned: 'p',
    finishedBy: 'p',
    started: now,
    ended: now + 1000,
    completedAt: now + 2000,
    status: '已完成',
    price: 30000,
    no: 'A',
    segments: [],
    quote: { pass: 'K' },
    amount: 0,
  }
  const sync = (t) => reconcile([{ order: o }], a.team, (id) => (id === a.id ? a : null), t || now + 4 * day)
  if (post) sync()
  const cash = (amount = 20000, key = 'W') =>
    withdrawFunds(a, a, cashQuote(a, amount, w.dest.method, w.dest.tail), key)
  const event = (e, opts = {}) =>
    withdrawEvent(a, w.requests[0].no, e, {
      actor: a,
      operator: '本地运营',
      amount: w.requests[0].net,
      mask: w.requests[0].to.mask,
      receipt: 'P',
      ...opts,
    })
  return { a, w, o, sync, cash, event }
}
test('E18 取消单仅平台补偿一次，用户退款与正常计佣均不变', () => {
  const { a, w, o, sync } = fixture(false)
  Object.assign(o, {
    started: 0,
    status: '已取消',
    cancelReason: '用户取消',
    cancelledAt: now,
    refunded: 30000,
    compensation: {
      staff: 'p',
      user: a.id,
      status: '待审核',
      departure: now - 1,
      journey: '已出发',
      photo: '示例',
    },
  })
  assert.ok(compensationResult(profile(), o, 3000, '核对'))
  assert.ok(!compensationResult(a, o, 3000, '核对'))
  compensationResult(a, o, 3000, '重试')
  sync()
  assert.equal(w.free, 3000)
  assert.equal(w.log.length, 1)
  assert.equal(o.refunded, 30000)
  assert.equal(w.commission.length, 0)
})
test('E18 驳回保留原因，无到账流水', () => {
  const { a, w, o } = fixture(false)
  Object.assign(o, {
    started: 0,
    status: '已取消',
    cancelReason: '时间',
    cancelledAt: now,
    compensation: {
      staff: 'p',
      user: a.id,
      status: '待审核',
      departure: now - 1,
      journey: '已出发',
      photo: '示例',
    },
  })
  compensationResult(a, o, 0, '凭据不清')
  assert.equal(o.compensation.result, '凭据不清')
  assert.equal(w.log.length, 0)
})
test('E19–20 完单、暂停、按原日期复核到期，次卡原价 80% 和已履约加时独立', () => {
  const { a, o, w, sync } = fixture(false)
  o.status = '待用户确认完成'
  sync()
  assert.equal(w.commission.length, 0)
  o.status = '已完成'
  o.segments.push(
    { no: 'B', started: now, ended: now + 10, status: '已完成', staff: 'p', amount: 5000 },
    { no: 'C', status: '未履行待核退', amount: 10000 },
  )
  sync(now + day)
  assert.equal(totals(a).waiting, 29000)
  o.refunds = [{}]
  sync()
  assert.equal(totals(a).paused, 24000)
  assert.equal(w.free, 5000)
  o.complaints = [{}]
  o.refunds[0].closed = 1
  sync()
  assert.equal(w.free, 5000)
  o.complaints[0].closed = 1
  sync()
  sync()
  assert.equal(w.free, 29000)
  assert.equal(w.log.length, 2)
  assert.equal(commission({ ...o, commission: { fixed: 6000 } }), 6000)
  assert.equal(commission({ ...o, price: 103 }), 82)
})
test('E20 交接先核一人，非履约者无权，锁定后不被换绑改写', () => {
  const { o, a, w, sync } = fixture(false)
  o.commissionReview = true
  o.serviceHistory = [{ staff: 'p', from: now, to: now + 200 }]
  o.lastTransfer = now + 200
  o.finishedBy = 'q'
  sync()
  assert.equal(w.free, 0)
  assert.ok(verifyPayee(o, o, 'other', 20000, '不符合'))
  verifyPayee(o, o, 'p', 20000, '已核实')
  sync(now + day)
  a.team[0].user = 'other'
  sync()
  assert.equal(w.free, 20000)
  assert.ok(verifyPayee(o, o, 'q', 5000, '第二次'))
  assert.equal(w.log.length, 1)
})
test('E20 余额 240 → 冻结 200 → 核准追回 100 → 撤回释放 → 可用 140', () => {
  const { a, w, cash, event } = fixture()
  assert.equal(w.free, 24000)
  cash()
  assert.deepEqual([w.free, w.frozen], [4000, 20000])
  recoverIncome(a, 'A', 14000, '核实')
  assert.deepEqual([w.free, w.frozen, totals(a).owed], [0, 20000, 6000])
  assert.match(cash(1000, 'other').error, /追回/)
  event('撤回')
  event('撤回')
  assert.deepEqual([w.free, w.frozen, totals(a).owed], [14000, 0, 0])
  assert.deepEqual(
    w.log.map((f) => f.free),
    [-6000, 20000, -4000, -20000, 24000],
  )
})
test('E20 只补核准差额，依据原负向流水冲正且幂等', () => {
  const { a, w } = fixture()
  recoverIncome(a, 'A', 20000, '核准')
  recoverIncome(a, 'A', 18000, '补核准')
  recoverIncome(a, 'A', 18000, '重放')
  assert.equal(w.free, 18000)
  const id = w.log[0].id
  assert.ok(correct(a, id, 'Q', 2100, '超额'))
  correct(a, id, 'fix', 1000, '更正')
  correct(a, id, 'fix', 1000, '重放')
  assert.equal(w.free, 19000)
  assert.equal(totals(a).owed, 0)
  assert.equal(w.commission[0].target, 5000)
})
test('E21 禁止越权、限额限次、手续费、收款方式和重试，人员停用保留资金', () => {
  const { a, w, cash } = fixture()
  a.application.disabled = true
  assert.ok(cash(999).error)
  assert.ok(cash(25000).error)
  assert.ok(withdrawFunds(a, profile(), {}, 'K').error)
  a.market.withdrawal = { fee: 2000, methods: ['银行卡'] }
  assert.ok(cash().error)
  w.dest = { method: '银行卡', tail: '1234' }
  assert.ok(cash(2000).error)
  const req = cash().row
  assert.equal(req.net, 18000)
  assert.equal(cash().row, req)
  assert.equal(w.frozen, 20000)
  w.dest.tail = '5678'
  assert.match(req.to.mask, /1234/)
  assert.match(cash(1000 + 1500, 'N').error, /上限/)
  a.accountDisabled = true
  assert.ok(cash(1000, 'X').error)
})
test('E22 审核通过仍冻结，未知不放款，原经办人核对净额、收款人、凭据后扣一次', () => {
  const { w, cash, event } = fixture()
  cash()
  event('通过')
  assert.ok(event('撤回'))
  assert.equal(w.frozen, 20000)
  event('开始打款')
  event('未知')
  assert.ok(event('开始打款'))
  assert.ok(event('核实成功', { amount: 1 }))
  assert.ok(event('核实成功', { operator: '另一人' }))
  assert.equal(w.frozen, 20000)
  event('核实成功')
  event('核实成功')
  assert.deepEqual([w.free, w.frozen, w.log.length], [4000, 0, 3])
})
test('E22 驳回、撤回及确认失败全额解冻，终态不可再付', () => {
  for (const e of ['驳回', '撤回', '核实失败']) {
    const { w, cash, event } = fixture()
    cash()
    if (e === '核实失败') {
      event('通过')
      event('开始打款')
      event('未知')
    }
    event(e, { reason: '已核实' })
    assert.equal(w.free, 24000)
    assert.equal(w.frozen, 0)
    assert.ok(event('通过'))
  }
})
test('E23 小额和冻结、待处理服务、负积分、付费会员、退款均不能清零', () => {
  const { a, o, cash } = fixture()
  cash(23900)
  o.status = '待服务'
  a.debt = 1
  a.market.sales.push({
    kind: 'fee',
    no: 'M',
    owner: a.id,
    status: '已完成',
    refunds: [{ status: '结果未知' }],
  })
  const list = clearance(a, [{ order: o }]).locks.map((x) => x.title)
  for (const t of ['付费会员', '退款尚未办清', '积分待处理', '待办服务单', '可用余额', '冻结款', '提现在途'])
    assert.ok(list.includes(t), t)
  assert.ok(closeAccount(a, a, [{ order: o }], { verified: true, id: a.id, confirm: true }))
  assert.equal(wallet(a).free, 100)
})
test('E23 身份、明确放弃、复核竞态和重注册隔离，同活动新人礼不重复', () => {
  const a = profile(),
    proof = { id: a.id, verified: true, confirm: true }
  a.family = [{ id: 'p' }]
  claim(a, 'service', '新人')
  addPoints(a, 5, 'gift')
  assert.ok(closeAccount(a, a, [], proof))
  proof.waiver = clearance(a, []).waiver
  assert.ok(closeAccount(a, a, [], { ...proof, verified: false }))
  assert.ok(closeAccount(a, profile(), [], proof))
  a.identityRisk = true
  assert.ok(closeAccount(a, a, [], proof))
  a.identityRisk = false
  addPoints(a, 1, 'new')
  assert.ok(closeAccount(a, a, [], proof))
  proof.waiver = clearance(a, []).waiver
  assert.ok(!closeAccount(a, a, [], proof))
  assert.ok(a.closed)
  assert.equal(a.family.length, 0)
  assert.ok(closeAccount(a, a, [], proof))
  const fresh = profile('fresh', a.market)
  fresh.identity = a.id
  assert.match(claim(fresh, 'service', '新人'), /已领取/)
  assert.equal(fresh.coupons.length + fresh.points, 0)
})
