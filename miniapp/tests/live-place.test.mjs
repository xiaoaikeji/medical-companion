import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { homeAddress } from '../utils/native.js'

const livePlaceSource = readFileSync(new URL('../pages/booking/live-place.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
  .replace('export function', 'function')
const placeVue = readFileSync(new URL('../pages/booking/place.vue', import.meta.url), 'utf8')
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

const hospitalRow = (id, overrides = {}) => ({
  id,
  name: '协和医院' + id + '院区',
  address: '东单北大街' + id + '号',
  areaId: 7,
  areaName: '东城区',
  ...overrides,
})
const openReply = (areaId, keyword, page, items, hasMore = false) => ({
  areaId,
  keyword,
  page,
  status: 'open',
  hasMore,
  items,
  message: '',
})

function mount(overrides = {}) {
  const reads = [], chosen = [], closed = [], toasts = [], navigateBacks = [], hooks = {}, watchers = []
  let appCurrent = overrides.appCurrent ?? true
  let buyerRole = Object.hasOwn(overrides, 'role') ? overrides.role : { kind: 'user' }
  let editCurrent = overrides.editCurrent ?? true
  let chooseAccepted = overrides.chooseAccepted ?? true
  let addressTask = null
  let editObj = null

  if (overrides.edit !== null) {
    editObj = {
      areaId: overrides.areaId ?? 7,
      city: overrides.city ?? '北京市',
      home: overrides.home ?? false,
      selected: overrides.selected ?? null,
      current: () => editCurrent,
      choose: next => {
        chosen.push({ ...next })
        return chooseAccepted
      },
      ...overrides.edit,
    }
  }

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

  const readHospitals = input => {
    const task = Promise.withResolvers()
    reads.push({ ...task, input: { ...input } })
    return task.promise
  }

  const context = {
    ref,
    shallowRef: ref,
    computed,
    watch,
    onLoad: fn => { hooks.load = fn },
    onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
    onReachBottom: fn => { hooks.reachBottom = fn },
    readHospitals,
    checkAppAccess: overrides.checkAppAccess ?? (() => Promise.resolve()),
    configurationStatus: ref(overrides.configurationStatus ?? 'ready'),
    signedIn: ref(overrides.signedIn ?? true),
    profile: ref(Object.hasOwn(overrides, 'profile') ? overrides.profile : { user_no: 'U1' }),
    unverifiedRenewals: ref(overrides.unverifiedRenewals ?? 0),
    isSessionAppCurrent: () => appCurrent,
    currentBuyerRole: () => buyerRole,
    homeAddress,
    takeBookingPlace: () => editObj,
    closeBookingPlace: target => { closed.push(target) },
    setTimeout,
    clearTimeout,
    uni: {
      chooseAddress: () => {
        if (overrides.chooseAddress) return overrides.chooseAddress()
        addressTask = Promise.withResolvers()
        return addressTask.promise
      },
      navigateBack: () => { navigateBacks.push(true) },
      showToast: payload => toasts.push(payload),
    },
  }

  const api = runInNewContext(livePlaceSource + '\nuseLiveBookingPlace({ debounceMs: 0 })', context)
  if (overrides.load !== false) hooks.load(overrides.query ?? { token: 'ok' })
  return {
    ...context,
    ...api,
    ...hooks,
    flush,
    sync,
    reads,
    chosen,
    closed,
    toasts,
    navigateBacks,
    editObj,
    getAddressTask: () => addressTask,
    setAppCurrent(v) { appCurrent = v },
    setRole(v) { buyerRole = v },
    setEditCurrent(v) { editCurrent = v },
    setChooseAccepted(v) { chooseAccepted = v },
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

test('invalid or replayed takeBookingPlace returns null and never reads or closes null', async () => {
  const p = mount({ edit: null })
  await p.sync()
  assert.equal(p.valid.value, false)
  assert.equal(p.reads.length, 0)
  assert.equal(p.chooseHospital(hospitalRow(1)), false)
  assert.equal(p.chooseManual(), false)
  await p.chooseHome()
  p.unload()
  assert.equal(p.closed.length, 0)

  const stale = mount({ editCurrent: false })
  await stale.sync()
  assert.equal(stale.valid.value, false)
  assert.equal(stale.reads.length, 0)
  stale.unload()
  assert.equal(stale.closed.length, 1)
  assert.equal(stale.closed[0], stale.editObj)
})

test('page onShow refresh suspends the selection, resumes the same visit and discards a changed identity', async () => {
  for (const sameUser of [true, false]) {
    const gate = Promise.withResolvers()
    const p = mount({ checkAppAccess: () => gate.promise })
    p.configurationStatus.value = 'loading'
    p.setRole(null)
    p.setEditCurrent(false)
    p.show()
    await p.sync()
    assert.equal(p.checking.value, true)
    assert.equal(p.reads.length, 0)
    assert.equal(p.chooseManual(), false)
    if (sameUser) p.setEditCurrent(true)
    p.configurationStatus.value = 'ready'
    p.flush()
    gate.resolve()
    await p.sync()
    assert.equal(p.valid.value, sameUser)
    assert.equal(p.reads.length, sameUser ? 1 : 0)
    if (sameUser) {
      p.reads[0].resolve(openReply(7, '', 1, [hospitalRow(2)]))
      await p.sync()
      assert.equal(p.chooseHospital(hospitalRow(2)), true)
    }
  }
})

test('hospital search, pagination, stale discard, row validation and clean selection', async () => {
  const p = mount({ selected: { hospital_id: 2, hospital_name: null, address: null, label: '协和医院2院区' } })
  await p.sync()
  assert.equal(p.valid.value, true)
  assert.equal(p.selectedHospitalId.value, 2)
  assert.equal(p.reads.length, 1)
  assert.deepEqual({ ...p.reads[0].input }, { areaId: 7, keyword: '', page: 1 })

  const first = hospitalRow(1)
  const second = hospitalRow(2)
  p.reads[0].resolve(openReply(7, '', 1, [first, second], true))
  await p.sync()
  assert.equal(p.listStatus.value, 'open')
  assert.equal(p.hasMore.value, true)

  // Pagination & retry on failure without auto-spam.
  p.reachBottom()
  p.reachBottom()
  assert.equal(p.reads.length, 2)
  assert.deepEqual({ ...p.reads[1].input }, { areaId: 7, keyword: '', page: 2 })
  p.reads[1].reject(new Error('offline'))
  await p.sync()
  assert.equal(p.moreError.value, '更多院区加载失败')
  assert.equal(p.items.value.length, 2)
  p.reachBottom()
  assert.equal(p.reads.length, 2)
  p.retryMore()
  p.reads[2].resolve(openReply(7, '', 2, [second, hospitalRow(3)], false))
  await p.sync()
  assert.deepEqual(Array.from(p.items.value, row => row.id), [1, 2, 3])
  assert.equal(p.hasMore.value, false)

  // Search discards stale prior response.
  p.search.value = '协和'
  await p.sync()
  assert.equal(p.reads.length, 4)
  p.search.value = '天坛'
  await p.sync()
  assert.equal(p.reads.length, 5)
  p.reads[3].resolve(openReply(7, '协和', 1, [first]))
  await p.sync()
  assert.equal(p.listStatus.value, 'loading')
  assert.equal(p.items.value.length, 0)
  const tiantan = hospitalRow(9, { name: '天坛医院' })
  p.reads[4].resolve(openReply(7, '天坛', 1, [tiantan]))
  await p.sync()
  assert.deepEqual(Array.from(p.items.value, row => row.id), [9])

  // Forged / mismatched row rejected.
  assert.equal(p.chooseHospital({ ...tiantan, name: '冒充医院' }), false)
  assert.equal(p.chooseHospital({ ...tiantan, areaId: 99 }), false)
  assert.equal(p.chooseHospital(hospitalRow(100)), false)
  assert.equal(p.chosen.length, 0)

  // Valid row calls edit.choose once with no extra navigateBack or prefix.
  assert.equal(p.chooseHospital(tiantan), true)
  assert.equal(p.chooseHospital(tiantan), false)
  assert.equal(p.navigateBacks.length, 0)
  assert.deepEqual(p.chosen, [{ hospital_id: 9, hospital_name: null, address: null, label: '天坛医院' }])
})

test('a failed request retries cleanly and genuine empty allows a 100-character manual hospital', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].reject(new Error('offline'))
  await p.sync()
  assert.equal(p.listStatus.value, 'error')
  assert.equal(p.canManualHospital.value, false)

  p.retry()
  p.reads[1].resolve({ areaId: 7, keyword: '', page: 1, status: 'empty', hasMore: false, items: [], message: '' })
  await p.sync()
  assert.equal(p.listStatus.value, 'empty')
  assert.equal(p.canManualHospital.value, true)

  p.value.value = '医'.repeat(101)
  assert.equal(p.chooseManual(), false)
  assert.equal(p.toasts.length, 1)

  p.value.value = '  ' + '医'.repeat(100) + '  '
  assert.equal(p.chooseManual(), true)
  assert.deepEqual(p.chosen, [{
    hospital_id: null,
    hospital_name: '医'.repeat(100),
    address: null,
    label: '医'.repeat(100),
  }])
})

test('home mode supports 500-char manual address and same-city native chooseAddress without names/phones or hide loss', async () => {
  const p = mount({ home: true, city: '北京市', selected: { hospital_id: null, hospital_name: null, address: '北京市海淀区旧地址', label: '北京市海淀区旧地址' } })
  await p.sync()
  assert.equal(p.reads.length, 0)
  assert.equal(p.value.value, '北京市海淀区旧地址')

  // Reject > 500 chars.
  p.value.value = '路'.repeat(501)
  assert.equal(p.chooseManual(), false)
  assert.equal(p.toasts.length, 1)

  // Cancel preserves original text.
  const cancelled = p.chooseHome()
  p.hide()
  p.show()
  p.getAddressTask().reject(new Error('cancel'))
  await cancelled
  assert.equal(p.valid.value, true)
  assert.equal(p.value.value, '路'.repeat(501))
  assert.match(p.message.value, /未取得微信地址/)

  // Cross-city address rejected without mutating city or existing value.
  const otherCity = p.chooseHome()
  p.getAddressTask().resolve({
    userName: '张三',
    telNumber: '13800138000',
    cityName: '上海市',
    countyName: '浦东新区',
    detailInfo: '世纪大道1号',
  })
  await otherCity
  assert.equal(p.city.value, '北京市')
  assert.equal(p.value.value, '路'.repeat(501))
  assert.match(p.message.value, /暂未开通/)

  // Same-city address keeps city label without synthetic ' · ', drops userName/telNumber, survives hide/show.
  const sameCity = p.chooseHome()
  p.hide()
  p.show()
  p.getAddressTask().resolve({
    userName: '李四',
    telNumber: '13900139000',
    cityName: '北京市',
    countyName: '朝阳区',
    detailInfo: '建国路88号',
  })
  await sameCity
  assert.equal(p.message.value, '')
  assert.equal(p.value.value, '北京市 朝阳区 建国路88号')
  assert.ok(!p.value.value.includes('李四'))
  assert.ok(!p.value.value.includes('13900139000'))
  assert.ok(!p.value.value.includes(' · '))

  assert.equal(p.chooseManual(), true)
  assert.deepEqual(p.chosen, [{
    hospital_id: null,
    hospital_name: null,
    address: '北京市 朝阳区 建国路88号',
    label: '北京市 朝阳区 建国路88号',
  }])
})

test('医院列表关闭时保留客服提示，只允许手填名称，不复用旧院区编号', async () => {
  const p = mount({ selected: { hospital_id: 4, label: '协和医院4院区' } })
  await p.sync()
  p.reads[0].resolve({ areaId: 7, keyword: '', page: 1, status: 'closed', hasMore: false, items: [], message: '医院列表暂未开启，请联系客服核实' })
  await p.sync()
  assert.equal(p.listStatus.value, 'closed')
  assert.equal(p.statusMessage.value, '医院列表暂未开启，请联系客服核实')
  assert.equal(p.chooseHospital(hospitalRow(4)), false)
  assert.equal(p.canManualHospital.value, true)
  p.value.value = '北京协和医院东院'
  assert.equal(p.chooseManual(), true)
  assert.deepEqual(p.chosen, [{ hospital_id: null, hospital_name: '北京协和医院东院', address: null, label: '北京协和医院东院' }])
})

test('invalidation clears state and discards in-flight hospital and address results', async () => {
  for (const mutate of [
    m => { m.setEditCurrent(false); m.flush() },
    m => { m.signedIn.value = false },
    m => { m.configurationStatus.value = 'disabled' },
    m => { m.setAppCurrent(false); m.flush() },
    m => { m.unverifiedRenewals.value = 1 },
  ]) {
    const m = mount()
    await m.sync()
    m.value.value = '手填内容'
    mutate(m)
    await m.sync()
    m.reads[0].resolve(openReply(7, '', 1, [hospitalRow(1)]))
    await m.sync()
    assert.equal(m.valid.value, false)
    assert.equal(m.value.value, '')
    assert.equal(m.search.value, '')
    assert.equal(m.items.value.length, 0)
    assert.equal(m.chooseManual(), false)
  }

  // In-flight chooseAddress discarded when invalidated before resolution.
  const h = mount({ home: true, city: '北京市' })
  await h.sync()
  const pending = h.chooseHome()
  h.setEditCurrent(false)
  h.hide()
  h.getAddressTask().resolve({
    userName: '王五',
    telNumber: '13700137000',
    cityName: '北京市',
    countyName: '西城区',
    detailInfo: '复兴门外大街1号',
  })
  await pending
  assert.equal(h.valid.value, false)
  assert.equal(h.value.value, '')

  // Rejected edit.choose when invalidated clears state immediately.
  const rej = mount({ home: true, city: '北京市', chooseAccepted: false })
  await rej.sync()
  rej.value.value = '北京市西城区1号'
  rej.setEditCurrent(false)
  assert.equal(rej.chooseManual(), false)
  assert.equal(rej.valid.value, false)
  assert.equal(rej.value.value, '')
  rej.unload()
  assert.equal(rej.closed.length, 1)
})

test('source wiring keeps live clean without mocks, storage, logs, cross-city picker or preview changes', () => {
  assert.doesNotMatch(livePlaceSource, /@\/mock\/|store\/local\.js|store\/booking\.js|store\/catalog\.js|setStorage|getStorage|console\.|navigateBack|userName|telNumber/)
  const liveBlocks = collectBlocks(placeVue, '#ifndef PEIZHEN_PREVIEW', '#endif')
  assert.equal(liveBlocks.length, 2)
  assert.match(liveBlocks[0], /from '\.\/live-place\.js'/)
  assert.doesNotMatch(liveBlocks[0], /@\/mock\/|store\/local\.js|store\/booking\.js|store\/catalog\.js/)
  assert.doesNotMatch(liveBlocks[1], /<picker|切换服务地区|确认切换|city \+ ' · '/)
  assert.match(liveBlocks[1], /maxlength="500"/)
  assert.match(liveBlocks[1], /maxlength="100"/)
  assert.match(liveBlocks[1], /chooseHospital/)
  assert.match(liveBlocks[1], /chooseManual/)
  assert.match(liveBlocks[1], /chooseHome/)

  const previewBlocks = collectBlocks(placeVue, '#ifdef PEIZHEN_PREVIEW', '#endif')
  assert.equal(previewBlocks.length, 2)
  assert.ok(previewBlocks[0].includes("from '@/mock/booking.js'"))
  assert.ok(previewBlocks[1].includes('<picker :range="regions"'))
  assert.ok(previewBlocks[1].includes('切换服务地区'))
})
