import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'
import { credential, delayed, ok, plain } from './account-runtime.mjs'

const tick = () => new Promise(resolve => setImmediate(resolve))
const strip = text => text.replace(/^[ \t]*\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif.*$/gm, '')
function evaluate(file, context, names) {
  const code = strip(readFileSync(new URL('../' + file, import.meta.url), 'utf8'))
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', context, { filename: file })
}
const buyer = { status: 1, role: 'user', role_version: 'a'.repeat(64), can_enter: true }
const offline = new Error('offline')
const NUMBER = '261229000041'
const memberOffer = { target: 'silver', title: '安心银卡', plan: 'silver', mode: 'full', price: 6900, credit: 0, due: 6900, revision: 'r1' }
const membership = { level: { code: 'basic', name: '普通' }, source: 'basic', progress: { amount: 0, count: 0 },
  basis: 'count', next_level: null, remaining: null, offers: [memberOffer] }
const { plan, revision, ...quotedOffer } = memberOffer
const memberQuote = { offer: quotedOffer, confirmation: 'member-proof' }
const created = { id: 41, number: NUMBER, title: '安心银卡', state: 'created', price: 6900, credit: 0, due: 6900 }
const memberRow = (state, extra = {}) => ({ ...created, state, paid: null, refunded: 0, refund_status: 'none',
  created_at: '2026-12-29T16:05:00.000Z', ...extra })
const payment = (state, retry_allowed = false) => ({ id: 41, number: NUMBER, due: 6900, state, retry_allowed })
const checkout = () => ({ id: 41, number: NUMBER, state: 'paying', due: 6900,
  expires_at: new Date(Date.now() + 600000).toISOString(),
  payment_params: { timeStamp: String(Math.floor(Date.now() / 1000)), nonceStr: 'a'.repeat(32),
    package: 'prepay_id=wx1', signType: 'HMAC-SHA256', paySign: 'A'.repeat(64) } })

const areas = { areas: [{ id: 5, name: '甲区', path: '甲市 / 甲区', hot: false }], current_area_id: 5,
  can_switch: false, needs_selection: false }
const passOffer = { id: 41, version: 0, name: '三次卡', price_cents: 42000, activation: 'first', days: 180,
  activate_days: 60, gift: true, groups: [{ title: '门诊', units: 3, duration_minutes: null,
    services: [{ id: 12, name: '陪同复诊', duration_minutes: 120, price_cents: 18000 }] }] }
const offerPage = { area_id: 5, items: [passOffer], next_before_id: null }
const coupon = { id: 13, name: '套餐券', minimum: 0, discount: 3000, scope: 'plans', points: true, status: 'available',
  starts_at: '2020-01-01T00:00:00.000Z', expires_at: '2099-01-01T00:00:00.000Z' }
const passQuote = (due, extra = {}) => ({ area_id: 5, offer: passOffer, coupon_id: null, discount_cents: 0,
  points: 42000 - due, offset_cents: 42000 - due, due_cents: due, ...extra })
const passProof = 'b'.repeat(64)
const couponScope = (row, plan_ids) => ok({ ...row, scope_names: [], plan_ids })
const passLoad = () => [ok(buyer), ok(areas), ok(offerPage), ok({ available: 50000 }),
  ok({ items: [coupon], next_before_id: null }), couponScope(coupon, [41])]

function mount({ query = { kind: 'member' }, replies = [], saved = credential('a'), cashier = 'success' } = {}) {
  const queue = [...replies]
  const calls = [], redirects = [], cashiers = [], writes = [], hooks = {}, watchers = []
  const ref = initial => {
    let inner = initial
    return {
      get value() { return inner },
      set value(next) { if (Object.is(inner, next)) return; inner = next; watchers.forEach(run => run()) },
    }
  }
  const watch = (source, handler) => {
    const list = Array.isArray(source) ? source : [source]
    const read = () => list.map(item => typeof item === 'function' ? item() : item.value)
    let previous = read()
    watchers.push(() => {
      const next = read()
      if (next.every((value, i) => Object.is(value, previous[i]))) return
      previous = next
      handler()
    })
  }
  const app = ref('testA'), configurationStatus = ref('ready')
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => saved, setStorageSync: (_, data) => writes.push(data), removeStorageSync() {}, showToast() {},
    login: async () => ({ code: 'test' }),
    redirectTo: ({ url }) => redirects.push(url),
    requestPayment(options) {
      cashiers.push(options)
      if (cashier === 'success') options.success({})
      else if (cashier === 'cancel') options.fail({ errMsg: 'requestPayment:fail cancel' })
    },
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
  // config/api.js 不在本测试范围，这里只提供地址拼接。
  const api = { API_ORIGIN: 'https://buy.invalid', buildApiUrl: (id, path) => 'https://buy.invalid/' + id + '/' + path }
  const parts = evaluate('request/photo-parts.js', { uni }, 'photoParts')
  const http = evaluate('request/http.js', { ...api, ...parts, uni }, 'wechatAppId, requestApp')
  const context = { ...api, ...http, uni, ref, shallowRef: ref, watch, configurationStatus,
    onAppDisabled() {}, pauseApp() {}, checkAppAccess: async () => {},
    onLoad: fn => { hooks.load = fn }, onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
  }
  const add = (file, names) => Object.assign(context, evaluate(file, { ...context }, names))
  const session = evaluate('store/session.js', { ...context, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, profile, sessionEndReason, isSessionAppCurrent, requestForUser, readProfile, readSessionRole, signOut, unverifiedRenewals, demoMode, currentBuyerRole, asBuyer')
  Object.assign(context, session)
  session.profile.value = saved ? { user_no: saved.user_no } : null
  add('request/account-page.js', 'readAccountItem, readAccountPage, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp')
  add('utils/wechat-pay.js', 'requestWechatPayment')
  add('request/cashier-params.js', 'cashierParams')
  add('request/areas.js', 'readServiceAreas, saveServiceArea')
  add('store/areas.js', 'serviceAreas, areaError, refreshServiceAreas, chooseServiceArea')
  add('request/coupons.js', 'readCoupons')
  add('request/points.js', 'readPoints')
  add('request/benefit-scopes.js', 'readCouponScope')
  add('request/membership.js', 'readMembership')
  add('request/membership-fees.js', 'quoteMembershipFee, confirmMembershipFee')
  add('request/membership-purchases.js', 'readMembershipPurchases')
  add('request/pass-offers.js', 'readPassOffers, quotePassOffer, previewPassCover, previewPassPurchase, confirmPassCover, confirmPassPurchase')
  add('request/pass-purchases.js', 'readPassPurchases')
  add('request/purchase-payments.js', 'queryMembershipPayment, queryPassPayment')
  add('request/purchase-checkout.js', 'payMembershipPurchase, payPassPurchase')
  add('pages/benefits/live-purchase-view.js', 'couponOption, memberCost, memberPlan, passCost, passPlan, purchaseCard, successState')
  const page = evaluate('pages/benefits/live-purchase.js', { ...context }, 'useLivePurchase').useLivePurchase()
  hooks.load(query)
  return {
    ...page, ...hooks, ...session, app, configurationStatus, calls, redirects, cashiers, writes,
    state: () => page.view.value,
    paths: () => calls.map(call => call.url.split('/testA/')[1]),
    left: () => queue.length,
  }
}
async function reviewMember(replies, options) {
  const p = mount({ replies: [ok(buyer), ok(membership), ok(memberQuote), ...replies], ...options })
  await p.show()
  await p.act('selectPlan', 'silver')
  await p.act('quote')
  assert.equal(p.state().stage, 'review')
  return p
}
async function orderMember(replies, options) {
  const p = await reviewMember([ok(created), ...replies], options)
  await p.act('confirm')
  assert.equal(p.state().stage, 'purchase')
  return p
}
const count = (p, pattern) => p.paths().filter(path => pattern.test(path)).length

test('route accepts only a kind and a positive history id', async () => {
  for (const query of [{}, { kind: 'card' }, { kind: 'member', id: '0' }, { kind: 'member', id: '1.5' },
    { kind: 'pass', price: '1' }, { kind: 'pass', user_no: 'b' }]) {
    const p = mount({ query })
    await p.show()
    assert.equal(p.state().stage, 'blocked')
    assert.equal(p.calls.length, 0)
  }
  const guest = mount({ saved: null })
  await guest.show()
  assert.equal(guest.state().stage, 'guest')
  assert.equal(guest.calls.length, 0)
})

test('membership is quoted, confirmed and paid in separate taps without exposing the proof', async () => {
  const p = await reviewMember([ok(created), ok(checkout()), ok(payment('active'))])
  assert.equal(p.cashiers.length, 0)
  assert.doesNotMatch(JSON.stringify(p.state()), /member-proof|role_version/)
  await Promise.all([p.act('confirm'), p.act('confirm')])
  assert.equal(count(p, /^membership_purchases$/), 1)
  assert.deepEqual(plain(p.calls.find(c => c.url.endsWith('/membership_purchases')).data), { confirmation: 'member-proof' })
  assert.equal(p.state().stage, 'purchase')
  assert.equal(p.cashiers.length, 0)
  await Promise.all([p.act('pay'), p.act('pay')])
  assert.equal(p.cashiers.length, 1)
  assert.equal(p.state().stage, 'done')
  assert.deepEqual(p.redirects, ['/pages/benefits/index?tab=member&records=1'])
  assert.equal(p.writes.length, 0)
})

test('cashier success is not proof: a pending backend result blocks paying until queried', async () => {
  const p = await orderMember([ok(checkout()), ok(payment('paying', true)), ok(payment('paying')),
    ok(payment('paying', true)), ok(checkout()), ok(payment('paying'))])
  await p.act('pay')
  assert.equal(p.state().purchase.canPay, false)
  assert.equal(p.redirects.length, 0)
  await p.act('pay')
  assert.equal(p.cashiers.length, 1)
  // 付款中状态本身不代表可以重付。
  await p.act('query')
  assert.equal(p.state().purchase.canPay, false)
  await p.act('pay')
  assert.equal(p.cashiers.length, 1)
  await p.act('query')
  assert.equal(p.state().purchase.canPay, true)
  await p.act('pay')
  assert.equal(p.cashiers.length, 2)
  assert.equal(count(p, /^membership_purchases$/), 1)
  const attempts = p.calls.filter(call => call.url.endsWith('/payment/checkout'))
  assert.deepEqual(plain(attempts.map(call => call.data)), [{ number: NUMBER }, { number: NUMBER }])
})

test('a cancelled cashier only reopens payment on explicit eligibility, and a lost query withdraws it', async () => {
  const busy = await orderMember([ok(checkout()), ok(payment('paying'))], { cashier: 'cancel' })
  await busy.act('pay')
  assert.equal(busy.state().purchase.canPay, false)
  await busy.act('pay')
  assert.equal(busy.cashiers.length, 1)

  const open = await orderMember([ok(checkout()), ok(payment('paying', true)), offline], { cashier: 'cancel' })
  await open.act('pay')
  assert.equal(open.state().purchase.canPay, true)
  await open.act('query')
  assert.equal(open.state().purchase.canPay, false)
})

test('returning after the cashier never unlocks payment from the automatic check', async () => {
  const late = delayed(ok(payment('paying', true)))
  const p = await orderMember([ok(checkout()), late.handler,
    ok({ items: [memberRow('paying')], next_before_id: null }), ok(payment('paying', true))])
  const paying = p.act('pay')
  await late.started
  p.hide()
  const showing = p.show()
  late.release()
  await Promise.all([paying, showing])
  assert.equal(p.state().purchase.canPay, false)
  assert.equal(p.cashiers.length, 1)
  assert.equal(p.left(), 0)
})

test('a reserved pass from history needs backend eligibility before it can be paid', async () => {
  const number = '270101205635'
  const row = { id: 62, number, name: '三次卡', state: 'reserved', due: 9000, paid: null, refunded: 0,
    refund_status: 'none', created_at: '2026-12-29T16:05:00.000Z' }
  const reply = retry_allowed => ok({ id: 62, number, due: 9000, state: 'reserved', retry_allowed })
  for (const eligible of [false, true]) {
    const p = mount({ query: { kind: 'pass', id: '62' },
      replies: [ok(buyer), ok({ items: [row], next_before_id: null }), reply(eligible)] })
    await p.show()
    assert.equal(p.state().purchase.canPay, eligible)
    assert.equal(p.cashiers.length, 0)
    assert.equal(p.left(), 0)
  }
  const lostQuery = mount({ query: { kind: 'pass', id: '62' },
    replies: [ok(buyer), ok({ items: [row], next_before_id: null }), offline] })
  await lostQuery.show()
  assert.equal(lostQuery.state().purchase.canPay, false)
})

test('only plan coupons for the selected pass are offered, across pages, and cleared on change', async () => {
  const other = { ...passOffer, id: 40, name: '另一套餐' }
  const wrong = { ...coupon, id: 50 }
  const general = Array.from({ length: 19 }, (_, i) => ({ ...coupon, id: 49 - i, scope: 'all' }))
  const p = mount({ query: { kind: 'pass' }, replies: [ok(buyer), ok(areas),
    ok({ area_id: 5, items: [passOffer, other], next_before_id: null }), ok({ available: 50000 }),
    ok({ items: [wrong, ...general], next_before_id: 31 }), couponScope(wrong, [40]),
    ok({ items: [coupon], next_before_id: null }), couponScope(coupon, [41])] })
  const offered = () => plain(p.state().coupons.map(row => row.id))
  await p.show()
  await p.act('selectPlan', 41)
  assert.deepEqual(offered(), [])
  assert.equal(p.state().moreCoupons, true)
  await p.act('moreCoupons')
  assert.deepEqual(offered(), [13])
  for (const id of [50, 49]) await p.act('selectCoupon', id)
  assert.equal(p.state().couponId, null)
  await p.act('selectCoupon', 13)
  assert.equal(p.state().couponId, 13)
  await p.act('selectPlan', 41)
  assert.equal(p.state().couponId, 13)
  await p.act('selectPlan', 40)
  assert.equal(p.state().couponId, null)
  assert.deepEqual(offered(), [50])
  await p.act('selectCoupon', 13)
  assert.equal(p.state().couponId, null)
  assert.equal(p.left(), 0)
})

test('standalone comparison appears only when every service has the same price and duration', () => {
  const { passPlan } = evaluate('pages/benefits/live-purchase-view.js', {}, 'passPlan')
  const service = { id: 1, name: '陪诊', duration_minutes: 240, price_cents: 30000 }
  const offer = (services, price_cents = 162000) => ({ ...passOffer, price_cents,
    groups: [{ title: '门诊', units: 6, duration_minutes: null, services }] })
  assert.equal(passPlan(offer([service])).compare, '单独购买合计 ¥1800，套餐每次 ¥270，节省 ¥180')
  assert.equal(passPlan(offer([service, { ...service, id: 2 }])).compare, '单独购买合计 ¥1800，套餐每次 ¥270，节省 ¥180')
  assert.equal(passPlan(offer([service, { ...service, id: 2, price_cents: 20000 }])).compare, '')
  assert.equal(passPlan(offer([service, { ...service, id: 2, duration_minutes: 120 }])).compare, '')
  assert.equal(passPlan(offer([service], 180000)).compare, '')
  assert.equal(passPlan(offer([service], 190000)).compare, '')
})

test('a lost payment query is reconciled once and never re-collected', async () => {
  const p = await orderMember([ok(checkout()), offline, ok(payment('paying'))])
  await p.act('pay')
  assert.equal(count(p, /payment\/query$/), 2)
  assert.equal(count(p, /payment\/checkout$/), 1)
  assert.equal(p.state().purchase.canPay, false)
})

test('hiding behind the cashier keeps the backend check and restores from history', async () => {
  const late = delayed(ok(payment('active')))
  const p = await orderMember([ok(checkout()), late.handler,
    ok({ items: [memberRow('active', { paid: 6900 })], next_before_id: null })])
  const paying = p.act('pay')
  await late.started
  p.hide()
  assert.equal(p.state().purchase, null)
  const showing = p.show()
  late.release()
  await Promise.all([paying, showing])
  assert.equal(p.state().stage, 'done')
  assert.equal(p.redirects.length, 1)
  assert.equal(p.cashiers.length, 1)
  assert.equal(p.calls.at(-1).data.before_id, 42)
})

test('an uncertain confirmation is never replayed, while a rejected one needs a new quote', async () => {
  const lost = await reviewMember([offline])
  await lost.act('confirm')
  assert.equal(lost.state().stage, 'unknown')
  lost.hide()
  await lost.show()
  assert.equal(lost.state().stage, 'unknown')
  await lost.act('quote')
  assert.equal(count(lost, /^membership_purchases$/), 1)

  const refused = await reviewMember([{ statusCode: 409, data: { message: 'RAW_SECRET' } }])
  await refused.act('confirm')
  assert.equal(refused.state().stage, 'choose')
  assert.doesNotMatch(JSON.stringify(refused.state()), /RAW_SECRET/)
  await refused.act('confirm')
  assert.equal(count(refused, /^membership_purchases$/), 1)
})

test('a stale quote is dropped after hide and account change clears the page', async () => {
  const late = delayed(ok(memberQuote))
  const p = mount({ replies: [ok(buyer), ok(membership), late.handler] })
  await p.show()
  await p.act('selectPlan', 'silver')
  const quoting = p.act('quote')
  await late.started
  p.hide()
  late.release()
  await quoting
  assert.equal(p.state().cost, null)
  assert.deepEqual(plain(p.state().plans), [])

  const other = await reviewMember([])
  other.profile.value = { user_no: 'b' }
  assert.equal(other.state().stage, 'blocked')
  assert.equal(other.state().cost, null)
  await other.act('confirm')
  assert.equal(count(other, /^membership_purchases$/), 0)
})

test('reopening reads the exact owned record and refuses a different one', async () => {
  const found = mount({ query: { kind: 'member', id: '41' },
    replies: [ok(buyer), ok({ items: [memberRow('created')], next_before_id: null })] })
  await found.show()
  assert.equal(found.state().purchase.number, NUMBER)
  assert.equal(found.state().purchase.canPay, true)
  assert.equal(found.cashiers.length, 0)

  const missing = mount({ query: { kind: 'member', id: '42' },
    replies: [ok(buyer), ok({ items: [memberRow('created')], next_before_id: null })] })
  await missing.show()
  assert.equal(missing.state().stage, 'missing')
  assert.equal(missing.state().purchase, null)
})

test('pass purchase sends the chosen coupon and points, previews with a scoped key and confirms once', async () => {
  const price = passQuote(9000, { coupon_id: 13, discount_cents: 3000, points: 30000, offset_cents: 30000 })
  const p = mount({ query: { kind: 'pass' }, replies: [...passLoad(), ok(price), ok({ ...price, confirmation: passProof }),
    ok({ id: 62, number: '270101205635', state: 'reserved', due: 9000, expires_at: new Date(Date.now() + 600000).toISOString() })] })
  await p.show()
  assert.equal(p.state().usePoints, false)
  assert.equal(p.state().couponId, null)
  await p.act('selectPlan', 41)
  await p.act('togglePoints')
  await p.act('selectCoupon', 13)
  await p.act('quote')
  assert.equal(p.state().cost.due, '¥90')
  assert.doesNotMatch(JSON.stringify(p.state()), new RegExp(passProof))
  const preview = p.calls.find(c => c.url.endsWith('/purchase/preview'))
  assert.match(preview.data.key, /^purchase_[a-z0-9_]+$/)
  assert.equal(preview.data.coupon_id, 13)
  assert.equal(preview.data.use_points, true)
  await p.act('confirm')
  assert.equal(p.state().purchase.number, '270101205635')
  assert.equal(p.cashiers.length, 0)
  assert.equal(p.left(), 0)
})

test('full cover uses the cover action and returns to the cards page', async () => {
  const p = mount({ query: { kind: 'pass' }, replies: [...passLoad(), ok(passQuote(0)),
    ok({ ...passQuote(0), confirmation: passProof }),
    ok({ id: 62, number: '270101205634', offer_id: 41, card_id: 104, version: 1, status: 'covered',
      due_cents: 0, paid_cents: 0, covered_at: '2027-01-01T01:02:00.125Z' })] })
  await p.show()
  await p.act('selectPlan', 41)
  await p.act('togglePoints')
  await p.act('quote')
  assert.match(p.calls.at(-1).url, /\/cover\/preview$/)
  await p.act('confirm')
  assert.match(p.calls.at(-1).url, /\/pass_offers\/41\/cover$/)
  assert.deepEqual(p.redirects, ['/pages/benefits/cards?tab=purchases'])
})

test('changing a selection voids the reviewed price', async () => {
  const p = mount({ query: { kind: 'pass' }, replies: [...passLoad(), ok(passQuote(9000)),
    ok({ ...passQuote(9000), confirmation: passProof })] })
  await p.show()
  await p.act('selectPlan', 41)
  await p.act('togglePoints')
  await p.act('quote')
  await p.act('togglePoints')
  assert.equal(p.state().stage, 'choose')
  assert.equal(p.state().cost, null)
  await p.act('confirm')
  assert.equal(count(p, /\/purchase$/), 0)
})

test('production page script keeps preview stores out of the live build', () => {
  const page = readFileSync(new URL('../pages/benefits/purchase.vue', import.meta.url), 'utf8')
  const live = page.replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?#endif.*$/gm, '')
  assert.match(live, /useLivePurchase\(\)/)
  assert.doesNotMatch(live, /store\/local|@\/mock|utils\/settlement|benefits\.scss/)
})
