import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'
import { mountBuyer } from './buyer-page.mjs'
import { formatMinutes } from '../utils/catalog.js'
import { money } from '../utils/format.js'

function source(path) {
  return readFileSync(new URL('../pages/' + path + '.js', import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
}
const methods = 'readFavoriteServices, readFavoritePeople, setServiceFavorite, setPersonFavorite, readPerson'
const service = { id: 11, name: '全程陪同', price_cents: 18505, duration_minutes: 90,
  location_type: 'hospital', advance_minutes: 30, version: 3 }
const person = { id: 11, nickname: '林女士', title: null, years: null, tags: [], skills: [],
  price_cents: 18505, rating: null, review_count: 0, favorite: true }
const review = id => ({ id, name: '匿名用户', rating: 5, version: 2, content: '准时', photo_count: 1 })
const details = (items = [], next_before_id = null) => ok({
  ...person, area_id: 7, area_name: '西湖区', max_days: 10, intro: null, services: [service],
  reviews: { items, next_before_id }, review_count: items.length ? 21 : 0, rating: items.length ? 5 : null,
})
const page = (items, next_before_id = null) => ok({ area_id: 7, items, next_before_id })
const saved = page([{ id: 11, item: service }])
const tick = () => new Promise(resolve => setImmediate(resolve))
const failure = { statusCode: 503, data: {} }

async function mount(replies, options = {}) {
  const app = accountRuntime('people', methods, replies)
  app.profile.value = { user_no: 'a' }
  const seen = [], photos = []
  const script = options.query ? source('people/public-profile') + '\nusePublicProfile()'
    : source('ucenter/saved-list') + "\nconst group = ref('s'); ({ group, ...useSavedList(group) })"
  const view = mountBuyer(script, { ...options, profile: app.profile.value, show: false }, {
    ...Object.fromEntries(methods.split(', ').map(name => [name, app[name]])),
    nextTick: tick, formatMinutes, money, getCurrentPages: () => [],
    createDetailView: () => (...args) => () => seen.push(args),
    readPublicReviewPhoto: input => { photos.push({ ...input }); return options.photo },
  })
  await view.show()
  await view.sync()
  await tick()
  return { ...view, calls: app.calls, seen, photos }
}

test('我的收藏按最新分组、地区重查，空目标可移除，同编号不串组', async () => {
  const old = delayed(saved)
  const p = await mount([old.handler, page([{ id: 11, item: person }, { id: 3, item: null }]),
    ok({ id: 3, area_id: 7, favorite: false }), saved])
  await old.started
  p.group.value = 'p'
  await p.sync()
  old.release()
  await p.sync()
  assert.deepEqual(Array.from(p.rows.value, r => r.key), ['p:11', 'p:3'])
  p.visit(p.rows.value[1])
  assert.equal(p.navigations.length, 0)
  await p.remove('s:3')
  await Promise.all([p.remove('p:3'), p.remove('p:3')])
  assert.equal(p.calls.length, 3)
  assert.match(p.calls[2].url, /people\/3\/favorite$/)
  assert.deepEqual(plain(p.calls[2].data), { area_id: 7, favorite: false })
  assert.equal(p.rows.value.length, 1)
  p.visit(p.rows.value[0])
  p.visit(p.rows.value[0])
  assert.deepEqual(p.navigations, ['/pages/people/profile?id=11'])
  p.hide()
  await p.sync()
  assert.equal(p.rows.value.length, 0)
  p.group.value = 's'
  await p.show()
  await p.sync()
  assert.equal(p.rows.value[0].price, 185.05)
  p.visit(p.rows.value[0])
  assert.equal(p.navigations.at(-1), '/pages/service/detail?id=11')
})

test('收藏翻页只续查原游标，加载失败允许手动重试，未知取消结果只读不重发', async () => {
  const rows = Array.from({ length: 20 }, (_, i) => ({ id: 31 - i, item: null }))
  const p = await mount([page(rows, 12), failure, saved, failure, page([])])
  await p.reachBottom()
  await p.reachBottom()
  assert.equal(p.calls.length, 2)
  assert.equal(p.rows.value.length, 20)
  await p.reload()
  assert.equal(p.rows.value.length, 21)
  assert.match(p.calls[2].url, /area_id=7&before_id=12/)
  await p.remove('s:11')
  assert.equal(p.rows.value.length, 0)
  assert.equal(p.calls.filter(c => c.method === 'POST').length, 1)
  assert.match(p.calls.at(-1).url, /services\/favorites\?area_id=7$/)
  p.browse()
  assert.deepEqual(p.navigations, ['/pages/service/index'])
})

test('访客、失效账号与跨地区旧响应不读写，不因单纯打开地区弹层重复加载', async () => {
  const guest = await mount([], { signedIn: false })
  assert.equal(guest.calls.length, 0)
  const old = delayed(saved)
  const p = await mount([old.handler, ok({ area_id: 8, items: [], next_before_id: null })])
  p.openAreas()
  await p.sync()
  assert.equal(p.calls.length, 1)
  await p.selectArea(8)
  await p.sync()
  old.release()
  await p.sync()
  assert.equal(p.calls.length, 2)
  assert.equal(p.rows.value.length, 0)
  p.profile.value = { user_no: 'b' }
  await p.sync()
  assert.equal(p.status.value.kind, 'error')
  await p.remove('s:11')
  assert.equal(p.calls.length, 2)
})

test('人员主页按真实项目取价、分页查评价、收藏回读，隐藏后丢弃原图片和列表', async () => {
  const first = Array.from({ length: 20 }, (_, i) => review(30 - i))
  const photo = Promise.withResolvers()
  const p = await mount([details(first, 11), details([review(10)]), failure, details()],
    { query: { id: '11' }, photo: photo.promise })
  assert.equal(p.person.value.items[0].price, '185.05')
  assert.equal(p.person.value.exp, '')
  assert.deepEqual(p.seen, [['people', 11, 7]])
  await p.nextReviews()
  assert.equal(p.reviews.value.length, 21)
  assert.match(p.calls[1].url, /people\/11\?area_id=7&before_id=11/)
  await p.showPhoto(30, 2)
  assert.equal(p.photos.length, 0)
  const pending = p.showPhoto(30, 1)
  assert.deepEqual(p.photos, [{ id: 11, owner: 'a', area_id: 7, review_id: 30, version: 2, photo_count: 1, position: 1 }])
  p.closePhoto()
  photo.resolve({ content_type: 'image/png', base64: 'old' })
  await pending
  assert.equal(p.picture.value, null)
  await Promise.all([p.favorite(), p.favorite()])
  assert.equal(p.calls.length, 4)
  assert.equal(p.calls.filter(c => c.method === 'POST').length, 1)
  assert.equal(p.person.value.favorite, true)
  p.viewService({ id: 88 })
  p.viewService(p.person.value.items[0])
  assert.deepEqual(p.navigations, ['/pages/service/detail?id=11'])
  p.hide()
  await p.sync()
  assert.equal(p.person.value, null)
  assert.equal(p.reviews.value.length, 0)
})

test('无效编号、账号变化和请求中途离开不写浏览记录，不显示旧人资料', async () => {
  const bad = await mount([], { query: { id: '11x' } })
  assert.equal(bad.calls.length, 0)
  const old = delayed(details())
  const p = await mount([old.handler], { query: { id: '11' } })
  p.unverifiedRenewals.value++
  await p.sync()
  old.release()
  await p.sync()
  assert.equal(p.person.value, null)
  assert.equal(p.seen.length, 0)
  assert.equal(p.status.value.kind, 'error')
})
