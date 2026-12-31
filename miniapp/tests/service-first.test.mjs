import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// 同时取出模板、脚本和样式的非预览分支，防止 A 再次只在离线包可用。
const raw = path => readFileSync(new URL('../' + path + '.vue', import.meta.url), 'utf8')
const connected = path => raw(path)
  .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')

const home = connected('pages/index/index')
const first = connected('pages/index/components/home_first')
const list = connected('pages/service/index')
const catalog = connected('components/custom-catalog/custom-catalog')
const detail = connected('pages/service/detail')

test('定稿 A 只有一份顶栏、业务入口、目录和详情结构，正式组件使用原图与原按钮含义', () => {
  for (const [path, classes] of [
    ['pages/index/components/home_first', ['location', 'hero', 'quickentry', 'promise']],
    ['components/custom-catalog/custom-catalog', ['hothead', 'svctabs', 'svcitem', 'svcdur', 'svcbook']],
    ['pages/service/index', ['region']],
    ['pages/service/detail', ['dhero', 'detail-top', 'conditions', 'dinc', 'dstep', 'dcall', 'dbuy']],
  ]) {
    for (const name of classes) {
      // 旧卡提示也沿用 conditions 样式，主条件行按元素取唯一位置。
      const mark = name === 'conditions' ? '<view class="conditions">' : 'class="' + name + '"'
      assert.equal(raw(path).split(mark).length - 1, 1, path + ' ' + name)
      assert.ok(connected(path).includes(mark), path + ' ' + name)
    }
  }
  assert.match(home, /<home-first[^>]*@select="select"[^>]*@all="openDirectory"/)
  assert.match(first, /<custom-region [^>]*@open=/)
  assert.match(first, /<view class="care-page" :class="\{ 'care-empty-screen': fillCatalog \}">[\s\S]*<custom-region panel [^>]*@select="emit\('selectArea', \$event\)"/)
  assert.match(home, /@close-region="closeAreas" @select-area="selectArea"/)
  assert.doesNotMatch(home, /<custom-region panel/)
  assert.match(first, /<custom-catalog [^>]*:directory="directory"/)
  assert.match(first, /careIcons\[item\.icon\]/)
  assert.match(list, /<custom-catalog [^>]*@next="events.nextPage"/)
  assert.match(catalog, /emit\('select', tab.id\)/)
  assert.match(catalog, /emit\('service', item.id\)/)
  assert.match(catalog, /item\.photo && !failed/)
  assert.match(detail, /温馨提示[\s\S]*费用说明[\s\S]*联系客服[\s\S]*class="dbuy"/)
  assert.doesNotMatch(detail.slice(detail.indexOf('class="dbuy"')), /custom-consultation|@tap="book"|toggleSave/)
  for (const source of [first, detail]) assert.match(source, /static\/care\/watermark\.png/)
  for (const source of [home, first, list, catalog, detail, connected('components/custom-region/custom-region')]) {
    assert.doesNotMatch(source, /static\/services\/|@\/mock\/|store\/(catalog|local)|立即预约|一键赠送|优惠套餐|体验登录/)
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

test('配置的横幅沿用有效链接，不按项目名称猜跳转，保障、套餐等无数据不填充', () => {
  const link = { image_url: 'configured', link_type: 'location' }
  const organization = ref({ mobile: 'fixture', show_phone_on_homepage: true })
  const configurationStatus = ref('ready')
  const area = ref(null), banner = ref(null)
  const page = mount(home, 'homeData', {
    useServiceBrowser: () => ({ area, banner, shortcuts: ref([]) }), firstAppearance: ref(true), configurationStatus,
    pageLinks: ref({ home_banner: [link, { link_type: 'contact' }] }), organization, locationPoint: org => org.point,
  })
  const data = () => page.homeData.value
  assert.equal(data().banners.length, 0)
  for (const key of ['channels', 'packages', 'people']) assert.equal(data()[key], undefined)
  for (const key of ['project', 'trust', 'recruit', 'gift']) assert.equal(data().banner[key], undefined)
  organization.value = { point: true }
  assert.equal(data().banners[0], link)
  banner.value = { serviceId: 11, lines: ['第一行', '第二行'], button: '查看服务' }
  assert.equal(data().banner.project, undefined)
  area.value = { id: 7 }
  assert.equal(data().banner.project, undefined)
  assert.equal(data().banners[0], link)
  assert.doesNotMatch(home, /openBanner|@promo=|:promotion=|secondBanner/)
  assert.doesNotMatch(first, /class="promo"|guide\.png/)
  assert.match(first, /custom-home-carousel v-if="homeData.banners.length" :items="homeData.banners" inset/)
  assert.equal(home.match(/custom-home-carousel v-if="banners.length" :items="banners"/g).length, 2)
  assert.doesNotMatch(connected('pages/index/components/home_third'), /live-promo|promotion|promo-copy/)
  const carousel = connected('components/custom-home-carousel/custom-home-carousel')
  assert.match(carousel, /:interval="5000"/)
  for (const key of ['autoplay', 'circular', 'indicator-dots']) assert.ok(carousel.includes(':' + key + '="items.length > 1"'))
  assert.match(carousel, /v-for="item in items"[^>]*:key="item.id"[\s\S]*<custom-page-link :link="item">/)
  banner.value = null
  assert.equal(data().banners[0], link)
  configurationStatus.value = 'error'
  assert.equal(data().banners.length, 0)
})

test('A 沿用原图标和快捷行，仅显示配置已确认且有地区的护理、代办、长者入口', () => {
  const area = ref({ id: 7 }), configurationStatus = ref('ready'), firstAppearance = ref(true)
  const shortcuts = ref([{ icon: 'care', category: 7 }, { icon: 'agency', category: 2 }, { icon: 'family', category: 5 }])
  const { homeData } = mount(home, 'homeData', {
    useServiceBrowser: () => ({ area, banner: ref(null), shortcuts }), firstAppearance, configurationStatus,
    pageLinks: ref({ home_banner: [] }),
  })
  assert.match(home, /@shortcut="openShortcut"/)
  assert.match(first, /class="quickitem"[\s\S]*emit\('shortcut', item\)[\s\S]*careIcons\[item.icon\]/)
  assert.deepEqual(Array.from(homeData.value.channels, row => row.name), ['护理服务', '代办服务', '长者陪伴'])
  firstAppearance.value = false
  assert.equal(homeData.value.channels, undefined)
  firstAppearance.value = true
  area.value = null
  assert.equal(homeData.value.channels, undefined)
  area.value = { id: 9 }
  shortcuts.value = []
  assert.equal(homeData.value.channels, undefined)
})

test('B 原首页及目录只接入当前可用数据，金额沿用元字符串，未配置时不渲染替代入口', () => {
  const second = connected('pages/index/components/home_second')
  assert.match(home, /<home-second v-else-if="secondAppearance"[^>]*:directory="directory"/)
  assert.match(second, /<custom-catalog home second[^>]*:directory="directory"/)
  assert.match(second, /custom-region panel second[^>]*@select=/)
  assert.doesNotMatch(second, /@\/mock\/|store\/(catalog|local)|<picker|class="offers"|可指定|预约|赠卡|从取号到就诊取药/)
  assert.doesNotMatch(second, /class="cover"|guide\.png/)
  assert.match(second, /v-if="shortcuts.length" class="shortcuts"/)
  assert.equal(raw('pages/index/components/home_second').split('class="cover"').length, 2)
  assert.doesNotMatch(second, /\.shortcut:(first-child|nth-child)/)
  assert.match(list, /v-if="focus" class="focused-list"/)
  assert.match(list, /@tap="showAll"/)
  assert.doesNotMatch(catalog, /立即预约|elder-care|toFixed/)
  assert.match(catalog, /!home && item.unit/)
  const price = mount(catalog, 'secondPrice', { defineProps: () => ({}), defineEmits: noop }).secondPrice
  assert.equal(price({ price: '498' }), '498.00')
  assert.equal(price({ price: '298.01' }), '298.01')
  assert.equal(price({ price: '0.05' }), '0.05')
  for (const view of [list, detail]) assert.match(view, /import \{ secondAppearance, thirdAppearance \} from '@\/store\/appearance.js'/)
})

test('详情费用沿用接口单位、金额和须知，按次或按时不能从预计时长推断', () => {
  const item = ref({ duration: '预计1小时', advance: '无需提前预约', feeNotice: '现场自付',
    locationType: 'home', requiresPresence: false, overtime: { unitMinutes: 45, unitCents: 3012 } })
  const maxDays = ref(7)
  const page = mount(detail, 'fees,notes,reason,durationLabel', {
    useServiceFavorite: () => ({}),
    useServiceBrowser: () => ({ item, maxDays, bookingRestriction: ref('代办项目暂不支持在线预约') }),
    formatMinutes: n => n + '分钟', money: n => n / 100,
  })
  assert.equal(page.durationLabel.value, '预计1小时')
  assert.match(page.fees.value[0], /45分钟 ¥30.12/)
  assert.equal(page.fees.value[1], '现场自付')
  assert.match(page.notes.value[0], /上门.*无需服务对象本人参加/)
  assert.match(page.reason.value, /代办项目/)
  assert.equal(page.notes.value[1], page.reason.value)
  item.value = null
  assert.equal(page.fees.value.length + page.notes.value.length, 0)
})
