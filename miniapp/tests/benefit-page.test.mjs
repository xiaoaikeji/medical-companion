import test from 'node:test'
import assert from 'node:assert/strict'
import { plain, ok, delayed } from './account-runtime.mjs'
import { benefitPage, source, list, buyer } from './benefit-page.mjs'

const start = '2026-12-01T00:00:00.000Z', end = '2027-03-01T00:00:00.000Z'
const offer = { target: 'higher', title: '新等级', plan: 'v1', mode: 'difference',
  price: 12000, credit: 3000, due: 9000, revision: 'private' }
const member = { level: { code: 'basic', name: '基础会员' }, source: 'basic', progress: { amount: 3950, count: 2 },
  basis: 'count', next_level: { code: 'higher', name: '进阶', count: 5 }, remaining: 3, offers: [offer] }
const areas = ok({ areas: [{ id: 12, name: '甲区', path: '甲市 / 甲区', hot: true }],
  current_area_id: 12, can_switch: false, needs_selection: false })
const services = (items, cursor, name = '基础会员') => ok({ area_id: 12,
  level: { name, minimum: null, discount: null }, items, next_before_id: cursor })
const service = id => ({ id, name: '服务' + id, minimum: 9000, discount: 1200 })
const purchase = id => ({ id, title: '会费', number: String(100000000000 + id), state: 'active', price: 12000, credit: 3000,
  due: 9000, paid: 9000, refunded: 800, refund_status: 'partial', created_at: start })
const batch = id => ({ id, kind: 'grant', available: 1, held: 2, created_at: start, expires_at: null })
const operation = id => ({ id, kind: 'spend', amount: 8, balance_delta: -8, held_delta: -8, created_at: start })
const coupon = id => ({ id, name: '券' + id, scope: 'items', points: false, status: 'available', discount: 2100,
  minimum: 4000, starts_at: start, expires_at: end })
const activity = id => ({ ...coupon(id), version: 2, scope_names: ['服务'], days: 7, claim_from: null, claim_until: end })

test('只有公开升级方案和本人的待付会费能打开购买页，连点不重复跳转', async () => {
  const center = benefitPage({ tab: 'member' }, [ok(member), areas, services([], null)], 'B')
  await center.show()
  center.openPurchase(1)
  center.openPurchase()
  center.openPurchase()
  assert.deepEqual(center.navigation.map(x => x.url), ['/pages/benefits/purchase?kind=member'])
  const pending = { ...purchase(8), state: 'created', paid: null, refund_status: 'none', refunded: 0 }
  const history = benefitPage({ tab: 'member', records: '1' }, [list([pending, purchase(7)])])
  await history.show()
  for (const id of [7, 6, '8', 8, 8]) history.openPurchase(id)
  assert.deepEqual(history.navigation.map(x => x.url), ['/pages/benefits/purchase?kind=member&id=8'])
})
const twenty = make => Array.from({ length: 20 }, (_, i) => make(30 - i))
const offline = { statusCode: 503, data: { message: '内部错误原文' } }

test('发行页隔离预览依赖、交易与跨页操作，预览保留原入口', () => {
  const page = source('pages/benefits/index.vue')
  assert.doesNotMatch(page + source('pages/benefits/live.js'), /@\/mock|store\/(account|local|catalog)|utils\/benefits\.js|benefits\/cards|requestPayment|开发预览/)
  assert.match(page, /openPurchase\(order.id\)/)
  assert.match(source('pages/benefits/index.vue', true), /开发预览/)
  assert.doesNotMatch(source('pages/benefits/index.vue', true), /useBenefits.*from|benefit_more/)
  assert.equal((page.match(/<template v-(?:else-)?if="tab ===/g) || []).length, 3)
})

test('会员按原依据展示进度和差额，当前地区权益与购买记录各用自己的游标及身份', async () => {
  const page = benefitPage({}, [ok(member), list(twenty(purchase), 11), areas, services(twenty(service), 11),
    services([service(5)], null), list([purchase(8)])])
  await page.show()
  assert.equal(page.valid.value, true)
  assert.equal(page.member.value.name, '基础会员')
  assert.match(page.member.value.distance, /进阶.*3 次/)
  assert.equal(page.member.value.percent, 40)
  assert.equal(page.member.value.offers[0].due, '¥90')
  assert.doesNotMatch(JSON.stringify(page.member.value), /private|v1/)
  assert.equal(page.area.value.path, '甲市 / 甲区')
  assert.deepEqual(page.paths(), ['session/role', 'membership', 'membership_purchases', 'areas', 'membership/benefits?area_id=12'])
  await page.more('services')
  await page.more('fees')
  await page.more('fees')
  assert.equal(page.paths().at(-2), 'membership/benefits?area_id=12&before_id=11')
  assert.equal(page.calls.at(-2).header['X-Role-Version'], buyer.role_version)
  assert.deepEqual(plain(page.calls.at(-1).data), { before_id: 11 })
  assert.equal(page.fees.value.length, 21)
  assert.equal(page.pages.value.services.items.length, 21)
  assert.match(page.fees.value[0].refund, /部分退款.*¥8/)
  await page.expand('fees', 8)
  assert.equal(page.expandedId.value, 8)
  assert.ok(page.calls.every(c => c.method === 'GET'))
  assert.equal(page.writes.length, 0)
})

test('B 进入购买记录不触发费用试算，C 无下一自动等级不推断最高等级或其他地区权益', async () => {
  const amount = { ...member, basis: 'amount', next_level: { code: 'p', name: '进阶', amount: 4000 }, remaining: 50 }
  const page = benefitPage({ tab: 'member' }, [ok(amount), areas, services([], null)], 'B')
  await page.show()
  assert.match(page.member.value.distance, /¥0.50/)
  assert.deepEqual(plain(page.account.value), { name: '虚构用户', avatar: '' })
  assert.equal(page.paths().includes('membership_purchases'), false)
  page.openHistory()
  page.openHistory()
  assert.deepEqual(page.navigation.map(x => x.url), ['/pages/benefits/index?tab=member&records=1'])
  const c = benefitPage({}, [ok({ ...member, next_level: null, remaining: null }), list(),
    ok({ areas: [], current_area_id: null, needs_selection: false, can_switch: false })], 'C')
  await c.show()
  assert.equal(c.member.value.percent, null)
  assert.doesNotMatch(c.member.value.distance, /最高/)
  assert.equal(c.area.value, null)
  assert.ok(!c.paths().some(path => path.includes('benefits?')))
  const mismatch = benefitPage({}, [ok(member), list(), areas, services([service(1)], null, '其他等级')])
  await mismatch.show()
  assert.equal(mismatch.valid.value, false)
  assert.equal(mismatch.member.value, null)
})

test('记录页按状态筛选，金额零和未付款分开，翻页失败保留列表，重试同游标且不重复追加', async () => {
  const pending = { ...purchase(8), state: 'created', paid: null, refund_status: 'none', refunded: 0 }
  const free = { ...purchase(7), price: 3000, due: 0, paid: 0, refund_status: 'none', refunded: 0 }
  const tail = delayed(list([pending, free]))
  const page = benefitPage({ tab: 'member', records: '1' }, [list(twenty(purchase), 11), offline, tail.handler], 'B')
  await page.show()
  assert.equal(page.records.value, true)
  assert.deepEqual(page.paths(), ['session/role', 'membership_purchases'])
  await page.more('fees')
  assert.equal(page.pages.value.fees.error, true)
  assert.equal(page.fees.value.length, 20)
  const retry = page.more('fees')
  await tail.started
  await page.more('fees')
  tail.release()
  await retry
  assert.equal(page.fees.value.length, 22)
  assert.deepEqual(plain(page.calls.slice(-2).map(c => c.data)), [{ before_id: 11 }, { before_id: 11 }])
  page.selectFilter(1)
  assert.equal(page.fees.value.length, 1)
  assert.match(page.fees.value[0].paid, /暂无/)
  page.selectFilter(2)
  assert.equal(page.fees.value.length, 21)
  assert.equal(page.fees.value.at(-1).paid, '实付 ¥0')
})

test('积分不从批次猜可用余额，冻结未读全不报总数，冻结转抵扣与实际退回区分', async () => {
  const now = Date.now()
  const soon = { ...batch(9), created_at: new Date(now - 70000).toISOString(), expires_at: new Date(now + 86400000).toISOString() }
  const returned = { ...operation(9), kind: 'return', balance_delta: 3, held_delta: 0 }
  const page = benefitPage({ tab: 'points' }, [ok({ available: 5 }), list(twenty(operation), 11),
    list(twenty(batch), 11), list([soon]), list([returned])], 'B')
  await page.show()
  assert.equal(page.points.value, 5)
  assert.equal(page.frozen.value, null)
  assert.match(page.movements.value[0].note, /不重复/)
  assert.match(page.movements.value[0].change, /-8.*-8/)
  page.selectFilter(2)
  await page.more('batches')
  assert.equal(page.frozen.value, 42)
  assert.equal(page.lots.value.length, 1)
  assert.equal(page.lots.value[0].soon, true)
  page.selectFilter(0)
  await page.more('operations')
  assert.match(page.movements.value.at(-1).note, /实际入账 3 分/)
  assert.deepEqual(page.paths(), ['session/role', 'points', 'point_operations', 'point_batches', 'point_batches', 'point_operations'])
})

test('我的券与可领活动独立分页，持券范围按原券读取，错序详情、失效及套餐不拼名称', async () => {
  const plan = { ...coupon(7), scope: 'plans', status: 'held' }
  const first = delayed(ok({ ...coupon(11), scope_names: ['迟到的范围'], plan_ids: [] }))
  const ctx = benefitPage({ tab: 'coupons' }, [list(twenty(activity), 11), list(twenty(coupon), 11),
    list([activity(9)]), list([plan]), first.handler, ok({ ...plan, scope_names: [], plan_ids: [4, 5] }),
    ok({ ...coupon(12), status: 'used', scope_names: ['原服务'], plan_ids: [] }), offline])
  await ctx.show()
  assert.match(ctx.countText.value, /已加载/)
  await ctx.more('offers')
  await ctx.more('owned')
  assert.equal(ctx.countText.value, '可用 20 张')
  assert.equal(ctx.couponBlocks.value[0].tickets.length, 21)
  assert.equal(ctx.couponBlocks.value[0].tickets[0].period, '领取后 7 天有效')
  assert.equal(ctx.couponBlocks.value[1].tickets.at(-1).status, '已占用')
  await ctx.expand('owned', 80)
  const old = ctx.expand('owned', 11)
  await first.started
  await ctx.expand('owned', 7)
  first.release()
  await old
  assert.equal(ctx.scopeText.value, '指定套餐，共 2 款')
  assert.equal(ctx.calls.at(-1).header['X-Role-Version'], buyer.role_version)
  await ctx.expand('owned', 12)
  assert.equal(ctx.scopeText.value, '原服务')
  assert.equal(ctx.countText.value, '可用 19 张')
  await ctx.expand('owned', 13)
  assert.match(ctx.scopeText.value, /可重试/)
  assert.ok(ctx.calls.every(c => c.method === 'GET'))
})

test('失效、直达异常参数、人员身份、应用切换和隐藏都不能交付旧响应', async () => {
  for (const query of [{ tab: 'points', records: '1' }, { user_no: 'b' }, { tab: 'coupons', service: '3' }, { tab: 'bad' }]) {
    const ctx = benefitPage(query, [])
    await ctx.show()
    assert.equal(ctx.calls.length, 0)
  }
  const worker = benefitPage({}, [], 'A', { ...buyer, role: 'staff' })
  await worker.show()
  assert.equal(worker.valid.value, false)
  assert.deepEqual(worker.paths(), ['session/role'])
  for (const invalidate of [v => { v.app.value = 'testB' }, v => { v.signedIn.value = false },
    v => { v.configurationStatus.value = 'disabled' }, v => { v.profile.value = { user_no: 'b' } },
    v => v.changed(v.unverifiedRenewals), v => v.unload(), v => v.hide()]) {
    const reply = delayed(list([coupon(3)]))
    const ctx = benefitPage({ tab: 'coupons' }, [list([activity(2)]), reply.handler])
    const pending = ctx.show()
    await reply.started
    invalidate(ctx)
    ctx.changed()
    reply.release()
    await pending
    assert.equal(ctx.valid.value, false)
    assert.equal(ctx.pages.value.offers.items.length + ctx.pages.value.owned.items.length, 0)
    assert.equal(ctx.account.value, null)
  }
})

test('读取失败不伪装为空，旧响应不能覆盖返回后的名单，身份重新核实不续用原页', async () => {
  const first = delayed(list([purchase(1)]))
  const ctx = benefitPage({ records: '1' }, [first.handler, list([purchase(2)]), ok({ ...buyer, role_version: 'b'.repeat(64) })])
  const old = ctx.show()
  await first.started
  ctx.hide()
  await ctx.show()
  first.release()
  await old
  assert.equal(ctx.fees.value[0].id, 2)
  await ctx.readSessionRole()
  await ctx.expand('fees', 2)
  assert.equal(ctx.valid.value, false)
  assert.equal(ctx.fees.value.length, 0)
  const failure = benefitPage({ tab: 'points' }, [offline, ok({ available: 0 }), list(), offline, list()])
  await failure.show()
  assert.equal(failure.failed.value, true)
  assert.equal(failure.points.value, null)
  await failure.reload()
  assert.equal(failure.points.value, 0)
  assert.equal(failure.frozen.value, null)
  await failure.more('batches')
  assert.equal(failure.frozen.value, 0)
})
