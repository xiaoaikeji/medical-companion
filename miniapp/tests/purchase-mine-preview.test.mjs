import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import { services } from '../mock/services.js'
import { day, localTime, money } from '../utils/format.js'
import * as benefits from '../utils/benefits.js'
import * as display from '../utils/benefit-display.js'
import { checkout, closeOrder, purchase, settle } from '../utils/settlement.js'
import { occupy, offers, quote, release } from '../utils/booking.js'
import { applyRefund, refundEvent } from '../utils/refunds.js'

const readPurchase = () => readFileSync(new URL('../pages/benefits/purchase.vue', import.meta.url), 'utf8')
const readCards = () => readFileSync(new URL('../pages/benefits/cards.vue', import.meta.url), 'utf8')
  .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
const account = (id = 'demo', m = createMarket()) => benefits.initBenefits(localAccount(id), m)
const serviceById = (id) => services.find((x) => x.id === id)

function mountPurchase({
  owner = account(),
  query = {},
  isSecond = true,
  isThird = false,
  loggedIn = true,
  fault = '',
  nickname = '',
} = {}) {
  const script = readPurchase()
    .split('<script setup>')[1]
    .split('</script>')[0]
    .replace(/^import [\s\S]*? from '[^']+'$/gm, '')
  const calls = []
  const toasts = []
  const shows = []
  const valid = { value: loggedIn }
  const a = { value: loggedIn ? owner : null }
  let load = () => {}
  let currentFault = fault
  const keys = [
    'sale', 'fee', 'item', 'secondFee', 'secondCard', 'price', 'choices',
    'cardAvailability', 'pendingCardSale', 'cardGroups', 'cardActivation',
    'issuedCard', 'giftedOut', 'feeState', 'saleBanner', 'cardAlert',
    'cardPrimaryText', 'cardPrimaryDisabled', 'issuedSummary', 'cardFooterNote',
    'trialChoice', 'trialPoints', 'trialChoices', 'trialTotal', 'trialPointReason',
    'trialFeeState', 'panel', 'choice', 'points', 'error', 'offerLabel', 'pointsLabel',
    'openOfferPanel', 'selectTrialChoice', 'toggleTrialPoints', 'confirmOfferPanel',
    'openCouponCenter', 'openCardsList', 'openMineCards', 'openIssuedOrMine',
    'openAfterSale', 'openPendingSale', 'submit', 'cancel',
  ].join(', ')

  const vm = runInNewContext(script + '\n;({' + keys + '})', {
    ...benefits,
    ...display,
    services,
    offers,
    quote,
    purchase,
    closeOrder,
    day,
    localTime,
    money,
    a,
    m: owner.market,
    demoMode: true,
    secondAppearance: { value: isSecond },
    thirdAppearance: { value: isThird },
    privatePage: () => valid,
    nickname: { value: nickname || owner.nickname },
    avatar: { value: '' },
    ref: (v) => ({ value: v }),
    computed: (fn) => ({ get value() { return fn() } }),
    onLoad: (fn) => { load = fn },
    onShow: (fn) => shows.push(fn),
    toast: (msg) => toasts.push(msg),
    go: (...args) => calls.push(args),
    consume: (name) => {
      if (currentFault !== name) return false
      currentFault = ''
      return true
    },
    refreshBenefits: () => { if (a.value) benefits.refreshAccount(a.value) },
    businessTime: () => benefits.when(owner),
    getCurrentPages: () => [{ route: 'pages/benefits/cards' }, {}],
    returnToMember: () => calls.push(['returnToMember']),
  })
  const show = () => shows.forEach((fn) => fn())
  load(query)
  show()
  return { ...vm, valid, a, owner, calls, toasts, show }
}

function mountCards({
  owner = account(),
  query = {},
  isSecond = true,
  role = '用户',
  loggedIn = true,
  otherAccount = null,
} = {}) {
  const script = readCards()
    .split('<script setup>')[1]
    .split('</script>')[0]
    .replace(/^import [\s\S]*? from '[^']+'$/gm, '')
  const calls = []
  const toasts = []
  const shows = []
  const relaunches = []
  const lab = { epoch: 1, role }
  const currentOwner = { value: loggedIn ? owner.id : '' }
  const a = { value: loggedIn ? owner : null }
  let load = () => {}
  const keys = [
    'view', 'secondCatalog', 'secondMine', 'secondPage',
    'owned', 'sales', 'ownedSummaries', 'activeCount', 'endedCount',
    'showMineFilters', 'effectiveMineFilter', 'filteredOwned', 'saleRows', 'mineTab', 'mineFilter',
    'openOwnedCard', 'openPurchaseRecord', 'openAllPlans', 'openMine', 'goHomeFresh',
  ].join(', ')

  const vm = runInNewContext(script + '\n;({' + keys + '})', {
    ...benefits,
    ...display,
    services,
    day,
    localTime,
    money,
    lab,
    owner: currentOwner,
    a,
    m: owner.market,
    demoMode: true,
    secondAppearance: { value: isSecond },
    ref: (v) => ({ value: v }),
    nextTick: (fn) => (typeof fn === 'function' ? fn() : Promise.resolve()),
    computed: (fn) => ({ get value() { return fn() } }),
    onLoad: (fn) => { load = fn },
    onShow: (fn) => shows.push(fn),
    onHide: () => {}, onUnload: () => {}, setTimeout: () => 0,
    onPageScroll: () => {},
    onShareAppMessage: () => {},
    businessTime: () => benefits.when(owner),
    refreshBenefits: () => { if (a.value) benefits.refreshAccount(a.value) },
    localAccountById: (id) => (id === owner.id ? owner : id === otherAccount?.id ? otherAccount : null),
    accountSlot: () => {},
    toast: (msg) => toasts.push(msg),
    back: () => calls.push(['back']),
    go: (...args) => calls.push(args),
    requireUser: () => {
      if (currentOwner.value) return true
      calls.push(['ucenter/login'])
      return false
    },
    getCurrentPages: () => [{ route: 'pages/ucenter/index' }, {}],
    uni: {
      getWindowInfo: () => ({ statusBarHeight: 20, windowWidth: 320 }),
      getMenuButtonBoundingClientRect: () => ({ top: 24, height: 32 }),
      reLaunch: (opts) => relaunches.push(opts),
    },
  })
  const show = () => shows.forEach((fn) => fn())
  load(query)
  show()
  return { ...vm, lab, currentOwner, a, calls, toasts, relaunches, show }
}

test('purchaseFeeState 严格区分正常未选、券抵、积分抵、券加积分、零元应付、未知金额', () => {
  const plan = { id: 'three', price: 59800, pointsEnabled: true }
  const plain = display.purchaseFeeState(null, { id: 'cash', price: 59800, off: 0, points: 0, credit: 0, amount: 59800, combine: true, max: 0 }, [], plan, 0)
  assert.equal(plain.offerSummary, '暂无可用优惠')
  assert.equal(plain.payableText, '¥598')
  assert.equal(plain.zeroDue, false)
  assert.equal(plain.unknown, false)

  const availNoSelect = display.purchaseFeeState(
    null,
    { id: 'cash', price: 59800, off: 0, points: 0, credit: 0, amount: 59800, combine: true, max: 5980 },
    [{ id: 'V1', coupon: 'V1', label: '专享券', reason: '' }],
    plan,
    1000,
  )
  assert.equal(availNoSelect.offerSummary, '未选优惠 · 1 张可用券')

  const both = display.purchaseFeeState(
    null,
    { id: 'V1', label: '陪诊3次卡专享券', price: 59800, off: 1000, points: 2000, credit: 2000, amount: 56800, combine: true, max: 5880 },
    [{ id: 'V1', coupon: 'V1', reason: '' }],
    plan,
    2000,
  )
  assert.equal(both.offerSummary, '已选套餐券与积分')
  assert.equal(both.totalDiscount, 3000)
  assert.equal(both.payableText, '¥568')

  const zero = display.purchaseFeeState(
    null,
    { id: 'VFULL', label: '全额兑换券', price: 1000, off: 1000, points: 0, credit: 0, amount: 0, combine: false, max: 0 },
    [],
    plan,
    0,
  )
  assert.equal(zero.zeroDue, true)
  assert.equal(zero.payableLabel, '权益结清')
  assert.equal(zero.payableText, '¥0')

  const unknown = display.purchaseFeeState(null, { reason: '权益已变更，请重新选择' }, [], plan, 500)
  assert.equal(unknown.unknown, true)
  assert.equal(unknown.payableText, '待核对')
  assert.equal(unknown.offerSummary, '原优惠不可用，请重选')
  assert.doesNotMatch(unknown.payableText, /¥0/)
})

test('外观 C 购卡只展示实际优惠，积分数量和抵扣金额分开，重进按原单展示', () => {
  const owner = account()
  const plan = owner.market.plans.find(p => p.id === 'three')
  plan.pointsRate = 200
  const open = query => mountPurchase({ owner, query, isSecond: false, isThird: true })
  const vm = open({ plan: plan.id })
  assert.equal(vm.offerLabel.value, '未使用优惠')
  assert.equal(vm.pointsLabel.value, '暂无可抵积分')
  benefits.addPoints(owner, 1200, 'demo')
  assert.equal(vm.offerLabel.value, '积分抵扣')
  assert.equal(vm.pointsLabel.value, '已使用 1200 分')
  benefits.claim(owner, 'pass')
  assert.equal(vm.offerLabel.value, '陪诊3次卡专享券')
  assert.equal(vm.price.value.credit, 600)
  vm.submit()
  const order = benefits.mine(owner)[0]
  assert.equal(order.amount, 59800 - 1000 - 600)
  const old = open({ no: order.no })
  assert.equal(old.price.value.amount, order.amount)
  assert.equal(old.offerLabel.value, '陪诊3次卡专享券')
})

test('E07 激活与可赠规则、快照隔离、禁会员价/普通服务券、积分与券冲突提示', () => {
  const a = account()
  a.level = { rank: 3, source: '付费升级' }
  benefits.claim(a, 'service')
  benefits.claim(a, 'pass')
  benefits.addPoints(a, 5000, '初始积分')

  // 不可赠但首次使用生效
  a.market.plans.push({
    id: 'ng-first',
    name: '专享首用卡',
    desc: '不可赠首用激活',
    price: 39800,
    unit: '2次',
    days: 90,
    firstUse: true,
    giftable: false,
    activateDays: 30,
    stock: 10,
    enabled: true,
    groups: [{ key: 'care', name: '半天陪诊', ids: ['halfday'], total: 2, minutes: 240 }],
  })
  const ngPage = mountPurchase({ owner: a, query: { plan: 'ng-first' } })
  assert.equal(ngPage.secondCard.value, true)
  assert.equal(ngPage.cardActivation.value.firstUse, true)
  assert.equal(ngPage.cardActivation.value.giftable, false)
  assert.equal(ngPage.cardActivation.value.mode, '首次核销激活')
  assert.match(ngPage.cardActivation.value.gift, /不可转赠/)

  // 陪诊3次卡：会员价不可用，普通服务券不适用，指定套餐券可用且可同用积分
  const vm = mountPurchase({ owner: a, query: { plan: 'three' } })
  assert.ok(!vm.choices.value.some((c) => c.id === 'member'))
  const serviceCoupon = vm.choices.value.find((c) => c.label === '就医服务满减券')
  assert.equal(serviceCoupon.reason, '不适用本次购买')
  const passCoupon = vm.choices.value.find((c) => c.label === '陪诊3次卡专享券')
  assert.equal(passCoupon.reason, '')
  assert.equal(passCoupon.combine, true)

  // 弹窗试算关闭不写回，确认才写回
  vm.openOfferPanel()
  const beforeChoice = vm.choice.value
  const beforePoints = vm.points.value
  vm.selectTrialChoice(vm.trialChoices.value.find((c) => c.id === 'cash'))
  vm.toggleTrialPoints()
  vm.panel.value = false
  assert.equal(vm.choice.value, beforeChoice)
  assert.equal(vm.points.value, beforePoints)

  vm.openOfferPanel()
  vm.selectTrialChoice(vm.trialChoices.value.find((c) => c.id === 'cash'))
  vm.toggleTrialPoints()
  vm.confirmOfferPanel()
  assert.equal(vm.choice.value, 'cash')
  assert.equal(vm.points.value, false)
  assert.equal(vm.feeState.value.couponOff, 0)
  assert.equal(vm.feeState.value.pointsCredit, 0)
  assert.equal(vm.feeState.value.payableText, '¥598')

  // 券不允许同用积分时明确给出冲突原因
  const conflictPlan = a.market.plans.find((p) => p.id === 'six')
  a.coupons.push({
    id: 'V-NOCOMBINE',
    name: '6次卡立减券',
    plans: ['six'],
    minimum: 0,
    off: 2000,
    combine: false,
    expires: benefits.when(a) + day,
  })
  const sixVm = mountPurchase({ owner: a, query: { plan: conflictPlan.id } })
  sixVm.openOfferPanel()
  sixVm.selectTrialChoice(sixVm.trialChoices.value.find((c) => c.id === 'V-NOCOMBINE'))
  assert.equal(sixVm.trialPointReason.value, '当前优惠券不可与积分同用')
  // 按 booking.js 规则：仅显式关闭 pointsEnabled === false（或上限/比例为 0）时提示未开放积分抵扣
  conflictPlan.pointsEnabled = false
  const closedPointsVm = mountPurchase({ owner: a, query: { plan: conflictPlan.id } })
  closedPointsVm.openOfferPanel()
  closedPointsVm.selectTrialChoice(closedPointsVm.trialChoices.value.find((c) => c.id === 'cash'))
  assert.equal(closedPointsVm.trialPointReason.value, '本套餐未开放积分抵扣')

  // 模板禁词与边界：无 −¥0、无输入表单字段、无 reference 泄露、无重复“购卡账号”
  const bTpl = readPurchase().split('<template v-else-if="secondCard && item">')[1].split('<template v-else-if="secondCard">')[0]
  assert.doesNotMatch(bTpl, /−¥0|\.reference\b|<input\b|<textarea\b|就诊医院|预约时间|陪诊员|购卡账号|组别权益/)
  assert.match(readPurchase(), /购卡无需填就医信息/)
  assert.match(readPurchase(), /暂无可用积分/)
})

test('E07 零元权益结清直发卡、防重下单、库存变化、结果未知与关单释放、旧单快照', async () => {
  const a = account()
  a.coupons.push({
    id: 'V-ZERO',
    name: '全额体验赠券',
    plans: ['trial'],
    minimum: 0,
    off: 19800,
    combine: false,
    expires: benefits.when(a) + day,
  })
  const zeroVm = mountPurchase({ owner: a, query: { plan: 'trial' } })
  assert.equal(zeroVm.feeState.value.zeroDue, true)
  assert.equal(zeroVm.cardPrimaryText.value, '确认结清发卡')
  zeroVm.submit()
  assert.equal(zeroVm.calls[0][0], 'booking/result')
  const zeroOrder = a.market.sales[0]
  assert.equal(zeroOrder.payment, '权益结清')
  assert.equal(zeroOrder.status, '已完成')
  assert.ok(zeroOrder.card)
  assert.equal(a.passes.some((c) => c.id === zeroOrder.card), true)

  // 防重下单与待付单复用 + 关单释放 + 旧单原价快照
  const b = account('buyer2')
  b.market.plans.find((p) => p.id === 'three').stock = 1
  const vm1 = mountPurchase({ owner: b, query: { plan: 'three' } })
  vm1.submit()
  assert.equal(b.market.sales.length, 1)
  const pendingOrder = b.market.sales[0]
  const origPrice = pendingOrder.price
  assert.equal(vm1.calls[0][0], 'booking/pay')

  // 另一页打开同款会识别已有待付单而非新建第二单
  const vmDup = mountPurchase({ owner: b, query: { plan: 'three' } })
  assert.equal(vmDup.pendingCardSale.value.no, pendingOrder.no)
  assert.equal(vmDup.cardPrimaryText.value, '处理待付单')
  vmDup.submit()
  assert.equal(b.market.sales.length, 1)

  // 改线上方案价格与 giftable，旧单仍保持原价与原规则快照
  const threePlan = b.market.plans.find((p) => p.id === 'three')
  threePlan.price = 88800
  threePlan.giftable = false
  const oldVm = mountPurchase({ owner: b, query: { no: pendingOrder.no } })
  assert.equal(oldVm.feeState.value.originalPrice, origPrice)
  assert.equal(oldVm.cardActivation.value.giftable, true)

  // 支付结果未知时锁库存且禁止取消
  await checkout(b, pendingOrder, 4)
  assert.equal(oldVm.saleBanner.value.title, '支付结果核实中')
  assert.equal(oldVm.cardPrimaryText.value, '查询原单')
  oldVm.cancel()
  assert.equal(pendingOrder.status, '待付款')
  assert.equal(pendingOrder.payment, '核实中')

  // 确认未付后可关单并释放库存
  await checkout(b, pendingOrder, 2, true)
  oldVm.cancel()
  assert.equal(pendingOrder.status, '已取消')
  assert.equal(pendingOrder.payment, '已关闭')
  assert.equal(oldVm.saleBanner.value.title, '订单已取消')
  assert.equal(benefits.availability(b, threePlan).stock, 1)

  // 提交失败保留选择，失权/跨账号拦截
  const other = account('stranger', b.market)
  assert.equal(mountPurchase({ owner: other, query: { no: pendingOrder.no } }).item.value, undefined)
  const failVm = mountPurchase({ owner: b, query: { plan: 'six' }, fault: '提交失败' })
  failVm.submit()
  assert.match(failVm.error.value, /暂时无法提交/)
  assert.equal(b.market.sales.length, 1)
  failVm.valid.value = false
  failVm.submit()
  assert.equal(b.market.sales.length, 1)
})

test('E08 7 种持卡状态、同款多张独立、转赠归属隔离、访客与失权拦截、A/C 与旧分支隔离', async () => {
  const a = account('demo')
  const b = account('other', a.market)
  const at = benefits.when(a)

  // 同款连续购买两张 three，各自独立卡号与打开目标
  const o1 = purchase(a, 'card', 'three', quote(a, { kind: 'card', item: a.market.plans[1], price: 59800 }), 'k1').order
  settle(a, o1)
  const o2 = purchase(a, 'card', 'three', quote(a, { kind: 'card', item: a.market.plans[1], price: 59800 }), 'k2').order
  settle(a, o2)
  assert.notEqual(o1.card, o2.card)

  const mineVm = mountCards({ owner: a, query: { tab: 'mine' }, otherAccount: b })
  assert.equal(mineVm.secondMine.value, true)
  const sameName = mineVm.ownedSummaries.value.filter((c) => c.name === '陪诊3次卡')
  assert.equal(sameName.length, 2)
  mineVm.openOwnedCard(o1.card)
  mineVm.openOwnedCard(o2.card)
  assert.deepEqual(
    JSON.parse(JSON.stringify(mineVm.calls)),
    [['benefits/cards', { card: o1.card }], ['benefits/cards', { card: o2.card }]],
  )

  // 7 种状态摘要核验
  const mk = (extra) => ({
    id: 'K9', name: '陪诊3次卡', buyer: a.id, owner: a.id, months: 6,
    groups: [{ key: 'care', name: '就医陪诊', ids: ['halfday', 'checkup'], total: 3, count: 3, held: 0, used: 0, locked: 0 }],
    ...extra,
  })
  assert.equal(display.passCardSummary(mk({ activated: at, expires: at + day }), at, a.id).state, '可使用')
  assert.equal(display.passCardSummary(mk({ activateBy: at + day }), at, a.id).state, '待激活')
  assert.equal(display.passCardSummary(mk({ gift: 'G1' }), at, a.id, [{ no: 'G1', end: at + day }]).isFrozen, true)
  assert.equal(display.passCardSummary(mk({ frozen: true }), at, a.id).state, '退款中')
  assert.equal(display.passCardSummary(mk({ activated: at - 2 * day, expires: at - day }), at, a.id).state, '已过期')
  assert.equal(display.passCardSummary(mk({ activated: at, expires: at + day, groups: [{ key: 'care', name: '就医陪诊', ids: ['halfday'], total: 3, count: 0, held: 0, used: 3, locked: 0 }] }), at, a.id).state, '暂无可用次数')
  assert.equal(display.passCardSummary(mk({ void: true }), at, a.id).state, '已作废')

  // 转赠并领取：持有人与购买人分离，原购买人标已赠出，受赠方不露出原付款记录
  const card1 = a.passes.find((c) => c.id === o1.card)
  const gRow = benefits.gift(a, card1)
  assert.equal(benefits.transfer(a, b, gRow.key, '领取'), undefined)
  mineVm.show()
  assert.equal(mineVm.owned.value.some((c) => c.id === o1.card), false)
  assert.equal(mineVm.saleRows.value.find((s) => s.no === o1.no).giftedOut, true)

  const bMine = mountCards({ owner: b, query: { tab: 'mine' }, otherAccount: a })
  const received = bMine.ownedSummaries.value.find((c) => c.id === o1.card)
  assert.equal(received.isGiftedIn, true)
  assert.equal(received.sourceLabel, '好友赠送')
  assert.equal(bMine.saleRows.value.length, 0)
  bMine.openPurchaseRecord(o1.no)
  bMine.openOwnedCard(o2.card)
  assert.equal(bMine.calls.length, 0)

  // 访客态与切身份/切账号失权拦截
  const guest = mountCards({ owner: a, loggedIn: false, query: { tab: 'mine' } })
  assert.equal(guest.owned.value.length, 0)
  assert.equal(guest.sales.value.length, 0)
  guest.openOwnedCard(o2.card)
  assert.equal(guest.calls.length, 0)

  mineVm.lab.epoch++
  assert.equal(mineVm.owned.value.length, 0)
  assert.equal(mineVm.sales.value.length, 0)
  mineVm.openOwnedCard(o2.card)
  mineVm.openPurchaseRecord(o2.no)
  assert.equal(mineVm.calls.length, 2)

  // 范围隔离与禁词
  assert.equal(mountCards({ owner: a, isSecond: false, query: { tab: 'mine' } }).secondMine.value, false)
  assert.equal(mountCards({ owner: a, isSecond: true, query: { tab: 'gift' } }).secondMine.value, false)
  assert.equal(mountCards({ owner: a, isSecond: true, query: { card: o2.card } }).secondMine.value, false)
  const mineTpl = readCards().split('<template v-if="secondMine">')[1].split('<template v-else>')[0]
  assert.doesNotMatch(mineTpl, /卡密激活|实体卡/)
})

test('真实流程①：整卡退三次卡售后冻结不重复不显0次，覆盖组合卡/部分退款/到期/驳回释放', async () => {
  const a = account('refund-user')
  const threePlan = a.market.plans.find((p) => p.id === 'three')
  const o = purchase(a, 'card', 'three', quote(a, { kind: 'card', item: threePlan, price: threePlan.price }), 'rf-3').order
  await checkout(a, o, 0)
  const card = a.passes.find((c) => c.id === o.card)
  const res = applyRefund(a, o, o, { key: 'r-whole', reason: '整卡退', exit: true })
  assert.ok(res.row)
  assert.equal(card.frozen, true)
  assert.equal(card.groups[0].locked, 3)
  assert.equal(benefits.left(card.groups[0]), 0)

  const sumFrozen = display.passCardSummary(card, benefits.when(a), a.id)
  assert.equal(sumFrozen.state, '退款中')
  assert.equal(sumFrozen.active, true)
  assert.equal(sumFrozen.groups[0].primaryText, '售后冻结 3 次')
  assert.doesNotMatch(sumFrozen.groups[0].secondaryText, /售后冻结/)
  assert.doesNotMatch(JSON.stringify(sumFrozen), /售后冻结\s*0\s*次/)

  // 未核销整卡全退在 applyRefund 时自动核准进入「处理中」，通过「核实失败」释放冻结并恢复待激活可用 3 次
  refundEvent(a, o, o, res.row.no, res.row.status === '待审核' ? '驳回' : '核实失败')
  const sumBack = display.passCardSummary(card, benefits.when(a), a.id)
  assert.equal(card.frozen, false)
  assert.equal(card.groups[0].locked, 0)
  assert.equal(sumBack.state, '待激活')
  assert.equal(sumBack.groups[0].primaryText, '可用 3 次')
  assert.doesNotMatch(sumBack.groups[0].secondaryText, /售后冻结/)

  // 组合卡部分退款（第 1 组已用 1、冻结 1、可用 1；第 2 组全数冻结 2）
  const mixPlan = a.market.plans.find((p) => p.id === 'mix')
  const om = purchase(a, 'card', 'mix', quote(a, { kind: 'card', item: mixPlan, price: mixPlan.price }), 'rf-mix').order
  await checkout(a, om, 0)
  const mc = a.passes.find((c) => c.id === om.card)
  mc.groups[0].used = 1
  mc.groups[0].count = 2
  const partRes = applyRefund(a, om, om, {
    key: 'r-part',
    reason: '部分退款',
    amount: 30000,
    shares: [{ key: 'care', n: 1 }, { key: 'report', n: 2 }],
  })
  assert.ok(partRes.row)
  const sumPart = display.passCardSummary(mc, benefits.when(a), a.id)
  assert.equal(sumPart.active, true)
  assert.equal(sumPart.groups[0].primaryText, '可用 1 次')
  assert.match(sumPart.groups[0].secondaryText, /已用 1/)
  assert.match(sumPart.groups[0].secondaryText, /售后冻结 1/)
  assert.equal(sumPart.groups[1].primaryText, '售后冻结 2 次')
  assert.doesNotMatch(sumPart.groups[1].secondaryText, /售后冻结/)
  assert.match(sumPart.statusNotice, /3 次处于售后冻结中/)

  // 组合卡核准并退款成功 -> 第 2 组标已退清
  refundEvent(a, om, om, partRes.row.no, '核准')
  refundEvent(a, om, om, partRes.row.no, '成功')
  const sumVoided = display.passCardSummary(mc, benefits.when(a), a.id)
  assert.equal(sumVoided.groups[0].primaryText, '可用 1 次')
  assert.match(sumVoided.groups[0].secondaryText, /已退 1/)
  assert.equal(sumVoided.groups[1].primaryText, '本组已退清')
  assert.doesNotMatch(sumVoided.groups[1].secondaryText, /售后冻结/)

  // 组合卡过期后余次提示已过期，无余次组提示已退清
  mc.expires = benefits.when(a) - 1000
  const sumExpired = display.passCardSummary(mc, benefits.when(a), a.id)
  assert.equal(sumExpired.active, false)
  assert.equal(sumExpired.state, '已过期')
  assert.equal(sumExpired.groups[0].primaryText, '余 1 次（已过期）')
  assert.equal(sumExpired.groups[1].primaryText, '已退清')

  // 仅剩锁定次数（未标记整卡 frozen）也归入售后冻结且 active=true
  const onlyLocked = {
    id: 'K-LOCK', name: '陪诊3次卡', buyer: a.id, owner: a.id, months: 6,
    groups: [{ key: 'care', name: '就医陪诊', ids: ['halfday'], total: 3, count: 3, held: 0, used: 0, locked: 3 }],
  }
  const sumOnlyLocked = display.passCardSummary(onlyLocked, benefits.when(a), a.id)
  assert.equal(sumOnlyLocked.state, '售后冻结')
  assert.equal(sumOnlyLocked.active, true)
  assert.equal(sumOnlyLocked.groups[0].primaryText, '售后冻结 3 次')
  assert.doesNotMatch(sumOnlyLocked.groups[0].secondaryText, /售后冻结/)
})

test('真实流程②：1次体验卡 occupy 后仍属生效中（不归已结束），筛选条消失时列表不空白', () => {
  const a = account('demo')
  const firstCard = a.passes.find((c) => c.id === 'first')
  assert.equal(firstCard.count, 1)
  const svcOrder = { no: 'S-OCC-1', status: '待付款', payment: '未付', quote: {} }
  occupy(a, svcOrder, { pass: 'first', group: '', amount: 0, points: 0 })
  assert.equal(firstCard.count, 0)
  assert.equal(firstCard.held, 1)

  const sumHeld = display.passCardSummary(firstCard, benefits.when(a), a.id)
  assert.equal(sumHeld.state, '预约占用中')
  assert.equal(sumHeld.active, true)
  assert.equal(sumHeld.groups[0].primaryText, '预约占用 1 次')
  assert.doesNotMatch(sumHeld.groups[0].secondaryText, /已占 1/)

  // 模拟筛选联动：同时有生效卡(heart, first)与已结束卡(expired)
  const expCard = {
    id: 'K-EXP', name: '已过期体验卡', buyer: a.id, owner: a.id, days: 30,
    expires: benefits.when(a) - day, count: 1, held: 0, used: 0,
  }
  a.passes.push(expCard)
  const mineVm = mountCards({ owner: a, query: { tab: 'mine' } })
  assert.equal(mineVm.showMineFilters.value, true)
  mineVm.mineFilter.value = 'ended'
  assert.equal(mineVm.filteredOwned.value.length, 1)
  assert.equal(mineVm.filteredOwned.value[0].id, 'K-EXP')

  // 移除已结束卡后 showMineFilters 变 false，effectiveMineFilter 回退 all，列表不空白
  a.passes.pop()
  mineVm.show()
  assert.equal(mineVm.showMineFilters.value, false)
  assert.equal(mineVm.effectiveMineFilter.value, 'all')
  assert.equal(mineVm.filteredOwned.value.length, mineVm.ownedSummaries.value.length)

  // 取消释放占用 -> 恢复可使用 / 可用 1 次
  release(a, svcOrder)
  const sumReleased = display.passCardSummary(firstCard, benefits.when(a), a.id)
  assert.equal(sumReleased.state, '可使用')
  assert.equal(sumReleased.active, true)
  assert.equal(sumReleased.groups[0].primaryText, '可用 1 次')

  // 核销用尽 -> 才归入已结束（active: false）
  firstCard.count = 0
  firstCard.held = 0
  firstCard.used = 1
  const sumDone = display.passCardSummary(firstCard, benefits.when(a), a.id)
  assert.equal(sumDone.state, '暂无可用次数')
  assert.equal(sumDone.active, false)
})

test('真实流程③：异常方案价与旧单金额严格区分零元并拦提交发卡，真实券抵零仍可结清', () => {
  for (const badPrice of [null, undefined, 0, -100, 198.5, NaN]) {
    const a = account('bad-' + String(badPrice))
    const plan = a.market.plans.find((p) => p.id === 'three')
    plan.price = badPrice
    const vm = mountPurchase({ owner: a, query: { plan: 'three' } })
    assert.equal(vm.feeState.value.priceInvalid, true)
    assert.equal(vm.feeState.value.unknown, true)
    assert.equal(vm.feeState.value.zeroDue, false)
    assert.equal(vm.feeState.value.originalPriceText, '价格待核对')
    assert.equal(vm.feeState.value.payableText, '金额待核对')
    assert.doesNotMatch(vm.feeState.value.payableText, /¥0|NaN/)
    assert.equal(vm.cardPrimaryDisabled.value, true)
    vm.submit()
    assert.equal(a.market.sales.length, 0)
    assert.equal(a.passes.some((c) => c.buyer === a.id && c.name === plan.name), false)
  }

  // 进入时正常，提交前价格被篡改为 null 同样拦截，不得发卡
  const mut = account('mut-price')
  const mutPlan = mut.market.plans.find((p) => p.id === 'three')
  const mutVm = mountPurchase({ owner: mut, query: { plan: 'three' } })
  assert.equal(mutVm.cardPrimaryDisabled.value, false)
  mutPlan.price = null
  mutVm.submit()
  assert.equal(mut.market.sales.length, 0)
  assert.equal(mutVm.feeState.value.priceInvalid, true)

  // 旧单 amount 异常：E07 与 E08 购卡记录均显示“金额待核对”，待付异常旧单拦支付
  const h = account('bad-sale')
  for (const [idx, badAmt] of [null, undefined, -1, 12.5].entries()) {
    const no = 'T-BAD-' + idx
    h.market.sales.push({
      kind: 'card',
      owner: h.id,
      no,
      name: '陪诊3次卡',
      price: 59800,
      amount: badAmt,
      status: '待付款',
      payment: '未付',
      item: JSON.parse(JSON.stringify(h.market.plans.find((p) => p.id === 'three'))),
      quote: { price: 59800, off: 0, points: 0, credit: 0, amount: badAmt },
    })
    const sv = mountPurchase({ owner: h, query: { no } })
    assert.equal(sv.feeState.value.amountInvalid, true)
    assert.equal(sv.feeState.value.payableText, '金额待核对')
    assert.doesNotMatch(sv.feeState.value.payableText, /¥0|NaN/)
    assert.equal(sv.cardPrimaryDisabled.value, true)
    sv.submit()
    assert.equal(sv.calls.length, 0)
  }
  const mineVm = mountCards({ owner: h, query: { tab: 'mine' } })
  assert.equal(mineVm.saleRows.value.length, 4)
  assert.ok(mineVm.saleRows.value.every((r) => r.amountInvalid && r.amountText === '金额待核对'))
  assert.ok(mineVm.saleRows.value.every((r) => !/¥0|NaN/.test(r.amountText)))

  // 真实指定券抵至 0 仍按原规则结清发卡
  const z = account('real-zero')
  z.coupons.push({
    id: 'V-EXACT-ZERO',
    name: '体验卡全额指定券',
    plans: ['trial'],
    minimum: 0,
    off: 19800,
    combine: false,
    expires: benefits.when(z) + day,
  })
  const zVm = mountPurchase({ owner: z, query: { plan: 'trial' } })
  assert.equal(zVm.feeState.value.priceInvalid, false)
  assert.equal(zVm.feeState.value.zeroDue, true)
  assert.equal(zVm.feeState.value.payableText, '¥0')
  zVm.submit()
  assert.equal(z.market.sales[0].payment, '权益结清')
  assert.equal(z.market.sales[0].status, '已完成')
  assert.ok(z.passes.some((c) => c.id === z.market.sales[0].card))
})
