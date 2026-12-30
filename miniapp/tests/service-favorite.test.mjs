import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const favoriteSource = readFileSync(new URL('../pages/service/favorite.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
  .replace('export function', 'function')
const detailVue = readFileSync(new URL('../pages/service/detail.vue', import.meta.url), 'utf8')
const detailThirdVue = readFileSync(new URL('../pages/service/components/detail_third.vue', import.meta.url), 'utf8')
const tick = () => new Promise(resolve => setImmediate(resolve))
const ref = value => ({ value })
const receipt = (id, area_id, favorite) => ({ id, area_id, favorite })

function mount(overrides = {}) {
  const reads = [], writes = [], toasts = [], hooks = {}, watchers = []
  let appCurrent = overrides.appCurrent ?? true
  const watch = (source, callback) => {
    const many = Array.isArray(source)
    const read = () => many ? source.map(s => s.value) : [source.value]
    let previous = read()
    watchers.push(() => {
      const next = read()
      if (next.every((value, index) => previous[index] === value)) return
      const old = previous
      previous = next
      callback(many ? next : next[0], many ? old : old[0])
    })
  }
  async function sync() {
    watchers.forEach(fn => fn())
    await tick()
    watchers.forEach(fn => fn())
  }
  const readServiceFavorite = input => {
    const task = Promise.withResolvers()
    reads.push({ ...task, input: { ...input }, keys: Object.keys(input).sort() })
    return task.promise
  }
  const setServiceFavorite = input => {
    const task = Promise.withResolvers()
    writes.push({ ...task, input: { ...input }, keys: Object.keys(input).sort() })
    return task.promise
  }
  const context = {
    ref,
    computed: get => ({ get value() { return get() } }),
    watch,
    onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
    readServiceFavorite,
    setServiceFavorite,
    currentBuyerRole: () => null,
    readProfile: overrides.readProfile || (async () => {}),
    configurationStatus: ref(overrides.configurationStatus ?? 'ready'),
    demoMode: overrides.demoMode ?? false,
    isSessionAppCurrent: () => appCurrent,
    profile: ref(Object.hasOwn(overrides, 'profile') ? overrides.profile : { user_no: 'U1' }),
    sessionEndReason: ref(overrides.sessionEndReason ?? ''),
    signedIn: ref(overrides.signedIn ?? true),
    unverifiedRenewals: ref(overrides.unverifiedRenewals ?? 0),
    item: ref(Object.hasOwn(overrides, 'item') ? overrides.item : { id: 10 }),
    area: ref(Object.hasOwn(overrides, 'area') ? overrides.area : { id: 3 }),
    uni: { showToast: payload => toasts.push(payload) },
  }
  const api = runInNewContext(favoriteSource + '\nuseServiceFavorite({ item, area })', context)
  if (overrides.show !== false) hooks.show()
  return {
    ...context,
    ...api,
    ...hooks,
    sync,
    reads,
    writes,
    toasts,
    setAppCurrent(value) { appCurrent = value },
  }
}

function sectionBetween(text, startMarker, endMarker) {
  const start = text.indexOf(startMarker)
  assert.ok(start >= 0, `missing ${startMarker}`)
  const end = text.indexOf(endMarker, start)
  assert.ok(end > start, `missing ${endMarker}`)
  return text.slice(start, end)
}

test('guests, unverified sessions, invalid context, demo mode and non-ready config never read or write', async () => {
  const cases = [
    { signedIn: false },
    { signedIn: true, profile: null },
    { signedIn: true, profile: { user_no: '   ' } },
    { appCurrent: false },
    { configurationStatus: 'loading' },
    { configurationStatus: 'disabled' },
    { demoMode: true },
    { sessionEndReason: 'account_changed' },
    { item: null },
    { item: { id: 0 } },
    { item: { id: '10' } },
    { area: null },
    { area: { id: -1 } },
    { area: { id: 1.5 } },
  ]
  for (const scenario of cases) {
    const p = mount(scenario)
    await p.sync()
    assert.equal(p.visible.value, false, JSON.stringify(scenario))
    assert.equal(p.favorite.value, false)
    assert.equal(p.disabled.value, true)
    assert.equal(p.status.value, 'idle')
    assert.equal(p.label.value, '收藏')
    p.tap()
    p.retry()
    await p.refresh()
    assert.equal(p.reads.length, 0, JSON.stringify(scenario))
    assert.equal(p.writes.length, 0, JSON.stringify(scenario))
  }
})

test('cold start verifies the account before revealing the favorite action', async () => {
  let count = 0
  const p = mount({ profile: null, readProfile: async () => { count++ } })
  await p.sync()
  assert.equal(count, 1)
  assert.equal(p.reads.length, 0)
  p.profile.value = { user_no: 'U1' }
  await p.sync()
  assert.equal(p.reads.length, 1)
  assert.equal(p.writes.length, 0)
})

test('verified load handles loading, error, invalid receipt and retry without duplicate reads', async () => {
  const p = mount()
  await p.sync()
  assert.equal(p.visible.value, true)
  assert.equal(p.status.value, 'loading')
  assert.equal(p.label.value, '加载中')
  assert.equal(p.disabled.value, true)
  assert.equal(p.reads.length, 1)
  assert.deepEqual(p.reads[0].keys, ['area_id', 'id'])
  assert.deepEqual({ ...p.reads[0].input }, { id: 10, area_id: 3 })

  p.tap()
  assert.equal(p.reads.length, 1)

  p.reads[0].reject(new Error('offline'))
  await tick()
  assert.equal(p.status.value, 'error')
  assert.equal(p.label.value, '重试')
  assert.equal(p.disabled.value, false)
  assert.equal(p.favorite.value, false)
  assert.equal(p.toasts.length, 0)

  p.tap()
  p.tap()
  assert.equal(p.reads.length, 2)
  assert.equal(p.status.value, 'loading')
  assert.equal(p.label.value, '加载中')

  p.reads[1].resolve(receipt(10, 99, true))
  await tick()
  assert.equal(p.status.value, 'error')
  assert.equal(p.label.value, '重试')
  assert.equal(p.favorite.value, false)
  assert.equal(p.toasts.length, 1)

  p.retry()
  assert.equal(p.reads.length, 3)
  p.reads[2].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(p.status.value, 'ready')
  assert.equal(p.favorite.value, true)
  assert.equal(p.label.value, '已收藏')
  assert.equal(p.disabled.value, false)
})

test('toggle writes exact payload with no optimistic update and prevents double writes', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].resolve(receipt(10, 3, false))
  await tick()
  assert.equal(p.favorite.value, false)
  assert.equal(p.label.value, '收藏')

  const firstWrite = p.tap()
  p.tap()
  p.refresh()
  assert.equal(p.writes.length, 1)
  assert.deepEqual(p.writes[0].keys, ['area_id', 'favorite', 'id', 'owner'])
  assert.deepEqual({ ...p.writes[0].input }, { owner: 'U1', id: 10, area_id: 3, favorite: true })
  assert.equal(p.status.value, 'saving')
  assert.equal(p.label.value, '处理中')
  assert.equal(p.disabled.value, true)
  assert.equal(p.favorite.value, false)

  p.writes[0].resolve(receipt(10, 3, true))
  await firstWrite
  assert.equal(p.status.value, 'ready')
  assert.equal(p.favorite.value, true)
  assert.equal(p.label.value, '已收藏')

  const secondWrite = p.tap()
  assert.equal(p.writes.length, 2)
  assert.deepEqual({ ...p.writes[1].input }, { owner: 'U1', id: 10, area_id: 3, favorite: false })
  assert.equal(p.status.value, 'saving')
  assert.equal(p.favorite.value, true)

  p.writes[1].resolve(receipt(10, 3, false))
  await secondWrite
  assert.equal(p.status.value, 'ready')
  assert.equal(p.favorite.value, false)
  assert.equal(p.label.value, '收藏')
})

test('unknown write results re-read without replay and 429 or 403/session errors behave safely', async () => {
  for (const outcome of ['network', 'confirmation', 'mismatch']) {
    const p = mount()
    await p.sync()
    p.reads[0].resolve(receipt(10, 3, false))
    await tick()

    p.tap()
    assert.equal(p.writes.length, 1)
    if (outcome === 'network') p.writes[0].reject(new Error('收藏结果未确认，请先重新读取收藏状态'))
    else if (outcome === 'confirmation') p.writes[0].reject({ code: 'confirmation_required' })
    else p.writes[0].resolve(receipt(10, 3, false))
    await tick()

    assert.equal(p.writes.length, 1, outcome)
    assert.equal(p.reads.length, 2, outcome)
    assert.equal(p.status.value, 'rechecking', outcome)
    assert.equal(p.label.value, '确认中', outcome)
    assert.equal(p.disabled.value, true, outcome)
    assert.equal(p.favorite.value, false, outcome)

    if (outcome === 'network') {
      p.reads[1].reject(new Error('offline'))
      await tick()
      assert.equal(p.status.value, 'error')
      assert.equal(p.label.value, '重试')
      assert.equal(p.writes.length, 1)
      assert.equal(p.toasts.length, 1)
      p.tap()
      assert.equal(p.reads.length, 3)
      assert.equal(p.writes.length, 1)
      p.reads[2].resolve(receipt(10, 3, true))
      await tick()
      assert.equal(p.status.value, 'ready')
      assert.equal(p.favorite.value, true)
    } else {
      p.reads[1].resolve(receipt(10, 3, outcome === 'confirmation'))
      await tick()
      assert.equal(p.status.value, 'ready')
      assert.equal(p.favorite.value, outcome === 'confirmation')
      assert.equal(p.writes.length, 1)
    }
  }

  const rateLimited = mount()
  await rateLimited.sync()
  rateLimited.reads[0].resolve(receipt(10, 3, true))
  await tick()
  rateLimited.tap()
  rateLimited.writes[0].reject({ statusCode: 429 })
  await tick()
  assert.equal(rateLimited.status.value, 'ready')
  assert.equal(rateLimited.favorite.value, true)
  assert.equal(rateLimited.label.value, '已收藏')
  assert.equal(rateLimited.reads.length, 1)
  assert.equal(rateLimited.writes.length, 1)
  assert.equal(rateLimited.toasts.length, 1)

  for (const error of [{ statusCode: 403 }, { stage: 'session' }]) {
    const p = mount()
    await p.sync()
    p.reads[0].resolve(receipt(10, 3, true))
    await tick()
    p.tap()
    p.writes[0].reject(error)
    await tick()
    assert.equal(p.status.value, 'error')
    assert.equal(p.favorite.value, false)
    assert.equal(p.label.value, '重试')
    assert.equal(p.reads.length, 1)
    assert.equal(p.writes.length, 1)
    assert.equal(p.toasts.length, 1)
  }
})

test('stale reads and writes are discarded after id, area, user, login, app and unverified renewal changes', async () => {
  // Change id, area and user while reads are in flight.
  const p = mount()
  await p.sync()
  p.item.value = { id: 11 }
  await p.sync()
  p.area.value = { id: 4 }
  await p.sync()
  p.profile.value = { user_no: 'U2' }
  await p.sync()
  assert.equal(p.reads.length, 4)
  p.reads[0].resolve(receipt(10, 3, true))
  p.reads[1].resolve(receipt(11, 3, true))
  p.reads[2].resolve(receipt(11, 4, true))
  await tick()
  assert.equal(p.status.value, 'loading')
  assert.equal(p.favorite.value, false)
  p.reads[3].resolve(receipt(11, 4, false))
  await tick()
  assert.equal(p.status.value, 'ready')
  assert.equal(p.favorite.value, false)

  // Stale write after user switch is discarded.
  p.tap()
  assert.equal(p.writes.length, 1)
  p.profile.value = { user_no: 'U3' }
  await p.sync()
  p.writes[0].resolve(receipt(11, 4, true))
  await tick()
  assert.equal(p.status.value, 'loading')
  assert.equal(p.favorite.value, false)
  assert.equal(p.writes.length, 1)
  p.reads[4].resolve(receipt(11, 4, true))
  await tick()
  assert.equal(p.status.value, 'ready')
  assert.equal(p.favorite.value, true)

  // Login change (signedIn and sessionEndReason).
  p.tap()
  p.signedIn.value = false
  await p.sync()
  p.writes[1].resolve(receipt(11, 4, false))
  await tick()
  assert.equal(p.visible.value, false)
  assert.equal(p.status.value, 'idle')
  p.signedIn.value = true
  await p.sync()
  p.reads[5].resolve(receipt(11, 4, true))
  await tick()
  p.sessionEndReason.value = 'account_changed'
  await p.sync()
  assert.equal(p.visible.value, false)
  assert.equal(p.status.value, 'idle')
  assert.equal(p.favorite.value, false)

  // App change (configurationStatus and isSessionAppCurrent).
  const appCase = mount()
  await appCase.sync()
  appCase.configurationStatus.value = 'disabled'
  await appCase.sync()
  appCase.reads[0].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(appCase.visible.value, false)
  assert.equal(appCase.status.value, 'idle')
  appCase.configurationStatus.value = 'ready'
  await appCase.sync()
  appCase.setAppCurrent(false)
  appCase.reads[1].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(appCase.visible.value, false)
  assert.equal(appCase.favorite.value, false)

  // Unverified renewal with profile still set -> error without auto-loop or replay.
  const renewed = mount()
  await renewed.sync()
  renewed.reads[0].resolve(receipt(10, 3, false))
  await tick()
  renewed.tap()
  renewed.unverifiedRenewals.value = 1
  await renewed.sync()
  renewed.writes[0].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(renewed.status.value, 'error')
  assert.equal(renewed.favorite.value, false)
  assert.equal(renewed.label.value, '重试')
  assert.equal(renewed.reads.length, 1)
  assert.equal(renewed.writes.length, 1)
  renewed.retry()
  assert.equal(renewed.reads.length, 2)
  assert.equal(renewed.writes.length, 1)
  renewed.reads[1].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(renewed.status.value, 'ready')
  assert.equal(renewed.favorite.value, true)

  // Unverified renewal with profile cleared -> idle hidden.
  const cleared = mount()
  await cleared.sync()
  cleared.reads[0].resolve(receipt(10, 3, true))
  await tick()
  cleared.unverifiedRenewals.value = 1
  cleared.profile.value = null
  await cleared.sync()
  assert.equal(cleared.visible.value, false)
  assert.equal(cleared.status.value, 'idle')
  assert.equal(cleared.favorite.value, false)
  assert.equal(cleared.reads.length, 1)
})

test('hide discards pending results, return always re-reads, and unload shuts down permanently', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].resolve(receipt(10, 3, false))
  await tick()
  p.tap()
  assert.equal(p.writes.length, 1)

  p.hide()
  await p.sync()
  assert.equal(p.visible.value, false)
  assert.equal(p.status.value, 'idle')
  assert.equal(p.favorite.value, false)
  p.writes[0].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(p.favorite.value, false)

  // Return via onShow re-reads.
  p.show()
  await p.sync()
  assert.equal(p.reads.length, 2)
  p.reads[1].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(p.favorite.value, true)

  // Back-to-back hide(); show() before sync() still increments viewEpoch and re-reads.
  p.hide()
  p.show()
  await p.sync()
  assert.equal(p.reads.length, 3)
  p.reads[2].resolve(receipt(10, 3, false))
  await tick()
  assert.equal(p.favorite.value, false)

  // Unload discards in-flight responses and ignores subsequent hooks/taps.
  p.refresh()
  assert.equal(p.reads.length, 4)
  p.unload()
  p.reads[3].resolve(receipt(10, 3, true))
  await tick()
  assert.equal(p.visible.value, false)
  assert.equal(p.favorite.value, false)
  assert.equal(p.status.value, 'idle')
  p.show()
  await p.sync()
  p.tap()
  await p.refresh()
  assert.equal(p.visible.value, false)
  assert.equal(p.reads.length, 4)
  assert.equal(p.writes.length, 1)
})

test('live A/B/C keep booking and favorites separate from preview actions and storage', () => {
  assert.doesNotMatch(favoriteSource, /setStorage|getStorage|removeStorage|localStorage|sessionStorage|mock/)
  assert.match(detailVue, /import \{ useServiceFavorite \} from '\.\/favorite\.js'/)

  const detailLiveScript = sectionBetween(detailVue, '// #ifndef PEIZHEN_PREVIEW', '// #endif')
  assert.doesNotMatch(detailLiveScript, /@\/mock\/|store\/local\.js/)
  assert.match(detailLiveScript, /useServiceFavorite\(\{ item, area \}\)/)
  assert.match(detailLiveScript, /await refreshFavorite\(\)/)

  assert.match(detailVue, /<detail-third[\s\S]*?:favorite="isFavorite"[\s\S]*?:favorite-visible="favoriteVisible"[\s\S]*?:favorite-label="favoriteLabel"[\s\S]*?:favorite-disabled="favoriteDisabled"[\s\S]*?@save="tapFavorite"/)

  const dbuy = sectionBetween(detailVue, '<view class="dbuy">', '</view>\n      <!-- #ifdef PEIZHEN_PREVIEW -->')
  const dbuyPreview = sectionBetween(dbuy, '<!-- #ifdef PEIZHEN_PREVIEW -->', '<!-- #endif -->')
  const dbuyLive = sectionBetween(dbuy, '<!-- #ifndef PEIZHEN_PREVIEW -->', '<!-- #endif -->')
  assert.match(dbuyPreview, /toggleSave\('s:' \+ id\)/)
  assert.match(dbuyPreview, /class="dbtn"/)
  assert.match(dbuyLive, /v-if="favoriteVisible" class="favorite"[\s\S]*?@tap="tapFavorite"[\s\S]*?\{\{ favoriteLabel \}\}/)
  assert.doesNotMatch(dbuyLive, /toggleSave|saved\(|@tap="book"/)
  assert.match(dbuyLive, /class="dbtn"[^>]*@tap="openBooking"/)

  assert.match(detailThirdVue, /favoriteVisible:\s*Boolean,\s*favoriteLabel:\s*String,\s*favoriteDisabled:\s*Boolean/)
  const thirdMeta = sectionBetween(detailThirdVue, '<view class="meta">', '</view>\n      <!-- #ifdef PEIZHEN_PREVIEW -->')
  const thirdMetaPreview = sectionBetween(thirdMeta, '<!-- #ifdef PEIZHEN_PREVIEW -->', '<!-- #endif -->')
  const thirdMetaLive = sectionBetween(thirdMeta, '<!-- #ifndef PEIZHEN_PREVIEW -->', '<!-- #endif -->')
  assert.match(thirdMetaPreview, /emit\('save'\)/)
  assert.match(thirdMetaLive, /v-if="favoriteVisible" class="save"[\s\S]*?@tap="emit\('save'\)"[\s\S]*?favoriteLabel/)
  assert.doesNotMatch(thirdMetaLive, /reserve|book/)
  assert.match(detailThirdVue, /<view class="space" \/>\s*<view class="bottom">[\s\S]*?class="reserve"[^>]*emit\('book'\)/)
  assert.match(detailVue, /:action="bookingAction" :disabled="!canBook" @book="openBooking"/)
  assert.doesNotMatch(detailThirdVue, /@\/mock\/|store\/local\.js/)
})
