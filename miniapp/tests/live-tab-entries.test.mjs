import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { nativeTabs, needsCustomTabBar, normalizePresentation, userTabs } from '../config/appearance.js'

const service = { icon: 'service', label: '服务', url: '/pages/service/index', link_type: 'page' }
const order = { icon: 'order', label: '订单', url: '/pages/orders/index', link_type: 'page' }
const people = { icon: 'people', label: '陪诊师', url: '/pages/people/index', link_type: 'page' }
const [home, profile] = nativeTabs
const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
// 只执行正式版分支。
const live = path => read(path)
  .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
const script = path => live(path).split('<script setup>')[1].split('</script>')[0].replace(/^import .*$/gm, '')
const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })
const noop = () => {}

test('服务、订单默认关闭，可改名、排序和隐藏，只接受约定的地址和类型', () => {
  for (const appearance of ['A', 'B', 'C']) {
    assert.deepEqual(normalizePresentation({ appearance }).tab_bar, nativeTabs)
    const renamed = [{ ...order, label: '我的预约' }, home, { ...service, label: '项目' }, profile]
    const result = normalizePresentation({ appearance, tab_bar: renamed })
    assert.deepEqual(result.tab_bar, renamed)
    assert.ok(needsCustomTabBar(result))
    assert.deepEqual(normalizePresentation({ appearance, tab_bar: [home, order, profile] }).tab_bar, [home, order, profile])
  }
  const invalid = [service, order].flatMap(item => [
    { ...item, link_type: 'tab' }, { ...item, link_type: 'webview' },
    { ...item, url: item.url + '?tab=1' }, { ...item, url: 'https://example.invalid' + item.url },
  ])
  assert.deepEqual(normalizePresentation({ tab_bar: invalid }).tab_bar, nativeTabs)
})

function bar(current, { appearance = 'A', status = 'ready' } = {}) {
  const calls = [], logins = []
  const record = method => options => calls.push({ method, ...options })
  const vm = runInNewContext(script('components/custom-appearance-tab-bar/custom-appearance-tab-bar.vue') +
    '\n;({ open, icon })', {
    computed, nativeTabs, userTabs, appearanceTabBar: ref([home, service, order, profile]),
    defineProps: () => ({ current, staffIndex: -1 }), defineEmits: () => noop,
    secondAppearance: ref(appearance === 'B'), thirdAppearance: ref(appearance === 'C'),
    appearanceClass: ref(appearance === 'A' ? '' : 'appearance-themed'),
    configurationStatus: ref(status), requestTabLogin: url => logins.push(url),
    openPageLink: link => calls.push({ method: link.link_type, url: link.url }),
    uni: { navigateTo: record('navigateTo'), redirectTo: record('redirectTo'), showToast: record('toast') },
  })
  return { ...vm, calls, logins }
}

test('五个固定入口在三套外观下的默认图标、选中图标都随接口包发布', () => {
  const people = { icon: 'people', url: '/pages/people/index', link_type: 'page' }
  const all = [home, profile, people, service, order]
  for (const appearance of ['A', 'B', 'C']) {
    for (const entry of all) {
      const page = bar(entry.url, { appearance })
      for (const tab of all) {
        const file = page.icon(tab)
        assert.match(file, /^\/static\/care\/tabbar\//)
        assert.ok(readFileSync(new URL('..' + file, import.meta.url)).length, file)
      }
    }
  }
})
test('陪诊师入口使用有图形的外观专用图标，选中态与其他入口相同', () => {
  const people = { icon: 'people', url: '/pages/people/index', link_type: 'page' }
  for (const appearance of ['A', 'B', 'C']) {
    const normal = bar(home.url, { appearance }).icon(people)
    const selected = bar(people.url, { appearance }).icon(people)
    assert.equal(normal === selected, appearance === 'C')
    for (const file of [normal, selected]) {
      assert.match(file, /people(-active)?\.svg$/)
      assert.match(read(file.slice(1)), /<path d="M/)
    }
  }
})
const visited = page => page.calls.map(({ method, url }) => [method, url])

test('原生标签页打开普通页面，普通页面之间替换，避免页面栈叠加', () => {
  for (const current of [home.url, profile.url]) {
    for (const item of [service, order]) {
      const page = bar(current)
      page.open(item)
      page.open(item) // 上一次跳转未完成时忽略连点
      assert.deepEqual(visited(page), [['navigateTo', item.url + '?tab=1']])
      page.calls[0].complete()
      page.open(item)
      assert.equal(page.calls.length, 2)
    }
  }
  for (const [current, item] of [[service.url, order], [order.url, service], ['/pages/people/index', service]]) {
    const page = bar(current)
    page.open(item)
    assert.deepEqual(visited(page), [['redirectTo', item.url + '?tab=1']])
    page.calls[0].fail({ errMsg: 'redirectTo:fail' })
    assert.equal(page.calls[1].title, '暂时无法打开')
  }
  const page = bar(service.url)
  page.open(home)
  assert.deepEqual(visited(page), [['tab', home.url]])
})

test('当前页不重复打开，仅订单为游客引导登录，应用停用时不跳转', () => {
  const browsing = bar(service.url)
  browsing.open(service)
  assert.deepEqual([browsing.calls, browsing.logins], [[], []])
  const orders = bar(order.url)
  orders.open(order)
  assert.deepEqual([orders.calls, orders.logins], [[], [order.url]])
  for (const status of ['disabled', 'loading', 'error']) {
    const disabled = bar(home.url, { status })
    disabled.open(service)
    assert.deepEqual(disabled.calls, [])
  }
  const current = bar(home.url)
  current.open({ ...order, url: '/pages/orders/index?other=1' })
  current.open({ icon: 'people', url: '/pages/people/index', link_type: 'page' })
  assert.deepEqual(current.calls, [])
})

test('首页及其他页面的 A、B、C 底栏都使用 care 目录的服务、订单图', () => {
  for (const current of ['/pages/index/index', '/pages/ucenter/index', '/pages/people/index', service.url, order.url]) {
    for (const item of [service, order]) {
      const active = current === item.url ? '-active' : ''
      const expected = { A: item.icon + active + '.png', B: 'b-' + item.icon + active + '.svg', C: 'c-' + item.icon + '.svg' }
      for (const [appearance, name] of Object.entries(expected)) {
        assert.equal(bar(current, { appearance }).icon(item), '/static/care/tabbar/' + name, appearance + ' ' + current)
      }
    }
  }
})

function mount(path, tabs) {
  let load
  const logins = []
  const appearanceTabBar = ref(tabs)
  const vm = runInNewContext(script(path) + '\n;({ showBar })', {
    ref, computed, appearanceTabBar, onLoad: fn => { load = fn }, onPullDownRefresh: noop, onReachBottom: noop,
    usePeopleDirectory: () => ({}), useServiceBrowser: () => ({}), useLiveOrders: () => ({}), requestTabLogin: url => logins.push(url),
  })
  return { ...vm, load: options => load(options), appearanceTabBar, logins }
}

test('服务、订单、人员页只在底栏进入且配置仍开启时显示底栏', () => {
  for (const [path, item] of [['pages/service/index.vue', service], ['pages/orders/index.vue', order], ['pages/people/index.vue', people]]) {
    const tabbed = mount(path, [home, item, profile])
    tabbed.load({ tab: '1' })
    assert.equal(tabbed.showBar.value, true)
    assert.deepEqual(tabbed.logins, item === order ? [order.url] : [])
    tabbed.appearanceTabBar.value = nativeTabs
    assert.equal(tabbed.showBar.value, false)

    for (const [tabs, options] of [[[home, item], {}], [[home, item], { categoryId: '7' }], [nativeTabs, { tab: '1' }]]) {
      const plain = mount(path, tabs)
      plain.load(options)
      assert.equal(plain.showBar.value, false)
      assert.deepEqual(plain.logins, [])
    }
    const bars = live(path).match(/<custom-appearance-tab-bar[^>]*>/g)
    assert.equal(bars.length, path.includes('service') ? 2 : 1)
    for (const tag of bars) assert.equal(tag, '<custom-appearance-tab-bar v-if="showBar" current="' + item.url + '" />')
    if (item !== people) assert.match(read(path), /<custom-appearance-tab-bar :current="url" \/>/) // 预览版保持原样
  }
})

test('隐藏入口后，三个首页均可进服务、陪诊师和个人中心，订单仍在个人中心', () => {
  const appearanceTabBar = ref([home])
  const props = { hasDirectory: false }
  const configurationStatus = ref('ready')
  const { links } = runInNewContext(script('components/custom-home-links/custom-home-links.vue') + '\n;({ links })',
    { appearanceTabBar, configurationStatus, peopleUrl: people.url, computed, defineProps: () => props })
  const destinations = () => Array.from(links.value, row => row.url)
  assert.deepEqual(destinations(), [service.url, people.url, profile.url])
  assert.equal(links.value[2].tab, true)
  props.hasDirectory = true
  appearanceTabBar.value = nativeTabs
  assert.deepEqual(destinations(), [people.url])
  appearanceTabBar.value = [home, people, profile]
  assert.deepEqual(destinations(), [])
  appearanceTabBar.value = [home]
  configurationStatus.value = 'disabled'
  assert.deepEqual(destinations(), [])
  for (const theme of ['first', 'second', 'third']) {
    assert.match(live('pages/index/components/home_' + theme + '.vue'), /<custom-home-links/)
  }
  assert.match(live('pages/ucenter/index.vue'), /openPersonal\('\/pages\/orders\/index'\)/)
})
