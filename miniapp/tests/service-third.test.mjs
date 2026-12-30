import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { bookingWindow, serviceCards, serviceDuration } from '../utils/catalog.js'
import { catalogSample } from '../mock/catalog.js'
import { now } from '../mock/booking.js'

const read = name => readFileSync(new URL('../pages/service/' + name + '.vue', import.meta.url), 'utf8')
const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })
const noop = () => {}
function mount(name, result, context) {
  const setup = read(name).split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
  return runInNewContext(setup + '\n;({' + result + '})', {
    ref, computed, watch: noop, onShow: noop, onHide: noop, onUnload: noop, onLoad: noop,
    onPullDownRefresh: noop, startPreview: noop, configurationStatus: ref('demo'), preview: ref(true), ...context,
  })
}

test('C 正式价表与详情保留原图位和选项卡，不显示未开放的资格、预约、按次和目录加时断言', () => {
  const live = name => read(name).replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
  const prices = live('components/price_third')
  const detail = live('components/detail_third')
  assert.match(live('index'), /<price-third [^>]*:groups="priceGroups"/)
  assert.match(live('detail'), /<detail-third [^>]*:overtime-note="overtimeNote"/)
  assert.match(prices, /item.originalPriceCents > item.priceCents/)
  assert.match(prices, /groups.find\(g => g.id === props.category\)/)
  assert.doesNotMatch(prices, /按次服务|选择项目预约|查看旧卡|加时收费|其余项目|查看订单/)
  assert.match(detail, /服务介绍.*下单须知/)
  assert.match(detail, /custom-consultation/)
  assert.match(detail, /item.feeNotice/)
  assert.match(detail, /v-if="favoriteVisible"[^>]+@tap="emit\('save'\)"/)
  assert.doesNotMatch(detail, /立即预约|按次计费|按次服务|平台安排|旧卡|点上方|垫付|进入「订单」/)
  for (const view of [prices, detail]) {
    assert.match(view, /c-curve.svg/)
    assert.match(view, /\$event.currentTarget.dataset.photo/)
    assert.doesNotMatch(view, /@\/mock\/|store\/(catalog|local)/)
  }
})

test('C 价格 · 首页同分类、同项目取价，切城或旧入口不能打开失效项目', () => {
  const catalog = ref(catalogSample('北京', '标准')), region = ref('北京')
  const thirdAppearance = ref(true), error = ref(false), serviceCategory = ref('agency'), opened = []
  const page = mount('index', 'priceGroups,viewProject,chooseGroup', {
    serviceCategory, catalog, region, error, thirdAppearance, secondAppearance: ref(false),
    serviceFocus: ref(null), serviceCards, openService: id => opened.push(id), uni: { pageScrollTo: noop },
  })
  for (const city of ['北京', '广州']) {
    region.value = city
    for (const scene of ['标准','停售','停止履约','未设时长','缺图','分钟预约']) {
      catalog.value = catalogSample(city, scene)
      assert.equal(page.priceGroups.value.length, catalog.value.categories.length)
      for (const group of page.priceGroups.value) {
        assert.deepEqual(group.items, serviceCards(catalog.value, group.id, city))
        assert.equal(new Set(group.items.map(i => i.id)).size, group.items.length)
      }
    }
  }
  page.chooseGroup('nursing')
  page.chooseGroup('not-listed')
  assert.equal(serviceCategory.value, 'nursing')
  page.viewProject('halfday')
  catalog.value = catalogSample('广州','空分类')
  page.viewProject('halfday')
  catalog.value = catalogSample('广州','标准')
  region.value = ''
  page.viewProject('halfday')
  region.value = '广州'
  error.value = true
  page.viewProject('halfday')
  thirdAppearance.value = false
  error.value = false
  page.viewProject('halfday')
  assert.deepEqual(opened, ['halfday'])
})

test('C 服务详情 · 指定人员失效需主动重选，登录和有效旧卡沿用原入口', () => {
  const catalog = ref(catalogSample('北京','标准')), owner = ref('demo'), error = ref(false)
  const opened = [], candidates = ref([{ id: 'chen', name: '陈老师' }])
  const view = mount('detail','id,person,action,item,book,choose,panel,useCard', {
    owner, error, catalog, region: ref('北京'), preview: ref(true), user: ref({}),
    bookingWindow, serviceDuration, businessTime: () => now, refreshPeople: noop,
    thirdAppearance: ref(true), secondAppearance: ref(false), requireUser: () => !!owner.value,
    selectableWorkers: () => candidates.value, go: (url, args) => opened.push([url,args.id,args.person,args.pass]),
    redemptionChoices: (_a, item) => item.offSale && !item.stopped ? [{ id: 'allowed' }] : [], toast: noop,
  })
  view.id.value = 'halfday'
  view.person.value = 'chen'
  assert.equal(view.item.value.price, 298)
  view.book()
  candidates.value = []
  view.book()
  assert.equal(view.action.value, '重新选人')
  assert.equal(view.panel.value, '选择服务人员')
  view.choose('')
  owner.value = ''
  view.book()
  owner.value = 'demo'
  view.book()
  catalog.value = catalogSample('北京','停售')
  view.book()
  assert.equal(view.panel.value, '选择可用次卡')
  view.useCard({ id:'stale' })
  view.useCard({ id:'allowed', pass:'first' })
  catalog.value = catalogSample('北京','停止履约')
  view.book()
  assert.equal(view.action.value,'暂停预约')
  assert.deepEqual(opened, [['booking/index','halfday','chen',undefined],
    ['booking/index','halfday','',undefined], ['booking/index','halfday',undefined,'first']])
})
