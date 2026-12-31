import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { normalizePresentation, nativeTabs } from '../config/appearance.js'
import { latestRequest, resolveRegion, serviceCards } from '../utils/catalog.js'
import { couponCount } from '../utils/benefits.js'
import { localTime, formatTime, money } from '../utils/format.js'
import { loadCatalog } from '../request/catalog.js'
import { regionOptions, scenarios } from '../mock/catalog.js'
import { profileScenarios } from '../mock/profile.js'

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
function pages(preview) {
  const omit = preview ? /\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g
    : /\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g
  return JSON.parse(read('pages.json').replace(omit, '').replace(/^\s*\/\/.*$/gm, ''))
}

test('每页仅注册一次，展示组件不注册路由，底栏仅指向本包页面', () => {
  const entries = readdirSync(new URL('../pages/', import.meta.url), { recursive: true })
    .filter(path => path.endsWith('.vue') && !path.includes('/components/'))
    .map(path => 'pages/' + path.slice(0, -4))
  for (const preview of [false, true]) {
    const config = pages(preview)
    const main = config.pages.map(page => page.path)
    const packages = config.subPackages || []
    assert.deepEqual(packages.map(part => part.root), preview ? [] : ['pages/staff'])
    const routes = main.concat(packages.flatMap(part => part.pages.map(page => part.root + '/' + page.path)))
    assert.equal(routes.length, new Set(routes).size)
    const excluded = preview ? 'pages/staff/home' : 'pages/join/staff'
    assert.deepEqual([...routes].sort(), entries.filter(path => path !== excluded).sort())
    for (const route of routes) {
      assert.match(route, /^pages\/[a-z_]+\/[a-z_]+$/)
      assert.ok(entries.includes(route))
    }
    const tabs = config.tabBar.list.map(item => '/' + item.pagePath)
    assert.deepEqual(tabs, normalizePresentation(null, preview).tab_bar.map(tab => tab.url))
    for (const url of tabs) assert.ok(main.includes(url.slice(1)))
    if (!preview) {
      assert.deepEqual(routes.filter(route => route.startsWith('pages/service/')), ['pages/service/index', 'pages/service/detail'])
      assert.deepEqual(tabs, nativeTabs.map(tab => tab.url))
      assert.equal(config.tabBar.selectedColor, '#176b51')
      for (const tab of config.tabBar.list) {
        for (const icon of [tab.iconPath, tab.selectedIconPath]) {
          assert.match(icon, /^static\/care\/tabbar\/(home|profile)(-active)?\.png$/)
          assert.ok(read(icon).length)
        }
      }
      assert.deepEqual(routes.filter(route => route.startsWith('pages/benefits/')), ['pages/benefits/index', 'pages/benefits/cards', 'pages/benefits/purchase'])
      assert.deepEqual(routes.filter(route => route.startsWith('pages/orders/')), [
        'pages/orders/index', 'pages/orders/after', 'pages/orders/review',
        'pages/orders/complaint', 'pages/orders/detail', 'pages/orders/change', 'pages/orders/extra',
      ])
      assert.deepEqual(routes.filter(route => route.startsWith('pages/booking/')), [
        'pages/booking/index', 'pages/booking/pay', 'pages/booking/result', 'pages/booking/place',
      ])
      assert.deepEqual(routes.filter(route => route.startsWith('pages/staff/')), [
        'pages/staff/skills', 'pages/staff/schedule', 'pages/staff/edit',
        'pages/staff/leave', 'pages/staff/detail', 'pages/staff/arrival', 'pages/staff/service',
        'pages/staff/home', 'pages/staff/income',
      ])
      assert.deepEqual(routes.filter(route => route.startsWith('pages/join/')), ['pages/join/index'])
      assert.ok(routes.includes('pages/ucenter/account') && routes.includes('pages/ucenter/closure'))
    }
  }
})

test('主题组件不取账号、读取样例或请求数据，页面显式引入', () => {
  for (const [area, name] of [['index', 'home_first'], ['ucenter', 'mine_first']]) {
    assert.ok(read('pages/' + area + '/index.vue').includes('./components/' + name + '.vue'))
    const view = read('pages/' + area + '/components/' + name + '.vue')
    assert.doesNotMatch(view, /@\/(mock|store|request)\/|uni\.(request|navigateTo|switchTab|reLaunch)\b/)
    assert.match(view, /defineEmits\(/)
  }
})

// Run the actual store with a controllable request, without starting uni-app or a network.
function catalogStore(enabled, status) {
  const source = read('store/catalog.js').replace(/^import .*$/gm, '').replace(/^export /gm, '')
  const requests = []
  const ref = value => ({ value })
  const context = {
    __PEIZHEN_PREVIEW__: enabled, uni: {}, configurationStatus: ref(status), profile: ref({ user_no: 'demo' }),
    ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    regionOptions, scenarios, resolveRegion, latestRequest,
    onAppDisabled: callback => { context.disable = callback },
    loadCatalog: (region, scene) => {
      const pending = Promise.withResolvers()
      requests.push({ ...pending, region, scene })
      return pending.promise
    },
  }
  const store = runInNewContext(source + '\n;({ preview, startPreview, refreshCatalog, selectRegion, chooseScenario, catalog, error })', context)
  return { ...store, requests, context }
}

test('未启用预览、配置失败或停用时不得请求样例', () => {
  for (const [enabled, status] of [[false, 'ready'], [false, 'demo'], [true, 'error'], [true, 'disabled']]) {
    const store = catalogStore(enabled, status)
    store.startPreview()
    store.refreshCatalog()
    assert.equal(store.preview.value, false)
    assert.equal(store.requests.length, 0)
  }
})

test('直达人员列表选择地区时不依赖首页初始化，停用前的失败不覆盖恢复后的状态', async () => {
  const store = catalogStore(true, 'demo')
  store.selectRegion('上海')
  store.requests[0].resolve({ region: '上海' })
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(store.catalog.value?.region, '上海')
  const pending = store.refreshCatalog()
  store.context.configurationStatus.value = 'disabled'
  store.context.disable()
  store.context.configurationStatus.value = 'ready'
  store.requests[1].reject(new Error('offline'))
  await pending
  assert.equal(store.error.value, false)
  assert.equal(store.catalog.value, null)
})

test('加载失败显示错误，重试可恢复，应用停用后忽略迟到响应', async () => {
  const store = catalogStore(true, 'demo')
  store.startPreview()
  store.requests[0].reject(new Error('offline'))
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(store.error.value, true)
  assert.equal(store.catalog.value, null)
  const retry = store.refreshCatalog()
  store.requests[1].resolve({ region: '北京' })
  await retry
  assert.equal(store.error.value, false)
  assert.equal(store.catalog.value.region, '北京')
  const pending = store.refreshCatalog()
  store.context.disable()
  store.requests[2].resolve({ region: '上海' })
  await pending
  assert.equal(store.catalog.value, null)
})

// 首页和服务列表会同时观察配置，恢复只应发起一次目录请求。
function notifyPages(store, ...statuses) {
  for (const status of statuses) {
    store.context.configurationStatus.value = status
    store.startPreview()
    store.startPreview()
  }
}

const settled = () => new Promise(resolve => setImmediate(resolve))

async function interruptedCatalog(scene) {
  const store = catalogStore(true, 'ready')
  store.startPreview()
  store.requests[0].resolve({ region: '北京' })
  await settled()
  store.chooseScenario(scenarios.indexOf(scene))
  assert.equal(store.catalog.value, null)
  assert.equal(store.requests[1].scene, scene)
  notifyPages(store, 'loading', 'error')
  assert.equal(store.requests.length, 2)
  return store
}

for (const scene of ['慢响应', '加载失败']) {
  test('配置异常期间目录返回，恢复后自动补载一次并保留场景语义：' + scene, async () => {
    const store = await interruptedCatalog(scene)
    if (scene === '慢响应') store.requests[1].resolve({ stale: true })
    else store.requests[1].reject(new Error('offline'))
    await settled()
    assert.equal(store.catalog.value, null)
    assert.equal(store.error.value, false)
    notifyPages(store, 'loading')
    assert.equal(store.requests.length, 2)
    notifyPages(store, 'ready')
    assert.equal(store.requests.length, 3)
    assert.equal(store.requests[2].region, '北京')
    assert.equal(store.requests[2].scene, scene === '慢响应' ? scene : '标准')
    store.requests[2].resolve({ region: '北京' })
    await settled()
    assert.equal(store.catalog.value.region, '北京')
  })
}

test('保留手选地区，恢复后旧请求迟到不覆盖补载错误或重试结果', async () => {
  const store = catalogStore(true, 'ready')
  store.startPreview()
  store.selectRegion('上海')
  notifyPages(store, 'loading', 'error', 'loading', 'ready')
  assert.equal(store.requests.length, 3)
  assert.equal(store.requests[2].region, '上海')
  store.requests[2].reject(new Error('offline'))
  await settled()
  store.requests[1].resolve({ stale: true })
  await settled()
  assert.equal(store.catalog.value, null)
  assert.equal(store.error.value, true)
  notifyPages(store, 'ready')
  assert.equal(store.requests.length, 3)
  const retry = store.refreshCatalog()
  store.requests[3].resolve({ region: '上海' })
  await retry
  store.requests[0].reject(new Error('late'))
  await settled()
  assert.equal(store.catalog.value.region, '上海')
  assert.equal(store.error.value, false)
})

test('有效目录在配置恢复后不重复加载，也不接受被中断的刷新结果', async () => {
  const store = catalogStore(true, 'ready')
  store.startPreview()
  const original = { region: '北京' }
  store.requests[0].resolve(original)
  await settled()
  const pending = store.refreshCatalog()
  notifyPages(store, 'loading', 'error', 'loading', 'ready')
  assert.equal(store.requests.length, 2)
  store.requests[1].resolve({ stale: true })
  await pending
  assert.equal(store.catalog.value, original)
  assert.equal(store.error.value, false)
})

test('配置正常刷新时复用在途目录，停用期间不补载，恢复后忽略旧失败', async () => {
  const store = catalogStore(true, 'ready')
  store.startPreview()
  notifyPages(store, 'loading', 'ready')
  assert.equal(store.requests.length, 1)
  notifyPages(store, 'error')
  store.context.configurationStatus.value = 'disabled'
  store.context.disable()
  store.startPreview()
  store.refreshCatalog()
  assert.equal(store.requests.length, 1)
  notifyPages(store, 'ready')
  assert.equal(store.requests.length, 2)
  store.requests[1].resolve({ region: '北京' })
  store.requests[0].reject(new Error('late'))
  await settled()
  assert.equal(store.catalog.value.region, '北京')
  assert.equal(store.error.value, false)
})

test('首页与服务页使用相同的时长与停售说明，空分类保留空态', async () => {
  const catalog = await loadCatalog('北京', '停售')
  const items = serviceCards(catalog, 'accompany', '北京')
  assert.ok(items.length > 0)
  assert.ok(items.every(item => item.duration && item.reason.includes('已停售')))
  assert.deepEqual(serviceCards(await loadCatalog('北京', '空分类'), 'accompany', '北京'), [])
  await assert.rejects(loadCatalog('北京', '加载失败'), /加载失败/)
})

test('场景与测试账号绑定，不依赖选项下标或重名', () => {
  const options = profileScenarios([{ name: '陈', user: 'a' }, { name: '陈', user: 'b' }], false)
  assert.deepEqual(options.filter(option => option.account).map(option => option.account), ['a', 'b'])
  assert.ok(!options.some(option => option.label.includes('虚构样例')))
})

test('本人可用券排除已占用和刚过期，金额与北京时间展示保留原格式', () => {
  const coupons = [{ expires: 101 }, { expires: 100 }, { held: true, expires: 101 }]
  assert.equal(couponCount({ coupons }, 100), 1)
  assert.equal(couponCount({ coupons, time: () => 101 }), 0)
  assert.deepEqual([0, 19800, 150, -1].map(money), ['0', '198', '1.50', '-0.01'])
  const at = Date.parse('2026-12-31T16:00:00Z')
  assert.equal(localTime(at), '2027-01-01 00:00')
  assert.equal(formatTime(at), '01-01 00:00')
  assert.equal(localTime(null), '时间待补')
})
