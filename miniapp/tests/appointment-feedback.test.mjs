import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const NUMBER = '202612130001'
const CLAIM_NO = '202612130002'
const TIME = '2026-12-13T01:00:00.000Z'

const runtimeFor = (replies, saved, pageApp, options) =>
  accountRuntime('appointment-feedback', 'readAppointmentReview, readAppointmentComplaints', replies, saved, pageApp, options)

test('projects review and complaints with strict whitelist and no writes', async () => {
  const unreviewed = { number: NUMBER, version: 0, due_at: TIME, review: null, warning: 'secret', id: 9 }
  const reviewed = {
    number: NUMBER,
    version: 2,
    due_at: TIME,
    warning: 'secret',
    review: {
      rating: 5,
      content: '准时耐心',
      status: '已公开',
      edits: 1,
      edit_until: TIME,
      photo_count: 2,
      issues: ['文字'],
      message: null,
      photos: ['p1', 'p2'],
      internal_note: 'hidden',
    },
  }
  const emptyComplaints = { number: NUMBER, items: [], debug: true }
  const complaints = {
    number: NUMBER,
    items: [{
      no: CLAIM_NO,
      type: '服务过程',
      version: 2,
      order_version: 4,
      status: 'processing',
      description: '希望核对到场时间',
      submitted_at: TIME,
      respond_by: TIME,
      resolve_by: TIME,
      withdrawn_at: null,
      closed_at: null,
      order_no: NUMBER,
      attachment_ids: ['a1'],
      internal_note: 'hidden',
      first_reply_at: TIME,
      feedback_at: TIME,
      updates: [
        { step: 'reply', at: TIME, reply: '已核对', next_step: null, operator_id: 7 },
        { step: 'progress', at: TIME, reply: null, next_step: '明天回访' },
        { step: 'withdrawn', at: TIME, reply: null, next_step: null },
      ],
    }],
  }

  const runtime = runtimeFor([ok(unreviewed), ok(reviewed), ok(emptyComplaints), ok(complaints)])
  assert.deepEqual(plain(await runtime.readAppointmentReview(NUMBER)), {
    number: NUMBER, version: 0, due_at: TIME, review: null,
  })
  assert.deepEqual(plain(await runtime.readAppointmentReview(NUMBER)), {
    number: NUMBER,
    version: 2,
    due_at: TIME,
    review: {
      rating: 5, content: '准时耐心', status: '已公开', edits: 1,
      edit_until: TIME, photo_count: 2, issues: ['文字'], message: null,
    },
  })
  assert.deepEqual(plain(await runtime.readAppointmentComplaints(NUMBER)), { number: NUMBER, items: [] })
  assert.deepEqual(plain(await runtime.readAppointmentComplaints(NUMBER)), {
    number: NUMBER,
    items: [{
      no: CLAIM_NO,
      type: '服务过程',
      version: 2,
      order_version: 4,
      status: 'processing',
      description: '希望核对到场时间',
      submitted_at: TIME,
      respond_by: TIME,
      resolve_by: TIME,
      withdrawn_at: null,
      closed_at: null,
      updates: [
        { step: 'reply', at: TIME, reply: '已核对', next_step: null },
        { step: 'progress', at: TIME, reply: null, next_step: '明天回访' },
        { step: 'withdrawn', at: TIME, reply: null, next_step: null },
      ],
    }],
  })

  assert.equal(runtime.calls.length, 4)
  assert.match(runtime.calls[0].url, new RegExp('/appointments/' + NUMBER + '/review$'))
  assert.match(runtime.calls[2].url, new RegExp('/appointments/' + NUMBER + '/complaints$'))
  assert.equal(runtime.writes.length, 0)
})

test('rejects invalid numbers malformed payloads and server errors', async () => {
  const invalidCalls = runtimeFor([])
  for (const bad of ['', '123', '20261213000a', 202612130001, null]) {
    await assert.rejects(() => invalidCalls.readAppointmentReview(bad), /编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentComplaints(bad), /编号无效/)
  }
  assert.equal(invalidCalls.calls.length, 0)

  const sparseIssues = new Array(1)
  const baseReview = { rating: 5, content: null, status: '已公开', edits: 0, edit_until: null, photo_count: 0, issues: [], message: null }
  const badReviews = [
    { number: '202612139999', version: 0, due_at: TIME, review: null },
    { number: NUMBER, version: 0, due_at: TIME, review: baseReview },
    { number: NUMBER, version: 1, due_at: TIME, review: null },
    { number: NUMBER, version: 1, due_at: '2026-12-13T09:00:00', review: baseReview },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, rating: 6 } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, status: '未知' } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, edits: 2 } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, edits: -0 } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, photo_count: -1 } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, issues: [''] } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, issues: sparseIssues } },
    { number: NUMBER, version: 1, due_at: TIME, review: { ...baseReview, content: 123 } },
  ]
  const reviewRuntime = runtimeFor(badReviews.map(ok))
  for (let i = 0; i < badReviews.length; i += 1) {
    await assert.rejects(() => reviewRuntime.readAppointmentReview(NUMBER), /预约评价未获确认/)
  }

  const sparseUpdates = new Array(1)
  const baseItem = {
    no: CLAIM_NO, type: '服务过程', version: 1, order_version: 2, status: 'pending',
    description: '核对到场时间', submitted_at: TIME, respond_by: TIME, resolve_by: TIME,
    withdrawn_at: null, closed_at: null, updates: [],
  }
  const badComplaints = [
    { number: '202612139999', items: [] },
    { number: NUMBER, items: new Array(1) },
    { number: NUMBER, items: [baseItem, baseItem] },
    { number: NUMBER, items: [{ ...baseItem, no: 'bad' }] },
    { number: NUMBER, items: [{ ...baseItem, type: '其他类型' }] },
    { number: NUMBER, items: [{ ...baseItem, status: 'open' }] },
    { number: NUMBER, items: [{ ...baseItem, version: -1 }] },
    { number: NUMBER, items: [{ ...baseItem, order_version: -0 }] },
    { number: NUMBER, items: [{ ...baseItem, description: '  ' }] },
    { number: NUMBER, items: [{ ...baseItem, submitted_at: 'bad' }] },
    { number: NUMBER, items: [{ ...baseItem, withdrawn_at: 1 }] },
    { number: NUMBER, items: [{ ...baseItem, updates: sparseUpdates }] },
    { number: NUMBER, items: [{ ...baseItem, updates: [{ step: 'unknown', at: TIME, reply: null, next_step: null }] }] },
    { number: NUMBER, items: [{ ...baseItem, updates: [{ step: 'reply', at: TIME, reply: 1, next_step: null }] }] },
  ]
  const complaintRuntime = runtimeFor(badComplaints.map(ok))
  for (let i = 0; i < badComplaints.length; i += 1) {
    await assert.rejects(() => complaintRuntime.readAppointmentComplaints(NUMBER), /投诉进度未获确认/)
  }

  const errors = runtimeFor([
    { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'appointment_mismatch' } },
  ])
  await assert.rejects(() => errors.readAppointmentReview(NUMBER))
  await assert.rejects(() => errors.readAppointmentComplaints(NUMBER))
  assert.equal(errors.writes.length, 0)
})

test('blocks guest preview wrong app and late responses after session changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readAppointmentReview(NUMBER), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readAppointmentComplaints(NUMBER), /预览模式/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readAppointmentReview(NUMBER), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const switchGate = delayed(ok({ number: NUMBER, version: 0, due_at: TIME, review: null }))
  const switching = runtimeFor([switchGate.handler])
  switching.profile.value = { user_no: 'a' }
  const switchReq = switching.readAppointmentReview(NUMBER)
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const signOutGate = delayed(ok({ number: NUMBER, items: [] }))
  const signingOut = runtimeFor([signOutGate.handler])
  const outReq = signingOut.readAppointmentComplaints(NUMBER)
  await signOutGate.started
  await signingOut.signOut()
  const signedOutStorage = plain(signingOut.writes)
  signOutGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.equal(signingOut.signedIn.value, false)
  assert.deepEqual(plain(signingOut.writes), signedOutStorage)

  const appGate = delayed(ok({ number: NUMBER, version: 0, due_at: TIME, review: null }))
  const changingApp = runtimeFor([appGate.handler])
  const appReq = changingApp.readAppointmentReview(NUMBER)
  await appGate.started
  changingApp.app.value = 'testB'
  appGate.release()
  await assert.rejects(() => appReq, /应用已切换/)
})
