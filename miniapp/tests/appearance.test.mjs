import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { feedbackUrl, nativeTabs, needsCustomTabBar, normalizePresentation } from '../config/appearance.js'

const feedback = { icon: 'feedback', label: '给我们留言', url: feedbackUrl, link_type: 'page' }

test('each appearance uses the ordered app navigation, including a renamed feedback page', () => {
  for (const appearance of ['A', 'B', 'C']) {
    const result = normalizePresentation({ appearance, tab_bar: [feedback, nativeTabs[0]] })
    assert.equal(result.appearance, appearance)
    assert.deepEqual(result.tab_bar, [feedback, nativeTabs[0]])
    assert.ok(needsCustomTabBar(result))
  }
  assert.equal(needsCustomTabBar(normalizePresentation({ appearance: 'A', tab_bar: nativeTabs })), false)
  assert.ok(needsCustomTabBar(normalizePresentation({ appearance: 'A', tab_bar: [{ ...nativeTabs[0], label: '主页' }, ...nativeTabs.slice(1)] })))
  assert.deepEqual(normalizePresentation({ appearance: '?', tab_bar: [] }), { appearance: 'A', tab_bar: nativeTabs })
  assert.deepEqual(normalizePresentation({ tab_bar: [null, { ...feedback, url: '/other' }, feedback, feedback] }).tab_bar, [feedback])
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
  open('one').applyPresentation({ appearance: 'C', tab_bar: [feedback] })
  assert.equal(open('one').thirdAppearance.value, true)
  assert.deepEqual(open('one').appearanceTabBar.value, [feedback])
  assert.equal(open('two').customTabBar.value, false)
  assert.equal(open('one', 'another').customTabBar.value, false)
  const app = open('one')
  assert.equal(app.homeTabHidden.value, true)
  app.applyPresentation({ appearance: 'C', tab_bar: [feedback, nativeTabs[0]] })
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
      app.applyPresentation({ appearance, tab_bar: [feedback] })
      assert.equal(app.firstAppearance.value, appearance === 'A')
      assert.equal(app.secondAppearance.value, appearance === 'B')
      assert.equal(app.thirdAppearance.value, appearance === 'C')
      assert.equal(app.careAppearance.value, appearance === 'A' || preview)
      assert.deepEqual(app.appearanceTabBar.value.map(t => t.icon),
        preview ? ['home', 'service', 'order', 'profile'] : ['feedback'])
    }
  }
})
