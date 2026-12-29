import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { delayed, plain } from './account-runtime.mjs'

const source = readFileSync(new URL('../request/review-photos.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace(/^export /gm, '')
const methods = ['submitAppointmentReviewPhotos', 'submitStaffReviewPhotos', 'appealStaffReviewPhotos',
  'readStaffReviewPhotoCorrections', 'reviewPhotoWarning']
const staff = Object.freeze({ role: 'staff', role_version: 'b'.repeat(64), can_enter: true, status: 4 })
const number = '000012345678', attempt_no = '000012345679'
const owner = { owner: 'local-only', number, version: 5 }
const target = { number, attempt_no, version: 5 }
const files = ['wxfile://tmp/a.png', 'http://tmp/b.jpg']
const review = { key: 'initial', rating: 4, review_version: 0, photo_count: 0, keep: [], filePaths: files }
const result = { number, version: 6, review_version: 1, status: '待检测', photo_count: 2, issues: [] }
const appeal = { ...target, review_id: 10, review_version: 1, reason: '核实排队时长', filePaths: [files[0]] }
const claimed = { ...target, version: 6, review_id: 10, review_version: 1, status: 'pending', photo_count: 1, no: '000042345679' }

function setup(...replies) {
  const calls = []
  function send(identity, path, options) {
    calls.push({ identity, path, options: plain(options) })
    assert.ok(replies.length, 'unexpected request')
    const result = replies.shift()
    if (result instanceof Error) throw result
    return typeof result === 'function' ? result() : result
  }
  const requestForUser = (path, options, key) => send(key, path, options)
  const requestForStaff = (role, path, options) => send(role, path, options)
  return { calls, ...runInNewContext(source + '\n;({' + methods.join(',') + '})', { requestForUser, requestForStaff }) }
}

function uploaded(call, actor, path, payload, filePaths) {
  assert.equal(call.identity, actor)
  assert.equal(call.path, path)
  const { data, ...options } = call.options
  assert.deepEqual(options, { method: 'POST', expectedStatus: 200, upload: { name: 'photos[]', filePaths } })
  assert.deepEqual(Object.keys(data), ['payload'])
  assert.deepEqual(JSON.parse(data.payload), payload)
  assert.doesNotMatch(data.payload, /filePath|wxfile|http:|owner|local-only|role_version|attachment/)
}

test('one multipart submission preserves order and binds the local owner without transmitting it', async () => {
  const api = setup(result)
  const receipt = await api.submitAppointmentReviewPhotos(owner, { ...review, content: '  虚构反馈  ' })
  assert.deepEqual(plain(receipt), result)
  assert.ok(Object.isFrozen(receipt) && Object.isFrozen(receipt.issues))
  assert.match(api.reviewPhotoWarning, /病历/)
  uploaded(api.calls[0], owner.owner, 'appointments/' + number + '/review/photos', {
    version: 5, review_version: 0, key: 'initial', rating: 4, photo_count: 0, keep: [], upload_count: 2, content: '虚构反馈',
  }, files)
})

test('replace the second picture, keep just the second, and explicitly remove everything', async () => {
  const api = setup({ ...result, review_version: 2 },
    { ...result, review_version: 2, photo_count: 1 }, { ...result, review_version: 2, photo_count: 0, status: '已公开' })
  const { filePaths, ...form } = { ...review, review_version: 1, key: 'edit', photo_count: 2 }
  await api.submitAppointmentReviewPhotos(owner, { ...form, keep: [1], filePaths: [filePaths[0]] })
  uploaded(api.calls[0], owner.owner, 'appointments/' + number + '/review/photos',
    { ...form, version: 5, keep: [1], upload_count: 1 }, [filePaths[0]])
  for (const [index, keep] of [[1, [2]], [2, []]]) {
    await api.submitAppointmentReviewPhotos(owner, { ...form, keep, filePaths: [] })
    assert.deepEqual(api.calls[index].options, {
      method: 'POST', expectedStatus: 200, data: { ...form, version: 5, keep, upload_count: 0 },
    })
  }
})

test('the final staff round has its own internal correction and received appeal routes', async () => {
  const rejected = { ...result, attempt_no, status: '检测异常', issues: ['第 2 张图片'] }
  const api = setup(rejected, { ...result, attempt_no }, claimed)
  const actual = await api.readStaffReviewPhotoCorrections(staff, { number, attempt_no })
  assert.deepEqual(plain(actual), rejected)
  assert.deepEqual(api.calls[0], { identity: staff, path: 'staff/completed_orders/' + number + '/review/photos',
    options: { expectedStatus: 200, data: { attempt_no } } })
  await api.submitStaffReviewPhotos(staff, { ...target, ...review })
  uploaded(api.calls[1], staff, 'staff/completed_orders/' + number + '/review/photos', {
    version: 5, attempt_no, review_version: 0, key: 'initial', rating: 4, photo_count: 0, keep: [], upload_count: 2,
  }, files)
  assert.deepEqual(plain(await api.appealStaffReviewPhotos(staff, appeal)), claimed)
  uploaded(api.calls[2], staff, 'staff/reviews/' + number + '/appeal/photos',
    { version: 5, attempt_no, review_id: 10, review_version: 1, reason: appeal.reason, upload_count: 1 }, [files[0]])
})

test('invalid selectors, text-only inputs, guessed attachment IDs and remote images do not reach transport', async () => {
  const api = setup()
  for (const extras of [{ owner: '' }, { number: '1' }, { identity: 1 }, { version: -0 }, { version: '1' }]) {
    await assert.rejects(api.submitAppointmentReviewPhotos({ ...owner, ...extras }, review))
  }
  for (const extras of [
    { filePaths: [] }, { filePaths: ['https://example.invalid/a.jpg'] }, { filePaths: Array(1) },
    { filePaths: ['data:image/png;base64,a'] }, { filePaths: [''] }, { filePaths: ['x\0y'] },
    { upload_count: 1 }, { owner: 'local' }, { content: null }, { key: 'a b' }, { key: 'k'.repeat(65) },
    { photo_count: 1 }, { keep: [1] }, { attachment_ids: [5] }, { rating: 6 }, { rating: 0 }, { rating: '5' },
    { review_version: Number.MAX_SAFE_INTEGER }, { version: 1 }, { direction: 2 },
  ]) {
    await assert.rejects(api.submitAppointmentReviewPhotos(owner, { ...review, ...extras }))
  }
  for (const keep of [null, [0], [3], [2, 1], [1, 1], [1, '2'], Array(1)]) {
    await assert.rejects(api.submitAppointmentReviewPhotos(owner, { ...review, review_version: 1, photo_count: 2, keep }))
  }
  for (const extras of [{ attempt_no: 7 }, { user_id: 5 }, { review_id: 0 }, { review_version: 0 },
    { reason: ' ' }, { reason: '1 2 3-4 5 6 7' }, { reason: '长'.repeat(301) }, { filePaths: [] }, { keep: [] }]) {
    await assert.rejects(api.appealStaffReviewPhotos(staff, { ...appeal, ...extras }))
  }
  await assert.rejects(api.submitStaffReviewPhotos(null, { ...target, ...review }))
  await assert.rejects(api.submitStaffReviewPhotos(staff, { ...target, ...review, attempt_no: '1' }))
  await assert.rejects(api.readStaffReviewPhotoCorrections(staff, target))
  assert.equal(api.calls.length, 0)
})

test('a pending review suppresses double taps and preserves the file list and expected order', async () => {
  const wait = delayed(result)
  const api = setup(wait.handler)
  const draft = plain(review), moved = plain(owner)
  const first = api.submitAppointmentReviewPhotos(moved, draft)
  await wait.started
  draft.filePaths.pop()
  moved.number = '111111111111'
  await assert.rejects(api.submitAppointmentReviewPhotos(owner, review), /正在办理/)
  wait.release()
  assert.deepEqual(plain(await first), result)
  assert.equal(api.calls.length, 1)
  assert.deepEqual(api.calls[0].options.upload.filePaths, files)
})

test('a lost response, stale role or oversize batch is never retried silently', async () => {
  const stale = Object.assign(new Error('原身份失效'), { code: 'role_changed' })
  const size = Object.assign(new Error('请压缩'), { statusCode: 422 })
  const api = setup(new Error('offline'), stale, size)
  await assert.rejects(api.submitAppointmentReviewPhotos(owner, review), /未确认/)
  await assert.rejects(api.submitStaffReviewPhotos(staff, { ...target, ...review }), error => error === stale)
  await assert.rejects(api.appealStaffReviewPhotos(staff, appeal), error => error === size)
  assert.equal(api.calls.length, 3)
})

for (const [key, changes] of Object.entries({
  version: { version: 5 }, original: { number: '123456789012' }, receipt: { review_version: 2 },
  count: { photo_count: 1 }, status: { status: '已通过' }, issue: { issues: ['文字'] },
  outOfRange: { status: '检测异常', issues: ['第 3 张图片'] }, duplicate: { status: '检测异常', issues: ['文字', '文字'] },
  leak: { checksum: 'private' }, leakedName: { filename: 'forbidden' }, leakedText: { content: 'unexpected' },
})) {
  test('reject an uncertain buyer receipt ' + key, async () => {
    const api = setup({ ...result, ...changes })
    await assert.rejects(api.submitAppointmentReviewPhotos(owner, review), /未确认/)
    assert.equal(api.calls.length, 1)
  })
}

for (const [key, changes] of Object.entries({
  appeal: { no: null }, attempt: { attempt_no: '111111111111' }, review: { review_id: 11 },
  version: { review_version: 2 }, status: { status: '撤诉' }, count: { photo_count: 0 }, reason: { reason: 'unexpected' },
})) {
  test('reject a mismatched appeal receipt ' + key, async () => {
    await assert.rejects(setup({ ...claimed, ...changes }).appealStaffReviewPhotos(staff, appeal), /未确认/)
  })
}

test('no internal body, attachments, rating or contradictory hints on the correction route', async () => {
  const empty = { ...target, review_version: 0, status: null, photo_count: 0, issues: [] }
  const query = { number, attempt_no }
  const api = setup(empty)
  assert.deepEqual(plain(await api.readStaffReviewPhotoCorrections(staff, query)), empty)
  for (const extras of [{ content: 'x' }, { rating: 4 }, { attachment_ids: [] }, { photo_count: 1 }, { status: '已通过' },
    { status: '检测异常', review_version: 1, issues: ['第 2 张图片'], photo_count: 1 }]) {
    await assert.rejects(setup({ ...empty, ...extras }).readStaffReviewPhotoCorrections(staff, query))
  }
})
