import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, delayed, plain } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime(
  'appointment-supplements', 'readAppointmentSupplements, readAppointmentSupplement', ...args,
)

const parentNo = '261229000001'
const segNo = id => '26122910' + String(id).padStart(4, '0')

const summary = (id, extra = {}) => ({
  id,
  parent_number: parentNo,
  number: segNo(id),
  minutes: 60,
  status: 'pending_payment',
  payment_status: 'unpaid',
  refund_status: 'none',
  amount_due: 5000,
  counted: false,
  extension_review: false,
  scheduled_at: '2026-12-29T05:00:00.000Z',
  created_at: '2026-12-29T02:00:00.000Z',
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

test('支持加时补款分页与单段详情白名单投影，覆盖未付、已付计入、待核不计入与零金额', async () => {
  const paidItem = summary(30, { status: 'scheduled', payment_status: 'paid', counted: true })
  const reviewItem = summary(29, { status: 'scheduled', payment_status: 'paid', counted: false, extension_review: true })
  const page1Items = [paidItem, reviewItem, ...Array.from({ length: 18 }, (_, i) => summary(28 - i))]
  const richPage1 = {
    items: page1Items.map(row => ({ ...row, snapshot: {}, checkout: {}, patient: '隐私', phone: '138', issue: 'x' })),
    next_before_id: 11,
    total: 99,
  }
  const detailPaid = detail(10, {
    status: 'completed',
    payment_status: 'paid',
    amount_due: 0,
    counted: true,
    version: 2,
    paid: 0,
    refunded: 0,
    completed_at: '2026-12-29T06:00:00.000Z',
  })
  const v = runtime([
    ok(richPage1),
    ok({ items: [summary(10)], next_before_id: null }),
    ok({ ...detailPaid, lock_version: 2, details: { extra_minutes: 60 }, payment: { prepay_id: 'secret' } }),
  ])

  const first = await v.readAppointmentSupplements(parentNo)
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://appointment-supplements.invalid/api/apps/wechat/testA/appointments/' + parentNo + '/supplements')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(first), { items: page1Items, next_before_id: 11 })

  const second = await v.readAppointmentSupplements(parentNo, 11)
  assert.deepEqual(plain(v.calls[1].data), { before_id: 11 })
  assert.deepEqual(plain(second), { items: [summary(10)], next_before_id: null })

  const d = await v.readAppointmentSupplement(parentNo, segNo(10))
  assert.equal(v.calls[2].url, 'https://appointment-supplements.invalid/api/apps/wechat/testA/appointments/' + parentNo + '/supplements/' + segNo(10))
  assert.equal(v.calls[2].data, undefined)
  assert.deepEqual(plain(d), detailPaid)
  assert.equal(v.writes.length, 0)
})

test('拒绝非法参数不发包，拦截父号段号错配与非法字段并透传 409 与 404', async () => {
  const idle = runtime([])
  for (const bad of [undefined, null, '', '123', '26122900000a', 261229000001]) {
    await assert.rejects(idle.readAppointmentSupplements(bad))
    await assert.rejects(idle.readAppointmentSupplement(bad, segNo(10)))
    await assert.rejects(idle.readAppointmentSupplement(parentNo, bad))
  }
  await assert.rejects(idle.readAppointmentSupplement(parentNo, parentNo))
  await assert.rejects(idle.readAppointmentSupplements(parentNo, 0))
  assert.equal(idle.calls.length, 0)

  const badList = [
    { items: [summary(10, { parent_number: '261229000002' })], next_before_id: null },
    { items: [summary(10, { number: parentNo })], next_before_id: null },
    { items: [summary(10, { minutes: 0 })], next_before_id: null },
    { items: [summary(10, { status: 'scheduled', payment_status: 'paid', counted: true, extension_review: true })], next_before_id: null },
    { items: [summary(10, { status: 'pending_payment', payment_status: 'unpaid', counted: true })], next_before_id: null },
    { items: [summary(10, { amount_due: -1 })], next_before_id: null },
    { items: [summary(10, { created_at: '2026-02-31T00:00:00.000Z' })], next_before_id: null },
  ]
  for (const data of badList) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readAppointmentSupplements(parentNo), /加时补款未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const badDetail = [
    detail(10, { parent_number: '261229000002' }),
    detail(11),
    detail(10, { version: -1 }),
    detail(10, { paid: 100, refunded: 101 }),
    detail(10, { completed_at: '2026-12-29T06:00:00Z' }),
  ]
  for (const data of badDetail) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readAppointmentSupplement(parentNo, segNo(10)), /加时补款未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const conflict = runtime([{ statusCode: 409, data: { code: 'appointment_mismatch' } }])
  await assert.rejects(conflict.readAppointmentSupplements(parentNo), { statusCode: 409, code: 'appointment_mismatch' })

  const missing = runtime([{ statusCode: 404, data: {} }])
  await assert.rejects(missing.readAppointmentSupplement(parentNo, segNo(10)), { statusCode: 404 })
})

test('拦截权限异常及在途换号、切应用和退登的迟到响应', async () => {
  const guest = runtime([ok({ items: [], next_before_id: null })], null)
  await assert.rejects(guest.readAppointmentSupplements(parentNo), /请先登录/)
  await assert.rejects(guest.readAppointmentSupplement(parentNo, segNo(10)), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok(detail(10))], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readAppointmentSupplement(parentNo, segNo(10)), /预览/)
  assert.equal(preview.calls.length, 0)

  const switched = runtime([ok(detail(10))], credential('a'), 'testB')
  await assert.rejects(switched.readAppointmentSupplement(parentNo, segNo(10)), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const accountSwitch = delayed(ok(detail(10)))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readAppointmentSupplement(parentNo, segNo(10))
  await accountSwitch.started
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const listSignOut = delayed(ok({ items: [summary(10)], next_before_id: null }))
  const vOut = runtime([listSignOut.handler])
  const pendingOut = vOut.readAppointmentSupplements(parentNo)
  await listSignOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  listSignOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)

  const appSwitch = delayed(ok(detail(10)))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readAppointmentSupplement(parentNo, segNo(10))
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)
})
