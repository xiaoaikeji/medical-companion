import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }

function runtimeFor(replies) {
  const rt = accountRuntime('appointment-reviews', 'submitAppointmentReview', replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('submits buyer review across statuses with strict filtering and content omission', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '待检测', edits: 0, warning: 'drop' }),
    ok({ number: ORDER_NO, version: 4, review_version: 2, rating: 4, status: '已公开', edits: 1, id: 9 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 3, status: '检测异常', edits: 0 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 1, status: '已隐藏', edits: 0 }),
  ])

  assert.deepEqual(plain(await rt.submitAppointmentReview(TARGET, { review_version: 0, key: 'Rev_1-a', rating: 5, content: '  准时耐心  ' })),
    { number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '待检测', edits: 0 })
  assert.deepEqual(plain(await rt.submitAppointmentReview(TARGET, { review_version: 1, key: 'Rev_2-a', rating: 4, content: '   ' })),
    { number: ORDER_NO, version: 4, review_version: 2, rating: 4, status: '已公开', edits: 1 })
  assert.deepEqual(plain(await rt.submitAppointmentReview(TARGET, { review_version: 0, key: 'Rev_3-a', rating: 3 })),
    { number: ORDER_NO, version: 3, review_version: 1, rating: 3, status: '检测异常', edits: 0 })
  assert.deepEqual(plain(await rt.submitAppointmentReview(TARGET, { review_version: 0, key: 'Rev_4-a', rating: 1 })),
    { number: ORDER_NO, version: 3, review_version: 1, rating: 1, status: '已隐藏', edits: 0 })

  assert.equal(rt.calls.length, 4)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/review$'))
  assert.deepEqual(plain(rt.calls[0].data), { version: 3, review_version: 0, key: 'Rev_1-a', rating: 5, content: '准时耐心' })
  assert.deepEqual(plain(rt.calls[1].data), { version: 3, review_version: 1, key: 'Rev_2-a', rating: 4 })
  assert.deepEqual(plain(rt.calls[2].data), { version: 3, review_version: 0, key: 'Rev_3-a', rating: 3 })
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid review inputs before sending', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.submitAppointmentReview(TARGET, { review_version: 0, key: 'k1', rating: 5 }, null))
  const badDetails = [
    null,
    { review_version: 0, key: 'k1' },
    { review_version: 0, key: 'k1', rating: 5, photos: [] },
    { review_version: 0, key: 'k1', rating: 5, direction: 1 },
    { review_version: -0, key: 'k1', rating: 5 },
    { review_version: -1, key: 'k1', rating: 5 },
    { review_version: 1.5, key: 'k1', rating: 5 },
    { review_version: '0', key: 'k1', rating: 5 },
    { review_version: Number.MAX_SAFE_INTEGER, key: 'k1', rating: 5 },
    { review_version: 0, key: '', rating: 5 },
    { review_version: 0, key: 'a b', rating: 5 },
    { review_version: 0, key: 'a.b', rating: 5 },
    { review_version: 0, key: '键1', rating: 5 },
    { review_version: 0, key: 'k'.repeat(65), rating: 5 },
    { review_version: 0, key: 'k1', rating: 0 },
    { review_version: 0, key: 'k1', rating: 6 },
    { review_version: 0, key: 'k1', rating: 4.5 },
    { review_version: 0, key: 'k1', rating: '5' },
    { review_version: 0, key: 'k1', rating: 5, content: null },
    { review_version: 0, key: 'k1', rating: 5, content: 123 },
  ]
  for (const details of badDetails) {
    await assert.rejects(() => rt.submitAppointmentReview(TARGET, details))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed review responses', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, review_version: 0, rating: 5, status: '已公开', edits: 0 }),
    ok({ number: ORDER_NO, version: 3, review_version: 2, rating: 5, status: '已公开', edits: 0 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 4, status: '已公开', edits: 0 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '未知', edits: 0 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: -0 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: -1 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: 2 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: 1 }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: '0' }),
    ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开' }),
  ])
  for (let i = 0; i < 10; i += 1) {
    await assert.rejects(() => rt.submitAppointmentReview(TARGET, { review_version: 0, key: 'k1', rating: 5 }))
  }
  assert.equal(rt.writes.length, 0)
})

test('pins the owner and submitted review across async changes without retrying a failed write', async () => {
  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.submitAppointmentReview({ ...TARGET, owner: 'b' }, { review_version: 0, key: 'k1', rating: 5 }))
  assert.equal(wrongOwner.calls.length, 0)

  const mutatedBad = { review_version: 0, key: 'k1', rating: 5 }
  const badGate = delayed(ok({ number: ORDER_NO, version: 3, review_version: 2, rating: 4, status: '已公开', edits: 0 }))
  const badMutRt = runtimeFor([badGate.handler])
  const badPending = badMutRt.submitAppointmentReview(TARGET, mutatedBad)
  await badGate.started
  mutatedBad.review_version = 1
  mutatedBad.rating = 4
  badGate.release()
  await assert.rejects(() => badPending)

  const mutatedGood = { review_version: 0, key: 'k1', rating: 5 }
  const goodGate = delayed(ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: 0 }))
  const goodMutRt = runtimeFor([goodGate.handler])
  const goodPending = goodMutRt.submitAppointmentReview(TARGET, mutatedGood)
  await goodGate.started
  mutatedGood.review_version = 9
  mutatedGood.rating = 1
  goodGate.release()
  assert.deepEqual(plain(await goodPending), { number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: 0 })

  const switchGate = delayed(ok({ number: ORDER_NO, version: 3, review_version: 1, rating: 5, status: '已公开', edits: 0 }))
  const switching = runtimeFor([switchGate.handler])
  const pendingSwitch = switching.submitAppointmentReview(TARGET, { review_version: 0, key: 'k1', rating: 5 })
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => pendingSwitch)
  assert.equal(switching.writes.length, 0)

  const errRt = runtimeFor([new Error('offline'), { statusCode: 500, data: { code: 'server_error' } }])
  await assert.rejects(() => errRt.submitAppointmentReview(TARGET, { review_version: 0, key: 'k1', rating: 5 }))
  assert.equal(errRt.calls.length, 1)
  await assert.rejects(() => errRt.submitAppointmentReview(TARGET, { review_version: 0, key: 'k1', rating: 5 }))
  assert.equal(errRt.calls.length, 2)
})
