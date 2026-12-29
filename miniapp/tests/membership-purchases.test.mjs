import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('membership-purchases', 'readMembershipPurchases', ...args)

const item = (id, extra = {}) => ({
  id,
  number: '261228' + String(id).padStart(6, '0'),
  title: '银卡',
  state: 'created',
  price: 3900,
  credit: 0,
  due: 3900,
  paid: null,
  refunded: 0,
  refund_status: 'none',
  created_at: '2026-12-28T05:00:00.000Z',
  ...extra,
})

test('支持首屏与向后翻页、未确认与零差额、核账状态及原字段白名单投影且不落盘', async () => {
  const examples = [
    { state: 'created' },
    { state: 'paying' },
    { state: 'active', paid: 0, due: 0, credit: 3900 },
    { state: 'closed' },
    { state: 'reconcile' },
    { state: 'active', paid: 3900, refund_status: 'processing' },
    { state: 'active', paid: 3900, refunded: 1000, refund_status: 'partial' },
    { state: 'ended', paid: 3900, refunded: 3900, refund_status: 'full' },
  ]
  const page1Items = Array.from({ length: 20 }, (_, i) => item(30 - i, examples[i % examples.length]))
  const richPage1 = {
    items: page1Items.map(row => ({ ...row, user_id: 9, app_id: 1, issue: 'secret', payment: { prepay_id: 'x' } })),
    next_before_id: 11,
    total: 99,
  }
  const page2Item = item(10, { state: 'reconcile', paid: 3900, refunded: 3900, refund_status: 'full' })
  const v = runtime([
    ok(richPage1),
    ok({ items: [page2Item], next_before_id: null }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await v.readMembershipPurchases()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://membership-purchases.invalid/api/apps/wechat/testA/membership_purchases')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readMembershipPurchases(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [page2Item], next_before_id: null })

  const empty = await v.readMembershipPurchases(10)
  assert.deepEqual(plain(empty), { items: [], next_before_id: null })
  assert.equal(v.calls.every(c => c.method === 'GET'), true)
  assert.equal(v.writes.length, 0)
})

test('拒绝无效游标、乱序错游标、非法金额退款与时间并透传 409 异常', async () => {
  const badCursor = runtime([])
  for (const cursor of [0, -1, 1.5, '8', Number.MAX_SAFE_INTEGER + 1, true, {}]) {
    await assert.rejects(badCursor.readMembershipPurchases(cursor))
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
    { items: [item(10, { number: '12345678901' })], next_before_id: null },
    { items: [item(10, { number: '26122812345a' })], next_before_id: null },
    { items: [item(10, { title: '  ' })], next_before_id: null },
    { items: [item(10, { state: 'unknown' })], next_before_id: null },
    { items: [item(10, { price: 0, due: 0 })], next_before_id: null },
    { items: [item(10, { credit: 100, due: 3900 })], next_before_id: null },
    { items: [item(10, { paid: null, refund_status: 'full' })], next_before_id: null },
    { items: [item(10, { paid: 0 })], next_before_id: null },
    { items: [item(10, { paid: 2900 })], next_before_id: null },
    { items: [item(10, { paid: 3900, refunded: 1000, refund_status: 'full' })], next_before_id: null },
    { items: [item(10, { paid: 3900, refunded: 3900, refund_status: 'partial' })], next_before_id: null },
    { items: [item(10, { paid: 3900, refunded: 1000, refund_status: 'none' })], next_before_id: null },
    { items: [item(10, { paid: -1 })], next_before_id: null },
    { items: [item(10, { paid: -0 })], next_before_id: null },
    { items: [item(10, { paid: '0' })], next_before_id: null },
    { items: [item(10, { paid: null, refunded: 1 })], next_before_id: null },
    { items: [item(10, { paid: 1000, refunded: 1001 })], next_before_id: null },
    { items: [item(10, { refund_status: 'done' })], next_before_id: null },
    { items: [item(10, { created_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
    { items: [item(10, { created_at: '2026-12-28T05:00:00Z' })], next_before_id: null },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readMembershipPurchases(), /会员购买记录未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const wrongPage = runtime([ok({ items: [item(11)], next_before_id: null })])
  await assert.rejects(wrongPage.readMembershipPurchases(11), /会员购买记录未获确认/)

  const conflict = runtime([{ statusCode: 409, data: { code: 'membership_purchase_unavailable' } }])
  await assert.rejects(conflict.readMembershipPurchases(), { statusCode: 409, code: 'membership_purchase_unavailable' })
  assert.equal(conflict.writes.length, 0)
})

test('拦截游客、预览、停用、切应用及在途切应用、停用、退登和换号的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readMembershipPurchases(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readMembershipPurchases(), /预览/)
  assert.equal(preview.calls.length, 0)

  const paused = runtime([ok({ items: [], next_before_id: null })])
  paused.configurationStatus.value = 'disabled'
  await assert.rejects(paused.readMembershipPurchases(), /应用状态已变化/)
  assert.equal(paused.calls.length, 0)

  const switched = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testB')
  await assert.rejects(switched.readMembershipPurchases(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const appSwitch = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readMembershipPurchases()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const disabled = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vDisabled = runtime([disabled.handler])
  const pendingDisabled = vDisabled.readMembershipPurchases()
  await disabled.started
  vDisabled.configurationStatus.value = 'disabled'
  disabled.release()
  await assert.rejects(pendingDisabled)
  assert.equal(vDisabled.writes.length, 0)

  const signedOut = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readMembershipPurchases()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)

  const accountSwitch = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readMembershipPurchases()
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)
})
