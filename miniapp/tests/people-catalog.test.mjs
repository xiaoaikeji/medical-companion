import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'

const methods = ['readPeople', 'readPerson', 'readFavoritePeople', 'readFavoriteServices',
  'readPersonFavorite', 'readServiceFavorite', 'setPersonFavorite', 'setServiceFavorite']
const area = { area_id: 7 }
const target = { ...area, id: 31 }
const saved = { ...target, favorite: true }
const change = { ...saved, owner: 'a' }
const service = { id: 52, name: '半日陪同', price_cents: 18800, duration_minutes: 120,
  location_type: 'hospital', advance_minutes: 60, version: 0 }
const ability = { id: 6, name: '陪同', kind: 1, verified: false }
const card = { id: 31, nickname: '小林', title: '陪诊员', years: 0, tags: ['耐心'], skills: [ability],
  price_cents: service.price_cents, rating: null, review_count: 0, favorite: true }
const page = (items, next_before_id = null) => ({ items, next_before_id })
const list = (items = [card], skill_id = null) => ({ ...area, skill_id, ...page(items) })
const review = { id: 26, version: 2, name: '林＊＊', content: '很细心', rating: 5 }
const details = { ...card, ...area, area_name: '西湖区', intro: '熟悉流程', max_days: 20,
  services: [service], review_count: 1, rating: 5, reviews: page([review]) }

function runtime(replies, session = credential('a'), app = 'testA', options) {
  const rt = accountRuntime('people', methods, replies, session, app, options)
  if (session) rt.profile.value = { user_no: session.user_no }
  return rt
}

test('regional and capability filters use the account route, copy only public fields and bind cursors to person ids', async () => {
  const rows = Array.from({ length: 20 }, (_, index) => ({ ...card, id: 60 - index }))
  const raw = { ...list(rows, 6), next_before_id: 41 }
  const privateRow = { ...card, address: 'drop', phone: 'drop', user_id: 4,
    skills: [{ ...ability, proof: 'secret' }], tags: ['耐心'] }
  const rt = runtime([ok(raw), ok(list([privateRow], 6)), ok(list([]))])
  assert.deepEqual(plain(await rt.readPeople({ ...area, skill_id: 6 })), raw)
  const result = await rt.readPeople({ ...area, skill_id: 6, before_id: 41 })
  assert.deepEqual(plain(result), list([card], 6))
  result.items[0].tags.push('新标签')
  result.items[0].skills[0].verified = true
  assert.equal(privateRow.tags.length, 1)
  assert.equal(privateRow.skills[0].verified, false)
  assert.deepEqual(plain(await rt.readPeople(area)), list([]))
  assert.deepEqual(rt.calls.map(row => row.url.split('/testA/')[1]), [
    'people?area_id=7&skill_id=6', 'people?area_id=7&skill_id=6&before_id=41', 'people?area_id=7',
  ])
  for (const call of rt.calls) {
    assert.equal(call.method, 'GET')
    assert.equal(call.data, undefined)
    assert.equal(call.header.Authorization, 'Bearer test-a')
  }
  assert.equal(rt.writes.length, 0)
})

test('profile selects public ratings and services, supports empty and next review pages and preserves explicit zeroes', async () => {
  const raw = { ...details, note: 'private', audit: {}, services: [{ ...service, rules: {} }],
    reviews: page([{ ...review, phone: 'private', photos: ['hidden'], order_no: 'hidden' }]) }
  const later = { ...details, reviews: page([]) }
  const free = { ...details, price_cents: 0, services: [{ ...service, price_cents: 0 }], max_days: null,
    rating: null, review_count: 0, reviews: page([]) }
  const rt = runtime([ok(raw), ok(later), ok(free)])
  assert.deepEqual(plain(await rt.readPerson(target)), details)
  assert.deepEqual(plain(await rt.readPerson({ ...target, before_id: 26 })), later)
  assert.match(rt.calls[1].url, /people\/31\?area_id=7&before_id=26$/)
  assert.deepEqual(plain(await rt.readPerson(target)), free)
})

test('both favorite types use separate routes and expose only the saved number when the target has become unavailable', async () => {
  for (const [collection, plural, singular, row] of [['people', 'People', 'Person', card], ['services', 'Services', 'Service', service]]) {
    const id = row.id
    const input = { ...area, id }
    const result = { ...input, favorite: true }
    const removed = { ...input, favorite: false }
    const visible = { ...area, ...page([{ id, item: row }]) }
    const missing = { ...area, ...page([{ id, item: null }]) }
    const rt = runtime([ok(result), ok({ ...result, user_id: 38 }), ok(visible), ok(missing), ok(removed)])
    assert.deepEqual(plain(await rt['set' + singular + 'Favorite']({ ...result, owner: 'a' })), result)
    assert.deepEqual(plain(await rt['read' + singular + 'Favorite'](input)), result)
    assert.deepEqual(plain(await rt['readFavorite' + plural](area)), visible)
    assert.deepEqual(plain(await rt['readFavorite' + plural]({ ...area, before_id: 55 })), missing)
    assert.deepEqual(plain(await rt['set' + singular + 'Favorite']({ ...removed, owner: 'a' })), removed)
    const path = collection + '/' + id + '/favorite'
    assert.deepEqual(rt.calls.map(row => row.url.split('/testA/')[1]), [path, path + '?area_id=7',
      collection + '/favorites?area_id=7', collection + '/favorites?area_id=7&before_id=55', path])
    assert.deepEqual(rt.calls.map(row => row.method), ['POST', 'GET', 'GET', 'GET', 'POST'])
    assert.deepEqual(plain(rt.calls[0].data), { area_id: 7, favorite: true })
    assert.deepEqual(plain(rt.calls[4].data), { area_id: 7, favorite: false })
    assert.equal(rt.writes.length, 0)
  }
})

test('rejects unsafe ids, client-provided identity, target substitutions, extra keys and coerced booleans before sending', async () => {
  const rt = runtime([])
  for (const name of methods) {
    for (const input of [null, [], {}, { ...change, user_id: 1 }, { ...target, owner: 'a', favorite: 1 }]) {
      await assert.rejects(rt[name](input))
    }
    await assert.rejects(rt[name](area, null))
  }
  for (const bad of [0, -0, -1, 1.2, '5', 2 ** 53, false, [], undefined]) {
    await assert.rejects(rt.readPeople({ ...area, skill_id: bad }))
    await assert.rejects(rt.readPerson({ ...target, before_id: bad }))
    await assert.rejects(rt.readFavoritePeople({ ...area, area_id: bad }))
    await assert.rejects(rt.setServiceFavorite({ ...change, id: bad }))
  }
  await assert.rejects(rt.setPersonFavorite({ ...change, owner: 'b' }))
  await assert.rejects(rt.readFavoriteServices({ ...area, skill_id: 1 }))
  assert.equal(rt.calls.length, 0)
})

test('rejects stale ids, prices, capabilities, ratings and malformed, duplicate or mismatched pages', async () => {
  const invalidCards = [{ id: 0 }, { nickname: ' ' }, { nickname: '林'.repeat(101) }, { years: -1 }, { tags: new Array(1) },
    { skills: [{ ...ability, verified: 'yes' }] }, { skills: [ability, ability] }, { skills: new Array(1) },
    { price_cents: -1 }, { review_count: 1 }, { rating: 0 }, { favorite: 1 }]
  const badLists = [...invalidCards.map(values => list([{ ...card, ...values }])), { ...list(), area_id: 8 },
    { ...list(), skill_id: 7 }, list([card, card]), list([card, { ...card, id: 32 }]), list(new Array(1)),
    list(Array.from({ length: 21 }, (_, i) => ({ ...card, id: 30 - i }))), { ...list(), next_before_id: 31 }]
  const rt = runtime(badLists.map(ok))
  for (const _ of badLists) await assert.rejects(rt.readPeople(area), /未获确认/)
  const invalidDetails = [{ area_id: 6 }, { id: 30 }, { price_cents: 1 }, { max_days: 0 }, { services: [] },
    { services: [service, service] }, { services: [{ ...service, version: -1 }] }, { reviews: page([{ ...review, name: '真实姓名' }]) },
    { reviews: page([{ ...review, rating: 6 }]) }, { review_count: 2 }, { rating: 6 }, { reviews: page([], 27) }]
  const profile = runtime(invalidDetails.map(values => ok({ ...details, ...values })))
  for (const _ of invalidDetails) await assert.rejects(profile.readPerson(target), /未获确认/)
  const badFavorites = [{ id: 32, item: card }, { id: 31, item: { ...card, favorite: false } }, { id: 31 }]
  const fav = runtime(badFavorites.map(row => ok({ ...area, ...page([row]) })))
  for (const _ of badFavorites) await assert.rejects(fav.readFavoritePeople(area), /未获确认/)
})

test('unknown writes must be verified by a new read, renewal never replays a POST and repeat taps are blocked', async () => {
  const gate = delayed(ok(saved))
  const rt = runtime([gate.handler, new Error('offline'), ok({ ...saved, favorite: false }), ok({ ...saved, id: 99 }),
    ok(saved), expired, ok(credential('a'))])
  const input = { ...change }
  const pending = rt.setPersonFavorite(input)
  await gate.started
  input.id = 42
  input.favorite = false
  await assert.rejects(rt.setPersonFavorite({ ...change, favorite: false }), /正在处理/)
  gate.release()
  assert.deepEqual(plain(await pending), saved)
  for (let i = 0; i < 3; i++) await assert.rejects(rt.setPersonFavorite(change), /重新读取/)
  assert.deepEqual(plain(await rt.readPersonFavorite(target)), saved)
  await assert.rejects(rt.setPersonFavorite(change), error => error.code === 'confirmation_required')
  assert.equal(rt.calls.filter(call => call.url.includes('people/') && call.method === 'POST').length, 5)
  assert.match(rt.calls.at(-1).url, /\/session$/)
})

test('guests, preview, disabled apps and changed credentials cannot read or write; late responses stay with their original buyer', async () => {
  const guests = [runtime([], null), runtime([], credential('a'), 'testB'), runtime([], credential('a'), 'testA', { demo: true })]
  const disabled = runtime([])
  disabled.configurationStatus.value = 'disabled'
  for (const rt of [...guests, disabled]) {
    await assert.rejects(rt.readPeople(area))
    await assert.rejects(rt.setServiceFavorite(change))
    assert.equal(rt.calls.length, 0)
  }
  for (const write of [false, true]) {
    for (const alter of [rt => { rt.app.value = 'other' }, rt => { rt.profile.value = { user_no: 'b' } },
      rt => { rt.configurationStatus.value = 'disabled' }, rt => rt.signOut()]) {
      const gate = delayed(ok(write ? saved : list()))
      const rt = runtime([gate.handler])
      const task = write ? rt.setPersonFavorite(change) : rt.readPeople(area)
      await gate.started
      await alter(rt)
      gate.release()
      await assert.rejects(task)
    }
  }
})

test('a rejected application or account retires the session, and a network failure never becomes an empty list', async () => {
  for (const data of [{ code: 'account_disabled' }, { provider: 'wechat', appid: 'testA', status: 'disabled' }]) {
    const rt = runtime([{ statusCode: 403, data }])
    await assert.rejects(rt.readFavoriteServices(area))
    assert.equal(rt.signedIn.value, false)
    await assert.rejects(rt.setServiceFavorite(change))
    assert.equal(rt.calls.filter(call => call.method === 'POST').length, 0)
  }
  const rt = runtime([new Error('offline'), ok(list([]))])
  await assert.rejects(rt.readPeople(area), /网络/)
  assert.deepEqual(plain(await rt.readPeople(area)), list([]))
})

test('only a verified renewal can continue a read and an ambiguous gateway response does not replay a write', async () => {
  const valid = runtime([expired, ok(credential('a')), ok(list([]))])
  assert.deepEqual(plain(await valid.readPeople(area)), list([]))
  assert.deepEqual(valid.calls.map(call => call.method), ['GET', 'POST', 'GET'])
  for (const replacement of [credential('b'), credential(undefined)]) {
    const stale = runtime([expired, ok(replacement)])
    await assert.rejects(stale.readPerson(target))
    assert.equal(stale.calls.filter(call => call.method === 'GET').length, 1)
  }
  const lost = runtime([{ statusCode: 502, data: { code: 'upstream' } }, ok(saved)])
  await assert.rejects(lost.setPersonFavorite(change), /请先重新读取/)
  assert.deepEqual(plain(await lost.readPersonFavorite(target)), saved)
  assert.deepEqual(lost.calls.map(call => call.method), ['POST', 'GET'])
})
