import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const TIME = '2026-12-13T01:00:00.000Z'
const LATER_TIME = '2026-12-13T02:00:00.000Z'

const runtimeFor = (replies, saved, pageApp, options) =>
  accountRuntime('appointment-progress', 'readAppointmentMaterials, readAppointmentCompletion', replies, saved, pageApp, options)

test('projects materials and completion with strict whitelist non-mutation and no writes', async () => {
  const required = [1, 2]
  const missing = [1]
  const pending = [1, 2]
  const materialPayload = {
    number: ORDER_NO, version: 0, progress: 'missing', required, missing, pending, due_at: TIME,
    operator_id: 9, attachment_ids: ['a1'],
  }
  const emptyMaterials = { number: ORDER_NO, version: 2, progress: 'none', required: [], missing: [], pending: [], due_at: null }
  const pendingCompletion = {
    number: ORDER_NO, version: 1, state: 'pending_completion', label: '待用户确认完成',
    ended_at: TIME, due_at: null, completed_at: null, review_due_at: null,
    after_sales: false, paused: true, internal_note: 'hidden',
  }
  const finishedCompletion = {
    number: ORDER_NO, version: 3, state: 'completed', label: '已完成',
    ended_at: TIME, due_at: null, completed_at: LATER_TIME, review_due_at: LATER_TIME,
    after_sales: true, paused: false,
  }
  const earlyCompletion = {
    number: ORDER_NO, version: 4, state: 'completed', label: '提前结束，已处理',
    ended_at: TIME, due_at: null, completed_at: LATER_TIME, review_due_at: LATER_TIME,
    after_sales: true, paused: false,
  }

  const runtime = runtimeFor([
    ok(materialPayload),
    ok(emptyMaterials),
    ok(pendingCompletion),
    ok(finishedCompletion),
    ok(earlyCompletion),
  ])

  const projected = await runtime.readAppointmentMaterials(ORDER_NO)
  assert.deepEqual(plain(projected), {
    number: ORDER_NO, version: 0, progress: 'missing', required: [1, 2], missing: [1], pending: [1, 2], due_at: TIME,
  })
  projected.required.push(99)
  assert.deepEqual(required, [1, 2])
  assert.deepEqual(missing, [1])
  assert.deepEqual(pending, [1, 2])

  assert.deepEqual(plain(await runtime.readAppointmentMaterials(ORDER_NO)), emptyMaterials)
  assert.deepEqual(plain(await runtime.readAppointmentCompletion(ORDER_NO)), {
    number: ORDER_NO, version: 1, state: 'pending_completion', label: '待用户确认完成',
    ended_at: TIME, due_at: null, completed_at: null, review_due_at: null,
    after_sales: false, paused: true,
  })
  assert.deepEqual(plain(await runtime.readAppointmentCompletion(ORDER_NO)), finishedCompletion)
  assert.deepEqual(plain(await runtime.readAppointmentCompletion(ORDER_NO)), earlyCompletion)

  assert.equal(runtime.calls.length, 5)
  assert.match(runtime.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/materials$'))
  assert.match(runtime.calls[2].url, new RegExp('/appointments/' + ORDER_NO + '/completion$'))
  for (const call of runtime.calls) {
    assert.ok(call.data === undefined || Object.keys(call.data).length === 0)
  }
  assert.equal(runtime.writes.length, 0)
})

test('rejects invalid numbers without sending requests malformed payloads and server errors', async () => {
  const invalidCalls = runtimeFor([])
  for (const bad of ['', '123', '20261213000a', '2026121300001', 202612130001, null]) {
    await assert.rejects(() => invalidCalls.readAppointmentMaterials(bad), /预约编号无效/)
    await assert.rejects(() => invalidCalls.readAppointmentCompletion(bad), /预约编号无效/)
  }
  assert.equal(invalidCalls.calls.length, 0)

  const baseMaterials = { number: ORDER_NO, version: 0, progress: 'missing', required: [1, 2], missing: [1], pending: [2], due_at: TIME }
  const { due_at: _da, ...noDueAt } = baseMaterials
  const badMaterials = [
    { ...baseMaterials, number: '202612139999' },
    (({ number: _, ...rest }) => rest)(baseMaterials),
    { ...baseMaterials, version: -1 },
    { ...baseMaterials, version: -0 },
    { ...baseMaterials, version: 1.5 },
    { ...baseMaterials, version: '0' },
    { ...baseMaterials, version: Number.MAX_SAFE_INTEGER + 1 },
    { ...baseMaterials, progress: 'done' },
    { ...baseMaterials, progress: 'ready' },
    { ...baseMaterials, progress: 'none', missing: [], pending: [] },
    { ...baseMaterials, progress: 'consent', missing: [], pending: [] },
    { ...baseMaterials, progress: 'waiting' },
    { ...baseMaterials, missing: [] },
    { ...baseMaterials, required: '12' },
    { ...baseMaterials, required: new Array(1) },
    { ...baseMaterials, required: [0] },
    { ...baseMaterials, required: [3] },
    { ...baseMaterials, required: ['1'] },
    { ...baseMaterials, required: [1, 1] },
    { ...baseMaterials, required: [1], missing: [2], pending: [] },
    { ...baseMaterials, required: [1], pending: [2] },
    { ...baseMaterials, due_at: '2026-12-13T01:00:00Z' },
    noDueAt,
  ]
  const materialsRuntime = runtimeFor(badMaterials.map(ok))
  for (let i = 0; i < badMaterials.length; i += 1) {
    await assert.rejects(() => materialsRuntime.readAppointmentMaterials(ORDER_NO), /预约材料进度未获确认/)
  }

  const baseCompletion = {
    number: ORDER_NO, version: 1, state: 'pending_completion', label: '待用户确认完成',
    ended_at: TIME, due_at: LATER_TIME, completed_at: null, review_due_at: null, after_sales: false, paused: false,
  }
  const { paused: _p, ...noPaused } = baseCompletion
  const badCompletions = [
    { ...baseCompletion, number: '202612139999' },
    { ...baseCompletion, version: -1 },
    { ...baseCompletion, state: 'serving' },
    { ...baseCompletion, state: 'toString' },
    { ...baseCompletion, label: '已完成' },
    { ...baseCompletion, state: 'completed', label: '待用户确认完成' },
    { ...baseCompletion, ended_at: '2026-02-30T01:00:00.000Z' },
    { ...baseCompletion, ended_at: null },
    { ...baseCompletion, paused: true },
    { ...baseCompletion, due_at: null },
    { ...baseCompletion, review_due_at: LATER_TIME },
    { ...baseCompletion, review_due_at: 123 },
    { ...baseCompletion, after_sales: 0 },
    { ...baseCompletion, after_sales: true },
    { ...baseCompletion, completed_at: TIME },
    { ...baseCompletion, state: 'completed', label: '已完成', after_sales: true, due_at: null },
    { ...baseCompletion, state: 'completed', label: '已完成', completed_at: LATER_TIME, after_sales: true, paused: true, due_at: null },
    { ...baseCompletion, state: 'completed', label: '已完成', ended_at: LATER_TIME, completed_at: TIME, after_sales: true, due_at: null },
    { ...baseCompletion, paused: 'false' },
    noPaused,
  ]
  const completionRuntime = runtimeFor(badCompletions.map(ok))
  for (let i = 0; i < badCompletions.length; i += 1) {
    await assert.rejects(() => completionRuntime.readAppointmentCompletion(ORDER_NO), /服务完成进度未获确认/)
  }

  const errors = runtimeFor([
    { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'appointment_mismatch' } },
  ])
  await assert.rejects(() => errors.readAppointmentMaterials(ORDER_NO))
  await assert.rejects(() => errors.readAppointmentCompletion(ORDER_NO))
  assert.equal(errors.writes.length, 0)
})

test('blocks guest preview wrong app and late responses after account app or signOut changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readAppointmentMaterials(ORDER_NO), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtimeFor([], credential('a'), 'testA', { demo: true })
  await assert.rejects(() => preview.readAppointmentCompletion(ORDER_NO), /预览模式不支持读取/)
  assert.equal(preview.calls.length, 0)

  const wrongApp = runtimeFor([], credential('a'), 'testB')
  await assert.rejects(() => wrongApp.readAppointmentMaterials(ORDER_NO), /应用已切换/)
  assert.equal(wrongApp.calls.length, 0)

  const materialReply = { number: ORDER_NO, version: 0, progress: 'none', required: [], missing: [], pending: [], due_at: null }
  const switchGate = delayed(ok(materialReply))
  const switching = runtimeFor([switchGate.handler])
  switching.profile.value = { user_no: 'a' }
  const switchReq = switching.readAppointmentMaterials(ORDER_NO)
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const completionReply = {
    number: ORDER_NO, version: 1, state: 'completed', label: '已完成',
    ended_at: TIME, due_at: null, completed_at: TIME, review_due_at: LATER_TIME, after_sales: true, paused: false,
  }
  const appGate = delayed(ok(completionReply))
  const changingApp = runtimeFor([appGate.handler])
  const appReq = changingApp.readAppointmentCompletion(ORDER_NO)
  await appGate.started
  changingApp.app.value = 'testB'
  appGate.release()
  await assert.rejects(() => appReq, /应用已切换/)

  const signOutGate = delayed(ok(completionReply))
  const signingOut = runtimeFor([signOutGate.handler])
  const outReq = signingOut.readAppointmentCompletion(ORDER_NO)
  await signOutGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  signOutGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
