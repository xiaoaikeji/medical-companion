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
import * as income from '../utils/income.js'

const script = readFileSync(new URL('../pages/staff/income.vue', import.meta.url), 'utf8')
  .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
  .split('</script>')[0].replace('<script setup>', '').replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
const ref = value => ({ value })
const computed = read => ({ get value() { return read() } })
const at = Date.UTC(2026, 11, 25, 2)
const facts = bill => Object.fromEntries(bill.details)

// 运行页面脚本和原结算、权限函数。时钟、页面生命周期与导航使用本地替身。
function mount({ role = '服务人员', disabled = false, second = true, demoMode = false, extraAmount = 5012, tab = 'ledger', index = 0 } = {}) {
  const account = initBenefits(localAccount('worker'), createMarket())
  const p = { id: 'chen', user: account.id, bound: true, status: '已通过', disabled, rest: true }
  account.team = [p]
  account.application = p
  account.time = () => at
  income.wallet(account)
  const w = account.wallet
  const customer = { id: 'buyer', team: account.team }
  const active = ref(account.id), user = ref(account), lab = { epoch: 1, role }
  const base = { no: 'S1', version: 2, owner: customer.id, assigned: p.id, finishedBy: p.id,
    name: '半天陪诊', price: 30000, amount: 0, payment: '权益结清', status: '已完成',
    start: at - 6 * day, started: at - 6 * day, ended: at - 5 * day, completedAt: at - 4 * day,
    phone: '不传电话', patient: '不传客户', location: '不传门牌', segments: [] }
  const order = { ...base, segments: [{ no: 'EX1', started: base.started, ended: base.ended,
    status: '已履行', staff: p.id, amount: extraAmount }] }
  const rows = [order, { ...base, no: 'S2', risk: true }, { ...base, no: 'S3', completedAt: at },
    { ...base, no: 'S4', status: '待服务', started: 0, ended: 0, completedAt: 0 },
  ].map(order => ({ account: customer, order }))
  account.agenda = () => rows.map(r => r.order)
  const routes = []
  let load, show, hide
  const watchers = [], notices = []
  const flush = () => watchers.forEach(fn => fn())
  const bindings = {
    ...income, staffMoney, fundChange, relation, localTime, day, active, user, lab, ref, computed,
    secondAppearance: ref(second), demoMode, records: () => rows,
    allowed: computed(() => switchable(user.value?.application, user.value)),
    watch(source, action) {
      const get = typeof source === 'function' ? source : () => source.value
      let old = get()
      watchers.push(() => {
        const next = get()
        if (old !== next) { old = next; action(next) }
      })
    },
    onHide(fn) { hide = fn }, onShow(fn) { show = fn }, onLoad(fn) { load = fn },
    synchronizeOrders: () => income.reconcile(rows, account.team, id => id === account.id && account, at),
    go: (path, args) => routes.push([path, args.tab, args.index]),
    openOrder: row => routes.push([row.no, row.version]), toast: message => notices.push(message),
    consume(name) { if (lab.fault !== name) return false; lab.fault = ''; return true },
  }
  const page = runInNewContext(script + `
    ;({ a, balance, estimates, secondIncome, bills, expanded, panel, tx, agreed, amount, query, ask, confirm,
      use, secondWithdrawal, tab, form, history, editAmount, editTail, acknowledge, dismiss, demoResult, all, error,
      open, viewOrder, toggleEntry, filterBy, simulate, dev, entries })`, bindings)
  load({ tab, index })
  show()
  return { ...page, account, p, order, rows, active, user, lab, flush, show, hide, w, routes, notices }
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
    v.tab.value = 'cash'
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
    const v = mount({ tab: 'cash', role: '用户', disabled: true })
    v.amount.value = '100'
    v.agreed.value = true
    v.query()
    assert.equal(v.tx.value.amount, 10000)
    if (tab === 'records') {
      v.confirm()
      v.tab.value = 'records'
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

test('E19/E20 · B 的两组展示分支互斥，原版和开发工具边界保留', () => {
  for (const tab of ['summary', 'ledger', 'cash', 'records']) {
    const v = mount({ tab })
    assert.equal(v.secondIncome.value, ['summary', 'ledger'].includes(tab))
    assert.equal(v.secondWithdrawal.value, ['cash', 'records'].includes(tab))
    const old = mount({ tab, second: false })
    assert.ok(!old.secondWithdrawal.value)
    assert.ok(!old.secondIncome.value)
    assert.deepEqual(old.balance.value, v.balance.value)
    assert.equal(old.entries.value.length, 4)
    v.simulate(2)
    assert.equal(v.w.log.length, 2)
  }
})

function cashPage(options = {}) {
  const v = mount({ tab: 'cash', ...options })
  v.account.market.withdrawal = { fee: 200 }
  v.editAmount('200')
  return v
}
function apply(v) {
  v.acknowledge()
  v.query()
  assert.equal(v.panel.value, '核对提现')
  v.confirm()
  assert.equal(v.w.requests.length, 1)
  v.tab.value = 'records'
  const row = v.w.requests[0]
  v.toggleEntry(row.no)
  return row
}

test('E21 · 两种身份核对本人收款，改方式和关弹层不写回。全额冻结，重复提交仅一笔', () => {
  for (const role of ['用户', '服务人员']) {
    const v = cashPage({ role, disabled: role === '用户' })
    v.query()
    assert.match(v.error.value, /本人/)
    v.acknowledge()
    v.query()
    assert.equal(v.tx.value.net, 19800)
    v.dismiss()
    v.confirm()
    assert.equal(v.w.dest, undefined)
    v.use('银行卡')
    v.editTail('123')
    v.acknowledge()
    assert.equal(v.agreed.value, false)
    v.editTail('0007')
    v.acknowledge()
    v.query()
    v.hide()
    v.confirm()
    assert.equal(v.w.requests.length, 0)
    assert.equal(v.form.value.amount, '200')
    assert.equal(v.form.value.tail, '0007')
    v.query()
    v.confirm()
    v.confirm()
    v.query()
    v.confirm()
    assert.equal(v.w.requests.length, 1)
    assert.deepEqual(v.routes, [['staff/income', 'records', undefined]])
    assert.deepEqual([v.w.free, v.w.frozen, v.w.requests[0].net], [9012, 20000, 19800])
    v.w.dest = { method: '微信', tail: '' }
    assert.equal(v.w.requests[0].to.mask, '本人银行卡 · 尾号 0007')
  }
})

test('E21 · 旧确认重新核对输入、本人、可用余额、方式开关、费用、次数和收款设置', () => {
  for (const change of [
    v => v.editAmount('150'), v => v.use('银行卡'), v => v.acknowledge(),
    v => v.w.free--, v => v.account.market.withdrawal.fee++,
    v => { v.account.market.withdrawal.methods = ['银行卡'] },
    v => { v.account.market.withdrawal.min = 2000 },
    v => { v.account.market.withdrawal.limit = 0 },
    v => { v.w.dest = { method: '银行卡', tail: '0020' } },
    v => { v.w.commission.find(c => c.status === '已到账').target = 100 },
    v => { v.p.disabled = true }, v => { v.account.closed = true },
  ]) {
    const v = cashPage()
    v.acknowledge()
    v.query()
    assert.ok(v.tx.value)
    change(v)
    v.confirm()
    assert.equal(v.w.requests.length, 0)
    assert.equal(v.w.frozen, 0)
  }
  const v = cashPage()
  v.use('银行卡')
  v.editTail('1234')
  v.acknowledge()
  v.query()
  v.editTail('5678')
  v.confirm()
  assert.ok(!v.w.dest)
})

test('E21 · 金额以分核算，禁用方式、无效金额和模拟失败不冻结，保留输入重试', () => {
  const v = cashPage()
  v.account.market.withdrawal.methods = []
  v.query()
  assert.match(v.error.value, /暂无开放/)
  v.account.market.withdrawal.methods = ['微信']
  v.use('银行卡')
  assert.equal(v.form.value.method, '微信')
  v.acknowledge()
  for (const input of ['0', '9.99', '-2', '1.123', '1e3', '290.13']) {
    v.editAmount(input)
    v.query()
    assert.ok(v.error.value)
    assert.ok(!v.tx.value)
  }
  v.all()
  assert.equal(v.amount.value, '290.12')
  v.query()
  v.lab.fault = '提交失败'
  v.confirm()
  assert.equal(v.w.frozen, 0)
  assert.equal(v.form.value.amount, '290.12')
  assert.ok(!v.w.dest)
  v.query()
  v.confirm()
  assert.deepEqual([v.w.free, v.w.frozen], [0, 29012])

  const long = cashPage()
  long.w.free = 9007199254740990
  long.all()
  assert.equal(long.amount.value, '90071992547409.90')
  long.acknowledge()
  long.query()
  assert.equal(long.tx.value.amount, long.w.free)
})

test('E22 · 只查本人申请。审核与撤回互斥，未知时不能重付，按原凭据结清', () => {
  const v = cashPage({ demoMode: true })
  const row = apply(v)
  const send = event => v.demoResult({ no: row.no, event })
  const first = () => v.history.value[0]
  const foreign = { ...row, owner: 'someone', no: 'not-mine' }
  v.w.requests.push(foreign)
  assert.equal(v.history.value.length, 1)
  v.ask(foreign.no)
  v.demoResult({ no: foreign.no, event: '通过' })
  assert.ok(!v.panel.value)
  assert.equal(foreign.status, '待审核')
  v.ask(row.no)
  send('通过')
  v.confirm()
  assert.equal(row.status, '待打款')
  assert.ok(!first().canCancel)
  assert.equal(v.w.frozen, 20000)
  send('驳回')
  send('开始打款')
  send('未知')
  send('开始打款')
  send('通过')
  assert.equal(row.status, '打款中')
  assert.equal(first().unknown, true)
  assert.match(first().note, /仍冻结/)
  assert.ok(!first().events.includes('开始打款'))
  assert.equal(v.w.frozen, 20000)
  v.w.dest = { method: '银行卡', tail: '5544' }
  send('核实成功')
  send('核实失败')
  send('核实成功')
  assert.equal(first().status, '已打款')
  assert.equal(facts(first()).实际打款, '¥198.00')
  assert.ok(facts(first()).模拟凭据)
  assert.doesNotMatch(JSON.stringify(v.history.value), /5544|not-mine|本地运营|worker/)
  assert.deepEqual([v.w.free, v.w.frozen, v.w.log.filter(x => x.kind === '提现打款').length], [9012, 0, 1])
})

test('E22 · 撤回、驳回与核实失败先全额解冻，再按核准追回另列实际扣款', () => {
  for (const end of ['已撤回', '已驳回', '打款失败']) {
    const v = cashPage({ demoMode: true })
    const row = apply(v)
    income.recoverIncome(v.account, 'S1', 14000, '原单核准')
    assert.equal(v.balance.value.owed, 988)
    const send = event => v.demoResult({ no: row.no, event })
    if (end === '已撤回') {
      v.ask(row.no)
      v.confirm()
      v.confirm()
      send('通过')
    } else if (end === '已驳回') send('驳回')
    else ['通过', '开始打款', '未知', '核实失败'].forEach(send)
    assert.equal(row.status, end)
    assert.deepEqual(v.w.log.slice(0, 2).map(x => x.free), [-988, 20000])
    assert.equal(v.w.frozen, 0)
    assert.equal(v.w.free, 19012)
    assert.equal(v.history.value[0].events.length, 0)
    assert.doesNotMatch(JSON.stringify(v.history.value), /预计到账|实际打款/)
  }
})

test('E22 · 非演示模式不可通过旧操作模拟运营审批', () => {
  const v = cashPage()
  const row = apply(v)
  v.demoResult({ no: row.no, event: '通过' })
  assert.equal(row.status, '待审核')
  assert.equal(v.history.value[0].events.length, 0)
})

test('E20 · 开发预览选择原单和加时各自的争议，按原时间扣回，迟到操作不串单', () => {
  const v = mount({ demoMode: true, extraAmount: 12000 })
  const { order, account, w } = v
  const extra = order.segments[0]
  w.dest = { method: '微信' }
  const quote = income.cashQuote(account, w.free, '微信')
  assert.ok(income.withdrawFunds(account, account, quote, 'freeze').row)
  order.complaints = [{ no: 'C9', at: at - 100, text: '不传投诉内容' }, { no: 'C1', at: at - day }]
  extra.refunds = [{ payment: extra.no, no: 'R5', at: at - 200 }]
  v.show()
  const index = ref => v.dev.value.findIndex(label => label.includes(ref))
  assert.ok(index('C9') >= 0 && index('R5') >= 0)
  order.complaints.reverse()
  v.simulate(index('C9'))
  const line = w.commission.find(x => x.no === 'S1')
  assert.equal(line.approvals[0].dispute.at, at - 100)
  assert.doesNotMatch(JSON.stringify([v.bills.value, line.approvals]), /不传投诉内容/)
  extra.refunds[0].at++
  v.simulate(index('R5'))
  assert.match(v.notices.at(-1), /争议依据/)
  assert.equal(v.balance.value.owed, 10000)
  v.simulate(index('R5'))
  v.simulate(index('R5'))
  assert.equal(v.balance.value.owed, 20000)
  v.rows[1].order.risk = false
  v.show()
  assert.deepEqual(w.log.slice(0, 3).reverse().map(f => [f.no, f.free]), [['S2', 24000], ['EX1', -10000], ['S1', -10000]])
  assert.deepEqual([w.free, w.frozen, v.balance.value.owed], [4000, 36000, 0])
  v.lab.epoch++
  v.simulate(3)
  assert.equal(w.free, 4000)
})
