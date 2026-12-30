import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { services } from '../mock/services.js'
import { createMarket } from '../mock/benefits.js'
import { now } from '../mock/booking.js'
import { localAccount } from '../utils/family.js'
import { feeQuote, mine, initBenefits } from '../utils/benefits.js'
import { minute } from '../utils/format.js'
import { quote, submit } from '../utils/booking.js'
import * as settlement from '../utils/settlement.js'

const account = () => initBenefits(localAccount('demo'), createMarket())
function booking(plan = '') {
  const a = account(), item = services[0]
  const d = {
    item, plan, key: 'one', price: 29800, patientId: 'p1', contact: '家属', phone: '10000000000',
    location: '样例', region: '上海', days: 7, start: now + 120 * minute, requested: 'chen',
  }
  const { order } = submit(a, d, quote(a, d))
  assert.ok(order)
  return { a, order }
}

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const script = s => s.replace(/^import .*$/gm, '').replace(/^export /gm, '')
const ref = value => ({value})
// 跑路由脚本及原 currentOrder。只替代生命周期、路由、身份时效与前端显示时钟。
function mount(page, a, order, style = 'C') {
  const routes = [], show = [], valid = ref(true)
  let hide, clock = Date.now(), timer
  const env = {
    ...settlement, mine, ref, user: ref(a), privatePage: () => valid,
    secondAppearance: ref(style === 'B'), thirdAppearance: ref(style === 'C'),
    computed: get => ({ get value() { return get() } }),
    Date: { now: () => clock },
    onLoad: fn => fn({no: order.no}), onShow: fn => show.push(fn), onHide: fn => { hide = fn }, onUnload() {},
    setInterval: fn => { timer = fn }, setTimeout: fn => { timer = fn },
    clearInterval() {}, clearTimeout() {}, synchronizeOrders() {},
    go: (path, args, replace) => routes.push([path, args?.no, replace, args?.card]),
    getCurrentPages: () => [], uni: { switchTab: ({url}) => routes.push([url]) }, fallback: '/pages/index/index',
  }
  const store = script(read('store/booking.js')).split('const place = reactive')[0]
  env.currentOrder = runInNewContext(store + '\ncurrentOrder', env)
  const source = script(read('pages/booking/' + page + '.vue').split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, ''))
  const fields = page === 'pay' ? 'step,pay,left,choice,simulate' : 'outcome,canRetry,retry,query,home'
  const vm = runInNewContext(source + '\n;({o,querying,queryChoice,detail,' + fields + '})', env)
  const resume = () => show.forEach(f => f())
  resume()
  return { ...vm, routes, valid, hide, resume, advance(ms) { clock += ms }, fire: () => timer() }
}

for (const style of ['A', 'B', 'C']) {
  test(style + ' 取消收银台保留预约，再入不延时，取消后查到付款仍以原单为准', async () => {
    const { a, order } = booking()
    const due = order.deadline
    const p = mount('pay', a, order, style)
    p.choice.value = 1
    await p.pay('pay')
    assert.equal(order.status, '待付款')
    assert.equal(order.result, '已取消支付')
    assert.deepEqual(p.routes[0].slice(0,3), ['booking/result',order.no,true])
    const number = order.paymentNo
    const r = mount('result', a, order, style)
    assert.equal(r.canRetry.value, true)
    r.retry()
    assert.equal(r.routes[0][1], order.no)
    const fresh = mount('pay', a, order, style)
    fresh.hide()
    fresh.advance(minute)
    fresh.resume()
    assert.ok(fresh.left.value <= 840 && fresh.left.value > 830)
    assert.equal(order.deadline, due)
    fresh.choice.value = 6
    await Promise.all([fresh.pay('pay'), fresh.pay('pay')])
    assert.equal(order.paymentNo, number)
    assert.equal(order.payment, '已付款')
    assert.equal(fresh.routes.length, 1)
    assert.equal(a.orders.length, 1)
    r.detail()
    assert.deepEqual(r.routes.at(-1).slice(0,3), ['orders/detail', order.no, true])
  })
}

test('C 未明只能查原笔，到期仍保留占用，查到成功与确认关单分开处理', async () => {
  for (const result of [1,3]) {
    const { a, order } = booking()
    const p = mount('pay', a, order)
    p.choice.value = 4
    await p.pay('pay')
    const no = order.paymentNo
    assert.ok(no)
    assert.equal(p.step.value, 'query')
    await p.pay('pay')
    const r = mount('result', a, order)
    assert.match(r.outcome.value.heading,/核实/)
    r.retry()
    assert.equal(r.routes.length, 0)
    order.deadline = Date.now() - 1
    r.resume()
    r.query()
    await new Promise(setImmediate)
    assert.equal(order.hold, 'chen')
    assert.equal(order.payment, '核实中')
    r.queryChoice.value = result
    r.query()
    r.query()
    await new Promise(setImmediate)
    assert.equal(order.paymentNo, no)
    assert.equal(order.payment, result === 1 ? '已付款' : '已关闭')
    assert.equal(r.outcome.value.heading, result === 1 ? '支付成功' : '交易已关闭')
    assert.equal(Boolean(order.hold), result === 1)
    assert.equal(r.querying.value, false)
  }
})

test('C 付款按钮与续付按钮跨截止都不启动新付款，未调起过只查关单', async () => {
  const { a, order } = booking()
  const p = mount('pay', a, order), r = mount('result', a, order)
  p.advance(16 * minute)
  r.advance(16 * minute)
  order.deadline = Date.now() - 1
  r.retry()
  assert.equal(r.routes.length, 0)
  assert.ok(r.querying.value)
  await p.pay('pay')
  assert.equal(p.step.value, 'query')
  assert.equal(p.routes.length, 0)
  await p.pay('query')
  assert.equal(order.payment, '已关闭')
  assert.equal(order.paymentNo, undefined)
})

test('C 查明未付前不重付，查明后旧查询事件也不能付钱，失败可回原单', async () => {
  const { a, order } = booking()
  await settlement.checkout(a, order, 4)
  const p = mount('pay', a, order)
  p.queryChoice.value = 2
  await p.pay('query')
  assert.equal(p.step.value, 'pay')
  await p.pay('query')
  assert.equal(order.payment, '未付')
  p.choice.value = 3
  await p.pay('pay')
  const r = mount('result', a, order)
  assert.equal(r.outcome.value.heading, '支付失败')
  assert.equal(r.canRetry.value, true)
  r.fire()
  assert.equal(r.canRetry.value, false)
  assert.equal(r.querying.value, true)
})

test('C 免现金用卡确认不走微信、不倒计时、不提前核销', async () => {
  const { a, order } = booking('heart')
  const p = mount('pay', a, order)
  assert.equal(order.amount, 0)
  assert.equal(p.step.value, 'cover')
  await p.pay('cover')
  const r = mount('result', a, order)
  assert.equal(order.paymentNo, undefined)
  assert.equal(order.deadline, 0)
  assert.equal(order.occupied, true)
  assert.ok(!order.used)
  assert.equal(r.outcome.value.heading, '权益已确认')
  assert.equal(r.querying.value, false)
  assert.equal(r.canRetry.value, false)
})

test('C 换号、失效、离页后的回执不跳转，旧页无权读写同号单', async () => {
  for (const exit of ['hide','invalid']) {
    const { a, order } = booking()
    const p = mount('pay', a, order)
    const pending = p.pay('pay')
    if (exit === 'hide') p.hide()
    else p.valid.value = false
    await pending
    assert.equal(p.routes.length, 0)
    const other = initBenefits(localAccount('other'), a.market)
    other.orders.push(order)
    const old = mount('result', other, order)
    old.detail()
    old.retry()
    old.query()
    assert.ok(!old.o.value)
    assert.equal(old.routes.length, 0)
  }
})

test('C 购卡和会费返回原业务，不走服务预约', async () => {
  for (const kind of ['fee','card']) {
    const a = account(), item = a.market.plans.find(p => p.id === 'three')
    const shown = kind === 'fee' ? feeQuote(a,1) : quote(a,{kind,item,price:item.price})
    const { order } = settlement.purchase(a, kind, kind === 'fee' ? 1 : item.id, shown, 'buy')
    const p = mount('pay', a, order)
    await p.pay('pay')
    const r = mount('result', a, order)
    r.detail()
    assert.equal(r.routes[0][0], kind === 'fee' ? 'benefits/index' : 'benefits/cards')
    if (kind === 'card') assert.equal(r.routes[0][3], order.card)
  }
})
