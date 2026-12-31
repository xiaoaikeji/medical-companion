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
import { checkout, purchase } from '../utils/settlement.js'
import { quote } from '../utils/booking.js'

const readCards = () => readFileSync(new URL('../pages/benefits/cards.vue', import.meta.url), 'utf8')
  .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
const account = (id = 'demo', m = createMarket()) => benefits.initBenefits(localAccount(id), m)
const serviceById = (id) => services.find((x) => x.id === id)

function mountCards({ owner = account(), query = {}, isSecond = true, role = '用户', loggedIn = true, pages = [{ route: 'pages/index/index' }], headerBottom = 70, btnTop = 249 } = {}) {
  const source = readCards()
  const script = source
    .split('<script setup>')[1]
    .split('</script>')[0]
    .replace(/^import [\s\S]*? from '[^']+'$/gm, '')

  const calls = []
  const toasts = []
  const backs = []
  const shows = []
  const scrolls = []
  let load = () => {}
  const lab = { epoch: 1, role }
  const currentOwner = { value: loggedIn ? owner.id : '' }
  const a = { value: loggedIn ? owner : null }
  const secondAppearance = { value: isSecond }
  let activeHeaderBottom = headerBottom
  let activeBtnTop = btnTop

  const uniStub = {
    getWindowInfo: () => ({ statusBarHeight: 20, windowWidth: 320 }),
    getMenuButtonBoundingClientRect: () => ({ top: 24, height: 32 }),
    navigateBack: () => backs.push('back'),
    createSelectorQuery: () => {
      const results = []
      const q = {
        select: (sel) => ({
          boundingClientRect: () => {
            results.push(
              sel === '.care-header'
                ? { bottom: activeHeaderBottom }
                : { top: activeBtnTop, bottom: activeBtnTop + 46 },
            )
            return q
          },
        }),
        exec: (cb) => cb(results),
      }
      return q
    },
  }

  const keys = [
    'view', 'secondCatalog', 'sellablePlans', 'directPlan', 'carouselPlans',
    'activeIndex', 'activePlan', 'activeSupply', 'activeGroups', 'activeSavings',
    'activeActivation', 'activeStock', 'showBottomDock', 'syncBottomDock',
    'onSwiperChange', 'selectPlan', 'buyPlan', 'openAllPlans', 'openMine',
    'supply', 'planBadge', 'card', 'round', 'product',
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
    secondAppearance,
    ref: (v) => ({ value: v }),
    nextTick: (fn) => (typeof fn === 'function' ? fn() : Promise.resolve()),
    computed: (fn) => ({ get value() { return fn() } }),
    onLoad: (fn) => { load = fn },
    onShow: (fn) => shows.push(fn),
    onHide: () => {}, onUnload: () => {}, setTimeout: () => 0,
    onPageScroll: (fn) => scrolls.push(fn),
    onShareAppMessage: () => {},
    businessTime: () => benefits.when(owner),
    refreshBenefits: () => { if (a.value) benefits.refreshAccount(a.value) },
    localAccountById: (id) => (id === owner.id ? owner : null),
    accountSlot: () => {},
    toast: (msg) => toasts.push(msg),
    back: () => backs.push('back'),
    go: (...args) => calls.push(args),
    requireUser: () => {
      if (currentOwner.value) return true
      calls.push(['ucenter/login'])
      return false
    },
    getCurrentPages: () => pages,
    uni: uniStub,
  })

  load(query)
  shows.forEach((fn) => fn())

  return {
    ...vm,
    lab,
    owner,
    currentOwner,
    secondAppearance,
    calls,
    toasts,
    backs,
    setHeaderBottom: (v) => { activeHeaderBottom = v },
    setBtnTop: (v) => { activeBtnTop = v },
    scroll: (scrollTop) => scrolls.forEach((fn) => fn({ scrollTop })),
    show: () => shows.forEach((fn) => fn()),
  }
}

test('激活与可赠三组规则统一：购卡即生效 / 不可赠首用激活 / 可赠首用激活（真实 purchase + checkout）', async () => {
  const a = account()
  // 1) 购卡即生效（firstUse=false, giftable=false）：定期探访 year
  const yearPlan = a.market.plans.find((p) => p.id === 'year')
  const yearOrder = purchase(a, 'card', 'year', quote(a, { kind: 'card', item: yearPlan, price: yearPlan.price }), 'k-year').order
  await checkout(a, yearOrder, 0)
  const yearCard = a.passes.find((c) => c.order === yearOrder.no)
  assert.ok(yearCard.activated)
  assert.equal(benefits.passState(yearCard, benefits.when(a)), '可使用')
  assert.ok(benefits.giftReason(a, yearCard))
  const yearAct = display.planActivationText(yearPlan)
  assert.deepEqual([yearAct.firstUse, yearAct.giftable, yearAct.short, yearAct.mode], [false, false, '到账生效', '购卡到账生效'])
  assert.match(yearAct.gift, /不可转赠/)

  // 2) 不可赠首用激活（firstUse=true, giftable=false, activateDays=30）
  const nonGiftFirstUse = {
    id: 'nongift-first',
    name: '专享首用体验卡',
    desc: '首用激活但不可转赠',
    price: 26800,
    unit: '2次',
    days: 90,
    firstUse: true,
    giftable: false,
    activateDays: 30,
    stock: 10,
    enabled: true,
    groups: [{ key: 'care', name: '半天陪诊', ids: ['halfday'], total: 2, minutes: 240 }],
  }
  a.market.plans.push(nonGiftFirstUse)
  const ngOrder = purchase(a, 'card', nonGiftFirstUse.id, quote(a, { kind: 'card', item: nonGiftFirstUse, price: nonGiftFirstUse.price }), 'k-ng').order
  await checkout(a, ngOrder, 0)
  const ngCard = a.passes.find((c) => c.order === ngOrder.no)
  assert.ok(!ngCard.activated)
  assert.equal(benefits.passState(ngCard, benefits.when(a)), '待激活')
  assert.ok(benefits.giftReason(a, ngCard))
  const ngAct = display.planActivationText(nonGiftFirstUse)
  assert.deepEqual([ngAct.firstUse, ngAct.giftable, ngAct.short, ngAct.mode], [true, false, '首用激活', '首次核销激活'])
  assert.equal(ngAct.deadline, '发卡后 30 天内激活')
  assert.match(ngAct.gift, /不可转赠/)
  assert.doesNotMatch(ngAct.gift, /可赠亲友/)
  const ngView = mountCards({ owner: a, query: { plan: nonGiftFirstUse.id } })
  assert.equal(ngView.activeActivation.value.mode, '首次核销激活')
  assert.equal(ngView.activeActivation.value.giftable, false)

  // 3) 可赠首用激活（giftable=true）：陪诊3次卡 three
  const threePlan = a.market.plans.find((p) => p.id === 'three')
  const threeOrder = purchase(a, 'card', 'three', quote(a, { kind: 'card', item: threePlan, price: threePlan.price }), 'k-three').order
  await checkout(a, threeOrder, 0)
  const threeCard = a.passes.find((c) => c.order === threeOrder.no)
  assert.ok(!threeCard.activated)
  assert.equal(benefits.passState(threeCard, benefits.when(a)), '待激活')
  assert.equal(benefits.giftReason(a, threeCard), undefined)
  const threeAct = display.planActivationText(threePlan)
  assert.deepEqual([threeAct.firstUse, threeAct.giftable, threeAct.short, threeAct.mode], [true, true, '首用激活', '首次核销激活'])
  assert.equal(threeAct.deadline, '发卡后 30 天内激活')
  assert.match(threeAct.gift, /未激活整卡可赠亲友/)
})

test('planSavings 严格校验同款等值且不虚标节省额，不读取 reference 内部权重', () => {
  const m = createMarket()
  const byId = (id) => m.plans.find((p) => p.id === id)
  // trial: 120m != halfday 240m
  assert.equal(display.planSavings(byId('trial'), serviceById), null)
  // three: shared pool of 2 unequal services
  assert.equal(display.planSavings(byId('three'), serviceById), null)
  // mix: multi-group combo
  assert.equal(display.planSavings(byId('mix'), serviceById), null)
  // six: 6 * 29800 = 178800, price 99800, save 79000, avg 16633
  const six = display.planSavings(byId('six'), serviceById)
  assert.deepEqual([six.singleTotal, six.saved, six.average], [178800, 79000, 16633])
  // year: 12 * 40000 = 480000, price 109800, save 370200, avg 9150
  const year = display.planSavings(byId('year'), serviceById)
  assert.deepEqual([year.singleTotal, year.saved, year.average], [480000, 370200, 9150])
  // saleClosed or non-positive savings -> null
  assert.equal(display.planSavings(byId('six'), (id) => ({ ...serviceById(id), saleClosed: true })), null)
  assert.equal(display.planSavings({ ...byId('six'), price: 178800 }, serviceById), null)
  // reference weight must never leak into comparablePrice or savings
  const mixSummary = display.planGroupSummary(byId('mix'), () => null)
  assert.ok(mixSummary.groups.every((g) => g.items.every((it) => it.comparablePrice === null)))
  assert.equal(display.planListQuotaTag(byId('mix'), mixSummary), '共5次')
  assert.match(display.planGroupSummary(byId('three'), serviceById).groups[0].scopeHint, /合计可用 3 次，不累加/)
})

test('planStockText 与 E05 可售列表过滤（空态、单方案、多方案、未开始/已结束/售罄/限购）', () => {
  assert.equal(display.planStockText({ stock: '不限' }, 0).summary, '库存不限')
  assert.equal(display.planStockText({ stock: 0 }, 1).summary, '剩余 0 份 · 每账号限购 1 份')
  assert.equal(display.planStockText({ stock: 8 }, 0).summary, '剩余 8 份')

  const a = account()
  const now = benefits.when(a)
  a.market.plans[0].enabled = false
  a.market.plans[1].starts = now + day
  a.market.plans[2].until = now - 1000
  a.market.plans[3].stock = 0 // sold out remains listed
  const listView = mountCards({ owner: a, query: {} })
  assert.deepEqual(listView.sellablePlans.value.map((p) => p.id), ['year', 'mix'])
  assert.equal(listView.supply(a.market.plans[3]).reason, '已售罄')

  // single plan
  a.market.plans[4].enabled = false
  assert.deepEqual(listView.sellablePlans.value.map((p) => p.id), ['year'])
  const singleDetail = mountCards({ owner: a, query: { plan: 'year' } })
  assert.equal(singleDetail.carouselPlans.value.length, 1)

  // empty list
  a.market.plans[3].enabled = false
  assert.equal(listView.sellablePlans.value.length, 0)
})

test('E06 直达定位、切换后立即购卡指向新方案、停售与不存在兜底、返回原列表', () => {
  const a = account()
  const passesBefore = a.passes.length
  const view = mountCards({
    owner: a,
    query: { plan: 'three' },
    pages: [{ route: 'pages/benefits/cards', options: {} }, { route: 'pages/benefits/cards', options: { plan: 'three' } }],
  })
  assert.equal(view.activePlan.value.id, 'three')
  // Swipe to mix (index 4) and buy immediately
  view.onSwiperChange({ detail: { current: 4 } })
  assert.equal(view.activePlan.value.id, 'mix')
  assert.equal(view.activeGroups.value.isCombo, true)
  view.buyPlan(view.activePlan.value)
  assert.deepEqual(JSON.parse(JSON.stringify(view.calls[0])), ['benefits/purchase', { plan: 'mix' }])
  assert.equal(a.market.sales.length, 0)
  assert.equal(a.passes.length, passesBefore)
  assert.equal(a.market.gifts.length, 0)

  view.openAllPlans()
  assert.deepEqual(JSON.parse(JSON.stringify(view.backs)), ['back'])

  // Stopped direct link remains visible with 已停售 and blocks buy
  a.market.plans.find((p) => p.id === 'six').enabled = false
  const stopped = mountCards({ owner: a, query: { plan: 'six' } })
  assert.equal(stopped.activePlan.value.id, 'six')
  assert.equal(stopped.activeSupply.value.reason, '已停售')
  stopped.buyPlan(stopped.activePlan.value)
  assert.equal(stopped.calls.length, 0)
  assert.equal(stopped.toasts[0], '已停售')

  // Missing plan id fallback
  const missing = mountCards({ owner: a, query: { plan: 'no-such-plan' } })
  assert.equal(missing.activePlan.value, null)
})

test('首屏只留一个购卡按钮：首按钮碰到导航底线即平滑接力到底部，切换卡仍买当前方案', () => {
  const view = mountCards({ query: { plan: 'three' }, headerBottom: 70, btnTop: 249 })
  assert.equal(view.showBottomDock.value, false)
  view.scroll(10)
  assert.equal(view.showBottomDock.value, false)
  // Top button still fully below headerBottom=70 -> no dock
  view.setBtnTop(70)
  view.scroll(179)
  assert.equal(view.showBottomDock.value, false)
  // Top button just enters behind headerBottom (btn.top < 70) -> hand off to dock
  view.setBtnTop(69)
  view.scroll(180)
  assert.equal(view.showBottomDock.value, true)
  // Hysteresis: at headerBottom + 1 (71) stays docked
  view.setBtnTop(71)
  view.scroll(178)
  assert.equal(view.showBottomDock.value, true)
  // Switching plan while scrolled re-syncs dock and buyPlan targets new card
  view.onSwiperChange({ detail: { current: 4 } })
  assert.equal(view.activePlan.value.id, 'mix')
  assert.equal(view.showBottomDock.value, true)
  view.buyPlan(view.activePlan.value)
  assert.deepEqual(JSON.parse(JSON.stringify(view.calls[0])), ['benefits/purchase', { plan: 'mix' }])
  // At headerBottom + 2 (72) restores top button and hides dock
  view.setBtnTop(72)
  view.scroll(177)
  assert.equal(view.showBottomDock.value, false)
  // Re-trigger then scroll back to top
  view.setBtnTop(54)
  view.scroll(195)
  assert.equal(view.showBottomDock.value, true)
  view.scroll(0)
  assert.equal(view.showBottomDock.value, false)
  // Template enforces single visible button and dynamic bottom padding
  const src = readCards()
  assert.match(src, /'is-handed-off': showBottomDock/)
  assert.match(src, /'has-dock': showBottomDock/)
})

test('未登录可浏览但点购卡/我的先去登录，售罄限购拦截，失权拦全部交互，A/C 与旧分支隔离', () => {
  const a = account()
  const guest = mountCards({ owner: a, loggedIn: false, query: { plan: 'three' } })
  assert.equal(guest.activePlan.value.id, 'three')
  guest.buyPlan(guest.activePlan.value)
  guest.openMine()
  assert.deepEqual(JSON.parse(JSON.stringify(guest.calls)), [['ucenter/login'], ['ucenter/login']])
  assert.equal(a.market.sales.length, 0)

  // limit reached
  const trial = a.market.plans.find((p) => p.id === 'trial')
  a.market.sales.push({ kind: 'card', owner: a.id, item: { id: 'trial' }, status: '已完成', quote: {} })
  const limitView = mountCards({ owner: a, query: { plan: 'trial' } })
  assert.equal(limitView.activeSupply.value.reason, '已达限购数量')
  limitView.buyPlan(trial)
  assert.equal(limitView.calls.length, 0)
  assert.equal(limitView.toasts[0], '已达限购数量')

  // onShow refreshes stock
  a.market.sales.length = 0
  limitView.show()
  assert.equal(limitView.activeSupply.value.reason, '')

  // valid=false blocks actions
  limitView.lab.epoch++
  limitView.onSwiperChange({ detail: { current: 2 } })
  limitView.buyPlan(limitView.activePlan.value)
  limitView.openMine()
  assert.equal(limitView.calls.length, 0)

  // Scope isolation: only B + list/plan enable secondCatalog
  assert.equal(mountCards({ isSecond: false, query: {} }).secondCatalog.value, false)
  assert.equal(mountCards({ isSecond: false, query: { plan: 'three' } }).secondCatalog.value, false)
  assert.equal(mountCards({ isSecond: true, query: { tab: 'mine' } }).secondCatalog.value, false)
  assert.equal(mountCards({ isSecond: true, query: { card: 'heart' } }).secondCatalog.value, false)
  assert.equal(mountCards({ isSecond: true, query: { tab: 'gift' } }).secondCatalog.value, false)
  assert.equal(mountCards({ isSecond: true, query: { key: 'G000001-x' } }).secondCatalog.value, false)

  // B markup excludes forbidden reference copy and internal reference weight
  const bSection = readCards().split('<template v-if="secondCatalog">')[1].split('<template v-else>')[0] +
    readCards().split('<template v-if="secondCatalog">')[2].split('<template v-else-if="product">')[0]
  assert.doesNotMatch(bSection, /实体卡激活|次卡购买协议|\.reference\b/)
  assert.doesNotMatch(bSection, />\s*赠送\s*</)
})
