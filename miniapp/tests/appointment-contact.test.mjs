import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const ORDER_NO = '261229000001'
const TARGET = { owner: 'a', number: ORDER_NO, version: 3 }
const NAMES = 'readAppointmentContact,updateAppointmentContact'

const baseContact = (overrides = {}) => ({
  number: ORDER_NO,
  version: 3,
  name: '林某',
  phone_tail: '0845',
  remark: '门口集合',
  ...overrides,
})

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('appointment-contact', NAMES, replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('reads and partially updates appointment contact with whitelist projection', async () => {
  const rt = runtimeFor([
    ok(baseContact({ phone: '13800000845', remark: '', extra: 'drop' })),
    ok(baseContact({ version: 4, name: '陈某', phone: '13800000845' })),
    ok(baseContact({ version: 4, phone_tail: '1234', internal: true })),
    ok(baseContact({ version: 4, remark: '' })),
    ok(baseContact({ version: 4, name: '周某', phone_tail: '5678', remark: '序号123456' })),
  ])

  assert.deepEqual(plain(await rt.readAppointmentContact(ORDER_NO)), baseContact({ remark: '' }))
  assert.deepEqual(plain(await rt.updateAppointmentContact(TARGET, { contact: { name: '  陈某  ' } })),
    baseContact({ version: 4, name: '陈某' }))
  assert.deepEqual(plain(await rt.updateAppointmentContact(TARGET, { contact: { phone: ' +86 (138) 0000-1234 ' } })),
    baseContact({ version: 4, phone_tail: '1234' }))
  assert.deepEqual(plain(await rt.updateAppointmentContact(TARGET, { remark: '   ' })),
    baseContact({ version: 4, remark: '' }))
  assert.deepEqual(plain(await rt.updateAppointmentContact(TARGET, {
    contact: { name: '周某', phone: '13800005678' },
    remark: '  序号123456  ',
  })), baseContact({ version: 4, name: '周某', phone_tail: '5678', remark: '序号123456' }))

  assert.equal(rt.calls.length, 5)
  assert.match(rt.calls[0].url, new RegExp('/appointments/' + ORDER_NO + '/contact$'))
  assert.match(rt.calls[1].url, new RegExp('/appointments/' + ORDER_NO + '/contact$'))
  assert.deepEqual(plain(rt.calls[1].data), { contact: { name: '陈某' }, version: 3 })
  assert.deepEqual(plain(rt.calls[2].data), { contact: { phone: '+86 (138) 0000-1234' }, version: 3 })
  assert.deepEqual(plain(rt.calls[3].data), { remark: '', version: 3 })
  assert.deepEqual(plain(rt.calls[4].data), { contact: { name: '周某', phone: '13800005678' }, remark: '序号123456', version: 3 })
  assert.equal('owner' in rt.calls[1].data, false)
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid inputs before sending requests', async () => {
  const rt = runtimeFor([])
  await assert.rejects(() => rt.readAppointmentContact('123'))
  await assert.rejects(() => rt.readAppointmentContact(ORDER_NO, 1))
  await assert.rejects(() => rt.updateAppointmentContact(TARGET, { remark: '' }, null))

  const badChanges = [
    null,
    {},
    { contact: {} },
    { address: '示例路' },
    { remark: '', extra: 1 },
    { contact: null },
    { contact: { name: '  ' } },
    { contact: { name: '😀'.repeat(101) } },
    { contact: { name: '林\n某' } },
    { contact: { name: '林某', extra: 1 } },
    { contact: { phone: '1234' } },
    { contact: { phone: '1234567890123456' } },
    { contact: { phone: '1'.repeat(14) + ' '.repeat(16) + '1' } },
    { contact: { phone: '138abc0845' } },
    { contact: { phone: '138\t0845' } },
    { remark: null },
    { remark: '😀'.repeat(301) },
    { remark: '第一行\n第二行' },
    { remark: '1234567' },
    { remark: '138-1234-5678' },
    { remark: '证件A123456(7)' },
  ]
  for (const changes of badChanges) {
    await assert.rejects(() => rt.updateAppointmentContact(TARGET, changes))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed get and post responses and version mismatch', async () => {
  const { remark: _r, ...noRemark } = baseContact()
  const badGets = [
    baseContact({ number: '261229000002' }),
    baseContact({ version: -0 }),
    baseContact({ phone_tail: '13800000845' }),
    baseContact({ phone_tail: '084' }),
    baseContact({ remark: null }),
    baseContact({ name: '林\n某' }),
    noRemark,
  ]
  const badPosts = [
    baseContact({ version: 3 }),
    baseContact({ version: 4, remark: '旧信息' }),
    baseContact({ version: 5 }),
    baseContact({ version: 4, phone_tail: '13800000845' }),
  ]
  const rt = runtimeFor([...badGets, ...badPosts].map(ok))
  for (let i = 0; i < badGets.length; i += 1) {
    await assert.rejects(() => rt.readAppointmentContact(ORDER_NO), /本单联系信息未获确认/)
  }
  for (let i = 0; i < badPosts.length; i += 1) {
    await assert.rejects(() => rt.updateAppointmentContact(TARGET, { remark: '更新' }))
  }
  assert.equal(rt.writes.length, 0)
})

test('blocks guest wrong owner enforces same-order lock and rejects account switch', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readAppointmentContact(ORDER_NO), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const wrongOwner = runtimeFor([])
  await assert.rejects(() => wrongOwner.updateAppointmentContact({ ...TARGET, owner: 'b' }, { remark: '改' }))
  assert.equal(wrongOwner.calls.length, 0)

  const lockGate = delayed(ok(baseContact({ version: 4, remark: '已改' })))
  const lockRt = runtimeFor([lockGate.handler])
  const first = lockRt.updateAppointmentContact(TARGET, { remark: '已改' })
  await lockGate.started
  await assert.rejects(() => lockRt.updateAppointmentContact(TARGET, { remark: '重复' }), /正在处理/)
  assert.equal(lockRt.calls.length, 1)
  lockGate.release()
  assert.deepEqual(plain(await first), baseContact({ version: 4, remark: '已改' }))

  const readGate = delayed(ok(baseContact()))
  const readSwitch = runtimeFor([readGate.handler])
  const readReq = readSwitch.readAppointmentContact(ORDER_NO)
  await readGate.started
  readSwitch.profile.value = { user_no: 'b' }
  readGate.release()
  await assert.rejects(() => readReq, /账号已切换/)

  const writeGate = delayed(ok(baseContact({ version: 4 })))
  const writeSwitch = runtimeFor([writeGate.handler])
  const writeReq = writeSwitch.updateAppointmentContact(TARGET, { remark: '改' })
  await writeGate.started
  writeSwitch.profile.value = { user_no: 'b' }
  writeGate.release()
  await assert.rejects(() => writeReq)
  assert.equal(writeSwitch.writes.length, 0)
})

test('compares the name and last four digits with the supplied patch and trims before length checks', async () => {
  const rt = runtimeFor([ok(baseContact({ version: 4 })), ok(baseContact({ version: 4 })), ok(baseContact({ version: 4, phone_tail: '1111' }))])
  await assert.rejects(rt.updateAppointmentContact(TARGET, { contact: { name: '李某' } }))
  await assert.rejects(rt.updateAppointmentContact(TARGET, { contact: { phone: '12345678' } }))
  const result = await rt.updateAppointmentContact(TARGET, { contact: { phone: '1'.repeat(15) + ' '.repeat(16) } })
  assert.equal(result.phone_tail, '1111')
  assert.equal(rt.calls[2].data.contact.phone, '1'.repeat(15))
})
