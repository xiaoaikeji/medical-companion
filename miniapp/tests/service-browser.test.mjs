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
  id, categoryId: 7, onHomepage: home, recommend: !home, priceCents: 29801, originalPriceCents: 32800,
  durationMinutes: 240, advanceMinutes: 90,
})
const result = (items, page = 1, hasMore = false) => ({ items, page, hasMore, categories, maxDays: 7 })

// Drive the page hooks and resolve individual reads out of order, without a live session.
function mount(view, options = {}, appearance = 'A') {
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
  const choices = [], views = []
  const context = {
    views, createDetailView: () => (...args) => () => views.push(args),
    choices, chooseServiceArea: (source, id) => choices.push([source, id]),
    latestRequest, formatMinutes, money, ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    watch, nextTick: () => Promise.resolve(), readService: read, readServices: read,
    onShow: fn => { hooks.show = fn }, onLoad: fn => { hooks.load = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
    configurationStatus: ref('ready'), firstAppearance: ref(appearance === 'A'), secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'), serviceAreas: ref(area(3)),
    signedIn: ref(false), sessionEndReason: ref(''), savingArea: ref(false), confirmBrowsing: ref(false), areaError: ref(''),
    refreshServiceAreas: async () => { events.push('areas') },
    uni: { pageScrollTo() {}, navigateTo: ({ url }) => events.push(url), switchTab: ({ url }) => events.push(url) },
  }
  const page = runInNewContext(source + '\nuseServiceBrowser("' + view + '")', context)
  hooks.load(options)
  hooks.show()
  return { ...context, ...page, ...hooks, sync, pending, events, ids: () => Array.from(page.cards.value, row => row.id) }
}

const sharedSetup = { banner: { serviceId: 17 }, shortcuts: [
  { icon: 'family', target: 5 }, { icon: 'clock', target: 21 }, { icon: 'agency', target: 7 },
] }
test('相同配置在三种外观中始终跳转到相同对象，旧入口不复活', async () => {
  for (const theme of ['A', 'B', 'C']) {
    for (const [index, url] of ['/pages/people/shared', '/pages/service/detail?id=21', '/pages/service/index?categoryId=7'].entries()) {
      const p = mount('home', {}, theme)
      await p.sync()
      p.pending[0].resolve({ ...result([item(1, true)]), home: sharedSetup })
      await tick()
      assert.equal(p.banner.value.serviceId, 17)
      const entry = p.shortcuts.value[index]
      p.openShortcut({ ...entry, target: 22 })
      p.openShortcut({ ...entry })
      p.openShortcut(entry)
      assert.deepEqual(p.events, ['areas', url])
    }
    const p = mount('home', {}, theme)
    await p.sync()
    p.pending[0].resolve({ ...result([]), home: { banner: null, shortcuts: [] }, shortcuts: [{ icon: 'family', category: 5 }],
      secondShortcuts: [{ icon: 'clock', target: 2 }], banner: { serviceId: 1 }, secondBanner: { serviceId: 2 } })
    await tick()
    assert.equal(p.banner.value, null)
    assert.equal(p.shortcuts.value.length, 0)
    p.openCompanion()
    assert.deepEqual(p.events, ['areas'])
  }
})

test('长者陪伴按实际地区重新读绑定，忽略来路编号、过期回复和无关服务', async () => {
  const p = mount('companion', { categoryId: '7' }, 'C')
  await p.sync()
  assert.equal(p.pending[0].categoryId, null)
  p.pending[0].resolve({ ...result([item(11)]), home: sharedSetup })
  await tick()
  assert.equal(p.pending[1].categoryId, 5)
  assert.deepEqual(p.ids(), [])
  p.pending[1].resolve(result([{ ...item(12), categoryId: 5 }], 1, true))
  await tick()
  assert.deepEqual(p.ids(), [12])
  assert.equal(p.directory.value.tabs.length, 0)
  p.openService(11)
  p.nextPage()
  assert.equal(p.pending[2].categoryId, 5)
  assert.equal(p.pending[2].page, 2)
  p.serviceAreas.value = area(9)
  await p.sync()
  p.pending[2].resolve(result([{ ...item(13), categoryId: 5 }], 2))
  assert.equal(p.pending[3].categoryId, null)
  p.pending[3].resolve(result([item(14)]))
  await tick()
  assert.deepEqual(p.ids(), [])
  assert.equal(p.status.value.kind, 'empty')
  p.openService(12)
  assert.deepEqual(p.events, ['areas'])
  p.retry()
  p.pending[4].resolve({ ...result([]), home: sharedSetup })
  await tick()
  p.pending[5].resolve(result([{ ...item(16), categoryId: 5 }]))
  await tick()
  p.openService(16)
  assert.equal(p.events.at(-1), '/pages/service/detail?id=16')
})

test('C 首页跨页汇总首页项目，忽略 A/B 绑定，价格页带当前一级分类且不可连跳', async () => {
  const p = mount('home', {}, 'C')
  await p.sync()
  const other = { ...item(8, true), categoryId: 5 }
  p.pending[0].resolve({ ...result([item(4)], 1, true), banner: { serviceId: 4 }, secondBanner: { serviceId: 4 },
    shortcuts: [{ icon: 'care', category: 5 }], secondShortcuts: [{ icon: 'clock', target: 4 }] })
  await tick()
  p.pending[1].resolve(result([item(7, true), other], 2))
  await tick()
  assert.deepEqual(p.ids(), [7, 8])
  assert.equal(p.banner.value, null)
  assert.equal(p.shortcuts.value.length, 0)
  p.select(7)
  assert.deepEqual(p.ids(), [7])
  p.openDirectory()
  p.openDirectory()
  assert.deepEqual(p.events, ['areas', '/pages/service/index?categoryId=7'])
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.pending[2].resolve({ ...result([item(6)]), categories: [categories[0]] })
  await tick()
  assert.match(p.status.value.title, /服务价格/)
  p.openDirectory()
  assert.equal(p.events.at(-1), '/pages/service/index')
})

test('C 价格读整本目录，分类只调顺序，后页失败重试前不展示半份数据', async () => {
  const p = mount('list', { categoryId: '7' }, 'C')
  await p.sync()
  assert.equal(p.pending[0].categoryId, null)
  p.pending[0].resolve(result([item(1)], 1, true))
  await tick()
  assert.equal(p.priceGroups.value.length, 0)
  p.pending[1].reject(Error('offline'))
  await tick()
  assert.equal(p.status.value.action, '重新加载')
  assert.equal(p.priceGroups.value.length, 0)
  p.openService(1)
  assert.deepEqual(p.events, [])
  p.retry()
  assert.equal(p.pending[2].page, 2)
  assert.equal(p.pending[2].categoryId, null)
  p.pending[2].resolve(result([{ ...item(2), categoryId: 5 }, { ...item(1), priceCents: 9800 }], 2))
  await tick()
  assert.equal(p.category.value, 7)
  assert.deepEqual(Array.from(p.priceGroups.value, g => Array.from(g.items, row => row.id)), [[2], [1]])
  assert.equal(p.priceGroups.value[1].items[0].price, '98')
  p.select(5)
  assert.equal(p.category.value, 5)
  assert.equal(p.pending.length, 3)
  p.openService(2)
  assert.deepEqual(p.events, ['/pages/service/detail?id=2'])
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.pending[3].resolve(result([item(3)]))
  await tick()
  assert.deepEqual(p.ids(), [3])
  assert.equal(p.category.value, 5)
  p.openService(2)
  assert.equal(p.events.length, 1)
})

test('C 同名区县依 ID 确认，切城、换号、停用后连读旧响应和旧滚轮确认均无效', async () => {
  const p = mount('list', {}, 'C')
  const areas = [21, 26].map(id => ({ id, name: '城区', path: id + ' / 城区' }))
  p.serviceAreas.value = { id: 21, areas, canSwitch: true }
  await p.sync()
  p.pending[0].resolve(result([item(21)], 1, true))
  await tick()
  p.openAreas()
  p.selectArea(26)
  assert.equal(p.choices[0][1], 26)
  p.openAreas()
  p.serviceAreas.value = { id: 26, areas, canSwitch: true }
  await p.sync()
  p.selectArea(21)
  assert.equal(p.choices.length, 1)
  p.pending[1].resolve(result([item(22)], 2))
  p.pending[2].resolve(result([item(26)]))
  await tick()
  assert.deepEqual(p.ids(), [26])
  p.signedIn.value = true
  p.serviceAreas.value = area(77)
  await p.sync()
  p.sessionEndReason.value = 'account_changed'
  await p.sync()
  p.pending.at(-1).resolve(result([item(77)]))
  await tick()
  assert.deepEqual(p.ids(), [])
  p.configurationStatus.value = 'disabled'
  await p.sync()
  assert.equal(p.location.value.areas.length, 0)
})

test('C 零地区、未选、确认游客和停售不展示无来源项目', async () => {
  const p = mount('home', {}, 'C')
  p.serviceAreas.value = { id: null, areas: [], message: '本地尚未开放' }
  await p.sync()
  assert.equal(p.status.value.title, '本地尚未开放')
  p.serviceAreas.value = { id: null, areas: area(7).areas, canSwitch: true, needsSelection: true }
  await p.sync()
  p.openDirectory()
  assert.equal(p.location.value.panel, p.serviceAreas.value)
  p.closeAreas()
  p.confirmBrowsing.value = true
  p.areaError.value = '请确认'
  assert.equal(p.status.value.action, '游客浏览')
  assert.equal(p.pending.length, 0)
  p.openFeedback()
  assert.equal(p.events.at(-1), '/pages/ucenter/feedback')
  const d = mount('detail', { id: '12' }, 'C')
  await d.sync()
  d.pending[0].reject({ code: 'service_unavailable' })
  await tick()
  assert.equal(d.status.value.kind, 'empty')
  assert.equal(d.item.value, null)
  d.retry()
  assert.equal(d.events.at(-1), '/pages/index/index')
})

test('B 不受首页分类和分页限制，停权与切城后旧点击或迟到响应均无效', async () => {
  const banner = { serviceId: 31, lines: ['一', '二'] }
  const entry = { icon: 'clock', target: 22 }
  const care = { icon: 'care', target: 5 }
  const page = { ...result([item(1, true)], 1, true), secondBanner: banner, secondShortcuts: [entry, care] }
  const p = mount('home', {}, 'B')
  await p.sync()
  p.pending[0].resolve(page)
  await tick()
  p.pending[1].resolve(result([item(31)], 2))
  await tick()
  assert.deepEqual(Array.from(p.shortcuts.value, row => row.name), ['半天陪诊', '护理服务'])
  p.openShortcut({ ...entry, target: 31 })
  p.openBanner(31)
  p.openBanner(31)
  assert.deepEqual(p.events, ['areas', '/pages/service/detail?id=31'])
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.pending[2].resolve(page)
  await tick()
  p.openShortcut(entry)
  p.openShortcut(entry)
  assert.equal(p.events.at(-1), '/pages/service/index?entry=clock&target=22')
  p.pending[3].reject({ statusCode: 403 })
  await tick()
  assert.equal(p.banner.value, null)
  assert.equal(p.shortcuts.value.length, 0)
  p.serviceAreas.value = area(6)
  await p.sync()
  p.serviceAreas.value = area(8)
  await p.sync()
  p.pending[4].resolve(page)
  p.pending[5].resolve(result([item(3, true)]))
  await tick()
  assert.equal(p.banner.value, null)
  assert.deepEqual(p.ids(), [3])
  assert.equal(p.shortcuts.value.length, 0)
})

test('B 半天入口经首笔复核后只读该项目，返回时撤销绑定则展示全部目录', async () => {
  const p = mount('list', { entry: 'clock', target: '22' }, 'B')
  await p.sync()
  const first = { ...result([item(1)]), secondShortcuts: [{ icon: 'clock', target: 22 }] }
  p.pending[0].resolve(first)
  await tick()
  assert.equal(p.focus.value.title, '半天陪诊')
  assert.equal(p.pending[1].id, 22)
  p.pending[1].resolve({ item: item(22), maxDays: 9 })
  await tick()
  assert.deepEqual(p.ids(), [22])
  p.openService(1)
  p.openService(22)
  assert.deepEqual(p.events, ['/pages/service/detail?id=22'])
  p.hide()
  await p.sync()
  assert.equal(p.focus.value, null)
  p.show()
  await p.sync()
  p.pending[2].resolve({ ...first, secondShortcuts: [{ icon: 'clock', target: 99 }] })
  await tick()
  assert.equal(p.focus.value, null)
  assert.equal(p.pending.length, 3)
  assert.deepEqual(p.ids(), [1])
})

test('B 单项读取失败重试也要重验入口，失效后不再查询旧项目', async () => {
  const p = mount('list', { entry: 'clock', target: '22' }, 'B')
  await p.sync()
  p.pending[0].resolve({ ...result([item(1)]), secondShortcuts: [{ icon: 'clock', target: 22 }] })
  await tick()
  p.pending[1].reject(Error('offline'))
  await tick()
  assert.equal(p.status.value.action, '重新加载')
  p.retry()
  assert.equal(p.pending[2].page, 1)
  p.pending[2].resolve(result([item(11)]))
  await tick()
  assert.deepEqual(p.ids(), [11])
  assert.equal(p.focus.value, null)
  assert.equal(p.pending.length, 3)
})

test('B 切城重新核对绑定，旧项目迟到丢弃，停售后能回全部', async () => {
  const p = mount('list', { entry: 'clock', target: '22' }, 'B')
  const first = { ...result([item(1)]), secondShortcuts: [{ icon: 'clock', target: 22 }] }
  await p.sync()
  p.pending[0].resolve(first)
  await tick()
  p.serviceAreas.value = area(8)
  await p.sync()
  p.pending[1].resolve({ item: item(22) })
  p.pending[2].resolve(first)
  await tick()
  assert.deepEqual(p.ids(), [])
  assert.equal(p.pending[3].areaId, 8)
  p.pending[3].reject({ code: 'service_unavailable' })
  await tick()
  assert.equal(p.status.value.action, '全部服务')
  p.retry()
  assert.equal(p.pending[4].categoryId, null)
  p.pending[4].resolve(first)
  await tick()
  assert.equal(p.focus.value, null)
  assert.deepEqual(p.ids(), [1])
})

test('B 代办和护理按明确一级分类读取，分页后看全部时丢弃旧响应，伪造目标不起效', async () => {
  for (const icon of ['agency', 'care']) {
    const p = mount('list', { entry: icon, target: '5' }, 'B')
    const first = { ...result([item(1)]), secondShortcuts: [{ icon, target: 5 }] }
    await p.sync()
    p.pending[0].resolve(first)
    await tick()
    assert.equal(p.pending[1].categoryId, 5)
    assert.equal(p.focus.value.title, icon === 'agency' ? '代办服务' : '护理服务')
    p.pending[1].resolve(result([item(2)], 1, true))
    await tick()
    p.nextPage()
    assert.equal(p.pending[2].categoryId, 5)
    p.select(null)
    p.pending[3].resolve(first)
    p.pending[2].resolve(result([item(3)], 2))
    await tick()
    assert.equal(p.focus.value, null)
    assert.deepEqual(p.ids(), [1])
    const q = mount('list', { entry: icon, target: '7' }, 'B')
    await q.sync()
    q.pending[0].resolve(first)
    await tick()
    assert.equal(q.pending.length, 1)
    assert.equal(q.focus.value, null)
  }
})

test('B 用真实首页标记和价格，忽略 A 运营目标，切城、停用、返回都重查', async () => {
  const p = mount('home', {}, 'B')
  await p.sync()
  p.serviceAreas.value = area(8)
  await p.sync()
  p.pending[0].resolve(result([item(1, true)]))
  p.pending[1].resolve({ ...result([item(3, true), item(4)]), banner: { serviceId: 3 }, shortcuts: [{ icon: 'care', category: 7 }] })
  await tick()
  assert.deepEqual(p.ids(), [3])
  assert.equal(p.banner.value, null)
  assert.equal(p.shortcuts.value.length, 0)
  assert.equal(p.cards.value[0].price, '298.01')
  p.openService(3)
  p.openService(3)
  assert.deepEqual(p.events, ['areas', '/pages/service/detail?id=3'])
  p.hide()
  await p.sync()
  assert.deepEqual(p.ids(), [])
  p.show()
  await p.sync()
  p.configurationStatus.value = 'disabled'
  await p.sync()
  p.pending[2].resolve(result([item(5, true)]))
  await tick()
  assert.deepEqual(p.ids(), [])
  p.configurationStatus.value = 'ready'
  await p.sync()
  p.pending[3].resolve(result([item(6, true)]))
  await tick()
  assert.deepEqual(p.ids(), [6])
})

test('B 地区未选可打开原选择层，失败可重试，目录切类和详情停售能正常回退', async () => {
  const p = mount('home', {}, 'B')
  p.serviceAreas.value = { id: null, canSwitch: true, needsSelection: true, areas: area(5).areas }
  await p.sync()
  assert.equal(p.status.value.action, '选择地区')
  p.retry()
  assert.equal(p.location.value.panel, p.serviceAreas.value)
  p.selectArea(5)
  assert.equal(p.choices[0][1], 5)
  p.areaError.value = '请求失败'
  p.serviceAreas.value = null
  await p.sync()
  await p.retry()
  assert.deepEqual(p.events, ['areas', 'areas'])
  const list = mount('list', {}, 'B')
  await list.sync()
  list.pending[0].resolve(result([item(3)]))
  await tick()
  list.select(7)
  assert.equal(list.pending[1].categoryId, 7)
  list.pending[1].reject(Error('offline'))
  await tick()
  list.retry()
  list.pending[2].resolve(result([item(4)]))
  await tick()
  assert.deepEqual(list.ids(), [4])
  const d = mount('detail', { id: '4' }, 'B')
  await d.sync()
  d.pending[0].reject({ code: 'service_unavailable' })
  await tick()
  assert.equal(d.item.value, null)
  assert.equal(d.status.value.title, '该项目暂不可用')
})

test('B 有服务却没有任何首页展示时，末页后才可进全部服务，连点只进一次，返回重新判断', async () => {
  const p = mount('home', {}, 'B')
  const off = { ...categories[1], onHomepage: false }
  await p.sync()
  p.pending[0].resolve({ ...result([item(1)], 1, true), categories: [off] })
  await tick()
  assert.equal(p.status.value.kind, 'loading')
  assert.equal(p.status.value.action, undefined)
  p.pending[1].reject(Error('offline'))
  await tick()
  assert.equal(p.status.value.action, '重新加载')
  p.retry()
  assert.equal(p.pending[2].page, 2)
  p.pending[2].resolve({ ...result([item(2)], 2), categories: [off] })
  await tick()
  assert.equal(p.status.value.kind, 'empty')
  assert.equal(p.status.value.action, '全部服务')
  p.retry()
  p.retry()
  assert.deepEqual(p.events, ['areas', '/pages/service/index'])
  assert.equal(p.pending.length, 3)
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  assert.equal(p.pending[3].page, 1)
  p.pending[3].resolve({ ...result([item(1)], 1, true), categories: [off] })
  await tick()
  p.pending[4].resolve({ ...result([item(2, true)], 2), categories: [off] })
  await tick()
  assert.deepEqual(p.ids(), [2])
  assert.equal(p.status.value, null)
})

test('B 有首页分类但没有任何首页项目也可进目录', async () => {
  const p = mount('home', {}, 'B')
  await p.sync()
  p.pending[0].resolve(result([item(1)], 1, true))
  await tick()
  assert.equal(p.status.value.kind, 'loading')
  p.pending[1].resolve(result([item(2)], 2))
  await tick()
  assert.equal(p.status.value.kind, 'empty')
  assert.equal(p.status.value.action, '全部服务')
  p.retry()
  assert.deepEqual(p.events, ['areas', '/pages/service/index'])
})

test('B 地区无服务、未开放、仅分类为空及 A 原首页都不加这个空态按钮', async () => {
  for (const [theme, items, groups, title] of [
    ['B', [], [], '该地区暂无服务'],
    ['A', [item(1)], categories, '此分类暂无服务'],
    ['A', [item(1)], [{ ...categories[1], onHomepage: false }], '可在全部服务中查看当地项目'],
  ]) {
    const p = mount('home', {}, theme)
    await p.sync()
    p.pending[0].resolve({ ...result(items), categories: groups })
    await tick()
    assert.equal(p.status.value.title, title)
    assert.equal(p.status.value.action, undefined)
  }
  const other = mount('home', {}, 'B')
  await other.sync()
  other.pending[0].resolve({ ...result([item(1, true)]), categories: categories.map(row => ({ ...row, onHomepage: true })) })
  await tick()
  other.select(5)
  assert.equal(other.status.value.title, '此分类暂无服务')
  assert.equal(other.status.value.action, undefined)
  other.select(7)
  assert.deepEqual(other.ids(), [1])
  const p = mount('home', {}, 'B')
  p.serviceAreas.value = { id: null, areas: [], message: '未开放' }
  await p.sync()
  assert.equal(p.status.value.title, '未开放')
  assert.equal(p.status.value.action, undefined)
  assert.equal(p.pending.length, 0)
})

test('首页快捷入口指向绑定的非首页分类，后续页不覆盖，连续点击只开一页，返回后重新核对', async () => {
  const p = mount('home')
  const entry = { icon: 'agency', category: 5 }
  await p.sync()
  p.pending[0].resolve({ ...result([item(1, true)], 1, true), shortcuts: [entry] })
  await tick()
  p.pending[1].resolve({ ...result([item(3)], 2), shortcuts: [{ icon: 'family', category: 7 }] })
  await tick()
  assert.equal(p.shortcuts.value[0], entry)
  p.openShortcut({ icon: 'care', category: 5 })
  p.openShortcut({ ...entry, category: 7 })
  assert.deepEqual(p.events, ['areas'])
  p.openShortcut(entry)
  p.openShortcut(entry)
  assert.deepEqual(p.events, ['areas', '/pages/service/index?categoryId=5'])
  p.hide()
  await p.sync()
  assert.equal(p.shortcuts.value.length, 0)
  p.show()
  await p.sync()
  p.pending[2].resolve(result([item(1, true)]))
  await tick()
  p.openShortcut(entry)
  assert.equal(p.events.length, 3)
  assert.equal(p.shortcuts.value.length, 0)
  const directory = mount('list', { categoryId: '5' })
  await directory.sync()
  assert.equal(directory.pending[0].categoryId, 5)
  directory.pending[0].reject({ code: 'category_unavailable' })
  await tick()
  assert.equal(directory.status.value.action, '全部服务')
  directory.retry()
  assert.equal(directory.pending[1].categoryId, null)
})

test('快捷入口切城、换号及停用时立即失效，早先地区响应、已停用根分类不能恢复旧目标', async () => {
  const p = mount('home')
  const care = { icon: 'care', category: 7 }, agency = { icon: 'agency', category: 5 }
  await p.sync()
  p.serviceAreas.value = area(4)
  await p.sync()
  p.pending[1].resolve({ ...result([], 1, true), shortcuts: [care, agency] })
  p.pending[0].resolve({ ...result([]), shortcuts: [agency] })
  await tick()
  assert.equal(p.shortcuts.value.length, 2)
  p.pending[2].resolve({ ...result([], 2), categories: [categories[1]] })
  await tick()
  assert.deepEqual(Array.from(p.shortcuts.value, i => i.icon), ['care'])
  p.openShortcut(agency)
  p.signedIn.value = true
  p.serviceAreas.value = null
  await p.sync()
  assert.equal(p.shortcuts.value.length, 0)
  p.openShortcut(care)
  p.serviceAreas.value = area(4)
  await p.sync()
  p.pending.at(-1).resolve({ ...result([item(1, true)]), shortcuts: [care] })
  await tick()
  assert.equal(p.shortcuts.value.length, 1)
  p.configurationStatus.value = 'disabled'
  await p.sync()
  assert.equal(p.shortcuts.value.length, 0)
  p.openShortcut(care)
  assert.ok(p.events.every(event => event === 'areas'))
})

test('首页后续页失权收起快捷入口，旧点击不能发起跳转', async () => {
  const p = mount('home')
  const entry = { icon: 'agency', category: 5 }
  await p.sync()
  p.pending[0].resolve({ ...result([item(1, true)], 1, true), shortcuts: [entry] })
  await tick()
  assert.equal(p.shortcuts.value.length, 1)
  p.pending[1].reject({ statusCode: 403 })
  await tick()
  assert.equal(p.shortcuts.value.length, 0)
  p.openShortcut(entry)
  assert.deepEqual(p.events, ['areas'])
})

test('首笔横幅可跨页和分类进详情，返回后新首笔撤销，旧点击及重复点击无效', async () => {
  const p = mount('home')
  await p.sync()
  p.pending[0].resolve({ ...result([item(1, true)], 1, true), banner: { serviceId: 25 } })
  await tick()
  assert.equal(p.banner.value.serviceId, 25)
  p.pending[1].resolve(result([{ ...item(25), categoryId: 5 }], 2))
  await tick()
  p.select(7)
  assert.deepEqual(p.ids(), [1])
  p.openService(25)
  p.openBanner(1)
  assert.deepEqual(p.events, ['areas'])
  p.openBanner(25)
  p.openBanner(25)
  assert.deepEqual(p.events, ['areas', '/pages/service/detail?id=25'])
  p.hide()
  await p.sync()
  assert.equal(p.banner.value, null)
  p.show()
  await p.sync()
  p.pending[2].resolve(result([item(25, true)]))
  await tick()
  p.openBanner(25)
  assert.equal(p.banner.value, null)
  assert.deepEqual(p.events, ['areas', '/pages/service/detail?id=25', 'areas'])
})

test('切城、撤权和配置停用后收回横幅，迟到响应不得复原', async () => {
  const p = mount('home')
  await p.sync()
  p.serviceAreas.value = area(8)
  await p.sync()
  p.pending[1].resolve({ ...result([item(6, true)], 1, true), banner: { serviceId: 6 } })
  p.pending[0].resolve({ ...result([]), banner: { serviceId: 1 } })
  await tick()
  assert.equal(p.banner.value.serviceId, 6)
  p.pending[2].reject({ statusCode: 403 })
  await tick()
  assert.equal(p.banner.value, null)
  p.serviceAreas.value = area(9)
  await p.sync()
  p.pending[3].resolve({ ...result([item(7, true)]), banner: { serviceId: 7 } })
  await tick()
  assert.equal(p.banner.value.serviceId, 7)
  p.configurationStatus.value = 'disabled'
  await p.sync()
  assert.equal(p.banner.value, null)
  p.openBanner(7)
  assert.deepEqual(p.events, ['areas'])
})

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
  assert.equal(p.category.value, 7)
  assert.deepEqual(p.events, ['areas'])
  p.openService(4)
  p.openService(4)
  assert.deepEqual(p.events, ['areas', '/pages/service/detail?id=4'])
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

test('首页、列表和详情共用当前封面，切城换号或重新读取后不留旧图', async () => {
  for (const view of ['home', 'list', 'detail']) {
    const p = mount(view, { id: '8' })
    const current = () => view === 'detail' ? p.item.value : p.cards.value[0]
    async function resolve(coverUrl) {
      const row = { ...item(8, true), coverUrl }
      p.pending.at(-1).resolve(view === 'detail' ? { item: row, maxDays: 7 } : result([row]))
      await tick()
      assert.equal(current().photo, coverUrl)
    }
    await p.sync()
    await resolve('first')
    p.serviceAreas.value = area(9)
    await p.sync()
    assert.ok(!current())
    await resolve('second')
    p.sessionEndReason.value = 'account_changed'
    await p.sync()
    assert.ok(!current())
    p.sessionEndReason.value = ''
    p.serviceAreas.value = area(9)
    await p.sync()
    await resolve('replacement')
    p.hide()
    await p.sync()
    p.show()
    await p.sync()
    await resolve(null)
  }
})

test('三种外观从当前服务和地区进入预约，游客先登录，缺版本、停约、切区和连点均不放行', async () => {
  for (const theme of ['A', 'B', 'C']) {
    for (const state of ['guest', 'buyer', 'old', 'closed', 'agency', 'changing', 'hidden']) {
      const p = mount('detail', { id: '8' }, theme)
      p.signedIn.value = state !== 'guest'
      await p.sync()
      p.pending.at(-1).resolve({ item: { ...item(8), version: state === 'old' ? undefined : 0, requiresPresence: state !== 'agency' }, maxDays: state === 'closed' ? null : 7 })
      await tick()
      p.events.length = 0
      if (state === 'changing') p.savingArea.value = true
      if (state === 'hidden') p.hide()
      if (state === 'closed') assert.match(p.bookingRestriction.value, /暂未开放/)
      if (state === 'agency') assert.match(p.bookingRestriction.value, /代办项目/)
      if (state === 'old') assert.match(p.bookingRestriction.value, /刷新/)
      p.openBooking()
      p.openBooking()
      const expected = state === 'guest' ? ['/pages/ucenter/login'] : state === 'buyer' ? ['/pages/booking/index?id=8&area=3'] : []
      assert.deepEqual(p.events, expected, theme + ' ' + state)
    }
  }
})

test('详情按分、预计时长和项目原值展示，停售、失效或卸载后不留旧值', async () => {
  const p = mount('detail', { id: '8' })
  await p.sync()
  assert.equal(p.pending[0].id, 8)
  p.pending[0].resolve({ item: { ...item(8), intro: '说明', included: '检查陪同\r\n\n 协助取药', steps: '提前沟通\n到院' }, maxDays: null })
  await tick()
  const { price, original, duration, advance } = p.item.value
  assert.deepEqual([price, original, duration, advance], ['298.01', '328', '预计4小时', '至少提前1小时30分钟预约'])
  assert.equal(p.maxDays.value, null)
  assert.equal(p.item.value.desc, '说明')
  assert.deepEqual(Array.from(p.item.value.includes), ['检查陪同', '协助取药'])
  assert.deepEqual(Array.from(p.item.value.process), ['提前沟通', '到院'])
  assert.equal(p.item.value.browseOnly, true)
  assert.equal(p.item.value.unit, undefined)
  assert.equal(p.item.value.photo, undefined)
  p.serviceAreas.value = area(9)
  await p.sync()
  assert.equal(p.item.value, null)
  p.pending[1].reject({ code: 'service_unavailable' })
  await tick()
  assert.match(p.status.value.title, /暂不可用/)
  assert.equal(p.status.value.kind, 'empty')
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

test('首页原地切类，翻页不带筛选，不漏未挂首页分类的项目，全部服务独立进入', async () => {
  const p = mount('home')
  const roots = [...categories, { id: 8, onHomepage: true }]
  await p.sync()
  p.pending[0].resolve({ ...result([item(1, true), item(3)], 1, true), categories: roots })
  await tick()
  p.select(8)
  assert.deepEqual(p.ids(), [])
  assert.equal(p.pending[1].categoryId, null)
  p.pending[1].resolve({ ...result([{ ...item(4, true), categoryId: 8 }, { ...item(5, true), categoryId: 5 }], 2), categories: roots })
  await tick()
  assert.deepEqual(p.ids(), [4])
  p.select(7)
  p.openService(4)
  assert.deepEqual(p.ids(), [1])
  assert.equal(p.pending.length, 2)
  assert.deepEqual(Array.from(p.directory.value.tabs, row => row.id), [null, 7, 8])
  p.select(null)
  assert.deepEqual(p.ids(), [1, 4, 5])
  p.openDirectory()
  assert.deepEqual(p.events, ['areas', '/pages/service/index'])
})

test('首页从详情回跳保留选中分类，重读新价，停售清卡；切城后重新选类', async () => {
  const p = mount('home')
  const roots = [...categories, { id: 8, onHomepage: true }]
  const row = { ...item(4, true), categoryId: 8 }
  await p.sync()
  p.pending[0].resolve({ ...result([row]), categories: roots })
  await tick()
  p.select(8)
  p.openService(4)
  p.hide()
  await p.sync()
  assert.deepEqual(p.ids(), [])
  p.show()
  await p.sync()
  p.pending[1].resolve({ ...result([{ ...row, priceCents: 12509 }]), categories: roots })
  await tick()
  assert.equal(p.category.value, 8)
  assert.equal(p.cards.value[0].price, '125.09')
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.pending[2].resolve({ ...result([item(5, true)]), categories: roots })
  await tick()
  assert.equal(p.category.value, 8)
  assert.deepEqual(p.ids(), [])
  assert.match(p.status.value.title, /此分类暂无服务/)
  p.serviceAreas.value = area(12)
  await p.sync()
  p.pending[3].resolve(result([item(7, true)]))
  await tick()
  assert.equal(p.category.value, 7)
  assert.deepEqual(p.ids(), [7])
})

test('首页和服务页均按原始地区快照选择，同名区县看路径，旧面板不能替新账号选择', async () => {
  for (const view of ['home', 'list']) {
    const p = mount(view)
    const areas = [19, 37].map((id, i) => ({ id, name: '西湖区', path: ['南昌市', '杭州市'][i] + ' / 西湖区' }))
    const current = { areas, id: 37, canSwitch: true }
    const chosen = p.choices
    p.serviceAreas.value = current
    await p.sync()
    p.openAreas()
    assert.equal(p.location.value.path, areas[1].path)
    assert.equal(p.location.value.panel, current)
    p.signedIn.value = true
    p.serviceAreas.value = { ...current, id: 19 }
    await p.sync()
    p.selectArea(37)
    assert.equal(p.location.value.panel, null)
    assert.deepEqual(chosen, [])
    p.openAreas()
    p.selectArea(37)
    assert.deepEqual(chosen, [[p.serviceAreas.value, 37]])
  }
})

test('only a signed-in rendered detail can acknowledge a view, not a stale load or guest read', async () => {
  for (const scenario of ['shown', 'guest', 'unloaded', 'failed']) {
    const p = mount('detail', { id: '8' })
    p.signedIn.value = scenario !== 'guest'
    await p.sync()
    const request = p.pending.at(-1)
    if (scenario === 'failed') request.reject({ code: 'service_unavailable' })
    else request.resolve({ item: item(8), maxDays: 7 })
    if (scenario === 'unloaded') p.unload()
    await tick()
    assert.deepEqual(plainDetailViews(p), scenario === 'shown' ? [['services', 8, request.areaId]] : [])
  }
  function plainDetailViews(p) {
    return p.views.map(args => Array.from(args))
  }
})
