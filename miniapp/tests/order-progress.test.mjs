import test from 'node:test'
import assert from 'node:assert/strict'
import { orderMoney, filters, ownOrders, badgeText, orderCard } from '../utils/orders.js'
import { badgeSamples, orders } from '../mock/orders.js'
import { requestReminder } from '../utils/native.js'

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

test('C17 订阅未配置不请求，拒绝、异常与许可均不冒充已发送', async () => {
  let calls = 0
  const api = { async requestSubscribeMessage(){ calls++; return { demo:'reject' } } }
  assert.match(await requestReminder(api, ''), /未配置/)
  assert.equal(calls, 0)
  assert.match(await requestReminder(api, 'demo'), /未订阅/)
  assert.match(await requestReminder({}, 'demo'), /未能订阅/)
  assert.match(await requestReminder({ requestSubscribeMessage:async()=>({demo:'accept'}) }, 'demo'), /尚未接入/)
})
