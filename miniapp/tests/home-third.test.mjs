import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { cityProvinces, regionOptions, unopenedCity, catalogSample } from '../mock/catalog.js'
import { serviceCards } from '../utils/catalog.js'

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const page = read('pages/index/index.vue')
const view = read('pages/index/components/home_third.vue')
const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })

function wheel(region, scene = '标准', options = {}) {
  const calls = []
  let visible
  const props = { region, regions: regionOptions(scene), provinces: cityProvinces, choosing: true, ...options }
  const script = read('components/custom-region-third/custom-region-third.vue').split('<script setup>')[1].split('</script>')[0].replace(/^import .*$/gm, '')
  const controls = runInNewContext(script + '\n;({selected,groups,roll,moving,confirm})', {
    ref, computed, defineProps: () => props, defineEmits: () => (...args) => calls.push(args),
    watch(get, callback, options) { if (options?.immediate) { visible = callback; callback(get()) } },
  })
  return { ...controls, calls, show(value) { props.choosing = value; visible(value) },
    turn: (province, city) => controls.roll({ detail: { value: [province, city] } }) }
}

test('C 首页 · 省市联动只从开放地区取值，滚动与取消不写，重开回到原城市', () => {
  const w = wheel('深圳')
  assert.equal(w.selected.value, '深圳')
  assert.deepEqual(Array.from(w.groups.value, g => g.cities).flat(), regionOptions('标准'))
  w.turn(1, 1)
  assert.equal(w.selected.value, '上海')
  w.show(false)
  w.confirm()
  w.show(true)
  assert.equal(w.selected.value, '深圳')
  w.turn(2, 0)
  w.moving.value = true
  w.confirm()
  assert.deepEqual(w.calls, [])
  w.moving.value = false
  w.confirm()
  assert.deepEqual(w.calls, [['confirm', '广州']])
})

test('C 接口滚轮以地区 ID 回显和提交同名区县，上级只取实际路径', () => {
  const regions = [{ id: 2, name: '城区', parent: '甲省 / 甲市' }, { id: 4, name: '城区', parent: '乙市' },
    { id: 7, name: '北京', parent: '' }]
  const w = wheel('城区', undefined, { regions, currentId: 4 })
  assert.equal(w.selected.value.id, 4)
  assert.deepEqual(Array.from(w.groups.value, g => g.name), ['甲省 / 甲市', '乙市', '其他地区'])
  w.turn(0, 0)
  w.confirm()
  assert.deepEqual(w.calls, [['confirm', 2]])
  const direct = wheel('', undefined, { regions: [{ id: 1, name: '甲' }, { id: 2, name: '乙' }] })
  direct.turn(1)
  direct.confirm()
  assert.deepEqual(direct.calls, [['confirm', 2]])
})

test('C 首页 · 未开通城市不混入开放目录，零地区和单地区不能手动切换', () => {
  const unserved = wheel(unopenedCity)
  assert.ok(!unserved.groups.value.some(group => group.cities.includes(unopenedCity)))
  assert.equal(unserved.selected.value, '北京')
  assert.deepEqual(unserved.calls, [])
  for (const scene of ['零地区', '单地区']) {
    const locked = wheel('', scene)
    locked.confirm()
    assert.deepEqual(locked.calls, [])
  }
  const long = wheel('黔西南布依族苗族自治州', '长地名')
  assert.equal(long.selected.value, '黔西南布依族苗族自治州')
  long.turn(11, 0)
  long.turn(11, 39)
  assert.equal(long.selected.value, '示例区40')
})

test('C 首页 · 三类项目复用目录、价格、时长及不可预约原因，价格入口跟随当前分类', () => {
  const calls = []
  const region = ref('北京')
  const catalog = ref(catalogSample(region.value, '标准'))
  const block = page.slice(page.indexOf('const thirdTabs'), page.indexOf('function openPlan'))
  const shell = runInNewContext(block + '\n;({ thirdTabs, thirdCategory, thirdCards, viewPrices })', {
    ref, computed, region, catalog, serviceCards, scenarios: [], showThird: ref(true),
    watch() {}, onHide() {}, shortcut: item => calls.push(item.category),
  })
  assert.deepEqual(Array.from(shell.thirdTabs, tab => tab.id), ['accompany', 'agency', 'nursing'])
  for (const tab of shell.thirdTabs) {
    shell.thirdCategory.value = tab.id
    shell.viewPrices()
    assert.equal(calls.at(-1), tab.id)
    for (const scene of ['标准', '停售', '缺图', '空分类', '长姓名与项目']) {
      catalog.value = catalogSample(region.value, scene)
      assert.deepEqual(shell.thirdCards.value, serviceCards(catalog.value, tab.id, region.value))
    }
  }
  assert.doesNotMatch(view, /@\/(mock|store|request)\/|uni\.(request|login|getLocation|navigateTo|switchTab)\b/)
  assert.match(page, /@confirm="sheet && selectRegion\(\$event\)"/)
  assert.match(page, /@join="showRecruitment && requireUser\(\) && go\('join\/index'\)"/)
  const regular = page.replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/<!-- #ifdef PEIZHEN_PREVIEW -->[\s\S]*?<!-- #endif -->/g, '')
  assert.match(regular, /<home-third v-else-if="thirdAppearance"/)
  assert.match(regular, /@prices="openDirectory"/)
  assert.doesNotMatch(regular, /thirdCards|thirdTabs|@\/mock\//)
})
