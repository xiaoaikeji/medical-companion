import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'
import * as format from '../utils/format.js'
import { credential, delayed, ok, plain } from './account-runtime.mjs'

const tick = () => new Promise(resolve => setImmediate(resolve))

function stripGuard(contents, preview = false) {
  const remove = preview ? 'ifndef' : 'ifdef'
  return contents.replace(
    new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove + ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'),
    '',
  )
}

function source(file, preview = false) {
  return stripGuard(readFileSync(new URL('../' + file, import.meta.url), 'utf8'), preview)
}

function evaluate(file, context, names, preview = false) {
  const code = source(file, preview)
    .split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', context, { filename: file })
}

let activeTracker = null
const makeRef = initial => {
  let inner = initial
  const subs = new Set()
  return {
    get value() {
      if (activeTracker) subs.add(activeTracker)
      return inner
    },
    set value(next) {
      if (Object.is(inner, next)) return
      inner = next
      for (const sub of Array.from(subs)) sub()
    },
  }
}
const makeComputed = getter => {
  let dirty = true
  let cached
  const subs = new Set()
  const invalidate = () => {
    if (dirty) return
    dirty = true
    for (const sub of Array.from(subs)) sub()
  }
  return {
    get value() {
      if (activeTracker) subs.add(activeTracker)
      if (dirty) {
        const prev = activeTracker
        activeTracker = invalidate
        try { cached = getter() } finally { activeTracker = prev }
        dirty = false
      }
      return cached
    },
  }
}

const buyer = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
const staff = { role: 'staff', role_version: 'b'.repeat(64), can_enter: true, status: 1 }
const pageReply = (items = [], next_before_id = null) => ok({ items, next_before_id })
const offline = { statusCode: 503, data: { message: '内部数据库错误原文_SECRET' } }

const makeCard = (id, extra = {}) => ({
  id,
  name: '门诊陪诊卡' + id,
  status: 'active',
  activate_by: '2027-01-31T15:59:59.000Z',
  activated_at: '2026-12-29T01:00:00.000Z',
  expires_at: '2027-12-29T01:00:00.000Z',
  groups: [{ title: '半天陪诊', units: 3, remaining: 2 }],
  ...extra,
})

const cardScope = id => ({
  ...makeCard(id), activation: 'first', days: 90,
  groups: [{ title: '半天陪诊', units: 3, remaining: 2, held: 1, used: 0, refunded: 0,
    duration_minutes: 240, services: [{ name: '门诊全程陪诊', duration_minutes: 240 }] }],
})

const makePurchase = (id, extra = {}) => ({
  id,
  number: 'PK' + String(id).padStart(10, '0'),
  name: '门诊陪诊卡' + id,
  state: 'paid',
  due: 30000,
  paid: 30000,
  refunded: 0,
  refund_status: 'none',
  created_at: '2026-12-29T16:05:00.000Z',
  ...extra,
})

const twentyCards = (startId = 30) => Array.from({ length: 20 }, (_, i) => makeCard(startId - i))
const twentyPurchases = (startId = 70) => Array.from({ length: 20 }, (_, i) => makePurchase(startId - i))

function mountLiveCards({
  replies = [],
  saved = credential('a'),
  profile = { user_no: 'a', display_name: '虚构用户', mobile: null },
  appearance = 'A',
  configStatus = 'ready',
  query = {},
  pageApp = 'testA',
  demo = false,
  checkAppAccess,
  unverifiedRenewals = 0,
  show = true,
  load = true,
} = {}) {
  const queue = [...replies]
  const app = makeRef('testA')
  const configurationStatus = makeRef(configStatus)
  const calls = []
  const writes = []
  const hooks = {}
  const watchers = []
  let accessCalls = 0

  const readSource = s => (typeof s === 'function' ? s() : s.value)
  const watch = (src, handler) => {
    const many = Array.isArray(src)
    const read = () => (many ? src.map(readSource) : [readSource(src)])
    let prev = read()
    const run = () => {
      const next = read()
      if (next.every((v, i) => Object.is(prev[i], v))) return
      const old = prev
      prev = next
      handler(many ? next : next[0], many ? old : old[0])
    }
    watchers.push(run)
  }
  const flush = () => {
    for (let i = 0; i < 6; i++) watchers.forEach(fn => fn())
  }
  const settle = async () => {
    flush()
    await tick()
    await tick()
    flush()
  }

  const navigation = []
  const uni = {
    navigateTo: ({ url }) => navigation.push(url),
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => saved,
    setStorageSync: (_, data) => writes.push(data),
    removeStorageSync() {},
    showToast() {},
    login: async () => ({ code: 'test' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!queue.length) throw new Error('unexpected_request:' + options.url)
      const next = queue.shift()
      const response = typeof next === 'function' ? await next(options) : await next
      if (response instanceof Error) throw response
      return response
    },
  }

  const api = evaluate('config/api.js', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://pass-live.invalid' } } }, 'API_ORIGIN, buildApiUrl')
  const parts = evaluate('request/photo-parts.js', { uni }, 'photoParts')
  const http = evaluate('request/http.js', { ...api, ...parts, uni }, 'wechatAppId, requestApp')
  const common = {
    ...api, ...http, uni, ref: makeRef, configurationStatus,
    onAppDisabled() {},
    pauseApp: () => { configurationStatus.value = 'disabled' },
  }
  const session = evaluate('store/session.js', {
    ...common,
    createSessionClient,
    deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, profile, isSessionAppCurrent, requestForUser, signOut, readProfile, unverifiedRenewals, demoMode, currentBuyerRole, readSessionRole, asBuyer')

  app.value = pageApp
  session.profile.value = profile
  session.unverifiedRenewals.value = unverifiedRenewals

  const sessionForCtx = demo ? { ...session, demoMode: true } : session
  const reqCtx = { ...common, ...sessionForCtx }
  const accountPage = evaluate('request/account-page.js', reqCtx, 'readAccountItem, readAccountPage, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp')
  const passCards = evaluate('request/pass-cards.js', { ...reqCtx, ...accountPage }, 'readPassCards')
  const passPurchases = evaluate('request/pass-purchases.js', { ...reqCtx, ...accountPage }, 'readPassPurchases')

  const accessFn = async () => {
    accessCalls++
    if (checkAppAccess) await checkAppAccess(configurationStatus, flush)
    flush()
  }

  const pageCtx = {
    uni,
    ...sessionForCtx,
    ...accountPage,
    ...passCards,
    ...evaluate('request/benefit-scopes.js', { ...reqCtx, ...accountPage }, 'readPassCardScope'),
    ...passPurchases,
    ...format,
    configurationStatus,
    ref: makeRef,
    shallowRef: makeRef,
    computed: makeComputed,
    watch,
    secondAppearance: makeRef(appearance === 'B'),
    thirdAppearance: makeRef(appearance === 'C'),
    onLoad: fn => { hooks.load = fn },
    onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
    onReachBottom: fn => { hooks.reachBottom = fn },
    checkAppAccess: accessFn,
  }
  Object.assign(pageCtx, evaluate('pages/benefits/live-cards.js', pageCtx, 'useLiveCards'))
  const vm = evaluate(
    'pages/benefits/cards.vue',
    pageCtx,
    'liveState, liveStatusTitle, liveStatusHint, liveCanRetry, liveTab, liveCards, livePurchases, liveExpandedId, liveScope, liveCardsPage, livePurchasesPage, liveReload, liveSelectTab, liveToggleExpand, liveLoadMore, livePurchase',
  )

  if (load) hooks.load(query)
  const initialShow = show ? hooks.show() : Promise.resolve()

  return {
    ...session,
    ...vm,
    ...hooks,
    navigation,
    app,
    configurationStatus,
    calls,
    writes,
    flush,
    settle,
    initialShow,
    accessCalls: () => accessCalls,
    paths: () => calls.map(c => c.url.split('/testA/')[1]),
    dataPaths: () => calls.map(c => c.url.split('/testA/')[1]).filter(p => p && (p.startsWith('pass_cards') || p.startsWith('pass_purchases'))),
  }
}

function mountUcenter(overrides = {}) {
  const calls = []
  const toasts = []
  let current = overrides.appCurrent ?? true
  const ctx = {
    ref: makeRef,
    computed: getter => ({ get value() { return getter() } }),
    careIcons: { about: '/a', document: '/d', support: '/s', calendar: '/c', favorite: '/f', person: '/p' },
    signedIn: makeRef(overrides.signedIn ?? false),
    profile: makeRef(overrides.profile ?? null),
    firstAppearance: makeRef(overrides.firstAppearance ?? true),
    appearanceClass: makeRef(''),
    configurationStatus: makeRef(overrides.configurationStatus ?? 'ready'),
    organizationProfile: makeRef({}),
    pageLinks: makeRef({ profile_menu: [] }),
    isSessionAppCurrent: () => current,
    checkAppAccess() {},
    readProfile: async () => {},
    locationPoint: () => false,
    handleTabShow() {},
    useStaffEntry: () => ({ switching: makeRef(false), entryLabel: makeRef('') }),
    requestTabLogin() {},
    watch() {},
    onShow() {},
    onHide() {},
    onTabItemTap() {},
    uni: {
      navigateTo: opts => calls.push(opts),
      showToast: opts => toasts.push(opts),
    },
  }
  const vm = evaluate('pages/ucenter/index.vue', ctx, 'benefitLinks, openBenefit, personalReady')
  return { ...ctx, ...vm, calls, toasts, setAppCurrent: v => { current = v } }
}

test('购卡记录仅本人待付或核账中的订单可进入，打开购买页不会发起支付', async () => {
  const pending = makePurchase(8, { state: 'reserved', paid: null })
  const p = mountLiveCards({ replies: [ok(buyer), pageReply([]), pageReply([pending, makePurchase(7)])] })
  await p.initialShow
  await p.settle()
  p.livePurchase(8)
  await p.liveSelectTab('purchases')
  await p.settle()
  for (const id of [7, 6, '8', 8, 8]) p.livePurchase(id)
  assert.deepEqual(p.navigation, ['/pages/benefits/purchase?kind=pass&id=8'])
  assert.ok(p.calls.every(c => c.method === 'GET'))
})

test('live/preview isolation, read-only template copy, assets, and 320px wrap rules', () => {
  const liveCardsVue = source('pages/benefits/cards.vue', false)
  const liveCardsJs = source('pages/benefits/live-cards.js', false)
  const liveCompVue = source('pages/benefits/components/live_cards.vue', false)
  const liveScss = readFileSync(new URL('../pages/benefits/live-cards.scss', import.meta.url), 'utf8')
  const combinedLive = liveCardsVue + liveCardsJs + liveCompVue

  assert.match(liveCardsVue, /<live-cards\b/)
  assert.doesNotMatch(
    combinedLive,
    /@\/mock|store\/(local|catalog|account|orders)|utils\/benefits\.js|utils\/benefit-display\.js|pass_third|开发预览|setStorage|getStorage|requestPayment/,
  )
  assert.doesNotMatch(
    liveCompVue,
    /立即购买|立即购卡|去购买|去支付|去预约|立即登录|赠送|售后|退款申请|order-passes\.svg|ticket\.png|pass\.png|gift\.png/,
  )
  assert.match(liveCompVue, /emit\('purchase', item.id\)/)
  assert.match(liveScss, /overflow-wrap:\s*anywhere/)
  assert.match(liveScss, /word-break:\s*break-all/)
  assert.match(liveScss, /@media\s*\(max-width:\s*340px\)/)
  assert.match(liveCompVue, /care-second/)
  assert.match(liveCompVue, /care-third/)

  const previewCardsVue = source('pages/benefits/cards.vue', true)
  assert.match(previewCardsVue, /开发预览/)
  assert.match(previewCardsVue, /PassThird/)
  assert.doesNotMatch(previewCardsVue, /from '\.\/live-cards\.js'|LiveCards from/)
})

test('ucenter/index.vue adds 我的套餐 without query and preserves A/B/C guards without phone requirement', () => {
  const ucenterLive = source('pages/ucenter/index.vue', false)
  assert.match(ucenterLive, /\{ tab: 'cards', title: '我的套餐', icon: '\/static\/care\/order-card\.svg' \}/)
  assert.match(ucenterLive, /if \(tab === 'cards'\) return openPersonal\('\/pages\/benefits\/cards'\)/)

  for (const firstAppearance of [true, false]) {
    const p = mountUcenter({ firstAppearance })
    assert.deepEqual(Array.from(p.benefitLinks, x => x.tab), ['coupons', 'member', 'points', 'cards'])
    assert.equal(p.benefitLinks[3].title, '我的套餐')
    assert.equal(p.benefitLinks[3].icon, '/static/care/order-card.svg')

    // Blocks guest, missing user_no, non-ready/disabled config, app switch, and injected args
    p.openBenefit('cards')
    p.signedIn.value = true
    p.openBenefit('cards')
    p.profile.value = { user_no: 'a', mobile: null }
    p.configurationStatus.value = 'loading'
    p.openBenefit('cards')
    p.configurationStatus.value = 'disabled'
    p.openBenefit('cards')
    p.configurationStatus.value = 'ready'
    p.setAppCurrent(false)
    p.openBenefit('cards')
    p.setAppCurrent(true)
    p.openBenefit('cards?card=1')
    p.openBenefit('member&records=1')
    p.openBenefit('purchase')
    assert.equal(p.calls.length, 0)

    // Allowed with no phone bound; rapid double-tap only opens once; fail resets lock for retry
    p.openBenefit('cards')
    p.openBenefit('cards')
    assert.deepEqual(p.calls.map(c => c.url), ['/pages/benefits/cards'])
    p.calls[0].fail()
    p.openBenefit('cards')
    p.openBenefit('cards')
    assert.deepEqual(p.calls.map(c => c.url), ['/pages/benefits/cards', '/pages/benefits/cards'])
  }
})

test('verified buyer reads cards & purchases with all statuses, distinct times, exact 0 vs null cents, and no ownership inference', async () => {
  const longNumber = 'A'.repeat(48) + '_2026.12-' + '9'.repeat(39)
  assert.equal(longNumber.length, 96)

  const cardRows = [
    makeCard(10, {
      name: '共享名称',
      status: 'inactive',
      activate_by: '2027-02-01T02:00:00.000Z',
      activated_at: null,
      expires_at: null,
      groups: [{ title: '半天陪诊', units: 3, remaining: 3 }, { title: '代办取药', units: 2, remaining: 0 }],
    }),
    makeCard(9, { status: 'active' }),
    makeCard(8, { status: 'held' }),
    makeCard(7, { status: 'gifting' }),
    makeCard(6, { status: 'expired' }),
    makeCard(5, { status: 'exhausted' }),
    makeCard(4, { status: 'refunded', activate_by: null, activated_at: null, expires_at: null }),
  ]

  const purchaseRows = [
    makePurchase(10, { number: longNumber, name: '共享名称', state: 'reserved', due: 19905, paid: null, refund_status: 'none', refunded: 0 }),
    makePurchase(9, { state: 'closed', due: 50, paid: null, refund_status: 'none', refunded: 0 }),
    makePurchase(8, { state: 'paid', due: 0, paid: 0, refund_status: 'none', refunded: 0 }),
    makePurchase(7, { state: 'retired', due: 12000, paid: 12000, refund_status: 'partial', refunded: 3005 }),
    makePurchase(6, { state: 'refunded', due: 8800, paid: 8800, refund_status: 'full', refunded: 8800 }),
    makePurchase(5, { state: 'reconcile', due: Number.MAX_SAFE_INTEGER, paid: null, refund_status: 'none', refunded: 0 }),
    makePurchase(4, { state: 'reconcile', due: 29800, paid: 29800, refund_status: 'processing', refunded: 0 }),
    makePurchase(3, { state: 'paid', due: 29800, paid: 29800, refund_status: 'processing', refunded: 5050 }),
  ]

  const p = mountLiveCards({
    replies: [ok(buyer), pageReply(cardRows), pageReply(purchaseRows)],
  })
  await p.initialShow
  await p.settle()

  assert.equal(p.liveState.value, 'ready')
  assert.equal(p.liveTab.value, 'cards')
  assert.deepEqual(p.paths(), ['session/role', 'pass_cards'])
  assert.ok(p.calls.every(c => c.method === 'GET'))
  assert.equal(p.writes.length, 0)
  assert.equal(p.calls[1].data, undefined)

  // Card status, groups (no 可用), distinct activate_by vs expires_at, no ownership labels
  assert.deepEqual(plain(p.liveCards.value.map(c => c.statusLabel)), [
    '未激活', '生效中', '已冻结', '赠送中', '已过期', '已用完', '已退卡',
  ])
  assert.equal(p.liveCards.value[0].activateByLabel, '2027-02-01 10:00')
  assert.equal(p.liveCards.value[0].activatedAtLabel, '')
  assert.equal(p.liveCards.value[0].expiresAtLabel, '')
  assert.equal(p.liveCards.value[0].periodFallback, '暂未激活')
  assert.deepEqual(plain(p.liveCards.value[0].groups), [
    { title: '半天陪诊', units: 3, remaining: 3 },
    { title: '代办取药', units: 2, remaining: 0 },
  ])
  assert.equal(p.liveCards.value[1].activateByLabel, '2027-01-31 23:59')
  assert.equal(p.liveCards.value[1].expiresAtLabel, '2027-12-29 09:00')
  assert.equal(p.liveCards.value[6].periodFallback, '暂未设置期限')
  assert.equal(p.liveCards.value[6].ended, true)
  assert.doesNotMatch(JSON.stringify(p.liveCards.value), /可用|本人购买|好友赠送|永久有效|首用激活/)

  // Switch to purchases tab; loads independently
  await p.liveSelectTab('purchases')
  await p.settle()
  assert.deepEqual(p.paths(), ['session/role', 'pass_cards', 'pass_purchases'])
  assert.equal(p.liveTab.value, 'purchases')

  const ps = p.livePurchases.value
  assert.equal(ps.length, 8)
  assert.equal(ps[0].number, longNumber)
  assert.equal(ps[0].createdLabel, '2026-12-30 00:05')
  assert.equal(ps[0].stateLabel, '待付款')
  assert.equal(ps[0].dueAmount, '¥199.05')
  assert.equal(ps[0].paidKnown, false)
  assert.equal(ps[0].paidAmount, null)
  assert.equal(ps[0].paidText, '暂无实付记录')
  assert.equal(ps[0].refundText, '无退款')

  assert.equal(ps[1].dueAmount, '¥0.50')
  assert.equal(ps[1].paidKnown, false)

  // paid === 0 strictly differs from paid === null
  assert.equal(ps[2].stateLabel, '已支付')
  assert.equal(ps[2].dueAmount, '¥0')
  assert.equal(ps[2].paidKnown, true)
  assert.equal(ps[2].paidAmount, '¥0')
  assert.equal(ps[2].paidText, '实付 ¥0')

  assert.equal(ps[3].stateLabel, '已结束')
  assert.equal(ps[3].refundText, '部分退款 · 已退 ¥30.05')

  assert.equal(ps[4].stateLabel, '已退款')
  assert.equal(ps[4].refundText, '全额退款 · 已退 ¥88')

  // MAX_SAFE_INTEGER preserved without float rounding; reconcile distinguishes null vs known paid
  assert.equal(ps[5].stateLabel, '待核账')
  assert.equal(ps[5].dueAmount, '¥90071992547409.91')
  assert.equal(ps[5].paidKnown, false)
  assert.equal(ps[5].paidText, '实付待核实')
  assert.ok(ps[5].reconcileNote)

  assert.equal(ps[6].paidKnown, true)
  assert.equal(ps[6].paidAmount, '¥298')
  assert.equal(ps[6].refundText, '退款处理中 · 已退 ¥0')

  assert.equal(ps[7].refundText, '退款处理中 · 已退 ¥50.50')
  assert.doesNotMatch(JSON.stringify(ps), /当前持有|已赠出|本人持卡/)
})

test('购买页的记录链接仅凭 tab=purchases 直达购卡记录', async () => {
  const p = mountLiveCards({ query: { tab: 'purchases' }, replies: [ok(buyer), pageReply([makePurchase(5)])] })
  await p.initialShow
  await p.settle()
  assert.equal(p.liveTab.value, 'purchases')
  assert.deepEqual(p.paths(), ['session/role', 'pass_purchases'])
  assert.deepEqual(plain(p.livePurchases.value.map(x => x.id)), [5])
})

test('单卡用量按分组原值读取，退款扣减与预约退回次数分开', async () => {
  const scope = cardScope(3)
  Object.assign(scope.groups[0], { units: 6, remaining: 1, used: 2, held: 1, refunded: 2 })
  const p = mountLiveCards({ replies: [ok(buyer), pageReply([makeCard(3)]), ok(scope)] })
  await p.initialShow
  await p.liveToggleExpand('cards', 3)
  assert.equal(p.liveScope.value.groups[0].counts, '已用 2 次 · 占用 1 次 · 退款扣减 2 次')
  assert.equal(p.liveCards.value[0].groups[0].remaining, 1)
})

test('a late scope response cannot disclose holdings after switching to purchase history', async () => {
  const later = delayed(ok(cardScope(3)))
  const p = mountLiveCards({ replies: [ok(buyer), pageReply([makeCard(3)]), later.handler, pageReply([])] })
  await p.initialShow
  const flight = p.liveToggleExpand('cards', 3)
  await later.started
  await p.liveSelectTab('purchases')
  later.release()
  await flight
  assert.equal(p.liveScope.value, null)
  assert.equal(p.liveExpandedId.value, null)
})

test('independent cursors, deduplication, error preservation, retry, truthful empty, and stable-ID disclosure', async () => {
  const cardTail = delayed(pageReply([makeCard(10), makeCard(9)], null))
  const p = mountLiveCards({
    replies: [
      ok(buyer),
      pageReply(twentyCards(30), 11),
      ok(cardScope(11)),
      offline,
      cardTail.handler,
      pageReply(twentyPurchases(70), 51),
      pageReply([makePurchase(50), makePurchase(49)], null),
    ],
  })
  await p.initialShow
  await p.settle()

  assert.equal(p.liveCards.value.length, 20)
  assert.equal(p.liveCardsPage.value.cursor, 11)
  assert.equal(p.liveCardsPage.value.hasMore, true)

  // Stable-ID disclosure ignores unlisted IDs and persists across load-more
  p.liveToggleExpand('cards', 999)
  assert.equal(p.liveExpandedId.value, null)
  await p.liveToggleExpand('cards', 11)
  assert.equal(p.liveScope.value.groups[0].counts, '已用 0 次 · 占用 1 次 · 退款扣减 0 次')
  assert.match(p.liveScope.value.groups[0].services, /门诊全程陪诊 240 分钟/)
  assert.equal(p.liveExpandedId.value, 11)

  // Next-page failure preserves rows, blocks raw backend error, and prevents reachBottom auto-spam
  await p.reachBottom()
  await p.settle()
  assert.equal(p.liveCards.value.length, 20)
  assert.equal(p.liveCardsPage.value.cursor, 11)
  assert.equal(p.liveCardsPage.value.error, '更多套餐卡加载失败，点击重试')
  assert.doesNotMatch(p.liveCardsPage.value.error, /SECRET|内部/)
  await p.reachBottom()
  assert.deepEqual(p.dataPaths(), ['pass_cards', 'pass_cards/11', 'pass_cards'])

  // Manual retry sends same cursor and ignores concurrent duplicate tap
  const retry = p.liveLoadMore('cards')
  await cardTail.started
  await p.liveLoadMore('cards')
  cardTail.release()
  await retry
  await p.settle()
  assert.equal(p.liveCards.value.length, 22)
  assert.equal(p.liveCardsPage.value.hasMore, false)
  assert.equal(p.liveExpandedId.value, 11)
  assert.deepEqual(plain(p.calls.slice(3, 5).map(c => c.data)), [{ before_id: 11 }, { before_id: 11 }])

  // Switching tabs clears expandedId and keeps separate purchase cursor
  await p.liveSelectTab('purchases')
  await p.settle()
  assert.equal(p.liveExpandedId.value, null)
  assert.equal(p.livePurchases.value.length, 20)
  assert.equal(p.livePurchasesPage.value.cursor, 51)
  p.liveToggleExpand('purchases', 51)
  assert.equal(p.liveExpandedId.value, 51)
  await p.reachBottom()
  await p.settle()
  assert.deepEqual(plain(p.calls.at(-1).data), { before_id: 51 })
  assert.equal(p.livePurchases.value.length, 22)
  assert.equal(p.liveExpandedId.value, 51)

  // First-page 409 error maps cleanly (never fake empty) and retries to truthful empty
  const errCase = mountLiveCards({
    replies: [
      ok(buyer),
      { statusCode: 409, data: { code: 'pass_card_unavailable', message: 'RAW_CARD_ERR' } },
      pageReply([]),
      { statusCode: 409, data: { code: 'pass_purchase_unavailable', message: 'RAW_PURCHASE_ERR' } },
      pageReply([]),
    ],
  })
  await errCase.initialShow
  await errCase.settle()
  assert.equal(errCase.liveCardsPage.value.loaded, false)
  assert.equal(errCase.liveCardsPage.value.error, '套餐卡服务暂不可用')
  assert.doesNotMatch(errCase.liveCardsPage.value.error, /RAW_CARD_ERR/)
  await errCase.liveLoadMore('cards')
  await errCase.settle()
  assert.equal(errCase.liveCardsPage.value.loaded, true)
  assert.equal(errCase.liveCards.value.length, 0)

  await errCase.liveSelectTab('purchases')
  await errCase.settle()
  assert.equal(errCase.livePurchasesPage.value.loaded, false)
  assert.equal(errCase.livePurchasesPage.value.error, '购卡记录暂不可用')
  await errCase.liveLoadMore('purchases')
  await errCase.settle()
  assert.equal(errCase.livePurchasesPage.value.loaded, true)
  assert.equal(errCase.livePurchases.value.length, 0)
})

test('deliberate tab reordering and interrupted page-2 loads discard stale async results', async () => {
  const slowCards1 = delayed(pageReply([makeCard(99)]))
  const slowPurchases1 = delayed(pageReply([makePurchase(88)]))
  const freshCards2 = delayed(pageReply([makeCard(1)]))

  const p = mountLiveCards({
    replies: [ok(buyer), slowCards1.handler, slowPurchases1.handler, freshCards2.handler],
  })
  await slowCards1.started
  assert.equal(p.liveState.value, 'ready')

  // Switch cards -> purchases -> cards while earlier requests are still in flight
  const toPurchases = p.liveSelectTab('purchases')
  await slowPurchases1.started
  const backToCards = p.liveSelectTab('cards')
  await freshCards2.started

  freshCards2.release()
  await backToCards
  await p.settle()
  assert.deepEqual(plain(p.liveCards.value.map(c => c.id)), [1])

  // Stale responses must not overwrite active tab or pollute inactive tab
  slowCards1.release()
  slowPurchases1.release()
  await Promise.all([p.initialShow, toPurchases])
  await p.settle()
  assert.deepEqual(plain(p.liveCards.value.map(c => c.id)), [1])
  assert.equal(p.livePurchases.value.length, 0)
  assert.equal(p.livePurchasesPage.value.loaded, false)

  // Interrupted page-2 load keeps page-1 items & cursor intact and ignores late page-2 reply
  const slowMore = delayed(pageReply([makeCard(10)]))
  const p2 = mountLiveCards({
    replies: [ok(buyer), pageReply(twentyCards(30), 11), slowMore.handler, pageReply([makePurchase(5)])],
  })
  await p2.initialShow
  await p2.settle()
  const moreReq = p2.liveLoadMore('cards')
  await slowMore.started
  await p2.liveSelectTab('purchases')
  await p2.settle()
  slowMore.release()
  await moreReq
  await p2.settle()
  assert.equal(p2.liveCards.value.length, 20)
  assert.equal(p2.liveCardsPage.value.cursor, 11)
  assert.equal(p2.liveCardsPage.value.loading, false)
  assert.deepEqual(plain(p2.livePurchases.value.map(x => x.id)), [5])
})

test('cold deep links, guest, staff, disabled/inconclusive config, and transient config refresh during checkAppAccess', async () => {
  for (const query of [
    { user_no: 'b' },
    { card: '10' },
    { card_id: '10' },
    { id: '1' },
    { key: 'gift_tok' },
    { gift_token: 'tok' },
    { plan: 'three' },
    { tab: 'mine' },
    { tab: 'gift' },
    { tab: 'cards' },
    { tab: 'purchases', id: '1' },
  ]) {
    const p = mountLiveCards({ query, replies: [ok(buyer), pageReply([])] })
    await p.initialShow
    await p.settle()
    assert.equal(p.liveState.value, 'blocked')
    assert.equal(p.calls.length, 0)
  }

  const guest = mountLiveCards({ saved: null, profile: null })
  await guest.initialShow
  await guest.settle()
  assert.equal(guest.liveState.value, 'guest')
  assert.equal(guest.calls.length, 0)

  const worker = mountLiveCards({ replies: [ok(staff)] })
  await worker.initialShow
  await worker.settle()
  assert.equal(worker.liveState.value, 'role_denied')
  assert.deepEqual(worker.paths(), ['session/role'])

  const disabled = mountLiveCards({ configStatus: 'disabled' })
  await disabled.initialShow
  await disabled.settle()
  assert.equal(disabled.liveState.value, 'blocked')
  assert.equal(disabled.calls.length, 0)

  // Inconclusive config -> recoverable error, zero data calls
  const inconclusive = mountLiveCards({ configStatus: 'error', replies: [ok(buyer), pageReply([])] })
  await inconclusive.initialShow
  await inconclusive.settle()
  assert.equal(inconclusive.liveState.value, 'error')
  assert.equal(inconclusive.liveCanRetry.value, true)
  assert.equal(inconclusive.calls.length, 0)

  // Transient loading -> ready during checkAppAccess must NOT abort bootstrap
  const refreshing = mountLiveCards({
    replies: [ok(buyer), pageReply([makeCard(1)]), pageReply([makeCard(2)])],
    checkAppAccess: async (status, flush) => {
      status.value = 'loading'
      flush()
      await tick()
      status.value = 'ready'
      flush()
    },
  })
  await refreshing.initialShow
  await refreshing.settle()
  assert.equal(refreshing.liveState.value, 'ready')
  assert.deepEqual(plain(refreshing.liveCards.value.map(c => c.id)), [1])
})

test('account/app/role/renewal/hide/unload invalidations clear data and reload fresh on return', async () => {
  // Pre-existing unverifiedRenewals triggers readProfile() before reading role/cards
  const preRenew = mountLiveCards({
    unverifiedRenewals: 1,
    profile: { user_no: 'a' },
    replies: [ok({ user_no: 'a' }), ok(buyer), pageReply([makeCard(7)])],
  })
  await preRenew.initialShow
  await preRenew.settle()
  assert.deepEqual(preRenew.paths(), ['me', 'session/role', 'pass_cards'])
  assert.deepEqual(plain(preRenew.liveCards.value.map(c => c.id)), [7])

  // hide discards in-flight request; returning via show reloads fresh
  const first = delayed(pageReply([makeCard(1)]))
  const ret = mountLiveCards({ replies: [ok(buyer), first.handler, pageReply([makeCard(2)])] })
  await first.started
  ret.hide()
  await ret.settle()
  assert.equal(ret.liveCards.value.length, 0)
  const second = ret.show()
  await second
  await ret.settle()
  first.release()
  await ret.initialShow
  await ret.settle()
  assert.deepEqual(plain(ret.liveCards.value.map(c => c.id)), [2])

  // Each invalidation kills in-flight data and blocks the page
  const mutations = [
    m => { m.app.value = 'testB'; m.flush() },
    m => { m.profile.value = { user_no: 'b' }; m.flush() },
    m => { m.configurationStatus.value = 'disabled'; m.flush() },
    m => { m.unverifiedRenewals.value++; m.flush() },
    m => m.signOut(),
    m => m.unload(),
  ]
  for (const mutate of mutations) {
    const slow = delayed(pageReply([makeCard(5)]))
    const m = mountLiveCards({ replies: [ok(buyer), slow.handler] })
    await slow.started
    await mutate(m)
    await m.settle()
    slow.release()
    await m.initialShow
    await m.settle()
    assert.equal(m.liveState.value, 'blocked')
    assert.equal(m.liveCards.value.length, 0)
    assert.equal(m.livePurchases.value.length, 0)
  }

  // Re-reading session role with a new role_version blocks the page and clears data
  const roleChange = mountLiveCards({
    replies: [
      ok(buyer),
      pageReply([makeCard(3)]),
      ok({ ...buyer, role_version: 'c'.repeat(64) }),
    ],
  })
  await roleChange.initialShow
  await roleChange.settle()
  assert.equal(roleChange.liveCards.value.length, 1)
  await roleChange.readSessionRole()
  roleChange.flush()
  roleChange.liveToggleExpand('cards', 3)
  assert.equal(roleChange.liveState.value, 'blocked')
  assert.equal(roleChange.liveCards.value.length, 0)
  assert.equal(roleChange.liveExpandedId.value, null)
})
