import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, delayed, plain } from './account-runtime.mjs'

const ORDER_NO = '202612130001'
const CLAIM_NO = '202612130002'
const OTHER_CLAIM_NO = '202612130003'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }
const NAMES = 'requestAppointmentComplaint,withdrawAppointmentComplaint'

function runtimeFor(replies) {
  const rt = accountRuntime('appointment-complaints', NAMES, replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('executes complaint submission idempotent replays and withdrawal with strict filtering', async () => {
  const emojis300 = '😀'.repeat(300)
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending', internal: 'drop' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 1, status: 'processing', user_id: 9 }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 2, status: 'withdrawn' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 3, status: 'closed' }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 3, status: 'withdrawn', note: 'drop' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 2, status: 'withdrawn' }),
  ])

  assert.deepEqual(plain(await rt.requestAppointmentComplaint(TARGET, {
    key: 'Req_01-a', type: '服务过程', description: '  等待时间编号123456需要核对  ',
  })), { number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' })
  assert.deepEqual(plain(await rt.requestAppointmentComplaint(TARGET, {
    key: 'Req_01-a', type: '收费问题', description: emojis300,
  })), { number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 1, status: 'processing' })
  assert.deepEqual(plain(await rt.requestAppointmentComplaint(TARGET, {
    key: 'Req_01-a', type: '隐私安全', description: '核对隐私处理',
  })), { number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 2, status: 'withdrawn' })
  assert.deepEqual(plain(await rt.requestAppointmentComplaint(TARGET, {
    key: 'Req_01-a', type: '其他', description: '核对处理进度',
  })), { number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 3, status: 'closed' })

  assert.deepEqual(plain(await rt.withdrawAppointmentComplaint(TARGET, { no: CLAIM_NO, complaint_version: 2 })),
    { number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 3, status: 'withdrawn' })
  assert.deepEqual(plain(await rt.withdrawAppointmentComplaint(TARGET, { no: CLAIM_NO, complaint_version: 2 })),
    { number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 2, status: 'withdrawn' })

  assert.equal(rt.calls.length, 6)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/complaints$'))
  assert.deepEqual(plain(rt.calls[0].data), {
    version: 3, key: 'Req_01-a', type: '服务过程', description: '等待时间编号123456需要核对',
  })
  assert.match(rt.calls[4].url, new RegExp('/appointments/' + ORDER_NO + '/complaints/withdraw$'))
  assert.deepEqual(plain(rt.calls[4].data), { version: 3, no: CLAIM_NO, complaint_version: 2 })
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid inputs sensitive digits and extra fields before sending', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.requestAppointmentComplaint(TARGET, { key: 'k1', type: '服务过程', description: 'ok' }, null))
  await assert.rejects(() => rt.withdrawAppointmentComplaint(TARGET, { no: CLAIM_NO, complaint_version: 1 }, null))

  const badRequests = [
    null,
    { key: 'k1', type: '服务过程' },
    { key: 'k1', type: '服务过程', description: 'ok', photos: [] },
    { key: 'k1', type: '服务过程', description: 'ok', line_no: 1 },
    { key: 'k1', type: '服务过程', description: 'ok', order_id: 9 },
    { key: '', type: '服务过程', description: 'ok' },
    { key: 'a b', type: '服务过程', description: 'ok' },
    { key: 'a.b', type: '服务过程', description: 'ok' },
    { key: '键1', type: '服务过程', description: 'ok' },
    { key: 'k'.repeat(65), type: '服务过程', description: 'ok' },
    { key: 'k1', type: '未知类型', description: 'ok' },
    { key: 'k1', type: '服务过程', description: '   ' },
    { key: 'k1', type: '服务过程', description: '😀'.repeat(301) },
    { key: 'k1', type: '服务过程', description: '编号1234567' },
    { key: 'k1', type: '服务过程', description: '138-1234-5678' },
    { key: 'k1', type: '服务过程', description: '1 2 3 4 5 6 7' },
    { key: 'k1', type: '服务过程', description: '123- 4567' },
  ]
  for (const details of badRequests) {
    await assert.rejects(() => rt.requestAppointmentComplaint(TARGET, details))
  }

  const badWithdraws = [
    null,
    { no: CLAIM_NO },
    { no: CLAIM_NO, complaint_version: 1, order_id: 1 },
    { no: '123', complaint_version: 1 },
    { no: CLAIM_NO, complaint_version: 0 },
    { no: CLAIM_NO, complaint_version: -0 },
    { no: CLAIM_NO, complaint_version: -1 },
    { no: CLAIM_NO, complaint_version: 1.5 },
    { no: CLAIM_NO, complaint_version: Number.MAX_SAFE_INTEGER + 1 },
    { no: CLAIM_NO, complaint_version: '0' },
  ]
  for (const details of badWithdraws) {
    await assert.rejects(() => rt.withdrawAppointmentComplaint(TARGET, details))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed responses wrong withdrawal number regressed versions and mid-flight details mutation', async () => {
  const rt = runtimeFor([
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 0, status: 'pending' }),
    ok({ number: ORDER_NO, version: 3, no: 'bad', complaint_version: 1, status: 'pending' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: -0, status: 'pending' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: -1, status: 'pending' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 1, status: 'open' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 1 }),
    ok({ number: ORDER_NO, version: 3, no: OTHER_CLAIM_NO, complaint_version: 2, status: 'withdrawn' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 2, status: 'pending' }),
    ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 1, status: 'withdrawn' }),
  ])

  for (let i = 0; i < 6; i += 1) {
    await assert.rejects(() => rt.requestAppointmentComplaint(TARGET, { key: 'k1', type: '服务过程', description: '核对' }))
  }
  for (let i = 0; i < 3; i += 1) {
    await assert.rejects(() => rt.withdrawAppointmentComplaint(TARGET, { no: CLAIM_NO, complaint_version: 2 }))
  }

  const mutableDetails = { no: CLAIM_NO, complaint_version: 2 }
  const noGate = delayed(ok({ number: ORDER_NO, version: 3, no: OTHER_CLAIM_NO, complaint_version: 2, status: 'withdrawn' }))
  const mutNoRt = runtimeFor([noGate.handler])
  const pendingNo = mutNoRt.withdrawAppointmentComplaint(TARGET, mutableDetails)
  await noGate.started
  mutableDetails.no = OTHER_CLAIM_NO
  mutableDetails.complaint_version = 0
  noGate.release()
  await assert.rejects(() => pendingNo)

  const verDetails = { no: CLAIM_NO, complaint_version: 2 }
  const verGate = delayed(ok({ number: ORDER_NO, version: 3, no: CLAIM_NO, complaint_version: 1, status: 'withdrawn' }))
  const mutVerRt = runtimeFor([verGate.handler])
  const pendingVer = mutVerRt.withdrawAppointmentComplaint(TARGET, verDetails)
  await verGate.started
  verDetails.complaint_version = 0
  verGate.release()
  await assert.rejects(() => pendingVer)
  assert.equal(rt.writes.length, 0)
})

test('does not retry on network or server failure and rejects account switch', async () => {
  const errRt = runtimeFor([
    new Error('offline'),
    { statusCode: 500, data: { code: 'server_error' } },
  ])
  await assert.rejects(() => errRt.requestAppointmentComplaint(TARGET, { key: 'k1', type: '服务过程', description: '核对' }))
  assert.equal(errRt.calls.length, 1)
  await assert.rejects(() => errRt.withdrawAppointmentComplaint(TARGET, { no: CLAIM_NO, complaint_version: 1 }))
  assert.equal(errRt.calls.length, 2)

  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.requestAppointmentComplaint({ ...TARGET, owner: 'b' }, {
    key: 'k1', type: '服务过程', description: '核对',
  }))
  assert.equal(wrongOwner.calls.length, 0)

  const gate = delayed(ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }))
  const switching = runtimeFor([gate.handler])
  const pending = switching.requestAppointmentComplaint(TARGET, { key: 'k1', type: '服务过程', description: '核对' })
  await gate.started
  switching.profile.value = { user_no: 'b' }
  gate.release()
  await assert.rejects(() => pending)
  assert.equal(switching.writes.length, 0)
})
