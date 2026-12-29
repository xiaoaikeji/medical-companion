import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import test from 'node:test'
import { accountRuntime, ok, delayed, expired, credential, plain } from './account-runtime.mjs'

const methods = 'requestAppointmentComplaint,withdrawAppointmentComplaint,readAppointmentComplaintMaterials,readAppointmentComplaintPhoto'
const number = '202612130001'
const no = '202612130022'
const segment = { number: '202612130003', version: 7 }
const scope = { original: false, segments: [segment] }
const target = { owner: 'a', number, version: 3 }
const claim = { key: 'different_supplement', type: '收费问题', description: '核对时间' }
const photos = ['wxfile://tmp/a.jpg', 'http://tmp/proof.png']
const base = { number, version: 4, no, status: 'pending', complaint_version: 1 }
const materials = { ...base, scope, photo_count: 2 }
const image = { ...base, position: 1, image_type: 'image/jpeg', image_base64: '/9j/AAAAAAAAAAAA' }
const details = { no, complaint_version: 1, position: 1 }
const statusTarget = { ...target, version: 4 }
const path = 'appointments/' + number + '/complaints'
const role = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const staff = { ...role, role: 'staff', role_version: 'b'.repeat(64) }

// Capture options at the session boundary, before the shared multipart adapter
// chooses a single-file upload or serializes multiple local files.
function uploads(...replies) {
  const source = readFileSync(new URL('../request/appointment-complaints.js', import.meta.url), 'utf8')
    .replace(/^import .*/gm, '').replace(/^export /gm, '')
  const calls = []
  const profile = { value: { user_no: 'a' } }
  const module = runInNewContext(source + '\n;({' + methods + '})', {
    profile, demoMode: false, signedIn: { value: true }, configurationStatus: { value: 'ready' }, isSessionAppCurrent: () => true,
    nonEmptyText: value => typeof value === 'string' && !!value.trim(),
    nonNegativeInt: value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0),
    positiveInt: value => Number.isSafeInteger(value) && value > 0,
    requestForUser: async (url, options, owner) => {
      calls.push({ url, options, owner })
      const result = replies.shift()
      if (result instanceof Error) throw result
      return typeof result === 'function' ? (await result()).data : result
    },
  })
  return { ...module, calls, profile }
}

function session(...replies) {
  const rt = accountRuntime('appointment-complaints', methods, replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('one or more photos go in a single upload; the JSON part has neither local paths nor IDs', async () => {
  const single = { ...materials, scope: { original: true, segments: [] }, photo_count: 1 }
  const rt = uploads({ ...materials, row_ids: [8], attachment_ids: [9] }, single)
  const body = plain({ ...claim, scope, photos })
  assert.deepEqual(plain(await rt.requestAppointmentComplaint(target, body)), materials)
  body.photos.pop()
  body.scope.segments[0].version++
  assert.deepEqual(plain(rt.calls[0]), { url: path, owner: 'a', options: {
    method: 'POST', expectedStatus: 200, data: { payload: JSON.stringify({ ...claim, scope, version: 3 }) },
    upload: { name: 'photos[]', filePaths: photos },
  } })
  assert.deepEqual(plain(await rt.requestAppointmentComplaint(target, { ...claim, photos: [photos[0]] })), single)
  assert.deepEqual(plain(rt.calls[1].options.upload), { name: 'photos[]', filePaths: [photos[0]] })
  assert.equal(rt.calls.length, 2)
})

test('selecting just an overtime segment uses JSON and preserves both the order version and selected segment version', async () => {
  const result = { ...materials, photo_count: 0 }
  const rt = session(ok(role), ok(result), ok({ ...materials, image_base64: 'hidden' }), ok({ ...image, secret: 'drop' }))
  const user = await rt.readSessionRole()
  assert.deepEqual(plain(await rt.asBuyer(user, rt.requestAppointmentComplaint, target, { ...claim, scope })), result)
  assert.deepEqual(plain(rt.calls[1].data), { ...claim, scope, version: 3 })
  assert.equal(rt.calls[1].header['X-Role-Version'], user.role_version)
  const metadata = await rt.asBuyer(user, rt.readAppointmentComplaintMaterials, target, no)
  assert.deepEqual(plain(metadata), materials)
  assert.equal(rt.calls[2].method, 'GET')
  assert.ok(rt.calls[2].url.endsWith(path + '/' + no + '/materials'))
  assert.deepEqual(plain(await rt.asBuyer(user, rt.readAppointmentComplaintPhoto, statusTarget, details)), image)
  assert.equal(rt.calls[3].method, 'POST')
  assert.ok(rt.calls[3].url.endsWith(path + '/' + no + '/materials/read'))
  assert.deepEqual(plain(rt.calls[3].data), { version: 4, complaint_version: 1, position: 1 })
  assert.equal(rt.writes.length, 0)
})

test('all supported image types are returned only as the requested in-memory payload', async () => {
  const png = { ...image, image_type: 'image/png', image_base64: 'iVBORw0KGgoAAAAA' }
  const webp = { ...image, image_type: 'image/webp', image_base64: 'UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoBAAEAAgA0JaQAA3AA/vuUAAA=' }
  const rt = session(ok(png), ok(webp))
  assert.deepEqual(plain(await rt.readAppointmentComplaintPhoto(statusTarget, details)), png)
  assert.deepEqual(plain(await rt.readAppointmentComplaintPhoto(statusTarget, details)), webp)
  assert.equal(rt.writes.length, 0)
})

test('invalid scopes, extra fields, remote files, malformed numbers and raw references never reach the network', async () => {
  const rt = session()
  const invalidScope = [null, {}, { original: false, segments: [] }, { ...scope, original: 1 }, { ...scope, row_ids: [9] },
    { ...scope, segments: [segment, segment] }, { ...scope, segments: [null] }, { ...scope, segments: [{ number, version: 2 }] },
    { ...scope, segments: [{ ...segment, version: '7' }] }, { ...scope, segments: [{ ...segment, id: 9 }] }]
  for (const value of invalidScope) await assert.rejects(rt.requestAppointmentComplaint(target, { ...claim, scope: value }))
  for (const value of [null, [], [null], ['/tmp/../photo'], ['//shared/a.jpg'], ['https://remote.invalid/a.jpg'],
    ['wxfile://tmp/photo\n.jpg'], [{ attachment_id: 3 }]]) {
    await assert.rejects(rt.requestAppointmentComplaint(target, { ...claim, photos: value }))
  }
  for (const patch of [{ position: 0 }, { no: 'bad' }, { complaint_version: -1 }, { attachment_id: 4 }, { url: '/proof' }]) {
    await assert.rejects(rt.readAppointmentComplaintPhoto(statusTarget, { ...details, ...patch }))
  }
  await assert.rejects(rt.readAppointmentComplaintMaterials({ ...target, owner: 'b' }, no))
  await assert.rejects(rt.readAppointmentComplaintPhoto({ ...target, owner: 'b' }, details))
  await assert.rejects(rt.requestAppointmentComplaint({ ...target, owner: 'b' }, { ...claim, scope, photos }))
  assert.equal(rt.calls.length, 0)
})

test('a reselected scope, missing attachment, wrong case, changed version or invalid image cannot yield a receipt', async () => {
  const invalid = [{ ...materials, scope: { ...scope, original: true } }, { ...materials, photo_count: 1 },
    { ...materials, scope: { ...scope, segments: [{ ...segment, version: 4 }] } }, { ...materials, number: segment.number }]
  const upload = uploads(...invalid)
  for (const _ of invalid) await assert.rejects(upload.requestAppointmentComplaint(target, { ...claim, scope, photos }))
  const invalidImage = [{ no: segment.number }, { number: segment.number }, { position: 2 }, { version: 5 },
    { complaint_version: 3 }, { image_type: 'image/png' }, { image_type: 'text/html' },
    { image_base64: ' https://example.invalid/a' }, { image_base64: '/9j/AAAAAAAAAAA?' }]
  const rt = session(...invalidImage.map(patch => ok({ ...image, ...patch })), ok({ ...materials, no: segment.number }))
  for (const _ of invalidImage) await assert.rejects(rt.readAppointmentComplaintPhoto(statusTarget, details))
  await assert.rejects(rt.readAppointmentComplaintMaterials(target, no))
  assert.equal(rt.writes.length, 0)
})

test('repeated touches are blocked and uploads never fall back to a text-only complaint', async () => {
  const gate = delayed(ok(materials))
  const rt = uploads(gate.handler, new Error('offline'))
  const body = { ...claim, scope, photos }
  const sending = rt.requestAppointmentComplaint(target, body)
  await gate.started
  await assert.rejects(rt.requestAppointmentComplaint(target, body))
  await assert.rejects(rt.withdrawAppointmentComplaint(statusTarget, { no, complaint_version: 1 }))
  await assert.rejects(rt.readAppointmentComplaintPhoto(statusTarget, details))
  assert.equal(rt.calls.length, 1)
  rt.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(sending)
  rt.profile.value = { user_no: 'a' }
  await assert.rejects(rt.requestAppointmentComplaint(target, body))
  assert.equal(rt.calls.length, 2)
  assert.ok(rt.calls.every(call => call.options.upload))
})

test('a late protected response cannot survive a role, account or app switch; a 401 never retries the read POST', async () => {
  for (const swap of ['staff', 'user', 'app']) {
    const gate = delayed(ok(image))
    const rt = session(ok(role), gate.handler, ok(staff))
    const user = await rt.readSessionRole()
    const opening = rt.asBuyer(user, rt.readAppointmentComplaintPhoto, statusTarget, details)
    await gate.started
    if (swap === 'staff') await rt.switchSessionRole(user, 'staff')
    if (swap === 'user') rt.profile.value = { user_no: 'b' }
    if (swap === 'app') rt.app.value = 'testB'
    gate.release()
    await assert.rejects(opening)
    assert.equal(rt.writes.length, 0)
  }
  const rt = session(expired, ok(credential('a')), ok(image))
  await assert.rejects(rt.readAppointmentComplaintPhoto(statusTarget, details))
  assert.equal(rt.calls.filter(item => item.url.endsWith('/read')).length, 1)
})
