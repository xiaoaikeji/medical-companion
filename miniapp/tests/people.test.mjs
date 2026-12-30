import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { catalogSample } from '../mock/catalog.js'
import { now } from '../mock/booking.js'
import { minute, day, formatTime } from '../utils/format.js'
import { createTeam, dateKey } from '../utils/schedule.js'
import { serviceCards, latestRequest } from '../utils/catalog.js'
import { bookableDates, publicPeople, workerOptions } from '../utils/people.js'
import { localAccount } from '../utils/family.js'
import { quote, submit, redemptionChoices, checkSlot, confirmPlan, previewPlan } from '../utils/booking.js'

function setup(region = '北京', scene = '标准') {
  const data = catalogSample(region, scene)
  data.region = region
  data.people = data.candidates
  const a = localAccount('demo')
  a.team = createTeam()
  const worker = a.team.find(w => w.id === 'chen')
  const item = data.items.find(i => i.id === 'halfday')
  const d = {
    key: 'test', item, region, days: data.days, clockAt: now, price: item.price * 100,
    contact: '体验家属', phone: '10000000000', location: '示例医院', patientId: 'p1',
    start: now + 180 * minute,
  }
  return { data, a, d, worker, list: () => publicPeople(data, a, now) }
}

test('B01 local projects, prices and tags follow availability instead of profile claims', () => {
  const { list, worker, d, data } = setup()
  const first = () => list().find(p => p.id === worker.id)
  assert.equal(first().price, 288)
  worker.blocked.push('surgery')
  assert.deepEqual(first().projects, ['halfday'])
  assert.deepEqual(first().tags, ['老年陪诊'])
  assert.equal(first().price, serviceCards(data, 'accompany', d.region)[0].price)
  assert.equal(first().certificates, undefined)
  assert.equal(first().week, undefined)
  worker.excluded.push('halfday')
  assert.equal(first(), undefined)
})

test('B01/02 exclude buyer, paused accounts, missing proof and expired qualifications', () => {
  for (const patch of [
    { user: 'demo' }, { rest: true }, { disabled: true }, { accountDisabled: true }, { bound: false },
    { deleted: true }, { status: '待审核' }, { certificates: [] }, { until: now + 240 * minute },
    { week: Array.from({ length: 7 }, () => [[480, 600]]) },
  ]) {
    const { list, worker } = setup()
    Object.assign(worker, patch)
    assert.equal(list().some(p => p.id === worker.id), false, JSON.stringify(patch))
  }
  const ids = setup('广州').list().map(p => p.id)
  assert.deepEqual(ids, ['chen'])
  assert.equal(setup('').list().length, 0)
  assert.equal(setup('上海', '停止履约').list().length, 0)
})

test('B02 special approvals, groups, medical checks and district boundary still apply', () => {
  const { a, d, worker, data } = setup()
  const dates = () => bookableDates(a, worker, d)
  d.item.specialApproval = true
  assert.deepEqual(dates(), [])
  worker.approvals.push(d.item.id)
  assert.deepEqual(dates(), [d.start])
  d.item.skillGroups = [['halfday', 'checkup'], ['日语']]
  assert.deepEqual(dates(), [])
  d.item.skillGroups[1] = ['英语']
  assert.deepEqual(dates(), [d.start])
  const zhao = a.team.find(w => w.id === 'zhao')
  const visit = { ...d, item: data.items.find(i => i.id === 'report'), location: '' }
  assert.ok(bookableDates(a, zhao, visit).length)
  assert.deepEqual(bookableDates(a, zhao, { ...visit, location: '西院区', district: '海淀区' }), [])
  const lu = a.team.find(w => w.id === 'lu')
  const home = { ...d, item: data.items.find(i => i.id === 'home-nursing') }
  assert.deepEqual(bookableDates(a, lu, home), [])
  lu.institutionVerified = true
  assert.deepEqual(bookableDates(a, lu, home), [d.start])
})

test('A04/C01 choose from the same roster even without a public profile and honor travel gaps', () => {
  const { a, d, data, worker } = setup()
  const companion = { ...d, item: data.items.find(i => i.id === 'sc-talk'), location: '', start: 0 }
  const options = workerOptions(a, companion)
  assert.deepEqual(options.map(o => o.id), ['lu'])
  assert.deepEqual(Object.keys(options[0]), ['id', 'name', 'title', 'district'])
  assert.deepEqual(workerOptions(a, companion, []), [])
  const matches = () => workerOptions(a, d).some(o => o.id === worker.id)
  a.agenda = () => [{
    item: { minutes: 60 }, start: d.start - 100 * minute, hold: worker.id, campus: '东',
  }]
  a.travelMinutes = 45
  assert.equal(matches(), false)
  assert.equal(checkSlot(a, { ...d, requested: worker.id }).person, undefined)
  d.campus = '东'
  assert.equal(matches(), true)
  a.sameCampusMinutes = 41
  assert.equal(matches(), false)
})

test('B02 the first date follows full shifts, overrides, leave and the booking window', () => {
  const { a, worker, d } = setup()
  worker.dates[dateKey(now)] = []
  worker.leaves.push({ status: '已批准', start: now + 18 * 60 * minute, end: now + 40 * 60 * minute })
  const times = bookableDates(a, worker, { ...d, start: 0 }, true)
  assert.equal(dateKey(times[0]), dateKey(now + 2 * day))
  for (const start of times) assert.equal(checkSlot(a, { ...d, start, requested: worker.id }).person.id, worker.id)
  assert.deepEqual(bookableDates(a, worker, { ...d, start: now + 1 * minute }), [])
  assert.deepEqual(bookableDates(a, worker, { ...d, start: 0, days: 1 }), [])
})

test('A04 sale closure accepts only a valid old pass, never single payment or stopped service', () => {
  const { a, d } = setup('上海', '停售')
  const choices = () => redemptionChoices(a, d.item, d.region, d.days, now)
  assert.equal(choices().length, 1)
  assert.equal(redemptionChoices(null, d.item, d.region, d.days, now).length, 0)
  d.plan = choices()[0].id
  const cash = previewPlan(a, d, d.item, 'cash')
  assert.match(confirmPlan(a, d, d.item, cash, now).error, /停售/)
  assert.match(submit(a, { ...d, plan: 'cash' }, cash.total).error, /停售/)
  assert.equal(a.orders.length, 0)
  const shown = quote(a, d)
  d.item.stopped = true
  assert.equal(choices().length, 0)
  assert.match(submit(a, d, shown).error, /停止履约/)
  d.item.stopped = false
  const card = a.passes.find(c => c.id === shown.pass)
  const expiry = card.expires
  card.expires = now
  assert.equal(choices().length, 0)
  assert.match(submit(a, d, shown).error, /有效期/)
  card.expires = expiry
  const order = submit(a, d, shown).order
  assert.equal(order.amount, 0)
  assert.equal(order.quote.pass, card.id)
  assert.equal(card.held, 1)
})

test('A03/B03 the companion area uses the same nested category, images and prices', () => {
  for (const scene of ['标准', '缺图', '空分类', '未设天数']) {
    const { data } = setup('上海', scene)
    const cards = serviceCards(data, 'sharedchild', data.region)
    assert.equal(new Set(cards.map(s => s.id)).size, cards.length)
    if (scene === '空分类') assert.equal(cards.length, 0)
    else {
      assert.ok(cards.length)
      assert.ok(cards.every(s => s.price === data.items.find(x => x.id === s.id).price))
      if (scene === '缺图') assert.ok(cards.every(s => !s.photo))
      if (scene === '未设天数') assert.ok(cards.every(s => s.reason))
    }
  }
})

test('B04 consecutive taps, account changes and anonymous reads keep saves isolated', () => {
  const source = readFileSync(new URL('../store/local.js', import.meta.url), 'utf8')
  const actions = source.slice(source.indexOf('let lastKey'), source.indexOf('// 演示指定人员')).replace(/^export /gm, '')
  const owner = { value: 'demo' }, user = { value: localAccount('demo') }
  let at = now
  const api = runInNewContext(actions + '\n;({ saved, toggleSave })', {
    owner, user, Date: { now: () => at }, requireUser: () => !!owner.value, toast() {},
  })
  const first = user.value
  api.toggleSave('p:chen')
  api.toggleSave('p:chen')
  api.toggleSave('s:halfday')
  assert.deepEqual(first.saved, ['s:halfday', 'p:chen'])
  owner.value = 'other'
  user.value = localAccount('other')
  assert.equal(api.saved('p:chen'), false)
  api.toggleSave('p:chen')
  owner.value = ''
  assert.equal(api.saved('p:chen'), false)
  owner.value = 'demo'
  user.value = first
  at += 500
  api.toggleSave('p:chen')
  assert.deepEqual(first.saved, ['s:halfday'])
})

// Run the actual list setup with controlled catalog completions, including hidden pages.
function peopleList(tag) {
  const script = readFileSync(new URL('../pages/people/index.vue', import.meta.url), 'utf8')
    .split('<script setup>')[1].split('</script>')[0]
    .replace(/^\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^\/\/ #endif.*$/gm, '')
    .replace(/^import .*$/gm, '')
  const ref = value => ({ value })
  const region = ref('北京'), catalog = ref(null), error = ref(false)
  const notices = [], hooks = { update() {}, hide() {} }
  const page = runInNewContext(script + '\n;({ selected, tags, filtered })', {
    ref, computed: get => ({ get value() { return get() } }),
    watchEffect: f => { hooks.update = f },
    onShow: f => { hooks.show = f }, onHide: f => { hooks.hide = f },
    region, catalog, error, consume: () => false, refreshPeople() {}, toast: msg => notices.push(msg),
    people: { get value() { return catalog.value?.rows ?? [] } },
  })
  const data = city => ({ region: city, rows: setup(city).list() })
  catalog.value = data('北京')
  hooks.show()
  page.selected.value = tag
  hooks.update()
  return { ...page, hooks, region, catalog, error, notices, data }
}

test('B01 removes only missing abilities after a city change and explains the unfiltered list', () => {
  for (const tag of ['检查陪诊', '老年陪诊']) {
    const p = peopleList(tag)
    assert.ok(p.filtered.value.length)
    p.region.value = '广州'
    p.catalog.value = null
    p.hooks.update()
    assert.equal(p.selected.value, tag)
    p.catalog.value = p.data('广州')
    p.hooks.update()
    assert.equal(p.selected.value, tag === '检查陪诊' ? '全部' : tag)
    assert.ok(p.tags.value.includes(p.selected.value))
    assert.deepEqual(p.filtered.value.map(w => w.id), ['chen'])
    assert.equal(p.notices.length, tag === '检查陪诊' ? 1 : 0)
    if (p.notices.length) assert.match(p.notices[0], /检查陪诊.*全部/)
  }
})

test('B01 reconciles the visible list after profile return, failure, retry and out-of-order requests', async () => {
  const p = peopleList('检查陪诊')
  p.hooks.hide()
  p.region.value = '广州'
  p.catalog.value = p.data('广州')
  p.hooks.update()
  assert.equal(p.notices.length, 0)
  p.region.value = '北京'
  p.catalog.value = p.data('北京')
  p.hooks.show()
  p.hooks.update()
  assert.equal(p.selected.value, '检查陪诊')

  const run = latestRequest()
  const write = data => { p.catalog.value = data; p.hooks.update() }
  const fail = () => { p.error.value = true; p.hooks.update() }
  const slow = Promise.withResolvers()
  p.region.value = '广州'
  write(null)
  const old = run(() => slow.promise, write, fail)
  p.region.value = '上海'
  await run(async () => { throw Error('offline') }, write, fail)
  assert.equal(p.selected.value, '检查陪诊')
  write({ region: '上海', rows: [] })
  assert.equal(p.selected.value, '检查陪诊')
  write(null)
  p.error.value = false
  await run(async () => p.data('上海'), write, fail)
  slow.resolve(p.data('广州'))
  await old
  assert.equal(p.catalog.value.region, '上海')
  assert.equal(p.selected.value, '检查陪诊')
  assert.equal(p.notices.length, 0)

  p.hooks.hide()
  p.region.value = '广州'
  write(p.data('广州'))
  p.hooks.show()
  p.hooks.update()
  assert.equal(p.selected.value, '全部')
  assert.equal(p.notices.length, 1)
  p.selected.value = '老年陪诊'
  write({ region: '广州', rows: [] })
  assert.equal(p.selected.value, '全部')
  assert.equal(p.filtered.value.length, 0)
  assert.equal(p.notices.length, 2)
})

test('C11 profile filters dates for the chosen person and rechecks the item before booking', () => {
  const script = readFileSync(new URL('../pages/people/profile.vue', import.meta.url), 'utf8')
    .split('<script setup>')[1].split('</script>')[0]
    .replace(/^\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^\/\/ #endif.*$/gm, '')
    .replace(/^import .*$/gm, '')
  const ref = value => ({ value })
  const region = ref('北京'), hooks = {}, visits = [], notices = []
  let items = [{ id: 'checkup', dates: [now, now + day] }, { id: 'halfday', dates: [now] }]
  const ui = runInNewContext(script + '\n;({ dates, day, shown, book, choosing })', {
    ref, computed: get => ({ get value() { return get() } }), region, error: ref(false), formatTime,
    onLoad: fn => { hooks.load = fn }, onShow() {}, onUnload() {},
    watch: (source, fn) => { if (source === region) hooks.city = fn },
    personItems: id => id === 'lin' ? items : [], refreshPeople() {},
    openService: (...args) => visits.push(args), toast: msg => notices.push(msg),
  })
  hooks.load({ id: 'lin' })
  assert.deepEqual([...ui.dates.value], ['', '12/17', '12/18'])
  ui.day.value = '12/18'
  assert.equal(ui.shown.value.length, 1)
  const selected = ui.shown.value[0]
  assert.equal(selected.first, now + day)
  ui.book(selected)
  items = [{ id: 'checkup', dates: [now] }]
  ui.book(selected)
  assert.deepEqual(visits, [['checkup', 'lin']])
  assert.deepEqual(notices, ['可约时间已变化，请重新选择'])
  ui.choosing.value = true
  hooks.city()
  assert.equal(ui.day.value, '')
  assert.equal(ui.choosing.value, false)
})
