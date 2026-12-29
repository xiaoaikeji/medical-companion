import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('point-batches', 'readPointBatches', ...args)

const batch = (id, extra = {}) => ({
  id,
  kind: 'grant',
  available: 130,
  held: 20,
  created_at: '2026-12-29T01:00:00.000Z',
  expires_at: '2027-12-29T01:00:00.000Z',
  ...extra,
})

test('支持首屏与翻页、三类合法来源、长期空到期、已过时仍冻结批次及白名单投影', async () => {
  const specials = [
    { kind: 'grant', available: 130, held: 20 },
    { kind: 'manual_add', available: 50, held: 0, expires_at: null },
    { kind: 'return', available: 0, held: 40, created_at: '2020-01-01T00:00:00.000Z', expires_at: '2020-01-02T00:00:00.000Z' },
  ]
  const page1Items = Array.from({ length: 20 }, (_, i) => batch(30 - i, specials[i] ?? {}))
  const richPage1 = {
    items: page1Items.map(row => ({ ...row, remark: '隐私备注', source: 'service', number: 'ORD-1', user_id: 1, app_id: 2 })),
    next_before_id: 11,
    total: 99,
  }
  const page2Item = batch(10, { kind: 'return', available: 80, held: 0, expires_at: null })
  const v = runtime([
    ok(richPage1),
    ok({ items: [page2Item], next_before_id: null }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await v.readPointBatches()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://point-batches.invalid/api/apps/wechat/testA/point_batches')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readPointBatches(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [page2Item], next_before_id: null })

  const empty = await v.readPointBatches(10)
  assert.deepEqual(plain(empty), { items: [], next_before_id: null })
  assert.equal(v.writes.length, 0)
})

test('拒绝无效游标、非法类别与数量及时间并透传 409 points_mismatch', async () => {
  const badCursor = runtime([])
  for (const cursor of [0, -1, '12', Number.MAX_SAFE_INTEGER + 1]) {
    await assert.rejects(badCursor.readPointBatches(cursor))
  }
  assert.equal(badCursor.calls.length, 0)

  const malformed = [
    { items: [batch(10, { kind: 'spend' })], next_before_id: null },
    { items: [batch(10, { kind: 'hold' })], next_before_id: null },
    { items: [batch(10, { available: 0, held: 0 })], next_before_id: null },
    { items: [batch(10, { available: -1, held: 10 })], next_before_id: null },
    { items: [batch(10, { available: -0, held: 10 })], next_before_id: null },
    { items: [batch(10, { available: 10, held: -1 })], next_before_id: null },
    { items: [batch(10, { available: 1.5, held: 0 })], next_before_id: null },
    { items: [batch(10, { available: Number.MAX_SAFE_INTEGER + 1, held: 0 })], next_before_id: null },
    { items: [batch(10, { expires_at: undefined })], next_before_id: null },
    { items: [batch(10, { created_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
    { items: [batch(10, { expires_at: '2027-12-29T01:00:00Z' })], next_before_id: null },
    { items: [batch(10, { created_at: '2027-12-30T00:00:00.000Z', expires_at: '2027-12-29T00:00:00.000Z' })], next_before_id: null },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readPointBatches(), /积分批次未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const wrongPage = runtime([ok({ items: [batch(11)], next_before_id: null })])
  await assert.rejects(wrongPage.readPointBatches(11), /积分批次未获确认/)

  const conflict = runtime([{ statusCode: 409, data: { code: 'points_mismatch' } }])
  await assert.rejects(conflict.readPointBatches(), { statusCode: 409, code: 'points_mismatch' })
  assert.equal(conflict.writes.length, 0)
})

test('拦截权限异常及在途换号、切应用和退登的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readPointBatches(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readPointBatches(), /预览/)
  assert.equal(preview.calls.length, 0)

  const switched = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testB')
  await assert.rejects(switched.readPointBatches(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const accountSwitch = delayed(ok({ items: [batch(10)], next_before_id: null }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readPointBatches()
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const appSwitch = delayed(ok({ items: [batch(10)], next_before_id: null }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readPointBatches()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const signedOut = delayed(ok({ items: [batch(10)], next_before_id: null }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readPointBatches()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)
})
