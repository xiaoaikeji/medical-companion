import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { checkSlot } from '../utils/booking.js'
import { dispatch, withdraw } from '../utils/settlement.js'
import { staffView, staffAction } from '../utils/staff.js'
import { switchable } from '../utils/family.js'
import { createTeam, qualified, dateKey, ranges, hm } from '../utils/schedule.js'
import { localTime, minute } from '../utils/format.js'
import { staffMoney, fundChange, invitationTime, taskLabel, workOverview } from '../utils/staff-display.js'

test('D01 / D02 / D09 · 邀请剩余时间向上取秒，5 分钟内强调，不在整小时归零', () => {
  const now = 1000
  assert.deepEqual(invitationTime(now + 300001, now), { label: '剩余 05:01', urgent: false })
  assert.deepEqual(invitationTime(now + 300000, now), { label: '剩余 05:00', urgent: true })
  assert.equal(invitationTime(now + 3600000, now).label, '剩余 60:00')
  assert.equal(invitationTime(now + 1, now).label, '剩余 00:01')
  assert.equal(taskLabel({ restricted: true, extra: {} }), '资格复核')
  assert.equal(taskLabel({ warning: '取消待核实，暂不能开始' }), '取消待核实')
})

test('E19–E22 · 分只转换一次，零、未知与带符号金额分开', () => {
  assert.equal(staffMoney(0), '¥0.00')
  assert.equal(staffMoney(-1), '−¥0.01')
  assert.equal(staffMoney(-10000), '−¥100.00')
  assert.equal(staffMoney(1027240), '¥10,272.40')
  assert.equal(staffMoney(123456789, ''), '1,234,567.89')
  for (const value of [undefined, null, NaN, '0', 0.1]) assert.equal(staffMoney(value), '—')
})

test('E20 · 冻结、打款、解冻分清可用和冻结，不改变原账', () => {
  const frozen = Object.freeze({ free: -10000, frozen: 10000 })
  const paid = Object.freeze({ free: 0, frozen: -10000 })
  assert.deepEqual(fundChange(frozen), { amount: '−¥100.00', note: '可用转冻结，尚未打款' })
  assert.deepEqual(fundChange(paid), { amount: '−¥100.00', note: '从冻结款打款，可用余额不变' })
  assert.equal(frozen.free + paid.free, -10000)
  assert.equal(frozen.frozen + paid.frozen, 0)
  assert.equal(fundChange({ free: 10000, frozen: -10000 }).amount, '+¥100.00')
  assert.equal(fundChange({ free: -10000, frozen: 0 }).amount, '−¥100.00')
})

test('D01 · 进行中、下一单、已过服务时段依次显示，待办和行程不再重复列入最近服务', () => {
  const rows = [
    { no: 'past', start: 1, end: 20 }, { no: 'next', start: 60, end: 80 },
    { no: 'now', start: 10, end: 75, status: '服务中', person: '不外传', contacts: ['不外传'] },
  ]
  const review = { no: 'review', warning: '排班不符' }
  const result = workOverview(rows, [review], [...rows, review, { no: 'history' }], 50)
  assert.deepEqual(result.today.map(x => x.no), ['now', 'next', 'past'])
  assert.equal(rows[0].no, 'past')
  assert.deepEqual(result.recent.map(x => x.no), ['history'])
  assert.equal(result.tasks[0].action, '排班复核')
  assert.doesNotMatch(JSON.stringify(result), /不外传/)
  assert.deepEqual(workOverview([], [], [], 0), { today: [], tasks: [], recent: [] })
})

// 运行实际入口和 useStaff。只替换 uni 生命周期、时钟、导航及本机账号。
function desk() {
  const read = file => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '').replace(/^export /gm, '')
  const store = read('store/staff.js')
  const page = read('pages/join/staff.vue').split('</script>')[0].replace('<script setup>', '')
  const ref = value => ({ value })
  const computed = fn => ({ get value() { return fn() } })
  const team = createTeam()
  const p = team[0], account = { id: 'payer', team, family: [] }
  const active = ref(p.user), user = ref({ id: p.user, application: p })
  const lab = { epoch: 3, role: '服务人员' }
  const start = Date.parse('2026-12-25T13:30:00+08:00')
  const job = {
    no: 'first', name: '半天陪诊', status: '待服务', owner: account.id, version: 1,
    payment: '已付款', start, item: { id: 'halfday', minutes: 240 }, region: '上海', days: 7, clockAt: start - 1440 * minute, campus: '1', location: '南院',
    assigned: p.id, requirements: [], grants: {}, segments: [], patient: '不外传', task: '不外传',
  }
  const invite = { ...job, no: 'second', start: start + 1440 * minute, price: 29800, status: '待确认', assigned: '', hold: p.id,
    invitation: { staff: p.id, id: 42, until: Date.now() + 10 * minute } }
  const orders = [job, invite, { ...job, no: 'unpaid', payment: '未付' }, { ...job, no: 'other', assigned: team[1].id }]
  account.orders = orders
  const clock = ref(start - minute)
  const noop = () => {}, calls = [], notices = [], show = [], hide = [], load = []
  const vm = runInNewContext(store + page +
    '\n;({ useStaffOrder, overview, identity, openSummary, secondPanel, select, toggleRest, secondAppearance, rows, summaries, results, notice, filter, failed, openItem, listTabs, emptyText })', {
    ref, computed, watch: noop, onShow: fn => show.push(fn), onHide: fn => hide.push(fn), onLoad: fn => load.push(fn), onUnload: noop,
    lab, active, user, allowed: computed(() => switchable(p, user.value)), team, staffView, staffAction, qualified, checkSlot, staffMoney,
    workOverview, localTime, dateKey, hm, ranges, invitationTime, taskLabel,
    records: () => [...orders.map(order => ({ account, order })), { account: { id: p.user, team },
      order: { ...job, owner: p.user, no: 'self' } }],
    businessTime: () => clock.value, secondAppearance: ref(true), synchronizeOrders: noop,
    consume: noop, go: (...args) => calls.push(args), toast: text => notices.push(text), changeRole: noop,
    uni: { pageScrollTo: noop }, setInterval: noop, clearInterval: noop,
  })
  show.forEach(fn => fn())
  function detail(query) {
    const screen = vm.useStaffOrder()
    load.at(-1)(query)
    show.at(-1)()
    return screen
  }
  return { ...vm, detail, account, orders, job, invite, p, calls, notices, clock, lab, active, hide: () => hide.forEach(fn => fn()) }
}

test('D01 / D04 · 仅本人有效邀请和安排，休息、身份、账号与授权相互独立', () => {
  const vm = desk()
  const board = vm.overview.value
  assert.equal(board.today.length, 1)
  assert.equal(board.today[0].clock, '13:30')
  assert.equal(board.invites, 1)
  assert.equal(board.tasks[0].round, 42)
  assert.doesNotMatch(JSON.stringify(board), /不外传|unpaid|other|self/)
  vm.select(3)
  assert.equal(vm.secondPanel.value, true)
  assert.equal(vm.overview.value, null)
  vm.toggleRest()
  vm.select(1)
  assert.equal(vm.secondPanel.value, false)
  vm.select(2)
  assert.equal(vm.secondPanel.value, false)
  vm.select(0)
  assert.equal(vm.identity.value.state, '休息中')
  vm.openSummary(board.today[0])
  assert.equal(vm.calls[0][0], 'staff/detail')
  assert.equal(vm.calls[0][1].no, 'first')
  vm.secondAppearance.value = false
  assert.equal(vm.secondPanel.value, false)
  assert.ok(vm.p.rest)
  vm.p.bound = false
  assert.equal(vm.identity.value, null)
  vm.openSummary(board.today[0])
  vm.p.bound = true
  vm.lab.epoch++
  vm.active.value = 'other'
  vm.toggleRest()
  assert.ok(vm.p.rest)
  assert.equal(vm.overview.value, null)
  assert.equal(vm.calls.length, 1)
})

test('D01 · 旧版本、换轮、撤回、到期和隐藏页面不再打开原摘要', () => {
  const vm = desk()
  const { today, tasks } = vm.overview.value
  vm.job.version++
  vm.openSummary(today[0])
  vm.invite.invitation.id++
  vm.openSummary(tasks[0])
  vm.invite.invitation.until = 0
  assert.equal(vm.overview.value.invites, 0)
  vm.invite.invitation = null
  vm.openSummary(tasks[0])
  vm.hide()
  vm.openSummary(vm.overview.value.today[0])
  assert.equal(vm.calls.length, 0)
})

for (const [tab, name] of [[0, 'D01'], [3, 'D04']]) {
  test(name + ' · 整体资格到期优先，不能把休息误切为接单或更改原偏好', () => {
    const vm = desk()
    vm.select(tab)
    vm.p.until = vm.job.start - minute - 1
    vm.p.rest = true
    vm.toggleRest()
    assert.equal(vm.p.rest, true)
    assert.equal(vm.identity.value.state, '资格到期')
    assert.equal(vm.identity.value.action, '查看资格')
    assert.doesNotMatch(vm.notices.join(''), /已恢复接单/)
    vm.p.rest = false
    vm.toggleRest()
    assert.equal(vm.p.rest, false)
    assert.equal(vm.identity.value.state, '资格到期')
    vm.select(0)
    assert.equal(vm.overview.value.invites, 1)
    assert.equal(vm.overview.value.today.length, 1)
    assert.equal(vm.job.status, '待服务')
    assert.equal(vm.invite.invitation.id, 42)
  })

  test(name + ' · 点击时刚到期也拦截，单项证书失效不等于整体到期', () => {
    const vm = desk()
    vm.select(tab)
    vm.p.certificates[0].expires = vm.clock.value - 1
    vm.p.until = vm.clock.value + 1
    vm.toggleRest()
    assert.equal(vm.identity.value.state, '休息中')
    vm.clock.value++
    vm.toggleRest()
    assert.equal(vm.p.rest, true)
    assert.equal(vm.identity.value.state, '资格到期')
    assert.match(vm.notices.at(-1), /资格.*到期/)
    vm.p.until = 0
    assert.equal(vm.identity.value.state, '休息中')
    assert.equal(vm.identity.value.action, '恢复接单')
    vm.toggleRest()
    assert.equal(vm.identity.value.state, '接单中')
    assert.equal(vm.notices.at(-1), '已恢复接单')
  })
}

test('D01 · 等用户确认完成的订单不计入服务人员的待处理，原筛选能找到同一单', () => {
  const vm = desk()
  vm.invite.invitation = null
  vm.job.status = '待用户确认完成'
  assert.equal(vm.overview.value.tasks.length, 0)
  assert.equal(vm.overview.value.pending, 1)
  vm.select(2, 2)
  assert.equal(vm.rows.value.length, 1)
  assert.equal(vm.rows.value[0].no, vm.job.no)
})

test('D02 · 有效邀请按到期排序，已结束只看本人结果和时间，失败、休息与资格限制互不混淆', () => {
  const vm = desk()
  vm.select(1)
  const { invite, p } = vm
  Object.assign(invite, { campus: '', district: '浦东新区', location: '不外传门牌', phone: '不外传电话' })
  const next = { ...invite, no: 'next', start: invite.start + 1440 * minute,
    invitation: { ...invite.invitation, until: Date.now() + minute },
    rounds: [{ staff: p.id, result: '已超时', at: invite.start, reason: '不外传' },
      { staff: 'other', result: '已拒接', at: invite.start }] }
  vm.orders.push(next)
  const [first, second] = vm.summaries.value
  assert.equal(first.no, 'next')
  assert.ok(first.deadline.urgent)
  assert.equal(second.commission, '¥238.40')
  assert.equal(second.area, '上海 · 浦东新区')
  assert.equal(second.action, '处理邀请')
  assert.doesNotMatch(JSON.stringify(vm.summaries.value), /不外传|payment|contacts|phone|task|amount/)
  vm.failed.value = true
  vm.openItem(second)
  assert.equal(vm.summaries.value.length, 0)
  assert.equal(vm.calls.length, 0)
  vm.select(1, 1)
  assert.equal(vm.summaries.value.length, 0)
  assert.equal(vm.results.value.length, 1)
  assert.equal(vm.results.value[0].result, '已超时')
  assert.deepEqual(Object.keys(vm.results.value[0]), ['result', 'time'])
  vm.select(1)
  p.rest = true
  assert.match(vm.notice.value, /休息/)
  p.until = vm.clock.value
  assert.match(vm.notice.value, /资格已到期/)
  assert.doesNotMatch(JSON.stringify(vm.summaries.value), /恢复接单/)
  p.until = 0
  p.rest = false
  p.certificates.find(c => c.id === 'surgery').expires = vm.clock.value
  assert.equal(vm.summaries.value[0].action, '处理邀请')
  p.certificates.find(c => c.id === 'halfday').expires = vm.clock.value
  assert.match(vm.summaries.value[0].warning, /该项目资格/)
  assert.equal(vm.notice.value, '')
})

test('D02 → D09 · 非本轮链接、撤回、同单重邀、接受后重开旧轮与失权均拦截', () => {
  const vm = desk()
  vm.select(1)
  const item = vm.summaries.value[0]
  vm.openItem(item)
  const [page, query] = vm.calls[0]
  assert.equal(page, 'staff/detail')
  assert.deepEqual({ ...query }, { no: 'second', version: 1, round: 42 })
  const screen = vm.detail(query)
  assert.equal(screen.row.value.stage, 'invite')
  for (const round of [undefined, 0, 41, '42x']) assert.equal(vm.detail({ ...query, round }).row.value, undefined)
  assert.equal(withdraw(vm.invite, 42), undefined)
  assert.equal(screen.row.value, undefined)
  assert.equal(dispatch(vm.account, vm.invite, vm.p.id), undefined)
  vm.openItem(item)
  assert.equal(vm.calls.length, 1)
  assert.equal(screen.act('拒接', { reason: '时间冲突' }), false)
  vm.openItem(vm.summaries.value[0])
  const current = vm.calls[1][1]
  assert.equal(current.version, 2)
  assert.equal(current.round, 2)
  assert.equal(vm.detail({ ...current, round: query.round }).row.value, undefined)
  const accepted = vm.detail(current)
  assert.equal(accepted.act('接受'), true)
  assert.equal(accepted.row.value.stage, 'active')
  assert.equal(vm.detail(current).row.value, undefined)
  assert.equal(vm.summaries.value.length, 0)
  vm.lab.epoch++
  assert.equal(accepted.row.value, undefined)
  assert.equal(accepted.act('查看资料'), false)
})

test('D02 · 到期、换号和 A/C 原入口', () => {
  const vm = desk()
  vm.select(1)
  const [item] = vm.summaries.value
  vm.invite.invitation.id = 0
  assert.equal(vm.summaries.value.length, 0)
  vm.invite.invitation.id = item.round
  vm.secondAppearance.value = false
  vm.select(0)
  vm.openSummary(item)
  assert.deepEqual({ ...vm.calls[0][1] }, { no: item.no, version: 1 })
  assert.equal(vm.detail(vm.calls[0][1]).row.value.stage, 'invite')
  vm.secondAppearance.value = true
  vm.select(1)
  vm.invite.invitation.until = Date.now() - 1
  vm.openItem(item)
  assert.equal(vm.summaries.value.length, 0)
  vm.active.value = 'another'
  vm.openItem(item)
  assert.equal(vm.calls.length, 1)
  assert.equal(vm.results.value.length, 0)
})

test('D03 · 四类筛选、补偿入口、休息保留已接安排，改派和撤权后失效', () => {
  const vm = desk()
  vm.p.rest = true
  vm.select(2)
  const [item] = vm.summaries.value
  assert.equal(item.no, 'first')
  assert.equal(item.commission, '')
  assert.doesNotMatch(JSON.stringify(item), /不外传|task|grants|phone|payment/)
  vm.openItem(item)
  const old = vm.detail(vm.calls[0][1])
  assert.equal(old.row.value.stage, 'active')
  for (const [filter, status] of [[1, '服务中'], [2, '待用户确认完成'], [3, '已完成']]) {
    vm.job.status = status
    vm.select(2, filter)
    assert.equal(vm.summaries.value[0].title, status)
  }
  vm.job.status = '已取消'
  assert.equal(vm.summaries.value.length, 0)
  vm.job.cancelReason = '用户取消'
  assert.equal(vm.summaries.value[0].action, '查看补偿')
  vm.job.assigned = 'other'
  assert.equal(old.row.value, undefined)
  vm.openItem(item)
  vm.p.bound = false
  assert.equal(vm.summaries.value.length, 0)
  assert.equal(vm.calls.length, 1)
})

test('D03 · 当前加时发起方决定等谁确认，异常优先，撤销后不留旧提示', () => {
  const vm = desk()
  vm.select(2, 1)
  vm.job.status = '服务中'
  vm.job.extra = { status: '待双方确认', by: '下单人', amount: 12888 }
  const summary = () => vm.summaries.value[0]
  assert.match(summary().warning, /待你确认/)
  assert.doesNotMatch(JSON.stringify(summary()), /12888/)
  vm.job.extra.by = '人员'
  assert.match(summary().warning, /待用户确认/)
  vm.job.scheduleReview = '排班待核实'
  assert.equal(summary().warning, '排班待核实')
  vm.job.scheduleReview = ''
  vm.job.extra = null
  assert.equal(summary().warning, '')
})
