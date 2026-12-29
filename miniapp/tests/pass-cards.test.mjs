import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('pass-cards', 'readPassCards', ...args)

const card = (id, extra = {}) => ({
  id,
  name: '门诊卡',
  status: 'active',
  activate_by: '2027-01-31T23:59:59.000Z',
  activated_at: '2026-12-29T01:00:00.000Z',
  expires_at: '2027-12-29T01:00:00.000Z',
  groups: [{ title: '陪诊', units: 3, remaining: 2 }],
  ...extra,
})

test('支持首屏与向后翻页、可选空时间、多分组与白名单投影且不落盘', async () => {
  const page1Items = Array.from({ length: 20 }, (_, i) =>
    card(30 - i, i === 0
      ? {
          status: 'inactive',
          activated_at: null,
          expires_at: null,
          groups: [
            { title: '陪诊', units: 3, remaining: 3 },
            { title: 'legacy_care', units: 2, remaining: 0 },
          ],
        }
      : {}))
  const richPage1 = {
    items: page1Items.map(row => ({
      ...row,
      number: '261229000001',
      paid: 30000,
      buyer_id: 1,
      holder_id: 2,
      groups: row.groups.map(g => ({ ...g, key: 'clinic', entries: [] })),
    })),
    next_before_id: 11,
    total: 99,
  }
  const page2Item = card(10, { status: 'held', activate_by: null })
  const v = runtime([
    ok(richPage1),
    ok({ items: [page2Item], next_before_id: null }),
    ok({ items: [], next_before_id: null }),
  ])

  const first = await v.readPassCards()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://pass-cards.invalid/api/apps/wechat/testA/pass_cards')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readPassCards(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [page2Item], next_before_id: null })

  const empty = await v.readPassCards(10)
  assert.deepEqual(plain(empty), { items: [], next_before_id: null })
  assert.equal(v.writes.length, 0)
})

test('拒绝无效游标、异常时间与状态及分组次数并透传 409 pass_card_unavailable', async () => {
  const badCursor = runtime([])
  for (const cursor of [0, -1, '12', Number.MAX_SAFE_INTEGER + 1]) {
    await assert.rejects(badCursor.readPassCards(cursor))
  }
  assert.equal(badCursor.calls.length, 0)

  const malformed = [
    { items: [card(10, { name: '  ' })], next_before_id: null },
    { items: [card(10, { status: '' })], next_before_id: null },
    { items: [card(10, { status: 'pending' })], next_before_id: null },
    { items: [card(10, { status: 'bad/status' })], next_before_id: null },
    { items: [card(10, { activate_by: undefined })], next_before_id: null },
    { items: [card(10, { activate_by: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
    { items: [card(10, { expires_at: '2027-12-29T01:00:00Z' })], next_before_id: null },
    { items: [card(10, { activated_at: '2027-12-30T00:00:00.000Z', expires_at: '2027-12-29T00:00:00.000Z' })], next_before_id: null },
    { items: [card(10, { groups: [] })], next_before_id: null },
    { items: [card(10, { groups: Array(1) })], next_before_id: null },
    { items: [card(10, { groups: [{ title: ' ', units: 3, remaining: 1 }] })], next_before_id: null },
    { items: [card(10, { groups: [{ title: '陪诊', units: 0, remaining: 0 }] })], next_before_id: null },
    { items: [card(10, { groups: [{ title: '陪诊', units: 3, remaining: -1 }] })], next_before_id: null },
    { items: [card(10, { groups: [{ title: '陪诊', units: 3, remaining: -0 }] })], next_before_id: null },
    { items: [card(10, { groups: [{ title: '陪诊', units: 3, remaining: 4 }] })], next_before_id: null },
    { items: [card(10, { groups: [{ title: '陪诊', units: Number.MAX_SAFE_INTEGER + 1, remaining: 0 }] })], next_before_id: null },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readPassCards(), /套餐卡信息未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const wrongPage = runtime([ok({ items: [card(11)], next_before_id: null })])
  await assert.rejects(wrongPage.readPassCards(11), /套餐卡信息未获确认/)

  const conflict = runtime([{ statusCode: 409, data: { code: 'pass_card_unavailable' } }])
  await assert.rejects(conflict.readPassCards(), { statusCode: 409, code: 'pass_card_unavailable' })
  assert.equal(conflict.writes.length, 0)
})

test('拦截权限异常及在途换号、切应用和退登的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readPassCards(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readPassCards(), /预览/)
  assert.equal(preview.calls.length, 0)

  const switched = runtime([ok({ items: [], next_before_id: null })], credential('a'), 'testB')
  await assert.rejects(switched.readPassCards(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const accountSwitch = delayed(ok({ items: [card(10)], next_before_id: null }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readPassCards()
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const appSwitch = delayed(ok({ items: [card(10)], next_before_id: null }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readPassCards()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const signedOut = delayed(ok({ items: [card(10)], next_before_id: null }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readPassCards()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)
})
