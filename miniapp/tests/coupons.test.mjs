import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('coupons', 'readCoupons', ...args)

const item = (id, extra = {}) => ({
  id,
  name: '陪诊券',
  minimum: 0,
  discount: 2000,
  scope: 'all',
  points: true,
  status: 'available',
  starts_at: '2026-12-01T00:00:00.000Z',
  expires_at: '2027-01-01T00:00:00.000Z',
  ...extra,
})

test('支持首屏与向后翻页、原字段白名单投影且不传多余参数或存储', async () => {
  const scopes = ['all', 'items', 'category', 'plans']
  const statuses = ['available', 'future', 'expired', 'held', 'used', 'replaced']
  const page1Items = Array.from({ length: 20 }, (_, i) =>
    item(30 - i, {
      scope: scopes[i % scopes.length],
      status: statuses[i % statuses.length],
      points: i % 2 === 0,
      minimum: i * 100,
    }))
  const richPage1 = {
    items: page1Items.map(row => ({ ...row, source: 'claim', snapshot: { secret: 1 }, user_id: 9 })),
    next_before_id: 11,
    total: 99,
  }
  const page2Item = item(10, { scope: 'plans', status: 'used', points: false })
  const v = runtime([
    ok(richPage1),
    ok({ items: [page2Item], next_before_id: null }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await v.readCoupons()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://coupons.invalid/api/apps/wechat/testA/coupons')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readCoupons(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [page2Item], next_before_id: null })

  const empty = await v.readCoupons(10)
  assert.deepEqual(plain(empty), { items: [], next_before_id: null })
  assert.equal(v.writes.length, 0)
})

test('拒绝无效游标、畸形响应、乱序、错游标、非法时间并透传 409 coupon_unavailable', async () => {
  const badCursor = runtime([])
  for (const cursor of [0, -1, 1.5, '12', Number.MAX_SAFE_INTEGER + 1, true, {}]) {
    await assert.rejects(badCursor.readCoupons(cursor))
  }
  assert.equal(badCursor.calls.length, 0)

  const twenty = Array.from({ length: 20 }, (_, i) => item(30 - i))
  const malformed = [
    null,
    { items: null, next_before_id: null },
    { items: Array(1), next_before_id: null },
    { items: Array.from({ length: 21 }, (_, i) => item(30 - i)), next_before_id: 10 },
    { items: [item(10), item(10)], next_before_id: null },
    { items: [item(10), item(11)], next_before_id: null },
    { items: [], next_before_id: 10 },
    { items: [item(10)], next_before_id: 10 },
    { items: twenty, next_before_id: 12 },
    { items: twenty, next_before_id: '11' },
    { items: [item(10, { name: '  ' })], next_before_id: null },
    { items: [item(10, { minimum: -1 })], next_before_id: null },
    { items: [item(10, { minimum: -0 })], next_before_id: null },
    { items: [item(10, { discount: 0 })], next_before_id: null },
    { items: [item(10, { discount: Number.MAX_SAFE_INTEGER + 1 })], next_before_id: null },
    { items: [item(10, { scope: 'other' })], next_before_id: null },
    { items: [item(10, { points: 1 })], next_before_id: null },
    { items: [item(10, { status: 'unknown' })], next_before_id: null },
    { items: [item(10, { starts_at: item(10).expires_at })], next_before_id: null },
    { items: [item(10, { starts_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
    { items: [item(10, { starts_at: '2026-12-01T00:00:00Z' })], next_before_id: null },
    { items: [item(10, { starts_at: '2027-01-02T00:00:00.000Z', expires_at: '2027-01-01T00:00:00.000Z' })], next_before_id: null },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readCoupons(), /优惠券信息未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const wrongPage = runtime([ok({ items: [item(11)], next_before_id: null })])
  await assert.rejects(wrongPage.readCoupons(11), /优惠券信息未获确认/)

  const conflict = runtime([{ statusCode: 409, data: { code: 'coupon_unavailable' } }])
  await assert.rejects(conflict.readCoupons(), { statusCode: 409, code: 'coupon_unavailable' })
  assert.equal(conflict.writes.length, 0)
})

test('拦截权限异常及在途切应用、停用、退登和换号的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readCoupons(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readCoupons(), /预览/)
  assert.equal(preview.calls.length, 0)

  const paused = runtime([ok({ items: [], next_before_id: null })])
  paused.configurationStatus.value = 'disabled'
  await assert.rejects(paused.readCoupons(), /应用状态已变化/)
  assert.equal(paused.calls.length, 0)

  const switched = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testB')
  await assert.rejects(switched.readCoupons(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const appSwitch = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readCoupons()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const signedOut = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readCoupons()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)

  const accountSwitch = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readCoupons()
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)
})
