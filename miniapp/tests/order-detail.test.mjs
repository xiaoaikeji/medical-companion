import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { orderCard, orderMoney } from '../utils/orders.js'
import { terminal } from '../utils/booking.js'
import { settled } from '../utils/settlement.js'
import { userTabs } from '../config/appearance.js'

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
function readTabIcon(name) {
  const shared = 'static/care/tabbar/' + name
  return read(existsSync(new URL('../' + shared, import.meta.url)) ? shared : 'mock/art/tabbar/' + name)
}
const setup = file => file.split('<script setup>')[1].split('</script>')[0].replace(/^import .*$/gm, '')
const computed = fn => ({ get value() { return fn() } })
const noop = () => {}
const page = read('pages/orders/detail.vue')
function detail(row) {
  const order = { value: row }
  let show, delta
  return runInNewContext(setup(page) + '\n;({ hint, paymentLabel, refundRows, stage, reached, secondOrder, card, panel, returnToOrders, show: runShow, back })', {
    computed, ref: value => ({ value }), watch: noop, secondAppearance: { value: true },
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
  assert.match(template, /v-if="!secondOrder && card.progress"/)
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
