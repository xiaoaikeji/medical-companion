import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { delayed, plain } from './account-runtime.mjs'

const source = readFileSync(new URL('../request/review-photo-read.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace(/^export /gm, '')
const target = { owner: 'local', number: '000123456789', version: 7 }
const selector = { review_version: 2, position: 1 }
const png = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13]).toString('base64')
const row = { number: target.number, version: 7, ...selector, content_type: 'image/png', base64: png }

function setup(...replies) {
  const calls = []
  const requestForUser = async (path, options, owner) => {
    calls.push(plain({ path, options, owner }))
    const reply = replies.shift()
    if (reply instanceof Error) throw reply
    return typeof reply === 'function' ? reply() : reply
  }
  return { calls, read: runInNewContext(source + '\n;readAppointmentReviewPhoto', { requestForUser }) }
}

test('each explicit read submits the exact two versions and position with a local owner', async () => {
  const api = setup(row, row)
  for (let i = 0; i < 2; i++) {
    const result = await api.read(target, selector)
    assert.deepEqual(plain(result), row)
    assert.ok(Object.isFrozen(result))
    assert.deepEqual(api.calls[i], {
      path: 'appointments/' + target.number + '/review/photos/read', owner: target.owner,
      options: { method: 'POST', expectedStatus: 200, data: { version: 7, ...selector } },
    })
  }
  assert.equal(api.calls.length, 2)
})

test('reject guessed attachment IDs, impersonation, noninteger versions, selector injection and query paths', async () => {
  const api = setup()
  for (const value of [{ owner: '' }, { number: '1?query=1' }, { version: -0 }, { version: 1e20 }, { user_id: 3 }]) {
    await assert.rejects(api.read({ ...target, ...value }, selector))
  }
  for (const change of [{ review_version: 0 }, { position: 0 }, { position: 1.5 }, { position: '1' },
    { attachment_id: 1 }, { direction: 2 }, { version: 1 }, { attempt_no: '000000000001' }]) {
    await assert.rejects(api.read(target, { ...selector, ...change }))
  }
  await assert.rejects(api.read(target, selector, null))
  assert.equal(api.calls.length, 0)
})

test('only matching JPEG, PNG and WebP payloads are accepted', async () => {
  const webp = Buffer.from('RIFF1234WEBP').toString('base64')
  const jpeg = Buffer.from([255, 216, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0]).toString('base64')
  for (const [content_type, base64] of [['image/webp', webp], ['image/jpeg', jpeg], ['image/png', png]]) {
    const result = await setup({ ...row, content_type, base64 }).read(target, selector)
    assert.equal(result.base64, base64)
  }
})

test('access failures do not retry or retain the previous image and repeated taps do not race', async () => {
  const stop = delayed(row)
  const stale = Object.assign(new Error('changed'), { code: 'role_changed' })
  const api = setup(stop.handler, stale)
  const first = api.read(target, selector)
  await stop.started
  await assert.rejects(api.read(target, selector))
  stop.release()
  await first
  await assert.rejects(api.read(target, selector), error => error === stale)
  assert.equal(api.calls.length, 2)
})

for (const [field, value] of Object.entries({
  number: '000123456780', version: 6, review_version: 1, position: 2, content_type: 'image/jpeg',
  base64: 'not-an-image', url: 'https://example.invalid', attachment_id: 1, name: 'private',
})) {
  test('reject a mismatched or excessive response field ' + field, async () => {
    await assert.rejects(setup({ ...row, [field]: value }).read(target, selector))
  })
}
