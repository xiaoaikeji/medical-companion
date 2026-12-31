import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount, switchable } from '../utils/family.js'
import { initBenefits, addPoints, claim, when, refreshAccount } from '../utils/benefits.js'
import { createMarket } from '../mock/benefits.js'
import { relation } from '../utils/staff.js'
import { actual } from '../utils/reviews.js'
import { staffMoney } from '../utils/staff-display.js'
import { usable, wallet, totals } from '../utils/income.js'
import { clearance, closeAccount } from '../utils/closure.js'

const script = readFileSync(new URL('../pages/ucenter/closure.vue', import.meta.url), 'utf8')
  .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
  .split('</script>')[0].replace('<script setup>', '').replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
const ref = value => ({ value })
const computed = read => ({ get value() { return read() } })
const reactive = value => value
const at = Date.UTC(2026, 11, 25, 5)

// 页面使用原核验条件、权益、余额和注销函数。替代页面栈、登录退出及同步时序。
function mount({ role = '用户', demo = true, second = true, disabled = false } = {}) {
  const actor = reactive(initBenefits(localAccount('settled'), createMarket()))
  const state = { time: at, fail: false, fault: '', sync() {} }
  actor.identity = 'local-test'
  actor.time = () => state.time
  actor.family = [{ id: 'p' }]
  actor.application = { id: 'chen', user: actor.id, status: '已通过', bound: true, disabled }
  actor.team = [actor.application]
  wallet(actor)
  const lab = reactive({ epoch: 1, role })
  const user = ref(actor), active = ref(actor.id), rows = reactive([]), exits = [], routes = []
  let show, hide
  const listeners = []
  const flush = () => listeners.forEach(f => f())
  const api = {
    claim, clearance, closeAccount, usable, when, totals, relation, actual, staffMoney,
    ref, computed, user, active, lab, secondAppearance: ref(second), demoMode: demo,
    allowed: computed(() => switchable(user.value?.application, user.value)),
    watch(source, fn) {
      let before = source.value
      listeners.push(() => {
        const value = source.value
        if (value !== before) { before = value; fn(value) }
      })
    },
    onShow(fn) { show = fn }, onHide(fn) { hide = fn },
    records: () => rows,
    synchronizeOrders() { if (state.fail) throw Error('模拟读取失败'); state.sync() },
    refreshBenefits: () => refreshAccount(actor),
    consume(key) { if (state.fault !== key) return false; state.fault = ''; return true },
    go: (path, args) => routes.push([path, args]), changeRole: staff => routes.push([staff]),
    toast() {}, exitPreview: async reason => { exits.push(reason) },
  }
  const page = runInNewContext(script + '\n;({ a, result, groups, verified, panel, message, waiver, waive, handle, visitRow, confirm, next, refresh, reset })', api)
  show()
  flush()
  return { ...page, actor, lab, active, user, exits, routes, state, rows, flush, show, hide,
    items: () => page.groups.value.flatMap(group => group.rows),
    open() {
      if (page.result.value.waiver) page.waive()
      flush()
      page.handle(0)
      flush()
      page.next()
      flush()
      assert.equal(page.panel.value, true)
    },
  }
}

test('E23 两端从原页核验、取消后保留，重试与连点只退出一次', async () => {
  for (const role of ['用户', '服务人员']) {
    const v = mount({ role })
    v.handle(4)
    addPoints(v.actor, 30, 'gift')
    v.flush()
    v.handle(0)
    assert.equal(v.verified.value, false)
    v.waive()
    v.state.fault = '核验失败'
    v.handle(0)
    v.next()
    assert.equal(v.panel.value, false)
    assert.ok(v.waiver.value)
    v.handle(0)
    v.next()
    assert.ok(v.panel.value)
    v.reset()
    await v.confirm()
    assert.equal(v.actor.points, 30)
    assert.equal(v.actor.coupons.length, 1)
    assert.equal(v.actor.family.length, 1)
    v.open()
    await Promise.all([v.confirm(), v.confirm()])
    assert.deepEqual(v.exits, ['注销'])
    assert.equal(v.actor.waivedBenefits, '30 积分、1 张免费券')
    assert.equal(v.actor.application.bound, false)
    assert.equal(v.actor.family.length + v.actor.coupons.length, 0)
    assert.ok(v.actor.closed)
    assert.ok(!v.a.value)
    const fresh = initBenefits(localAccount('fresh'), v.actor.market)
    fresh.identity = v.actor.identity
    assert.match(claim(fresh, 'service', '新人'), /已领取/)
    assert.equal(fresh.coupons.length, 0)
  }
})
test('E23 旧确认遇到换号、权限变化、新锁项或等量权益替换即失效', async () => {
  for (const change of [
    v => v.lab.epoch++, v => { v.lab.role = '用户' }, v => { v.active.value = 'other' },
    v => { v.user.value = { ...v.actor } }, v => { v.actor.identity = 'other' },
    v => { v.actor.accountDisabled = true }, v => { v.actor.application.disabled = true },
    v => { v.actor.wallet.free = 1 }, v => { v.actor.identityRisk = true },
    v => { v.actor.coupons[0].id = 'other' }, v => { v.actor.batches[0].id = 'other' },
    v => { v.state.time = v.actor.coupons[0].expires }, v => v.hide(),
    v => { v.state.sync = () => { v.actor.orders.push({ owner: v.actor.id, no: 'N', status: '待服务' }) } },
    v => { v.state.sync = () => { v.actor.coupons.length = 0 } },
    v => { v.state.sync = () => { v.lab.epoch++ } },
  ]) {
    const v = mount({ role: '服务人员' })
    v.handle(4)
    addPoints(v.actor, 1, 'gift')
    v.flush()
    v.open()
    change(v)
    v.flush()
    await v.confirm()
    v.flush()
    assert.equal(v.panel.value, false, String(change))
    assert.equal(v.exits.length, 0, String(change))
    assert.ok(!v.actor.closed, String(change))
    assert.equal(v.actor.family.length, 1)
  }
})

test('E23 仅停接单不挡本人查账，小额、冻结、待结算、暂停和追回不作放弃', () => {
  const v = mount({ disabled: true })
  const w = v.actor.wallet
  w.free = 100
  w.frozen = 123450
  w.commission.push({ no: 'C1', amount: 122, status: '待结算' }, { no: 'C2', amount: 301, status: '暂停', target: 170 })
  w.requests.push({ no: 'W', closed: false, destination: '敏感' })
  v.rows.push({ account: { id: 'buyer' }, order: { no: 'PRIVATE', status: '待服务', assigned: 'chen' } })
  v.flush()
  const list = v.items()
  assert.doesNotMatch(JSON.stringify(list), /PRIVATE|敏感/)
  const money = Object.fromEntries(list.map(r => [r.title, r.amount]))
  assert.equal(money['待追回'], '¥1.70')
  assert.equal(money['待结算'], '¥1.22')
  assert.equal(money['暂停结算'], '¥3.01')
  assert.equal(money['冻结款'], '¥1,234.50')
  const free = list.find(r => r.title === '可用余额')
  assert.match(free.note, /不足提现门槛/)
  v.visitRow(free.id)
  v.visitRow(list.find(r => r.title === '提现在途').id)
  assert.equal(v.routes[0][0], 'staff/income')
  assert.equal(v.routes[1][1].tab, 'records')
  v.handle(0)
  v.next()
  assert.equal(v.panel.value, false)
  assert.equal(w.free, 100)
  assert.equal(w.frozen, 123450)
})
test('E23 办完再查，原单、在途退款与同一轮服务邀请按权限跳转，失效项不能串位', () => {
  const v = mount()
  const o = { no: 'A1', owner: v.actor.id, name: '测试陪诊', status: '待服务', refunds: [{ status: '结果未知' }] }
  v.actor.orders.push(o)
  v.flush()
  const list = v.items()
  v.visitRow(list[0].id)
  v.visitRow(list[1].id)
  assert.equal(v.routes[0][0], 'orders/detail')
  assert.equal(v.routes[1][0], 'orders/after')
  v.hide()
  v.actor.orders.length = 0
  v.show()
  v.flush()
  assert.equal(v.items().length, 0)
  v.visitRow(list[0].id)
  assert.equal(v.routes.length, 2)
  const s = mount({ role: '服务人员' })
  const order = { owner: 'buyer', no: 'J1', version: 3, start: at, payment: '已付款', status: '待确认',
    phone: '不显示', hold: 'chen', invitation: { id: 2, staff: 'chen', until: Date.now() + 60000 } }
  s.rows.push({ account: { id: order.owner, team: s.actor.team }, order })
  s.flush()
  const job = s.items()[0]
  assert.doesNotMatch(JSON.stringify(job), /不显示/)
  s.visitRow(job.id)
  assert.equal(s.routes[0][1].round, 2)
  s.rows[0].order.invitation.id++
  s.flush()
  s.visitRow(job.id)
  assert.equal(s.routes.length, 1)
})
test('E23 模拟异常重进仍待核实，解决后重查锁项，读取失败不得凭旧核验继续', async () => {
  const v = mount()
  v.handle(2)
  v.hide()
  v.show()
  assert.equal(v.items()[0].title, '待客服核实身份')
  v.actor.debt = 1
  v.handle(3)
  assert.equal(v.items()[0].title, '积分待处理')
  v.handle(0)
  assert.equal(v.verified.value, false)
  v.actor.debt = 0
  v.refresh()
  v.flush()
  v.open()
  v.state.fail = true
  await v.confirm()
  assert.ok(!v.result.value && !v.panel.value && !v.actor.closed)
  v.state.fail = false
  v.refresh()
  assert.equal(v.verified.value, false)
  v.open()
  await v.confirm()
  assert.equal(v.exits.length, 1)
})
test('E23 非演示没有模拟核验和注销，非 B 仍可走原确认流程', async () => {
  const live = mount({ demo: false })
  live.handle(2)
  live.handle(0)
  live.next()
  await live.confirm()
  assert.ok(!live.actor.identityRisk && !live.verified.value && !live.actor.closed)
  const old = mount({ second: false })
  old.handle(4)
  old.flush()
  old.handle(0)
  old.waive()
  old.next()
  await old.confirm()
  assert.deepEqual(old.exits, ['注销'])
})
