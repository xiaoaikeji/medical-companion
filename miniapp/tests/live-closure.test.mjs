import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const pageFile = 'pages/ucenter/closure.vue'
const logicFile = 'pages/ucenter/live-closure.js'
const componentFile = 'pages/ucenter/components/live_closure.vue'

const USER_ROLE = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
const STAFF_ROLE = { role: 'staff', role_version: 'b'.repeat(64), can_enter: true, status: 1 }
const USER_ROLE_NEXT = { role: 'user', role_version: 'c'.repeat(64), can_enter: true, status: 1 }

const BASE_PROGRESS = {
  account_status: 'active',
  request_status: 'none',
  number: null,
  requested_at: null,
  reason_code: null,
  can_submit: false,
}

const ZERO_BENEFITS = {
  coupons: 0,
  held_coupons: 0,
  points: 0,
  available_points: 0,
  held_points: 0,
  cards: 0,
  remaining_units: 0,
  paid_memberships: 0,
}

const ZERO_FUNDS = {
  pending_cents: 0,
  paused_cents: 0,
  review_count: 0,
  balance_cents: 0,
  available_cents: 0,
  frozen_cents: 0,
  withdrawal_cents: 0,
  recovery_cents: 0,
  minimum_cents: 1000,
}

const COUPON_1 = {
  id: 12,
  name: '陪诊满减券',
  minimum: 10000,
  discount: 1500,
  scope: 'all',
  points: true,
  status: 'available',
  starts_at: '2026-12-11T01:02:03.000Z',
  expires_at: '2027-01-18T01:02:03.000Z',
}

const COUPON_2 = {
  id: 17,
  name: '专项陪诊券',
  minimum: 0,
  discount: 2050,
  scope: 'items',
  points: false,
  status: 'future',
  starts_at: '2027-01-01T00:00:00.000Z',
  expires_at: '2027-02-01T00:00:00.000Z',
}

const ALL_CODES = [
  ['request_review', 'review'],
  ['request_unknown', 'review'],
  ['order_review', 'review'],
  ['payment_review', 'review'],
  ['refund_review', 'review'],
  ['purchase_review', 'review'],
  ['paid_membership', 'review'],
  ['remaining_pass', 'review'],
  ['negative_points', 'review'],
  ['benefits_unknown', 'review'],
  ['commission_paused', 'review'],
  ['commission_review', 'review'],
  ['low_balance', 'review'],
  ['recovery_due', 'review'],
  ['funds_unknown', 'review'],
  ['unknown', 'review'],
  ['request_pending', 'pending'],
  ['buyer_orders', 'pending'],
  ['staff_orders', 'pending'],
  ['refund_pending', 'pending'],
  ['case_pending', 'pending'],
  ['compensation_pending', 'pending'],
  ['purchase_pending', 'pending'],
  ['pass_held', 'pending'],
  ['coupon_held', 'pending'],
  ['points_held', 'pending'],
  ['commission_pending', 'pending'],
  ['balance', 'pending'],
  ['frozen', 'pending'],
  ['withdrawal_pending', 'pending'],
  ['positive_points', 'needs_waiver'],
  ['free_coupons', 'needs_waiver'],
]

const makeCheck = (overrides = {}) => ({
  progress: { ...BASE_PROGRESS },
  screen: 'none_seen',
  issues: [],
  benefits: { ...ZERO_BENEFITS },
  funds: { ...ZERO_FUNDS },
  ...overrides,
})

const makeFreeCheck = (coupons = 2, points = 80) => {
  const issues = []
  if (coupons > 0) issues.push({ code: 'free_coupons', level: 'needs_waiver', count: coupons, numbers: [] })
  if (points > 0) issues.push({ code: 'positive_points', level: 'needs_waiver', count: 1, numbers: [] })
  return makeCheck({
    screen: coupons > 0 || points > 0 ? 'needs_waiver' : 'none_seen',
    issues,
    benefits: { ...ZERO_BENEFITS, coupons, points, available_points: points },
  })
}

const makePreview = ({ coupons = [COUPON_1, COUPON_2], points = 80, confirmation = 'e'.repeat(64), next_step = 'review_benefits', checkOverride = null } = {}) => ({
  check: checkOverride || makeFreeCheck(coupons.length, points),
  free_coupons: coupons,
  confirmation,
  next_step,
  selection_checked: false,
  submitted: false,
  waived: false,
  can_withdraw: false,
})

const makeConfirmed = preview => ({
  ...preview,
  confirmation: null,
  next_step: 'unavailable',
  selection_checked: true,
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
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function createHarness({
  replies = [],
  owner = '202612300001',
  profileData = undefined,
  appearance = 'A',
  checkAppAccessImpl = null,
  demo = false,
  initialRenewal = 0,
  trackDisplays = false,
} = {}) {
  const rt = accountRuntime(
    'account-cancellation',
    'readAccountCancellationProgress,readAccountCancellationCheck,previewAccountCancellation,confirmAccountCancellationBenefits',
    replies,
    credential(owner),
    'testA',
    { demo }
  )

  const initialProfile = profileData !== undefined
    ? profileData
    : { user_no: owner, nickname: '测试用户', mobile: '13800138899' }
  rt.profile.value = initialProfile
  rt.unverifiedRenewals.value = initialRenewal

  const watchers = []
  function notifyWatchers() {
    for (const fn of watchers.slice()) fn()
  }

  function makeSyncRef(target) {
    let inner = target.value
    Object.defineProperty(target, 'value', {
      configurable: true,
      enumerable: true,
      get: () => inner,
      set: next => {
        if (Object.is(inner, next)) return
        inner = next
        notifyWatchers()
      },
    })
  }
  makeSyncRef(rt.signedIn)
  makeSyncRef(rt.profile)
  makeSyncRef(rt.configurationStatus)
  makeSyncRef(rt.unverifiedRenewals)

  const proxyObjects = new WeakSet()
  const wrapProxy = value => {
    if (!value || typeof value !== 'object') return value
    const proxied = new Proxy(value, {})
    proxyObjects.add(proxied)
    return proxied
  }
  let reads = 0
  const ref = value => {
    let inner = wrapProxy(value)
    return {
      get value() { reads++; return inner },
      set value(next) { inner = wrapProxy(next) },
    }
  }
  const shallowRef = value => ({ value })
  // Vue retains the initial value of a computed property with no reactive
  // dependencies. In particular the first render can happen before onShow.
  const computed = get => {
    let constant = false, initial
    return { get value() {
      if (constant) return initial
      const before = reads
      initial = get()
      constant = reads === before
      return initial
    } }
  }
  const watch = (_sources, handler) => {
    watchers.push(handler)
    return () => {
      const idx = watchers.indexOf(handler)
      if (idx >= 0) watchers.splice(idx, 1)
    }
  }

  let onShowCb = null
  let onHideCb = null
  let onUnloadCb = null

  const confirmCalls = []
  const capturedDisplays = []
  const wrappedConfirm = async (role, display, selection) => {
    confirmCalls.push({ role, display, selection, wasProxied: proxyObjects.has(display) })
    if (trackDisplays) capturedDisplays.push(display)
    return rt.confirmAccountCancellationBenefits(role, display, selection)
  }

  const baseCtx = {
    ref,
    shallowRef,
    computed,
    watch,
    onShow: cb => { onShowCb = cb },
    onHide: cb => { onHideCb = cb },
    onUnload: cb => { onUnloadCb = cb },
    configurationStatus: rt.configurationStatus,
    demoMode: rt.demoMode,
    isSessionAppCurrent: rt.isSessionAppCurrent,
    profile: rt.profile,
    readProfile: rt.readProfile,
    readSessionRole: rt.readSessionRole,
    signedIn: rt.signedIn,
    unverifiedRenewals: rt.unverifiedRenewals,
    checkAppAccess: checkAppAccessImpl || (async () => {}),
    localTime,
    readAccountCancellationCheck: rt.readAccountCancellationCheck,
    previewAccountCancellation: rt.previewAccountCancellation,
    confirmAccountCancellationBenefits: wrappedConfirm,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }

  const { useLiveClosure } = evaluateModule(logicFile, baseCtx, 'useLiveClosure')
  const ui = evaluateVue(
    pageFile,
    { ...baseCtx, useLiveClosure },
    'check,ownerSummary,previewView,loading,failed,blockedReason,previewing,confirming,selectedCouponIds,pointsChecked,selectionHint,notice,noticeTone,canView,busy,canRetry,statusTitle,statusDescription,canPreview,canConfirmNow,refresh,startPreview,toggleCoupon,togglePoints,toggleAllBenefits,confirmBenefits'
  )

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...rt,
    ...ui,
    confirmCalls,
    capturedDisplays,
    paths: () => rt.calls.map(pathOf),
    roleCalls: () => rt.calls.filter(c => pathOf(c) === 'session/role'),
    checkCalls: () => rt.calls.filter(c => pathOf(c) === 'account/cancellation/check'),
    previewCalls: () => rt.calls.filter(c => pathOf(c) === 'account/cancellation/preview'),
    confirmNetCalls: () => rt.calls.filter(c => pathOf(c) === 'account/cancellation/benefits/confirm'),
    show: () => onShowCb?.(),
    hide: () => onHideCb?.(),
    unload: () => onUnloadCb?.(),
  }
}

test('both user and staff roles read fresh role and cancellation check with masked summary and zero writes', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    for (const [role, expectedLabel] of [[USER_ROLE, '用户端'], [STAFF_ROLE, '服务人员端']]) {
      const h = createHarness({
        appearance,
        owner: '202612308877',
        profileData: { user_no: '202612308877', nickname: '林女士', mobile: '13900134567', openid: 'secret-openid' },
        replies: [ok(role), ok(makeCheck())],
      })
      assert.equal(h.canView.value, false)
      assert.equal(await h.show(), true)
      assert.equal(h.canView.value, true)
      assert.equal(h.ownerSummary.value.roleLabel, expectedLabel)
      assert.equal(h.ownerSummary.value.maskedPhone, '尾号 4567')
      assert.equal(h.ownerSummary.value.maskedAccount, '****8877')
      const summaryJson = JSON.stringify(h.ownerSummary.value)
      assert.equal(summaryJson.includes('13900134567'), false)
      assert.equal(summaryJson.includes('202612308877'), false)
      assert.equal(summaryJson.includes('secret-openid'), false)
      assert.equal(summaryJson.includes(role.role_version), false)
      assert.equal(h.roleCalls().length, 1)
      assert.equal(h.checkCalls().length, 1)
      assert.equal(h.checkCalls()[0].header['X-Role-Version'], role.role_version)
      assert.equal(h.previewCalls().length, 0)
      assert.equal(h.confirmNetCalls().length, 0)
      assert.deepEqual(h.writes, [])
    }
  }

  // Cold start without cached profile reads /me first, then fresh role and check.
  const cold = createHarness({
    owner: '202612309901',
    profileData: null,
    replies: [
      ok({ user_no: '202612309901', display_name: '冷启动用户', mobile: '13712345678' }),
      ok(USER_ROLE),
      ok(makeCheck()),
    ],
  })
  assert.equal(await cold.show(), true)
  assert.deepEqual(cold.paths(), ['me', 'session/role', 'account/cancellation/check'])
  assert.equal(cold.ownerSummary.value.displayName, '冷启动用户')
  assert.equal(cold.ownerSummary.value.maskedPhone, '尾号 5678')
  assert.equal(cold.ownerSummary.value.maskedAccount, '****9901')
  assert.deepEqual(cold.writes, [])
})

test('all progress statuses display plain Chinese copy without claiming closure or submission', async () => {
  const ts = '2026-12-26T10:12:14.000Z'
  const cases = [
    {
      progress: BASE_PROGRESS,
      issues: [],
      screen: 'none_seen',
      expectLabel: '暂无注销申请',
      expectNumber: '',
    },
    {
      progress: { ...BASE_PROGRESS, request_status: 'pending', reason_code: 'pending', number: '261226123456', requested_at: ts },
      issues: [{ code: 'request_pending', level: 'pending', count: 1, numbers: [] }],
      screen: 'pending',
      expectLabel: '已有处理中的注销申请',
      expectNumber: '261226123456',
    },
    {
      progress: { ...BASE_PROGRESS, request_status: 'review', reason_code: 'review', number: '261226123457', requested_at: ts },
      issues: [{ code: 'request_review', level: 'review', count: 1, numbers: [] }],
      screen: 'review',
      expectLabel: '原有注销申请待人工复核',
      expectNumber: '261226123457',
    },
    {
      progress: { ...BASE_PROGRESS, request_status: 'rejected', reason_code: 'rejected', number: '261226123458', requested_at: ts },
      issues: [],
      screen: 'none_seen',
      expectLabel: '历史注销申请未通过',
      expectNumber: '261226123458',
    },
    {
      progress: { ...BASE_PROGRESS, request_status: 'done', reason_code: 'status_mismatch', number: '261226123459', requested_at: ts },
      issues: [{ code: 'request_unknown', level: 'review', count: 1, numbers: [] }],
      screen: 'review',
      expectLabel: '历史申请状态待核实',
      expectNumber: '261226123459',
    },
    {
      progress: { ...BASE_PROGRESS, request_status: 'unknown', reason_code: 'unknown', number: null, requested_at: null },
      issues: [{ code: 'request_unknown', level: 'review', count: 1, numbers: [] }],
      screen: 'review',
      expectLabel: '注销申请状态待核实',
      expectNumber: '',
    },
  ]

  for (const c of cases) {
    const h = createHarness({
      replies: [ok(USER_ROLE), ok(makeCheck({ progress: c.progress, issues: c.issues, screen: c.screen }))],
    })
    assert.equal(await h.show(), true)
    assert.equal(h.check.value.progress.statusLabel, c.expectLabel)
    assert.equal(h.check.value.progress.number, c.expectNumber)
    assert.equal(h.check.value.progress.accountLabel, '正常使用中（未注销）')
    if (c.expectNumber) {
      assert.equal(h.check.value.progress.requestedAtText, localTime(Date.parse(ts)))
    }
    const text = JSON.stringify(h.check.value.progress)
    assert.doesNotMatch(text, /status_mismatch|can_submit|request_status|reason_code|已注销/)
    if (c.progress.request_status === 'done') {
      assert.match(h.check.value.progress.note, /尚未注销/)
    }
  }
})

test('negative and positive balances, currency, full order numbers, and null placeholders render accurately', async () => {
  const negativeAndFunds = makeCheck({
    screen: 'review',
    issues: [
      { code: 'buyer_orders', level: 'pending', count: 22, numbers: ['261224123456', '261223123456'] },
      { code: 'negative_points', level: 'review', count: 1, numbers: [] },
      { code: 'recovery_due', level: 'review', count: 1, numbers: [] },
      { code: 'withdrawal_pending', level: 'pending', count: 1, numbers: [] },
    ],
    benefits: { ...ZERO_BENEFITS, points: -40, coupons: 1, held_coupons: 1, held_points: 15, cards: 1, remaining_units: 3, paid_memberships: 1 },
    funds: {
      pending_cents: 12050,
      paused_cents: 300,
      review_count: 2,
      balance_cents: 50000,
      available_cents: 26000,
      frozen_cents: 24000,
      withdrawal_cents: 24000,
      recovery_cents: 4580,
      minimum_cents: 1000,
    },
  })
  const h = createHarness({ replies: [ok(STAFF_ROLE), ok(negativeAndFunds)] })
  assert.equal(await h.show(), true)
  // Review group always comes before pending group.
  assert.deepEqual(plain(h.check.value.groups.map(g => g.key)), ['review', 'pending'])
  const pendingBuyer = h.check.value.groups[1].items.find(i => i.title === '未完结的用户预约订单')
  assert.deepEqual(plain(pendingBuyer.numbers), ['261224123456', '261223123456'])
  assert.equal(pendingBuyer.truncatedNote, '已展示前 2 笔，共 22 笔')

  const pointsRow = h.check.value.benefitsRows.find(r => r.key === 'points')
  assert.equal(pointsRow.value, '-40 分（待补欠分）')
  assert.equal(pointsRow.tone, 'danger')

  const recoveryRow = h.check.value.fundsRows.find(r => r.key === 'recovery_cents')
  assert.equal(recoveryRow.value, '¥45.80')
  assert.equal(recoveryRow.tone, 'danger')
  assert.equal(h.check.value.fundsRows.find(r => r.key === 'pending_cents').value, '¥120.50')
  assert.equal(h.check.value.fundsRows.find(r => r.key === 'paused_cents').value, '¥3.00')
  assert.equal(h.check.value.fundsRows.find(r => r.key === 'review_count').value, '2 笔')
  assert.equal(h.check.value.fundsRows.find(r => r.key === 'withdrawal_cents').value, '¥240.00')
  assert.equal(h.check.value.fundsRows.find(r => r.key === 'minimum_cents').value, '¥10.00')
  assert.equal(h.canPreview.value, false)

  // Unknown null amounts must display 待核实, never 0 or ¥0.00.
  const unknownCheck = makeCheck({
    screen: 'review',
    issues: [
      { code: 'benefits_unknown', level: 'review', count: 1, numbers: [] },
      { code: 'funds_unknown', level: 'review', count: 1, numbers: [] },
    ],
    benefits: Object.fromEntries(Object.keys(ZERO_BENEFITS).map(k => [k, null])),
    funds: Object.fromEntries(Object.keys(ZERO_FUNDS).map(k => [k, null])),
  })
  const hu = createHarness({ replies: [ok(USER_ROLE), ok(unknownCheck)] })
  assert.equal(await hu.show(), true)
  assert.equal(hu.check.value.benefitsUnknown, true)
  assert.equal(hu.check.value.fundsUnknown, true)
  assert.equal(hu.check.value.fundsAllZero, false)
  for (const row of [...hu.check.value.benefitsRows, ...hu.check.value.fundsRows]) {
    assert.equal(row.value, '待核实', row.key)
    assert.equal(row.tone, 'unknown', row.key)
    assert.doesNotMatch(row.value, /0|¥/)
  }

  // Positive free benefits only -> needs_waiver with preview enabled.
  const hp = createHarness({ replies: [ok(USER_ROLE), ok(makeFreeCheck(2, 80))] })
  assert.equal(await hp.show(), true)
  assert.equal(hp.check.value.benefitsRows.find(r => r.key === 'points').value, '80 分')
  assert.equal(hp.check.value.fundsAllZero, true)
  assert.equal(hp.canPreview.value, true)
})

test('all 32 issue codes map to plain Chinese with zero raw code leakage', async () => {
  for (const [code, level] of ALL_CODES) {
    const progress = code === 'request_pending'
      ? { ...BASE_PROGRESS, request_status: 'pending', reason_code: 'pending', number: '261229000001', requested_at: '2026-12-29T01:02:03.000Z' }
      : code === 'request_review'
        ? { ...BASE_PROGRESS, request_status: 'review', reason_code: 'review', number: '261229000002', requested_at: '2026-12-29T01:02:03.000Z' }
        : code === 'request_unknown'
          ? { ...BASE_PROGRESS, request_status: 'unknown', reason_code: 'unknown', number: null, requested_at: null }
          : { ...BASE_PROGRESS }
    const benefits = code === 'benefits_unknown'
      ? { ...ZERO_BENEFITS, points: null }
      : code === 'negative_points'
        ? { ...ZERO_BENEFITS, points: -10 }
        : code === 'positive_points'
          ? { ...ZERO_BENEFITS, points: 10, available_points: 10 }
          : code === 'free_coupons'
            ? { ...ZERO_BENEFITS, coupons: 1 }
            : { ...ZERO_BENEFITS }
    const funds = code === 'funds_unknown'
      ? { ...ZERO_FUNDS, pending_cents: null }
      : { ...ZERO_FUNDS }
    const payload = makeCheck({
      progress,
      screen: level,
      issues: [{ code, level, count: 1, numbers: [] }],
      benefits,
      funds,
    })
    const h = createHarness({ replies: [ok(USER_ROLE), ok(payload)] })
    assert.equal(await h.show(), true, code)
    assert.equal(h.check.value.groups.length, 1, code)
    const item = h.check.value.groups[0].items[0]
    assert.notEqual(item.title, code)
    assert.equal(JSON.stringify(item).includes(code), false, code)
    if (level !== 'needs_waiver') assert.equal(h.canPreview.value, false, code)
  }
})

test('manual preview and confirm compare ordered free benefits using exact unproxied display object', async () => {
  const preview = makePreview()
  const confirmed = makeConfirmed(preview)
  const h = createHarness({
    trackDisplays: true,
    replies: [ok(USER_ROLE), ok(makeFreeCheck(2, 80)), ok(preview), ok(confirmed)],
  })
  assert.equal(await h.show(), true)
  // Preview is strictly manual, never auto-fetched.
  assert.equal(h.previewCalls().length, 0)
  assert.equal(h.canPreview.value, true)
  assert.equal(await h.startPreview(), true)
  assert.equal(h.previewCalls().length, 1)
  assert.equal(h.previewView.value.canConfirm, true)
  assert.equal(h.previewView.value.selectionChecked, false)
  assert.equal('confirmation' in h.previewView.value, false)
  assert.equal(JSON.stringify(h.previewView.value).includes('eeee'), false)
  // Nothing pre-selected.
  assert.deepEqual(plain(h.selectedCouponIds.value), [])
  assert.equal(h.pointsChecked.value, false)
  assert.equal(h.canConfirmNow.value, false)
  assert.match(h.notice.value, /不会提交注销或放弃权益/)

  // Partial selection rejected locally without hitting the network.
  assert.equal(h.toggleCoupon(17), true)
  assert.equal(await h.confirmBenefits(), false)
  assert.ok(h.selectionHint.value.length > 0)
  assert.equal(h.confirmNetCalls().length, 0)

  // Reverse tapping order still preserves exact server coupon order [12, 17].
  assert.equal(h.toggleCoupon(12), true)
  assert.deepEqual(plain(h.selectedCouponIds.value), [12, 17])
  assert.equal(await h.confirmBenefits(), false)
  assert.equal(h.confirmNetCalls().length, 0)

  assert.equal(h.togglePoints(), true)
  assert.equal(h.canConfirmNow.value, true)
  assert.equal(await h.confirmBenefits(), true)
  assert.equal(h.confirmCalls.length, 1)
  assert.equal(h.confirmCalls[0].wasProxied, false)
  assert.deepEqual(plain(h.confirmCalls[0].selection), { coupon_ids: [12, 17], points: 80 })
  assert.equal(h.previewView.value.selectionChecked, true)
  assert.equal(h.previewView.value.canConfirm, false)
  assert.equal(h.previewView.value.submitted, false)
  assert.equal(h.previewView.value.waived, false)
  assert.equal(h.previewView.value.canWithdraw, false)
  assert.match(h.notice.value, /不会提交注销申请/)
  assert.match(h.notice.value, /不会放弃或扣除/)
  // Retired display cannot be re-confirmed.
  assert.equal(await h.confirmBenefits(), false)
  assert.equal(h.confirmNetCalls().length, 1)
  assert.deepEqual(h.writes, [])

  // Coupons-only and points-only flows work accurately.
  const couponsOnly = makePreview({ coupons: [COUPON_1], points: 0 })
  const hc = createHarness({
    replies: [ok(STAFF_ROLE), ok(makeFreeCheck(1, 0)), ok(couponsOnly), ok(makeConfirmed(couponsOnly))],
  })
  await hc.show()
  assert.equal(await hc.startPreview(), true)
  assert.equal(hc.togglePoints(), false)
  assert.equal(hc.toggleAllBenefits(), true)
  assert.equal(hc.canConfirmNow.value, true)
  assert.equal(await hc.confirmBenefits(), true)
  assert.deepEqual(plain(hc.confirmCalls[0].selection), { coupon_ids: [12], points: 0 })

  const pointsOnly = makePreview({ coupons: [], points: 50 })
  const hp = createHarness({
    replies: [ok(USER_ROLE), ok(makeFreeCheck(0, 50)), ok(pointsOnly), ok(makeConfirmed(pointsOnly))],
  })
  await hp.show()
  assert.equal(await hp.startPreview(), true)
  assert.equal(hp.canConfirmNow.value, false)
  assert.equal(hp.togglePoints(), true)
  assert.equal(hp.canConfirmNow.value, true)
  assert.equal(await hp.confirmBenefits(), true)
  assert.deepEqual(plain(hp.confirmCalls[0].selection), { coupon_ids: [], points: 50 })

  // Non-review_benefits next_step branches never arm confirmation.
  const pendingProgress = { ...BASE_PROGRESS, request_status: 'pending', reason_code: 'pending', number: '261229111222', requested_at: '2026-12-29T01:02:03.000Z' }
  const branches = [
    { next_step: 'progress', confirmation: null, coupons: [], points: 0, checkOverride: makeCheck({ progress: pendingProgress, screen: 'pending', issues: [{ code: 'request_pending', level: 'pending', count: 1, numbers: [] }] }), match: /处理中或待复核/ },
    { next_step: 'resolve', confirmation: null, coupons: [], points: 0, checkOverride: makeCheck({ screen: 'pending', issues: [{ code: 'staff_orders', level: 'pending', count: 1, numbers: [] }] }), match: /待处理事项/ },
    { next_step: 'support', confirmation: null, coupons: null, points: 0, checkOverride: makeCheck({ screen: 'review', issues: [{ code: 'benefits_unknown', level: 'review', count: 1, numbers: [] }], benefits: { ...ZERO_BENEFITS, points: null } }), match: /人工核实/ },
    { next_step: 'unavailable', confirmation: null, coupons: [], points: 0, checkOverride: makeCheck({ screen: 'none_seen', issues: [] }), match: /暂无待核对/ },
  ]
  for (const b of branches) {
    const hb = createHarness({
      replies: [ok(USER_ROLE), ok(makeFreeCheck(1, 0)), ok(makePreview(b))],
    })
    await hb.show()
    assert.equal(await hb.startPreview(), true)
    assert.equal(hb.previewView.value, null)
    assert.equal(hb.canConfirmNow.value, false)
    assert.match(hb.notice.value, b.match)
  }

  // Confirmation failures retire the list, never auto-retry, never leak raw error text.
  for (const failure of [
    { statusCode: 409, data: { code: 'cancellation_changed', message: 'secret-raw' } },
    { statusCode: 409, data: { code: 'cancellation_unavailable', message: 'secret-raw' } },
    Error('offline'),
  ]) {
    const hf = createHarness({
      replies: [ok(USER_ROLE), ok(makeFreeCheck(2, 80)), ok(preview), failure],
    })
    await hf.show()
    assert.equal(await hf.startPreview(), true)
    hf.toggleAllBenefits()
    assert.equal(await hf.confirmBenefits(), false)
    assert.equal(hf.previewView.value, null)
    assert.deepEqual(plain(hf.selectedCouponIds.value), [])
    assert.equal(hf.pointsChecked.value, false)
    assert.doesNotMatch(hf.notice.value, /secret-raw|cancellation_changed|cancellation_unavailable/)
    assert.equal(hf.confirmNetCalls().length, 1)
  }
})

test('duplicate taps send at most one refresh, preview, and confirm request', async () => {
  const checkGate = delayed(ok(makeFreeCheck(2, 80)))
  const preview = makePreview()
  const previewGate = delayed(ok(preview))
  const confirmGate = delayed(ok(makeConfirmed(preview)))
  const h = createHarness({
    replies: [
      ok(USER_ROLE),
      checkGate.handler,
      previewGate.handler,
      confirmGate.handler,
    ],
  })

  const show1 = h.show()
  await checkGate.started
  assert.equal(h.refresh(true), false)
  assert.equal(h.checkCalls().length, 1)
  checkGate.release()
  assert.equal(await show1, true)

  const p1 = h.startPreview()
  const p2 = h.startPreview()
  await previewGate.started
  assert.equal(h.previewCalls().length, 1)
  previewGate.release()
  assert.deepEqual(await Promise.all([p1, p2]), [true, false])

  h.toggleAllBenefits()
  const c1 = h.confirmBenefits()
  const c2 = h.confirmBenefits()
  await confirmGate.started
  assert.equal(h.confirmNetCalls().length, 1)
  confirmGate.release()
  assert.deepEqual(await Promise.all([c1, c2]), [true, false])
})

test('stale events across hide, unload, late results, role mismatch, owner, app, renewal, and 403 discard private state', async () => {
  const privateCheck = makeCheck({
    progress: { ...BASE_PROGRESS, request_status: 'pending', reason_code: 'pending', number: '261229999888', requested_at: '2026-12-29T01:02:03.000Z' },
    screen: 'pending',
    issues: [
      { code: 'request_pending', level: 'pending', count: 1, numbers: [] },
      { code: 'buyer_orders', level: 'pending', count: 1, numbers: ['261229777666'] },
    ],
  })

  // Hide clears private state immediately and discards in-flight preview.
  const previewGate = delayed(ok(makePreview()))
  const hideCase = createHarness({
    replies: [ok(USER_ROLE), ok(makeFreeCheck(2, 80)), previewGate.handler, ok(USER_ROLE_NEXT), ok(privateCheck)],
  })
  await hideCase.show()
  const pendingPreview = hideCase.startPreview()
  await previewGate.started
  hideCase.hide()
  assert.equal(hideCase.canView.value, false)
  assert.equal(hideCase.check.value, null)
  assert.equal(hideCase.ownerSummary.value, null)
  assert.equal(hideCase.previewView.value, null)
  assert.deepEqual(plain(hideCase.selectedCouponIds.value), [])
  previewGate.release()
  assert.equal(await pendingPreview, false)
  assert.equal(hideCase.check.value, null)

  // Re-show fetches fresh role and fresh check cleanly.
  assert.equal(await hideCase.show(), true)
  assert.equal(hideCase.roleCalls().length, 2)
  assert.equal(hideCase.check.value.progress.number, '261229999888')

  // Unload permanently discards private state and blocks later show().
  hideCase.unload()
  assert.equal(hideCase.canView.value, false)
  assert.equal(hideCase.check.value, null)
  assert.equal(hideCase.ownerSummary.value, null)
  assert.equal(await hideCase.show(), false)
  assert.equal(hideCase.roleCalls().length, 2)

  // Hide during in-flight role fetch waits without collision before requesting fresh role on re-show.
  const roleGate = delayed(ok(USER_ROLE))
  const raceRole = createHarness({
    replies: [roleGate.handler, ok(USER_ROLE_NEXT), ok(makeCheck())],
  })
  const firstShow = raceRole.show()
  await roleGate.started
  raceRole.hide()
  const secondShow = raceRole.show()
  roleGate.release()
  assert.deepEqual(await Promise.all([firstShow, secondShow]), [false, true])
  assert.equal(raceRole.roleCalls().length, 2)

  // Role mismatch across refresh (user -> staff) blocks and discards state.
  const mismatch = createHarness({
    replies: [ok(USER_ROLE), ok(makeFreeCheck(1, 0)), ok(STAFF_ROLE)],
  })
  assert.equal(await mismatch.show(), true)
  assert.equal(await mismatch.refresh(true), false)
  assert.equal(mismatch.canView.value, false)
  assert.equal(mismatch.check.value, null)
  assert.equal(mismatch.ownerSummary.value, null)
  assert.ok(mismatch.blockedReason.value.length > 0)

  // Owner switch, renewal bump, sign-out, disabled app, and 403 immediately discard private state.
  for (const mutate of ['owner', 'renewal', 'signOut', 'disabled', 'app']) {
    const hm = createHarness({ replies: [ok(USER_ROLE), ok(privateCheck)] })
    assert.equal(await hm.show(), true)
    assert.equal(hm.check.value.progress.number, '261229999888')
    if (mutate === 'owner') hm.profile.value = { user_no: 'other-owner' }
    if (mutate === 'renewal') hm.unverifiedRenewals.value += 1
    if (mutate === 'signOut') hm.signedIn.value = false
    if (mutate === 'disabled') hm.configurationStatus.value = 'disabled'
    if (mutate === 'app') {
      hm.app.value = 'otherApp'
      await hm.refresh(true)
    }
    assert.equal(hm.canView.value, false, mutate)
    assert.equal(hm.check.value, null, mutate)
    assert.equal(hm.ownerSummary.value, null, mutate)
    assert.equal(hm.previewView.value, null, mutate)
  }

  // Late check result after owner change is discarded.
  const lateCheck = delayed(ok(privateCheck))
  const staleOwner = createHarness({ replies: [ok(USER_ROLE), lateCheck.handler] })
  const waiting = staleOwner.show()
  await lateCheck.started
  staleOwner.profile.value = { user_no: 'another-owner' }
  lateCheck.release()
  assert.equal(await waiting, false)
  assert.equal(staleOwner.check.value, null)
  assert.equal(staleOwner.ownerSummary.value, null)
  assert.equal(staleOwner.canView.value, false)

  // 403 from backend blocks the page and discards private state.
  const forbidden = createHarness({
    replies: [ok(USER_ROLE), { statusCode: 403, data: { code: 'forbidden', message: 'secret' } }],
  })
  assert.equal(await forbidden.show(), false)
  assert.equal(forbidden.canView.value, false)
  assert.equal(forbidden.check.value, null)
  assert.ok(forbidden.blockedReason.value.length > 0)
  assert.doesNotMatch(forbidden.blockedReason.value, /secret/)
})

test('PEIZHEN_PREVIEW isolation keeps preview intact and live files free of forbidden APIs or claims', () => {
  const preview = source(pageFile, true)
  const live = source(pageFile) + '\n' + source(logicFile) + '\n' + source(componentFile)

  for (const token of ['clearance', 'closeAccount', 'closure-second', 'closure-third', '开发预览']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-closure|live_closure/)

  for (const token of [
    'readSessionRole',
    'readAccountCancellationCheck',
    'previewAccountCancellation',
    'confirmAccountCancellationBenefits',
    '核对权益',
  ]) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /switchSessionRole|currentBuyerRole|store\/local|\/mock\/|closeAccount|clearance|setStorage|getStorage|removeStorage|console\.|\bonLoad\b|开发预览|已注销|可以继续注销|确认注销/
  )
})
