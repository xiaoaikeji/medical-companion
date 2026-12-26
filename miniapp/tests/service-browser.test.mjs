import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { latestRequest, formatMinutes } from '../utils/catalog.js'
import { money } from '../utils/format.js'

const source = readFileSync(new URL('../pages/service/browser.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace('export function', 'function')
const tick = () => new Promise(resolve => setImmediate(resolve))
const ref = value => ({ value })
const area = id => ({ id, areas: [{ id, path: '地区' + id }] })
const categories = [{ id: 5, onHomepage: false }, { id: 7, onHomepage: true }]
const item = (id, home = false) => ({
  id, onHomepage: home, recommend: !home, priceCents: 29801, originalPriceCents: 32800,
  durationMinutes: 240, advanceMinutes: 90,
})
const result = (items, page = 1, hasMore = false) => ({ items, page, hasMore, categories, maxDays: 7 })

// Drive the page hooks and resolve individual reads out of order, without a live session.
function mount(view, options = {}) {
  const pending = [], events = [], hooks = {}, watchers = []
  const watch = (source, callback) => {
    const many = Array.isArray(source)
    const read = () => many ? source.map(s => s.value) : [source.value]
    let previous = read(), invalidate
    watchers.push(() => {
      const next = read()
      if (next.every((value, index) => previous[index] === value)) return
      invalidate?.()
      const old = previous
      previous = next
      callback(many ? next : next[0], old, fn => { invalidate = fn })
    })
  }
  async function sync() {
    watchers.forEach(fn => fn())
    await tick()
    watchers.forEach(fn => fn())
  }
  const read = params => {
    const task = Promise.withResolvers()
    pending.push({ ...task, ...params })
    return task.promise
  }
  const context = {
    latestRequest, formatMinutes, money, ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    watch, nextTick: () => Promise.resolve(), readService: read, readServices: read,
    onShow: fn => { hooks.show = fn }, onLoad: fn => { hooks.load = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
    configurationStatus: ref('ready'), firstAppearance: ref(true), serviceAreas: ref(area(3)),
    signedIn: ref(false), sessionEndReason: ref(''), savingArea: ref(false), confirmBrowsing: ref(false), areaError: ref(''),
    refreshServiceAreas: async () => { events.push('areas') },
    uni: { pageScrollTo() {}, navigateTo: ({ url }) => events.push(url), switchTab: ({ url }) => events.push(url) },
  }
  const page = runInNewContext(source + '\nuseServiceBrowser("' + view + '")', context)
  hooks.load(options)
  hooks.show()
  return { ...context, ...page, ...hooks, sync, pending, events, ids: () => Array.from(page.cards.value, row => row.id) }
}

test('首页按各自的首页标记展示分类和项目，保留顺序，第二页也能进详情', async () => {
  const p = mount('home')
  await p.sync()
  p.pending[0].resolve(result([item(1), item(2, true)], 1, true))
  await tick()
  assert.equal(p.pending[1].page, 2)
  p.pending[1].resolve(result([item(2, true), item(4, true)], 2))
  await tick()
  assert.deepEqual(p.ids(), [2, 4])
  assert.deepEqual(Array.from(p.categories.value, c => c.id), [7])
  p.select(5)
  p.openService(1)
  p.select(7)
  p.select(null)
  p.openService(4)
  assert.deepEqual(p.events, ['areas', '/pages/service/index?categoryId=7', '/pages/service/index', '/pages/service/detail?id=4'])
})

test('二页只发一次，跨分类旧成功和旧失败无效，失败可续读，不重列同项目', async () => {
  const p = mount('list')
  await p.sync()
  p.pending[0].resolve(result([item(1)], 1, true))
  await tick()
  p.nextPage()
  p.nextPage()
  p.select(5)
  p.select(7)
  assert.deepEqual(p.pending.map(r => [r.categoryId, r.page]), [[null, 1], [null, 2], [5, 1], [7, 1]])
  p.pending[3].resolve(result([item(4)], 1, true))
  p.pending[2].reject({ code: 'category_unavailable' })
  p.pending[1].resolve(result([item(2)], 2))
  await tick()
  assert.deepEqual(p.ids(), [4])
  assert.equal(p.status.value, null)
  p.nextPage()
  p.pending[4].reject(Error('offline'))
  await tick()
  assert.deepEqual(p.ids(), [4])
  p.nextPage()
  assert.equal(p.pending.length, 5)
  p.retry()
  assert.equal(p.pending[5].page, 2)
  p.pending[5].resolve(result([item(4), item(6)], 2))
  await tick()
  assert.deepEqual(p.ids(), [4, 6])
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  assert.equal(p.pending[6].categoryId, 7)
  p.pending[6].resolve(result([item(9)], 1, true))
  await tick()
  p.pending[7].resolve(result([item(10)], 2))
  await tick()
  assert.deepEqual(p.ids(), [9, 10])
})

test('过期切换期间不查匿名目录，主动继续后才读取，切城后旧项目不能打开', async () => {
  const p = mount('home')
  p.signedIn.value = true
  await p.sync()
  p.signedIn.value = false
  const settling = p.sync()
  p.confirmBrowsing.value = true
  p.serviceAreas.value = null
  p.areaError.value = '登录已过期'
  await settling
  assert.deepEqual(p.events, ['areas'])
  assert.equal(p.pending.length, 1)
  p.confirmBrowsing.value = false
  p.areaError.value = ''
  p.serviceAreas.value = area(3)
  await p.sync()
  p.serviceAreas.value = area(8)
  await p.sync()
  p.pending[0].resolve(result([item(1, true)], 1, true))
  p.pending[1].resolve(result([item(2, true)]))
  p.pending[2].resolve(result([item(3, true)]))
  await tick()
  p.openService(2)
  assert.deepEqual(p.ids(), [3])
  assert.deepEqual(p.pending.map(r => r.areaId), [3, 3, 8])
  assert.deepEqual(p.events, ['areas'])
})

test('详情按分、预计时长和项目原值展示，停售、失效或卸载后不留旧值', async () => {
  const p = mount('detail', { id: '8' })
  await p.sync()
  assert.equal(p.pending[0].id, 8)
  p.pending[0].resolve({ item: item(8), maxDays: null })
  await tick()
  const { price, original, duration, advance } = p.item.value
  assert.deepEqual([price, original, duration, advance], ['298.01', '328', '预计4小时', '至少提前1小时30分钟预约'])
  assert.equal(p.maxDays.value, null)
  p.serviceAreas.value = area(9)
  await p.sync()
  assert.equal(p.item.value, null)
  p.pending[1].reject({ code: 'service_unavailable' })
  await tick()
  assert.match(p.status.value.title, /暂不可用/)
  p.serviceAreas.value = area(10)
  await p.sync()
  p.unload()
  p.pending[2].resolve({ item: item(8), maxDays: 7 })
  await p.sync()
  assert.equal(p.item.value, null)
})

test('未选地区和非法详情不请求，失效分类可回全部，空结果和失败分开', async () => {
  const detail = mount('detail', { id: '2.5' })
  await detail.sync()
  assert.equal(detail.pending.length, 0)
  const invalid = mount('list', { categoryId: 'abc' })
  await invalid.sync()
  assert.equal(invalid.pending.length, 0)
  invalid.retry()
  assert.equal(invalid.pending[0].categoryId, null)
  const p = mount('list', { categoryId: '5' })
  p.serviceAreas.value = { id: null, areas: [] }
  await p.sync()
  assert.equal(p.pending.length, 0)
  p.serviceAreas.value = area(7)
  await p.sync()
  p.pending[0].reject({ code: 'category_unavailable' })
  await tick()
  p.retry()
  assert.equal(p.pending[1].categoryId, null)
  p.pending[1].resolve(result([]))
  await tick()
  assert.match(p.status.value.title, /暂无服务/)
  assert.equal(p.status.value.action, undefined)
  p.configurationStatus.value = 'disabled'
  await p.sync()
  assert.equal(p.area.value, undefined)
})
