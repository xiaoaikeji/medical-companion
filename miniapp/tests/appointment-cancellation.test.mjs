import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }
const T1 = '2026-12-13T10:00:00.000Z'
const T2 = '2026-12-13T10:05:00.000Z'

function runtimeFor(replies) {
  const rt = accountRuntime('appointment-cancellation', 'cancelAppointment', replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('cancels appointment with strict payload omission and whitelist projection', async () => {
  const emojis300 = '😀'.repeat(300)
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 4, state: 'closing', requested_at: T1, closed_at: null, refunded: true }),
    ok({ number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: T1, internal: 'drop' }),
    ok({ number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: T2 }),
  ])

  assert.deepEqual(plain(await rt.cancelAppointment(TARGET, { reason: 'time' })), {
    number: ORDER_NO, version: 4, state: 'closing', requested_at: T1, closed_at: null,
  })
  assert.deepEqual(plain(await rt.cancelAppointment(TARGET, { reason: 'price', note: '   ' })), {
    number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: T1,
  })
  assert.deepEqual(plain(await rt.cancelAppointment(TARGET, { reason: 'staff', note: '  编号123456暂不需要  ' })), {
    number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: T2,
  })
  assert.deepEqual(plain(await rt.cancelAppointment(TARGET, { reason: 'other', note: emojis300 })), {
    number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: T2,
  })

  assert.equal(rt.calls.length, 4)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/cancellation$'))
  assert.deepEqual(plain(rt.calls[0].data), { version: 3, reason: 'time' })
  assert.deepEqual(plain(rt.calls[1].data), { version: 3, reason: 'price' })
  assert.deepEqual(plain(rt.calls[2].data), { version: 3, reason: 'staff', note: '编号123456暂不需要' })
  assert.deepEqual(plain(rt.calls[3].data), { version: 3, reason: 'other', note: emojis300 })
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid cancellation inputs before sending', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.cancelAppointment(TARGET, { reason: 'time' }, null))
  const badDetails = [
    null,
    {},
    { reason: 'unknown' },
    { reason: 'toString' },
    { reason: 'time', extra: 1 },
    { reason: 'unneeded', note: 123 },
    { reason: 'unneeded', note: null },
    { reason: 'unneeded', note: '😀'.repeat(301) },
    { reason: 'unneeded', note: '1234567' },
    { reason: 'unneeded', note: '138-1234-5678' },
    { reason: 'unneeded', note: '1 2 3 4 5 6 7' },
    { reason: 'unneeded', note: '123- 4567' },
  ]
  for (const details of badDetails) {
    await assert.rejects(() => rt.cancelAppointment(TARGET, details))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed cancellation responses', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, state: 'closing', requested_at: T1, closed_at: null }),
    ok({ number: ORDER_NO, version: 4, state: 'refunded', requested_at: T1, closed_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'closing', requested_at: T1, closed_at: T2 }),
    ok({ number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T1, closed_at: null }),
    ok({ number: ORDER_NO, version: 4, state: 'cancelled', requested_at: T2, closed_at: T1 }),
    ok({ number: ORDER_NO, version: 4, state: 'closing', requested_at: '2026-12-13T10:00:00Z', closed_at: null }),
    ok({ number: ORDER_NO, version: 4, state: 'closing', requested_at: T1 }),
  ])
  for (let i = 0; i < 7; i += 1) {
    await assert.rejects(() => rt.cancelAppointment(TARGET, { reason: 'time' }))
  }
  assert.equal(rt.writes.length, 0)
})

test('rejects wrong owner mid-flight mutations account switch and does not auto-retry', async () => {
  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.cancelAppointment({ ...TARGET, owner: 'b' }, { reason: 'time' }))
  assert.equal(wrongOwner.calls.length, 0)

  const mutableTarget = { owner: 'a', number: ORDER_NO, version: 3 }
  const verGate = delayed(ok({ number: ORDER_NO, version: 3, state: 'closing', requested_at: T1, closed_at: null }))
  const mutRt = runtimeFor([verGate.handler])
  const pendingVer = mutRt.cancelAppointment(mutableTarget, { reason: 'time' })
  await verGate.started
  mutableTarget.version = 0
  verGate.release()
  await assert.rejects(() => pendingVer)

  const switchGate = delayed(ok({ number: ORDER_NO, version: 4, state: 'closing', requested_at: T1, closed_at: null }))
  const switching = runtimeFor([switchGate.handler])
  const pendingSwitch = switching.cancelAppointment(TARGET, { reason: 'time' })
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => pendingSwitch)
  assert.equal(switching.writes.length, 0)

  const errRt = runtimeFor([new Error('offline'), { statusCode: 500, data: { code: 'server_error' } }])
  await assert.rejects(() => errRt.cancelAppointment(TARGET, { reason: 'time' }))
  assert.equal(errRt.calls.length, 1)
  await assert.rejects(() => errRt.cancelAppointment(TARGET, { reason: 'time' }))
  assert.equal(errRt.calls.length, 2)
})
