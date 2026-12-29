import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }
const T1 = '2026-12-13T10:00:00.000Z'
const T2 = '2026-12-13T11:00:00.000Z'
const T3 = '2026-12-20T11:00:00.000Z'

function runtimeFor(replies) {
  const rt = accountRuntime('appointment-completion', 'agreeAppointmentEarlyEnd, confirmAppointmentCompletion', replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('executes early agreement and completion independently with strict whitelist projection', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: T1, expected_end_at: T2, extra: 'drop' }),
    ok({ number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: T2, expected_end_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'completed', completed_at: T2, review_due_at: T3, internal: true }),
  ])

  assert.deepEqual(plain(await rt.agreeAppointmentEarlyEnd(TARGET)), {
    number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: T1, expected_end_at: T2,
  })
  assert.equal(rt.calls.length, 1)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/completion/early_agreement$'))
  assert.deepEqual(plain(rt.calls[0].data), { version: 3 })

  assert.deepEqual(plain(await rt.agreeAppointmentEarlyEnd(TARGET)), {
    number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: T2, expected_end_at: T2,
  })
  assert.equal(rt.calls.length, 2)

  assert.deepEqual(plain(await rt.confirmAppointmentCompletion(TARGET)), {
    number: ORDER_NO, version: 4, state: 'completed', completed_at: T2, review_due_at: T3,
  })
  assert.equal(rt.calls.length, 3)
  assert.match(rt.calls[2].url, new RegExp('/appointments/' + ORDER_NO + '/completion/confirm$'))
  assert.deepEqual(plain(rt.calls[2].data), { version: 3 })
  assert.equal(rt.writes.length, 0)
})

test('rejects extra arguments without sending and rejects malformed cross-action or bad-time responses', async () => {
  const extraCalls = runtimeFor([])
  await assert.rejects(() => extraCalls.agreeAppointmentEarlyEnd(TARGET, { force: true }))
  await assert.rejects(() => extraCalls.confirmAppointmentCompletion(TARGET, undefined))
  assert.equal(extraCalls.calls.length, 0)

  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, state: 'in_service', early_agreed_at: T1, expected_end_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'completed', early_agreed_at: T1, expected_end_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: T2, expected_end_at: T1 }),
    ok({ number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: '2026-12-13T10:00:00Z', expected_end_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'in_service', early_agreed_at: T1 }),
    ok({ number: ORDER_NO, version: 3, state: 'completed', completed_at: T2, review_due_at: T3 }),
    ok({ number: ORDER_NO, version: 4, state: 'in_service', completed_at: T2, review_due_at: T3 }),
    ok({ number: ORDER_NO, version: 4, state: 'completed', completed_at: T2, review_due_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'completed', completed_at: T3, review_due_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'completed', completed_at: 'bad', review_due_at: T3 }),
    ok({ number: ORDER_NO, version: 4, state: 'completed', completed_at: T2 }),
  ])

  for (let i = 0; i < 5; i += 1) {
    await assert.rejects(() => rt.agreeAppointmentEarlyEnd(TARGET))
  }
  for (let i = 0; i < 6; i += 1) {
    await assert.rejects(() => rt.confirmAppointmentCompletion(TARGET))
  }
  assert.equal(rt.writes.length, 0)
})

test('does not auto-retry on server errors and preserves original target version against mid-flight mutation', async () => {
  const errRt = runtimeFor([
    { statusCode: 500, data: { code: 'server_error' } },
    { statusCode: 409, data: { code: 'conflict' } },
  ])
  await assert.rejects(() => errRt.agreeAppointmentEarlyEnd(TARGET))
  assert.equal(errRt.calls.length, 1)
  await assert.rejects(() => errRt.confirmAppointmentCompletion(TARGET))
  assert.equal(errRt.calls.length, 2)

  const mutableTarget = { owner: 'a', number: ORDER_NO, version: 3 }
  const gate = delayed(ok({ number: ORDER_NO, version: 3, state: 'in_service', early_agreed_at: T1, expected_end_at: T2 }))
  const mutRt = runtimeFor([gate.handler])
  const pending = mutRt.agreeAppointmentEarlyEnd(mutableTarget)
  await gate.started
  mutableTarget.version = 0
  gate.release()
  await assert.rejects(() => pending)
  assert.equal(mutRt.calls.length, 1)
  assert.equal(mutRt.writes.length, 0)
})

test('rejects wrong owner target and late response after account switch', async () => {
  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.confirmAppointmentCompletion({ ...TARGET, owner: 'b' }))
  assert.equal(wrongOwner.calls.length, 0)

  const gate = delayed(ok({ number: ORDER_NO, version: 4, state: 'completed', completed_at: T2, review_due_at: T3 }))
  const switching = runtimeFor([gate.handler])
  const pending = switching.confirmAppointmentCompletion(TARGET)
  await gate.started
  switching.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(() => pending)
  assert.equal(switching.writes.length, 0)
})
