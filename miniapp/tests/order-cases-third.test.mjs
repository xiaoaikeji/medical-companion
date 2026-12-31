import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import * as benefits from '../utils/benefits.js'
import * as refunds from '../utils/refunds.js'
import * as reviews from '../utils/reviews.js'

const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })

// 执行原页面 setup 和模型。手动刷新侦听器，路由和账号状态仅作本地替身。
function mount(page, { theme = 'C', staff = false, list = false } = {}) {
  const account = benefits.initBenefits(localAccount('demo'), createMarket())
  const order = {
    owner: account.id, no: 'ORIGINAL', name: '陪诊', payment: '已付款', amount: 29800, quote: {},
    started: Date.now() - 3600000, status: '已完成', completedAt: Date.now(), finishedBy: 'li', version: 1,
    segments: [{ no: 'FIRST', minutes: 30, amount: 3600, started: true, quote: {} },
      { no: 'UNPAID', status: '未付已关闭' }, { no: 'CHECK', status: '款项待客服核实' }],
  }
  account.orders.push(order)
  account.team = [{ id: 'li', user: 'worker', status: '已通过', bound: true }]
  const user = ref(staff ? localAccount('worker') : account)
  const lab = { role: staff ? '服务人员' : '用户', epoch: 1 }
  const source = readFileSync(new URL('../pages/orders/' + page + '.vue', import.meta.url), 'utf8')
    .split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
  let load, fail = false
  const effects = []
  function watch(deps, fn) {
    const read = () => [deps].flat().map(d => typeof d === 'function' ? d() : d.value)
    let prior = read()
    effects.push(() => {
      const next = read()
      const changed = next.some((v, i) => v !== prior[i])
      prior = next
      if (changed) fn(...next)
    })
  }
  const keys = {
    after: 'start,send,index,x,bills,billLabel,netCap,sum,reason,panel,error,pass,can,event,history',
    review: 'model,begin,submit,simulate,edit,current,can,list,open,proof,send',
    complaint: 'type,text,images,send,error,withdraw,change,pending,more',
  }
  const screen = runInNewContext(source + '\n;({ third, o, ' + keys[page] + ' })', {
    ...benefits, ...refunds, ...reviews, ref, computed, watch, third: ref(theme === 'C'), reactive: value => value,
    onLoad: fn => { load = fn }, a: user, user, lab, allowed: ref(true), active: ref(true), owner: ref(!staff),
    currentOrder: () => ({ order: computed(() => lab.epoch === 1 ? order : undefined) }),
    records: () => [{ account, order }], thirdAppearance: ref(theme === 'C'), secondAppearance: ref(theme === 'B'),
    consume: () => { const result = fail; fail = false; return result }, toast() {}, demoMode: true,
  })
  load?.({ no: list ? '' : order.no })
  return { ...screen, order, account, refresh: () => effects.forEach(effect => effect()),
    failNext: () => { fail = true }, leave: () => { lab.epoch++; user.value = localAccount('other') } }
}

test('C 售后按原笔筛选加时，切换、额度变化和换号使旧弹层失效', () => {
  const p = mount('after')
  assert.equal(p.third.value, true)
  assert.equal(p.bills.value.length, 2)
  p.order.segments.unshift({ no: 'CLOSED', status: '未付已关闭' })
  assert.equal(p.billLabel(1), '加时 2 · 30 分钟')
  p.start()
  p.reason.value = '原服务'
  p.index.value = 1
  p.refresh()
  p.send()
  assert.equal(p.panel.value, false)
  assert.equal(p.x.value.refunds, undefined)
  assert.match(p.billLabel(1), /30 分钟/)
  p.start()
  p.x.value.refunded = 300
  p.refresh()
  assert.equal(p.netCap.value, 3300)
  assert.equal(p.panel.value, false)
  p.start()
  p.reason.value = '加时'
  p.leave()
  p.refresh()
  p.send()
  assert.equal(p.panel.value, false)
  assert.equal(p.order.segments.find(s => s.no === 'FIRST').refunds, undefined)
})

test('C 提交时即使侦听器尚未刷新，也拦住已变动的可退额度', () => {
  const p = mount('after')
  p.start()
  p.reason.value = '核对原服务'
  p.sum.value = '10'
  p.order.refunded = 500
  p.send()
  assert.equal(p.history.value.length, 0)
  assert.equal(p.panel.value, false)
  assert.equal(p.netCap.value, 29300)
})

test('C 加时部分退款保留失败输入，核实原笔、渠道结果与补记均只算一次', () => {
  const p = mount('after')
  p.index.value = 1
  p.refresh()
  p.start()
  p.sum.value = '12.34'
  p.reason.value = '请核对时长'
  p.failNext()
  p.send()
  assert.equal(p.panel.value, true)
  assert.equal(p.sum.value, '12.34')
  p.send()
  p.send()
  const r = p.history.value[0]
  assert.equal(p.history.value.length, 1)
  assert.equal(r.payment, 'FIRST')
  assert.equal(r.requested, 1234)
  assert.equal(p.netCap.value, 2366)
  p.event(r, 0)
  p.event(r, 1)
  assert.equal(r.status, '结果未知')
  assert.equal(refunds.held(p.x.value), 1234)
  p.event(r, 3)
  assert.equal(r.status, '待补记')
  p.event(r, 4)
  p.event(r, 4)
  assert.equal(r.status, '退款成功')
  assert.equal(p.netCap.value, 2366)
  assert.equal(refunds.held(p.x.value), 0)
  assert.equal(p.order.refunds, undefined)
})

test('C 从原单申请退次，核准只返原卡一次', () => {
  const p = mount('after')
  const pass = { id: 'card', key: 'visit', count: 0, total: 1, used: 1 }
  p.account.passes.push(pass)
  Object.assign(p.order, { payment: '权益结清', used: true, amount: 0, quote: { pass: pass.id, group: pass.key } })
  p.refresh()
  assert.equal(p.pass.value, pass.id)
  p.start()
  p.reason.value = '退还原卡次数'
  p.send()
  const r = p.history.value[0]
  p.event(r, 0)
  p.event(r, 0)
  assert.equal(r.status, '权益已退')
  assert.equal(pass.count, 1)
  assert.equal(p.can.value, false)
})

test('C 下单人评价按当前版本展示，拒绝旧版检测、失权修改及重复发布', () => {
  const p = mount('review')
  const moderate = (value, version) => p.simulate({ detail: { value }, currentTarget: { dataset: { version } } })
  assert.equal(p.third.value, true)
  Object.assign(p.model, { stars: 4, text: '请继续保持' })
  p.submit()
  p.submit()
  assert.equal(p.current.value.version, 1)
  moderate(3, 1)
  assert.equal(p.current.value.state, '需修改')
  assert.equal(p.edit.value, true)
  p.model.text = '时间安排合理'
  p.submit()
  moderate(1, 1)
  assert.equal(p.current.value.state, '检测中')
  moderate(1, 2)
  assert.equal(p.current.value.state, '已公开')
  moderate(5, 2)
  assert.equal(p.can.value, false)
  moderate(6, 2)
  p.begin()
  p.leave()
  p.submit()
  assert.equal(p.current.value, undefined)
  assert.equal(p.order.rating.version, 2)
})

test('人员端共用评价和申诉仍走原入口，A/B 与会费售后不套用 C 服务单', () => {
  for (const page of ['after', 'complaint', 'review']) {
    for (const theme of ['A', 'B']) assert.equal(mount(page, { theme }).third.value, false)
  }
  const fee = mount('after')
  fee.order.kind = 'fee'
  assert.equal(fee.third.value, false)
  const p = mount('review', { staff: true })
  assert.equal(p.third.value, false)
  p.model.stars = 4
  p.submit()
  assert.equal(p.order.reverse.stars, 4)
  assert.equal(p.order.rating, undefined)
  const desk = mount('review', { staff: true, list: true })
  assert.equal(desk.third.value, false)
  reviews.rate(desk.account, desk.order, desk.account, { stars: 3 })
  desk.open(desk.list.value[0])
  desk.proof.text = '核对原记录'
  desk.send()
  assert.equal(desk.order.appeal.status, '待核实')
})

test('C 投诉失败保留输入，答复、结案与撤回按原编号隔离', () => {
  const p = mount('complaint')
  p.type.value = '服务过程'
  p.text.value = '请复核'
  p.failNext()
  p.send()
  assert.equal(p.text.value, '请复核')
  p.send()
  p.send()
  assert.equal(p.order.complaints.length, 1)
  const first = p.order.complaints[0]
  p.change(first.no, '响应')
  p.withdraw.value = first.no
  p.refresh()
  assert.equal(p.pending.value, first)
  reviews.complaintEvent(p.account, p.order, first.no, '结案')
  p.refresh()
  assert.equal(p.withdraw.value, '')
  first.key = 'older'
  p.more.value = true
  p.text.value = '新问题'
  p.type.value = '其他'
  p.send()
  const next = p.order.complaints[0]
  p.withdraw.value = next.no
  p.refresh()
  p.change(first.no, '撤销')
  assert.equal(next.status, '待响应')
  p.change(next.no, '撤销')
  assert.equal(next.status, '已撤销')
  assert.equal(first.status, '已结案')
  assert.equal(first.replies.length, 2)
  p.leave()
  p.more.value = true
  p.send()
  assert.equal(p.o.value, undefined)
  assert.equal(p.order.complaints.length, 2)
})

test('C 人员评价、购卡与会员售后沿用统一页头，业务仍按角色和原交易分开', () => {
  for (const page of ['review', 'after']) {
    const template = readFileSync(new URL('../pages/orders/' + page + '.vue', import.meta.url), 'utf8')
      .split('<template>')[1]
    assert.match(template, /'case-third': thirdAppearance/)
    assert.match(template, /:inverse="!secondAppearance && !thirdAppearance"/)
  }
  for (const kind of ['card', 'fee']) {
    const p = mount('after')
    p.order.kind = kind
    p.order.segments = []
    Object.assign(p.order, { refunds: [{ amount: 1234, requested: 1234, status: '待审核' }] })
    assert.equal(p.third.value, false)
    assert.equal(p.netCap.value, 29800 - 1234)
    assert.equal(p.history.value[0].amount, 1234)
  }
  const desk = mount('review', { staff: true, list: true })
  reviews.rate(desk.account, desk.order, desk.account, { stars: 4 })
  desk.open(desk.list.value[0])
  desk.proof.text = '切换账号前的申诉'
  desk.leave()
  desk.send()
  assert.equal(desk.list.value.length, 0)
  assert.equal(desk.order.appeal, undefined)
})
