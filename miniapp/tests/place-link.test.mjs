import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const source = readFileSync(new URL('../pages/booking/place-link.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replaceAll('export function', 'function')
function setup(home = false) {
  const role = { role: 'user' }
  const state = {
    role, app: true, isSessionAppCurrent: () => state.app, currentBuyerRole: () => state.role,
    configurationStatus: { value: 'ready' }, profile: { value: { user_no: 'owner1' } },
    signedIn: { value: true }, savingArea: { value: false }, confirmBrowsing: { value: false },
    unverifiedRenewals: { value: 0 }, serviceAreas: { value: { id: 13, areas: [{ id: 13, name: '杭州市' }] } },
  }
  const trips = [], returns = [], choices = []
  state.uni = { navigateTo: entry => trips.push(entry), navigateBack: args => returns.push(args), showToast() {} }
  const { openBookingPlace, takeBookingPlace, closeBookingPlace } = runInNewContext(source +
    '\n;({ openBookingPlace, takeBookingPlace, closeBookingPlace })', state)
  const open = selected => openBookingPlace({ owner: 'owner1', role, areaId: 13, home, selected }, next => choices.push(next))
  const query = () => Object.fromEntries(new URL(trips.at(-1).url, 'https://example.invalid').searchParams)
  return { state, trips, returns, choices, open, query, take: takeBookingPlace, close: closeBookingPlace }
}

const campus = { hospital_id: 5, hospital_name: null, address: null, label: '西院区' }
const house = { hospital_id: null, hospital_name: null, address: '文一路 6 号', label: '文一路 6 号' }

test('地点选择只传一次性访问序号，确认与取消不串单，分别处理院区、手填医院与上门', () => {
  for (const home of [false, true]) {
    const p = setup(home)
    const place = home ? house : campus
    assert.equal(p.open(place), true)
    assert.match(p.trips[0].url, /^\/pages\/booking\/place\?visit=\d+$/)
    assert.equal(p.open(null), false)
    const query = p.query()
    assert.equal(p.take({ ...query, address: 'other' }), null)
    assert.equal(p.take({ visit: 'wrong' }), null)
    const first = p.take(query)
    assert.deepEqual({ ...first.selected }, place)
    assert.equal(p.take(query), null)
    p.close(first)
    assert.equal(first.current(), false)
    assert.equal(p.open(null), true)
    assert.equal(p.take(query), null)
    const edit = p.take(p.query())
    p.close(first)
    assert.equal(first.choose(place), false)
    assert.equal(edit.choose(home ? campus : house), false)
    assert.equal(edit.choose({ ...place, hospital_name: '东院区' }), false)
    assert.equal(edit.choose({ ...place, label: '' }), false)
    assert.equal(edit.choose({ ...place, extra: 'ignored' }), true)
    assert.equal(edit.choose(place), false)
    assert.equal(p.returns.length, 1)
    assert.equal(p.choices.length, 1)
    assert.deepEqual({ ...p.choices[0] }, place)
    assert.equal(edit.current(), false)
  }
  const manual = setup()
  manual.open(null)
  assert.equal(manual.take(manual.query()).choose({ ...campus, hospital_id: null, hospital_name: campus.label }), true)
})

test('换人、换地区、停用、切身份、续登不明与导航失败后均不接受旧回调', () => {
  for (const change of [
    s => { s.app = false }, s => { s.role = { ...s.role } }, s => { s.unverifiedRenewals.value++ },
    s => { s.serviceAreas.value = { ...s.serviceAreas.value } }, s => { s.profile.value.user_no = 'owner2' },
    s => { s.signedIn.value = false }, s => { s.savingArea.value = true },
    s => { s.confirmBrowsing.value = true }, s => { s.configurationStatus.value = 'disabled' },
  ]) {
    const p = setup()
    p.open(null)
    const edit = p.take(p.query())
    change(p.state)
    assert.equal(edit.current(), false)
    assert.equal(edit.choose(campus), false)
    assert.equal(p.choices.length, 0)
    assert.equal(p.returns.length, 0)
  }
  const p = setup()
  p.open(null)
  p.trips[0].fail()
  assert.deepEqual(p.choices, [null])
  assert.equal(p.take(p.query()), null)
  assert.equal(p.open(null), true)
  p.trips[0].fail()
  assert.equal(p.take(p.query()).current(), true)
})
