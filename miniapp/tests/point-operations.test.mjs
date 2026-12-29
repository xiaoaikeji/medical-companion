import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('point-operations', 'readPointOperations', ...args)

const op = (id, extra = {}) => ({
  id,
  kind: 'grant',
  amount: 200,
  balance_delta: 200,
  held_delta: 0,
  created_at: '2026-12-29T01:00:00.000Z',
  ...extra,
})

test('支持首屏与翻页、全部九种合法增减组合及白名单投影且不落盘', async () => {
  const variants = [
    { kind: 'grant', amount: 200, balance_delta: 200, held_delta: 0 },
    { kind: 'manual_add', amount: 50, balance_delta: 50, held_delta: 0 },
    { kind: 'manual_sub', amount: 30, balance_delta: -30, held_delta: 0 },
    { kind: 'revoke', amount: 40, balance_delta: -40, held_delta: 0 },
    { kind: 'expire', amount: 60, balance_delta: -60, held_delta: 0 },
    { kind: 'hold', amount: 220, balance_delta: 0, held_delta: 220 },
    { kind: 'release', amount: 220, balance_delta: 0, held_delta: -220 },
    { kind: 'spend', amount: 220, balance_delta: -220, held_delta: -220 },
    { kind: 'return', amount: 100, balance_delta: 0, held_delta: 0 },
    { kind: 'return', amount: 100, balance_delta: 60, held_delta: 0 },
    { kind: 'return', amount: 100, balance_delta: 100, held_delta: 0 },
  ]
  const page1Items = Array.from({ length: 20 }, (_, i) => op(30 - i, variants[i] ?? {}))
  const richPage1 = {
    items: page1Items.map(row => ({
      ...row,
      remark: '隐私备注',
      source: 'service',
      number: 'ORD-1',
      key: 'k-1',
      discarded: { 1: 40 },
      available: 999,
    })),
    next_before_id: 11,
    total: 99,
  }
  const page2Item = op(10, { kind: 'spend', amount: 10, balance_delta: -10, held_delta: -10 })
  const v = runtime([
    ok(richPage1),
    ok({ items: [page2Item], next_before_id: null }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await v.readPointOperations()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://point-operations.invalid/api/apps/wechat/testA/point_operations')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readPointOperations(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [page2Item], next_before_id: null })

  const empty = await v.readPointOperations(10)
  assert.deepEqual(plain(empty), { items: [], next_before_id: null })
  assert.equal(v.writes.length, 0)
})

test('拒绝无效游标、非法增减组合与时间并透传 409 points_mismatch', async () => {
  const badCursor = runtime([])
  for (const cursor of [0, -1, '12', Number.MAX_SAFE_INTEGER + 1]) {
    await assert.rejects(badCursor.readPointOperations(cursor))
  }
  assert.equal(badCursor.calls.length, 0)

  const malformed = [
    { items: [op(10, { kind: 'other' })], next_before_id: null },
    { items: [op(10, { amount: 0, balance_delta: 0 })], next_before_id: null },
    { items: [op(10, { amount: -10, balance_delta: -10 })], next_before_id: null },
    { items: [op(10, { kind: 'grant', amount: 100, balance_delta: -100, held_delta: 0 })], next_before_id: null },
    { items: [op(10, { kind: 'grant', amount: 100, balance_delta: 100, held_delta: 10 })], next_before_id: null },
    { items: [op(10, { kind: 'manual_sub', amount: 50, balance_delta: 50, held_delta: 0 })], next_before_id: null },
    { items: [op(10, { kind: 'hold', amount: 50, balance_delta: -50, held_delta: 50 })], next_before_id: null },
    { items: [op(10, { kind: 'release', amount: 50, balance_delta: 0, held_delta: 50 })], next_before_id: null },
    { items: [op(10, { kind: 'spend', amount: 50, balance_delta: -50, held_delta: 0 })], next_before_id: null },
    { items: [op(10, { kind: 'return', amount: 50, balance_delta: -1, held_delta: 0 })], next_before_id: null },
    { items: [op(10, { kind: 'return', amount: 50, balance_delta: 51, held_delta: 0 })], next_before_id: null },
    { items: [op(10, { kind: 'return', amount: 50, balance_delta: 50, held_delta: 1 })], next_before_id: null },
    { items: [op(10, { kind: 'hold', amount: 50, balance_delta: -0, held_delta: 50 })], next_before_id: null },
    { items: [op(10, { amount: Number.MAX_SAFE_INTEGER + 1, balance_delta: Number.MAX_SAFE_INTEGER + 1 })], next_before_id: null },
    { items: [op(10, { created_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readPointOperations(), /积分明细未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const wrongPage = runtime([ok({ items: [op(11)], next_before_id: null })])
  await assert.rejects(wrongPage.readPointOperations(11), /积分明细未获确认/)

  const conflict = runtime([{ statusCode: 409, data: { code: 'points_mismatch' } }])
  await assert.rejects(conflict.readPointOperations(), { statusCode: 409, code: 'points_mismatch' })
  assert.equal(conflict.writes.length, 0)
})

test('拦截权限异常及在途换号、切应用和退登的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readPointOperations(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readPointOperations(), /预览/)
  assert.equal(preview.calls.length, 0)

  const switched = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testB')
  await assert.rejects(switched.readPointOperations(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const accountSwitch = delayed(ok({ items: [op(10)], next_before_id: null }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readPointOperations()
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const appSwitch = delayed(ok({ items: [op(10)], next_before_id: null }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readPointOperations()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const signedOut = delayed(ok({ items: [op(10)], next_before_id: null }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readPointOperations()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)
})
