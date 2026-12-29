import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential, expired } from './account-runtime.mjs'

const T1 = '2026-12-29T02:00:00.000Z'
const T2 = '2027-01-29T02:00:00.000Z'
const NAMES = 'readMembershipBenefits,readCouponScope,readPassCardScope'

const baseCoupon = (id = 5, overrides = {}) => ({
  id,
  name: '示例满减券',
  minimum: 10000,
  discount: 2000,
  scope: 'category',
  points: true,
  status: 'available',
  starts_at: T1,
  expires_at: T2,
  scope_names: ['门诊陪同', '门诊陪同'],
  plan_ids: [],
  ...overrides,
})

const baseCard = (id = 9, overrides = {}) => ({
  id,
  name: '示例次卡',
  status: 'active',
  activation: 'first',
  days: 90,
  activate_by: T2,
  activated_at: T1,
  expires_at: T2,
  groups: [
    {
      title: '基础陪同',
      units: 5,
      remaining: 2,
      held: 1,
      used: 1,
      refunded: 1,
      duration_minutes: 60,
      services: [{ name: '门诊陪同', duration_minutes: 60 }],
    },
    {
      title: '灵活项目',
      units: 2,
      remaining: 2,
      held: 0,
      used: 0,
      refunded: 0,
      duration_minutes: null,
      services: [
        { name: '代取报告', duration_minutes: 30 },
        { name: '入院办理', duration_minutes: 90 },
      ],
    },
  ],
  ...overrides,
})

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('benefit-scopes', NAMES, replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('projects membership benefits coupon scope and pass card scope stripping extras', async () => {
  const fullItems = Array.from({ length: 20 }, (_, i) => ({
    id: 100 - i, name: '服务' + i, minimum: 10000, discount: 1500, internal: true,
  }))
  const rawNames = ['门诊陪同', '门诊陪同']
  const rawPlans = [3, 7]
  const rawCard = baseCard(9, { buyer_id: 99, ticket: 'drop' })
  rawCard.groups[0].code = 'secret'
  rawCard.groups[0].services[0].service_id = 12

  const rt = runtimeFor([
    ok({ area_id: 23, level: { name: '金卡', minimum: 10000, discount: 1000, extra: 1 }, items: fullItems, next_before_id: 81, debug: true }),
    ok({ area_id: 23, level: { name: '普卡', minimum: null, discount: null }, items: [], next_before_id: null }),
    ok(baseCoupon(5, { scope: 'all', scope_names: ['门诊陪同'], plan_ids: [], extra: 'drop' })),
    ok(baseCoupon(6, { scope_names: rawNames, owner_id: 1 })),
    ok(baseCoupon(7, { scope: 'plans', scope_names: [], plan_ids: rawPlans })),
    ok(rawCard),
  ])

  const page1 = await rt.readMembershipBenefits(23)
  assert.equal(page1.items.length, 20)
  assert.equal(page1.next_before_id, 81)
  assert.deepEqual(plain(page1.level), { name: '金卡', minimum: 10000, discount: 1000 })
  assert.deepEqual(plain(page1.items[0]), { id: 100, name: '服务0', minimum: 10000, discount: 1500 })

  const page2 = await rt.readMembershipBenefits(23, 81)
  assert.deepEqual(plain(page2), { area_id: 23, level: { name: '普卡', minimum: null, discount: null }, items: [], next_before_id: null })

  assert.deepEqual(plain(await rt.readCouponScope(5)), baseCoupon(5, { scope: 'all', scope_names: ['门诊陪同'], plan_ids: [] }))
  const catCoupon = await rt.readCouponScope(6)
  assert.deepEqual(plain(catCoupon), baseCoupon(6))
  catCoupon.scope_names.push('篡改')
  assert.deepEqual(rawNames, ['门诊陪同', '门诊陪同'])

  const planCoupon = await rt.readCouponScope(7)
  assert.deepEqual(plain(planCoupon), baseCoupon(7, { scope: 'plans', scope_names: [], plan_ids: [3, 7] }))
  planCoupon.plan_ids.push(99)
  assert.deepEqual(rawPlans, [3, 7])

  const card = await rt.readPassCardScope(9)
  assert.deepEqual(plain(card), baseCard(9))
  card.groups[0].services.push({ name: '改', duration_minutes: 60 })
  assert.equal(rawCard.groups[0].services.length, 1)

  assert.match(rt.calls[0].url, /\/membership\/benefits\?area_id=23$/)
  assert.match(rt.calls[1].url, /\/membership\/benefits\?area_id=23&before_id=81$/)
  assert.match(rt.calls[2].url, /\/coupons\/5$/)
  assert.match(rt.calls[5].url, /\/pass_cards\/9$/)
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid arguments before sending requests', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.readMembershipBenefits())
  await assert.rejects(() => rt.readMembershipBenefits(0))
  await assert.rejects(() => rt.readMembershipBenefits(23, 0))
  await assert.rejects(() => rt.readMembershipBenefits(23, null, 1))
  await assert.rejects(() => rt.readCouponScope(0))
  await assert.rejects(() => rt.readCouponScope(5, 1))
  await assert.rejects(() => rt.readPassCardScope('9'))
  await assert.rejects(() => rt.readPassCardScope(9, 1))
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed responses across all three endpoints', async () => {
  const item20 = Array.from({ length: 20 }, (_, i) => ({ id: 50 - i, name: '项', minimum: 100, discount: 50 }))
  const badMemberships = [
    { area_id: 24, level: { name: '金卡', minimum: null, discount: null }, items: [], next_before_id: null },
    { area_id: 23, level: { name: '金卡', minimum: 1000, discount: null }, items: [], next_before_id: null },
    { area_id: 23, level: { name: '金卡', minimum: 100, discount: 101 }, items: [], next_before_id: null },
    { area_id: 23, level: { name: '金卡', minimum: null, discount: null }, items: new Array(1), next_before_id: null },
    { area_id: 23, level: { name: '金卡', minimum: null, discount: null }, items: [{ id: 10, name: '项', minimum: 100, discount: 50 }, { id: 10, name: '项', minimum: 100, discount: 50 }], next_before_id: null },
    { area_id: 23, level: { name: '金卡', minimum: null, discount: null }, items: [{ id: 10, name: '项', minimum: 100, discount: 50 }], next_before_id: 10 },
    { area_id: 23, level: { name: '金卡', minimum: null, discount: null }, items: item20, next_before_id: 30 },
  ]
  const badCoupons = [
    baseCoupon(5, { scope: 'all', scope_names: [] }),
    baseCoupon(6),
    baseCoupon(5, { scope: 'other' }),
    baseCoupon(5, { status: 'unknown' }),
    baseCoupon(5, { scope: 'category', scope_names: [] }),
    baseCoupon(5, { scope: 'category', plan_ids: [1] }),
    baseCoupon(5, { scope: 'plans', scope_names: ['错'], plan_ids: [1] }),
    baseCoupon(5, { scope: 'plans', scope_names: [], plan_ids: [1, 1] }),
    baseCoupon(5, { scope_names: new Array(1) }),
    baseCoupon(5, { starts_at: T2, expires_at: T1 }),
  ]
  const dupTitleCard = baseCard(9, { groups: [baseCard().groups[0], baseCard().groups[0]] })
  const badSumCard = baseCard(9)
  badSumCard.groups[0].remaining = 3
  const badDurCard = baseCard(9)
  badDurCard.groups[0].services[0].duration_minutes = 45
  const badCards = [
    baseCard(10),
    dupTitleCard,
    badSumCard,
    badDurCard,
    baseCard(9, { groups: new Array(1) }),
    baseCard(9, { status: 'other' }),
    baseCard(9, { activation: 'later' }),
  ]

  const replies = [...badMemberships, ...badCoupons, ...badCards].map(ok)
  const rt = runtimeFor(replies)
  for (let i = 0; i < badMemberships.length; i += 1) {
    await assert.rejects(() => rt.readMembershipBenefits(23), /会员权益未获确认/)
  }
  for (let i = 0; i < badCoupons.length; i += 1) {
    await assert.rejects(() => rt.readCouponScope(5), /优惠券范围未获确认/)
  }
  for (let i = 0; i < badCards.length; i += 1) {
    await assert.rejects(() => rt.readPassCardScope(9), /次卡适用范围未获确认/)
  }
  assert.equal(rt.writes.length, 0)
})

test('blocks guest handles expired 401 server errors and late response on account switch', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readCouponScope(5), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const errRt = runtimeFor([
    expired,
    { statusCode: 404, data: {} },
    { statusCode: 422, data: { code: 'area_unavailable' } },
    { statusCode: 409, data: { code: 'benefit_scope_unavailable' } },
  ])
  await assert.rejects(() => errRt.readMembershipBenefits(23))
  await assert.rejects(() => errRt.readCouponScope(5))
  await assert.rejects(() => errRt.readMembershipBenefits(23))
  await assert.rejects(() => errRt.readPassCardScope(9))

  const gate = delayed(ok(baseCoupon(5)))
  const switching = runtimeFor([gate.handler])
  const pending = switching.readCouponScope(5)
  await gate.started
  switching.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(() => pending, /账号已切换/)
  assert.equal(switching.writes.length, 0)
})
