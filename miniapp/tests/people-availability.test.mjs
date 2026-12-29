import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, credential } from './account-runtime.mjs'

const NAMES = ['readPersonAvailability']
const DATE = '2027-01-06'
const BASE_INPUT = overrides => ({
  id: 9,
  service_id: 8,
  area_id: 2,
  date: DATE,
  hospital_id: 4,
  selected_skill_ids: [7, 3],
  ...overrides,
})
const BASE_RESPONSE = overrides => ({
  id: 9,
  nickname: '小林',
  service_id: 8,
  area_id: 2,
  hospital_id: 4,
  date: DATE,
  selected_skill_ids: [7, 3],
  duration_minutes: 60,
  ranges: [{ first: '09:00', last: '11:00' }],
  ...overrides,
})

function runtimeFor(replies, saved = credential('a'), pageApp = 'testA', options) {
  const rt = accountRuntime('people-availability', NAMES, replies, saved, pageApp, options)
  if (saved) rt.profile.value = { user_no: saved.user_no }
  return rt
}

test('builds ordered query omits null or empty optionals and copies projected data', async () => {
  const rawSkills = [7, 3]
  const rawRanges = [
    { first: '00:00', last: '00:00', extra: 'drop' },
    { first: '09:00', last: '11:00' },
    { first: '11:01', last: '23:59' },
  ]
  const nickname100 = '😀'.repeat(100)
  const rt = runtimeFor([
    ok(BASE_RESPONSE({ nickname: nickname100, selected_skill_ids: rawSkills, ranges: rawRanges, phone: 'drop' })),
    ok(BASE_RESPONSE({ hospital_id: null, selected_skill_ids: [], ranges: [], debug: true })),
  ])

  const first = await rt.readPersonAvailability(BASE_INPUT())
  assert.deepEqual(plain(first), {
    id: 9, nickname: nickname100, service_id: 8, area_id: 2, hospital_id: 4, date: DATE,
    selected_skill_ids: [7, 3], duration_minutes: 60,
    ranges: [{ first: '00:00', last: '00:00' }, { first: '09:00', last: '11:00' }, { first: '11:01', last: '23:59' }],
  })
  first.selected_skill_ids.push(99)
  first.ranges[0].first = '12:00'
  assert.deepEqual(rawSkills, [7, 3])
  assert.equal(rawRanges[0].first, '00:00')

  assert.deepEqual(plain(await rt.readPersonAvailability(BASE_INPUT({ hospital_id: null, selected_skill_ids: [] }))), {
    id: 9, nickname: '小林', service_id: 8, area_id: 2, hospital_id: null, date: DATE,
    selected_skill_ids: [], duration_minutes: 60, ranges: [],
  })

  assert.equal(rt.calls.length, 2)
  assert.match(rt.calls[0].url, /\/people\/9\/availability\?service_id=8&area_id=2&date=2027-01-06&hospital_id=4&selected_skill_ids=7%2C3$/)
  assert.match(rt.calls[1].url, /\/people\/9\/availability\?service_id=8&area_id=2&date=2027-01-06$/)
  assert.equal(rt.writes.length, 0)
})

test('rejects invalid input shapes ids dates and skills before sending', async () => {
  const rt = runtimeFor([])
  const { hospital_id: _h, ...missingHospital } = BASE_INPUT()
  const badInputs = [
    null,
    missingHospital,
    BASE_INPUT({ extra: 1 }),
    BASE_INPUT({ id: 0 }),
    BASE_INPUT({ service_id: -0 }),
    BASE_INPUT({ area_id: 1.5 }),
    BASE_INPUT({ id: '9' }),
    BASE_INPUT({ hospital_id: 0 }),
    BASE_INPUT({ date: '0999-12-31' }),
    BASE_INPUT({ date: '2026-02-29' }),
    BASE_INPUT({ date: '1900-02-29' }),
    BASE_INPUT({ date: '2026-04-31' }),
    BASE_INPUT({ selected_skill_ids: new Array(1) }),
    BASE_INPUT({ selected_skill_ids: [3, 3] }),
    BASE_INPUT({ selected_skill_ids: [0] }),
  ]
  await assert.rejects(() => rt.readPersonAvailability())
  await assert.rejects(() => rt.readPersonAvailability(BASE_INPUT(), 1))
  for (const input of badInputs) {
    await assert.rejects(() => rt.readPersonAvailability(input))
  }
  assert.equal(rt.calls.length, 0)
})

test('rejects malformed responses and snapshots input against mid-flight mutation', async () => {
  const { ranges: _r, ...noRanges } = BASE_RESPONSE()
  const badResponses = [
    BASE_RESPONSE({ id: 10 }),
    BASE_RESPONSE({ selected_skill_ids: [3, 7] }),
    BASE_RESPONSE({ nickname: '  ' }),
    BASE_RESPONSE({ nickname: '😀'.repeat(101) }),
    BASE_RESPONSE({ duration_minutes: 0 }),
    BASE_RESPONSE({ ranges: new Array(1) }),
    BASE_RESPONSE({ ranges: [{ first: '09:00', last: '24:00' }] }),
    BASE_RESPONSE({ ranges: [{ first: '11:00', last: '10:00' }] }),
    BASE_RESPONSE({ ranges: [{ first: '09:00', last: '11:00' }, { first: '11:00', last: '12:00' }] }),
    BASE_RESPONSE({ ranges: [{ first: '12:00', last: '13:00' }, { first: '09:00', last: '10:00' }] }),
    noRanges,
  ]
  const rt = runtimeFor(badResponses.map(ok))
  for (let i = 0; i < badResponses.length; i += 1) {
    await assert.rejects(() => rt.readPersonAvailability(BASE_INPUT()), /可约时段未获确认/)
  }

  const mutableInput = BASE_INPUT({ selected_skill_ids: [7, 3] })
  const gate = delayed(ok(BASE_RESPONSE({ date: '2027-01-07', selected_skill_ids: [9] })))
  const mutRt = runtimeFor([gate.handler])
  const pending = mutRt.readPersonAvailability(mutableInput)
  await gate.started
  mutableInput.date = '2027-01-07'
  mutableInput.selected_skill_ids[0] = 9
  mutableInput.selected_skill_ids.length = 1
  gate.release()
  await assert.rejects(() => pending, /可约时段未获确认/)
  assert.equal(mutRt.writes.length, 0)
})

test('blocks guest disabled app disabled account and late responses on session changes', async () => {
  const guest = runtimeFor([], null)
  await assert.rejects(() => guest.readPersonAvailability(BASE_INPUT()), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const disabledApp = runtimeFor([])
  disabledApp.configurationStatus.value = 'disabled'
  await assert.rejects(() => disabledApp.readPersonAvailability(BASE_INPUT()), /应用状态已变化/)
  assert.equal(disabledApp.calls.length, 0)

  const disabledAccount = runtimeFor([{ statusCode: 403, data: { code: 'account_disabled' } }])
  await assert.rejects(() => disabledAccount.readPersonAvailability(BASE_INPUT()))

  const switchGate = delayed(ok(BASE_RESPONSE()))
  const switching = runtimeFor([switchGate.handler])
  const switchReq = switching.readPersonAvailability(BASE_INPUT())
  await switchGate.started
  switching.profile.value = { user_no: 'b' }
  switchGate.release()
  await assert.rejects(() => switchReq, /账号已切换/)

  const disableGate = delayed(ok(BASE_RESPONSE()))
  const disabling = runtimeFor([disableGate.handler])
  const disableReq = disabling.readPersonAvailability(BASE_INPUT())
  await disableGate.started
  disabling.configurationStatus.value = 'disabled'
  disableGate.release()
  await assert.rejects(() => disableReq, /应用状态已变化/)

  const outGate = delayed(ok(BASE_RESPONSE()))
  const signingOut = runtimeFor([outGate.handler])
  const outReq = signingOut.readPersonAvailability(BASE_INPUT())
  await outGate.started
  await signingOut.signOut()
  const writesAfterSignOut = plain(signingOut.writes)
  outGate.release()
  await assert.rejects(() => outReq, /已退出登录/)
  assert.deepEqual(plain(signingOut.writes), writesAfterSignOut)
})
