import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, ok, delayed, plain, credential, expired } from './account-runtime.mjs'
import * as format from '../utils/format.js'
import { bookingWindow, formatMinutes, serviceDuration } from '../utils/catalog.js'
import { familyHint } from '../utils/family-hint.js'
import { amount } from '../pages/orders/display.js'

const page = 'pages/booking/index.vue'
const buyer = { role: 'user', role_version: 'a'.repeat(64), status: null, can_enter: false }
const area = { id: 6, areas: [{ id: 6, path: '示例市 / 示例区' }], needsSelection: false }
const service = {
  id: 4, version: 0, category_id: 15, name: '测试陪诊', duration_minutes: 100, advance_minutes: 30,
  price_cents: 18801, original_price_cents: null, location_type: 'hospital', requires_presence: true,
  recommend: false, on_homepage: false, intro: null, tags: null, overtime: { unit_minutes: 30, unit_cents: 3901 },
  steps: null, included: '陪同就诊', excluded: '挂号费用', notice: '请按时到达', fee_notice: '现场费用自付',
}
const project = (fields, max_days = 7) => ok({ area_id: 6, max_days, item: { ...service, ...fields } })
const person = { id: 11, version: 0, name: '测试家人', relationship: '本人', year: null, phone_tail: '0001' }
const directory = (items = [person]) => ok({ items })
const hospital = { hospital_id: 9, hospital_name: null, address: null, label: '示例医院' }
const custom = { hospital_id: null, hospital_name: '测试分院', address: null, label: '测试分院' }
const address = { hospital_id: null, hospital_name: null, address: '测试地址', label: '测试地址' }
const selection = { choice: 'none', use_points: false, coupon_id: null, card_id: null, bucket: null }
const quote = { price_cents: 18801, discount_cents: 0, points: 0, available_points: 600, offset_cents: 0,
  payable_cents: 18801, payment_minutes: 15, coupon_name: null, card_name: null, group: null, remaining: null,
  units: null, activated: null, expires_at: null }
const cash = { selection, quote, error: null }
const points = { selection: { ...selection, use_points: true }, error: null,
  quote: { ...quote, points: 550, offset_cents: 550, payable_cents: 18251 } }
const pass = { selection: { ...selection, choice: 'card', card_id: 3, bucket: 'group_1' }, error: null,
  quote: { ...quote, available_points: null, payable_cents: 0, payment_minutes: null, card_name: '示例次卡',
    group: '测试组', remaining: 2, units: 1, activated: false } }
const options = ok({ coordinating: false, cash: [points, cash], cards: [pass] })
const proof = 'c'.repeat(64)
const preview = (offer = cash) => ok({ coordinating: false, selection: offer.selection, quote: offer.quote, confirmation: proof })
const time = Date.parse('2030-01-01T15:35:11.000Z')
const at = '2030-01-02T02:30:00.000Z'
const initial = () => [ok(buyer), project(), directory()]
const invalid = { statusCode: 409, data: { code: 'appointment_unavailable', message: '内部资料' } }

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove +
    ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'), '')
}
function evaluate(file, context, names) {
  const code = source(file).split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

// 共用真实会话、服务/档案和预约投影。仅替换微信传输、页面钩子、时钟与地点页的返回。
function open(replies = initial(), { query = { id: '4', area: '6' }, appearance = 'A', saved, changeArea, placeOK = true } = {}) {
  const session = accountRuntime('appointment-intake', 'readAppointmentOptions,previewAppointment,submitAppointment', replies, saved)
  session.profile.value = { user_no: 'a', mobile: '不使用账号电话' }
  const hooks = {}, changes = [], visits = [], routes = []
  const ref = value => ({ value })
  const read = x => typeof x === 'function' ? x() : x.value
  function watch(source, fn) {
    const current = () => Array.isArray(source) ? source.map(read) : read(source)
    let old = current()
    changes.push(() => {
      const data = current()
      if (data.some((x, i) => x !== old[i])) { old = data; fn() }
    })
  }
  const sync = () => changes.forEach(fn => fn())
  const reactive = o => new Proxy(o, { set(obj, key, v) { obj[key] = v; sync(); return true } })
  const context = {
    ...session, ...format, bookingWindow, formatMinutes, serviceDuration, amount, familyHint,
    ref, shallowRef: ref, reactive, watch, computed: get => ({ get value() { return get() } }),
    serviceAreas: ref(changeArea || area), savingArea: ref(false), confirmBrowsing: ref(false), sessionEndReason: ref(''),
    secondAppearance: ref(appearance === 'B'), thirdAppearance: ref(appearance === 'C'),
    wechatAppId: () => session.app.value, checkAppAccess: async () => {},
    openBookingPlace(target, back) { visits.push({ target, back }); return placeOK },
    onLoad: fn => { hooks.load = fn }, onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
    Date: class extends Date { static now() { return time } },
    uni: { navigateTo: opts => routes.push(opts.url), redirectTo: opts => routes.push(opts.url) },
  }
  for (const [file, names] of [
    ['request/services', 'readService'], ['request/patients', 'readPatientDirectory'],
    ['pages/booking/live-time', 'bookingCalendar'],
    ['pages/booking/live-checkout', 'bookingKey,checkoutPlans,currency,trialView,verifiedPreview'],
    ['pages/booking/live-form', 'useBookingForm'],
  ]) Object.assign(context, evaluate(file + '.js', context, names))
  const { booking } = evaluate(page, context, 'booking')
  hooks.load(query)
  return { ...session, ...booking, ...hooks, visits, routes, sync, serviceAreas: context.serviceAreas,
    paths: () => session.calls.map(call => call.url.split('/testA/')[1]) }
}

function fill(ui, place = hospital) {
  ui.family()
  ui.selectPatient(ui.patients.value[0])
  ui.d.contact = ' 示例联系 '
  ui.d.phone = '010-00000000'
  ui.location()
  ui.visits.at(-1).back(place)
  ui.calendar()
  ui.pickTime({ detail: { value: '10:30' } })
}

test('A/B/C 本人明确选档和方式，按北京时间跨日，试算只发原字段及实际版本，不发送样例或展示名', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    const ui = open([...initial(), options, preview(points)], { appearance })
    await ui.show()
    assert.equal(ui.valid.value, true)
    assert.equal(ui.patient.value, undefined)
    assert.equal(ui.d.phone, '')
    assert.equal(ui.total.value.amount, undefined)
    await ui.reviewDraft()
    assert.equal(ui.calls.length, 3)
    assert.match(ui.message.value, /选择服务对象/)
    fill(ui)
    assert.equal(ui.visits[0].target.role, ui.currentBuyerRole())
    assert.equal(ui.visits[0].target.owner, 'a')
    assert.equal(ui.d.start, Date.parse(at))
    assert.equal(ui.limit.value.earliest, Date.parse('2030-01-01T16:06:00.000Z'))
    assert.equal(ui.dates.value.length, 8)
    assert.equal(ui.dates.value[0].disabled, true)
    assert.match(ui.notice.value, /30分钟 ¥39.01/)
    await ui.reviewDraft()
    assert.equal(ui.panel.value, '结算方式')
    assert.equal(ui.trial.value.total.amount, undefined)
    ui.choosePlan(ui.trial.value.choices[0])
    assert.equal(ui.trial.value.total.amount, 18801)
    ui.togglePoints()
    assert.equal(ui.trial.value.total.amount, 18251)
    await ui.savePlan()
    assert.equal(ui.panel.value, appearance === 'B' ? '费用明细' : '确认预约信息')
    assert.equal(ui.total.value.amount, 18251)
    assert.doesNotMatch(JSON.stringify(ui.total.value), /confirmation|group_1/)
    assert.deepEqual(ui.paths(), ['session/role', 'services/4', 'patients', 'appointments/options', 'appointments/preview'])
    assert.deepEqual(plain(ui.calls[1].data), { area_id: 6 })
    assert.ok(ui.calls.slice(2).every(c => c.header['X-Role-Version'] === buyer.role_version))
    const body = plain(ui.calls[3].data)
    assert.match(body.key, /^[a-zA-Z0-9_-]{1,64}$/)
    assert.deepEqual(body, { key: body.key, duplicate: null, values: {
      service_id: 4, service_version: 0, area_id: 6, patient_id: 11, patient_version: 0,
      hospital_id: 9, hospital_name: null, address: null, selected_skill_ids: [], requested_taker_id: null,
      contact: { name: '示例联系', phone: '010-00000000' }, emergency_contact: null, at, accept_coordination: false,
    } })
    assert.deepEqual(plain(ui.calls[4].data), { ...body, selection: points.selection })
    assert.equal(ui.routes.length + ui.writes.length, 0)
    ui.d.phone = '010-00000001'
    assert.equal(ui.total.value.amount, undefined)
    assert.equal(ui.reviewed.value, false)
  }
})

test('拒绝额外入口参数、地区不符、游客、人员、缺版本、办事资料不完整与未开放天数', async () => {
  for (const args of [{ query: {} }, { query: { id: 4, area: '6' } }, { query: { id: '04', area: '6' } },
    { query: { id: '4', area: '6', pass: 8 } }, { query: { id: '4', area: '7' } }, { saved: null }]) {
    const ui = open(initial(), args)
    await ui.show()
    assert.equal(ui.valid.value, false)
    assert.equal(ui.calls.length, 0)
  }
  for (const replies of [[ok({ ...buyer, role: 'staff', status: 1, can_enter: true })],
    [ok(buyer), project({ version: undefined })], [ok(buyer), project({ requires_presence: false })],
    [ok(buyer), project({}, null)], [ok(buyer), project(), directory([{ ...person, version: undefined }])]]) {
    const ui = open(replies)
    await ui.show()
    assert.equal(ui.valid.value, false)
    assert.equal(ui.d.item, null)
    assert.deepEqual(plain(ui.patients.value), [])
  }
})

test('上门只传地址，未验证地点不发请求，次卡仅试算一份原报价', async () => {
  const ui = open([ok(buyer), project({ location_type: 'home' }), directory(), options, preview(pass)])
  await ui.show()
  fill(ui, hospital)
  assert.equal(ui.visits[0].target.home, true)
  assert.equal(ui.d.location, '')
  await ui.openPlans()
  assert.equal(ui.calls.length, 3)
  ui.location()
  ui.visits.at(-1).back(address)
  await ui.openPlans()
  ui.choosePlan(ui.trial.value.choices[1])
  ui.togglePoints()
  await ui.savePlan()
  assert.equal(ui.total.value.amount, 0)
  assert.equal(ui.total.value.pass, true)
  assert.deepEqual(plain(ui.calls.at(-1).data.selection), pass.selection)
  assert.equal(ui.calls.at(-1).data.values.address, address.address)
  assert.equal(ui.calls.at(-1).data.values.hospital_id, null)
  assert.equal(ui.calls.length, 5)
})

test('地点往返只接一次，保留同一人的输入，项目或档案变化清除旧确认', async () => {
  const ui = open([...initial(), options, preview(), project(), directory(), project(), directory([{ ...person, version: 1 }]),
    project({ version: 1, price_cents: 18899 }), directory()])
  await ui.show()
  fill(ui)
  await ui.openPlans()
  ui.choosePlan(ui.trial.value.choices[0])
  await ui.savePlan()
  ui.closePanel()
  ui.location()
  const visit = ui.visits.at(-1)
  assert.deepEqual(plain(visit.target.selected), hospital)
  ui.hide()
  assert.equal(ui.d.phone, '')
  assert.equal(ui.total.value.amount, undefined)
  visit.back(custom)
  visit.back(hospital)
  await ui.show()
  assert.equal(ui.patient.value.id, 11)
  assert.equal(ui.d.phone, '010-00000000')
  assert.equal(ui.d.location, custom.label)
  assert.equal(ui.d.start, Date.parse(at))
  ui.hide()
  await ui.show()
  assert.equal(ui.patient.value, undefined)
  assert.match(ui.message.value, /档案已变化/)
  ui.hide()
  await ui.show()
  assert.equal(ui.d.price, 18899)
  assert.equal(ui.d.phone, '')
  assert.equal(ui.d.location, '')
  assert.match(ui.message.value, /条件已变化/)
})

test('按服务端明确要求确认紧急联系，换同名对象收回旧人资料，不回写家庭档案', async () => {
  const ui = open([ok(buyer), project(), directory([person, { ...person, id: 12, phone_tail: '0002' }]),
    { statusCode: 422, data: { code: 'emergency_contact_required' } }, options])
  await ui.show()
  fill(ui, custom)
  assert.match(ui.patientLabel.value, /0001/)
  await ui.openPlans()
  assert.equal(ui.panel.value, '本次照护')
  assert.equal(ui.d.reuse, false)
  assert.equal(ui.calls[3].data.values.emergency_contact, null)
  ui.d.reuse = true
  ui.saveCare()
  await ui.openPlans()
  assert.deepEqual(plain(ui.calls[4].data.values.emergency_contact), plain(ui.calls[4].data.values.contact))
  assert.equal(ui.calls[4].data.values.hospital_name, custom.label)
  ui.closePanel()
  ui.family()
  ui.selectPatient(ui.patients.value[1])
  assert.match(ui.patientLabel.value, /0002/)
  assert.equal(ui.d.reuse, false)
  assert.equal(ui.checkedCare.value, false)
  assert.equal(ui.trial.value, null)
})

test('拒绝迟到、价差、撤权、应用或地区切换，不从错误消息回显内部信息', async () => {
  for (const action of [ui => { ui.profile.value = { user_no: 'b' } }, ui => { ui.configurationStatus.value = 'disabled' },
    ui => { ui.serviceAreas.value = { ...area, id: 7 } }, ui => { ui.unverifiedRenewals.value++ },
    ui => { ui.app.value = 'testB' }, ui => ui.unload()]) {
    const wait = delayed(options)
    const ui = open([...initial(), wait.handler])
    await ui.show()
    fill(ui)
    const run = ui.openPlans()
    await wait.started
    action(ui)
    ui.sync()
    wait.release()
    await run
    assert.equal(ui.trial.value, null)
    assert.equal(ui.d.phone, '')
    assert.equal(ui.valid.value, false)
  }
  for (const response of [invalid, Error('网络故障'), preview({ ...cash, quote: { ...quote, available_points: 0 } })]) {
    const ui = open([...initial(), options, response])
    await ui.show()
    fill(ui)
    await ui.openPlans()
    ui.choosePlan(ui.trial.value.choices[0])
    await ui.savePlan()
    assert.equal(ui.total.value.amount, undefined)
    assert.doesNotMatch(ui.message.value, /内部资料/)
    assert.equal(ui.d.contact, ' 示例联系 ')
  }
})

test('保留三套原版和离线分支，正式表单无样例、无支付、无未接通的备注和能力输入', () => {
  const live = source(page) + source('pages/booking/components/booking_third.vue') + source('pages/booking/live-form.js')
  const offline = source(page, true)
  for (const part of ['booking-third', 'careIcons.document', 'bc-card contacts', 'class="calendar"', 'class="plan-summary"']) {
    assert.ok(live.includes(part) && offline.includes(part), part)
  }
  assert.doesNotMatch(live, /\/mock\/|store\/(?:local|catalog|account|booking)|requestPayment|booking\/pay|setStorage|d\.remark|d\.ability|d\.task/)
  assert.doesNotMatch(offline, /live-form|place-link/)
  assert.match(offline, /booking\/pay/)
})
