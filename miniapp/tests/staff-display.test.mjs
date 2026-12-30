import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { checkSlot } from '../utils/booking.js'
import { dispatch, withdraw } from '../utils/settlement.js'
import { staffView, staffAction, fieldsFor } from '../utils/staff.js'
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
  const sync = new Set()
  const ref = value => ({
    get value() { return value },
    set value(next) {
      if (value === next) return
      value = next
      sync.forEach(update => update())
    },
  })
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
  const listeners = new Set()
  // 单测显式推进依赖变更，真实 Vue 生命周期另在微信工具验证。
  const watch = (source, callback, options) => {
    let prev = source.value
    const update = () => {
      const current = source.value
      if (prev !== current) callback(current, prev)
      prev = current
    }
    listeners.add(update)
    if (options?.flush === 'sync') sync.add(update)
    return () => {
      listeners.delete(update)
      sync.delete(update)
    }
  }
  const flush = () => listeners.forEach(fn => fn())
  const vm = runInNewContext(store + page +
    '\n;({ useStaffOrder, tick, overview, identity, openSummary, secondPanel, select, toggleRest, secondAppearance, thirdAppearance, thirdReception, rows, summaries, results, notice, filter, failed, openItem, listTabs, emptyText })', {
    ref, computed, watch, onShow: fn => show.push(fn), onHide: fn => hide.push(fn), onLoad: fn => load.push(fn), onUnload: noop,
    lab, active, user, allowed: computed(() => switchable(p, user.value)), team, staffView, staffAction, fieldsFor, qualified, checkSlot, staffMoney,
    workOverview, localTime, dateKey, hm, ranges, invitationTime, taskLabel,
    records: () => [...orders.map(order => ({ account, order })), { account: { id: p.user, team },
      order: { ...job, owner: p.user, no: 'self' } }],
    businessTime: () => clock.value, secondAppearance: ref(true), thirdAppearance: ref(false), synchronizeOrders: noop,
    consume: name => {
      if (lab.fault !== name) return false
      lab.fault = ''
      return true
    }, go: (...args) => calls.push(args), toast: text => notices.push(text), changeRole: noop,
    uni: { pageScrollTo: noop }, setInterval: noop, clearInterval: noop,
  })
  show.forEach(fn => fn())
  function detail(query) {
    const screen = vm.useStaffOrder()
    load.at(-1)(query)
    show.at(-1)()
    return screen
  }
  function d09(query = { no: job.no, version: 1 }) {
    const screen = detail(query)
    const script = read('pages/staff/detail.vue')
      .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
      .split('</script>')[0].replace('<script setup>', '')
    const handlers = runInNewContext(script + '\n;({ request, submit, accept, reason, panel, dismiss })', {
      ref, computed, watch, onHide: fn => hide.push(fn), secondAppearance: vm.secondAppearance,
      useStaffOrder: () => screen, back: () => calls.push(['back']), toast: text => notices.push(text),
    })
    return { ...screen, ...handlers }
  }
  return { ...vm, detail, d09, flush, account, orders, job, invite, p, calls, notices, clock, lab, active, hide: () => hide.forEach(fn => fn()) }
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
  test(name + ' · 外观 C 点按时资格刚到期只进入资格页，隐藏后不再响应', () => {
    const vm = desk()
    vm.secondAppearance.value = false
    vm.thirdAppearance.value = true
    vm.select(tab)
    vm.p.until = vm.clock.value + 1
    vm.thirdReception()
    assert.equal(vm.identity.value.state, '休息中')
    vm.clock.value++
    for (const resting of [true, false]) {
      vm.p.rest = resting
      vm.thirdReception()
      assert.equal(vm.identity.value.state, '资格到期')
      assert.equal(vm.identity.value.action, '查看资格')
      assert.equal(vm.p.rest, resting)
      assert.equal(vm.calls.shift()[0], 'staff/skills')
    }
    vm.hide()
    vm.thirdReception()
    assert.equal(vm.calls.length, 0)
    assert.equal(vm.p.rest, false)
  })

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

const invitationQuery = { no: 'second', version: 1, round: 42 }
test('B D09 · 列表与详情同一判断，临界过期、休息、单项资格和排班变动均不能绕过，拒接仍有效', () => {
  for (const change of ['到期', '休息', '单项', '排班', '取消核实']) {
    const vm = desk()
    const screen = vm.d09(invitationQuery)
    vm.select(1)
    assert.equal(vm.summaries.value[0].action, '处理邀请')
    if (change === '到期') {
      vm.p.until = vm.invite.start + 300 * minute
      vm.clock.value = vm.p.until
    }
    if (change === '休息') vm.p.rest = true
    if (change === '单项') vm.p.certificates.find(c => c.id === 'halfday').proof = false
    if (change === '排班') vm.p.week.fill([])
    if (change === '取消核实') vm.invite.cancelReview = true
    screen.accept()
    assert.equal(vm.invite.assigned, '', change)
    assert.equal(vm.invite.invitation.id, 42)
    vm.tick()
    assert.equal(vm.summaries.value[0].action, '查看邀请', change)
    assert.equal(vm.summaries.value[0].warning, screen.row.value.warning, change)
    screen.request()
    screen.reason.value = '时间冲突'
    screen.submit()
    screen.submit()
    assert.equal(vm.invite.rounds.length, 1)
    assert.equal(vm.invite.rounds[0].result, '已拒接')
  }
})

test('B D09 / D14 · 拒接弹层过期、撤回或换轮后不能接受或提交旧原因', () => {
  for (const change of ['到期', '撤回', '换轮']) {
    const vm = desk()
    const screen = vm.d09(invitationQuery)
    screen.request()
    screen.reason.value = '距离过远'
    screen.accept()
    assert.equal(vm.invite.assigned, '')
    if (change === '到期') vm.invite.invitation.until = Date.now() - 1
    if (change === '撤回') withdraw(vm.invite, 42)
    if (change === '换轮') vm.invite.invitation.id++
    screen.submit()
    assert.equal(screen.panel.value, '')
    assert.equal(screen.reason.value, '')
    assert.ok(!vm.invite.rounds?.some(x => x.result === '已拒接'))
  }
})

test('B D10 · 按本单留痕，撤销单项或改号即收起，恢复授权不会自动展示，失败和后台无残留', () => {
  const vm = desk()
  Object.assign(vm.job, {
    patientId: 'P', patient: '虚构姓名', contact: '本单家属', phone: '虚构电话',
    requirements: ['identity', 'medical'], grants: { identity: vm.p.id, medical: vm.p.id },
  })
  const documents = { identity: '证件甲', medical: '证件乙' }
  vm.account.family = [{ id: 'P', documents }]
  const screen = vm.d09()
  const read = () => JSON.stringify(screen.fields.value)
  screen.reveal()
  vm.flush()
  assert.match(read(), /证件甲.*证件乙/)
  delete vm.job.grants.identity
  vm.flush()
  assert.equal(read(), '[]')
  screen.reveal()
  vm.flush()
  assert.match(read(), /证件乙/)
  assert.doesNotMatch(read(), /证件甲/)
  documents.medical = '新号码'
  vm.flush()
  vm.job.grants.identity = vm.p.id
  vm.flush()
  assert.equal(read(), '[]')
  screen.reveal()
  vm.flush()
  assert.match(read(), /新号码/)
  vm.lab.fault = '资料读取失败'
  screen.reveal()
  assert.equal(read(), '[]')
  assert.equal(vm.job.access.length, 3)
  assert.doesNotMatch(JSON.stringify(vm.job.access), /证件甲|虚构电话|虚构姓名|新号码/)
  screen.reveal()
  vm.hide()
  assert.equal(read(), '[]')
})

test('B D10 · 应急联系单独留痕，隐藏、改派、提完、换号、资格失效后旧回调不再展示', () => {
  for (const change of ['隐藏', '改派', '提交完成', '换号', '资格失效']) {
    const vm = desk()
    Object.assign(vm.job, { item: { id: 'surgery', minutes: 180 }, emergencyPhone: '单独查看' })
    const screen = vm.d09()
    screen.reveal(true)
    assert.equal(vm.job.access, undefined)
    screen.reveal()
    vm.flush()
    assert.doesNotMatch(JSON.stringify(screen.fields.value), /单独查看/)
    screen.reveal(true)
    vm.flush()
    assert.match(JSON.stringify(screen.fields.value), /单独查看/)
    if (change === '隐藏') screen.closeFields()
    if (change === '改派') vm.job.assigned = 'other'
    if (change === '提交完成') vm.job.status = '待用户确认完成'
    if (change === '换号') vm.lab.epoch++
    if (change === '资格失效') vm.p.certificates.find(c => c.id === 'surgery').proof = false
    vm.flush()
    screen.reveal(true)
    assert.equal(screen.fields.value.length, 0)
    assert.equal(vm.job.access.length, 2)
  }
})

test('B D14 · 退出表单在转服务、改派、交接或切后台后失效，不能串成下一次申请', () => {
  for (const change of ['服务中', '改派', '交接', '切后台']) {
    const vm = desk()
    const screen = vm.d09()
    screen.request()
    assert.equal(screen.panel.value, '申请退出')
    screen.reason.value = '此前原因'
    if (change === '服务中') Object.assign(vm.job, { status: '服务中', started: vm.job.start })
    if (change === '改派') vm.job.version++
    if (change === '交接') vm.job.handover = { status: '待客服交接' }
    if (change === '切后台') vm.hide()
    vm.flush()
    assert.equal(screen.panel.value, '')
    screen.submit()
    assert.equal(vm.job.exit, undefined)
    if (change !== '服务中') continue
    screen.request()
    assert.equal(screen.panel.value, '申请交接')
    assert.equal(screen.reason.value, '')
    screen.submit()
    assert.equal(vm.job.handover, undefined)
    screen.reason.value = '本次原因'
    screen.submit()
    assert.equal(vm.job.handover.reason, '本次原因')
    assert.equal(vm.job.assigned, vm.p.id)
  }
})

test('B D02 / D09 · 原约开始前 1 毫秒可接，到点及之后只限接受，不改时、不撤回', () => {
  for (const offset of [-1, 0, 1, 300 * minute]) {
    const vm = desk()
    const { invite } = vm
    const { start, version, hold } = invite
    const round = { ...invite.invitation }
    vm.openSummary(vm.overview.value.tasks[0])
    const screen = vm.d09(vm.calls[0][1])
    assert.equal(screen.row.value.warning, undefined)
    vm.clock.value = start + offset
    vm.tick()
    vm.select(1)
    const item = vm.summaries.value[0]
    assert.equal(item.action, offset < 0 ? '处理邀请' : '查看邀请', String(offset))
    assert.ok(item.deadline.label.startsWith('剩余 '))
    // 详情仍是上次渲染的可接受状态，点击必须自行读业务时钟。
    screen.accept()
    if (offset < 0) {
      assert.equal(invite.assigned, vm.p.id)
      assert.equal(invite.status, '待服务')
      assert.equal(screen.row.value.stage, 'active')
      continue
    }
    assert.match(item.warning, /已到预约开始时间/)
    assert.equal(screen.row.value.warning, item.warning)
    assert.equal(vm.notices.at(-1), item.warning)
    assert.deepEqual(invite.invitation, round)
    assert.equal(invite.start, start)
    assert.equal(invite.version, version)
    assert.equal(invite.hold, hold)
    assert.equal(invite.assigned, '')
    assert.equal(invite.status, '待确认')
    screen.request()
    screen.reason.value = '时间冲突'
    screen.submit()
    assert.equal(invite.rounds[0].result, '已拒接')
    assert.equal(invite.rounds[0].id, round.id)
  }
})

test('B D09 · 到点从工作台重开仍受限，整体资格优先，邀请真正超时后拒接也不可用', () => {
  const vm = desk()
  vm.clock.value = vm.invite.start
  vm.tick()
  vm.openSummary(vm.overview.value.tasks[0])
  const screen = vm.d09(vm.calls[0][1])
  assert.match(screen.row.value.warning, /已到预约开始时间/)
  vm.p.until = vm.clock.value
  assert.match(screen.row.value.warning, /资格已到期/)
  screen.request()
  screen.reason.value = '时间冲突'
  vm.invite.invitation.until = Date.now() - 1
  screen.submit()
  assert.equal(screen.row.value, undefined)
  assert.equal(screen.panel.value, '')
  assert.equal(vm.invite.assigned, '')
  assert.ok(!vm.invite.rounds?.some(r => r.result === '已拒接'))
})
