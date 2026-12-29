import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const NAMES = ['readStaffProfile', 'readStaffSchedule']
const DATE = '2026-12-13'
const LEAP = '2024-02-29'

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('staff-self', NAMES, replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('projects staff profile across all statuses and strips extra fields', async () => {
  const rt = runtimeFor([
    ok({ status: null, can_enter: false, nickname: null, staff_id: 1 }),
    ok({ status: 0, can_enter: false, nickname: null, phone: 'drop' }),
    ok({ status: 1, can_enter: true, nickname: '林护', internal: true }),
    ok({ status: 2, can_enter: false, nickname: null }),
    ok({ status: 3, can_enter: false, nickname: null }),
    ok({ status: 4, can_enter: true, nickname: '周护', region: 'drop' }),
  ])

  assert.deepEqual(plain(await rt.readStaffProfile()), { status: null, can_enter: false, nickname: null })
  assert.deepEqual(plain(await rt.readStaffProfile()), { status: 0, can_enter: false, nickname: null })
  assert.deepEqual(plain(await rt.readStaffProfile()), { status: 1, can_enter: true, nickname: '林护' })
  assert.deepEqual(plain(await rt.readStaffProfile()), { status: 2, can_enter: false, nickname: null })
  assert.deepEqual(plain(await rt.readStaffProfile()), { status: 3, can_enter: false, nickname: null })
  assert.deepEqual(plain(await rt.readStaffProfile()), { status: 4, can_enter: true, nickname: '周护' })

  assert.equal(rt.calls.length, 6)
  assert.match(rt.calls[0].url, /\/staff\/profile$/)
  assert.equal(rt.writes.length, 0)
})

test('projects staff schedules including adjacent 24:00 slots leap date and copies arrays', async () => {
  const rawIds = [1, 3, 9]
  const rawSlots = [
    { start: '08:00', end: '12:00', service_ids: null, note: 'drop' },
    { start: '12:00', end: '24:00', service_ids: rawIds, extra: true },
  ]
  const rt = runtimeFor([
    ok({ date: DATE, source: 'none', state: 'unset', slots: [], debug: true }),
    ok({ date: DATE, source: 'weekly', state: 'rest', slots: [] }),
    ok({ date: DATE, source: 'date', state: 'rest', slots: [] }),
    ok({ date: DATE, source: 'weekly', state: 'scheduled', slots: rawSlots, staff_id: 7 }),
    ok({ date: LEAP, source: 'date', state: 'scheduled', slots: [{ start: '00:00', end: '24:00', service_ids: null }] }),
  ])

  assert.deepEqual(plain(await rt.readStaffSchedule(DATE)), { date: DATE, source: 'none', state: 'unset', slots: [] })
  assert.deepEqual(plain(await rt.readStaffSchedule(DATE)), { date: DATE, source: 'weekly', state: 'rest', slots: [] })
  assert.deepEqual(plain(await rt.readStaffSchedule(DATE)), { date: DATE, source: 'date', state: 'rest', slots: [] })

  const scheduled = await rt.readStaffSchedule(DATE)
  assert.deepEqual(plain(scheduled), {
    date: DATE,
    source: 'weekly',
    state: 'scheduled',
    slots: [
      { start: '08:00', end: '12:00', service_ids: null },
      { start: '12:00', end: '24:00', service_ids: [1, 3, 9] },
    ],
  })
  scheduled.slots[1].service_ids.push(99)
  scheduled.slots.push({ start: '00:00', end: '01:00', service_ids: null })
  assert.deepEqual(rawIds, [1, 3, 9])
  assert.equal(rawSlots.length, 2)

  assert.deepEqual(plain(await rt.readStaffSchedule(LEAP)), {
    date: LEAP, source: 'date', state: 'scheduled', slots: [{ start: '00:00', end: '24:00', service_ids: null }],
  })
  assert.match(rt.calls[0].url, new RegExp('/staff/schedule\\?date=' + DATE + '$'))
  assert.match(rt.calls[4].url, new RegExp('/staff/schedule\\?date=' + LEAP + '$'))
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid args dates and malformed profile or schedule payloads', async () => {
  const badArgs = runtimeFor([])
  await assert.rejects(() => badArgs.readStaffSchedule())
  await assert.rejects(() => badArgs.readStaffProfile(undefined))
  await assert.rejects(() => badArgs.readStaffProfile(1))
  await assert.rejects(() => badArgs.readStaffSchedule(DATE, 1))
  for (const date of ['0999-12-31', '2026-02-29', '1900-02-29', '2026-04-31', '2026-13-01', '2026-1-01', 20261213, null]) {
    await assert.rejects(() => badArgs.readStaffSchedule(date), /排班日期无效/)
  }
  assert.equal(badArgs.calls.length, 0)

  const badProfiles = [
    { status: -0, can_enter: false, nickname: null },
    { status: 5, can_enter: false, nickname: null },
    { status: 1, can_enter: false, nickname: '林护' },
    { status: 4, can_enter: false, nickname: '周护' },
    { status: 1, can_enter: true, nickname: '  ' },
    { status: 4, can_enter: true, nickname: '人'.repeat(101) },
    { status: 0, can_enter: true, nickname: null },
    { status: null, can_enter: false, nickname: '不应有' },
    { status: 0, can_enter: false },
  ]
  const profileRt = runtimeFor(badProfiles.map(ok))
  for (let i = 0; i < badProfiles.length; i += 1) {
    await assert.rejects(() => profileRt.readStaffProfile(), /服务人员身份未获确认/)
  }

  const badSchedules = [
    { date: '2026-12-14', source: 'none', state: 'unset', slots: [] },
    { date: DATE, source: 'none', state: 'rest', slots: [] },
    { date: DATE, source: 'none', state: 'unset', slots: [{ start: '09:00', end: '10:00', service_ids: null }] },
    { date: DATE, source: 'weekly', state: 'unset', slots: [] },
    { date: DATE, source: 'weekly', state: 'rest', slots: [{ start: '09:00', end: '10:00', service_ids: null }] },
    { date: DATE, source: 'date', state: 'scheduled', slots: [] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '24:00', end: '24:00', service_ids: null }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '12:00', end: '12:00', service_ids: null }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '08:00', end: '12:00', service_ids: null }, { start: '11:59', end: '14:00', service_ids: null }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '12:00', end: '14:00', service_ids: null }, { start: '08:00', end: '10:00', service_ids: null }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: new Array(1) },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '09:00', end: '10:00', service_ids: [] }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '09:00', end: '10:00', service_ids: new Array(1) }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '09:00', end: '10:00', service_ids: [2, 1] }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '09:00', end: '10:00', service_ids: [1, 1] }] },
    { date: DATE, source: 'weekly', state: 'scheduled', slots: [{ start: '09:00', end: '10:00', service_ids: [0] }] },
  ]
  const scheduleRt = runtimeFor(badSchedules.map(ok))
  for (let i = 0; i < badSchedules.length; i += 1) {
    await assert.rejects(() => scheduleRt.readStaffSchedule(DATE), /排班信息未获确认/)
  }
  assert.equal(scheduleRt.writes.length, 0)
})

test('blocks guest disabled app disabled account and late responses on session changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readStaffProfile(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const disabledApp = runtimeFor([])
  disabledApp.configurationStatus.value = 'disabled'
  await assert.rejects(() => disabledApp.readStaffSchedule(DATE), /应用状态已变化/)
  assert.equal(disabledApp.calls.length, 0)

  const disabledAccount = runtimeFor([{ statusCode: 403, data: { code: 'account_disabled' } }])
  await assert.rejects(() => disabledAccount.readStaffProfile())

  const switchGate = delayed(ok({ status: 1, can_enter: true, nickname: '林护' }))
  const switching = runtimeFor([switchGate.handler])
  const switchReq = switching.readStaffProfile()
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const disableGate = delayed(ok({ date: DATE, source: 'none', state: 'unset', slots: [] }))
  const disabling = runtimeFor([disableGate.handler])
  const disableReq = disabling.readStaffSchedule(DATE)
  await disableGate.started
  disabling.configurationStatus.value = 'disabled'
  disableGate.release()
  await assert.rejects(() => disableReq, /应用状态已变化/)

  const outGate = delayed(ok({ date: DATE, source: 'none', state: 'unset', slots: [] }))
  const signingOut = runtimeFor([outGate.handler])
  const outReq = signingOut.readStaffSchedule(DATE)
  await outGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  outGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
