import test from 'node:test'
import assert from 'node:assert/strict'
import { orderMoney, filters, ownOrders, badgeText, orderCard } from '../utils/orders.js'
import { badgeSamples, orders } from '../mock/orders.js'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

test('A05 真实分组计数、可见的角标边界和账号隔离', () => {
  const samples = badgeSamples()
  const all = [...samples, ...orders]
  assert.equal(new Set(samples.map(o => o.no)).size, 200)
  assert.equal(ownOrders(all, '').length, 0)
  assert.equal(ownOrders(all, 'other').length, 1)
  assert.equal(ownOrders(all, 'empty').length, 0)
  const counts = filters.slice(1, 5).map(s => ownOrders(all, 'order-badges', s).length)
  assert.deepEqual(counts, [1, 99, 0, 100])
  assert.deepEqual([9,10,101].map(badgeText), ['9', '10', '99+'])
  assert.deepEqual(counts.map(badgeText), ['1', '99', '', '99+'])
  assert.equal(ownOrders(all, 'demo').length, 8)
})

test('C11 列表过滤门牌、联系人、完整姓名、材料、验证码与履约反馈，保留到院地点', () => {
  const raw = { ...orders[0], item: { category:'nursing' }, region:'上海', location:'私密门牌',
    patient:'甲私密', phone:'私密', contact:'私密', code:'私密', grants:{ k:'私密' }, report:{ text:'私密' } }
  const summary = orderCard(raw)
  assert.ok(!JSON.stringify(summary).includes('私密'))
  assert.equal(summary.patient, '甲＊')
  assert.equal(orderCard({ ...raw, item:{ id:'chronic' } }).location, '上海 · 上门服务')
  assert.equal(orderCard(orders[0]).location, orders[0].location)
  assert.equal(summary.no, raw.no)
})

test('C11 原单金额以分为准，协调预估、款项未知与待支付不能混淆', () => {
  assert.deepEqual([0, 19800, 25920, 25901, undefined, null].map(orderMoney), ['0','198','259.2','259.01','待核实','待核实'])
  assert.equal(orderCard(orders[3]).amountLabel, '288')
  assert.equal(orderCard(orders[3]).canPay, false)
  assert.equal(orderCard({ ...orders[2], payment:'核实中' }).payment, '核实中')
  assert.equal(orderCard({ ...orders[0], arrived:true }).next, '核实到场')
  assert.equal(orderCard({ ...orders[0], change:{ approved:true } }).next, '确认变更')
  assert.equal(orderCard({ ...orders[5], issues:['退款'] }).next, '查看进度')
})

test('E12–14 服务、支付、退次与加时退款并列，未决渠道结果不可改写原交易', () => {
  const o = { ...orders[7], payment:'已付款', refunds:[{status:'结果未知'}], segments:[{refund:'部分退款'}] }
  const r = orderCard(o)
  assert.equal(r.status,'已取消')
  assert.equal(r.payment,'已付款')
  assert.equal(r.amountLabel,'298')
  assert.equal(r.progress, '退款 · 结果未知 / 加时 · 部分退款')
  assert.match(orderCard({ ...o, amount:0, quote:{ pass:'heart' } }).progress, /^退次/)
  assert.equal(o.refund, '退款处理中')
})

test('C17 下单后不申请订阅或要求关注，仍从付款结果进入原单查看进度', () => {
  const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
  const detail = read('pages/orders/detail.vue')
  const result = read('pages/booking/result.vue')
  for (const code of [detail, result, read('pages/booking/pay.vue'), read('pages/booking/index.vue'), read('pages/orders/index.vue')]) {
    assert.doesNotMatch(code, /requestSubscribeMessage|requestReminder|reminderTemplate|订阅提醒|已订阅|去微信授权|关注公众号/)
  }
  assert.match(result, /open\('orders\/detail',\s*true\)/)
  assert.match(detail, /{{ order.status }}/)
  assert.match(detail, /@tap="returnToOrders"/)
  assert.match(detail, /open\('orders\/after'\)/)
})

test('外观 C · 本人列表只增加本地项目图，换号收回旧摘要和动作，零单与空筛选分开', () => {
  const script = readFileSync(new URL('../pages/orders/index.vue', import.meta.url), 'utf8')
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .split('</script>')[0].replace('<script setup>', '').replace(/^import .*$/gm, '')
  const local = { ...orders[0], patient: '示例姓名', phone: '勿展示', item: { photo: '/static/care/fullday.jpg' } }
  const all = [local, { ...orders[2], item: { photo: 'https://example.invalid/image' } }, ...orders.filter(o => o.owner === 'other')]
  const ref = value => ({ value })
  const computed = read => ({ get value() { return read() } })
  const owner = ref('demo'), filter = ref('全部'), thirdAppearance = ref(true)
  const calls = []
  const noop = () => {}
  const page = runInNewContext(script + '\n;({ showFilters, rows, visit, showMore, select })', {
    ref, computed, owner, filter, filters, orderCard, thirdAppearance, configurationStatus: ref('demo'),
    orderCount: computed(() => ownOrders(all, owner.value).length),
    visibleOrders: computed(() => ownOrders(all, owner.value, filter.value)),
    watch: noop, onShow: noop, onUnload: noop, onHide: noop, onPullDownRefresh: noop, startPreview: noop,
    uni: { switchTab: e => calls.push(e.url), pageScrollTo: noop }, go: (url, params) => calls.push([url, params.no]),
  })
  const paid = page.rows.value[0], due = page.rows.value[1]
  assert.deepEqual(paid, { ...orderCard(local), photo: local.item.photo })
  assert.equal(due.photo, undefined)
  assert.doesNotMatch(JSON.stringify(paid), /示例姓名|勿展示/)
  assert.equal(paid.amountLabel, '398')
  page.visit(due, 'pay')
  assert.deepEqual(calls.pop(), ['booking/pay', due.no])
  page.select('已完成')
  assert.equal(page.showFilters.value, true)
  assert.equal(page.rows.value.length, 0)
  page.showMore()
  assert.equal(filter.value, '全部')
  assert.equal(calls.length, 0)
  owner.value = 'other'
  page.visit(paid)
  page.visit(due, 'pay')
  assert.equal(calls.length, 0)
  assert.deepEqual(page.rows.value.map(o => o.no), ['OTHER'])
  owner.value = 'empty'
  assert.equal(page.showFilters.value, false)
  page.showMore()
  assert.equal(calls.pop(), '/pages/service/index')
  owner.value = null
  assert.equal(page.rows.value.length, 0)
  thirdAppearance.value = false
  owner.value = 'demo'
  assert.deepEqual(page.rows.value[0], orderCard(local))
})
