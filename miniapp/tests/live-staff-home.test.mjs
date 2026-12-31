import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localTime } from '../utils/format.js'
import { staffMoney } from '../utils/staff-display.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const logicPath = 'pages/staff/live-home.js'
const pagePath = 'pages/staff/home.vue'
const stylesPath = 'pages/staff/live-home.scss'

const roleIdentity = (role = 'staff', digit = 'a', status = 1, canEnter = (status === 1 || status === 4)) => ({
  role,
  role_version: digit.repeat(64),
  status,
  can_enter: canEnter,
})

const STAFF_ACTIVE = roleIdentity('staff', 'b', 1)
const STAFF_RESTING = roleIdentity('staff', 'c', 4)
const STAFF_NEXT = roleIdentity('staff', 'd', 1)
const BUYER_CAN_ENTER = roleIdentity('user', 'a', 1, true)
const BUYER_SWITCHED = roleIdentity('user', 'e', 1, true)

const bizNo = seq => '261230' + String(seq).padStart(6, '0')
const attemptNo = seq => '261230' + String(seq + 500).padStart(6, '0')

// Compute Beijing-today timestamps relative to Date.now() so summary tests never drift.
function beijingDayTimestamp(hourOffsetFromTodayStart, dayOffset = 0) {
  const chinaOffset = 480 * 60_000
  const dayMs = 1440 * 60_000
  const todayMidnightChina = Math.floor((Date.now() + chinaOffset) / dayMs) * dayMs - chinaOffset
  return new Date(todayMidnightChina + dayOffset * dayMs + hourOffsetFromTodayStart * 3600_000).toISOString()
}

const makeInvitation = (seq, overrides = {}) => ({
  id: 1000 + seq,
  number: bizNo(seq),
  attempt_no: attemptNo(seq),
  version: 2,
  service: '门诊陪同' + seq,
  start_at: beijingDayTimestamp(10, 0),
  area: '闵行区',
  hospital: '示例医院',
  deadline: new Date(Date.now() + 3600_000).toISOString(),
  patient: '张＊＊',
  commission: { cents: 12000, mode: 'fixed', rate_bps: null, settle_days: 7 },
  ...overrides,
})

const makeAppointment = (seq, overrides = {}) => ({
  id: 2000 + seq,
  number: bizNo(seq),
  attempt_no: attemptNo(seq),
  version: 3,
  service: '陪诊服务' + seq,
  start_at: beijingDayTimestamp(14, 0),
  area: '徐汇区',
  hospital: null,
  status: 'scheduled',
  ...overrides,
})

const pageOf = (items, next_before_id = null) => ({ items, next_before_id })
const tick = () => new Promise(resolve => setImmediate(resolve))

function stripConditional(text, preview = false) {
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove + ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'),
    '',
  )
}

function collectBlocks(text, startMarker, endMarker) {
  const blocks = []
  let index = 0
  while (index < text.length) {
    const start = text.indexOf(startMarker, index)
    if (start < 0) break
    const end = text.indexOf(endMarker, start + startMarker.length)
    assert.ok(end > start, `unclosed ${startMarker}`)
    blocks.push(text.slice(start + startMarker.length, end))
    index = end + endMarker.length
  }
  return blocks
}

// Reactive primitives where ref() wraps objects in a Proxy (matching Vue 3) while shallowRef() does not.
let activeTracker = null
function makeReactiveSystem() {
  const toProxy = value => {
    if (value === null || typeof value !== 'object') return value
    return new Proxy(value, {
      get(target, prop, receiver) { return Reflect.get(target, prop, receiver) },
    })
  }
  const ref = initial => {
    let inner = toProxy(initial)
    const subs = new Set()
    return {
      get value() {
        if (activeTracker) subs.add(activeTracker)
        return inner
      },
      set value(next) {
        const wrapped = toProxy(next)
        if (Object.is(inner, wrapped)) return
        inner = wrapped
        for (const sub of Array.from(subs)) sub()
      },
    }
  }
  const shallowRef = initial => {
    let inner = initial
    const subs = new Set()
    return {
      get value() {
        if (activeTracker) subs.add(activeTracker)
        return inner
      },
      set value(next) {
        if (Object.is(inner, next)) return
        inner = next
        for (const sub of Array.from(subs)) sub()
      },
    }
  }
  const computed = getter => {
    let dirty = true
    let cached
    const subs = new Set()
    const invalidate = () => {
      if (dirty) return
      dirty = true
      for (const sub of Array.from(subs)) sub()
    }
    return {
      get value() {
        if (activeTracker) subs.add(activeTracker)
        if (dirty) {
          const prev = activeTracker
          activeTracker = invalidate
          try { cached = getter() } finally { activeTracker = prev }
          dirty = false
        }
        return cached
      },
    }
  }
  const watchers = []
  const readSource = s => typeof s === 'function' ? s() : s.value
  const watch = (source, callback) => {
    const many = Array.isArray(source)
    const read = () => many ? source.map(readSource) : [readSource(source)]
    let previous = read()
    const run = () => {
      const next = read()
      if (next.every((value, i) => Object.is(previous[i], value))) return
      const old = previous
      previous = next
      callback(many ? next : next[0], many ? old : old[0])
    }
    watchers.push(run)
    return () => {
      const idx = watchers.indexOf(run)
      if (idx >= 0) watchers.splice(idx, 1)
    }
  }
  const flush = () => {
    for (let i = 0; i < 6; i += 1) {
      for (const fn of watchers.slice()) fn()
    }
  }
  return { ref, shallowRef, computed, watch, flush }
}

function createHarness({
  replies = [],
  saved = credential('a'),
  profileValue = { user_no: 'a', display_name: '林陪诊' },
  signedInValue = true,
  configurationStatus = 'ready',
  pageApp = 'testA',
  demo = false,
  unverifiedRenewals = 0,
  accessHandler = null,
  readStaffInvitationsOverride = null,
  readStaffAppointmentsOverride = null,
  failNavigateTo = false,
  failReLaunch = false,
  showOnMount = true,
  mountVuePage = false,
  appearance = 'A',
  pageLinksValue = {},
} = {}) {
  const rx = makeReactiveSystem()
  const rt = accountRuntime(
    'staff-orders',
    'readStaffInvitations,readStaffAppointments',
    replies,
    saved,
    pageApp,
    { demo },
  )

  // Replace runtime refs with reactive refs so watchers react to profile/config/session changes.
  const signedInRef = rx.ref(signedInValue)
  const profileRef = rx.ref(profileValue)
  const configRef = rx.ref(configurationStatus)
  const renewalRef = rx.ref(unverifiedRenewals)

  // Keep accountRuntime's internal session checks synchronized with reactive refs.
  Object.defineProperty(rt.signedIn, 'value', {
    get: () => signedInRef.value,
    set: v => { signedInRef.value = v },
  })
  Object.defineProperty(rt.profile, 'value', {
    get: () => profileRef.value,
    set: v => { profileRef.value = v },
  })
  Object.defineProperty(rt.configurationStatus, 'value', {
    get: () => configRef.value,
    set: v => { configRef.value = v },
  })
  Object.defineProperty(rt.unverifiedRenewals, 'value', {
    get: () => renewalRef.value,
    set: v => { renewalRef.value = v },
  })

  const hooks = {}
  const navigations = []
  const relaunches = []
  const toasts = []
  const scrolls = []
  let accessCalls = 0
  let profileReadCalls = 0
  let roleReadCalls = 0
  let roleSwitchCalls = 0
  let navFail = failNavigateTo
  let relaunchFail = failReLaunch

  const origReadProfile = rt.readProfile
  const origReadSessionRole = rt.readSessionRole
  const origSwitchSessionRole = rt.switchSessionRole

  const uniMock = {
    navigateTo(opts) {
      navigations.push(opts.url)
      if (navFail) opts.fail?.()
    },
    reLaunch(opts) {
      relaunches.push(opts.url)
      if (relaunchFail) opts.fail?.()
    },
    showToast(payload) { toasts.push(payload) },
    pageScrollTo(payload) { scrolls.push(payload) },
    stopPullDownRefresh() {},
  }

  const readInv = readStaffInvitationsOverride || rt.readStaffInvitations
  const readApp = readStaffAppointmentsOverride || rt.readStaffAppointments

  const moduleSource = readFileSync(new URL('../' + logicPath, import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')

  const context = {
    ref: rx.ref,
    shallowRef: rx.shallowRef,
    computed: rx.computed,
    watch: rx.watch,
    onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
    onReachBottom: fn => { hooks.reachBottom = fn },
    onPullDownRefresh: fn => { hooks.pullDown = fn },
    readStaffInvitations: readInv,
    readStaffAppointments: readApp,
    configurationStatus: configRef,
    pageLinks: rx.ref(pageLinksValue),
    organizationProfile: rx.ref({}),
    locationPoint: () => null,
    demoMode: demo,
    isSessionAppCurrent: rt.isSessionAppCurrent,
    profile: profileRef,
    signedIn: signedInRef,
    unverifiedRenewals: renewalRef,
    readProfile: async () => {
      profileReadCalls += 1
      return origReadProfile()
    },
    readSessionRole: async function () {
      assert.equal(arguments.length, 0)
      roleReadCalls += 1
      return origReadSessionRole()
    },
    switchSessionRole: async (role, target) => {
      roleSwitchCalls += 1
      return origSwitchSessionRole(role, target)
    },
    checkAppAccess: async () => {
      accessCalls += 1
      if (accessHandler) return accessHandler({ configRef, flush: rx.flush, call: accessCalls })
      rx.flush()
    },
    localTime,
    staffMoney,
    uni: uniMock,
  }

  const { useLiveStaffHome } = runInNewContext(moduleSource + '\n;({ useLiveStaffHome })', context, { filename: logicPath })

  let ui
  if (mountVuePage) {
    const vueScript = stripConditional(readFileSync(new URL('../' + pagePath, import.meta.url), 'utf8'), false)
      .split('</script>')[0]
      .replace('<script setup>', '')
      .replace(/^import .*$/gm, '')
    const vueCtx = {
      ref: rx.ref,
      watch: rx.watch,
      onPullDownRefresh: fn => { hooks.pullDown = fn },
      secondAppearance: rx.ref(appearance === 'B'),
      thirdAppearance: rx.ref(appearance === 'C'),
      careIcons: { calendar: 'c', pin: 'p', clock: 'k', person: 'u', shield: 's', document: 'd', arrow: 'a' },
      useLiveStaffHome,
      uni: uniMock,
    }
    ui = runInNewContext(
      vueScript + '\n;({ tabs, mineLinks, phase, activeTab, canView, isResting, statusLabel, statusSubtext, statusTitle, statusHint, statusAction, displayName, avatarUrl, headerTitle, notice, noticeTone, switchConfirmOpen, switchingRole, summary, invitationBadge, invitationState, invitations, invitationPreview, invitationError, invitationMoreError, invitationLoadingMore, hasMoreInvitations, appointmentState, appointments, todayAppointments, upcomingAppointments, appointmentError, appointmentMoreError, appointmentLoadingMore, hasMoreAppointments, selectTab, openInvitation, openAppointment, openMineLink, loadMoreInvitations, retryMoreInvitations, retryInvitations, loadMoreAppointments, retryMoreAppointments, retryAppointments, requestSwitchBack, cancelSwitchBack, confirmSwitchBack, handleStatusPrimary, handleStatusSecondary, refresh })',
      vueCtx,
      { filename: pagePath },
    )
  } else {
    ui = useLiveStaffHome()
  }

  async function settle() {
    rx.flush()
    for (let i = 0; i < 6; i += 1) {
      await tick()
      rx.flush()
    }
  }

  if (showOnMount) hooks.show()

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...ui,
    hooks,
    rt,
    signedInRef,
    profileRef,
    configRef,
    renewalRef,
    navigations,
    relaunches,
    toasts,
    scrolls,
    flush: rx.flush,
    settle,
    setFailNavigateTo: v => { navFail = v },
    setFailReLaunch: v => { relaunchFail = v },
    counts: () => ({ accessCalls, profileReadCalls, roleReadCalls, roleSwitchCalls }),
    paths: () => rt.calls.map(pathOf),
    staffGets: kind => rt.calls.filter(c => c.method === 'GET' && pathOf(c) === 'staff/' + kind),
    buyerCalls: () => rt.calls.filter(c => /^(appointments|patients|people|services|membership|coupons|pass_)/.test(pathOf(c) || '')),
    switchCalls: () => rt.calls.filter(c => c.method === 'POST' && pathOf(c)?.startsWith('session/role/')),
  }
}

test('active (status 1) workbench checks access and fresh role, keeps frozen role outside proxies, projects rows, and reports truthful summary', async () => {
  const todayInv = makeInvitation(1, {
    hospital: '中山医院',
    commission: { cents: 15800, mode: 'fixed', rate_bps: null, settle_days: 0 },
    contact: { name: '隐藏', phone: '13800000000' },
    address: '隐藏地址',
  })
  const rateInv = makeInvitation(2, {
    hospital: null,
    commission: { cents: 0, mode: 'rate', rate_bps: 1250, settle_days: 7 },
  })
  const nullCommInv = makeInvitation(3, { commission: null })

  const todayApp1 = makeAppointment(10, { status: 'in_service', start_at: beijingDayTimestamp(9, 0) })
  const todayApp2 = makeAppointment(11, { status: 'pending_confirmation', start_at: beijingDayTimestamp(16, 0) })
  const tomorrowApp = makeAppointment(12, { status: 'scheduled', start_at: beijingDayTimestamp(9, 1) })

  for (const appearance of ['A', 'B', 'C']) {
    const h = createHarness({
      mountVuePage: true,
      appearance,
      replies: [
        ok(STAFF_ACTIVE),
        ok(pageOf([todayInv, rateInv, nullCommInv], null)),
        ok(pageOf([todayApp1, todayApp2, tomorrowApp], null)),
      ],
    })
    await h.settle()

    // Exact frozen role identity check: must work even with ref() wrapping objects in Proxy.
    assert.equal(h.canView.value, true)
    assert.equal(h.isResting.value, false)
    assert.equal(h.statusLabel.value, '接单中')
    assert.equal(h.displayName.value, '林陪诊')
    assert.deepEqual(h.counts(), { accessCalls: 1, profileReadCalls: 0, roleReadCalls: 1, roleSwitchCalls: 0 })
    assert.equal(h.buyerCalls().length, 0)
    assert.equal(h.rt.writes.length, 0)
    assert.equal(h.staffGets('invitations').length, 1)
    assert.equal(h.staffGets('appointments').length, 1)
    assert.equal(h.staffGets('invitations')[0].header['X-Role-Version'], STAFF_ACTIVE.role_version)
    assert.equal(h.staffGets('appointments')[0].header['X-Role-Version'], STAFF_ACTIVE.role_version)

    // Strict projection: private fields stripped, exact formatting.
    assert.equal(h.invitations.value.length, 3)
    assert.equal('contact' in h.invitations.value[0], false)
    assert.equal('address' in h.invitations.value[0], false)
    assert.equal('id' in h.invitations.value[0], false)
    assert.equal(h.invitations.value[0].patient, '张＊＊')
    assert.equal(h.invitations.value[0].locationText, '闵行区 · 中山医院')
    assert.equal(h.invitations.value[0].commissionAmountText, '¥158.00')
    assert.equal(h.invitations.value[0].commissionNote, '固定佣金 · 完单当日结算')
    assert.equal(h.invitations.value[1].locationText, '闵行区')
    assert.equal(h.invitations.value[1].commissionAmountText, '¥0.00')
    assert.equal(h.invitations.value[1].commissionNote, '按比例 12.5% · 完单后 7 天结算')
    assert.equal(h.invitations.value[2].commissionAmountText, '待核定')
    assert.equal(h.invitations.value[2].commissionNote, '佣金以平台核定为准')

    assert.equal(h.appointments.value.length, 3)
    assert.equal(h.appointments.value[0].statusLabel, '服务中')
    assert.equal(h.appointments.value[1].statusLabel, '待确认')
    assert.equal(h.appointments.value[2].statusLabel, '待服务')
    assert.equal(h.todayAppointments.value.length, 2)

    assert.equal(h.summary.value.invCountText, '3')
    assert.equal(h.summary.value.todayCountText, '2')
    assert.equal(h.summary.value.appCountText, '3')
    assert.equal(h.summary.value.inServiceText, '1')
    assert.equal(h.summary.value.footnote, '')
    assert.equal(h.invitationBadge.value, '3')
  }
})

test('multiline booking hospitals keep both lists readable while other control characters still fail', async () => {
  const lines = async () => pageOf([makeInvitation(1, { hospital: '示例医院\r\n门诊楼' })])
  const rows = async () => pageOf([makeAppointment(2, { hospital: '示例医院\r\n住院部' })])
  const h = createHarness({
    replies: [ok(STAFF_ACTIVE)],
    readStaffInvitationsOverride: lines,
    readStaffAppointmentsOverride: rows,
  })
  await h.settle()
  assert.equal(h.invitations.value[0].hospital, '示例医院\n门诊楼')
  assert.equal(h.appointments.value[0].locationText, '徐汇区 · 示例医院\n住院部')

  for (const hospital of ['甲\t乙', '甲\r乙', '甲\u0000', '\n']) {
    const bad = createHarness({
      replies: [ok(STAFF_ACTIVE)],
      readStaffInvitationsOverride: async () => pageOf([]),
      readStaffAppointmentsOverride: async () => pageOf([makeAppointment(3, { hospital })]),
    })
    await bad.settle()
    assert.equal(bad.appointmentState.value, 'error')
    assert.equal(bad.appointments.value.length, 0)
  }
})

test('resting (status 4) staff can view current invitations and appointments and open detail', async () => {
  const inv = makeInvitation(5)
  const app = makeAppointment(6, { status: 'scheduled' })
  const h = createHarness({
    replies: [ok(STAFF_RESTING), ok(pageOf([inv])), ok(pageOf([app]))],
  })
  await h.settle()
  assert.equal(h.canView.value, true)
  assert.equal(h.isResting.value, true)
  assert.equal(h.statusLabel.value, '休息中')
  assert.equal(h.invitations.value.length, 1)
  assert.equal(h.appointments.value.length, 1)
  assert.equal(h.openAppointment(h.appointments.value[0]), true)
  assert.deepEqual(h.navigations, ['/pages/staff/detail?kind=appointment&no=' + app.number + '&attempt=' + app.attempt_no])
})

test('never auto-switches from user role, handles invalid statuses/403/guest/demoMode safely, and clears all private rows on access loss', async () => {
  // User role with can_enter: true must NOT auto-switch to staff.
  const userMode = createHarness({ replies: [ok(BUYER_CAN_ENTER)] })
  await userMode.settle()
  assert.equal(userMode.phase.value, 'user_role')
  assert.equal(userMode.canView.value, false)
  assert.equal(userMode.switchCalls().length, 0)
  assert.equal(userMode.staffGets('invitations').length, 0)
  assert.equal(userMode.staffGets('appointments').length, 0)
  assert.equal(userMode.recoverToBuyer(), true)
  assert.deepEqual(userMode.relaunches, ['/pages/ucenter/index'])

  // Invalid staff statuses / can_enter false rejected by session or workbench.
  for (const status of [null, 0, 2, 3]) {
    const m = createHarness({ replies: [ok({ role: 'staff', role_version: 'a'.repeat(64), status, can_enter: status === 1 || status === 4 })] })
    await m.settle()
    assert.equal(m.canView.value, false)
    assert.equal(m.invitations.value.length, 0)
    assert.equal(m.appointments.value.length, 0)
    assert.equal(m.switchCalls().length, 0)
  }

  // 403 / staff_unavailable / role_unavailable denied cleanly without raw exception leak.
  for (const reply of [
    { statusCode: 403, data: { message: 'SECRET_BACKEND_403' } },
    { statusCode: 409, data: { code: 'staff_unavailable', message: 'SECRET_STAFF' } },
    { statusCode: 409, data: { code: 'role_unavailable', message: 'SECRET_ROLE' } },
  ]) {
    const m = createHarness({ replies: [reply] })
    await m.settle()
    assert.equal(m.phase.value, 'denied')
    assert.equal(m.canView.value, false)
    assert.doesNotMatch(m.statusTitle.value + m.statusHint.value, /SECRET_/)
  }

  // Guest and demoMode make zero staff calls.
  const guest = createHarness({ signedInValue: false, profileValue: null })
  await guest.settle()
  assert.equal(guest.phase.value, 'guest')
  assert.equal(guest.counts().accessCalls, 0)
  assert.equal(guest.counts().roleReadCalls, 0)

  const preview = createHarness({ demo: true })
  await preview.settle()
  assert.equal(preview.phase.value, 'blocked')
  assert.equal(preview.counts().roleReadCalls, 0)

  // Mid-load 403 on appointments clears invitations that already arrived.
  const partial403 = createHarness({
    replies: [
      ok(STAFF_ACTIVE),
      ok(pageOf([makeInvitation(1)])),
      { statusCode: 403, data: { message: 'PRIVATE_DENY' } },
    ],
  })
  await partial403.settle()
  assert.equal(partial403.phase.value, 'denied')
  assert.equal(partial403.invitations.value.length, 0)
  assert.equal(partial403.appointments.value.length, 0)
  assert.doesNotMatch(partial403.statusTitle.value + partial403.statusHint.value, /PRIVATE_DENY/)

  // Second show where role changed back to user clears all stale rows.
  const flipped = createHarness({
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(1)])), ok(pageOf([makeAppointment(2)])),
      ok(BUYER_CAN_ENTER),
    ],
  })
  await flipped.settle()
  assert.equal(flipped.invitations.value.length, 1)
  flipped.hooks.hide()
  assert.equal(flipped.invitations.value.length, 0)
  assert.equal(flipped.appointments.value.length, 0)
  flipped.hooks.show()
  await flipped.settle()
  assert.equal(flipped.phase.value, 'user_role')
  assert.equal(flipped.invitations.value.length, 0)
  assert.equal(flipped.appointments.value.length, 0)
})

test('服务者端菜单只显示公开目标，身份未确认或页面隐藏时为空', async () => {
  const menu = ['contact', 'none', 'webview', 'miniprogram', 'location', 'page', 'tab', 'settings', 'logout', 'bind_phone']
    .map((link_type, i) => ({
      id: i + 1, name: '菜单' + i, link_type,
      url: link_type === 'webview' ? 'https://example.invalid' : '/pages/ucenter/account',
      params: { target_appid: 'wx-target' },
    }))
  const h = createHarness({
    replies: [ok(STAFF_ACTIVE), ok(pageOf([])), ok(pageOf([]))],
    pageLinksValue: { staff_menu: menu },
  })
  assert.equal(h.staffLinks.value.length, 0)
  await h.settle()
  assert.deepEqual(Array.from(h.staffLinks.value, row => row.link_type), ['contact', 'none', 'webview', 'miniprogram'])
  // 弹出确认时保留布局，由遮罩拦截点击。
  assert.equal(h.requestSwitchBack(), true)
  assert.equal(h.staffLinks.value.length, 4)
  assert.match(readFileSync(new URL('../' + pagePath, import.meta.url), 'utf8'),
    /v-if="switchConfirmOpen \|\| switchingRole" class="menu-lock"[^>]*@tap\.stop/)
  h.hooks.hide()
  assert.equal(h.staffLinks.value.length, 0)

  for (const pageLinksValue of [null, {}, { staff_menu: null }, { staff_menu: 'x' }, { staff_menu: { id: 1 } }]) {
    const bad = createHarness({ replies: [ok(STAFF_ACTIVE), ok(pageOf([])), ok(pageOf([]))], pageLinksValue })
    await bad.settle()
    assert.equal(bad.canView.value, true)
    assert.equal(bad.staffLinks.value.length, 0)
  }
  for (const mutate of [m => { m.profileRef.value = { user_no: 'other' } }, m => { m.rt.app.value = 'otherApp' }]) {
    const moved = createHarness({ replies: [ok(STAFF_ACTIVE), ok(pageOf([])), ok(pageOf([]))], pageLinksValue: { staff_menu: menu } })
    await moved.settle()
    assert.equal(moved.staffLinks.value.length, 4)
    mutate(moved)
    moved.flush()
    assert.equal(moved.staffLinks.value.length, 0)
  }

  const buyer = createHarness({ replies: [ok(BUYER_CAN_ENTER)], pageLinksValue: { staff_menu: menu } })
  await buyer.settle()
  assert.equal(buyer.staffLinks.value.length, 0)
})

test('row navigation uses only currently listed rows, guards mine links, prevents double taps and resets on failure/hide', async () => {
  const inv = makeInvitation(10)
  const app = makeAppointment(20)
  const h = createHarness({
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([inv])), ok(pageOf([app])),
    ],
  })
  await h.settle()

  // Reject unlisted, tampered version/attemptNo, invalid number, and forbidden mine links.
  assert.equal(h.openInvitation({ ...h.invitations.value[0], version: 999 }), false)
  assert.equal(h.openInvitation({ ...h.invitations.value[0], attemptNo: attemptNo(99) }), false)
  assert.equal(h.openInvitation({ number: 'bad', attemptNo: app.attempt_no, version: 0 }), false)
  assert.equal(h.openAppointment({ ...h.invitations.value[0], kind: 'appointment' }), false)
  assert.equal(h.openMineLink('/pages/staff/leave?attempt=1'), false)
  assert.equal(h.openMineLink('/pages/orders/review'), false)
  assert.equal(h.openMineLink('/pages/ucenter/account'), false)
  assert.equal(h.navigations.length, 0)

  // Fail navigation releases lock and shows toast.
  h.setFailNavigateTo(true)
  assert.equal(h.openInvitation(h.invitations.value[0]), true)
  assert.equal(h.toasts.length, 1)
  h.setFailNavigateTo(false)

  // Valid tap navigates once and blocks duplicate tap until hide/show.
  assert.equal(h.openAppointment(h.appointments.value[0]), true)
  assert.equal(h.openInvitation(h.invitations.value[0]), false)
  assert.deepEqual(h.navigations, [
    '/pages/staff/detail?kind=invitation&no=' + inv.number + '&attempt=' + inv.attempt_no,
    '/pages/staff/detail?kind=appointment&no=' + app.number + '&attempt=' + app.attempt_no,
  ])

  const linkHarness = createHarness({
    replies: [ok(STAFF_ACTIVE), ok(pageOf([])), ok(pageOf([]))],
  })
  await linkHarness.settle()
  linkHarness.setFailNavigateTo(true)
  for (const url of ['/pages/staff/schedule', '/pages/staff/leave', '/pages/staff/skills', '/pages/staff/income']) {
    assert.equal(linkHarness.openMineLink(url), true)
  }
  assert.deepEqual(linkHarness.navigations, ['/pages/staff/schedule', '/pages/staff/leave', '/pages/staff/skills', '/pages/staff/income'])
})

test('confirmed switch back calls switchSessionRole once, relaunches to ucenter, and handles uncertainty without duplicate writes', async () => {
  // 1. Explicit confirmation happy path.
  const okSwitch = createHarness({
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(1)])), ok(pageOf([makeAppointment(2)])),
      ok(BUYER_SWITCHED),
    ],
  })
  await okSwitch.settle()
  assert.equal(await okSwitch.confirmSwitchBack(), false)
  assert.equal(okSwitch.switchCalls().length, 0)
  assert.equal(okSwitch.requestSwitchBack(), true)
  assert.equal(okSwitch.openInvitation(okSwitch.invitations.value[0]), false)
  assert.equal(okSwitch.cancelSwitchBack(), true)
  assert.equal(okSwitch.switchCalls().length, 0)
  assert.equal(okSwitch.requestSwitchBack(), true)
  assert.equal(await okSwitch.confirmSwitchBack(), true)
  assert.equal(okSwitch.switchCalls().length, 1)
  assert.deepEqual(plain(okSwitch.switchCalls()[0].data), { role_version: STAFF_ACTIVE.role_version })
  assert.equal(okSwitch.invitations.value.length, 0)
  assert.equal(okSwitch.appointments.value.length, 0)
  assert.deepEqual(okSwitch.relaunches, ['/pages/ucenter/index'])

  // 2. Uncertain switch where server actually switched to user -> read-only query confirms & relaunches, zero duplicate write.
  const uncertainToUser = createHarness({
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(1)])), ok(pageOf([])),
      Error('network_timeout'),
      ok(BUYER_SWITCHED),
    ],
  })
  await uncertainToUser.settle()
  uncertainToUser.requestSwitchBack()
  assert.equal(await uncertainToUser.confirmSwitchBack(), true)
  assert.equal(uncertainToUser.counts().roleSwitchCalls, 1)
  assert.equal(uncertainToUser.counts().roleReadCalls, 2)
  assert.equal(uncertainToUser.phase.value, 'user_role')
  assert.equal(uncertainToUser.invitations.value.length, 0)
  assert.deepEqual(uncertainToUser.relaunches, ['/pages/ucenter/index'])

  // 3. Uncertain switch where server stayed staff -> restores fresh staff role & notice, zero auto-retry write.
  const uncertainStillStaff = createHarness({
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(1)])), ok(pageOf([])),
      { statusCode: 503, data: { message: 'SECRET_503' } },
      ok(STAFF_NEXT),
      ok(pageOf([makeInvitation(2)])), ok(pageOf([])),
    ],
  })
  await uncertainStillStaff.settle()
  uncertainStillStaff.requestSwitchBack()
  assert.equal(await uncertainStillStaff.confirmSwitchBack(), false)
  assert.equal(uncertainStillStaff.counts().roleSwitchCalls, 1)
  assert.equal(uncertainStillStaff.canView.value, true)
  assert.equal(uncertainStillStaff.noticeTone.value, 'warning')
  assert.doesNotMatch(uncertainStillStaff.notice.value, /SECRET_503/)
  assert.equal(uncertainStillStaff.invitations.value[0].number, bizNo(2))

  // 4. Uncertain switch where follow-up query also fails -> clears rows, enters switch_uncertain, manual retry queries only.
  const uncertainFailed = createHarness({
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(1)])), ok(pageOf([])),
      Error('offline'),
      Error('still_offline'),
      ok(BUYER_SWITCHED),
    ],
  })
  await uncertainFailed.settle()
  uncertainFailed.requestSwitchBack()
  assert.equal(await uncertainFailed.confirmSwitchBack(), false)
  assert.equal(uncertainFailed.phase.value, 'switch_uncertain')
  assert.equal(uncertainFailed.invitations.value.length, 0)
  assert.equal(uncertainFailed.counts().roleSwitchCalls, 1)
  uncertainFailed.handleStatusPrimary()
  await uncertainFailed.settle()
  assert.equal(uncertainFailed.counts().roleSwitchCalls, 1)
  assert.equal(uncertainFailed.phase.value, 'user_role')
  assert.deepEqual(uncertainFailed.relaunches, ['/pages/ucenter/index'])

  // 5. reLaunch failure after confirmed switch keeps rows cleared and recoverToBuyer retries reLaunch only.
  const navFailSwitch = createHarness({
    failReLaunch: true,
    replies: [
      ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(1)])), ok(pageOf([])),
      ok(BUYER_SWITCHED),
    ],
  })
  await navFailSwitch.settle()
  navFailSwitch.requestSwitchBack()
  assert.equal(await navFailSwitch.confirmSwitchBack(), true)
  assert.equal(navFailSwitch.invitations.value.length, 0)
  assert.equal(navFailSwitch.toasts.length, 1)
  navFailSwitch.setFailReLaunch(false)
  assert.equal(navFailSwitch.recoverToBuyer(), true)
  assert.equal(navFailSwitch.counts().roleSwitchCalls, 1)
  assert.deepEqual(navFailSwitch.relaunches, ['/pages/ucenter/index', '/pages/ucenter/index'])
})

test('independent pagination handles separate cursors, partial errors, duplicate rejection, stale responses, and 403 full clear', async () => {
  const invPage1 = Array.from({ length: 20 }, (_, i) => makeInvitation(100 + i))
  const invPage2 = [makeInvitation(201)]
  const appPage1 = Array.from({ length: 20 }, (_, i) => makeAppointment(300 + i))
  const appPage2 = [makeAppointment(401)]

  const dupInvPage = ok(pageOf([makeInvitation(100)], null))
  const nonDecreasingInvPage = ok(pageOf(Array.from({ length: 20 }, (_, i) => makeInvitation(210 + i)), 50))
  const realInvPage2 = ok(pageOf(invPage2, null))

  const h = createHarness({
    replies: [
      ok(STAFF_ACTIVE),
      ok(pageOf(invPage1, 50)),
      ok(pageOf(appPage1, 80)),
      // Invitations page 2 fails without touching appointments.
      Error('offline'),
      // Appointments page 2 succeeds independently.
      ok(pageOf(appPage2, null)),
      // Retrying invitations page 2 rejects duplicate number without corrupting cursor or rows.
      dupInvPage,
      // Retrying invitations page 2 rejects non-decreasing cursor (20 items so projectStaffPage passes cursor to live-home).
      nonDecreasingInvPage,
      // Retrying invitations page 2 succeeds.
      realInvPage2,
    ],
  })
  await h.settle()
  assert.equal(h.invitations.value.length, 20)
  assert.equal(h.appointments.value.length, 20)
  assert.equal(h.summary.value.invCountText, '20+')
  assert.equal(h.summary.value.appCountText, '20+')
  assert.equal(h.invitationBadge.value, '20+')
  assert.match(h.summary.value.footnote, /已加载数据/)

  h.selectTab('invitations')
  h.hooks.reachBottom()
  await h.settle()
  assert.equal(h.invitationMoreError.value.length > 0, true)
  assert.equal(h.invitations.value.length, 20)
  assert.equal(h.appointments.value.length, 20)
  assert.equal(h.appointmentMoreError.value, '')

  // ReachBottom does not auto-spam failed page.
  h.hooks.reachBottom()
  await h.settle()
  assert.equal(h.staffGets('invitations').length, 2)

  // Appointments paginates independently while invitations is in moreError.
  h.selectTab('appointments')
  h.hooks.reachBottom()
  await h.settle()
  assert.equal(h.appointments.value.length, 21)
  assert.equal(h.hasMoreAppointments.value, false)
  assert.deepEqual(plain(h.staffGets('appointments')[1].data), { before_id: 80 })

  // Duplicate number page rejected cleanly.
  h.retryMoreInvitations()
  await h.settle()
  assert.equal(h.invitations.value.length, 20)
  assert.equal(h.hasMoreInvitations.value, true)
  assert.equal(h.invitationMoreError.value.length > 0, true)

  // Non-decreasing cursor rejected cleanly.
  h.retryMoreInvitations()
  await h.settle()
  assert.equal(h.invitations.value.length, 20)
  assert.equal(h.hasMoreInvitations.value, true)

  // Clean retry succeeds.
  h.retryMoreInvitations()
  await h.settle()
  assert.equal(h.invitations.value.length, 21)
  assert.equal(h.hasMoreInvitations.value, false)
  assert.equal(h.invitationMoreError.value, '')
  assert.deepEqual(plain(h.staffGets('invitations')[1].data), { before_id: 50 })

  // Late page 2 response discarded after hide/show.
  const latePage2 = delayed(ok(pageOf([makeInvitation(999)], null)))
  const stale = createHarness({
    replies: [
      ok(STAFF_ACTIVE),
      ok(pageOf(invPage1, 40)),
      ok(pageOf([makeAppointment(300)], null)),
      latePage2.handler,
      ok(STAFF_ACTIVE),
      ok(pageOf([makeInvitation(500)], null)),
      ok(pageOf([makeAppointment(501)], null)),
    ],
  })
  await stale.settle()
  stale.loadMoreInvitations()
  await latePage2.started
  stale.hooks.hide()
  stale.hooks.show()
  await stale.settle()
  latePage2.release()
  await stale.settle()
  assert.deepEqual(Array.from(stale.invitations.value, r => r.number), [bizNo(500)])

  // 403 on page 2 performs FULL CLEAR of BOTH channels.
  const denyPage2 = createHarness({
    replies: [
      ok(STAFF_ACTIVE),
      ok(pageOf(invPage1, 40)),
      ok(pageOf([makeAppointment(300)], null)),
      { statusCode: 403, data: { message: 'DENIED_PAGE2' } },
    ],
  })
  await denyPage2.settle()
  assert.equal(denyPage2.appointments.value.length, 1)
  denyPage2.loadMoreInvitations()
  await denyPage2.settle()
  assert.equal(denyPage2.phase.value, 'denied')
  assert.equal(denyPage2.invitations.value.length, 0)
  assert.equal(denyPage2.appointments.value.length, 0)
})

test('guards wrong owner, invalid app, disabled app, unverified renewals, pending access, fast hide/show, unload, and late requests', async () => {
  for (const mutate of [
    m => { m.profileRef.value = { user_no: 'other' } },
    m => { m.rt.app.value = 'otherApp'; m.flush() },
    m => { m.configRef.value = 'disabled' },
    m => { m.signedInRef.value = false },
    m => { m.renewalRef.value = 1 },
  ]) {
    const slowInv = delayed(ok(pageOf([makeInvitation(1)])))
    const h = createHarness({
      replies: [ok(STAFF_ACTIVE), slowInv.handler, ok(pageOf([makeAppointment(2)]))],
    })
    await h.settle()
    await slowInv.started
    mutate(h)
    slowInv.release()
    await h.settle()
    assert.equal(h.canView.value, false)
    assert.equal(h.invitations.value.length, 0)
    assert.equal(h.appointments.value.length, 0)
    assert.equal(h.requestSwitchBack(), false)
  }

  // Pre-existing unverifiedRenewals triggers readProfile before readSessionRole.
  const preRenew = createHarness({
    unverifiedRenewals: 2,
    replies: [ok({ user_no: 'a', display_name: '已核对' }), ok(STAFF_ACTIVE), ok(pageOf([])), ok(pageOf([]))],
  })
  await preRenew.settle()
  assert.equal(preRenew.counts().profileReadCalls, 1)
  assert.equal(preRenew.counts().roleReadCalls, 1)
  assert.equal(preRenew.canView.value, true)

  // Pending checkAppAccess blocks staff role read and list calls until resolved.
  const gate = Promise.withResolvers()
  const pending = createHarness({
    configurationStatus: 'loading',
    accessHandler: async ({ configRef, flush }) => {
      await gate.promise
      configRef.value = 'ready'
      flush()
    },
    replies: [ok(STAFF_ACTIVE), ok(pageOf([])), ok(pageOf([]))],
  })
  await pending.settle()
  assert.equal(pending.phase.value, 'loading')
  assert.equal(pending.counts().roleReadCalls, 0)
  gate.resolve()
  await pending.settle()
  assert.equal(pending.canView.value, true)
  assert.equal(pending.counts().roleReadCalls, 1)

  // Fast hide/show waits for in-flight readSessionRole instead of overlapping it.
  const firstRole = delayed(ok(STAFF_ACTIVE))
  const overlap = createHarness({
    replies: [firstRole.handler, ok(STAFF_NEXT), ok(pageOf([makeInvitation(7)])), ok(pageOf([]))],
  })
  await overlap.settle()
  // Trigger started wait directly via tick-tolerant check.
  await firstRole.started
  assert.equal(overlap.counts().roleReadCalls, 1)
  overlap.hooks.hide()
  overlap.hooks.show()
  await overlap.settle()
  assert.equal(overlap.counts().roleReadCalls, 1)
  firstRole.release()
  await overlap.settle()
  assert.equal(overlap.counts().roleReadCalls, 2)
  assert.equal(overlap.canView.value, true)
  assert.deepEqual(Array.from(overlap.invitations.value, r => r.number), [bizNo(7)])

  // Partial failure summary shows '—' for failed channel while keeping loaded channel counts.
  const partialSummary = createHarness({
    replies: [ok(STAFF_ACTIVE), ok(pageOf([makeInvitation(9)])), Error('offline')],
  })
  await partialSummary.settle()
  assert.equal(partialSummary.canView.value, true)
  assert.equal(partialSummary.summary.value.invCountText, '1')
  assert.equal(partialSummary.summary.value.todayCountText, '—')
  assert.equal(partialSummary.summary.value.appCountText, '—')
  assert.match(partialSummary.summary.value.footnote, /部分列表加载失败/)

  // Unload permanently blocks late responses.
  const lateUnload = delayed(ok(pageOf([makeInvitation(8)])))
  const unloaded = createHarness({
    replies: [ok(STAFF_ACTIVE), lateUnload.handler, ok(pageOf([]))],
  })
  await unloaded.settle()
  await lateUnload.started
  unloaded.hooks.unload()
  lateUnload.release()
  await unloaded.settle()
  assert.equal(unloaded.canView.value, false)
  assert.equal(unloaded.invitations.value.length, 0)
})

test('服务者底栏图标跟随入口，选中不铺底色，接单保留邀请角标', () => {
  const page = readFileSync(new URL('../' + pagePath, import.meta.url), 'utf8')
  const styles = readFileSync(new URL('../' + stylesPath, import.meta.url), 'utf8')
  assert.ok(page.includes("'glyph-' + tab.key"))
  assert.ok(page.includes("tab.key === 'invitations' && invitationBadge"))
  for (const key of ['work', 'invitations', 'appointments', 'mine']) {
    assert.ok(styles.includes('.glyph-' + key))
  }
  const selected = [...styles.matchAll(/\.staff-tabbar-item\.active[^{]*\{([^}]*)\}/g)]
  assert.ok(selected.length > 0)
  for (const [, rules] of selected) {
    assert.doesNotMatch(rules, /background(?:-color)?\s*:\s*(?!\s*(?:none|transparent)\b)\S/)
  }
})

test('live files enforce compile-time isolation, reuse work.scss, avoid preview/buyer/storage deps, and expose required nav/links only', () => {
  const logicText = readFileSync(new URL('../' + logicPath, import.meta.url), 'utf8')
  const vueText = readFileSync(new URL('../' + pagePath, import.meta.url), 'utf8')
  const scssText = readFileSync(new URL('../' + stylesPath, import.meta.url), 'utf8')

  const liveVueBlocks = collectBlocks(vueText, '#ifndef PEIZHEN_PREVIEW', '#endif')
  const previewVueBlocks = collectBlocks(vueText, '#ifdef PEIZHEN_PREVIEW', '#endif')
  assert.ok(liveVueBlocks.length >= 3)
  assert.ok(previewVueBlocks.length >= 1)

  const combinedLive = logicText + '\n' + liveVueBlocks.join('\n') + '\n' + scssText
  assert.doesNotMatch(
    combinedLive,
    /store\/local\.js|store\/orders\.js|store\/staff\.js|store\/catalog\.js|utils\/schedule\.js|@\/mock\/|mock\/|console\.|setStorage|getStorage|removeStorage|asBuyer|requestForUser|switchSessionRole\([^,]+,\s*'staff'\)|staff\/service|orders\/review|ucenter\/account|custom-appearance-tab-bar/,
  )
  assert.match(vueText, /@import "\.\/work\.scss";/)
  assert.match(vueText, /@import "\.\/live-home\.scss";/)

  for (const label of ['工作台', '接单', '服务订单', '我的']) {
    assert.ok(logicText.includes("'" + label + "'"), `missing tab label ${label}`)
  }
  for (const url of ['/pages/staff/schedule', '/pages/staff/leave', '/pages/staff/skills', '/pages/staff/income']) {
    assert.ok(logicText.includes("'" + url + "'"), `missing mine link ${url}`)
  }
  assert.match(logicText, /\/pages\/staff\/detail\?kind=/)
  assert.match(logicText, /\/pages\/ucenter\/index/)
})
