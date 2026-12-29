import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const T1 = '2026-12-29T02:00:00.000Z'
const ORDER_NO = '261229000123'
const WITHDRAW_NO = '26122900000000000001'

const baseIncome = (overrides = {}) => ({
  balance: 24000,
  frozen: 0,
  available: 21000,
  pending: 100,
  paused: 0,
  review_count: 0,
  recovery_due: 3000,
  can_apply: false,
  ...overrides,
})

const baseEntry = (id, overrides = {}) => ({
  id,
  kind: 1,
  amount: 24000,
  frozen_change: 0,
  balance: 24000,
  frozen_balance: 0,
  order_number: ORDER_NO,
  withdrawal_number: null,
  created_at: T1,
  ...overrides,
})

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('income', 'readIncome,readIncomeEntries', replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('projects income summary and all seven entry kinds with pagination and extra stripping', async () => {
  const rows = Array.from({ length: 20 }, (_, i) => {
    const id = 200 - i
    if (i === 0) return baseEntry(id, { kind: 1, amount: 24000, extra: 'drop' })
    if (i === 1) return baseEntry(id, { kind: 6, amount: 500, user_id: 9 })
    if (i === 2) return baseEntry(id, { kind: 7, amount: 300 })
    if (i === 3) return baseEntry(id, { kind: 5, amount: -1000 })
    if (i === 4) return baseEntry(id, { kind: 2, amount: -3000, frozen_change: 3000, order_number: null, withdrawal_number: WITHDRAW_NO })
    if (i === 5) return baseEntry(id, { kind: 3, amount: 3000, frozen_change: -3000, order_number: null, withdrawal_number: WITHDRAW_NO })
    if (i === 6) return baseEntry(id, { kind: 4, amount: 0, frozen_change: -3000, order_number: null, withdrawal_number: WITHDRAW_NO })
    return baseEntry(id)
  })
  const rt = runtimeFor([
    ok(baseIncome({ staff_id: 3, note: 'drop' })),
    ok(baseIncome({ balance: 1000, recovery_due: 5000, available: 0, can_apply: true })),
    ok({ items: rows, next_before_id: 181, debug: true }),
    ok({ items: [], next_before_id: null }),
  ])

  assert.deepEqual(plain(await rt.readIncome()), baseIncome())
  assert.deepEqual(plain(await rt.readIncome()), baseIncome({ balance: 1000, recovery_due: 5000, available: 0, can_apply: true }))

  const page = await rt.readIncomeEntries()
  assert.equal(page.items.length, 20)
  assert.equal(page.next_before_id, 181)
  assert.deepEqual(plain(page.items[0]), baseEntry(200, { kind: 1, amount: 24000 }))
  assert.deepEqual(plain(page.items[1]), baseEntry(199, { kind: 6, amount: 500 }))
  assert.deepEqual(plain(page.items[2]), baseEntry(198, { kind: 7, amount: 300 }))
  assert.deepEqual(plain(page.items[3]), baseEntry(197, { kind: 5, amount: -1000 }))
  assert.deepEqual(plain(page.items[4]), baseEntry(196, { kind: 2, amount: -3000, frozen_change: 3000, order_number: null, withdrawal_number: WITHDRAW_NO }))
  assert.deepEqual(plain(page.items[5]), baseEntry(195, { kind: 3, amount: 3000, frozen_change: -3000, order_number: null, withdrawal_number: WITHDRAW_NO }))
  assert.deepEqual(plain(page.items[6]), baseEntry(194, { kind: 4, amount: 0, frozen_change: -3000, order_number: null, withdrawal_number: WITHDRAW_NO }))

  assert.deepEqual(plain(await rt.readIncomeEntries(181)), { items: [], next_before_id: null })
  assert.match(rt.calls[0].url, /\/income$/)
  assert.match(rt.calls[2].url, /\/income\/entries$/)
  assert.deepEqual(plain(rt.calls[3].data), { before_id: 181 })
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid args and malformed income summaries', async () => {
  const badArgs = runtimeFor([])
  await assert.rejects(() => badArgs.readIncome(1))
  await assert.rejects(() => badArgs.readIncomeEntries(0), /列表已变化/)
  await assert.rejects(() => badArgs.readIncomeEntries(null, 1))
  assert.equal(badArgs.calls.length, 0)

  const { can_apply: _c, ...noCanApply } = baseIncome()
  const badIncomes = [
    noCanApply,
    baseIncome({ available: 24000 }),
    baseIncome({ balance: -0 }),
    baseIncome({ can_apply: 0 }),
  ]
  const rt = runtimeFor(badIncomes.map(ok))
  for (let i = 0; i < badIncomes.length; i += 1) {
    await assert.rejects(() => rt.readIncome(), /我的收入未获确认/)
  }
  assert.equal(rt.writes.length, 0)
})

test('rejects malformed entry rows across all seven kinds', async () => {
  const { created_at: _t, ...noTime } = baseEntry(1)
  const badRows = [
    noTime,
    baseEntry(1, { kind: 0 }),
    baseEntry(1, { kind: 8 }),
    baseEntry(1, { kind: 1, amount: 0 }),
    baseEntry(1, { kind: 6, frozen_change: 1 }),
    baseEntry(1, { kind: 7, order_number: '123' }),
    baseEntry(1, { kind: 5, amount: 100 }),
    baseEntry(1, { kind: 5, amount: -100, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 2, amount: 100, frozen_change: -100, order_number: null, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 2, amount: -100, frozen_change: 50, order_number: null, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 3, amount: -100, frozen_change: 100, order_number: null, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 3, amount: 100, frozen_change: -100, order_number: ORDER_NO, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 4, amount: 1, frozen_change: -100, order_number: null, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 4, amount: 0, frozen_change: 0, order_number: null, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 4, amount: -0, frozen_change: -100, order_number: null, withdrawal_number: WITHDRAW_NO }),
    baseEntry(1, { kind: 4, amount: 0, frozen_change: -100, order_number: null, withdrawal_number: 'short' }),
    baseEntry(1, { created_at: '2026-12-29T02:00:00Z' }),
  ]
  const rt = runtimeFor(badRows.map(row => ok({ items: [row], next_before_id: null })))
  for (let i = 0; i < badRows.length; i += 1) {
    await assert.rejects(() => rt.readIncomeEntries(), /收支明细未获确认/)
  }
  assert.equal(rt.writes.length, 0)
})

test('blocks guest preview wrong app and late responses on account switch or signOut', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readIncome(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readIncomeEntries(), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readIncome(), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok(baseIncome()))
  const switching = runtimeFor([switchGate.handler])
  const switchReq = switching.readIncome()
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const outGate = delayed(ok({ items: [], next_before_id: null }))
  const signingOut = runtimeFor([outGate.handler])
  const outReq = signingOut.readIncomeEntries()
  await outGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  outGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
