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
    onPullDownRefresh: noop, startPreview: noop, configurationStatus: ref('demo'), ...context,
  })
}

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
