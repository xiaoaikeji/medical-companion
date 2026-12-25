import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount, switchable } from '../utils/family.js'
import { initBenefits } from '../utils/benefits.js'
import { createMarket } from '../mock/benefits.js'
import { day, localTime } from '../utils/format.js'
import { relation } from '../utils/staff.js'
import { staffMoney, fundChange } from '../utils/staff-display.js'
import { cents } from '../utils/refunds.js'
import * as income from '../utils/income.js'

const script = readFileSync(new URL('../pages/staff/income.vue', import.meta.url), 'utf8')
  .split('</script>')[0].replace('<script setup>', '').replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
const ref = value => ({ value })
const computed = read => ({ get value() { return read() } })
const at = Date.UTC(2026, 11, 25, 2)
const facts = bill => Object.fromEntries(bill.details)

// 运行页面脚本和原结算、权限函数。时钟、页面生命周期与导航使用本地替身。
function mount({ role = '服务人员', disabled = false, second = true, tab = 'ledger', index = 0 } = {}) {
  const account = initBenefits(localAccount('worker'), createMarket())
  const p = { id: 'chen', user: account.id, bound: true, status: '已通过', disabled, rest: true }
  account.team = [p]
  account.application = p
  account.time = () => at
  const w = income.wallet(account)
  const customer = { id: 'buyer', team: account.team }
  const active = ref(account.id), user = ref(account), lab = { epoch: 1, role }
  const base = { no: 'S1', version: 2, owner: customer.id, assigned: p.id, finishedBy: p.id,
    name: '半天陪诊', price: 30000, amount: 0, payment: '权益结清', status: '已完成',
    start: at - 6 * day, started: at - 6 * day, ended: at - 5 * day, completedAt: at - 4 * day,
    phone: '不传电话', patient: '不传客户', location: '不传门牌', segments: [] }
  const order = { ...base, segments: [{ no: 'EX1', started: base.started, ended: base.ended,
    status: '已履行', staff: p.id, amount: 5012 }] }
  const rows = [order, { ...base, no: 'S2', risk: true }, { ...base, no: 'S3', completedAt: at },
    { ...base, no: 'S4', status: '待服务', started: 0, ended: 0, completedAt: 0 },
  ].map(order => ({ account: customer, order }))
  const routes = []
  let load, show, flush
  const bindings = {
    ...income, staffMoney, fundChange, relation, cents, localTime, day, active, user, lab, ref, computed,
    secondAppearance: ref(second), demoMode: false, records: () => rows,
    allowed: computed(() => switchable(user.value?.application, user.value)),
    watch(source, action) { flush = () => action(source.value) },
    onShow(fn) { show = fn }, onLoad(fn) { load = fn },
    synchronizeOrders: () => income.reconcile(rows, account.team, id => id === account.id && account, at),
    go: (path, args) => routes.push([path, args.tab, args.index]),
    openOrder: row => routes.push([row.no, row.version]), toast() {}, consume: () => false,
  }
  const page = runInNewContext(script + `
    ;({ a, balance, estimates, secondIncome, bills, expanded, panel, tx, agreed, amount, query, ask, confirm,
      open, viewOrder, toggleEntry, filterBy, simulate, entries })`, bindings)
  load({ tab, index })
  show()
  return { ...page, account, p, order, rows, active, user, lab, flush, show, w, routes }
}

test('E19 · 本人两种身份共用钱包，休息可查，停用人员仍能从用户端查账和进入提现', () => {
  for (const role of ['服务人员', '用户']) {
    const v = mount({ role, tab: 'summary' })
    assert.deepEqual(v.balance.value, { free: 29012, waiting: 24000, paused: 24000, frozen: 0, owed: 0 })
    assert.equal(v.estimates.value.length, 1)
    assert.equal(v.estimates.value[0].amount, 24000)
    assert.equal(!!v.estimates.value[0].link, role === '服务人员')
    v.show()
    assert.equal(v.w.log.length, 2)
  }
  const u = mount({ role: '用户', disabled: true })
  assert.equal(u.balance.value.free, 29012)
  assert.equal(u.estimates.value.length, 0)
  assert.ok(u.bills.value.every(item => !item.link))
  u.viewOrder({ no: 'S1', version: 2 })
  u.open('ledger', 1)
  u.open('cash')
  u.open('records')
  assert.deepEqual(u.routes, [['staff/income', 'ledger', 1], ['staff/income', 'cash', 0], ['staff/income', 'records', 0]])
  assert.ok(!mount({ disabled: true }).a.value)
})

test('E20 · 应得分段，到账时间取流水，单段关联原服务单。跳转前重核版本及本人当前安排', () => {
  const v = mount()
  const bill = id => v.bills.value.find(x => x.id === id)
  assert.equal(v.bills.value.length, 4)
  assert.equal(bill('S2').state, '暂停结算')
  assert.equal(bill('S2').due, '')
  assert.equal(bill('S3').due, localTime(at + 3 * day))
  assert.equal(bill('EX1').amount, '¥50.12')
  assert.equal(bill('S1').amount, '¥240.00')
  v.toggleEntry('EX1')
  const detail = facts(bill('EX1'))
  assert.equal(detail.到账时间, localTime(at))
  assert.equal(detail.到账流水, v.w.log.find(row => row.no === 'EX1').id)
  assert.equal(detail.加时补款单, 'EX1')
  assert.equal(detail.原服务单, 'S1')
  assert.doesNotMatch(JSON.stringify([v.bills.value, v.estimates.value]), /不传|buyer|worker/)
  const old = bill('EX1').link
  v.viewOrder(old)
  v.order.version++
  v.viewOrder(old)
  const fresh = bill('EX1').link
  v.order.assigned = 'other'
  v.viewOrder(fresh)
  assert.ok(!bill('EX1').link)
  assert.deepEqual(v.routes, [['S1', 2]])
  v.filterBy(1)
  assert.equal(v.expanded.value, '')
  assert.equal(v.bills.value.length, 2)
  assert.ok(!v.bills.value.some(x => x.link))
})

test('E20 · 提现冻结、解冻、打款按可用和冻结分别展示，重复查看不重复扣款', () => {
  for (const paid of [true, false]) {
    const v = mount({ index: 1 })
    const a = v.account
    v.w.dest = { method: '微信' }
    const { row } = income.withdrawFunds(a, a, income.cashQuote(a, 10000, '微信'), 'demo')
    const first = () => v.bills.value[0]
    v.toggleEntry(first().id)
    assert.equal(first().amount, '−¥100.00')
    assert.equal(first().bucket, '可用')
    assert.match(first().state, /尚未打款/)
    assert.equal(facts(first()).冻结变动, '+¥100.00')
    assert.equal(facts(first()).提现申请, row.no)
    assert.ok(!first().link)
    const event = e => income.withdrawEvent(a, row.no, e, {
      actor: a, operator: 'op', amount: row.net, mask: row.to.mask, receipt: '模拟凭据',
    })
    if (paid) {
      for (const e of ['通过', '开始打款', '未知']) assert.equal(event(e), undefined)
      assert.equal(first().kind, '提现冻结')
      assert.match(first().state, /待核实/)
      event('核实成功')
    } else event('撤回')
    v.toggleEntry(first().id)
    assert.equal(first().kind, paid ? '提现打款' : '提现解冻')
    assert.equal(first().bucket, paid ? '冻结' : '可用')
    assert.doesNotMatch(v.bills.value[1].state, /尚未打款|待核实/)
    assert.equal(first().amount, paid ? '−¥100.00' : '+¥100.00')
    assert.equal(facts(first()).变动后可用, paid ? '¥190.12' : '¥290.12')
    assert.equal(facts(first()).变动后冻结, '¥0.00')
    assert.match(first().state, paid ? /可用余额不变/ : /解冻退回/)
    v.show()
    assert.equal(v.w.log.length, 4)
  }
})

test('E20 · 追回和冲正回查原笔；补偿只在资金中，不混入客户退款或佣金', () => {
  const v = mount({ index: 1 })
  const a = v.account
  income.recoverIncome(a, 'EX1', 12, '核准')
  const debit = v.bills.value[0]
  assert.equal(debit.amount, '−¥50.00')
  assert.equal(debit.link.no, 'S1')
  income.correct(a, debit.id, 'K', 3000, '部分误扣')
  const credit = v.bills.value[0]
  assert.equal(credit.amount, '+¥30.00')
  v.toggleEntry(credit.id)
  assert.equal(facts(v.bills.value[0]).原扣款流水, debit.id)
  const o = { ...v.order, no: 'C', status: '已取消', started: 0, cancelReason: '取消', cancelledAt: at,
    compensation: { status: '待审核', staff: v.p.id, user: a.id, departure: at - 1, journey: '在途', photo: '照片' } }
  v.rows.push({ order: o, account: v.rows[0].account })
  assert.equal(income.compensationResult(a, o, 1234, '出发补偿'), undefined)
  assert.equal(v.bills.value[0].amount, '+¥12.34')
  assert.equal(v.bills.value[0].link.no, 'C')
  v.filterBy(0)
  assert.equal(v.bills.value.length, 4)
  v.toggleEntry('EX1')
  assert.equal(facts(v.bills.value.find(b => b.id === 'EX1')).核准追回, '¥20.00')
})

test('E19/E20 · 旧账号、撤权、身份切换及过期弹层不能显示原账、进入原单或动用余额', () => {
  for (const invalidate of [
    v => v.lab.epoch++, v => { v.lab.role = '用户' }, v => { v.p.disabled = true },
    v => { v.account.accountDisabled = true }, v => { v.account.closed = true },
    v => { v.active.value = 'other' }, v => { v.user.value = localAccount('other') },
  ]) {
    const v = mount()
    v.toggleEntry('EX1')
    const link = v.bills.value.find(b => b.id === 'EX1').link
    v.amount.value = '100'
    v.agreed.value = true
    v.query()
    assert.equal(v.panel.value, '核对提现')
    invalidate(v)
    v.flush()
    v.active.value = v.account.id
    v.user.value = v.account
    v.show()
    v.viewOrder(link)
    v.confirm()
    v.open('cash')
    assert.ok(!v.a.value)
    assert.equal(v.bills.value.length, 0)
    assert.equal(v.estimates.value.length, 0)
    assert.equal(v.tx.value, null)
    assert.equal(v.panel.value + v.expanded.value + v.amount.value, '')
    assert.equal(v.routes.length + v.w.requests.length, 0)
  }
})

test('E19/E20 · 提现和记录旧弹层在换号后清空，迟到的确认不能冻结或撤回原申请', () => {
  for (const tab of ['cash', 'records']) {
    const v = mount({ tab, role: '用户', disabled: true })
    v.amount.value = '100'
    v.agreed.value = true
    v.query()
    assert.equal(v.tx.value.amount, 10000)
    if (tab === 'records') {
      v.confirm()
      v.ask(v.w.requests[0])
      assert.equal(v.panel.value, '撤回提现')
    }
    const before = JSON.stringify(v.w)
    v.active.value = 'new-account'
    v.flush()
    assert.equal(v.panel.value, '')
    assert.equal(v.tx.value, null)
    v.confirm()
    assert.equal(JSON.stringify(v.w), before)
  }
})

test('E19/E20 · 仅 B 的 summary/ledger 切换布局，提现两页、原版和开发工具边界保留', () => {
  for (const tab of ['summary', 'ledger', 'cash', 'records']) {
    const v = mount({ tab })
    assert.equal(v.secondIncome.value, ['summary', 'ledger'].includes(tab))
    const old = mount({ tab, second: false })
    assert.ok(!old.secondIncome.value)
    assert.deepEqual(old.balance.value, v.balance.value)
    assert.equal(old.entries.value.length, 4)
    v.simulate(2)
    assert.equal(v.w.log.length, 2)
  }
})
