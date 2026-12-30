import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { availability, serviceDuration } from '../utils/catalog.js'

const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })
function setup(file, globals, bindings) {
  const vue = readFileSync(new URL('../pages/ucenter/' + file + '.vue', import.meta.url), 'utf8')
  const script = vue.split('<script setup>')[1].split('</script>')[0]
    .replace(/^\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^\/\/ #endif.*$/gm, '')
    .replace(/^import .*$/gm, '')
  return runInNewContext(script + '\n;({' + bindings + '})', { ref, computed, ...globals })
}

test('C12 shows only the current account and opens the original saved service or person by id', () => {
  const user = ref({ saved: ['s:one', 'p:two', 'p:missing', 's:retired'] })
  const valid = ref(true), region = ref('北京'), calls = []
  const catalog = ref({
    items: [{ id: 'one', name: '门诊陪诊', price: 0, minutes: 90 }],
    people: [{ id: 'two', name: '林老师', title: '陪诊师', avatar: 'lin' }], days: 3,
  })
  const people = ref([{ id: 'two', price: 188 }])
  const page = setup('saved', {
    privatePage: () => valid, user, region, catalog, people, availability, serviceDuration,
    onShow() {}, refreshPeople() {}, openService: id => calls.push(id),
    go: (page, params) => calls.push([page, params.id]), toast: msg => calls.push(msg),
  }, 'rows, group, visit')
  assert.equal(page.rows.value.length, 2)
  assert.equal(page.rows.value[0].price, 0)
  assert.equal(page.rows.value[1].name, '项目已下架')
  assert.ok(page.rows.value[1].reason)
  page.visit(page.rows.value[0])
  page.group.value = 'p'
  const person = page.rows.value[0]
  assert.equal(person.key, 'p:two')
  assert.equal(person.price, 188)
  assert.equal(page.rows.value[1].name, '服务人员暂不可用')
  page.visit(person)
  people.value = []
  assert.equal(page.rows.value[0].reason, '当前地区暂不可约')
  region.value = ''
  page.visit(person)
  user.value = { saved: [] }
  assert.equal(page.rows.value.length, 0)
  valid.value = false
  user.value = null
  page.visit(person)
  assert.equal(page.rows.value.length, 0)
  assert.deepEqual(calls, ['one', ['people/profile', 'two'], '请先选择服务地区'])
})

test('C12 keeps zero prices and scopes delayed image errors to their original picture', () => {
  const { failed, hasPrice, onPhotoError } = setup('components/saved_third', {
    defineProps() {}, defineEmits() {}, reactive: obj => obj,
  }, 'failed, hasPrice, onPhotoError')
  for (const price of [undefined, null, '', false, NaN, -1, Infinity]) assert.equal(hasPrice(price), false)
  for (const price of [0, 298, 68.5]) assert.equal(hasPrice(price), true)
  onPhotoError({ currentTarget: { dataset: { item: 'p:one', photo: 'old.png' } } })
  assert.notEqual(failed['p:one'], 'new.png')
  assert.equal(failed['s:one'], undefined)
})
