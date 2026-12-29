import assert from 'node:assert/strict'
import test from 'node:test'
import { accountRuntime, ok, delayed, plain, credential } from './account-runtime.mjs'

const user = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const staff = { ...user, role: 'staff', role_version: 'b'.repeat(64) }
const selection = { id: 3, area_id: 7, review_id: 91, version: 2, photo_count: 2, position: 1 }
const target = { ...selection, owner: 'a' }
const files = [
  ['image/png', Buffer.from([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13])],
  ['image/jpeg', Buffer.from([255, 216, 255, 224, 0, 16, 74, 70, 73, 70, 0, 1])],
  ['image/webp', Buffer.from('RIFF0000WEBP')],
]
const photo = (index = 0) => ({ ...selection, content_type: files[index][0], base64: files[index][1].toString('base64') })

function runtime(replies, ...options) {
  const app = accountRuntime('people-review-photo', 'readPublicReviewPhoto', replies, ...options)
  app.profile.value = { user_no: 'a' }
  return app
}

test('an eligible public review offers only its count, with no implicit image request or legacy link', async () => {
  const item = { id: 91, version: 2, name: '匿名用户', content: null, rating: 4 }
  const detail = review => ({
    id: 3, nickname: '小林', title: '陪诊员', years: 0, tags: [], skills: [], rating: 4, review_count: 1,
    price_cents: 100, favorite: false, area_id: 7, area_name: '示例区域', intro: null, max_days: 20,
    services: [{ id: 6, name: '陪同', price_cents: 100, duration_minutes: 60, advance_minutes: 0, location_type: 'hospital', version: 0 }],
    reviews: { items: [review], next_before_id: null },
  })
  const selected = { ...item, photo_count: 2 }
  const invalid = [-1, 1.5, '2', 2 ** 53, null, 0]
  const app = accountRuntime('people', 'readPerson', [
    ok(detail({ ...selected, photos: [1, 2], url: 'hidden' })), ok(detail({ ...item, photos: [1] })),
    ...invalid.map(photo_count => ok(detail({ ...item, photo_count }))),
  ])
  const request = { area_id: 7, id: 3 }
  assert.deepEqual(plain(await app.readPerson(request)), detail(selected))
  assert.deepEqual(plain(await app.readPerson(request)), detail(item))
  for (const count of invalid) await assert.rejects(app.readPerson(request))
  assert.ok(app.calls.every(row => row.method === 'GET' && row.url.endsWith('people/3?area_id=7')))
})

test('request one live picture by its position, bind the role, validate signatures and never write a file or cache', async () => {
  const app = runtime([ok(user), ...files.map((_, i) => ok(photo(i)))])
  const role = await app.readSessionRole()
  for (let i = 0; i < files.length; i++) {
    const value = await app.asBuyer(role, app.readPublicReviewPhoto, target)
    assert.ok(Object.isFrozen(value))
    assert.deepEqual(plain(value), photo(i))
    const call = app.calls.at(-1)
    assert.equal(call.method, 'POST')
    assert.ok(call.url.endsWith('/people/3/reviews/91/photos/read'))
    assert.equal(call.header['X-Role-Version'], user.role_version)
    assert.deepEqual(plain(call.data), { area_id: 7, version: 2, position: 1 })
  }
  assert.equal(app.calls.length, 4)
  assert.equal(app.writes.length, 0)
})

test('reject stale, guessed or out-of-range positions and owner changes before calling the API', async () => {
  const app = runtime([])
  for (const change of [{ owner: 'b' }, { id: '3' }, { review_id: 2 ** 53 }, { position: 3 }, { position: 1.5 },
    { area_id: 0 }, { version: 0 }, { photo_count: undefined }, { attachment_id: 2 }, { direction: 2 }]) {
    await assert.rejects(app.readPublicReviewPhoto({ ...target, ...change }))
  }
  await assert.rejects(app.readPublicReviewPhoto(target, 1))
  assert.equal(app.calls.length, 0)
  for (const rt of [runtime([], null), runtime([], credential('a'), 'testB'),
    runtime([], credential('a'), 'testA', { demo: true })]) {
    await assert.rejects(rt.readPublicReviewPhoto(target))
    assert.equal(rt.calls.length, 0)
  }
})

test('reject stale identity, substituted media, unexpected fields, malformed signatures or decoded bytes beyond 10 MiB', async () => {
  const cases = [
    ...Object.keys(selection).map(field => ({ [field]: selection[field] + 1 })),
    { content_type: 'text/plain' }, { content_type: 'image/jpeg' }, { content_type: 'image/webp' }, { content_type: 'image/gif' },
    { base64: 'iVBORw0KGg!xAAAA' }, { base64: photo().base64 + '=' }, { base64: null }, { filename: 'hidden.jpg' },
    { base64: 'iVBORw0KGg' + 'A'.repeat(13981006) }, { url: 'hidden' }, { photo_id: 4 },
  ]
  const app = runtime(cases.map(data => ok({ ...photo(), ...data })))
  for (const data of cases) await assert.rejects(app.readPublicReviewPhoto(target), /暂时无法核实/)
  assert.equal(app.calls.length, cases.length)
  assert.equal(app.writes.length, 0)
})

test('late images are discarded after role, buyer or app changes and a second tap does not race a read', async () => {
  for (const swap of ['staff', 'buyer', 'app']) {
    const gate = delayed(ok(photo()))
    const app = runtime([ok(user), gate.handler, ok(staff)])
    const role = await app.readSessionRole()
    const request = app.asBuyer(role, app.readPublicReviewPhoto, target)
    await gate.started
    await assert.rejects(app.asBuyer(role, app.readPublicReviewPhoto, target), /正在读取/)
    assert.equal(app.calls.length, 2)
    if (swap === 'staff') await app.switchSessionRole(role, 'staff')
    if (swap === 'buyer') app.profile.value = { user_no: 'b' }
    if (swap === 'app') app.app.value = 'testB'
    gate.release()
    await assert.rejects(request)
    assert.equal(app.writes.length, 0)
  }
})

test('a previous success is not reused after an image is hidden or temporarily unavailable', async () => {
  const notVisible = { statusCode: 404, data: {} }
  const busy = { statusCode: 409, data: { code: 'catalog_unavailable', message: '请刷新' } }
  const app = runtime([ok(photo()), notVisible, busy, ok(photo(1))])
  assert.equal((await app.readPublicReviewPhoto(target)).content_type, 'image/png')
  await assert.rejects(app.readPublicReviewPhoto(target))
  await assert.rejects(app.readPublicReviewPhoto(target))
  assert.equal((await app.readPublicReviewPhoto(target)).content_type, 'image/jpeg')
  assert.equal(app.calls.length, 4)
  assert.equal(app.writes.length, 0)
})
