import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('appointments', 'readAppointments, readAppointment', ...args)

const summary = (id, extra = {}) => ({
  id,
  number: '261229' + String(id).padStart(6, '0'),
  service_name: '半日陪诊',
  status: 'pending_payment',
  payment_status: 'unpaid',
  refund_status: 'none',
  amount_due: 18800,
  scheduled_at: '2026-12-30T01:00:00.000Z',
  created_at: '2026-12-29T01:00:00.000Z',
  ...extra,
})

const detail = (id, extra = {}) => ({
  ...summary(id),
  version: 0,
  paid: null,
  refunded: 0,
  completed_at: null,
  ...extra,
})

test('支持预约列表分页与单笔详情白名单投影，严格区分 0 与 null 且不落盘', async () => {
  const unpriced = summary(30, { status: 'coordinating', amount_due: null, scheduled_at: null })
  const zeroDue = summary(29, { status: 'scheduled', payment_status: 'covered', amount_due: 0 })
  const page1Items = [unpriced, zeroDue, ...Array.from({ length: 18 }, (_, i) => summary(28 - i))]
  const richPage1 = {
    items: page1Items.map(row => ({ ...row, patient: '隐私', phone: '138', hospital: '某院', user_id: 1, payment: {} })),
    next_before_id: 11,
    total: 99,
  }
  const detailZero = detail(10, {
    status: 'completed',
    payment_status: 'covered',
    amount_due: 0,
    version: 0,
    paid: 0,
    refunded: 0,
    completed_at: '2026-12-30T05:00:00.000Z',
  })
  const detailReview = detail(9, {
    status: 'cancelled',
    payment_status: 'review',
    amount_due: 18800,
    version: 3,
    paid: null,
    refunded: 0,
    completed_at: null,
  })
  const v = runtime([
    ok(richPage1),
    ok({ items: [summary(10)], next_before_id: null }),
    ok({ ...detailZero, patient: '隐私', address: '地址', lock_version: 0, item: {} }),
    ok(detailReview),
  ])

  const first = await v.readAppointments()
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://appointments.invalid/api/apps/wechat/testA/appointments')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readAppointments(11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [summary(10)], next_before_id: null })

  const d1 = await v.readAppointment(detailZero.number)
  assert.equal(v.calls[2].url, 'https://appointments.invalid/api/apps/wechat/testA/appointments/' + detailZero.number)
  assert.equal(v.calls[2].data, undefined)
  assert.deepEqual(plain(d1), detailZero)

  const d2 = await v.readAppointment(detailReview.number)
  assert.deepEqual(plain(d2), detailReview)
  assert.equal(v.writes.length, 0)
})

test('详情投影原单付款期限与服务端时间，格式不符整笔拒绝', async () => {
  const timed = detail(10, { payment_expires_at: '2026-12-29T01:30:00.000Z', server_time: '2026-12-29T01:00:00.000Z' })
  assert.deepEqual(plain(await runtime([ok(timed)]).readAppointment(timed.number)), timed)
  const closed = { ...timed, payment_expires_at: null }
  assert.deepEqual(plain(await runtime([ok(closed)]).readAppointment(timed.number)), closed)
  for (const bad of [{ payment_expires_at: '2026-12-29T01:30:00Z' }, { payment_expires_at: 1 },
    { server_time: null }, { server_time: 'now' }]) {
    await assert.rejects(runtime([ok({ ...timed, ...bad })]).readAppointment(timed.number), /预约订单未获确认/)
  }
})

test('拒绝非法游标与编号不发请求，拒绝畸形响应与错单号并透传 409 与 404', async () => {
  const idle = runtime([])
  for (const cursor of [0, -1, '11', Number.MAX_SAFE_INTEGER + 1]) {
    await assert.rejects(idle.readAppointments(cursor))
  }
  for (const number of [undefined, null, '', '123', '2612290000012', '26122900000a', ' 261229000001', 261229000001]) {
    await assert.rejects(idle.readAppointment(number))
  }
  assert.equal(idle.calls.length, 0)

  const badList = [
    { items: [summary(10, { number: '12345' })], next_before_id: null },
    { items: [summary(10, { service_name: '  ' })], next_before_id: null },
    { items: [summary(10, { status: 'unknown' })], next_before_id: null },
    { items: [summary(10, { payment_status: 'unknown' })], next_before_id: null },
    { items: [summary(10, { refund_status: 'unknown' })], next_before_id: null },
    { items: [summary(10, { amount_due: -1 })], next_before_id: null },
    { items: [summary(10, { amount_due: -0 })], next_before_id: null },
    { items: [summary(10, { scheduled_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
  ]
  for (const data of badList) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readAppointments(), /预约订单未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const target = detail(10).number
  const badDetail = [
    detail(11),
    detail(10, { version: -1 }),
    detail(10, { version: null }),
    detail(10, { paid: -1 }),
    detail(10, { paid: -0 }),
    detail(10, { paid: 100, refunded: 101 }),
    detail(10, { completed_at: '2026-12-30T05:00:00Z' }),
  ]
  for (const data of badDetail) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readAppointment(target), /预约订单未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const conflict = runtime([{ statusCode: 409, data: { code: 'appointment_mismatch' } }])
  await assert.rejects(conflict.readAppointments(), { statusCode: 409, code: 'appointment_mismatch' })

  const missing = runtime([{ statusCode: 404, data: {} }])
  await assert.rejects(missing.readAppointment(target), { statusCode: 404 })
})

test('拦截权限异常及列表与详情在途退登、换号和切应用的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readAppointments(), /请先登录/)
  await assert.rejects(guest.readAppointment('261229000010'), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok(detail(10))], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readAppointment('261229000010'), /预览/)
  assert.equal(preview.calls.length, 0)

  const switched = runtime([ok(detail(10))], credential('a'), 'testB')
  await assert.rejects(switched.readAppointment('261229000010'), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const listSignOut = delayed(ok({ items: [summary(10)], next_before_id: null }))
  const vListOut = runtime([listSignOut.handler])
  const pendingList = vListOut.readAppointments()
  await listSignOut.started
  await vListOut.signOut()
  const beforeList = plain(vListOut.writes)
  listSignOut.release()
  await assert.rejects(pendingList)
  assert.deepEqual(plain(vListOut.writes), beforeList)

  const detailSignOut = delayed(ok(detail(10)))
  const vDetailOut = runtime([detailSignOut.handler])
  const pendingDetailOut = vDetailOut.readAppointment('261229000010')
  await detailSignOut.started
  await vDetailOut.signOut()
  const beforeDetail = plain(vDetailOut.writes)
  detailSignOut.release()
  await assert.rejects(pendingDetailOut)
  assert.deepEqual(plain(vDetailOut.writes), beforeDetail)

  const accountSwitch = delayed(ok(detail(10)))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readAppointment('261229000010')
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const appSwitch = delayed(ok(detail(10)))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readAppointment('261229000010')
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)
})

test('profile status shortcuts use the same private cursor and reject other states', async () => {
  for (const state of ['pending_payment', 'scheduled', 'in_service', 'completed']) {
    const v = runtime([
      ok({ items: [summary(10, { status: state })], next_before_id: null }),
      ok({ items: [summary(9, { status: 'cancelled' })], next_before_id: null }),
    ])
    const page = await v.readAppointments(12, state)
    assert.equal(page.items[0].status, state)
    assert.equal(v.calls[0].url, 'https://appointments.invalid/api/apps/wechat/testA/appointments/status/' + state)
    assert.deepEqual(plain(v.calls[0].data), { before_id: 12 })
    await assert.rejects(v.readAppointments(10, state), /未获确认/)
    await assert.rejects(v.readAppointments(null, '../other'), /订单状态无效/)
    assert.equal(v.calls.length, 2)
  }
})
