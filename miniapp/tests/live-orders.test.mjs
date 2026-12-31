import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { localTime } from '../utils/format.js'

const liveListSource = readFileSync(new URL('../pages/orders/live-list.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
  .replace('export function', 'function')
const indexVue = readFileSync(new URL('../pages/orders/index.vue', import.meta.url), 'utf8')
const listSecondVue = readFileSync(new URL('../pages/orders/components/list_second.vue', import.meta.url), 'utf8')
const listThirdVue = readFileSync(new URL('../pages/orders/components/list_third.vue', import.meta.url), 'utf8')
const tick = () => new Promise(resolve => setImmediate(resolve))

let activeTracker = null
const ref = initial => {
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

const makeOrder = (id, overrides = {}) => ({
  id,
  number: String(100000000000 + id),
  service_name: '陪诊服务' + id,
  status: 'scheduled',
  payment_status: 'paid',
  refund_status: 'none',
  amount_due: 0,
  scheduled_at: '2026-12-30T02:30:00.000Z',
  created_at: '2026-12-29T16:05:00.000Z',
  ...overrides,
})
const pageReply = (items, next_before_id = null) => ({ items, next_before_id })

function mount(overrides = {}) {
  const reads = [], navigations = [], toasts = [], asBuyerCalls = [], hooks = {}, watchers = []
  let appCurrent = overrides.appCurrent ?? true
  let buyerRole = Object.hasOwn(overrides, 'role') ? overrides.role : { kind: 'user' }
  let autoFailNav = false
  let profileCalls = 0
  let roleCalls = 0
  let accessCalls = 0
  let accessError = false
  let profileError = false
  let roleError = false

  const readSource = s => typeof s === 'function' ? s() : s.value
  const watch = (source, callback) => {
    const many = Array.isArray(source)
    const read = () => many ? source.map(readSource) : [readSource(source)]
    let previous = read()
    watchers.push(() => {
      const next = read()
      if (next.every((value, index) => previous[index] === value)) return
      const old = previous
      previous = next
      callback(many ? next : next[0], many ? old : old[0])
    })
  }
  function flush() {
    for (let i = 0; i < 6; i++) watchers.forEach(fn => fn())
  }
  async function sync() {
    flush()
    await tick()
    flush()
  }

  const readAppointments = beforeId => {
    const task = Promise.withResolvers()
    reads.push({ ...task, beforeId })
    return task.promise
  }

  const context = {
    ref,
    shallowRef: ref,
    computed,
    watch,
    onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
    onReachBottom: fn => { hooks.reachBottom = fn },
    readAppointments,
    configurationStatus: ref(overrides.configurationStatus ?? 'ready'),
    demoMode: overrides.demoMode ?? false,
    isSessionAppCurrent: () => appCurrent,
    profile: ref(Object.hasOwn(overrides, 'profile') ? overrides.profile : { user_no: 'U1' }),
    signedIn: ref(overrides.signedIn ?? true),
    unverifiedRenewals: ref(overrides.unverifiedRenewals ?? 0),
    currentBuyerRole: () => context.configurationStatus.value === 'ready' ? buyerRole : null,
    asBuyer: (role, action, ...args) => {
      asBuyerCalls.push({ role, args })
      return action(...args)
    },
    checkAppAccess: async () => {
      accessCalls++
      if (accessError) throw new Error('access_failed')
      if (overrides.refreshConfig) {
        context.configurationStatus.value = 'loading'
        flush()
        context.configurationStatus.value = 'ready'
      }
      flush()
    },
    readProfile: async () => {
      profileCalls++
      if (profileError) throw new Error('profile_failed')
      if (overrides.profileAfterRead !== undefined) context.profile.value = overrides.profileAfterRead
      flush()
    },
    readSessionRole: async function () {
      assert.equal(arguments.length, 0)
      roleCalls++
      if (roleError) throw new Error('role_failed')
      if (Object.hasOwn(overrides, 'roleAfterRead')) buyerRole = overrides.roleAfterRead
      flush()
    },
    localTime,
    ...display,
    uni: {
      navigateTo: opts => {
        navigations.push(opts.url)
        if (autoFailNav) opts.fail?.()
      },
      showToast: payload => toasts.push(payload),
    },
  }

  const api = runInNewContext(liveListSource + '\nuseLiveOrders()', context)
  if (overrides.show !== false) hooks.show()
  return {
    ...context,
    ...api,
    ...hooks,
    flush,
    sync,
    reads,
    navigations,
    toasts,
    asBuyerCalls,
    counts: () => ({ accessCalls, profileCalls, roleCalls }),
    setAppCurrent(value) { appCurrent = value },
    setRole(value) { buyerRole = value },
    setFailNav(value) { autoFailNav = value },
    setAccessError(value) { accessError = value },
    setProfileError(value) { profileError = value },
    setRoleError(value) { roleError = value },
  }
}

function collectBlocks(source, startMarker, endMarker) {
  const blocks = []
  let index = 0
  while (index < source.length) {
    const start = source.indexOf(startMarker, index)
    if (start < 0) break
    const end = source.indexOf(endMarker, start + startMarker.length)
    assert.ok(end > start, `unclosed ${startMarker}`)
    blocks.push(source.slice(start + startMarker.length, end))
    index = end + endMarker.length
  }
  return blocks
}

test('verified buyer reads via asBuyer without redundant role/profile calls and preserves null vs zero cents and separate states', async () => {
  const buyerRole = { kind: 'user' }
  const p = mount({ role: buyerRole })
  await p.sync()
  assert.equal(p.state.value, 'loading')
  assert.equal(p.reads.length, 1)
  assert.equal(p.reads[0].beforeId, null)
  assert.equal(p.asBuyerCalls[0].role, buyerRole)
  assert.deepEqual(p.counts(), { accessCalls: 1, profileCalls: 0, roleCalls: 0 })

  p.reads[0].resolve(pageReply([
    makeOrder(20, { amount_due: 0, payment_status: 'covered', refund_status: 'none', scheduled_at: null }),
    makeOrder(15, { amount_due: null, status: 'pending_confirmation', payment_status: 'review', refund_status: 'processing' }),
    makeOrder(10, { amount_due: 29805, status: 'completed', payment_status: 'paid', refund_status: 'partial' }),
  ]))
  await p.sync()

  assert.equal(p.state.value, 'ready')
  assert.equal(p.more.value, false)
  assert.equal(p.rows.value[0].hasAmount, true)
  assert.equal(p.rows.value[0].amountLabel, '0')
  assert.equal(p.rows.value[0].paymentLabel, '权益结清')
  assert.equal(p.rows.value[0].refundLabel, '无退款')
  assert.equal(p.rows.value[0].scheduledLabel, '待确定')
  assert.equal(p.rows.value[0].createdLabel, '2026-12-30 00:05')

  assert.equal(p.rows.value[1].hasAmount, false)
  assert.equal(p.rows.value[1].amountLabel, '待确定')
  assert.equal(p.rows.value[1].status, '待确认')
  assert.equal(p.rows.value[1].paymentLabel, '待核账')
  assert.equal(p.rows.value[1].refundLabel, '退款中')
  assert.equal(p.rows.value[1].scheduledLabel, '2026-12-30 10:30')

  assert.equal(p.rows.value[2].hasAmount, true)
  assert.equal(p.rows.value[2].amountLabel, '298.05')
  assert.equal(p.rows.value[2].doneTone, true)
  assert.equal(p.rows.value[2].paymentLabel, '已支付')
  assert.equal(p.rows.value[2].refundLabel, '部分退款')
})

test('missing profile/role verifies via readProfile and zero-arg readSessionRole, handles role_denied and guest', async () => {
  const verified = mount({ profile: null, profileAfterRead: { user_no: 'U9' }, role: null, roleAfterRead: { kind: 'user' } })
  await verified.sync()
  assert.deepEqual(verified.counts(), { accessCalls: 1, profileCalls: 1, roleCalls: 1 })
  assert.equal(verified.reads.length, 1)
  verified.reads[0].resolve(pageReply([]))
  await verified.sync()
  assert.equal(verified.state.value, 'ready')
  assert.equal(verified.rows.value.length, 0)

  const denied = mount({ role: null, roleAfterRead: null })
  await denied.sync()
  assert.equal(denied.state.value, 'role_denied')
  assert.equal(denied.reads.length, 0)
  assert.equal(denied.canRetry.value, false)

  const guest = mount({ signedIn: false })
  await guest.sync()
  assert.equal(guest.state.value, 'guest')
  assert.equal(guest.reads.length, 0)
  assert.deepEqual(guest.counts(), { accessCalls: 0, profileCalls: 0, roleCalls: 0 })
})

test('pagination deduplicates, guards cursor, keeps rows on next-page failure, supports retry/refresh and truthful empty', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].resolve(pageReply([makeOrder(30), makeOrder(20)], 20))
  await p.sync()
  assert.equal(p.more.value, true)

  p.reachBottom()
  p.reachBottom()
  assert.equal(p.reads.length, 2)
  assert.equal(p.reads[1].beforeId, 20)

  // Next-page failure keeps loaded rows and prevents auto-spam until manual retryMore.
  p.reads[1].reject(new Error('offline'))
  await p.sync()
  assert.equal(p.state.value, 'ready')
  assert.equal(p.moreError.value, '更多订单加载失败')
  assert.equal(p.rows.value.length, 2)
  p.reachBottom()
  assert.equal(p.reads.length, 2)

  p.retryMore()
  assert.equal(p.reads.length, 3)
  assert.equal(p.reads[2].beforeId, 20)
  // Duplicate id/number dropped; non-decreasing cursor drops more.
  p.reads[2].resolve(pageReply([makeOrder(20), makeOrder(10, { number: String(100000000030) }), makeOrder(9)], 20))
  await p.sync()
  assert.deepEqual(Array.from(p.rows.value, row => row.id), [30, 20, 9])
  assert.equal(p.more.value, false)
  assert.equal(p.moreError.value, '')

  // Pull-down refresh resets to page 1; first-page failure supports retry to truthful empty.
  p.refresh()
  await p.sync()
  assert.equal(p.reads.length, 4)
  assert.equal(p.reads[3].beforeId, null)
  p.reads[3].reject(new Error('offline'))
  await p.sync()
  assert.equal(p.state.value, 'error')
  assert.equal(p.canRetry.value, true)
  p.retry()
  await p.sync()
  assert.equal(p.reads.length, 5)
  p.reads[4].resolve(pageReply([]))
  await p.sync()
  assert.equal(p.state.value, 'ready')
  assert.equal(p.rows.value.length, 0)
})

test('guards discard stale responses on hide/show, unload, login/profile/app/role changes and unverifiedRenewals', async () => {
  const p = mount()
  await p.sync()
  p.hide()
  await p.sync()
  p.reads[0].resolve(pageReply([makeOrder(1)]))
  await p.sync()
  assert.equal(p.rows.value.length, 0)

  p.show()
  await p.sync()
  assert.equal(p.reads.length, 2)
  p.reads[1].resolve(pageReply([makeOrder(2)]))
  await p.sync()
  assert.deepEqual(Array.from(p.rows.value, row => row.id), [2])

  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.unload()
  p.reads[2].resolve(pageReply([makeOrder(3)]))
  await p.sync()
  assert.equal(p.rows.value.length, 0)

  // Pre-existing unverifiedRenewals triggers readProfile().
  const preRenew = mount({ unverifiedRenewals: 1 })
  await preRenew.sync()
  assert.equal(preRenew.counts().profileCalls, 1)
  preRenew.reads[0].resolve(pageReply([]))
  await preRenew.sync()
  assert.equal(preRenew.state.value, 'ready')

  for (const mutate of [
    m => { m.signedIn.value = false },
    m => { m.profile.value = { user_no: 'U2' } },
    m => { m.configurationStatus.value = 'disabled' },
    m => { m.setAppCurrent(false); m.flush() },
    m => { m.setRole({ kind: 'user' }); m.flush() },
    m => { m.unverifiedRenewals.value = 1 },
  ]) {
    const m = mount()
    await m.sync()
    mutate(m)
    await m.sync()
    m.reads[0].resolve(pageReply([makeOrder(5)]))
    await m.sync()
    assert.equal(m.state.value, 'blocked')
    assert.equal(m.rows.value.length, 0)
    m.visit(makeOrder(5))
    assert.equal(m.navigations.length, 0)
  }
})

test('从原单返回刷新配置，保留进入时的身份和金额精度', async () => {
  const p = mount({ refreshConfig: true })
  await p.sync()
  p.reads[0].resolve(pageReply([makeOrder(1)]))
  await p.sync()
  p.hide()
  p.show()
  await p.sync()
  assert.equal(p.reads.length, 2)
  p.reads[1].resolve(pageReply([makeOrder(4, { amount_due: Number.MAX_SAFE_INTEGER, status: 'coordinating' })]))
  await p.sync()
  assert.equal(p.rows.value[0].amountLabel, '90071992547409.91')
  assert.equal(p.rows.value[0].timeTitle, '期望时间')
})

test('visit navigates once to /pages/orders/detail?no=12DIGITS and ignores invalid or unlisted rows', async () => {
  const p = mount()
  await p.sync()
  const order = makeOrder(42)
  p.reads[0].resolve(pageReply([order]))
  await p.sync()

  p.visit({ no: '12345' })
  p.visit({ no: String(100000000099) })
  assert.equal(p.navigations.length, 0)

  p.setFailNav(true)
  p.visit(p.rows.value[0])
  assert.deepEqual(p.navigations, ['/pages/orders/detail?no=' + order.number])
  assert.equal(p.toasts.length, 1)

  p.setFailNav(false)
  p.visit(p.rows.value[0])
  p.visit(p.rows.value[0])
  assert.deepEqual(p.navigations, ['/pages/orders/detail?no=' + order.number, '/pages/orders/detail?no=' + order.number])

  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.reads[1].resolve(pageReply([order]))
  await p.sync()
  p.visit(p.rows.value[0])
  assert.equal(p.navigations.length, 3)
})

test('live blocks keep read-only A/B/C without region, local-only filtering, unguarded tab bar or offline deps while preserving PEIZHEN_PREVIEW', () => {
  assert.doesNotMatch(liveListSource, /buyer-area|areas\.js|store\/orders\.js|store\/local\.js|store\/catalog\.js|@\/mock\/|setStorage|getStorage/)

  const indexLive = collectBlocks(indexVue, '#ifndef PEIZHEN_PREVIEW', '#endif')
  const secondLive = collectBlocks(listSecondVue, '#ifndef PEIZHEN_PREVIEW', '#endif')
  const thirdLive = collectBlocks(listThirdVue, '#ifndef PEIZHEN_PREVIEW', '#endif')
  assert.ok(indexLive.length >= 2)
  assert.ok(secondLive.length >= 1)
  assert.ok(thirdLive.length >= 1)

  const forbidden = /store\/orders\.js|store\/local\.js|store\/catalog\.js|@\/mock\/|buyer-area|filter-strip|去支付|立即登录|去预约|浏览服务|取消申请|撤回|查原单|查款|@longpress/
  for (const block of [...indexLive, ...secondLive, ...thirdLive]) {
    assert.doesNotMatch(block, forbidden)
  }
  assert.deepEqual(indexLive.join('').match(/<custom-appearance-tab-bar[^>]*>/g),
    ['<custom-appearance-tab-bar v-if="showBar" current="/pages/orders/index" />'])
  for (const block of [...secondLive, ...thirdLive]) assert.doesNotMatch(block, /custom-appearance-tab-bar/)
  assert.ok(indexLive[1].includes(`<custom-page-header :title="filterTitle ? filterTitle + '订单' : '我的订单'" :inverse="!secondAppearance && !thirdAppearance" back />`))
  assert.ok(indexLive[0].includes('selectStatus(options.status)'))
  assert.equal((indexLive[1].match(/:filter="filterTitle"/g) || []).length, 2)
  assert.ok(indexLive[1].includes("已加载 ' + rows.length + '+ 笔订单"))
  assert.ok(indexLive[1].includes('已显示全部 {{ rows.length }} 笔订单'))

  const indexPreview = collectBlocks(indexVue, '#ifdef PEIZHEN_PREVIEW', '#endif')
  assert.ok(indexPreview.some(block => block.includes('custom-appearance-tab-bar')))
  assert.ok(indexPreview.some(block => block.includes("from '@/store/orders.js'")))
  assert.ok(collectBlocks(listSecondVue, '#ifdef PEIZHEN_PREVIEW', '#endif').some(block => block.includes('去支付')))
  assert.ok(collectBlocks(listThirdVue, '#ifdef PEIZHEN_PREVIEW', '#endif').some(block => block.includes('去支付')))
})
