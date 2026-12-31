import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { peopleUrl, nativeTabs, needsCustomTabBar, normalizePresentation } from '../config/appearance.js'

const people = { icon: 'people', label: '选陪诊师', url: peopleUrl, link_type: 'page' }

test('each appearance uses the ordered app navigation, including a renamed people page', () => {
  for (const appearance of ['A', 'B', 'C']) {
    const result = normalizePresentation({ appearance, tab_bar: [people, nativeTabs[0]] })
    assert.equal(result.appearance, appearance)
    assert.deepEqual(result.tab_bar, [people, nativeTabs[0]])
    assert.ok(needsCustomTabBar(result))
  }
  assert.equal(needsCustomTabBar(normalizePresentation({ appearance: 'A', tab_bar: nativeTabs })), false)
  assert.ok(needsCustomTabBar(normalizePresentation({ appearance: 'A', tab_bar: [{ ...nativeTabs[0], label: '主页' }, ...nativeTabs.slice(1)] })))
  assert.deepEqual(normalizePresentation({ appearance: '?', tab_bar: [] }), { appearance: 'A', tab_bar: nativeTabs })
  assert.deepEqual(normalizePresentation({ tab_bar: [null, { ...people, url: '/other' }, people, people] }).tab_bar, [people])
})

test('startup reuses only the last confirmed presentation for this backend and AppID', () => {
  const store = readFileSync(new URL('../store/appearance.js', import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  const storage = new Map()
  const uni = {
    getStorageSync: key => storage.get(key), setStorageSync: (key, value) => storage.set(key, value),
    removeStorageSync: key => storage.delete(key),
  }
  function open(appid, origin = 'fixture') {
    return runInNewContext(store + '\n;({ applyPresentation, clearPresentationForPause, pausedAppearanceClass, thirdAppearance, appearanceTabBar, customTabBar, homeTabHidden })', {
      uni, API_ORIGIN: origin, wechatAppId: () => appid, normalizePresentation, needsCustomTabBar,
      shallowRef: value => ({ value }), computed: read => ({ get value() { return read() } }),
    })
  }
  open('one').applyPresentation({ appearance: 'C', tab_bar: [people] })
  assert.equal(open('one').thirdAppearance.value, true)
  assert.deepEqual(open('one').appearanceTabBar.value, [people])
  assert.equal(open('two').customTabBar.value, false)
  assert.equal(open('one', 'another').customTabBar.value, false)
  const app = open('one')
  assert.equal(app.homeTabHidden.value, true)
  app.applyPresentation({ appearance: 'C', tab_bar: [people, nativeTabs[0]] })
  assert.equal(app.homeTabHidden.value, false)
  app.applyPresentation({ appearance: 'C', tab_bar: nativeTabs.slice(1) })
  assert.equal(app.homeTabHidden.value, true)
  app.clearPresentationForPause()
  assert.equal(app.homeTabHidden.value, false)
  assert.equal(app.pausedAppearanceClass.value, 'appearance-themed appearance-c')
  assert.equal(app.thirdAppearance.value, false)
  assert.equal(open('one').customTabBar.value, false)
})

test('B startup, configuration failure and late replies stay scoped to the originating app', async () => {
  const source = readFileSync(new URL('../store/app-configuration.js', import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  const pending = []
  let appId = 'one', current = 'B'
  const state = runInNewContext(source + '\n;({ refreshAppConfiguration, configurationStatus, organizationProfile })', {
    ref: value => ({ value }), computed: read => ({ get value() { return read() } }),
    wechatAppId: () => appId, applyPresentation: config => { current = normalizePresentation(config).appearance },
    forgetPresentation: () => { current = null },
    loadAppConfiguration: () => new Promise(resolve => pending.push(resolve)),
  })
  const initial = state.refreshAppConfiguration()
  pending.shift()({ status: 'error' })
  await initial
  assert.equal(current, 'B')
  const retry = state.refreshAppConfiguration()
  pending.shift()({ status: 'ready', config: { appearance: 'B', organization: { company_name: 'one' } } })
  await retry
  const stale = state.refreshAppConfiguration()
  appId = 'two'
  pending.shift()({ status: 'ready', config: { appearance: 'C' } })
  await stale
  assert.equal(state.configurationStatus.value, 'error')
  assert.equal(current, null)
  assert.equal(state.organizationProfile.value.company_name, undefined)
})

test('preview A, B and C share the four user routes and care identity flow', () => {
  const source = readFileSync(new URL('../store/appearance.js', import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  for (const preview of [false, true]) {
    const app = runInNewContext(source + '\n;({ applyPresentation, firstAppearance, secondAppearance, careAppearance, thirdAppearance, appearanceTabBar })', {
      __PEIZHEN_PREVIEW__: preview, API_ORIGIN: '', wechatAppId: () => 'demo',
      normalizePresentation, needsCustomTabBar,
      shallowRef: value => ({ value }), computed: read => ({ get value() { return read() } }),
    })
    for (const appearance of ['A', 'B', 'C', 'B', 'A']) {
      app.applyPresentation({ appearance, tab_bar: [people] })
      assert.equal(app.firstAppearance.value, appearance === 'A')
      assert.equal(app.secondAppearance.value, appearance === 'B')
      assert.equal(app.thirdAppearance.value, appearance === 'C')
      assert.equal(app.careAppearance.value, appearance === 'A' || preview)
      assert.deepEqual(app.appearanceTabBar.value.map(t => t.icon),
        preview ? ['home', 'service', 'order', 'profile'] : ['people'])
    }
  }
})

test('首页只使用三个原组件，停用优先于默认 A，预览配置失败可以重试', () => {
  const page = readFileSync(new URL('../pages/index/index.vue', import.meta.url), 'utf8')
  assert.doesNotMatch(page, /欢迎使用|常用服务|常用功能|banner welcome|\.grid \.actions/)
  for (const preview of [true, false]) {
    const excluded = preview ? 'ifndef' : 'ifdef'
    const template = page.slice(page.indexOf('<template>'), page.indexOf('<style'))
      .replace(new RegExp('<!-- #' + excluded + ' PEIZHEN_PREVIEW -->[\\s\\S]*?<!-- #endif -->', 'g'), '')
    assert.match(template, /<custom-service-paused v-if="configurationStatus === 'disabled'"[\s\S]*<home-first/)
    assert.deepEqual(template.match(/<home-\w+/g), ['<home-first', '<home-second', '<home-third'])
    if (preview) {
      assert.match(template, /<custom-page-status v-else [^>]*@primary="checkAppAccess\(\)"/)
    } else {
      assert.match(template, /v-if="showAreas && organization\.announcement"/)
      assert.match(template, /v-if="configurationStatus === 'ready' && organization\.announcement"/)
      assert.match(template, /<custom-appearance-tab-bar v-if="customTabBar"/)
    }
  }
})

test('旧缓存仅沿用有效外观及导航，旧订单和服务入口不会进入正式底栏', () => {
  const old = [
    { icon: 'service', label: '服务', url: '/pages/service/index', link_type: 'tab' },
    { icon: 'order', label: '订单', url: '/pages/orders/index', link_type: 'tab' },
  ]
  for (const appearance of ['A', 'B', 'C']) {
    const result = normalizePresentation({ appearance, tab_bar: [...old, people, nativeTabs[1]] })
    assert.deepEqual(result, { appearance, tab_bar: [people, nativeTabs[1]] })
  }
  assert.deepEqual(normalizePresentation({ appearance: 'unknown', tab_bar: old }), { appearance: 'A', tab_bar: nativeTabs })
})

test('旧版的反馈入口不会因改名变成陪诊师，服务者底栏只接受工作台的固定目标', () => {
  const old = { icon: 'feedback', url: '/pages/ucenter/feedback', label: '陪诊师', link_type: 'page' }
  assert.deepEqual(normalizePresentation({ tab_bar: [old] }).tab_bar, nativeTabs)
  const work = { key: 'work', label: '首页' }
  const mine = { key: 'mine', label: '个人中心' }
  for (const appearance of ['A', 'B', 'C']) {
    const config = { appearance, tab_bar: [people], staff_tab_bar: [mine, { ...work, url: '/not-a-route' }] }
    assert.deepEqual(normalizePresentation(config), { appearance, tab_bar: [people], staff_tab_bar: [mine, work] })
    for (const extra of [mine, { key: 'free', label: '自由' }, null, { key: 'invitations', label: '' }]) {
      assert.equal(normalizePresentation({ ...config, staff_tab_bar: [mine, work, extra] }).staff_tab_bar, undefined)
    }
    assert.equal(normalizePresentation({ ...config, staff_tab_bar: [work] }).staff_tab_bar, undefined)
  }
})
