import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount } from '../utils/family.js'
import { createMarket } from '../mock/benefits.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { day, localTime, minute, money } from '../utils/format.js'
import * as benefits from '../utils/benefits.js'
import * as display from '../utils/benefit-display.js'
import {
  applyBookingPlace,
  available,
  changeBookingRegion,
  checkSlot,
  confirmPlan,
  draftIssues,
  needsEmergency,
  offers,
  pickPatient,
  previewPlan,
  quote,
  submit,
  windowFor,
} from '../utils/booking.js'
import { createTeam } from '../utils/schedule.js'
import { accept, checkout, dispatch, purchase, settle } from '../utils/settlement.js'
import { arrive, cancel, startService } from '../utils/fulfillment.js'
import { applyRefund, refundEvent } from '../utils/refunds.js'

const readCards = () => readFileSync(new URL('../pages/benefits/cards.vue', import.meta.url), 'utf8')
  .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
const readBooking = () => readFileSync(new URL('../pages/booking/index.vue', import.meta.url), 'utf8')
const account = (id = 'demo', m = createMarket()) => benefits.initBenefits(localAccount(id), m)
const serviceById = (id) => services.find((x) => x.id === id) || null

function buyAndSettle(a, planId, key) {
  const plan = a.market.plans.find((p) => p.id === planId)
  const res = purchase(a, 'card', planId, quote(a, { kind: 'card', item: plan, price: plan.price }), key)
  assert.ok(res.order, res.error)
  settle(a, res.order)
  return { order: res.order, card: a.passes.find((c) => c.id === res.order.card) }
}

function mountCards({
  owner = account(),
  query = {},
  isSecond = true,
  role = '用户',
  loggedIn = true,
  otherAccount = null,
  liveCatalog = { items: services },
  liveCatalogError = false,
} = {}) {
  const script = readCards()
    .split('<script setup>')[1]
    .split('</script>')[0]
    .replace(/^import [\s\S]*? from '[^']+'$/gm, '')
  const calls = []
  const toasts = []
  let share
  const shows = []
  const backs = []
  const lab = { epoch: 1, role }
  const currentOwner = { value: loggedIn ? owner.id : '' }
  const a = { value: loggedIn ? owner : null }
  const catalog = { value: liveCatalog }
  const catalogError = { value: liveCatalogError }
  let load = () => {}
  const keys = [
    'view', 'secondCatalog', 'secondMine', 'secondCardDetail', 'secondPage',
    'owned', 'card', 'round', 'cardDetail', 'activeGiftRound', 'isOriginalBuyer',
    'cardSale', 'canGiftCard', 'cardSalePendingRefund', 'sales', 'ownedSummaries',
    'panel', 'result', 'at', 'start', 'respond', 'openCardReceipt', 'openCardAfterSale',
    'book', 'openOwnedCard', 'openMine', 'localReceive', 'giftNo', 'secondGift', 'giftChoices',
    'giftSource', 'giftFace', 'giftTitle', 'giftStatus', 'giftError', 'giftHint', 'giftEnd',
    'selectGift', 'viewRound', 'myRounds', 'showGiftPanel', 'shareKey', 'closePanel', 'requestLogin',
  ].join(', ')

  const vm = runInNewContext(script + '\n;({' + keys + '})', {
    ...benefits,
    ...display,
    services,
    catalog,
    catalogError,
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
    onShareAppMessage: fn => { share = fn },
    businessTime: () => benefits.when(owner),
    refreshBenefits: () => { if (a.value) benefits.refreshAccount(a.value) },
    localAccountById: (id) => (id === owner.id ? owner : id === otherAccount?.id ? otherAccount : null),
    accountSlot: (...args) => calls.push(['accountSlot', ...args]),
    toast: (msg) => toasts.push(msg),
    back: () => backs.push('back'),
    go: (...args) => calls.push(args),
    requireUser: () => {
      if (currentOwner.value) return true
      calls.push(['ucenter/login'])
      return false
    },
    getCurrentPages: () => [{ route: 'pages/benefits/cards', options: { tab: 'mine' } }, {}],
    uni: {
      getWindowInfo: () => ({ statusBarHeight: 20, windowWidth: 320 }),
      getMenuButtonBoundingClientRect: () => ({ top: 24, height: 32 }),
      navigateBack: () => backs.push('back'),
      reLaunch: (opts) => calls.push(['reLaunch', opts]),
    },
  })
  const show = () => shows.forEach((fn) => fn())
  load(query)
  show()
  return { ...vm, share, lab, currentOwner, a, catalog, catalogError, calls, toasts, backs, show }
}

function mountBooking(owner, query, catalogItems = services) {
  const script = readBooking()
    .split('<script setup>')[1]
    .split('</script>')[0]
    .replace(/^import [\s\S]*? from '[^']+'$/gm, '')
  const ref = (value) => ({ value })
  const calls = []
  const toasts = []
  const team = createTeam()
  owner.team = team
  const page = runInNewContext(
    script + '\n;({ d, total, selectedPass, planDisplay, message, openPlans, choosePlan, savePlan, closePanel, trial, panel, send, reviewed })',
    {
      ...benefits,
      ...display,
      ref,
      reactive: (value) => value,
      computed: (read) => ({ get value() { return read() } }),
      onLoad: (load) => load(query),
      onShow: () => {},
      onUnload: () => {},
      watch: () => {},
      privatePage: () => ref(true),
      secondAppearance: ref(true),
      user: ref(owner),
      region: ref('上海'),
      regions: ref(['上海', '北京']),
      businessTime: () => benefits.when(owner),
      catalog: ref({ items: catalogItems, days: 7 }),
      bookingTeam: ref(team),
      selectableWorkers: () => [],
      refreshAccount: () => {},
      selection: {},
      place: {},
      pickPatient,
      changeBookingRegion,
      applyBookingPlace,
      checkSlot,
      windowFor,
      available,
      draftIssues,
      needsEmergency,
      previewPlan,
      confirmPlan,
      quote,
      offers,
      submit,
      day,
      minute,
      localTime,
      money,
      needsMobile: ref(false),
      binding: ref(false),
      toast: (msg) => toasts.push(msg),
      back: () => calls.push(['back']),
      go: (...args) => calls.push(args),
      setTimeout: (fn) => fn(),
    },
  )
  return { ...page, calls, toasts }
}

test('passCardDetail 与 passCardSummary 同源：覆盖全状态、voided/locked/held 不二次减且不显冻结0次', async () => {
  const a = account('all-states')
  const at = benefits.when(a)

  // 1) 未激活有截止（陪诊3次卡）
  const { card: threeCard, order: threeOrder } = buyAndSettle(a, 'three', 's-three')
  const dWaiting = display.passCardDetail(threeCard, at, a.id, a.market.gifts, serviceById)
  assert.equal(dWaiting.state, '待激活')
  assert.equal(dWaiting.bookable, true)
  assert.deepEqual(dWaiting.periodParts, ['首次核销起 6 个月', localTime(threeCard.activateBy) + ' 前激活'])
  assert.match(dWaiting.activationHint, /预约占用不激活/)
  assert.equal(dWaiting.groups[0].shared, true)
  assert.equal(dWaiting.groups[0].scopeTag, '2项共用')
  assert.deepEqual(
    dWaiting.groups[0].metrics.map((m) => [m.label, m.value]),
    [['可用', 3], ['已占', 0], ['已用', 0]],
  )
  assert.doesNotMatch(JSON.stringify(dWaiting), /售后冻结/)

  // E08 periodParts 语义分段校验（待激活有截止拆 2 段）
  const sWaiting = display.passCardSummary(threeCard, at, a.id, a.market.gifts, serviceById)
  assert.deepEqual(sWaiting.periodParts, ['首用起 6 个月', localTime(threeCard.activateBy) + ' 前激活'])

  // 2) 未限激活期
  const noLimit = {
    id: 'K-NOLIMIT', name: '无期限首用卡', buyer: a.id, owner: a.id, months: 6, firstUse: true,
    groups: [{ key: 'care', name: '半天陪诊', ids: ['halfday'], total: 2, count: 2, held: 0, used: 0, locked: 0, minutes: 240 }],
  }
  const dNoLimit = display.passCardDetail(noLimit, at, a.id, [], serviceById)
  assert.deepEqual(dNoLimit.periodParts, ['首次核销起 6 个月', '不限激活期'])
  const sNoLimit = display.passCardSummary(noLimit, at, a.id, [], serviceById)
  assert.deepEqual(sNoLimit.periodParts, ['首用起 6 个月', '不限激活期'])

  // 3) 整卡退款冻结 -> 核实失败释放恢复
  const rf = applyRefund(a, threeOrder, threeOrder, { key: 'r-whole', reason: '整卡退出', exit: true })
  assert.ok(rf.row)
  const dRefund = display.passCardDetail(threeCard, at, a.id, a.market.gifts, serviceById)
  assert.equal(dRefund.state, '退款中')
  assert.equal(dRefund.active, true)
  assert.equal(dRefund.bookable, false)
  assert.deepEqual(
    dRefund.groups[0].metrics.map((m) => [m.label, m.value]),
    [['可用', 0], ['已占', 0], ['已用', 0], ['售后冻结', 3]],
  )
  assert.ok(dRefund.groups[0].items.every((it) => !it.bookable && it.actionText === '售后冻结'))
  assert.doesNotMatch(JSON.stringify(dRefund), /售后冻结.{0,6}0/)
  refundEvent(a, threeOrder, threeOrder, rf.row.no, rf.row.status === '待审核' ? '驳回' : '核实失败')
  const dRecovered = display.passCardDetail(threeCard, at, a.id, a.market.gifts, serviceById)
  assert.equal(dRecovered.state, '待激活')
  assert.equal(dRecovered.groups[0].available, 3)

  // 4) 组合卡：两组独立计次，部分冻结 + 已占 + 已用 + 已退（voided 与 revoked 兼容）
  const { card: mixCard, order: mixOrder } = buyAndSettle(a, 'mix', 's-mix')
  mixCard.groups[0].count = 1 // 3 total - 1 held - 1 used = 1
  mixCard.groups[0].held = 1
  mixCard.groups[0].used = 1
  mixCard.groups[1].count = 1 // 2 total - 1 voided = 1
  mixCard.groups[1].voided = 1
  const part = applyRefund(a, mixOrder, mixOrder, {
    key: 'r-part',
    reason: '退代取',
    amount: 9000,
    shares: [{ key: 'report', n: 1 }],
  })
  assert.ok(part.row)
  const dMix = display.passCardDetail(mixCard, at, a.id, [], serviceById)
  assert.equal(dMix.multi, true)
  assert.equal(dMix.groups[0].scopeTag, '独立计次')
  assert.deepEqual(
    dMix.groups[0].metrics.map((m) => [m.label, m.value]),
    [['可用', 1], ['已占', 1], ['已用', 1]],
  )
  assert.equal(dMix.groups[0].items[0].bookable, true)
  assert.deepEqual(
    dMix.groups[1].metrics.map((m) => [m.label, m.value]),
    [['可用', 0], ['已占', 0], ['已用', 0], ['售后冻结', 1], ['已退', 1]],
  )
  assert.equal(dMix.groups[1].items[0].bookable, false)
  assert.equal(dMix.groups[1].items[0].actionText, '售后冻结')

  // revoked 旧字段同样被识别为已退
  const revokedCard = {
    id: 'K-REV', name: '旧字段卡', buyer: a.id, owner: a.id, expires: at + day,
    groups: [{ key: 'g', name: '陪诊', ids: ['halfday'], total: 2, count: 1, held: 0, used: 0, locked: 0, revoked: 1, minutes: 240 }],
  }
  const dRev = display.passCardDetail(revokedCard, at, a.id, [], serviceById)
  assert.deepEqual(
    dRev.groups[0].metrics.map((m) => [m.label, m.value]),
    [['可用', 1], ['已占', 0], ['已用', 0], ['已退', 1]],
  )

  // 5) 已作废卡即使脏数据 count>0 也不显示可用次数，periodParts 为 1 段
  const voidCard = {
    id: 'K-VOID', name: '已作废卡', buyer: a.id, owner: a.id, void: true, expires: at + day,
    groups: [{ key: 'g', name: '陪诊', ids: ['halfday'], total: 2, count: 2, held: 0, used: 0, locked: 0, voided: 2 }],
  }
  const dVoid = display.passCardDetail(voidCard, at, a.id, [], serviceById)
  assert.equal(dVoid.state, '已作废')
  assert.equal(dVoid.totalAvailable, 0)
  assert.equal(dVoid.groups[0].available, 0)
  assert.deepEqual(dVoid.periodParts, ['本卡已作废'])
  assert.equal(dVoid.groups[0].items[0].bookable, false)
  assert.equal(dVoid.groups[0].items[0].actionText, '已作废')
  assert.equal(display.passCardSummary(voidCard, at, a.id).periodParts[0], '本卡已作废')

  // 6) 1 次卡被预约占用 -> 预约占用中，active=true，绝不标已结束
  const oneCard = {
    id: 'K-ONE', name: '体验单次卡', buyer: a.id, owner: a.id, expires: at + 2 * day,
    group: '体验组', ids: ['halfday'], count: 0, held: 1, used: 0, minutes: 120,
  }
  const dOne = display.passCardDetail(oneCard, at, a.id, [], serviceById)
  assert.equal(dOne.state, '预约占用中')
  assert.equal(dOne.active, true)
  assert.equal(dOne.bookable, false)
  assert.match(dOne.statusNotice, /服务开始前取消可释放恢复/)
  assert.equal(dOne.groups[0].items[0].bookable, false)
  assert.equal(dOne.groups[0].items[0].actionText, '预约占用中')

  // 7) 过期（使用过期与激活过期）
  const expCard = {
    id: 'K-EXP', name: '过期卡', buyer: a.id, owner: a.id, expires: at - minute,
    groups: [{ key: 'g', name: '陪诊', ids: ['halfday'], total: 2, count: 1, held: 0, used: 1 }],
  }
  const dExp = display.passCardDetail(expCard, at, a.id, [], serviceById)
  assert.equal(dExp.state, '已过期')
  assert.equal(dExp.active, false)
  assert.equal(dExp.groups[0].metrics[0].label, '已过期余次')
  assert.equal(dExp.groups[0].items[0].actionText, '已过期')
  assert.equal(display.passCardSummary(expCard, at, a.id).periodParts.length, 1)

  const expActCard = {
    id: 'K-EXP-ACT', name: '超激活期卡', buyer: a.id, owner: a.id, months: 6, activateBy: at - minute,
    groups: [{ key: 'g', name: '陪诊', ids: ['halfday'], total: 2, count: 2, held: 0, used: 0 }],
  }
  const dExpAct = display.passCardDetail(expActCard, at, a.id, [], serviceById)
  assert.equal(dExpAct.state, '已过期')
  assert.deepEqual(dExpAct.periodParts, ['已超激活期限', localTime(expActCard.activateBy)])
})

test('错误/不存在服务绝不当体验陪诊且禁跳；仅停售旧卡仍可兑换', () => {
  const a = account('svc-guard')
  const at = benefits.when(a)
  const badCard = {
    id: 'K-BADSVC', name: '异常项目卡', buyer: a.id, owner: a.id, expires: at + day,
    groups: [{ key: 'bad', name: '未知组', ids: ['non-existent-svc', 'halfday'], total: 2, count: 2, held: 0, used: 0, minutes: 120 }],
  }
  a.passes.unshift(badCard)

  const stoppedCatalog = {
    items: [
      { ...services[0], stopped: true },
      { ...services[4], offSale: true, stopped: false },
    ],
  }
  const vm = mountCards({ owner: a, query: { card: 'K-BADSVC' }, liveCatalog: stoppedCatalog })
  const items = vm.cardDetail.value.groups[0].items
  assert.equal(items[0].valid, false)
  assert.equal(items[0].name, '未匹配服务')
  assert.doesNotMatch(JSON.stringify(items[0]), /体验陪诊/)
  assert.equal(items[0].bookable, false)
  assert.equal(items[0].actionText, '项目异常')
  assert.equal(items[1].stopped, true)
  assert.equal(items[1].bookable, false)
  assert.equal(items[1].actionText, '停止履约')

  vm.book(badCard.groups[0], 'non-existent-svc')
  vm.book(badCard.groups[0], 'halfday')
  assert.equal(vm.calls.length, 0)

  // offSale 仅停售未停履约 -> 仍允许旧卡兑换进入 C01
  const { card: offSaleCard } = buyAndSettle(a, 'three', 'k-off')
  const vmOff = mountCards({ owner: a, query: { card: offSaleCard.id }, liveCatalog: stoppedCatalog })
  const checkupItem = vmOff.cardDetail.value.groups[0].items.find((x) => x.id === 'checkup')
  assert.equal(checkupItem.offSale, true)
  assert.equal(checkupItem.bookable, true)
  assert.match(checkupItem.note, /已停售 · 本卡仍可兑换/)
  vmOff.book(offSaleCard.groups[0], 'checkup')
  assert.deepEqual(
    JSON.parse(JSON.stringify(vmOff.calls[0])),
    ['booking/index', { id: 'checkup', pass: offSaleCard.id, group: 'care' }],
  )
})

test('权限与归属隔离：同款两张独立、赠送冻结与撤回、受赠隔离、转出与切号/切身份拦截', () => {
  const buyer = account('demo')
  const receiver = account('other', buyer.market)
  const { order: o1, card: c1 } = buyAndSettle(buyer, 'three', 'dup-1')
  const { order: o2, card: c2 } = buyAndSettle(buyer, 'three', 'dup-2')
  assert.notEqual(c1.id, c2.id)

  const v1 = mountCards({ owner: buyer, query: { card: c1.id }, otherAccount: receiver })
  const v2 = mountCards({ owner: buyer, query: { card: c2.id }, otherAccount: receiver })
  assert.equal(v1.cardSale.value.no, o1.no)
  assert.equal(v2.cardSale.value.no, o2.no)
  assert.equal(v1.isOriginalBuyer.value, true)
  assert.equal(v1.canGiftCard.value, true)

  // 原购买人打开原购卡单与售后入口
  v1.openCardReceipt()
  v1.openCardAfterSale()
  assert.deepEqual(JSON.parse(JSON.stringify(v1.calls)), [
    ['benefits/purchase', { no: o1.no }],
    ['orders/after', { no: o1.no }],
  ])

  // 发起赠送 -> 冻结、禁止预约与重复赠送
  v1.calls.length = 0
  v1.start()
  assert.ok(c1.gift)
  assert.equal(v1.cardDetail.value.state, '赠送中')
  assert.equal(v1.canGiftCard.value, false)
  assert.ok(v1.activeGiftRound.value)
  v1.book(c1.groups[0], 'halfday')
  assert.equal(v1.calls.length, 0)

  // 撤回 -> 恢复可约可赠
  v1.respond('撤回')
  assert.equal(c1.gift, '')
  assert.equal(v1.cardDetail.value.state, '待激活')
  assert.equal(v1.canGiftCard.value, true)

  // 重新赠送并由 receiver 领取
  const originalActivateBy = c1.activateBy
  v1.start()
  const key = v1.activeGiftRound.value.key
  assert.equal(benefits.transfer(buyer, receiver, key, '领取'), undefined)

  // 原购买人刷新或直访旧链接 -> 无权查看，不能串看
  v1.show()
  assert.equal(v1.card.value, undefined)
  assert.equal(v1.cardDetail.value, null)
  v1.openCardReceipt()
  v1.openCardAfterSale()
  v1.book(c1.groups[0], 'halfday')
  assert.equal(v1.calls.length, 0)

  // 受赠人视角：标好友赠送、激活截止未重置、无原购卡单/售后/转赠，但可正常预约
  const vr = mountCards({ owner: receiver, query: { card: c1.id }, otherAccount: buyer })
  assert.equal(vr.cardDetail.value.sourceLabel, '好友赠送')
  assert.equal(vr.cardDetail.value.isGiftedIn, true)
  assert.equal(c1.activateBy, originalActivateBy)
  assert.equal(vr.isOriginalBuyer.value, false)
  assert.equal(vr.cardSale.value, null)
  assert.equal(vr.canGiftCard.value, false)
  assert.match(vr.cardDetail.value.activationHint, /受赠不重置激活期/)
  vr.openCardReceipt()
  vr.openCardAfterSale()
  assert.equal(vr.calls.length, 0)
  vr.book(c1.groups[0], 'checkup')
  assert.deepEqual(
    JSON.parse(JSON.stringify(vr.calls[0])),
    ['booking/index', { id: 'checkup', pass: c1.id, group: 'care' }],
  )

  // 切身份 / 切账号 / 访客态拦截
  vr.lab.role = '服务人员'
  vr.calls.length = 0
  vr.book(c1.groups[0], 'halfday')
  vr.start()
  assert.equal(vr.calls.length, 0)

  const guest = mountCards({ owner: buyer, loggedIn: false, query: { card: c2.id } })
  assert.equal(guest.card.value, undefined)
  assert.equal(guest.cardDetail.value, null)
  guest.book(c2.groups[0], 'halfday')
  assert.equal(guest.calls.length, 0)

  // 页面重显刷新（onShow）同步最新业务时间与权益
  v2.show()
  assert.equal(v2.cardDetail.value.state, '待激活')
})

test('E09 -> C01 精确锁定指定卡与组，不被更早到期卡偷换；未选卡仍推荐最早到期；点击与占次不激活，验证开始才核销', () => {
  const a = account('demo')
  // 模拟 local.js attach() 对 demoPasses 中体验卡的归一化（ids: ['halfday']）
  const firstDemo = a.passes.find((c) => c.id === 'first')
  if (firstDemo) Object.assign(firstDemo, { ids: ['halfday'], minutes: 120 })
  // a 自带更早到期的 first（+4天）和 heart（+6天）
  const { card: threeCard } = buyAndSettle(a, 'three', 'lock-three')
  const { card: mixCard } = buyAndSettle(a, 'mix', 'lock-mix')

  // 1) 组合卡两组分别进 C01：项目、组号与时长精确一致
  const b1 = mountBooking(a, { id: 'halfday', pass: mixCard.id, group: 'care' })
  assert.equal(b1.d.plan, mixCard.id + '-care')
  assert.equal(b1.d.item.minutes, 240)
  assert.match(b1.planDisplay.value, new RegExp(mixCard.id))
  const b2 = mountBooking(a, { id: 'report', pass: mixCard.id, group: 'report' })
  assert.equal(b2.d.plan, mixCard.id + '-report')
  assert.equal(b2.d.item.minutes, 60)
  assert.match(b2.planDisplay.value, new RegExp(mixCard.id))

  // 2) 指定较晚到期的 threeCard 进 C01：绝不被更早到期的 first 或 heart 偷换
  const locked = mountBooking(a, { id: 'halfday', pass: threeCard.id, group: 'care' })
  locked.d.start = now + 180 * minute
  locked.d.patientId = 'p1'
  locked.d.location = '市第一人民医院 · 东院区'
  locked.d.campus = '东'
  locked.d.contact = '本人'
  locked.d.phone = '13800000001'
  locked.d.reuse = true
  assert.equal(locked.total.value.pass, threeCard.id)
  assert.equal(locked.total.value.group, 'care')
  assert.match(locked.planDisplay.value, new RegExp(threeCard.id))

  // 打开 C06 试选取消 -> 仍保留 threeCard，不被推荐改换
  locked.openPlans()
  locked.choosePlan(locked.trial.value.choices.find((c) => c.pass === 'first'))
  locked.closePanel()
  assert.equal(locked.d.plan, threeCard.id + '-care')
  assert.equal(locked.total.value.pass, threeCard.id)

  // 未选卡时仍沿用 passOffers 最早到期推荐（first 4天 < heart 6天 < threeCard 30天）
  const auto = mountBooking(a, { id: 'halfday' })
  auto.d.start = now + 180 * minute
  const rec = offers(a, auto.d).find((x) => x.pass && !x.reason)
  assert.equal(rec.pass, 'first')
  assert.match(rec.info, /^推荐/)

  // 3) 提交订单占次 -> 仍未激活；取消释放不激活；再次提交验证开始才核销并激活
  const firstOrder = submit(a, locked.d, locked.total.value).order
  assert.equal(firstOrder.quote.pass, threeCard.id)
  settle(a, firstOrder)
  assert.equal(threeCard.groups[0].held, 1)
  assert.equal(threeCard.groups[0].used, 0)
  assert.ok(!threeCard.activated)
  cancel(a, firstOrder, '计划变更')
  assert.equal(threeCard.groups[0].held, 0)
  assert.equal(threeCard.groups[0].count, 3)
  assert.ok(!threeCard.activated)

  // 给家人新建订单并验证开始
  a.family.push({ id: 'p2', name: '母亲', relation: '家人', documents: {} })
  const dFamily = {
    ...locked.d,
    key: 'family-order-1',
    patientId: 'p2',
    start: now + 360 * minute,
  }
  const famOrder = submit(a, dFamily, quote(a, dFamily)).order
  settle(a, famOrder)
  if (!famOrder.invitation) dispatch(a, famOrder, checkSlot(a, famOrder).person?.id)
  accept(a, famOrder, famOrder.invitation.staff, famOrder.invitation.id)
  arrive(a, famOrder)
  assert.ok(!threeCard.activated)
  startService(a, famOrder, famOrder.version, famOrder.code)
  assert.equal(threeCard.groups[0].held, 0)
  assert.equal(threeCard.groups[0].used, 1)
  assert.equal(threeCard.activated, famOrder.start)

  // 4) C01 直访错误卡/错误组/冻结卡/过期卡/他人卡：保留 baseItem 时长并提示，绝不偷换卡
  const stranger = account('stranger', a.market)
  const { card: strangerCard } = buyAndSettle(stranger, 'three', 'str-1')
  const frozenMix = mountBooking(a, { id: 'halfday', pass: mixCard.id, group: 'report' })
  assert.equal(frozenMix.d.item.minutes, 240)
  assert.match(frozenMix.message.value, /不可用/)
  assert.ok(frozenMix.total.value.reason)

  const strangerTry = mountBooking(a, { id: 'halfday', pass: strangerCard.id, group: 'care' })
  assert.equal(strangerTry.d.item.minutes, 240)
  assert.match(strangerTry.message.value, /不可用/)
  assert.notEqual(strangerTry.total.value.pass, 'first')

  // 直访错误服务 ID -> d.item 为空，不伪造体验陪诊
  const badSvc = mountBooking(a, { id: 'non-existent-id', pass: threeCard.id, group: 'care' })
  assert.equal(badSvc.d.item, undefined)
})

test('外观 A/C 与 E10/E11 隔离不串入 secondCardDetail，E08/E09 卡面沿用 E06 快照主题与元素且无售价/购买', () => {
  const a = account('demo')
  const { card: c } = buyAndSettle(a, 'three', 'iso-1')
  const { card: mixC } = buyAndSettle(a, 'mix', 'iso-mix')
  const at = benefits.when(a)

  // 同款不同状态均保留 E06 卡种主题（apricot），不覆写为通用灰/粉/米
  const baseSnap = { ...c }
  assert.equal(display.passCardSummary({ ...baseSnap }, at, a.id).theme, 'theme-apricot')
  assert.equal(display.passCardSummary({ ...baseSnap, activated: at, expires: at + day }, at, a.id).theme, 'theme-apricot')
  assert.equal(display.passCardSummary({ ...baseSnap, gift: 'G1' }, at, a.id, [{ no: 'G1', end: at + day }]).theme, 'theme-apricot')
  assert.equal(display.passCardSummary({ ...baseSnap, frozen: true }, at, a.id).theme, 'theme-apricot')
  assert.equal(display.passCardSummary({ ...baseSnap, expires: at - day }, at, a.id).theme, 'theme-apricot')
  assert.equal(display.passCardSummary({ ...baseSnap, void: true }, at, a.id).theme, 'theme-apricot')

  // 其它卡种与 E06 同源（不依赖在售 m.plans）
  assert.equal(display.passCardSummary(mixC, at, a.id).theme, 'theme-sand')
  assert.equal(display.passCardSummary({ id: 'heart', name: '孝心6次卡', groups: [{ key: 'h', ids: ['halfday'], count: 4 }] }, at, a.id).theme, 'theme-gold')
  assert.equal(display.passCardSummary({ id: 'first', name: '体验卡', groups: [{ key: 'f', ids: ['halfday'], count: 1 }] }, at, a.id).theme, 'theme-peach')
  assert.equal(display.passCardSummary({ id: 'K-Y', name: '定期探访', groups: [{ key: 'y', ids: ['sc-cognitive'], count: 12 }] }, at, a.id).theme, 'theme-honey')
  // 删除或篡改在售方案不影响已购历史卡主题与名称
  const origName = c.name
  a.market.plans.splice(0, a.market.plans.length)
  const afterPlanGone = display.passCardDetail(c, at, a.id, [], serviceById)
  assert.equal(afterPlanGone.name, origName)
  assert.equal(afterPlanGone.theme, 'theme-apricot')

  assert.equal(mountCards({ owner: a, isSecond: false, query: { card: c.id } }).secondCardDetail.value, false)
  assert.equal(mountCards({ owner: a, isSecond: true, query: { tab: 'gift' } }).secondCardDetail.value, false)
  assert.equal(mountCards({ owner: a, isSecond: true, query: { key: 'fake-key' } }).secondCardDetail.value, false)
  assert.equal(mountCards({ owner: a, isSecond: true, query: { card: c.id } }).secondCardDetail.value, true)

  const cardsSrc = readCards()
  const mineHeadTpl = cardsSrc.split('<template v-if="secondMine">')[1].split('<view class="cm-pass-head"')[1].split('<view class="cm-pass-body">')[0]
  assert.match(mineHeadTpl, /cm-pass-sheen/)
  assert.match(mineHeadTpl, /\/static\/care\/member-crown\.svg/)
  assert.doesNotMatch(mineHeadTpl, /¥|立即购卡|立即购买/)

  const detailTpl = cardsSrc.split('<template v-else-if="view === \'card\'">')[1].split('<template v-else-if="card">')[0]
  const detailHeroTpl = detailTpl.split('id="b-card-hero"')[1].split('v-if="cardDetail.statusNotice"')[0]
  assert.match(detailHeroTpl, /cd-hero-sheen/)
  assert.match(detailHeroTpl, /\/static\/care\/member-crown\.svg/)
  assert.doesNotMatch(detailHeroTpl, /¥|立即购卡|立即购买/)
  assert.doesNotMatch(detailTpl, /体验陪诊|售后冻结\s*0\s*次/)
  assert.match(cardsSrc, /\.cm-pass-name\s*\{[\s\S]*?font-style:\s*italic/)
  assert.match(cardsSrc, /\.cd-hero-name\s*\{[\s\S]*?font-style:\s*italic/)
})

test('当前目录缺失、点击前移除、加载中/失败均拦截跳转且保留原卡权益，不误报停止履约，仅停售可兑换', () => {
  const a = account('live-guard')
  const at = benefits.when(a)

  // 1) 目录已就绪但缺少 halfday：保留名称和余次，不回退静态列表，不误报停止履约，同组 checkup 不受影响
  const { card: threeCard } = buyAndSettle(a, 'three', 'live-missing-three')
  const vmMissing = mountCards({
    owner: a,
    query: { card: threeCard.id },
    liveCatalog: { items: services.filter((s) => s.id !== 'halfday') },
  })
  const groupMissing = vmMissing.cardDetail.value.groups[0]
  const halfdayMissing = groupMissing.items.find((s) => s.id === 'halfday')
  const checkupOk = groupMissing.items.find((s) => s.id === 'checkup')
  assert.equal(groupMissing.available, 3)
  assert.equal(halfdayMissing.name, '半天陪诊')
  assert.equal(halfdayMissing.valid, true)
  assert.equal(halfdayMissing.stopped, false)
  assert.equal(halfdayMissing.bookable, false)
  assert.equal(halfdayMissing.actionText, '暂不可约')
  assert.doesNotMatch(halfdayMissing.note, /停止履约/)
  vmMissing.book(groupMissing, 'halfday')
  assert.equal(vmMissing.calls.length, 0)
  assert.ok(vmMissing.toasts.length > 0)
  assert.equal(checkupOk.bookable, true)
  assert.equal(checkupOk.actionText, '去预约')
  vmMissing.book(groupMissing, 'checkup')
  assert.deepEqual(
    JSON.parse(JSON.stringify(vmMissing.calls[0])),
    ['booking/index', { id: 'checkup', pass: threeCard.id, group: 'care' }],
  )

  // 2) 进入详情时存在，点击前从 catalog.value.items 移除：外观 B 与旧外观 A 均被 book() 拦截
  const { card: mixCard } = buyAndSettle(a, 'mix', 'live-removed-mix')
  const liveItems = services.map((s) => ({ ...s }))
  const vmRemoved = mountCards({
    owner: a,
    query: { card: mixCard.id },
    liveCatalog: { items: liveItems },
  })
  const staleGroup = vmRemoved.cardDetail.value.groups[0]
  assert.equal(staleGroup.items.find((s) => s.id === 'halfday').bookable, true)
  liveItems.splice(liveItems.findIndex((x) => x.id === 'halfday'), 1)
  vmRemoved.book(staleGroup, 'halfday')
  assert.equal(vmRemoved.calls.length, 0)

  const liveItemsA = services.map((s) => ({ ...s }))
  const vmRemovedA = mountCards({
    owner: a,
    query: { card: mixCard.id },
    isSecond: false,
    liveCatalog: { items: liveItemsA },
  })
  const staleGroupA = mixCard.groups[0]
  liveItemsA.splice(liveItemsA.findIndex((x) => x.id === 'halfday'), 1)
  vmRemovedA.book(staleGroupA, 'halfday')
  assert.equal(vmRemovedA.calls.length, 0)

  // 3) 目录加载中（catalog=null）与加载失败（catalogError=true / 就绪后变失败）：均不误报停止履约且禁止跳空白 C01
  const vmLoading = mountCards({
    owner: a,
    query: { card: threeCard.id },
    liveCatalog: null,
    liveCatalogError: false,
  })
  const loadGroup = vmLoading.cardDetail.value.groups[0]
  const loadSlot = loadGroup.items.find((s) => s.id === 'halfday')
  assert.equal(loadGroup.available, 3)
  assert.equal(loadSlot.name, '半天陪诊')
  assert.equal(loadSlot.stopped, false)
  assert.equal(loadSlot.bookable, false)
  assert.equal(loadSlot.actionText, '目录加载中')
  assert.doesNotMatch(loadSlot.note, /停止履约/)
  vmLoading.book(loadGroup, 'halfday')
  assert.equal(vmLoading.calls.length, 0)

  const vmErr = mountCards({
    owner: a,
    query: { card: threeCard.id },
    liveCatalog: null,
    liveCatalogError: true,
  })
  const errGroup = vmErr.cardDetail.value.groups[0]
  const errSlot = errGroup.items.find((s) => s.id === 'halfday')
  assert.equal(errGroup.available, 3)
  assert.equal(errSlot.name, '半天陪诊')
  assert.equal(errSlot.stopped, false)
  assert.equal(errSlot.bookable, false)
  assert.equal(errSlot.actionText, '目录异常')
  assert.doesNotMatch(errSlot.note, /停止履约/)
  vmErr.book(errGroup, 'halfday')
  assert.equal(vmErr.calls.length, 0)

  const vmReadyThenErr = mountCards({
    owner: a,
    query: { card: threeCard.id },
    liveCatalog: { items: services.map((s) => ({ ...s })) },
  })
  const readyGroup = vmReadyThenErr.cardDetail.value.groups[0]
  vmReadyThenErr.catalogError.value = true
  assert.equal(vmReadyThenErr.cardDetail.value.groups[0].items[0].actionText, '目录异常')
  vmReadyThenErr.book(readyGroup, 'halfday')
  assert.equal(vmReadyThenErr.calls.length, 0)

  // 4) 仅停售仍可用旧卡，改为停止履约后同一按钮拦截
  const offSaleItems = services.map((s) => ({ ...s, offSale: true }))
  const vmOff = mountCards({
    owner: a,
    query: { card: threeCard.id },
    liveCatalog: { items: offSaleItems },
  })
  const offGroup = vmOff.cardDetail.value.groups[0]
  vmOff.book(offGroup, 'halfday')
  assert.equal(vmOff.calls.length, 1)
  offSaleItems.find((x) => x.id === 'halfday').stopped = true
  vmOff.book(offGroup, 'halfday')
  assert.equal(vmOff.calls.length, 1)
  assert.equal(vmOff.cardDetail.value.groups[0].items.find((s) => s.id === 'halfday').actionText, '停止履约')

  // 5) 纯展示 5 参 / 6 参调用保持兼容
  const d5 = display.passCardDetail(threeCard, at, a.id, [], serviceById)
  const d6 = display.passCardDetail(threeCard, at, a.id, [], serviceById, serviceById)
  assert.equal(d5.groups[0].items.find((s) => s.id === 'halfday').bookable, true)
  assert.equal(d6.groups[0].items.find((s) => s.id === 'halfday').bookable, true)
  const d6Missing = display.passCardDetail(threeCard, at, a.id, [], serviceById, (id) => (id === 'halfday' ? null : serviceById(id)))
  assert.equal(d6Missing.groups[0].items.find((s) => s.id === 'halfday').name, '半天陪诊')
  assert.equal(d6Missing.groups[0].items.find((s) => s.id === 'halfday').bookable, false)
  assert.equal(d6Missing.groups[0].items.find((s) => s.id === 'halfday').actionText, '暂不可约')
})

test('E10 首页选中同款第二张，重分享不续期，旧确认、旧撤回与旧凭据都不作用于新轮', () => {
  const a = account()
  const b = account('other', a.market)
  let clock = now
  a.time = () => clock
  a.market.giftHours = 5
  const first = buyAndSettle(a, 'three', 'k1').card
  const c = buyAndSettle(a, 'three', 'k2').card
  const open = query => mountCards({ owner: a, query: { tab: 'gift', ...query } })
  const list = open({})
  assert.ok(list.secondGift.value)
  assert.equal(list.giftChoices.value.length, 2)
  list.selectGift(c.id)
  assert.equal(list.calls[0][1].send, c.id)
  const stale = open({ send: c.id })
  const confirm = open({ send: c.id })
  assert.equal(confirm.giftEnd.value, now + 5 * 60 * minute)
  confirm.start()
  confirm.start()
  const r = confirm.round.value
  assert.equal(a.market.gifts.length, 1)
  assert.equal(c.gift, r.no)
  assert.ok(!first.gift)
  assert.ok(!benefits.giftReason(a, first))
  clock += minute
  const path = '/pages/benefits/cards?key=' + encodeURIComponent(r.key)
  assert.equal(confirm.share().path, path)
  confirm.showGiftPanel('分享赠卡')
  confirm.localReceive(false)
  assert.equal(confirm.calls[0][4], r.key)
  assert.equal(confirm.share().path, path)
  assert.equal(r.end, now + 5 * 60 * minute)
  const old = mountCards({ owner: a, query: { card: c.id } })
  old.showGiftPanel('撤回赠送')
  const link = mountCards({ owner: b, otherAccount: a, query: { key: r.key } })
  confirm.showGiftPanel('撤回赠送')
  confirm.respond('撤回')
  assert.equal(link.giftStatus.value, '已撤回')
  assert.equal(benefits.remaining(c), 3)
  stale.start()
  assert.ok(!c.gift)
  const fresh = open({ send: c.id })
  fresh.start()
  const r2 = fresh.round.value
  assert.notEqual(r2.key, r.key)
  assert.equal(old.share().path, '/pages/index/index')
  old.respond('撤回')
  link.respond('领取')
  confirm.respond('撤回')
  assert.equal(c.gift, r2.no)
  assert.equal(r2.status, '待领取')
  clock = r2.end
  assert.equal(fresh.share().path, '/pages/index/index')
  assert.equal(benefits.transfer(a, b, r2.key, '领取'), '已超时')
  assert.ok(!c.gift)
  assert.equal(a.passes.filter(x => x.id === c.id).length, 1)
  const renewed = benefits.gift(a, c)
  benefits.transfer(a, a, r2.key, '到期')
  assert.equal(c.gift, renewed.no)
})

test('E11 登录回跳只核对，领取后仍为原卡，拒绝自领、旧账号、再次领取与再赠', () => {
  const a = account()
  const b = account('other', a.market)
  const c = buyAndSettle(a, 'three', 'new').card
  const r = benefits.gift(a, c)
  const query = { key: r.key }
  const self = mountCards({ owner: a, query })
  self.respond('领取')
  assert.equal(self.giftStatus.value, '不能自领')
  const guest = mountCards({ owner: b, otherAccount: a, query, loggedIn: false })
  guest.requestLogin()
  assert.equal(guest.calls[0][0], 'ucenter/login')
  guest.lab.epoch++
  guest.currentOwner.value = b.id
  guest.a.value = b
  guest.show()
  assert.equal(guest.giftSource.value.id, c.id)
  assert.equal(c.owner, a.id)
  const stale = mountCards({ owner: b, otherAccount: a, query })
  stale.lab.epoch++
  stale.respond('领取')
  assert.equal(r.status, '待领取')
  const before = [c.issued, c.activateBy, c.activated, benefits.remaining(c), a.points, b.points]
  guest.respond('领取')
  guest.respond('领取')
  assert.equal(guest.giftStatus.value, '领取成功')
  assert.equal(b.passes.filter(x => x === c).length, 1)
  assert.deepEqual([c.issued, c.activateBy, c.activated, benefits.remaining(c), a.points, b.points], before)
  assert.equal(guest.share().path, '/pages/index/index')
  assert.equal(guest.sales.value.length, 0)
  assert.ok(benefits.gift(b, c).error)
  const stranger = account('outside', a.market)
  const outside = mountCards({ owner: stranger, otherAccount: a, query })
  assert.ok(!outside.giftSource.value)
  assert.match(outside.giftHint.value, /其他账号/)
  assert.ok(!mountCards({ owner: stranger, query: { tab: 'gift', round: r.no } }).round.value)
  const invalid = mountCards({ owner: b, query: { key: '' } })
  assert.equal(invalid.view.value, 'receive')
  assert.match(invalid.giftError.value, /失效/)
})

test('E10/E11 发起及领取均复核归属、占用、激活和在途退款，B 两页不带付款及就医信息', () => {
  const a = account()
  const b = account('other', a.market)
  const { card: c, order } = buyAndSettle(a, 'three', 'gift')
  const row = c.groups[0]
  const confirm = mountCards({ owner: a, query: { tab: 'gift', send: c.id } })
  for (const [obj, field, value] of [
    [row, 'held', 1], [row, 'locked', 1], [row, 'used', 1], [row, 'count', 2],
    [c, 'buyer', b.id], [c, 'owner', b.id], [c, 'giftable', false], [c, 'activated', now],
    [c, 'pendingRefund', true], [c, 'void', true], [a, 'accountDisabled', true], [order, 'refunds', [{ closed: false }]],
  ]) {
    const prev = obj[field]
    obj[field] = value
    confirm.start()
    assert.equal(a.market.gifts.length, 0, field)
    obj[field] = prev
  }
  c.activateBy = now + minute
  confirm.start()
  const r = confirm.round.value
  assert.equal(r.end, c.activateBy)
  for (const [obj, field, value] of [[b, 'disabled', true], [a, 'closed', true], [row, 'held', 1],
    [c, 'giftable', false], [c, 'buyer', b.id], [c, 'frozen', true], [order, 'refunds', [{}]]]) {
    const prev = obj[field]
    obj[field] = value
    assert.ok(benefits.transfer(a, b, r.key, '领取'), field)
    assert.equal(c.owner, a.id)
    assert.equal(r.status, '待领取')
    obj[field] = prev
  }
  const source = readCards().split('<template v-if="secondGift">')[1].split('<template v-else-if="view === \'list\'">')[0]
  assert.match(source, /赠送记录/)
  assert.doesNotMatch(source, /¥|立即购卡|购卡单|\.price|\.buyer|\.order\b|\.patient|\.phone/)
  assert.equal(mountCards({ owner: a, isSecond: false, query: { tab: 'gift' } }).secondGift.value, false)
})

test('原外观持卡页仍提示冻结成功，B 整页显示进度无需重复提示', () => {
  const a = account()
  const { card: c } = buyAndSettle(a, 'three', 'old-gift')
  const old = mountCards({ owner: a, isSecond: false, query: { card: c.id } })
  old.start()
  assert.deepEqual(old.toasts, ['已冻结本卡，等待领取'])
  old.showGiftPanel('撤回赠送')
  old.respond('撤回')
  assert.equal(c.gift, '')
  const current = mountCards({ owner: a, query: { tab: 'gift', send: c.id } })
  current.start()
  assert.equal(current.round.value.no, c.gift)
  assert.equal(current.giftStatus.value, '待领取')
  assert.deepEqual(current.toasts, [])
})
