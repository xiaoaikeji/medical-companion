import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { orderCard, orderMoney } from '../utils/orders.js'
import { terminal } from '../utils/booking.js'
import { grant, mayAmend } from '../utils/arrangements.js'
import { settled, updateStatus, expireInvitation, closeOrder, queryOriginal } from '../utils/settlement.js'
import { userTabs } from '../config/appearance.js'

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
function readTabIcon(name) {
  const shared = 'static/care/tabbar/' + name
  return read(existsSync(new URL('../' + shared, import.meta.url)) ? shared : 'mock/art/tabbar/' + name)
}
const setup = file => file.split('<script setup>')[1].split('</script>')[0]
  .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '').replace(/^import .*$/gm, '')
const computed = fn => ({ get value() { return fn() } })
const noop = () => {}
const page = read('pages/orders/detail.vue')
function detail(row) {
  const order = { value: row }
  let show, delta
  return runInNewContext(setup(page) + '\n;({ hint, paymentLabel, refundRows, stage, reached, secondOrder, card, panel, returnToOrders, show: runShow, back })', {
    computed, ref: value => ({ value }), watch: noop, thirdAppearance: { value: false }, secondAppearance: { value: true },
    onLoad: noop, onShow: fn => { show = fn }, onHide: noop, onUnload: noop,
    setInterval: noop, clearInterval: noop, expireInvitation: noop, runShow: () => show(),
    getCurrentPages: () => [{ route: 'pages/orders/index' }, { route: 'pages/orders/detail' }],
    uni: { navigateBack: opts => { delta = opts.delta } }, back: () => delta,
    currentOrder: () => ({ order, card: computed(() => orderCard(order.value)) }),
    money: orderMoney, terminal, settled,
  })
}

test('B 详情只汇总一次本单金额，未付关单、查款和已付后退款保持原交易语义', () => {
  const row = { status: '待付款', payment: '未付', amount: 39800, quote: {}, segments: [] }
  const ui = detail(row)
  assert.equal(ui.paymentLabel.value, '本单应付')
  row.payment = '核实中'
  assert.equal(ui.paymentLabel.value, '本单应付')
  Object.assign(row, { status: '已取消', payment: '已关闭' })
  assert.equal(ui.paymentLabel.value, '未付关闭 · 原应付')
  assert.equal(ui.stage.value.length, 0)
  Object.assign(row, { status: '待服务', payment: '已付款' })
  assert.equal(ui.paymentLabel.value, '已付款')
  assert.ok(ui.hint.value)
  row.arrived = 1
  assert.equal(ui.hint.value, '')
  Object.assign(row, { status: '已完成', refund: '部分退款', refunded: 1000 })
  assert.equal(ui.paymentLabel.value, '原实付')
  assert.equal(ui.reached.value, 3)
  assert.equal(ui.hint.value, '')
  assert.equal(ui.refundRows.value[0].result, '已部分退款 ¥10')
  assert.equal(row.amount, 39800)
  const template = page.split('<template>')[1]
  assert.doesNotMatch(template, /class="[^"]*\bsummary\b/)
  assert.equal(template.match(/{{ paymentLabel }}/g).length, 1)
  assert.match(template, /v-if="!itemized && card.progress"/)
})

test('同单切换状态时按原单和每段加时显示进度，部分已退与新申请不能互相覆盖', () => {
  const row = { amount: 29800, quote: {}, refund: '退款处理中', refunds: [{ status: '结果未知' }],
    segments: [{ refund: '已全退' }, { refund: '部分退款', refunded: 500 }] }
  const ui = detail(row)
  const lines = () => Array.from(ui.refundRows.value, r => [r.name, r.result])
  assert.deepEqual(lines(), [['服务退款','结果未知'], ['加时 1 退款','已全退'], ['加时 2 退款','已部分退款 ¥5']])
  row.refunded = 500
  assert.equal(lines()[0][1], '已退 ¥5 · 另笔结果未知')
  row.refunds[0].closed = true
  Object.assign(row, { refunded: 29800, refund: '已全退' })
  assert.equal(lines()[0][1], '已全退')
  row.refunds[0].conflict = '原券状态变化，待客服核对'
  assert.equal(lines()[0][1], '已全退 · 原券状态变化，待客服核对')
  ui.secondOrder.value = false
  assert.deepEqual(lines(), [])
})

test('权益结清的退次和权益返还不写作现金到账', () => {
  const row = { amount: 0, quote: { pass: 'first' }, status: '待付款', segments: [] }
  const ui = detail(row)
  assert.equal(ui.paymentLabel.value, '待确认权益')
  Object.assign(row, { status: '已完成', payment: '权益结清', refunds: [{ status: '待审核' }] })
  assert.equal(ui.paymentLabel.value, '权益结清')
  assert.equal(ui.refundRows.value[0].name, '退次进度')
  Object.assign(row, { returned: true, refunds: [], refund: '权益已退' })
  assert.equal(ui.refundRows.value[0].result, '已退回原卡 1 次')
  Object.assign(row, { returned: false, quote: { coupon: 'c1' } })
  assert.equal(ui.refundRows.value[0].name, '权益返还')
})

test('预览 B 用户与服务人员四项底栏各自选中，白色细节可见，A 保留原图，C 用户端用独立资源', () => {
  const file = read('components/custom-appearance-tab-bar/custom-appearance-tab-bar.vue')
  const props = { staffIndex: -1 }
  const { icon, tabs, secondAppearance, thirdAppearance, appearanceClass } = runInNewContext(setup(file) +
    '\n;({ icon, tabs, secondAppearance, thirdAppearance, appearanceClass })', {
    computed, userTabs, appearanceTabBar: { value: userTabs }, defineProps: () => props, defineEmits: noop,
    secondAppearance: { value: true }, thirdAppearance: { value: false }, appearanceClass: { value: 'appearance-themed' },
  })
  assert.doesNotMatch(file, /brightness\(0\)/)
  for (const current of userTabs) {
    props.current = current.url
    for (const item of tabs.value) {
      const active = item.url === props.current
      const name = 'b-' + item.icon + (active ? '-active' : '') + '.svg'
      assert.equal(icon(item), '/static/care/tabbar/' + name)
      const svg = readTabIcon(name)
      assert.match(svg, active ? /#fff/ : /#333333/)
      if (active && item.icon === 'order') assert.equal(svg.match(/h11/g).length, 3)
    }
  }
  const names = ['work', 'inbox', 'order', 'profile']
  for (let current = 0; current < 4; current++) {
    props.staffIndex = current
    assert.deepEqual(Array.from(tabs.value, t => t.label), ['工作台', '接单', '服务订单', '我的'])
    for (const [i, item] of tabs.value.entries()) {
      const active = i === current
      const file = 'b-' + names[i] + (active ? '-active' : '') + '.svg'
      assert.equal(icon(item), '/static/care/tabbar/' + file)
      assert.match(readTabIcon(file), active ? /#fff/ : /#333333/)
    }
  }
  secondAppearance.value = false
  props.staffIndex = 2
  assert.equal(icon(tabs.value[2]), '/static/care/tabbar/order-active.png')
  props.staffIndex = -1
  props.current = userTabs[0].url
  appearanceClass.value = ''
  assert.equal(icon(userTabs[0]), '/static/care/tabbar/home-active.png')
  thirdAppearance.value = true
  appearanceClass.value = 'appearance-themed appearance-c'
  for (const item of userTabs) {
    props.current = item.url
    assert.equal(icon(item), '/static/care/tabbar/c-' + item.icon + '.svg')
    assert.match(readTabIcon('c-' + item.icon + '.svg'), /<svg/)
  }
  props.staffIndex = 2
  assert.equal(icon(tabs.value[2]), '/static/care/tabbar/order-active.png')
})

test('C17 A/B 未配置、曾拒绝、有旧授权的原单都能查进度并返回原列表', () => {
  for (const second of [false, true]) {
    for (const subscribed of [undefined, false, true]) {
      const row = { no: 'O1', owner: 'me', status: '待服务', payment: '已付款', quote: {}, subscribed }
      const ui = detail(row)
      ui.secondOrder.value = second
      ui.show()
      assert.equal(ui.panel.value, '')
      assert.equal(ui.card.value.status, '待服务')
      assert.equal(ui.reached.value, 1)
      Object.assign(row, { status: '服务中', started: 1 })
      ui.show()
      assert.equal(ui.card.value.next, '服务进度')
      assert.equal(ui.reached.value, 2)
      row.status = '已完成'
      ui.show()
      assert.equal(ui.reached.value, 3)
      assert.equal(ui.panel.value, '')
      ui.returnToOrders()
      assert.equal(ui.back(), 1)
    }
  }
})

// C 使用原单读取器，手动触发页面生命周期和同步观察。页面栈、宿主与账号有效性用替身。
function thirdDetail(data) {
  const opened = [], load = [], show = [], watchers = [], valid = { value: true }
  const ref = value => ({ value })
  const account = { id: 'demo', orders: [data], family: [{ id: 'p1', documents: { identity: 'test-only' } }] }
  const ctx = {
    computed, ref, user: ref(account), privatePage: () => valid,
    go: (route, args) => opened.push([route, args.no]), onLoad: fn => load.push(fn), onShow: fn => show.push(fn),
    onHide: noop, onUnload: noop, clearInterval: noop, setInterval: noop, synchronizeOrders: noop,
    watch: (get, fn) => {
      let prior = get()
      watchers.push(() => {
        const next = get()
        if (next.some((v, i) => v !== prior[i])) fn()
        prior = next
      })
    },
    secondAppearance: ref(false), thirdAppearance: ref(true), orderCard, money: orderMoney, terminal, settled,
    updateStatus, expireInvitation, closeOrder, grant, mayAmend,
    getCurrentPages: () => [{ route: 'pages/orders/index' }, { route: 'pages/orders/detail' }],
    uni: { pageScrollTo: noop, navigateBack: opts => opened.push(['back', opts.delta]) },
  }
  const reader = read('store/booking.js').split('export function currentOrder')[1].split('export function returnToMember')[0]
  ctx.currentOrder = runInNewContext('(function currentOrder' + reader + '\n)', ctx)
  const vm = runInNewContext(setup(page) + '\n;({order,trip,stamp,card,showDispatch,paymentClock,paymentLabel,paymentAction,canCancel,openPayment,returnToOrders,panel,trial,revealed,grantPanel,revokeOrGrant,seen,confirmStart,refundRows,answerOffer,changeStep,answerChange,difference,tick})', ctx)
  load.forEach(fn => fn({ no: data.no }))
  const sync = () => watchers.forEach(fn => fn())
  sync()
  return { ...vm, sync, valid, opened, account, show: () => show.forEach(fn => fn()) }
}
const sample = fields => ({
  owner: 'demo', no: 'C7', name: '半天陪诊', region: '杭州', time: '10:00', start: 1, version: 1,
  status: '待付款', payment: '未付', deadline: Date.now() + 60000, amount: 29801, item: { photo: '/static/care/halfday.jpg' },
  quote: {}, patientId: 'p1', segments: [], requirements: [], grants: {}, issues: [], ...fields,
})

test('C 原单按截止时间进入支付或查款，核实中不能取消，到账后不重付', async () => {
  const o = sample({ paymentNo: 'FICTITIOUS' })
  const ui = thirdDetail(o)
  ui.show()
  assert.equal(ui.paymentAction.value, '去支付')
  assert.equal(ui.card.value.amountLabel, '298.01')
  ui.openPayment()
  assert.deepEqual(ui.opened, [['booking/pay', 'C7']])
  ui.stamp.value = o.deadline
  assert.equal(ui.paymentAction.value, '查询原单')
  assert.equal(ui.paymentClock.value, '')
  o.payment = '核实中'
  ui.sync()
  assert.equal(ui.trip.value.title, '款项核实中')
  assert.equal(ui.canCancel.value, false)
  await Promise.all([queryOriginal(ui.account, o, 1), queryOriginal(ui.account, o, 1)])
  ui.sync()
  assert.equal(o.payment, '已付款')
  assert.equal(ui.paymentAction.value, '')
  ui.openPayment()
  ui.returnToOrders()
  assert.deepEqual(ui.opened, [['booking/pay', 'C7'], ['back', 1]])
})

test('C 协调无付款倒计时，迟到的重选和确认都不能处置新一轮方案', () => {
  const offer = { version: 4, price: { amount: 30501 }, until: Date.now() + 60000 }
  const o = sample({ status: '待客服协调', amount: undefined, estimate: 30000, offer, version: 4 })
  const ui = thirdDetail(o)
  assert.equal(ui.trip.value.expected, true)
  assert.equal(ui.paymentClock.value, '')
  assert.equal(ui.difference.value, '多付 ¥5.01')
  const old = { currentTarget: { dataset: { version: 3 } } }
  ui.answerOffer(old)
  ui.answerOffer(old, true)
  assert.equal(o.offer, offer)
  assert.equal(ui.opened.length, 0)
  ui.answerOffer({ currentTarget: { dataset: { version: 4 } } }, true)
  assert.equal(o.offer, null)
  assert.equal(o.status, '待客服协调')
})

test('C 原版本重新申请改期后，旧确认和撤回都不能处理当前申请', () => {
  const o = sample({ status:'待服务', payment:'已付款', change:{ kind:'改期', version:1, approved:true } })
  const ui = thirdDetail(o)
  const tap = () => ({ currentTarget:{ dataset:{ step:ui.changeStep.value } } })
  const old = tap()
  ui.answerChange(old)
  assert.equal(o.change,null)
  const next = { kind:'改期', version:1, approved:true }
  o.change = next
  ui.sync()
  ui.answerChange(old,true)
  ui.answerChange(old)
  assert.equal(o.change,next)
  const latest = tap()
  ui.answerChange(latest)
  ui.answerChange(latest)
  assert.equal(o.change,null)
})

test('C 材料按本人原单和当前承接人授权，旧轮、换号收回已打开内容', () => {
  const o = sample({ status: '待确认', payment: '已付款', assigned: 'a', person: '员工甲', requirements: ['identity'],
    contact: '不应传下去的电话', phone: 'PRIVATE', code: '1234', location: '测试院区'.repeat(23) })
  const ui = thirdDetail(o)
  assert.match(ui.trip.value.note, /材料/)
  assert.equal(ui.showDispatch.value,false)
  assert.equal(ui.trip.value.location, o.location)
  assert.doesNotMatch(JSON.stringify(ui.trip.value), /PRIVATE|不应传下去|1234|test-only/)
  ui.grantPanel('identity')
  o.assigned = 'b'
  o.version++
  ui.sync()
  ui.revokeOrGrant()
  assert.deepEqual(o.grants, {})
  ui.grantPanel('identity')
  ui.revokeOrGrant()
  ui.revokeOrGrant()
  assert.equal(o.grants.identity, 'b')
  assert.equal(o.status, '待服务')
  ui.sync()
  o.arrived = true
  ui.seen.value = o.version
  ui.panel.value = '确认人员已到场'
  ui.confirmStart()
  assert.equal(ui.revealed.value, true)
  ui.panel.value = '取消预约'
  ui.trial.value = { id: 'old' }
  ui.valid.value = false
  ui.sync()
  assert.equal(ui.panel.value, '')
  assert.equal(ui.trial.value, null)
  assert.equal(ui.revealed.value, false)
  assert.equal(ui.trip.value, null)
  ui.openPayment()
  assert.equal(ui.opened.length, 0)
})

test('C 派单入口只在可派单时出现，已邀和已接均不重复派单', () => {
  const o = sample({ status:'待确认', payment:'已付款' })
  const ui = thirdDetail(o)
  assert.equal(ui.showDispatch.value,true)
  o.invitation = { staff:'w' }
  assert.equal(ui.showDispatch.value,false)
  o.invitation = null
  o.assigned = 'w'
  assert.equal(ui.showDispatch.value,false)
})

test('C 现金按原单和加时分列，退次不作现金，未付关闭不作实付', () => {
  const o = sample({ status:'已取消', payment:'已付款', refunded:801, refund:'部分退款', segments:[{ refund:'退款处理中' }] })
  const ui = thirdDetail(o)
  assert.equal(ui.paymentLabel.value, '原实付')
  assert.deepEqual(Array.from(ui.refundRows.value, x => x.name + x.result), ['服务退款已部分退款 ¥8.01', '加时 1 退款退款处理中'])
  Object.assign(o, { status:'待付款', payment:'未付', amount:0, deadline:0, quote:{ pass:'demo' }, segments:[], refunded:0, refund:'' })
  assert.equal(ui.paymentAction.value, '确认权益')
  assert.equal(ui.paymentClock.value, '')
  Object.assign(o, { payment:'权益结清', status:'已完成', used:true, returned:true })
  assert.equal(ui.refundRows.value[0].result, '已退回原卡 1 次')
  Object.assign(o, { payment:'已关闭', status:'已取消', quote:{}, returned:false })
  assert.equal(ui.paymentLabel.value, '未付关闭 · 原应付')
  assert.equal(ui.refundRows.value.length, 0)
})
