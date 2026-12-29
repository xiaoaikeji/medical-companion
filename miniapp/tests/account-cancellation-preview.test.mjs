import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'
import { credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const buyer = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
const staff = { ...buyer, role: 'staff', role_version: 'b'.repeat(64) }
const back = { ...buyer, role_version: 'c'.repeat(64) }
const progress = { account_status: 'active', request_status: 'none', number: null, requested_at: null,
  reason_code: null, can_submit: false }
const selection = { coupon_ids: [12, 17], points: 80 }
const coupon = { id: 12, name: '陪诊券', minimum: 0, discount: 100, scope: 'all', points: true, status: 'available',
  starts_at: '2026-12-11T01:02:03.000Z', expires_at: '2027-01-18T01:02:03.000Z' }
const check = {
  progress, screen: 'needs_waiver',
  issues: [
    { code: 'free_coupons', level: 'needs_waiver', count: 2, numbers: [] },
    { code: 'positive_points', level: 'needs_waiver', count: 1, numbers: [] },
  ],
  benefits: { coupons: 2, held_coupons: 0, points: 80, available_points: 80, held_points: 0,
    cards: 0, remaining_units: 0, paid_memberships: 0 },
  funds: { pending_cents: 0, paused_cents: 0, review_count: 0, balance_cents: 0, available_cents: 0,
    frozen_cents: 0, withdrawal_cents: 0, recovery_cents: 0, minimum_cents: 1000 },
}
const preview = { check, free_coupons: [coupon, { ...coupon, id: 17, points: false, status: 'future' }],
  confirmation: 'e'.repeat(64), next_step: 'review_benefits', selection_checked: false, submitted: false,
  waived: false, can_withdraw: false }
const checked = { ...preview, next_step: 'unavailable', confirmation: null, selection_checked: true }
const shown = ({ confirmation, ...display }) => display
const root = 'https://cancellation.invalid/api/apps/wechat/testA/account/cancellation/'

function moduleFor(path, context, exports) {
  const src = readFileSync(new URL('../' + path + '.js', import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
  return runInNewContext(src + '\n;({' + exports + '})', context)
}

// The baseline store only dispatches check and progress. In this isolated
// test, route the two additional sections through its real role guard.
// When the store exports the three-argument dispatcher use it directly.
function runtime(...replies) {
  const ref = value => ({ value })
  const app = ref('testA'), configurationStatus = ref('ready'), calls = [], writes = []
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => credential('a'), setStorageSync: (_, data) => writes.push(data),
    removeStorageSync() {}, showToast() {}, login: async () => ({ code: 'test' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!replies.length) throw Error('offline')
      const next = replies.shift()
      return typeof next === 'function' ? next() : next
    },
  }
  const api = moduleFor('config/api', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://cancellation.invalid' } } },
    'API_ORIGIN,buildApiUrl')
  const http = moduleFor('request/http', { ...api, uni }, 'wechatAppId,requestApp')
  const common = { ...api, ...http, uni, ref, configurationStatus, onAppDisabled() {}, pauseApp() {} }
  const auth = moduleFor('store/session', { ...common, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn,profile,isSessionAppCurrent,signOut,unverifiedRenewals,demoMode,readSessionRole,switchSessionRole,requestCancellationCheck,scopedRequest')
  auth.profile.value = { user_no: 'a' }
  function dispatch(role, section, data) {
    if (arguments.length === 2) return auth.requestCancellationCheck(role, section)
    assert.ok(['preview', 'benefits/confirm'].includes(section))
    return auth.scopedRequest(role, role?.role, 'account/cancellation/' + section, { method: 'POST', data, expectedStatus: 200 })
  }
  const context = { ...common, ...auth }
  if (auth.requestCancellationCheck.length === 2) context.requestCancellationCheck = dispatch
  const page = moduleFor('request/account-page', context, 'nonEmptyText,positiveInt,nonNegativeInt,parseTimestamp')
  const methods = moduleFor('request/account-cancellation', { ...context, ...page },
    'previewAccountCancellation,confirmAccountCancellationBenefits,readAccountCancellationCheck,readAccountCancellationProgress')
  return { ...auth, ...methods, app, configurationStatus, calls, writes }
}

function sent(call, role, section, body) {
  assert.equal(call.url, root + section)
  assert.equal(call.method, 'POST')
  assert.equal(call.header['X-Role-Version'], role.role_version)
  assert.equal(call.header.Authorization, 'Bearer test-a')
  assert.deepEqual(plain(call.data), body)
}

test('both live roles compare the displayed list once, without exposing or persisting confirmation', async () => {
  for (const who of [buyer, staff]) {
    const raw = structuredClone(preview)
    raw.openid = raw.check.progress.note = raw.check.benefits.private = raw.free_coupons[0].secret = 'private'
    const rt = runtime(ok(who), ok(raw), ok(checked))
    const role = await rt.readSessionRole()
    await assert.rejects(rt.previewAccountCancellation(who))
    await assert.rejects(rt.previewAccountCancellation(role, {}))
    const page = await rt.previewAccountCancellation(role)
    assert.deepEqual(plain(page), shown(preview))
    sent(rt.calls[1], role, 'preview', {})
    const result = await rt.confirmAccountCancellationBenefits(role, page, selection)
    assert.deepEqual(plain(result), shown(checked))
    sent(rt.calls[2], role, 'benefits/confirm', { ...selection, confirmation: preview.confirmation })
    await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection))
    assert.equal(rt.calls.length, 3)
    assert.deepEqual(rt.writes, [])
  }
})

test('refuse partial, forged, stale and reordered selections before sending', async () => {
  const rt = runtime(ok(buyer), ok(preview), ok(preview))
  const role = await rt.readSessionRole()
  const old = await rt.previewAccountCancellation(role)
  const page = await rt.previewAccountCancellation(role)
  for (const list of [null, true, { coupon_ids: [12, 17] }, { points: 80 }, { ...selection, proof: 'private' },
    { ...selection, waived: true }, { ...selection, confirmation: preview.confirmation },
    ...[[12], [12, 12], [17, 12], [12, 18], [12, '17'], Array(2)].map(coupon_ids => ({ ...selection, coupon_ids })),
    ...[0, -0, '80', 81, 80.5, 2 ** 53].map(points => ({ ...selection, points }))]) {
    await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, list))
  }
  await assert.rejects(rt.confirmAccountCancellationBenefits(role, old, selection))
  await assert.rejects(rt.confirmAccountCancellationBenefits(role, plain(page), selection))
  await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection, 'user'))
  page.free_coupons[0].name = 'changed'
  await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection))
  assert.equal(rt.calls.length, 3)
})

test('re-reading progress or obligations invalidates the preceding list', async () => {
  const rt = runtime(ok(staff), ok(preview), ok(progress), ok(preview), ok(check))
  const role = await rt.readSessionRole()
  for (const read of [rt.readAccountCancellationProgress, rt.readAccountCancellationCheck]) {
    const page = await rt.previewAccountCancellation(role)
    await read(role)
    await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection))
  }
  assert.deepEqual(rt.calls.map(c => c.method), ['GET', 'POST', 'GET', 'POST', 'GET'])
})

test('in-flight duplicate taps send one preview and one comparison, never automatic retries', async () => {
  const first = delayed(ok(preview)), second = delayed(ok(checked))
  const rt = runtime(ok(staff), first.handler, second.handler)
  const role = await rt.readSessionRole()
  const opening = rt.previewAccountCancellation(role)
  await first.started
  await assert.rejects(rt.previewAccountCancellation(role))
  first.release()
  const page = await opening
  const waiting = rt.confirmAccountCancellationBenefits(role, page, selection)
  await second.started
  await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection))
  await assert.rejects(rt.previewAccountCancellation(role))
  second.release()
  assert.deepEqual(plain(await waiting), shown(checked))
  assert.equal(rt.calls.length, 3)
})

test('discard results after role changes, app switches, sign-out, uncertain renewal or a different owner', async () => {
  for (const action of ['preview', 'confirm']) {
    for (const change of ['role', 'app', 'owner', 'renewal', 'disabled', 'signOut', 'selection', 'display']) {
      const first = action === 'preview'
      if (first && ['selection', 'display'].includes(change)) continue
      const pause = delayed(ok(first ? preview : checked))
      const rt = runtime(ok(buyer), ...(first ? [] : [ok(preview)]), pause.handler, ok(staff), ok(back))
      const role = await rt.readSessionRole()
      const page = first ? null : await rt.previewAccountCancellation(role)
      const list = structuredClone(selection)
      const waiting = first ? rt.previewAccountCancellation(role) : rt.confirmAccountCancellationBenefits(role, page, list)
      await pause.started
      if (change === 'role') {
        const worker = await rt.switchSessionRole(role, 'staff')
        const again = await rt.switchSessionRole(worker, 'user')
        await assert.rejects(rt.confirmAccountCancellationBenefits(again, page, list))
      }
      if (change === 'app') rt.app.value = 'other'
      if (change === 'owner') rt.profile.value = { user_no: 'other' }
      if (change === 'renewal') rt.unverifiedRenewals.value++
      if (change === 'disabled') rt.configurationStatus.value = 'disabled'
      if (change === 'signOut') await rt.signOut()
      if (change === 'selection') list.coupon_ids[0]++
      if (change === 'display') page.check.benefits.available_points--
      pause.release()
      await assert.rejects(waiting)
      await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, list))
      assert.equal(rt.calls.filter(call => call.url.startsWith(root)).length, first ? 1 : 2)
      assert.ok(!JSON.stringify(rt.writes).includes(preview.confirmation))
    }
  }
})

test('a stale page cannot be reused after role round trips or fresh logins', async () => {
  const rt = runtime(ok(buyer), ok(preview), ok(staff), ok(back))
  const role = await rt.readSessionRole()
  const page = await rt.previewAccountCancellation(role)
  const worker = await rt.switchSessionRole(role, 'staff')
  const current = await rt.switchSessionRole(worker, 'user')
  for (const who of [current, worker, role]) {
    await assert.rejects(rt.confirmAccountCancellationBenefits(who, page, selection))
  }
  assert.equal(rt.calls.length, 4)
  const fresh = runtime(ok(buyer))
  await assert.rejects(fresh.confirmAccountCancellationBenefits(await fresh.readSessionRole(), page, selection))
  assert.equal(fresh.calls.length, 1)
})

test('expired, revoked, ambiguous or changed comparisons cannot be replayed after a failed response', async () => {
  for (const failure of [expired, { statusCode: 403, data: { code: 'account_disabled' } },
    { statusCode: 201, data: checked }, () => { throw Error('offline') },
    ...['role_unavailable', 'role_changed', 'cancellation_changed', 'cancellation_unavailable']
      .map(code => ({ statusCode: 409, data: { code, private: 'secret' } }))]) {
    const rt = runtime(ok(staff), ok(preview), failure, ok(credential('a')))
    const role = await rt.readSessionRole()
    const page = await rt.previewAccountCancellation(role)
    await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection), err => !JSON.stringify(err).includes('secret'))
    await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection))
    if (failure === expired || failure.statusCode === 403 || failure.data?.code?.startsWith('role_')) {
      await assert.rejects(rt.previewAccountCancellation(role))
    }
    assert.equal(rt.calls.filter(call => call.url.startsWith(root)).length, 2)
  }
})

test('no success with changed assets, unrecognized permission flags or unreliable calculations', async () => {
  const invalid = [
    { next_step: 'submit' }, { confirmation: 'A'.repeat(64) }, { selection_checked: true }, { submitted: true },
    { waived: true }, { can_withdraw: true }, { check: { ...check, progress: { ...progress, can_submit: true } } },
    { check: { ...check, benefits: { ...check.benefits, held_coupons: 1 } } },
    { check: { ...check, benefits: { ...check.benefits, available_points: 79 } } },
    { check: { ...check, funds: { ...check.funds, balance_cents: 1 } } },
    { check: { ...check, issues: check.issues.slice(1) } },
    { free_coupons: null }, { free_coupons: [] }, { free_coupons: Array(2) }, { free_coupons: [coupon, coupon] },
    ...[{ id: 2 ** 53 }, { status: 'held' }, { points: 1 }, { name: '' }, { discount: 0 }, { minimum: -1 },
      { scope: 'other' }, { expires_at: coupon.starts_at }, { starts_at: '2026-02-31T01:02:03.000Z' }]
      .map(change => ({ free_coupons: [{ ...coupon, ...change }, preview.free_coupons[1]] })),
  ]
  const rt = runtime(ok(buyer), ...invalid.map(change => ok({ ...preview, ...change })))
  const role = await rt.readSessionRole()
  for (const _ of invalid) await assert.rejects(rt.previewAccountCancellation(role), /核实/)
  for (const change of [{ next_step: 'review_benefits' }, { waived: true }, { confirmation: preview.confirmation },
    { free_coupons: [coupon, { ...coupon, id: 18 }] },
    { check: { ...check, benefits: { ...check.benefits, points: 81, available_points: 81 } } }]) {
    const other = runtime(ok(buyer), ok(preview), ok({ ...checked, ...change }))
    const live = await other.readSessionRole()
    const page = await other.previewAccountCancellation(live)
    await assert.rejects(other.confirmAccountCancellationBenefits(live, page, selection), /核实/)
  }
})

test('prior applications, unknown details and other obligations never become a confirmation', async () => {
  const pending = { ...progress, request_status: 'pending', reason_code: 'pending', number: '261229001122',
    requested_at: '2026-12-29T01:02:03.000Z' }
  const issue = code => ({ code, level: 'pending', count: 1, numbers: [] })
  for (const branch of [
    { next_step: 'progress', check: { ...check, screen: 'pending', progress: pending,
      issues: [issue('request_pending'), ...check.issues] } },
    { next_step: 'resolve', check: { ...check, screen: 'pending', issues: [issue('staff_orders'), ...check.issues] } },
    { next_step: 'support', free_coupons: null },
  ]) {
    const report = { ...preview, confirmation: null, ...branch }
    const rt = runtime(ok(staff), ok(report))
    const role = await rt.readSessionRole()
    const page = await rt.previewAccountCancellation(role)
    assert.deepEqual(plain(page), shown(report))
    await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, selection))
    assert.equal(rt.calls.length, 2)
  }
})

test('only coupons, only points and an empty inventory stay distinct', async () => {
  for (const [coupons, points] of [[2, 0], [0, 80], [0, 0]]) {
    const empty = !coupons && !points
    const screen = empty ? 'none_seen' : 'needs_waiver'
    const issues = check.issues.filter(row => row.code === 'free_coupons' ? coupons : points)
    const benefits = { ...check.benefits, coupons, points, available_points: points }
    const row = { ...preview, check: { ...check, screen, issues, benefits }, free_coupons: preview.free_coupons.slice(0, coupons),
      next_step: empty ? 'unavailable' : 'review_benefits', confirmation: empty ? null : preview.confirmation }
    const answer = { ...checked, check: row.check, free_coupons: row.free_coupons }
    const rt = runtime(ok(buyer), ok(row), ok(answer))
    const role = await rt.readSessionRole()
    const page = await rt.previewAccountCancellation(role)
    const list = { coupon_ids: selection.coupon_ids.slice(0, coupons), points }
    if (empty) {
      await assert.rejects(rt.confirmAccountCancellationBenefits(role, page, list))
      assert.equal(rt.calls.length, 2)
    } else {
      assert.deepEqual(plain(await rt.confirmAccountCancellationBenefits(role, page, list)), shown(answer))
      sent(rt.calls[2], role, 'benefits/confirm', { ...list, confirmation: preview.confirmation })
    }
  }
})
