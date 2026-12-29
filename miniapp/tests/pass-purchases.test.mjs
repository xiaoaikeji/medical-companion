import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('pass-purchases', 'readPassPurchases', ...args)

const item = (id, extra = {}) => ({
  id,
  number: '261229' + String(id).padStart(6, '0'),
  name: '门诊卡',
  state: 'paid',
  due: 30000,
  paid: 30000,
  refunded: 0,
  refund_status: 'none',
  created_at: '2026-12-29T01:00:00.000Z',
  ...extra,
})

test('支持首屏与翻页、非纯数字单号、零实付、退款进度及待核双形态白名单投影', async () => {
  const specials = [
    { number: 'RUN_2026.12-a1', state: 'reserved', paid: null },
    { state: 'closed', paid: null },
    { state: 'paid', due: 0, paid: 0 },
    { state: 'retired', due: 0, paid: 0 },
    { state: 'retired', refunded: 10000, refund_status: 'partial' },
    { state: 'retired', refunded: 30000, refund_status: 'full' },
    { state: 'paid', refunded: 0, refund_status: 'processing' },
    { state: 'refunded', refunded: 30000, refund_status: 'full' },
    { state: 'reconcile', paid: null },
    { state: 'reconcile', due: 30000, paid: 30000 },
  ]
  const page1Items = Array.from({ length: 20 }, (_, i) => item(30 - i, specials[i] ?? {}))
  const richPage1 = {
    items: page1Items.map(row => ({ ...row, user_id: 1, app_id: 2, holder_id: 3, channel: 'wx', issue: 'secret', snapshot: {} })),
    next_before_id: 11,
    total: 99,
  }
  const page2Item = item(10, { state: 'paid', refunded: 5000, refund_status: 'processing' })
  const v = runtime([
    ok(richPage1),
    ok({ items: [page2Item], next_before_id: null }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await v.readPassPurchases()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://pass-purchases.invalid/api/apps/wechat/testA/pass_purchases')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readPassPurchases(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [page2Item], next_before_id: null })

  const empty = await v.readPassPurchases(10)
  assert.deepEqual(plain(empty), { items: [], next_before_id: null })
  assert.equal(v.writes.length, 0)
})

test('拒绝无效游标、脏金额退款状态与非法单号时间并透传 409 pass_purchase_unavailable', async () => {
  const badCursor = runtime([])
  for (const cursor of [0, -1, '12', Number.MAX_SAFE_INTEGER + 1]) {
    await assert.rejects(badCursor.readPassPurchases(cursor))
  }
  assert.equal(badCursor.calls.length, 0)

  const malformed = [
    { items: [item(10, { state: 'reconcile', paid: 29900 })], next_before_id: null },
    { items: [item(10, { state: 'paid', refund_status: 'full', refunded: 30000 })], next_before_id: null },
    { items: [item(10, { number: '' })], next_before_id: null },
    { items: [item(10, { number: 'a'.repeat(97) })], next_before_id: null },
    { items: [item(10, { number: 'bad/no' })], next_before_id: null },
    { items: [item(10, { name: '  ' })], next_before_id: null },
    { items: [item(10, { state: 'unknown' })], next_before_id: null },
    { items: [item(10, { state: 'reserved', paid: 0 })], next_before_id: null },
    { items: [item(10, { state: 'closed', paid: 30000 })], next_before_id: null },
    { items: [item(10, { state: 'paid', paid: null })], next_before_id: null },
    { items: [item(10, { state: 'paid', paid: 29999 })], next_before_id: null },
    { items: [item(10, { state: 'retired', paid: 29999 })], next_before_id: null },
    { items: [item(10, { state: 'refunded', refunded: 10000, refund_status: 'partial' })], next_before_id: null },
    { items: [item(10, { state: 'refunded', due: 0, paid: 0, refunded: 0, refund_status: 'full' })], next_before_id: null },
    { items: [item(10, { due: 0, paid: 0, refunded: 0, refund_status: 'processing' })], next_before_id: null },
    { items: [item(10, { refunded: 30000, refund_status: 'processing' })], next_before_id: null },
    { items: [item(10, { refunded: 0, refund_status: 'partial' })], next_before_id: null },
    { items: [item(10, { refunded: 1, refund_status: 'none' })], next_before_id: null },
    { items: [item(10, { state: 'reconcile', paid: null, refunded: 1 })], next_before_id: null },
    { items: [item(10, { state: 'reconcile', paid: 1000, refunded: 1001, refund_status: 'full' })], next_before_id: null },
    { items: [item(10, { due: -1, paid: -1 })], next_before_id: null },
    { items: [item(10, { paid: -0, due: 0 })], next_before_id: null },
    { items: [item(10, { created_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readPassPurchases(), /购卡记录未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const wrongPage = runtime([ok({ items: [item(11)], next_before_id: null })])
  await assert.rejects(wrongPage.readPassPurchases(11), /购卡记录未获确认/)

  const conflict = runtime([{ statusCode: 409, data: { code: 'pass_purchase_unavailable' } }])
  await assert.rejects(conflict.readPassPurchases(), { statusCode: 409, code: 'pass_purchase_unavailable' })
  assert.equal(conflict.writes.length, 0)
})

test('拦截权限异常及在途换号、切应用和退登的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readPassPurchases(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readPassPurchases(), /预览/)
  assert.equal(preview.calls.length, 0)

  const switched = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testB')
  await assert.rejects(switched.readPassPurchases(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const accountSwitch = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readPassPurchases()
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const appSwitch = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readPassPurchases()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const signedOut = delayed(ok({ items: [item(10)], next_before_id: null }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readPassPurchases()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)
})
