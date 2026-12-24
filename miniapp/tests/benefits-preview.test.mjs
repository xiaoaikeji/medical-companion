import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import { now } from '../mock/booking.js'
import { day, localTime, money } from '../utils/format.js'
import * as benefits from '../utils/benefits.js'
import * as display from '../utils/benefit-display.js'
import { checkout, purchase, closeOrder } from '../utils/settlement.js'
import { quote, offers } from '../utils/booking.js'

const account = (id = 'demo', m = createMarket()) => benefits.initBenefits(localAccount(id), m)
function mount(name, owner, query) {
  const code = readFileSync(new URL('../pages/benefits/' + name + '.vue', import.meta.url), 'utf8')
    .split('<script setup>')[1].split('</script>')[0].replace(/^import [\s\S]*? from '[^']+'$/gm, '')
  const calls = [], messages = [], shows = []
  const valid = { value: true }, a = { value: owner }
  let load
  const keys = name === 'purchase' ? 'sale, item, secondFee, price, submit, cancel' :
    'tickets, filter, get, count, records, choices, purchases, shownBatches, entries, pending, showSale, chooseLevel, scenario, delta'
  const vm = runInNewContext(code + '\n;({' + keys + '})', {
    ...benefits, ...display, purchase, closeOrder, day, localTime, money, quote, offers,
    a, m: owner.market, demoMode: true, secondAppearance: { value: true }, privatePage: () => valid,
    ref: value => ({ value }), computed: fn => ({ get value() { return fn() } }),
    onLoad: action => { load = action }, onShow: action => shows.push(action),
    toast: text => messages.push(text), go: (...args) => calls.push(args), consume: () => false,
    refreshBenefits: () => benefits.refreshAccount(a.value), businessTime: () => benefits.when(a.value),
    getCurrentPages: () => [{ route: 'pages/booking/index' }, {}],
    catalog: { value: { items: [{ id: 'halfday', price: 298 }] } },
  })
  const show = () => shows.forEach(fn => fn())
  load(query)
  show()
  return { ...vm, valid, a, calls, messages, show }
}

test('E01 自动升级和付费开关分开，停用不追降，会员记录只认本人会费', () => {
  const a = account()
  const l = a.market.levels[1]
  l.purchaseEnabled = false
  const view = mount('index', a, { tab: 'member', records: '1' })
  assert.ok(view.records.value)
  assert.equal(view.delta.value, 2)
  view.chooseLevel(view.choices.value[0])
  assert.equal(view.calls.length, 0)
  assert.match(view.messages[0], /暂不开放/)
  assert.ok(purchase(a, 'fee', 1, benefits.feeQuote(a, 1), 'disabled').error)
  l.purchaseEnabled = true
  for (const price of [0, -1, null, 120.3]) {
    l.price = price
    assert.ok(benefits.feeQuote(a, 1).reason)
  }
  l.purchaseEnabled = false
  for (let i = 0; i < 2; i++) a.orders.push({ owner: a.id, amount: 29800, quote: {}, status: '已完成', item: {}, accrued: true })
  view.show()
  assert.equal(a.level.rank, 1)
  l.enabled = false
  view.show()
  assert.equal(a.level.rank, 1)
  view.scenario({ detail: { value: 0 } })
  assert.equal(view.delta.value, 100000 - 59600)
  a.market.sales.push({ kind: 'fee', no: 'F1', owner: 'other' }, { kind: 'card', no: 'T1', owner: a.id })
  view.showSale('F1')
  assert.equal(view.calls.length, 0)
  assert.equal(view.purchases.value.length, 0)
  assert.equal(mount('purchase', a, { no: 'F1' }).item.value, undefined)
  assert.equal(mount('purchase', a, { plan: 'three' }).secondFee.value, false)
})

test('E02 变价要重新核对，连点只建原单，失权后不能关单或替换账号操作', async () => {
  const a = account()
  const page = mount('purchase', a, { rank: '1' })
  assert.equal(page.price.value.amount, 3900)
  a.market.levels[1].price = 4900
  page.submit()
  assert.equal(a.market.sales.length, 0)
  assert.equal(page.price.value.amount, 4900)
  page.submit()
  page.submit()
  assert.equal(a.market.sales.length, 1)
  const o = a.market.sales[0]
  const center = mount('index', a, { tab: 'member' })
  center.chooseLevel(center.choices.value[1])
  assert.ok(center.messages[0].includes('原会员订单'))
  assert.equal(center.calls.length, 0)
  center.showSale(center.pending.value.no)
  assert.equal(center.calls[0][1].no, o.no)
  const history = mount('purchase', a, { no: o.no })
  assert.equal(history.price.value.amount, 4900)
  history.valid.value = false
  history.a.value = account('other', a.market)
  history.cancel()
  history.submit()
  assert.equal(history.calls.length, 0)
  assert.equal(o.status, '待付款')
  const payment = checkout(a, o, 0)
  a.market.levels[1].purchaseEnabled = false
  await payment
  assert.equal(o.payment, '核实中')
  assert.equal(a.level.rank, 0)
  assert.equal(history.a.value.level.rank, 0)
  assert.equal(a.points, 0)
})

test('E03 明细和到期页同源，冻结分不再重复抵扣，补欠和有效期可核对', () => {
  const a = account()
  a.time = () => now
  benefits.addPoints(a, 500, '原订单', '消费赠分', now + day)
  benefits.addPoints(a, 100, '活动', '活动赠分', 0)
  const view = mount('index', a, { tab: 'points' })
  view.filter.value = 2
  const o = { no: '新订单' }
  benefits.holdPoints(a, o, 300)
  assert.equal(view.shownBatches.value[0].free, 200)
  assert.equal(view.entries.value[0].type, '冻结')
  benefits.resolvePoints(a, o, true)
  assert.equal(view.entries.value[0].balance, '可用余额 300')
  assert.equal(view.entries.value[0].quantity, '300 分')
  a.time = () => now + day
  view.show()
  assert.equal(view.shownBatches.value.length, 0)
  assert.equal(view.entries.value[0].type, '到期')
  benefits.recover(a, 120, '活动')
  assert.equal(view.entries.value[0].balance, '待补 20')
  benefits.addPoints(a, 30, '新赠分')
  assert.equal(view.entries.value[0].offset, 20)
  assert.equal(a.points, 10)
})

test('E04 核对领光、限领、个人期限、使用范围、失权与结算选择隔离', () => {
  const a = account()
  a.time = () => now
  a.market.activities[1].stock = 1
  const view = mount('index', a, { tab: 'coupons', service: 'halfday' })
  for (const c of view.tickets.value) view.get(c)
  assert.equal(view.tickets.value[0].reason, '已达领取上限')
  assert.equal(view.tickets.value[1].reason, '已领光')
  view.get(view.tickets.value[0])
  assert.equal(a.coupons.length, 2)
  view.filter.value = 1
  assert.ok(view.tickets.value[0].period.includes(localTime(now + 7 * day)))
  assert.equal(view.tickets.value[1].reason, '不适用本次购买')
  assert.equal(a.coupons[0].held, undefined)
  a.coupons[0].held = 'O1'
  a.time = () => now + 8 * day
  view.show()
  assert.equal(view.count.value, 0)
  assert.equal(view.tickets.value[0].reason, '已占用')
  a.coupons[0].used = true
  view.filter.value = 2
  assert.deepEqual(Array.from(view.tickets.value, c => c.reason), ['已使用', '已过期'])
  view.valid.value = false
  view.a.value = account('other', a.market)
  view.get(a.market.activities[0])
  assert.equal(view.tickets.value.length, 0)
  assert.equal(view.a.value.coupons.length, 0)
})

test('E02 付款返回复用已有会员中心，跳过购买记录、券和积分，外部直达时替换当前页', () => {
  const code = readFileSync(new URL('../store/booking.js', import.meta.url), 'utf8')
  const helper = code.slice(code.indexOf('export function returnToMember'), code.indexOf('export const place'))
  const member = options => ({ route: 'pages/benefits/index', options })
  const pages = [{}, member({}), member({ records: '1' }), member({ tab: 'points' }), member({ tab: 'coupons' }), {}]
  const calls = []
  const back = runInNewContext(helper.replace('export ', '') + '\nreturnToMember', {
    getCurrentPages: () => pages, uni: { navigateBack: ({ delta }) => calls.push(delta) },
    go: (page, _, replace) => calls.push([page, replace]),
  })
  back()
  pages.splice(1, 1)
  back()
  assert.deepEqual(calls, [4, ['benefits/index', true]])
})

test('E02 付款、查款未决和拒绝关单均不能报成功，换号或迟到取消不写原单', async () => {
  const a = account()
  const create = key => purchase(a, 'fee', 1, benefits.feeQuote(a, 1), key).order
  const o = create('paying')
  const page = mount('purchase', a, { no: o.no })
  const pending = checkout(a, o, 0)
  page.cancel()
  page.submit()
  assert.equal(o.status, '待付款')
  await pending
  assert.equal(o.payment, '已付款')
  page.cancel()
  assert.ok(!page.messages.includes('已确认关单'))
  assert.equal(page.calls.length, 0)

  const b = account('new', a.market)
  const order = purchase(b, 'fee', 1, benefits.feeQuote(b, 1), 'query').order
  const detail = mount('purchase', b, { no: order.no })
  await checkout(b, order, 4)
  detail.cancel()
  const query = checkout(b, order, 2, true)
  detail.cancel()
  detail.submit()
  detail.valid.value = false
  detail.a.value = a
  await query
  detail.cancel()
  assert.equal(order.payment, '未付')
  assert.equal(order.status, '待付款')
  assert.equal(detail.calls.length, 0)
  assert.ok(!detail.messages.includes('已确认关单'))
  const fresh = mount('purchase', b, { no: order.no })
  order.started = true
  fresh.cancel()
  assert.ok(!fresh.messages.includes('已确认关单'))
  order.started = false
  fresh.cancel()
  fresh.cancel()
  assert.equal(order.status, '已取消')
  assert.equal(order.payment, '已关闭')
  assert.equal(fresh.messages.filter(x => x === '已确认关单').length, 1)
})
