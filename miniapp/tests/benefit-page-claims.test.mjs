import test from 'node:test'
import assert from 'node:assert/strict'
import { plain, ok, delayed, expired, credential } from './account-runtime.mjs'
import { benefitPage, buyer, list, source } from './benefit-page.mjs'

const start = '2026-12-02T00:00:00.000Z', end = '2026-12-09T00:00:00.000Z'
const terms = { name: '服务券', scope: 'items', points: true, minimum: 8000, discount: 1200 }
const offer = { ...terms, id: 11, version: 3, scope_names: ['取报告'], claim_from: null, claim_until: end,
  starts_at: start, expires_at: end, days: 7 }
const received = { ...terms, id: 102, status: 'available',
  starts_at: '2026-12-02T02:00:00.000Z', expires_at: '2026-12-09T02:00:00.000Z' }
const unrelated = { ...received, id: offer.id, name: offer.name }
const offline = { statusCode: 503, data: { message: '内部信息' } }
const offers = list([offer])
const owned = list([unrelated])
const rejected = code => ({ statusCode: 409, data: { code, message: '不展示服务端原文' } })
const writes = ctx => ctx.calls.filter(item => item.method === 'POST')
const row = ctx => ctx.couponBlocks.value.find(block => !block.owned)?.tickets[0]
function claim(ctx, item = row(ctx)) {
  return ctx.collect(item.id, item.version, item.visit)
}
async function open(replies, appearance = 'A', initial = offers) {
  const ctx = benefitPage({ tab: 'coupons' }, [initial, owned, ...replies], appearance)
  await ctx.show()
  return ctx
}

test('ABC 只从当前可领行主动领，回执按实际持有券号与期限回读，旧行与连点不能另领', async () => {
  assert.match(source('pages/benefits/index.vue'), /collect\(ticket.id, ticket.version, ticket.visit\)/)
  for (const theme of ['A', 'B', 'C']) {
    const pending = delayed(ok({ ...received, private: '不下发' }))
    const ctx = await open([pending.handler, offers, list([received, unrelated])], theme)
    const first = row(ctx)
    assert.match(first.claimPeriod, /预计.*截止领取/)
    assert.equal(first.action, '领取')
    for (const invalid of [{ ...first, id: 99 }, { ...first, version: 4 }, { ...first, visit: 0 }]) await claim(ctx, invalid)
    if (theme === 'B') {
      ctx.selectFilter(1)
      await claim(ctx, first)
      ctx.selectFilter(0)
    }
    assert.equal(writes(ctx).length, 0)
    const action = claim(ctx, first)
    await pending.started
    assert.equal(ctx.claiming.value, true)
    await claim(ctx, first)
    assert.equal(writes(ctx).length, 1)
    pending.release()
    await action
    const post = writes(ctx)[0]
    assert.ok(post.url.endsWith('/coupon_offers/11/claim'))
    assert.deepEqual(Object.keys(post.data).sort(), ['key', 'version'])
    assert.equal(post.data.version, 3)
    assert.match(post.data.key, /^[A-Za-z0-9_-]{1,64}$/)
    assert.deepEqual(ctx.paths().slice(-2), ['coupon_offers', 'coupons'])
    assert.match(ctx.claimNotice.value, /已领取.*可使用.*2026-12-09 10:00/)
    assert.doesNotMatch(ctx.claimNotice.value, /不下发|2026-12-09 08:00/)
    assert.equal(row(ctx).action, '再次领取')
    await claim(ctx, first)
    assert.equal(writes(ctx).length, 1)
    assert.equal(ctx.writes.length, 0)
  }
})

test('断网后仅重读，显式重试沿用本意图，确认收到后另一主动操作才使用新标识', async () => {
  const ctx = await open([offline, offers, owned, ok(received), offers, list([received]),
    ok({ ...received, id: 103 }), list(), list([{ ...received, id: 103 }, received])])
  await claim(ctx)
  assert.equal(writes(ctx).length, 1)
  assert.equal(row(ctx).action, '重试领取')
  assert.match(ctx.claimNotice.value, /未确认/)
  assert.doesNotMatch(ctx.claimNotice.value, /内部信息/)
  await claim(ctx)
  assert.equal(row(ctx).action, '再次领取')
  await claim(ctx)
  const requests = plain(writes(ctx).map(item => item.data))
  assert.equal(requests.length, 3)
  assert.deepEqual(requests[1], requests[0])
  assert.notEqual(requests[2].key, requests[1].key)
  assert.equal(row(ctx), undefined)
})

test('同名同活动编号不冒充回执，单券核对失败只能重读，使用中的状态仍按持有券显示', async () => {
  const held = { ...received, status: 'held', scope_names: ['原项目'], plan_ids: [] }
  const ctx = await open([ok(received), offers, owned, offline, list(), owned, ok(held)])
  await claim(ctx)
  assert.equal(ctx.paths().at(-1), 'coupons/102')
  assert.equal(ctx.needsReview.value, true)
  assert.match(ctx.claimNotice.value, /暂时无法核对/)
  assert.equal(row(ctx).action, '')
  await claim(ctx)
  await ctx.retryResult()
  assert.equal(ctx.needsReview.value, false)
  assert.match(ctx.claimNotice.value, /已领取.*已占用/)
  assert.equal(writes(ctx).length, 1)
  assert.equal(ctx.calls.at(-1).header['X-Role-Version'], buyer.role_version)
  const mismatch = await open([ok(received), list(), list([{ ...received, discount: 300 }])])
  await claim(mismatch)
  assert.equal(mismatch.needsReview.value, true)
  assert.doesNotMatch(mismatch.claimNotice.value, /已领取/)
})

test('换版、领完、限额、截止、未确认或回执不符，只提示可核对的领取结果', async () => {
  for (const [reply, message] of [
    [rejected('coupon_offer_changed'), /已更新/], [rejected('coupon_sold_out'), /领完/],
    [rejected('coupon_claim_limit'), /上限/], [rejected('coupon_claim_closed'), /结束/],
    [rejected('coupon_claim_conflict'), /未确认/], [rejected('coupon_unavailable'), /未确认/],
    [ok({ ...received, minimum: 1 }), /未确认/], [{ statusCode: 404 }, /不可用/],
  ]) {
    const ctx = await open([reply, list([{ ...offer, version: 4 }]), owned])
    const previous = row(ctx)
    await claim(ctx)
    assert.match(ctx.claimNotice.value, message)
    assert.doesNotMatch(ctx.claimNotice.value, /已领取|不展示服务端原文/)
    assert.equal(row(ctx).version, 4)
    await claim(ctx, previous)
    assert.equal(writes(ctx).length, 1)
    assert.deepEqual(ctx.paths().slice(-2), ['coupon_offers', 'coupons'])
  }
})

test('切换身份或账号、停用、离页和续登失效不提交旧行，不交付迟到领券结果', async () => {
  for (const lose of [v => { v.profile.value = { user_no: 'b' } }, v => { v.app.value = 'testB' },
    v => v.hide(), v => v.unload(), v => { v.configurationStatus.value = 'disabled' }, v => v.changed(v.unverifiedRenewals)]) {
    const pending = delayed(ok(received))
    const ctx = await open([pending.handler])
    const first = row(ctx)
    const action = claim(ctx)
    await pending.started
    lose(ctx)
    ctx.changed()
    pending.release()
    await action
    await claim(ctx, first)
    assert.equal(ctx.claimNotice.value, '')
    assert.equal(ctx.valid.value, false)
    assert.equal(ctx.calls.length, 4)
    assert.equal(writes(ctx).length, 1)
  }
  const switched = await open([ok({ ...buyer, role_version: 'b'.repeat(64) })])
  const old = row(switched)
  await switched.readSessionRole()
  await claim(switched, old)
  assert.equal(writes(switched).length, 0)
  const expiredPage = await open([expired, ok(credential('a'))])
  await claim(expiredPage)
  assert.equal(expiredPage.valid.value, false)
  assert.equal(writes(expiredPage).filter(c => c.url.endsWith('/claim')).length, 1)
  assert.equal(expiredPage.claimNotice.value, '')
})

test('同一页隐藏返回后重新读取，未明意图仅可按当前版本原键重试', async () => {
  const pending = delayed(ok(received))
  const ctx = await open([pending.handler, offers, owned, ok(received), list(), list([received])])
  const first = row(ctx)
  const action = claim(ctx)
  await pending.started
  ctx.hide()
  await ctx.show()
  pending.release()
  await action
  assert.equal(ctx.claimNotice.value, '')
  assert.equal(row(ctx).action, '重试领取')
  await claim(ctx, first)
  assert.equal(writes(ctx).length, 1)
  await claim(ctx)
  assert.deepEqual(plain(writes(ctx)[0].data), plain(writes(ctx)[1].data))
})
