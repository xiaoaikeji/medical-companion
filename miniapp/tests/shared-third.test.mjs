import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { catalogSample } from '../mock/catalog.js'
import { serviceCards } from '../utils/catalog.js'

const ref = value => ({ value })
function setup(name, globals, keys) {
  const source = readFileSync(new URL('../pages/people/' + name + '.vue', import.meta.url), 'utf8')
  const script = source.split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '').replace(/^import .*$/gm, '')
  return runInNewContext(script + '\n;({' + keys + '})', { ref, ...globals })
}

function page(scene = '标准') {
  const region = ref('北京'), regions = ref(['北京', '上海']), error = ref(false), sheet = ref(false)
  const catalog = ref({ ...catalogSample(region.value, scene), region: region.value })
  const opened = []
  // A computed value keeps a stable reference until its inputs change.
  const getters = []
  function computed(get) {
    const result = ref(get())
    getters.push(() => { result.value = get() })
    return result
  }
  const view = setup('shared', {
    region, regions, catalog, error, sheet, computed, serviceCards, thirdAppearance: ref(true),
    watch() {}, openService(id) { opened.push(id) },
  }, 'chooseService, choosing, visit, book, rows')
  return { ...view, opened, region, regions, sheet, catalog, error, refresh: () => getters.forEach(update => update()) }
}

test('C13 only opens the original companion service by city and id, including restricted details', () => {
  const ctx = page('停售')
  const rows = ctx.rows.value
  assert.ok(rows.length > 1 && rows.every(row => row.reason && row.category === 'sharedchild'))
  ctx.chooseService()
  assert.ok(ctx.choosing.value)
  assert.deepEqual(ctx.opened, [])
  ctx.book(rows.at(-1))
  assert.equal(ctx.choosing.value, false)
  ctx.visit({ city: '北京', id: rows[0].id })
  ctx.visit({ city: '北京', id: 'halfday' })
  ctx.sheet.value = true
  ctx.visit({ city: '北京', id: rows[1].id })
  assert.deepEqual(ctx.opened, [rows.at(-1).id, rows[0].id])
})

test('C13 old city, loading, error and unavailable areas cannot open stale rows', () => {
  const ctx = page()
  const old = ctx.rows.value[0]
  ctx.region.value = '上海'
  ctx.refresh()
  assert.equal(ctx.rows.value.length, 0)
  ctx.book(old)
  ctx.catalog.value = { ...catalogSample('上海', '标准'), region: '上海' }
  ctx.refresh()
  ctx.visit({ city: '北京', id: old.id })
  ctx.book(old)
  ctx.error.value = true
  ctx.refresh()
  ctx.chooseService()
  assert.equal(ctx.rows.value.length, 0)
  ctx.error.value = false
  ctx.regions.value = []
  ctx.refresh()
  assert.equal(ctx.rows.value.length, 0)
  ctx.catalog.value = null
  ctx.refresh()
  assert.equal(ctx.rows.value.length, 0)
  assert.deepEqual(ctx.opened, [])
  assert.equal(ctx.choosing.value, false)
})

test('C13 a single service opens directly, an empty category leaves no action', () => {
  const ctx = page()
  const only = ctx.rows.value[1]
  ctx.catalog.value.items = [only]
  ctx.refresh()
  ctx.chooseService()
  assert.deepEqual(ctx.opened, [only.id])
  assert.equal(ctx.choosing.value, false)
  const empty = page('空分类')
  empty.chooseService()
  assert.equal(empty.choosing.value, false)
  assert.equal(empty.rows.value.length, 0)
})

test('C13 distinguishes zero and missing prices and scopes an image failure to its original source', () => {
  const { hasPrice, failed, photoError } = setup('components/shared_third', {
    defineProps() {}, defineEmits() {}, reactive: value => value,
  }, 'hasPrice, failed, photoError')
  assert.equal(hasPrice(0), true)
  for (const val of [null, undefined, '', false, -1, NaN, Infinity]) assert.equal(hasPrice(val), false)
  photoError({ currentTarget: { dataset: { id: 'one', photo: 'old.png' } } })
  assert.equal(failed.one, 'old.png')
  assert.notEqual(failed.one, 'new.png')
  assert.equal(failed.two, undefined)
})
