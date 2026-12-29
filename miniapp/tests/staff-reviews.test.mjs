import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import test from 'node:test'
import assert from 'node:assert/strict'

const source = readFileSync(new URL('../request/staff-reviews.js', import.meta.url), 'utf8')
  .replace("import { requestForStaff } from '../store/session.js'", '').replace(/^export /gm, '')
const plain = value => JSON.parse(JSON.stringify(value))
const role = Object.freeze({ role: 'staff', role_version: 'a'.repeat(64), status: 1, can_enter: true })
const target = { number: '001234567891', attempt_no: '000123456789' }
const reference = { ...target, version: 8 }
const completed = { ...reference, service_name: '陪同问诊', id: 25, completed_at: '2027-01-05T09:00:00.000Z' }
const submitted = { ...reference, review_version: 1, status: '待检测', issues: [] }
const submitInput = { ...reference, review_version: 0, key: 'text-a', rating: 5, content: '  服务过程  ' }
const claim = { ...reference, review_id: 9, review_version: 1, reason: '  申请复核  ' }
const review = { version: 1, rating: 4, content: '公开评价', photo_count: 2 }
const appeal = {
  no: '123456789000', version: 1, status: 'pending', photo_count: 0,
  submitted_at: '2027-01-06T12:00:00.000Z', accepted_at: null, closed_at: null, reply: null,
}
const received = { ...reference, review_id: 9, review, appeal: null }
const receipt = { ...reference, review_id: 9, appeal }
const page = (...items) => ({ items, next_before_id: null })

function runtime(...replies) {
  const calls = []
  const api = runInNewContext(source + '\n;({ readCompletedStaffOrders, readStaffReviews, readStaffOrderReview, ' +
    'readReceivedReview, submitStaffOrderReview, appealStaffReview })', {
    requestForStaff(identity, path, options) {
      calls.push({ identity, path, options: plain(options) })
      const next = replies.shift()
      return typeof next === 'function' ? next() : next
    },
  })
  return { ...api, calls }
}

test('completed orders and public reviews share the order cursor, with only approved fields returned', async () => {
  const rows = Array.from({ length: 20 }, (_, i) => ({ ...completed, id: 25 - i, number: String(i + 1).padStart(12, '0') }))
  const result = { items: rows, next_before_id: 6 }
  const rt = runtime({ ...result, items: rows.map(row => ({ ...row, patient: 'drop', contact: 'drop' })) },
    page(), page({ ...completed, ...received, review: { ...review, photos: [1, 2] }, user_id: 7 }))
  assert.deepEqual(plain(await rt.readCompletedStaffOrders(role)), result)
  assert.deepEqual(plain(await rt.readCompletedStaffOrders(role, 6)), page())
  assert.deepEqual(plain(await rt.readStaffReviews(role, 30)), page({ ...completed, ...received }))
  assert.deepEqual(rt.calls, [
    { identity: role, path: 'staff/completed_orders', options: { expectedStatus: 200 } },
    { identity: role, path: 'staff/completed_orders', options: { data: { before_id: 6 }, expectedStatus: 200 } },
    { identity: role, path: 'staff/reviews', options: { data: { before_id: 30 }, expectedStatus: 200 } },
  ])
  for (const call of rt.calls) assert.equal(call.identity, role)
})

test('malformed or duplicated page entries cannot be appended or used as another cursor', async () => {
  const invalid = [null, {}, page(null), { items: [completed], next_before_id: 25 }, page(completed, completed),
    page(completed, { ...completed, id: 24 }), page({ ...completed, id: 26 }), page({ ...completed, service_name: '' }),
    page({ ...completed, completed_at: '2027-02-29T09:00:00.000Z' }), page({ ...completed, version: '5' }),
    page({ ...completed, attempt_no: 123456789012 }), page({ ...completed, number: 'abc' }), page(...Array(21).fill(completed))]
  const rt = runtime(...invalid, page(completed))
  for (const _ of invalid) await assert.rejects(rt.readCompletedStaffOrders(role, 26))
  await assert.rejects(rt.readStaffReviews(role))
  for (const cursor of [0, -1, '2', 1.1, 2 ** 53]) await assert.rejects(rt.readStaffReviews(role, cursor))
  assert.equal(rt.calls.length, invalid.length + 1)
})

test('the author never receives internal stars, text, attachments or contact details', async () => {
  const resting = Object.freeze({ ...role, status: 4 })
  const empty = { ...reference, review_version: 0, status: null, issues: [] }
  const rejected = { ...submitted, status: '检测异常', issues: ['文字', '第 2 张图片'] }
  const rt = runtime(empty, { ...submitted, content: 'drop', rating: 5, order_id: 7, phone: 'drop' },
    { ...rejected, photos: [3], content: 'drop' }, { ...submitted, status: '已通过' })
  assert.deepEqual(plain(await rt.readStaffOrderReview(resting, target)), empty)
  assert.deepEqual(plain(await rt.submitStaffOrderReview(resting, submitInput)), submitted)
  assert.deepEqual(plain(await rt.readStaffOrderReview(resting, target)), rejected)
  await rt.submitStaffOrderReview(resting, { ...submitInput, content: ' ' })
  const path = 'staff/completed_orders/' + target.number + '/review'
  const data = { attempt_no: target.attempt_no, key: 'text-a', rating: 5, version: 8, review_version: 0 }
  assert.equal(rt.calls[0].identity, resting)
  assert.deepEqual(rt.calls[0], { identity: resting, path, options: { expectedStatus: 200, data: { attempt_no: target.attempt_no } } })
  assert.deepEqual(rt.calls[1], { identity: resting, path, options: { expectedStatus: 200, method: 'POST', data: { ...data, content: '服务过程' } } })
  assert.deepEqual(rt.calls[3].options.data, data)
})

test('current public edition and original appeal remain separate through closure or hiding', async () => {
  const processing = { ...appeal, status: 'processing', accepted_at: '2027-01-07T12:00:00.000Z' }
  const closed = { ...processing, status: 'closed', closed_at: '2027-01-08T12:00:00.000Z', reply: '已核实' }
  const edited = { ...received, review: { ...review, version: 2 }, appeal: processing }
  const hidden = { ...received, review: null, appeal: closed }
  const rt = runtime(received, { ...receipt, appeal: { ...appeal, reason: 'drop' } }, edited,
    { ...hidden, appeal: { ...closed, basis: 'drop', attachment_ids: [1] }, history: [review] }, { ...receipt, appeal: closed })
  assert.deepEqual(plain(await rt.readReceivedReview(role, target)), received)
  assert.deepEqual(plain(await rt.appealStaffReview(role, claim)), receipt)
  assert.deepEqual(plain(await rt.readReceivedReview(role, target)), edited)
  assert.deepEqual(plain(await rt.readReceivedReview(role, target)), hidden)
  assert.deepEqual(plain(await rt.appealStaffReview(role, claim)), { ...receipt, appeal: closed })
  const path = 'staff/reviews/' + target.number
  assert.deepEqual(rt.calls[0], { identity: role, path, options: { expectedStatus: 200, data: { attempt_no: target.attempt_no } } })
  assert.deepEqual(rt.calls[1], { identity: role, path: path + '/appeal', options: { expectedStatus: 200, method: 'POST',
    data: { version: 8, attempt_no: target.attempt_no, review_id: 9, review_version: 1, reason: '申请复核' } } })
})

test('invalid roles and spoofed order, review or appeal fields are not sent', async () => {
  const rt = runtime()
  for (const changed of [null, { role: 'user' }, { status: 3 }, { can_enter: false }, { role_version: 'stale' }]) {
    const identity = changed === null ? null : { ...role, ...changed }
    await assert.rejects(rt.readCompletedStaffOrders(identity))
    await assert.rejects(rt.appealStaffReview(identity, claim))
  }
  for (const invalid of [null, [], { ...target, user_id: 1 }, { ...target, attempt_no: 1 }, { ...target, number: '../bad' }]) {
    await assert.rejects(rt.readReceivedReview(role, invalid))
    await assert.rejects(rt.readStaffOrderReview(role, invalid))
  }
  for (const patch of [{ key: 'bad key' }, { key: '' }, { key: 'a'.repeat(65) }, { rating: 6 }, { rating: 0 },
    { rating: 1.1 }, { content: null }, { version: -0 }, { review_version: -1 }, { review_version: Number.MAX_SAFE_INTEGER },
    { photos: [] }, { direction: 1 }, { taker_id: 1 }, { role_version: role.role_version }]) {
    await assert.rejects(rt.submitStaffOrderReview(role, { ...submitInput, ...patch }))
  }
  for (const patch of [{ reason: '' }, { reason: '123 456-7' }, { reason: '补'.repeat(301) }, { review_id: '1' },
    { review_version: 0 }, { photo_count: 1 }, { number: null }, { attempt_no: target.number + '0' }, { version: 2 ** 53 }]) {
    await assert.rejects(rt.appealStaffReview(role, { ...claim, ...patch }))
  }
  await assert.rejects(rt.appealStaffReview(role, claim, 'unexpected'))
  assert.equal(rt.calls.length, 0)
})

test('a stale round, mismatched review or inconsistent status never confirms a result', async () => {
  for (const patch of [{ number: '111122223333' }, { attempt_no: '111122223333' }, { version: 7 }, { review_version: 2 },
    { status: '已公开' }, { status: '检测异常' }, { issues: ['内部文字'] }, { issues: ['文字'] }]) {
    const rt = runtime({ ...submitted, ...patch })
    await assert.rejects(rt.submitStaffOrderReview(role, submitInput), /结果未确认/)
    assert.equal(rt.calls.length, 1)
  }
  for (const patch of [{ review_id: 10 }, { appeal: null }, { appeal: { ...appeal, version: 2 } },
    { appeal: { ...appeal, status: 'closed' } }, { appeal: { ...appeal, photo_count: 1 } }]) {
    await assert.rejects(runtime({ ...receipt, ...patch }).appealStaffReview(role, claim), /结果未确认/)
  }
  for (const patch of [{ review: null }, { review: { ...review, rating: 0 } }, { review: { ...review, content: 7 } },
    { appeal: { ...appeal, version: 2 } }, { appeal: { ...appeal, reply: '提前泄露' } },
    { appeal: { ...appeal, status: 'processing', accepted_at: '2027-01-05T09:00:00.000Z' } }]) {
    await assert.rejects(runtime({ ...received, ...patch }).readReceivedReview(role, target))
  }
})

test('role changes in flight discard reads and writes, double taps do not race and errors never replay', async () => {
  let release
  const waiting = new Promise(resolve => { release = resolve })
  const changed = { ...role }
  const rt = runtime(waiting, waiting, () => { throw new Error('network') }, () => { throw { statusCode: 409, code: 'role_changed' } })
  const first = rt.submitStaffOrderReview(changed, submitInput)
  const read = rt.readStaffOrderReview(changed, target)
  await assert.rejects(rt.appealStaffReview(changed, claim), /正在办理/)
  assert.equal(rt.calls.length, 2)
  changed.role_version = 'b'.repeat(64)
  release(submitted)
  await Promise.all([assert.rejects(first, /结果未确认/), assert.rejects(read, /身份已切换/)])
  await assert.rejects(rt.submitStaffOrderReview(role, submitInput), /结果未确认/)
  await assert.rejects(rt.appealStaffReview(role, claim), error => error.statusCode === 409 && error.code === 'role_changed')
  assert.equal(rt.calls.length, 4)
})
