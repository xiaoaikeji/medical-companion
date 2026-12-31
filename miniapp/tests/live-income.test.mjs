import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localTime, money } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const page = 'pages/staff/income.vue'
const logic = 'pages/staff/live-income.js'
const component = 'pages/staff/components/live_income.vue'

const T1 = '2026-12-25T06:40:00.000Z'
const T2 = '2026-12-25T08:10:00.000Z'
const ORDER_NO = '261229000123'
const wNo = seq => '261226' + String(seq).padStart(14, '0')
const W1 = wNo(1)
const W2 = wNo(2)

const makeSummary = (overrides = {}) => {
  const balance = overrides.balance ?? 50000
  const recovery_due = overrides.recovery_due ?? 0
  const available = Object.prototype.hasOwnProperty.call(overrides, 'available')
    ? overrides.available
    : (balance > recovery_due ? balance - recovery_due : 0)
  return {
    balance,
    frozen: 20000,
    available,
    pending: 30000,
    paused: 10000,
    review_count: 1,
    recovery_due,
    can_apply: available > 0,
    ...overrides,
  }
}

const makeEntry = (id, kind = 1, overrides = {}) => {
  const base = {
    id,
    kind,
    amount: 0,
    frozen_change: 0,
    balance: 50000,
    frozen_balance: 20000,
    order_number: null,
    withdrawal_number: null,
    created_at: T1,
  }
  if (kind === 1 || kind === 6 || kind === 7) {
    Object.assign(base, { amount: kind === 1 ? 12345 : kind === 6 ? 3000 : 1500, order_number: ORDER_NO })
  } else if (kind === 5) {
    Object.assign(base, { amount: -4500, order_number: ORDER_NO })
  } else if (kind === 2) {
    Object.assign(base, { amount: -20000, frozen_change: 20000, withdrawal_number: W1 })
  } else if (kind === 3) {
    Object.assign(base, { amount: 20000, frozen_change: -20000, withdrawal_number: W1 })
  } else if (kind === 4) {
    Object.assign(base, { amount: 0, frozen_change: -20000, withdrawal_number: W1 })
  }
  return { ...base, ...overrides }
}

const makeWithdrawal = (id, overrides = {}) => {
  const status = overrides.status ?? 0
  const amount = overrides.amount ?? 10000
  const terminalUnpaid = status === 3 || status === 4 || status === 6
  const fee = Object.prototype.hasOwnProperty.call(overrides, 'fee')
    ? overrides.fee
    : (terminalUnpaid ? 0 : 150)
  const net = Object.prototype.hasOwnProperty.call(overrides, 'net')
    ? overrides.net
    : (terminalUnpaid ? null : amount - fee)
  return {
    id,
    version: 0,
    number: wNo(id),
    status,
    amount,
    fee,
    net,
    channel: 'bank',
    account: '•••• 0845',
    created_at: T1,
    paid_at: status === 2 ? T2 : null,
    withdrawn_at: status === 6 ? T2 : null,
    reason: status === 3 ? '收款信息不符' : status === 4 ? '通道退回' : null,
    ...overrides,
  }
}

const makeRules = (overrides = {}) => ({
  available: 50000,
  applied: 0,
  min_cents: 1000,
  fee_cents: 150,
  daily_limit: 2,
  channels: {
    bank: ['account', 'name', 'bank'],
    wechat: ['account', 'name'],
  },
  ...overrides,
})

const makePreview = (overrides = {}) => ({
  amount: 10000,
  fee: 150,
  net: 9850,
  channel: 'bank',
  account: '•••• 0845',
  available: 50000,
  ticket: 'secret-ticket-proof',
  ...overrides,
})

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove +
    ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'), '')
}

function evaluateModule(file, context, names) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*$/gm, '')
    .replace(/^export \{.*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(text + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const code = source(file).split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

// 一台设备上的提现意图：独立于会话凭据的存储，页面实例之间共享。
function createDevice(store = new Map()) {
  const uni = {
    getStorageSync: key => store.get(key) ?? '',
    setStorageSync: (key, value) => { store.set(key, plain(value)) },
    removeStorageSync: key => { store.delete(key) },
  }
  const intents = evaluateModule(
    'request/withdrawal-intent.js',
    { uni, API_ORIGIN: 'https://withdrawals.invalid', wechatAppId: () => 'testA' },
    'readIntent, intentSending, submitIntent, releaseIntent, resolveIntent, reconcileIntent'
  )
  return { store, uni, intents }
}

function createHarness({
  device = createDevice(),
  replies = [],
  owner = 'a',
  appearance = 'A',
  staffStatus = 1,
  initialAuthorized = true,
  usePageScript = false,
} = {}) {
  const session = accountRuntime(
    'withdrawals',
    'readWithdrawals,readWithdrawal,readWithdrawalRules,previewWithdrawal,confirmWithdrawal,cancelWithdrawal',
    replies,
    credential(owner)
  )
  session.profile.value = { user_no: owner }

  const accountPage = evaluateModule(
    'request/account-page.js',
    {
      demoMode: false,
      isSessionAppCurrent: session.isSessionAppCurrent,
      profile: session.profile,
      requestForUser: session.requestForUser,
      signedIn: session.signedIn,
      configurationStatus: session.configurationStatus,
    },
    'readAccountItem, readAccountPage, nonNegativeInt, positiveInt, parseTimestamp'
  )
  const incomeApi = evaluateModule(
    'request/income.js',
    { ...accountPage },
    'readIncome, readIncomeEntries'
  )

  const ref = value => ({ value })
  const computed = get => ({ get value() { return get() } })

  let onLoadHandler = null
  let capturedReset = null
  let capturedLoad = null
  let visible = false
  let generation = 0
  let authorized = initialAuthorized
  let currentStatus = staffStatus
  let activeCtx = null

  const scopeReady = ref(false)
  const scopeLoading = ref(false)
  const scopeError = ref('')

  function clearScope() {
    generation += 1
    activeCtx = null
    scopeReady.value = false
    capturedReset?.()
  }

  async function doLoad() {
    if (!visible) return
    clearScope()
    scopeError.value = ''
    if (!authorized) {
      scopeError.value = '当前无服务人员权限'
      return
    }
    const myGen = generation
    const currentOwner = session.profile.value?.user_no
    if (!currentOwner) {
      scopeError.value = '请先登录'
      return
    }
    scopeLoading.value = true
    const role = Object.freeze({
      role: 'staff',
      role_version: 'a'.repeat(64),
      can_enter: true,
      status: currentStatus,
    })
    const ctxCurrent = () =>
      visible &&
      authorized &&
      myGen === generation &&
      session.profile.value?.user_no === currentOwner &&
      session.signedIn.value &&
      session.configurationStatus.value === 'ready' &&
      session.isSessionAppCurrent()
    const ctx = {
      role,
      owner: currentOwner,
      current: ctxCurrent,
      async request(fn, ...args) {
        if (!ctxCurrent()) throw new Error('身份已变化，请重新进入')
        try {
          const result = await fn(role, ...args)
          if (!ctxCurrent()) throw new Error('身份已变化，请重新进入')
          return result
        } catch (err) {
          if (['role_changed', 'role_unavailable', 'staff_unavailable'].includes(err?.code)) {
            authorized = false
            clearScope()
            scopeError.value = '服务人员身份已变化，请重新进入'
          }
          throw err
        }
      },
    }
    try {
      await capturedLoad(ctx)
      if (!ctxCurrent()) return
      activeCtx = ctx
      scopeReady.value = true
    } catch {
      if (myGen !== generation || !visible) return
      activeCtx = null
      scopeReady.value = false
      scopeError.value = '暂时无法加载收入信息，请重试'
      capturedReset?.()
    } finally {
      if (myGen === generation) scopeLoading.value = false
    }
  }

  function useIncomeScope(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      ready: scopeReady,
      loading: scopeLoading,
      error: scopeError,
      reload: () => doLoad(),
      current: () => (visible && scopeReady.value && authorized && activeCtx && activeCtx.current()) ? activeCtx : null,
    }
  }

  const baseCtx = {
    ref,
    shallowRef: ref,
    computed,
    onLoad: fn => { onLoadHandler = fn },
    useIncomeScope,
    ...device.intents,
    readIncome: incomeApi.readIncome,
    readIncomeEntries: incomeApi.readIncomeEntries,
    readWithdrawals: session.readWithdrawals,
    readWithdrawal: session.readWithdrawal,
    readWithdrawalRules: session.readWithdrawalRules,
    previewWithdrawal: session.previewWithdrawal,
    confirmWithdrawal: session.confirmWithdrawal,
    cancelWithdrawal: session.cancelWithdrawal,
    localTime,
    money,
    crypto: globalThis.crypto,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }

  const liveModule = evaluateModule(
    logic,
    baseCtx,
    'useLiveIncome, parseYuanToCents, centsToInputYuan, formatYuan, formatSignedYuan, formatBeijingTime'
  )

  const exposedNames = [
    'ready', 'loading', 'error', 'tab', 'pageTitle', 'summary',
    'entries', 'entriesLoaded', 'entriesNextBeforeId', 'entriesLoading', 'entriesLoadingMore', 'entriesError', 'expandedEntryId',
    'withdrawals', 'withdrawalsLoaded', 'withdrawalsNextBeforeId', 'withdrawalsLoading', 'withdrawalsLoadingMore', 'withdrawalsError',
    'expandedWithdrawal', 'highlightedWithdrawal', 'inspectingWithdrawal', 'inspectError',
    'rules', 'rulesLoading', 'rulesError',
    'amountInput', 'selectedChannel', 'channelInputs', 'agreed', 'formError',
    'effectiveAvailableText', 'activeChannelFields', 'estimatedQuote',
    'previewDisplay', 'pendingCancel',
    'previewing', 'submitting', 'preparingCancel', 'cancelling', 'verifying',
    'needsReview', 'reviewVerifiedRead', 'reviewMessage', 'notice', 'noticeTone',
    'busy', 'hasPanel', 'canStartPreview',
    'switchTab', 'reload', 'refreshSummary',
    'refreshEntries', 'loadMoreEntries', 'toggleEntry',
    'refreshWithdrawals', 'loadMoreWithdrawals', 'toggleWithdrawal', 'inspectWithdrawal',
    'refreshRules', 'setAmount', 'fillAllAvailable', 'setChannel', 'setChannelField', 'toggleAgreed',
    'requestPreview', 'cancelPreview', 'confirmWithdrawalAction',
    'requestCancelWithdrawal', 'dismissCancel', 'confirmCancelWithdrawal',
    'verifyLatest', 'acknowledgeReview',
  ].join(', ')

  const ui = usePageScript
    ? evaluateVue(page, { ...baseCtx, useLiveIncome: liveModule.useLiveIncome }, exposedNames)
    : liveModule.useLiveIncome()

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...session,
    ...ui,
    helpers: {
      parseYuanToCents: liveModule.parseYuanToCents,
      centsToInputYuan: liveModule.centsToInputYuan,
      formatYuan: liveModule.formatYuan,
      formatSignedYuan: liveModule.formatSignedYuan,
      formatBeijingTime: liveModule.formatBeijingTime,
    },
    onLoad: query => onLoadHandler?.(query),
    show: () => { visible = true; return doLoad() },
    hide: () => { visible = false; scopeLoading.value = false; clearScope() },
    unload: () => { visible = false; scopeLoading.value = false; authorized = false; clearScope() },
    revokeRole: () => { authorized = false; scopeLoading.value = false; clearScope(); scopeError.value = '服务人员身份已变化，请重新进入' },
    switchOwner: nextOwner => { session.profile.value = { user_no: nextOwner } },
    setStaffStatus: nextStatus => { currentStatus = nextStatus },
    pathOf,
    gets: path => session.calls.filter(c => c.method === 'GET' && pathOf(c) === path),
    posts: path => session.calls.filter(c => c.method === 'POST' && pathOf(c) === path),
  }
}

test('scope contract, A/B/C appearances, active/resting staff roles, query safety and load error propagation', async () => {
  for (const [appearance, status] of [['A', 1], ['B', 4], ['C', 1]]) {
    const h = createHarness({
      appearance,
      staffStatus: status,
      usePageScript: true,
      replies: [ok(makeSummary())],
    })
    h.onLoad({ tab: 'summary', owner: 'spoofed', user_no: 'spoofed', role: 'admin' })
    await h.show()
    assert.equal(h.ready.value, true)
    assert.equal(h.loading.value, false)
    assert.equal(h.error.value, '')
    assert.equal(h.tab.value, 'summary')
    assert.equal(h.summary.value.available, 50000)
    assert.equal(h.summary.value.availableText, '500')
    assert.equal(h.gets('income').length, 1)
    assert.equal(h.writes.length, 0)
  }

  // Unknown tab falls back to summary; unauthorized staff shows error without API calls.
  const denied = createHarness({ initialAuthorized: false, replies: [ok(makeSummary())] })
  denied.onLoad({ tab: 'invalid_tab' })
  await denied.show()
  assert.equal(denied.tab.value, 'summary')
  assert.equal(denied.ready.value, false)
  assert.equal(denied.summary.value, null)
  assert.ok(denied.error.value.length > 0)
  assert.equal(denied.calls.length, 0)

  // Initial load error propagates cleanly to scope with empty refs.
  const failed = createHarness({ replies: [Error('offline')] })
  await failed.show()
  assert.equal(failed.ready.value, false)
  assert.equal(failed.summary.value, null)
  assert.match(failed.error.value, /暂时无法加载/)
})

test('never adds pending or frozen to available, shows shortfall, rejects negative balances and inputs', async () => {
  const h = createHarness({
    replies: [
      ok(makeSummary({ balance: 12000, frozen: 90000, pending: 80000, paused: 50000, recovery_due: 2000 })),
      ok(makeSummary({ balance: 12000, frozen: 90000, pending: 80000, paused: 50000, recovery_due: 2000 })),
      ok(makeRules({ available: 10000 })),
    ],
  })
  h.onLoad({ tab: 'summary' })
  await h.show()
  assert.equal(h.summary.value.available, 10000)
  assert.equal(h.summary.value.pending, 80000)
  assert.equal(h.summary.value.frozen, 90000)

  await h.switchTab('cash')
  h.fillAllAvailable()
  assert.equal(h.amountInput.value, '100')

  h.setAmount('100.01')
  h.setChannelField('account', '622200000845')
  h.setChannelField('name', '测试人员')
  h.setChannelField('bank', '测试银行')
  h.toggleAgreed()
  assert.equal(await h.requestPreview(), false)
  assert.match(h.formError.value, /不能超过可提现余额/)
  assert.equal(h.posts('withdrawals/preview').length, 0)

  for (const badAmount of ['-10', '-0.01', '-0', '0', '0.00']) {
    h.setAmount(badAmount)
    assert.equal(await h.requestPreview(), false)
    assert.match(h.formError.value, /有效的提现金额/)
  }

  // Debt shortfall (balance < recovery_due -> available 0) blocks withdrawal.
  const debt = createHarness({
    replies: [
      ok(makeSummary({ balance: 2000, recovery_due: 5000, available: 0, can_apply: false })),
      ok(makeRules({ available: 0 })),
    ],
  })
  debt.onLoad({ tab: 'cash' })
  await debt.show()
  assert.equal(debt.summary.value.shortfall, 3000)
  assert.equal(debt.summary.value.available, 0)
  assert.equal(debt.canStartPreview.value, false)
  debt.fillAllAvailable()
  assert.equal(debt.amountInput.value, '')

  // Negative or inconsistent server summary payloads fail closed on load.
  for (const bad of [
    makeSummary({ balance: -1, available: 0 }),
    makeSummary({ frozen: -1 }),
    makeSummary({ available: -1 }),
    makeSummary({ pending: -1 }),
    makeSummary({ paused: -1 }),
    makeSummary({ review_count: -1 }),
    makeSummary({ recovery_due: -1 }),
    makeSummary({ balance: 50000, recovery_due: 1000, available: 50000 }),
  ]) {
    const badSummary = createHarness({ replies: [ok(bad)] })
    await badSummary.show()
    assert.equal(badSummary.ready.value, false)
    assert.equal(badSummary.summary.value, null)
  }

  // Negative server rules fields fail closed on load.
  for (const badRule of [
    makeRules({ available: -1 }),
    makeRules({ min_cents: -1 }),
    makeRules({ fee_cents: -1 }),
    makeRules({ applied: -1 }),
    makeRules({ daily_limit: -1 }),
  ]) {
    const badRules = createHarness({ replies: [ok(makeSummary()), ok(badRule)] })
    badRules.onLoad({ tab: 'cash' })
    await badRules.show()
    assert.equal(badRules.ready.value, false)
    assert.equal(badRules.rules.value, null)
  }
})

test('paginated income ledger supports all 7 fund kinds, negative formatting, Beijing time and exact details', async () => {
  const kinds = [1, 2, 3, 4, 5, 6, 7]
  const page1Items = Array.from({ length: 20 }, (_, i) => makeEntry(100 - i, kinds[i % kinds.length]))
  const page2Items = [makeEntry(80, 5, { amount: -999 })]

  const h = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: page1Items, next_before_id: 81 }),
      ok({ items: page2Items, next_before_id: null }),
    ],
  })
  h.onLoad({ tab: 'ledger' })
  await h.show()

  assert.equal(h.entries.value.length, 20)
  assert.equal(h.entriesNextBeforeId.value, 81)
  assert.equal(h.entries.value[0].kindLabel, '服务佣金')
  assert.equal(h.entries.value[0].displayAmount, '+¥123.45')
  assert.equal(h.entries.value[1].kindLabel, '提现冻结')
  assert.equal(h.entries.value[1].displayAmount, '-¥200')
  assert.equal(h.entries.value[1].bucketLabel, '可用')
  assert.equal(h.entries.value[2].kindLabel, '提现解冻')
  assert.equal(h.entries.value[2].displayAmount, '+¥200')
  assert.equal(h.entries.value[3].kindLabel, '提现打款')
  assert.equal(h.entries.value[3].displayAmount, '-¥200')
  assert.equal(h.entries.value[3].bucketLabel, '冻结')
  assert.equal(h.entries.value[4].kindLabel, '核准追回')
  assert.equal(h.entries.value[4].displayAmount, '-¥45')
  assert.equal(h.entries.value[5].kindLabel, '出发补偿')
  assert.equal(h.entries.value[6].kindLabel, '错账冲正')
  assert.equal(h.entries.value[0].createdAtText, localTime(Date.parse(T1)))
  assert.doesNotMatch(h.entries.value[4].displayAmount, /¥-/)

  h.toggleEntry(97)
  assert.equal(h.expandedEntryId.value, 97)
  const transferDetails = Object.fromEntries(h.entries.value[3].details)
  assert.equal(transferDetails['可用变动'], '¥0')
  assert.equal(transferDetails['冻结变动'], '-¥200')
  assert.equal(transferDetails['关联提现单'], W1)

  assert.equal(await h.loadMoreEntries(), true)
  assert.equal(h.entries.value.length, 21)
  assert.equal(h.entriesNextBeforeId.value, null)
  assert.equal(h.entries.value[20].displayAmount, '-¥9.99')
  assert.deepEqual(plain(h.gets('income/entries')[1].data), { before_id: 81 })
})

test('paginated withdrawals displays all 7 statuses, masked progress, pagination and read-back detail', async () => {
  const statuses = [0, 1, 5, 2, 3, 4, 6]
  const page1 = Array.from({ length: 20 }, (_, i) => {
    const id = 100 - i
    const status = statuses[i % statuses.length]
    return makeWithdrawal(id, {
      status,
      account: i === 0 ? '••••' : i === 1 ? '•••• 😀123' : '•••• 0845',
      channel: i % 2 === 0 ? 'bank' : 'wechat',
    })
  })
  const page2 = [makeWithdrawal(80, { status: 2 })]
  const detail = makeWithdrawal(100, { status: 1, version: 1, account: '••••' })

  const h = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: page1, next_before_id: 81 }),
      ok({ items: page2, next_before_id: null }),
      ok(detail),
    ],
  })
  h.onLoad({ tab: 'records' })
  await h.show()

  assert.equal(h.withdrawals.value.length, 20)
  assert.deepEqual(
    Array.from(h.withdrawals.value.slice(0, 7), item => item.statusLabel),
    ['待审核', '待打款', '打款中', '已打款', '已驳回', '打款失败', '已撤回']
  )
  assert.equal(h.withdrawals.value[0].account, '••••')
  assert.equal(h.withdrawals.value[1].account, '•••• 😀123')
  assert.equal(h.withdrawals.value[0].canCancel, true)
  assert.equal(h.withdrawals.value[1].canCancel, false)
  assert.equal(h.withdrawals.value[3].paidAtText, localTime(Date.parse(T2)))
  assert.equal(h.withdrawals.value[4].reason, '收款信息不符')
  assert.equal(h.withdrawals.value[5].reason, '通道退回')
  assert.equal(h.withdrawals.value[6].withdrawnAtText, localTime(Date.parse(T2)))

  assert.equal(await h.loadMoreWithdrawals(), true)
  assert.equal(h.withdrawals.value.length, 21)
  assert.equal(h.withdrawalsNextBeforeId.value, null)
  assert.deepEqual(plain(h.gets('withdrawals')[1].data), { before_id: 81 })

  await h.toggleWithdrawal(wNo(100))
  assert.equal(h.expandedWithdrawal.value, wNo(100))
  const updated = h.withdrawals.value.find(item => item.number === wNo(100))
  assert.equal(updated.status, 1)
  assert.equal(updated.canCancel, false)
  assert.equal(h.gets('withdrawals/' + wNo(100)).length, 1)
})

test('strict yuan-to-cents conversion avoids float rounding and uses exact server-enabled channel fields', async () => {
  const h = createHarness({
    replies: [
      ok(makeSummary()),
      ok(makeRules({ channels: { wechat: ['account'] } })),
      ok(makePreview({ amount: 1999, net: 1849, channel: 'wechat', account: '•••• wx99' })),
      ok(makeSummary()),
      ok(makeRules({ channels: {} })),
    ],
  })
  const { parseYuanToCents, centsToInputYuan } = h.helpers
  assert.equal(parseYuanToCents('19.99'), 1999)
  assert.equal(parseYuanToCents('1.15'), 115)
  assert.equal(parseYuanToCents('0.1'), 10)
  assert.equal(parseYuanToCents('0.01'), 1)
  assert.equal(parseYuanToCents('90071992547409.91'), 9007199254740991)
  assert.equal(centsToInputYuan(1999), '19.99')
  assert.equal(centsToInputYuan(1000), '10')
  assert.equal(centsToInputYuan(1010), '10.1')
  for (const bad of ['', '0', '0.00', '-1', '10.123', '010', '1e2', '10.', '.5', '90071992547409.92', '10\n']) {
    assert.equal(parseYuanToCents(bad), null, bad)
  }

  h.onLoad({ tab: 'cash' })
  await h.show()
  assert.equal(h.selectedChannel.value, 'wechat')
  assert.deepEqual(Array.from(h.activeChannelFields.value, f => f.name), ['account'])
  h.setAmount('19.99')
  h.setChannelField('account', '  demo-wx99  ')
  h.setChannelField('name', '不应写入')
  h.setChannelField('id_card', '不应写入')
  h.toggleAgreed()
  assert.equal(await h.requestPreview(), true)
  const sent = h.posts('withdrawals/preview')[0].data
  assert.equal(sent.amount, 1999)
  assert.equal(sent.channel, 'wechat')
  assert.deepEqual(plain(sent.account), { account: 'demo-wx99' })
  assert.match(sent.key, /^[a-zA-Z0-9_-]{1,128}$/)
  // Raw sensitive input is cleared immediately after masked preview is produced.
  assert.deepEqual(plain(h.channelInputs.value), {})
  assert.equal(h.previewDisplay.value.account, '•••• wx99')
  assert.equal('ticket' in h.previewDisplay.value, false)

  // When server disables all channels, preview cannot proceed.
  h.cancelPreview()
  assert.equal(await h.refreshRules(), true)
  assert.equal(h.rules.value.channelOptions.length, 0)
  assert.equal(h.canStartPreview.value, false)
})

test('guarded withdrawal uses unique keys, original masked preview, clears raw data, reads back by number and distinguishes submission from payout', async () => {
  const receipt0 = makeWithdrawal(1, { status: 0, version: 0, amount: 10000, fee: 150, net: 9850, account: '•••• 0845' })
  const h = createHarness({
    replies: [
      ok(makeSummary()),
      ok(makeRules()),
      ok(makePreview()),
      ok(makePreview({ amount: 12000, net: 11850 })),
      ok(receipt0),
      ok(receipt0),
      ok(makeSummary({ balance: 40000, frozen: 30000 })),
      ok({ items: [receipt0], next_before_id: null }),
    ],
  })
  h.onLoad({ tab: 'cash' })
  await h.show()

  h.setAmount('100')
  h.setChannelField('account', '622200000845')
  h.setChannelField('name', '测试人员')
  h.setChannelField('bank', '测试银行')
  h.toggleAgreed()
  assert.equal(await h.requestPreview(), true)
  // Preview does NOT auto-submit.
  assert.equal(h.posts('withdrawals').length, 0)
  assert.deepEqual(plain(h.channelInputs.value), {})
  assert.equal(h.previewDisplay.value.account, '•••• 0845')

  // Cancel and preview again -> must generate a different unique key.
  h.cancelPreview()
  h.setAmount('120')
  h.setChannelField('account', '622200000845')
  h.setChannelField('name', '测试人员')
  h.setChannelField('bank', '测试银行')
  h.toggleAgreed()
  assert.equal(await h.requestPreview(), true)
  const key1 = h.posts('withdrawals/preview')[0].data.key
  const key2 = h.posts('withdrawals/preview')[1].data.key
  assert.notEqual(key1, key2)
  assert.match(key1, /^[a-zA-Z0-9_-]{1,128}$/)
  assert.match(key2, /^[a-zA-Z0-9_-]{1,128}$/)

  // Re-adjust mock expectations using a clean single attempt for full confirm + read-back verification.
  const h2 = createHarness({
    replies: [
      ok(makeSummary()),
      ok(makeRules()),
      ok(makePreview()),
      ok(receipt0),
      ok(receipt0),
      ok(makeSummary({ balance: 40000, frozen: 30000 })),
      ok({ items: [receipt0], next_before_id: null }),
    ],
  })
  h2.onLoad({ tab: 'cash' })
  await h2.show()
  h2.setAmount('100')
  h2.setChannelField('account', '622200000845')
  h2.setChannelField('name', '测试人员')
  h2.setChannelField('bank', '测试银行')
  h2.toggleAgreed()
  assert.equal(await h2.requestPreview(), true)
  assert.equal(await h2.confirmWithdrawalAction(), true)
  assert.equal(h2.posts('withdrawals').length, 1)
  assert.equal(h2.gets('withdrawals/' + W1).length, 1)
  assert.equal(h2.tab.value, 'records')
  assert.equal(h2.highlightedWithdrawal.value, W1)
  assert.equal(h2.expandedWithdrawal.value, W1)
  assert.equal(h2.noticeTone.value, 'info')
  assert.match(h2.notice.value, /冻结全额/)
  assert.match(h2.notice.value, /尚未打款/)
  assert.equal(h2.writes.length, 0)
  // Cannot replay confirm after consumption.
  assert.equal(await h2.confirmWithdrawalAction(), false)
  assert.equal(h2.posts('withdrawals').length, 1)
})

test('unknown outcome on confirm (offline, 500, 409, confirmation_required) never retries and requires verified review', async () => {
  const futureIso = new Date(Date.now() + 3600000).toISOString()
  for (const mode of ['offline', '500', '409', 'confirmation_required']) {
    const confirmReply = mode === 'offline'
      ? Error('offline')
      : mode === '500'
        ? { statusCode: 500, data: { message: '数据库内部异常' } }
        : mode === '409'
          ? { statusCode: 409, data: { code: 'withdrawal_conflict', message: '敏感内部信息' } }
          : { statusCode: 401, data: { code: 'session_expired' } }
    const replies = [
      ok(makeSummary()),
      ok(makeRules()),
      ok(makePreview()),
      confirmReply,
      ...(mode === 'confirmation_required' ? [ok({ token: 'test-a-2', expires_at: futureIso, user_no: 'a' })] : []),
      // First verification read fails -> acknowledgeReview must stay blocked.
      Error('offline'),
      // Retry verification read succeeds -> acknowledgeReview unlocks.
      ok(makeSummary()),
      ok({ items: [], next_before_id: null }),
    ]
    const h = createHarness({ replies })
    h.onLoad({ tab: 'cash' })
    await h.show()
    h.setAmount('100')
    h.setChannelField('account', '622200000845')
    h.setChannelField('name', '测试人员')
    h.setChannelField('bank', '测试银行')
    h.toggleAgreed()
    assert.equal(await h.requestPreview(), true)
    assert.equal(await h.confirmWithdrawalAction(), false)
    assert.equal(h.posts('withdrawals').length, 1)
    assert.equal(h.needsReview.value, true)
    assert.equal(h.reviewVerifiedRead.value, false)
    assert.doesNotMatch(h.reviewMessage.value, /数据库内部异常|敏感内部信息/)
    assert.equal(h.acknowledgeReview(), false)
    assert.equal(await h.requestPreview(), false)

    // Verification read succeeds via verifyLatest(), then user explicitly acknowledges.
    assert.equal(await h.verifyLatest(), true)
    assert.equal(h.reviewVerifiedRead.value, true)
    assert.equal(h.needsReview.value, true)
    assert.equal(h.acknowledgeReview(), true)
    assert.equal(h.needsReview.value, false)
    // Only the shared session client may persist the refreshed credential.
    assert.deepEqual(plain(h.writes), mode === 'confirmation_required'
      ? [{ token: 'test-a-2', expires_at: futureIso, user_no: 'a' }] : [])
  }

  // Failed post-submit read-back also locks behind needsReview with read-back number.
  const receipt0 = makeWithdrawal(1, { status: 0, version: 0 })
  const badReadBack = createHarness({
    replies: [
      ok(makeSummary()),
      ok(makeRules()),
      ok(makePreview()),
      ok(receipt0),
      Error('offline'),
      ok(makeSummary({ balance: 40000, frozen: 30000 })),
      ok({ items: [receipt0], next_before_id: null }),
      ok(receipt0),
    ],
  })
  badReadBack.onLoad({ tab: 'cash' })
  await badReadBack.show()
  badReadBack.setAmount('100')
  badReadBack.setChannelField('account', '622200000845')
  badReadBack.setChannelField('name', '测试人员')
  badReadBack.setChannelField('bank', '测试银行')
  badReadBack.toggleAgreed()
  assert.equal(await badReadBack.requestPreview(), true)
  assert.equal(await badReadBack.confirmWithdrawalAction(), false)
  assert.equal(badReadBack.needsReview.value, true)
  assert.equal(badReadBack.reviewVerifiedRead.value, false)
  assert.equal(badReadBack.acknowledgeReview(), false)
  assert.equal(await badReadBack.reload(), true)
  assert.equal(badReadBack.reviewVerifiedRead.value, true)
  assert.equal(badReadBack.highlightedWithdrawal.value, W1)
  assert.equal(badReadBack.acknowledgeReview(), true)
})

test('explicit withdrawal cancellation supports version 0, rejects stale status, and guards cancel uncertainty', async () => {
  const rowV0 = makeWithdrawal(1, { status: 0, version: 0 })
  const cancelledV1 = makeWithdrawal(1, { status: 6, version: 1, fee: 0, net: null, withdrawn_at: T2 })
  const h = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      ok(rowV0),
      ok(cancelledV1),
      ok(cancelledV1),
      ok(makeSummary({ frozen: 10000 })),
      ok({ items: [cancelledV1], next_before_id: null }),
    ],
  })
  h.onLoad({ tab: 'records' })
  await h.show()

  assert.equal(await h.requestCancelWithdrawal(W1), true)
  assert.equal(h.pendingCancel.value.version, 0)
  assert.equal(h.posts('withdrawals/' + W1 + '/cancel').length, 0)
  assert.equal(await h.confirmCancelWithdrawal(), true)
  assert.deepEqual(plain(h.posts('withdrawals/' + W1 + '/cancel')[0].data), { version: 0 })
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.withdrawals.value[0].status, 6)

  // Stale list says status 0, but fresh readWithdrawal returns status 1 (待打款) -> blocks cancel.
  const stale = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      ok(makeWithdrawal(1, { status: 1, version: 2 })),
    ],
  })
  stale.onLoad({ tab: 'records' })
  await stale.show()
  assert.equal(await stale.requestCancelWithdrawal(W1), false)
  assert.equal(stale.pendingCancel.value, null)
  assert.equal(stale.withdrawals.value[0].status, 1)
  assert.equal(stale.posts('withdrawals/' + W1 + '/cancel').length, 0)

  // Fresh read fails -> never falls back to stale list row.
  const readFail = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      Error('offline'),
    ],
  })
  readFail.onLoad({ tab: 'records' })
  await readFail.show()
  assert.equal(await readFail.requestCancelWithdrawal(W1), false)
  assert.equal(readFail.pendingCancel.value, null)
  assert.equal(readFail.posts('withdrawals/' + W1 + '/cancel').length, 0)

  // Fresh read returns version 2 instead of list version 0 -> sends version 2.
  const v2Row = makeWithdrawal(1, { status: 0, version: 2 })
  const v3Cancelled = makeWithdrawal(1, { status: 6, version: 3, fee: 0, net: null, withdrawn_at: T2 })
  const versionUpdated = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      ok(v2Row),
      ok(v3Cancelled),
      ok(v3Cancelled),
      ok(makeSummary()),
      ok({ items: [v3Cancelled], next_before_id: null }),
    ],
  })
  versionUpdated.onLoad({ tab: 'records' })
  await versionUpdated.show()
  assert.equal(await versionUpdated.requestCancelWithdrawal(W1), true)
  assert.equal(await versionUpdated.confirmCancelWithdrawal(), true)
  assert.deepEqual(plain(versionUpdated.posts('withdrawals/' + W1 + '/cancel')[0].data), { version: 2 })

  // Cancel network uncertainty enters needsReview without retrying.
  const cancelFail = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      ok(rowV0),
      Error('offline'),
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      ok(rowV0),
    ],
  })
  cancelFail.onLoad({ tab: 'records' })
  await cancelFail.show()
  assert.equal(await cancelFail.requestCancelWithdrawal(W1), true)
  assert.equal(await cancelFail.confirmCancelWithdrawal(), false)
  assert.equal(cancelFail.posts('withdrawals/' + W1 + '/cancel').length, 1)
  assert.equal(cancelFail.needsReview.value, true)
  assert.equal(cancelFail.reviewVerifiedRead.value, true)
  assert.equal(cancelFail.acknowledgeReview(), true)
})

test('double taps, stale balances, hide/late responses, owner switch and unverifiedRenewals are strictly guarded', async () => {
  // Double-tap preview sends only 1 request.
  const previewGate = delayed(ok(makePreview()))
  const confirmGate = delayed(ok(makeWithdrawal(1, { status: 0, version: 0 })))
  const doubleAct = createHarness({
    replies: [
      ok(makeSummary()),
      ok(makeRules()),
      previewGate.handler,
      confirmGate.handler,
      ok(makeWithdrawal(1, { status: 0, version: 0 })),
      ok(makeSummary({ balance: 40000, frozen: 30000 })),
      ok({ items: [makeWithdrawal(1, { status: 0, version: 0 })], next_before_id: null }),
    ],
  })
  doubleAct.onLoad({ tab: 'cash' })
  await doubleAct.show()
  doubleAct.setAmount('100')
  doubleAct.setChannelField('account', '622200000845')
  doubleAct.setChannelField('name', '测试人员')
  doubleAct.setChannelField('bank', '测试银行')
  doubleAct.toggleAgreed()
  const p1 = doubleAct.requestPreview()
  const p2 = doubleAct.requestPreview()
  await previewGate.started
  assert.equal(doubleAct.posts('withdrawals/preview').length, 1)
  previewGate.release()
  assert.deepEqual(await Promise.all([p1, p2]), [true, false])

  // Double-tap confirm sends only 1 request.
  const c1 = doubleAct.confirmWithdrawalAction()
  const c2 = doubleAct.confirmWithdrawalAction()
  await confirmGate.started
  assert.equal(doubleAct.posts('withdrawals').length, 1)
  confirmGate.release()
  assert.deepEqual(await Promise.all([c1, c2]), [true, false])

  // Double-tap loadMoreEntries sends only 1 request.
  const entriesPage1 = Array.from({ length: 20 }, (_, i) => makeEntry(50 - i, 1))
  const moreEntriesGate = delayed(ok({ items: [makeEntry(30, 1)], next_before_id: null }))
  const doubleMore = createHarness({
    replies: [ok(makeSummary()), ok({ items: entriesPage1, next_before_id: 31 }), moreEntriesGate.handler],
  })
  doubleMore.onLoad({ tab: 'ledger' })
  await doubleMore.show()
  const m1 = doubleMore.loadMoreEntries()
  const m2 = doubleMore.loadMoreEntries()
  await moreEntriesGate.started
  assert.equal(doubleMore.gets('income/entries').length, 2)
  moreEntriesGate.release()
  assert.deepEqual(await Promise.all([m1, m2]), [true, false])

  // Double-tap loadMoreWithdrawals sends only 1 request.
  const wdPage1 = Array.from({ length: 20 }, (_, i) => makeWithdrawal(50 - i, { status: 0 }))
  const moreWdGate = delayed(ok({ items: [makeWithdrawal(30, { status: 0 })], next_before_id: null }))
  const doubleWdMore = createHarness({
    replies: [ok(makeSummary()), ok({ items: wdPage1, next_before_id: 31 }), moreWdGate.handler],
  })
  doubleWdMore.onLoad({ tab: 'records' })
  await doubleWdMore.show()
  const w1 = doubleWdMore.loadMoreWithdrawals()
  const w2 = doubleWdMore.loadMoreWithdrawals()
  await moreWdGate.started
  assert.equal(doubleWdMore.gets('withdrawals').length, 2)
  moreWdGate.release()
  assert.deepEqual(await Promise.all([w1, w2]), [true, false])

  // Double-tap requestCancelWithdrawal sends only 1 detail read.
  const rowV0 = makeWithdrawal(1, { status: 0, version: 0 })
  const cancelReadGate = delayed(ok(rowV0))
  const cancelPostGate = delayed(ok(makeWithdrawal(1, { status: 6, version: 1, fee: 0, net: null, withdrawn_at: T2 })))
  const doubleCancel = createHarness({
    replies: [
      ok(makeSummary()),
      ok({ items: [rowV0], next_before_id: null }),
      cancelReadGate.handler,
      cancelPostGate.handler,
      ok(makeWithdrawal(1, { status: 6, version: 1, fee: 0, net: null, withdrawn_at: T2 })),
      ok(makeSummary()),
      ok({ items: [makeWithdrawal(1, { status: 6, version: 1, fee: 0, net: null, withdrawn_at: T2 })], next_before_id: null }),
    ],
  })
  doubleCancel.onLoad({ tab: 'records' })
  await doubleCancel.show()
  const r1 = doubleCancel.requestCancelWithdrawal(W1)
  const r2 = doubleCancel.requestCancelWithdrawal(W1)
  await cancelReadGate.started
  assert.equal(doubleCancel.gets('withdrawals/' + W1).length, 1)
  cancelReadGate.release()
  assert.deepEqual(await Promise.all([r1, r2]), [true, false])

  const k1 = doubleCancel.confirmCancelWithdrawal()
  const k2 = doubleCancel.confirmCancelWithdrawal()
  await cancelPostGate.started
  assert.equal(doubleCancel.posts('withdrawals/' + W1 + '/cancel').length, 1)
  cancelPostGate.release()
  assert.deepEqual(await Promise.all([k1, k2]), [true, false])

  // Stale balance (summary.available > rules.available) uses the smaller value.
  const staleBal = createHarness({
    replies: [ok(makeSummary({ balance: 50000 })), ok(makeRules({ available: 5000 }))],
  })
  staleBal.onLoad({ tab: 'cash' })
  await staleBal.show()
  staleBal.fillAllAvailable()
  assert.equal(staleBal.amountInput.value, '50')
  staleBal.setAmount('60')
  staleBal.setChannelField('account', '622200000845')
  staleBal.setChannelField('name', '测试人员')
  staleBal.setChannelField('bank', '测试银行')
  staleBal.toggleAgreed()
  assert.equal(await staleBal.requestPreview(), false)
  assert.match(staleBal.formError.value, /不能超过可提现余额/)

  // Hide during in-flight preview discards response and wipes drafts.
  const stalePreviewGate = delayed(ok(makePreview()))
  const hidePreview = createHarness({
    replies: [ok(makeSummary()), ok(makeRules()), stalePreviewGate.handler, ok(makeSummary()), ok(makeRules())],
  })
  hidePreview.onLoad({ tab: 'cash' })
  await hidePreview.show()
  hidePreview.setAmount('100')
  hidePreview.setChannelField('account', '622200000845')
  hidePreview.setChannelField('name', '测试人员')
  hidePreview.setChannelField('bank', '测试银行')
  hidePreview.toggleAgreed()
  const inflight = hidePreview.requestPreview()
  await stalePreviewGate.started
  hidePreview.hide()
  assert.equal(hidePreview.previewing.value, false)
  assert.deepEqual(plain(hidePreview.channelInputs.value), {})
  await hidePreview.show()
  stalePreviewGate.release()
  assert.equal(await inflight, false)
  assert.equal(hidePreview.previewDisplay.value, null)

  // Owner switch after preview blocks confirm without sending POST.
  const ownerSwitch = createHarness({ replies: [ok(makeSummary()), ok(makeRules()), ok(makePreview())] })
  ownerSwitch.onLoad({ tab: 'cash' })
  await ownerSwitch.show()
  ownerSwitch.setAmount('100')
  ownerSwitch.setChannelField('account', '622200000845')
  ownerSwitch.setChannelField('name', '测试人员')
  ownerSwitch.setChannelField('bank', '测试银行')
  ownerSwitch.toggleAgreed()
  assert.equal(await ownerSwitch.requestPreview(), true)
  ownerSwitch.switchOwner('b')
  assert.equal(await ownerSwitch.confirmWithdrawalAction(), false)
  assert.equal(ownerSwitch.posts('withdrawals').length, 0)

  // unverifiedRenewals change after preview blocks confirm without sending POST and enters review.
  const renewal = createHarness({
    replies: [
      ok(makeSummary()),
      ok(makeRules()),
      ok(makePreview()),
      ok(makeSummary()),
      ok({ items: [], next_before_id: null }),
    ],
  })
  renewal.onLoad({ tab: 'cash' })
  await renewal.show()
  renewal.setAmount('100')
  renewal.setChannelField('account', '622200000845')
  renewal.setChannelField('name', '测试人员')
  renewal.setChannelField('bank', '测试银行')
  renewal.toggleAgreed()
  assert.equal(await renewal.requestPreview(), true)
  renewal.unverifiedRenewals.value += 1
  assert.equal(await renewal.confirmWithdrawalAction(), false)
  assert.equal(renewal.posts('withdrawals').length, 0)
  assert.equal(renewal.needsReview.value, true)
  assert.equal(renewal.reviewVerifiedRead.value, true)
  assert.equal(renewal.writes.length, 0)
})

async function fillAndPreview(h, amount = '100') {
  h.setAmount(amount)
  h.setChannelField('account', '622200000845')
  h.setChannelField('name', '测试人员')
  h.setChannelField('bank', '测试银行')
  h.toggleAgreed()
  return h.requestPreview()
}

async function openCash(device, replies, options = {}) {
  const h = createHarness({ device, replies, ...options })
  h.onLoad({ tab: 'cash' })
  await h.show()
  return h
}

const keyOf = (h, index = 0) => h.posts('withdrawals/preview')[index].data.key
const emptyList = () => ok({ items: [], next_before_id: null })
const cashReads = () => [ok(makeSummary()), ok(makeRules())]

test('unload during submit keeps the intent; no review clears until the original request settles', async () => {
  const device = createDevice()
  const receipt = makeWithdrawal(1)
  const gate = delayed(ok(receipt))
  const first = await openCash(device, [...cashReads(), ok(makePreview()), gate.handler])
  assert.equal(await fillAndPreview(first), true)
  const submitting = first.confirmWithdrawalAction()
  await gate.started
  first.unload()

  const again = await openCash(device, [
    ok(makeSummary()), emptyList(),
    ok(makeSummary()), ok({ items: [receipt], next_before_id: null }), ok(receipt),
  ])
  assert.equal(again.needsReview.value, true)
  assert.equal(again.tab.value, 'records')
  assert.equal(await again.requestPreview(), false)
  assert.equal(await again.verifyLatest(), false)
  assert.equal(again.acknowledgeReview(), false)
  assert.match(again.reviewMessage.value, /仍在处理/)

  gate.release()
  assert.equal(await submitting, false)
  assert.equal(await again.verifyLatest(), true)
  assert.equal(again.highlightedWithdrawal.value, W1)
  assert.equal(again.acknowledgeReview(), true)
  assert.equal(device.store.size, 0)
  assert.equal(first.posts('withdrawals').length, 1)
  assert.equal(again.posts('withdrawals').length + again.posts('withdrawals/preview').length, 0)
})

test('lost receipt survives a restart, stores no account data and reuses the key after reconciliation', async () => {
  const device = createDevice()
  const first = await openCash(device, [...cashReads(), ok(makePreview()), Error('offline'), ok(makeSummary()), emptyList()])
  assert.equal(await fillAndPreview(first), true)
  assert.equal(await first.confirmWithdrawalAction(), false)

  const [[slot, stored]] = [...device.store]
  assert.match(slot, /testA:a$/)
  assert.deepEqual(Object.keys(stored).sort(), ['amount', 'channel', 'key', 'number', 'open', 'release', 'seen'])
  assert.doesNotMatch(JSON.stringify(stored), /622200|••••|测试|secret-ticket/)

  const receipt = makeWithdrawal(1)
  const again = await openCash(createDevice(device.store), [
    ok(makeSummary()), emptyList(),
    ok(makeSummary()), emptyList(),
    ...cashReads(), ok(makePreview()), ok(receipt), ok(receipt), ok(makeSummary()), ok({ items: [receipt], next_before_id: null }),
  ])
  assert.equal(again.needsReview.value, true)
  assert.equal(again.acknowledgeReview(), false)
  assert.equal(again.calls.some(call => call.method === 'POST'), false)
  assert.equal(await again.verifyLatest(), true)
  assert.equal(again.acknowledgeReview(), true)
  await again.switchTab('cash')
  assert.equal(await fillAndPreview(again), true)
  assert.equal(keyOf(again), keyOf(first))
  assert.equal(await again.confirmWithdrawalAction(), true)
  assert.equal(device.store.size, 0)
})

async function ambiguousThenReviewed(device, records, later) {
  const h = await openCash(device, [
    ...cashReads(), ok(makePreview()), Error('offline'),
    ok(makeSummary()), ok({ items: records, next_before_id: null }),
    ...cashReads(), ...later,
  ])
  assert.equal(await fillAndPreview(h), true)
  assert.equal(await h.confirmWithdrawalAction(), false)
  assert.equal(h.acknowledgeReview(), true)
  await h.switchTab('cash')
  return h
}

test('a reused key returning an already listed withdrawal does not claim a second freeze', async () => {
  const device = createDevice()
  const receipt = makeWithdrawal(1)
  const h = await ambiguousThenReviewed(device, [receipt], [
    ok(makePreview()), ok(receipt), ok(receipt), ok(makeSummary()), ok({ items: [receipt], next_before_id: null }),
  ])
  assert.equal(await fillAndPreview(h), true)
  assert.equal(keyOf(h, 1), keyOf(h, 0))
  assert.equal(await h.confirmWithdrawalAction(), true)
  assert.match(h.notice.value, /此前已生成/)
  assert.equal(device.store.size, 0)
})

test('after reconciliation a different amount gets a new key; a refused reused key requires another review', async () => {
  const changed = await ambiguousThenReviewed(createDevice(), [], [ok(makePreview({ amount: 12000, net: 11850 }))])
  assert.equal(await fillAndPreview(changed, '120'), true)
  assert.notEqual(keyOf(changed, 1), keyOf(changed, 0))

  for (const statusCode of [409, 422]) {
    const device = createDevice()
    const h = await ambiguousThenReviewed(device, [], [
      { statusCode, data: {} }, ok(makeSummary()), emptyList(),
      ...cashReads(), ok(makePreview()),
    ])
    assert.equal(await fillAndPreview(h), false)
    assert.equal(keyOf(h, 1), keyOf(h, 0))
    assert.equal(h.needsReview.value, true)
    assert.equal(h.acknowledgeReview(), true)
    assert.equal(device.store.size, 0)
    await h.switchTab('cash')
    assert.equal(await fillAndPreview(h), true)
    assert.notEqual(keyOf(h, 2), keyOf(h, 0))
  }
})

test('definite rejection, including a late one, leaves no pending intent', async () => {
  for (const statusCode of [400, 422]) {
    const device = createDevice()
    const h = await openCash(device, [
      ...cashReads(), ok(makePreview()), { statusCode, data: { message: '内部原因' } },
      ...cashReads(), ok(makePreview()),
    ])
    assert.equal(await fillAndPreview(h), true)
    assert.equal(await h.confirmWithdrawalAction(), false)
    assert.equal(h.needsReview.value, false)
    assert.match(h.formError.value, /资金未冻结/)
    assert.equal(device.store.size, 0)
    assert.equal(await fillAndPreview(h), true)
    assert.notEqual(keyOf(h, 1), keyOf(h, 0))
  }

  const device = createDevice()
  const gate = delayed({ statusCode: 422, data: {} })
  const h = await openCash(device, [...cashReads(), ok(makePreview()), gate.handler])
  assert.equal(await fillAndPreview(h), true)
  const submitting = h.confirmWithdrawalAction()
  await gate.started
  h.hide()
  gate.release()
  assert.equal(await submitting, false)
  assert.equal(device.store.size, 0)
})

test('intents never cross owners; other open pages cannot submit; cancel and storage failure send nothing', async () => {
  const device = createDevice()
  const stale = await openCash(device, [...cashReads(), ok(makePreview())])
  assert.equal(await fillAndPreview(stale), true)
  const first = await openCash(device, [...cashReads(), ok(makePreview()), Error('offline'), ok(makeSummary()), emptyList()])
  assert.equal(await fillAndPreview(first), true)
  assert.equal(await first.confirmWithdrawalAction(), false)
  assert.equal(await stale.confirmWithdrawalAction(), false)
  assert.equal(stale.needsReview.value, true)
  assert.equal(stale.posts('withdrawals').length, 0)

  const other = await openCash(device, [...cashReads(), ok(makePreview())], { owner: 'b' })
  assert.equal(other.needsReview.value, false)
  assert.equal(await fillAndPreview(other), true)
  assert.notEqual(keyOf(other), keyOf(first))
  assert.equal(other.cancelPreview(), true)
  assert.equal(await other.confirmWithdrawalAction(), false)
  assert.equal(other.posts('withdrawals').length, 0)
  assert.equal(device.store.size, 1)

  const full = createDevice()
  full.uni.setStorageSync = () => { throw Error('full') }
  const h = await openCash(full, [...cashReads(), ok(makePreview()), ...cashReads()])
  assert.equal(await fillAndPreview(h), true)
  assert.equal(await h.confirmWithdrawalAction(), false)
  assert.equal(h.posts('withdrawals').length, 0)
  assert.equal(h.needsReview.value, false)
  assert.match(h.formError.value, /本次未提交/)
})

test('compile-time isolation preserves offline preview and excludes preview/storage/logs/lifecycle hooks from live build', () => {
  const preview = source(page, true)
  const live = source(page) + '\n' + source(logic) + '\n' + source(component)

  for (const token of ['withdrawFunds', 'withdrawEvent', 'IncomeSecond', 'WithdrawalSecond', 'BalanceThird', '开发预览']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-income|live_income|useStaffScope/)

  for (const token of [
    'useIncomeScope', 'submitIntent', 'readIncome', 'readIncomeEntries',
    'readWithdrawals', 'readWithdrawal', 'readWithdrawalRules',
    'previewWithdrawal', 'confirmWithdrawal', 'cancelWithdrawal',
    'localTime', 'money',
  ]) {
    assert.ok(live.includes(token), token)
  }
  // 收入页不能退回只认在职人员的范围，否则停用人员看不到本人收入。
  assert.doesNotMatch(live, /useStaffScope/)
  assert.doesNotMatch(
    live,
    /store\/local|utils\/income|\/mock\/|IncomeSecond|WithdrawalSecond|BalanceThird|care-icons|demoMode|setStorage|getStorage|console\.|\bonShow\b|\bonHide\b|\bonUnload\b|开发预览|本地预览|模拟卡尾号/
  )
})
