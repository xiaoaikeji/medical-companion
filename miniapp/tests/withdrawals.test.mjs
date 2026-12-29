import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const T1 = '2026-12-25T06:40:00.000Z'
const T2 = '2026-12-25T08:10:00.000Z'
const withdrawalNo = seq => '261226' + String(seq).padStart(14, '0')
const NO_1 = withdrawalNo(1)

const baseRow = (id, overrides = {}) => ({
  id,
  version: 0,
  number: withdrawalNo(id),
  status: 0,
  amount: 3000,
  fee: 80,
  net: 2920,
  channel: 'bank',
  account: '•••• 0845',
  created_at: T1,
  paid_at: null,
  withdrawn_at: null,
  reason: null,
  ...overrides,
})

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('withdrawals', 'readWithdrawals,readWithdrawal', replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('projects all seven statuses pagination empty page and detail while stripping extras', async () => {
  const rows = Array.from({ length: 20 }, (_, i) => {
    const id = 100 - i
    if (i === 0) return baseRow(id, { status: 0, account: '••••', extra: 'drop' })
    if (i === 1) return baseRow(id, { status: 1, channel: 'wechat', account: '•••• 😀123', user_id: 9 })
    if (i === 2) return baseRow(id, { status: 5, fee: 0, net: 3000 })
    if (i === 3) return baseRow(id, { status: 2, paid_at: T2 })
    if (i === 4) return baseRow(id, { status: 3, fee: 0, net: null, reason: '账号信息不符' })
    if (i === 5) return baseRow(id, { status: 4, fee: 0, net: null, reason: '通道退回' })
    if (i === 6) return baseRow(id, { status: 6, fee: 0, net: null, withdrawn_at: T2 })
    return baseRow(id)
  })
  const detail = baseRow(7, { number: NO_1, status: 2, paid_at: T2, raw_account: '62220000' })
  const rt = runtimeFor([
    ok({ items: rows, next_before_id: 81, debug: true }),
    ok({ items: [], next_before_id: null }),
    ok(detail),
  ])

  const page = await rt.readWithdrawals()
  assert.equal(page.items.length, 20)
  assert.equal(page.next_before_id, 81)
  assert.deepEqual(plain(page.items[0]), baseRow(100, { status: 0, account: '••••' }))
  assert.deepEqual(plain(page.items[1]), baseRow(99, { status: 1, channel: 'wechat', account: '•••• 😀123' }))
  assert.deepEqual(plain(page.items[2]), baseRow(98, { status: 5, fee: 0, net: 3000 }))
  assert.deepEqual(plain(page.items[3]), baseRow(97, { status: 2, paid_at: T2 }))
  assert.deepEqual(plain(page.items[4]), baseRow(96, { status: 3, fee: 0, net: null, reason: '账号信息不符' }))
  assert.deepEqual(plain(page.items[5]), baseRow(95, { status: 4, fee: 0, net: null, reason: '通道退回' }))
  assert.deepEqual(plain(page.items[6]), baseRow(94, { status: 6, fee: 0, net: null, withdrawn_at: T2 }))

  assert.deepEqual(plain(await rt.readWithdrawals(81)), { items: [], next_before_id: null })
  assert.deepEqual(plain(await rt.readWithdrawal(NO_1)), baseRow(7, { number: NO_1, status: 2, paid_at: T2 }))

  assert.match(rt.calls[0].url, /\/withdrawals$/)
  assert.deepEqual(plain(rt.calls[1].data), { before_id: 81 })
  assert.match(rt.calls[2].url, new RegExp('/withdrawals/' + NO_1 + '$'))
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid cursor extra args and bad withdrawal numbers before sending', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.readWithdrawals(0), /列表已变化/)
  await assert.rejects(() => rt.readWithdrawals('10'), /列表已变化/)
  await assert.rejects(() => rt.readWithdrawals(null, 1))
  for (const bad of [undefined, '123', '2612260000000000000a', 26122600000000000001, null]) {
    await assert.rejects(() => rt.readWithdrawal(bad), /提现单号无效/)
  }
  await assert.rejects(() => rt.readWithdrawal(NO_1, 1), /提现单号无效/)
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed withdrawal rows and mismatched detail number', async () => {
  const { reason: _r, ...noReason } = baseRow(1)
  const badRows = [
    noReason,
    baseRow(1, { version: -0 }),
    baseRow(1, { status: 7 }),
    baseRow(1, { number: 'short' }),
    baseRow(1, { fee: 3000, net: 0 }),
    baseRow(1, { net: 2919 }),
    baseRow(1, { status: 3, fee: 80, net: null, reason: '驳回' }),
    baseRow(1, { status: 4, fee: 0, net: 3000, reason: '失败' }),
    baseRow(1, { status: 6, fee: 0, net: 3000, withdrawn_at: T2 }),
    baseRow(1, { status: 3, fee: 0, net: null, reason: '  ' }),
    baseRow(1, { status: 4, fee: 0, net: null, reason: null }),
    baseRow(1, { status: 0, reason: '不应有' }),
    baseRow(1, { status: 2, paid_at: T2, reason: '不应有' }),
    baseRow(1, { status: 6, fee: 0, net: null, withdrawn_at: T2, reason: '不应有' }),
    baseRow(1, { status: 2, paid_at: null }),
    baseRow(1, { status: 6, fee: 0, net: null, withdrawn_at: null }),
    baseRow(1, { channel: 'alipay' }),
    baseRow(1, { account: '622200000845' }),
    baseRow(1, { account: '•••• 084' }),
    baseRow(1, { account: '•••• 08456' }),
    baseRow(1, { account: '•••• 08\n5' }),
    baseRow(1, { created_at: '2026-12-25T06:40:00Z' }),
  ]
  const replies = badRows.map(row => ok({ items: [row], next_before_id: null }))
  replies.push(ok(baseRow(2, { number: withdrawalNo(2) })))
  const rt = runtimeFor(replies)
  for (let i = 0; i < badRows.length; i += 1) {
    await assert.rejects(() => rt.readWithdrawals(), /提现记录未获确认/)
  }
  await assert.rejects(() => rt.readWithdrawal(NO_1), /提现记录未获确认/)
  assert.equal(rt.writes.length, 0)
})

test('blocks guest preview wrong app and late responses on account switch or signOut', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readWithdrawals(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readWithdrawal(NO_1), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readWithdrawals(), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok({ items: [], next_before_id: null }))
  const switching = runtimeFor([switchGate.handler])
  const switchReq = switching.readWithdrawals()
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const outGate = delayed(ok(baseRow(1, { number: NO_1 })))
  const signingOut = runtimeFor([outGate.handler])
  const outReq = signingOut.readWithdrawal(NO_1)
  await outGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  outGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})

const request = () => ({ owner: 'a', amount: 3000, key: 'draft-1', channel: 'bank', account: { account: 'mock-0845', name: '叶晓' } })
const preview = { amount: 3000, fee: 80, net: 2920, channel: 'bank', account: '•••• 0845', available: 4000, ticket: 'test-proof' }
const writer = replies => {
  const rt = accountRuntime('withdrawals', 'readWithdrawalRules,previewWithdrawal,confirmWithdrawal,cancelWithdrawal', replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('owner must explicitly confirm the same masked preview, then can cancel the original version', async () => {
  const rules = { available: 4000, applied: 1, min_cents: 1000, fee_cents: 80, daily_limit: 2, channels: { bank: ['account', 'name'] } }
  const receipt = baseRow(1)
  const cancelled = baseRow(1, { status: 6, version: 1, withdrawn_at: T2, fee: 0, net: null })
  const rt = writer([ok({ ...rules, other: 7 }), ok(preview), ok(receipt), ok(cancelled)])
  assert.deepEqual(plain(await rt.readWithdrawalRules()), rules)
  const details = request()
  const quote = await rt.previewWithdrawal(details)
  assert.ok(Object.isFrozen(quote))
  assert.deepEqual(plain(quote), { amount: 3000, fee: 80, net: 2920, channel: 'bank', account: '•••• 0845', available: 4000 })
  details.account.name = 'changed'
  await assert.rejects(rt.confirmWithdrawal({ ...quote }))
  assert.equal(rt.calls.length, 2)
  assert.deepEqual(plain(await rt.confirmWithdrawal(quote)), receipt)
  await assert.rejects(rt.confirmWithdrawal(quote))
  assert.deepEqual(plain(rt.calls[2].data), { ticket: 'test-proof', account: request().account })
  assert.deepEqual(plain(await rt.cancelWithdrawal({ owner: 'a', number: NO_1, version: 0 })), cancelled)
  assert.deepEqual(plain(rt.calls[3].data), { version: 0 })
  assert.deepEqual(rt.calls.map(c => c.method), ['GET', 'POST', 'POST', 'POST'])
  assert.deepEqual(rt.writes, [])
})

test('rejects extra fields, ambiguous drafts, inconsistent amounts and late receipts', async () => {
  const rt = writer([])
  for (const change of [{ owner: 'b' }, { verified: true }, { amount: -0 }, { key: 'a/b' },
    { channel: 'other' }, { account: { account: '   ' } }, { account: { account: 'abc', phone: '111' } }]) {
    await assert.rejects(rt.previewWithdrawal({ ...request(), ...change }))
  }
  await assert.rejects(rt.cancelWithdrawal({ number: NO_1, owner: 'a', version: '0' }))
  assert.equal(rt.calls.length, 0)
  for (const change of [{ amount: 1000 }, { net: 2921 }, { account: 'mock-0845' }, { account: '•••• 4815' },
    { channel: 'wechat' }, { available: 2999 }, { ticket: ' ' }]) {
    await assert.rejects(writer([ok({ ...preview, ...change })]).previewWithdrawal(request()))
  }
  const bad = writer([ok(preview), ok(baseRow(1, { fee: 81, net: 2919 })), ok(baseRow(1))])
  await assert.rejects(bad.confirmWithdrawal(await bad.previewWithdrawal(request())))
  await assert.rejects(bad.cancelWithdrawal({ owner: 'a', number: NO_1, version: 0 }))
  const wait = delayed(ok(preview))
  const late = writer([wait.handler])
  const active = late.previewWithdrawal(request())
  await wait.started
  await assert.rejects(late.previewWithdrawal(request()))
  late.profile.value = { user_no: 'b' }
  wait.release()
  await assert.rejects(active)
  assert.equal(late.calls.length, 1)
})

test('requires a new preview after losing the verified identity, and never retries an uncertain submission', async () => {
  for (const change of [rt => { rt.unverifiedRenewals.value++ }, rt => { rt.profile.value = { user_no: 'other' } },
    rt => { rt.app.value = 'other' }, rt => { rt.signedIn.value = false }, rt => { rt.configurationStatus.value = 'disabled' }]) {
    const rt = writer([ok(preview)])
    const quote = await rt.previewWithdrawal(request())
    change(rt)
    await assert.rejects(rt.confirmWithdrawal(quote))
    assert.equal(rt.calls.length, 1)
  }
  const rt = writer([ok(preview), Error('offline')])
  const quote = await rt.previewWithdrawal(request())
  await assert.rejects(rt.confirmWithdrawal(quote))
  await assert.rejects(rt.confirmWithdrawal(quote))
  assert.equal(rt.calls.length, 2)
})
