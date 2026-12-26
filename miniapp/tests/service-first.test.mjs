import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// 同时取出模板、脚本和样式的非预览分支，防止 A 再次只在离线包可用。
const connected = path => readFileSync(new URL('../' + path + '.vue', import.meta.url), 'utf8')
  .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')

const home = connected('pages/index/index')
const first = connected('pages/index/components/home_first')
const list = connected('pages/service/index')
const catalog = connected('components/custom-catalog/custom-catalog')
const detail = connected('pages/service/detail')

test('接入后台后 A 仍走原首页、目录和详情，不带离线项目、人员或预约操作', () => {
  assert.match(home, /import HomeFirst from '\.\/components\/home_first\.vue'/)
  assert.match(home, /v-if="firstAppearance">\s*<home-first[^>]*@region="openAreas"[^>]*@select="select"/)
  assert.match(first, /<custom-catalog[^>]*:tabs="tabs"[^>]*:cards="cards"/)
  assert.match(list, /<custom-catalog[^>]*@next="nextPage"/)
  assert.match(catalog, /class="svctab filter"/)
  assert.match(catalog, /class="si"[^>]*item\.locationType/)
  assert.match(catalog, /emit\('service', item\.id\)/)
  for (const block of ['dhero', 'detail-top', 'dinc', 'dstep', 'dbuy']) assert.ok(detail.includes('class="' + block + '"'))
  assert.match(detail, /class="dbuy"[\s\S]*item\.price[\s\S]*<custom-consultation>/)
  assert.match(connected('App'), /--care-brand:/)
  for (const source of [home, first, list, catalog, detail]) {
    assert.doesNotMatch(source, /static\/care\/|@\/mock\/|store\/(catalog|local)|预约下单|立即预约|一键赠送|优惠套餐/)
  }
})

const ref = value => ({ value })
const noop = () => {}
function mount(page, fields, context) {
  const script = page.split('<script setup>')[1].split('</script>')[0]
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
  return runInNewContext(script + '\n;({' + fields + '})', {
    ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    watch: noop, onShow: noop, onHide: noop, onPullDownRefresh: noop, ...context,
  })
}

test('A 首页地区取目录 ID，同名可区分，轮播、导航和联系按配置展示', () => {
  const areas = [19, 37].map((id, i) => ({ id, name: '西湖区', path: ['南昌市', '杭州市'][i] + ' / 西湖区' }))
  const snapshot = { areas, id: 37, canSwitch: true }
  const area = ref(areas[1]), organization = ref({}), pageLinks = ref({ home_banner: [] })
  const chosen = []
  const page = mount(home, 'homeData,openAreas,matches,selectArea,search', {
    useServiceBrowser: () => ({ area }), serviceAreas: ref(snapshot), firstAppearance: ref(true),
    configurationStatus: ref('ready'), savingArea: ref(false), signedIn: ref(false),
    chooseServiceArea: (...args) => chosen.push(args), organization, pageLinks, locationPoint: org => org.point,
  })
  const data = () => page.homeData.value
  assert.equal(data().path, areas[1].path)
  assert.equal(data().channels.some(row => row.icon === 'phone'), false)
  page.openAreas()
  page.search.value = '南昌'
  assert.equal(page.matches.value[0].id, 19)
  page.selectArea(19)
  assert.deepEqual(chosen, [[snapshot, 19]])
  const link = { image_url: 'configured', link_type: 'location' }
  pageLinks.value.home_banner = [link, { link_type: 'contact' }]
  assert.equal(data().banners.length, 0)
  organization.value = { point: true, mobile: 'fixture', show_phone_on_homepage: true }
  assert.equal(data().banners[0], link)
  assert.ok(data().channels.some(row => row.icon === 'phone'))
  area.value = null
  snapshot.canSwitch = false
  assert.equal(data().banner.action, '')
})

test('接口详情按原文展示服务内容和流程，空行不创建项目，切换时不留旧信息', () => {
  const item = ref({ intro: '说明', included: '检查陪同\r\n\n 协助取药', steps: '提前沟通\n到院' })
  const page = mount(detail, 'description,included,processSteps', { useServiceBrowser: () => ({ item }) })
  assert.equal(page.description.value, '说明')
  assert.deepEqual(Array.from(page.included.value), ['检查陪同', '协助取药'])
  assert.deepEqual(Array.from(page.processSteps.value), ['提前沟通', '到院'])
  item.value = null
  assert.equal(page.included.value.length + page.processSteps.value.length, 0)
})
