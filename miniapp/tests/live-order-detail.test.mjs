import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, credential, delayed, expired, ok, plain } from './account-runtime.mjs'
import { localTime } from '../utils/format.js'

const page = 'pages/orders/detail.vue'
const logic = 'pages/orders/live-detail.js'
const third = 'pages/orders/components/detail_third.vue'
const buyer = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const staff = { ...buyer, role: 'staff', role_version: 'b'.repeat(64) }
const number = '001234567890'
const path = 'appointments/' + number
const order = {
  id: 1, number, version: 0, service_name: '短时陪诊', status: 'pending_payment',
  payment_status: 'unpaid', refund_status: 'none', amount_due: 15901, paid: 0, refunded: 0,
  scheduled_at: '2026-12-29T23:15:00.000Z', created_at: '2026-12-29T10:00:00.000Z', completed_at: null,
}
const row = fields => ok({ ...order, ...fields })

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

function open(replies, { query = { no: number }, appearance = 'A', role = buyer, saved, profile = { user_no: 'a' } } = {}) {
  const initial = profile ? [] : [ok({ user_no: 'a' })]
  const session = accountRuntime('appointments', 'readAppointment', [...initial, ok(role), ...replies], saved)
  session.profile.value = profile
  const hooks = {}, changes = []
  const ref = value => ({ value })
  const context = {
    ...session, localTime, ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    watch: (_, handler) => changes.push(handler), checkAppAccess: async () => {},
    secondAppearance: ref(appearance === 'B'), thirdAppearance: ref(appearance === 'C'),
    onLoad: fn => { hooks.load = fn }, onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
  }
  const { useAppointmentDetail } = evaluate(logic, context, 'useAppointmentDetail')
  const ui = evaluate(page, { ...context, currentOrder: useAppointmentDetail }, 'receipt,statusText,failed,reload')
  hooks.load(query)
  return { ...session, ...ui, ...hooks, changed: () => changes.forEach(fn => fn()),
    paths: () => session.calls.map(call => call.url.split('/testA/')[1]) }
}

test('外观 A/B/C 使用本人原单，保留前导零、北京时间和分，不转交原文或收款凭证', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    const ui = open([row({ patient: '不展示', location: '不展示', payment: { receipt: '不展示' } })], { appearance })
    await ui.show()
    assert.deepEqual(ui.paths(), ['session/role', path])
    assert.ok(ui.calls.every(call => call.method === 'GET' && call.data === undefined))
    assert.equal(ui.calls[1].header['X-Role-Version'], buyer.role_version)
    assert.equal(ui.writes.length, 0)
    assert.deepEqual(plain(ui.receipt.value), {
      trip: { title: '待支付', name: '短时陪诊', time: '2026-12-30 07:15', expected: false, note: '' },
      number, created: '2026-12-29 18:00', completed: null,
      payment: '未支付', due: '¥159.01', paid: '¥0', refund: '无退款', returned: '¥0',
    })
  }
})

test('原单应付、实付、已退与三种状态独立，未知、免现金、核账、分笔在途和取消不互相推断', async () => {
  for (const [fields, expected] of [
    [{ status: 'coordinating', amount_due: null, scheduled_at: null }, ['待客服协调', '未支付', '待确定', '¥0', '无退款', '¥0']],
    [{ status: 'pending_settlement', payment_status: 'settling', amount_due: 0 }, ['待权益结清', '待权益结清', '¥0', '¥0', '无退款', '¥0']],
    [{ status: 'in_service', payment_status: 'covered', amount_due: 0 }, ['服务中', '权益结清', '¥0', '¥0', '无退款', '¥0']],
    [{ status: 'cancelled', payment_status: 'closed' }, ['已取消', '未付关闭', '¥159.01', '¥0', '无退款', '¥0']],
    [{ payment_status: 'paying', paid: null }, ['待支付', '支付中', '¥159.01', '待核实', '无退款', '¥0']],
    [{ status: 'cancelled', payment_status: 'review', paid: null }, ['已取消', '待核账', '¥159.01', '待核实', '无退款', '¥0']],
    [{ status: 'cancelled', payment_status: 'review', paid: 15901, refund_status: 'processing', refunded: 301 },
      ['已取消', '待核账', '¥159.01', '¥159.01', '退款中', '¥3.01']],
    [{ status: 'in_service', payment_status: 'paid', paid: 15901, refund_status: 'partial', refunded: 110 },
      ['服务中', '已支付', '¥159.01', '¥159.01', '部分退款', '¥1.10']],
    [{ status: 'cancelled', payment_status: 'paid', paid: 15901, refund_status: 'full', refunded: 15901 },
      ['已取消', '已支付', '¥159.01', '¥159.01', '全部退款', '¥159.01']],
  ]) {
    const ui = open([row(fields)])
    await ui.show()
    const r = ui.receipt.value
    assert.deepEqual([r.trip.title, r.payment, r.due, r.paid, r.refund, r.returned], expected)
    if (fields.scheduled_at === null) assert.equal(r.trip.time, null)
    if (fields.paid === null) assert.match(r.trip.note, /勿重复付款/)
  }
  const ui = open([row({ amount_due: Number.MAX_SAFE_INTEGER })])
  await ui.show()
  assert.equal(ui.receipt.value.due, '¥90071992547409.91')
})

test('只接受单一字符串单号，拒绝访客和人员身份，404 不泄露是否有单', async () => {
  for (const query of [{}, { no: 123456789012 }, { no: [number] }, { no: '123' }, { no: number + ' ' },
    { no: number, owner: 'a' }, { no: number, pay: '1' }]) {
    const ui = open([], { query })
    await ui.show()
    assert.equal(ui.calls.length, 0)
    assert.equal(ui.receipt.value, null)
  }
  for (const opts of [{ role: staff }, { saved: null }]) {
    const ui = open([row()], opts)
    await ui.show()
    assert.ok(!ui.paths().includes(path))
    assert.equal(ui.receipt.value, null)
  }
  for (const statusCode of [403, 404]) {
    const ui = open([{ statusCode, data: { message: '隐私' } }, row()])
    await ui.show()
    await ui.reload()
    assert.equal(ui.receipt.value, null)
    assert.equal(ui.statusText.value, '当前订单不可访问')
    assert.equal(ui.calls.length, 2)
  }
})

test('断网、异常回执、错误单号与无效金额只提示重读，不带旧资料或错误原文', async () => {
  for (const bad of [Error('隐私'), { statusCode: 409, data: { message: '隐私' } }, row({ number: '123456789012' }),
    row({ version: -1 }), row({ version: undefined }), row({ refunded: 1 }), row({ payment_status: 'fake' })]) {
    const ui = open([row(), bad, row({ version: 1, payment_status: 'paid', paid: 15901 })])
    await ui.show()
    await ui.reload()
    assert.equal(ui.receipt.value, null)
    assert.equal(ui.failed.value, true)
    assert.doesNotMatch(ui.statusText.value, /隐私/)
    await ui.reload()
    assert.equal(ui.receipt.value.paid, '¥159.01')
    assert.equal(ui.failed.value, false)
  }
})

test('冷启动先核对本人和角色，已核对的角色直接使用，服务器撤权后旧页不再获取新版身份', async () => {
  const cold = open([row()], { profile: null })
  await cold.show()
  assert.deepEqual(cold.paths(), ['me', 'session/role', path])
  assert.equal(cold.receipt.value.number, number)
  const ui = open([{ statusCode: 409, data: { code: 'role_changed' } }, row()])
  await ui.readSessionRole()
  await ui.show()
  await ui.reload()
  assert.deepEqual(ui.paths(), ['session/role', path])
  assert.equal(ui.receipt.value, null)
  assert.match(ui.statusText.value, /身份已变化/)
  const disabled = open([{ statusCode: 403, data: { code: 'account_disabled' } }])
  await disabled.show()
  assert.equal(disabled.signedIn.value, false)
  assert.equal(disabled.receipt.value, null)
})

test('隐藏立即清空，重进和卸载后迟到的成功或失败都不能回填', async () => {
  for (const late of [row(), Error('offline')]) {
    const wait = delayed(late)
    const ui = open([wait.handler, row({ service_name: '新记录', version: 2 })])
    const first = ui.show()
    await wait.started
    ui.hide()
    await ui.show()
    wait.release()
    await first
    assert.equal(ui.receipt.value.trip.name, '新记录')
    assert.equal(ui.failed.value, false)
    ui.hide()
    assert.equal(ui.receipt.value, null)
  }
  const wait = delayed(row())
  const ui = open([wait.handler])
  const pending = ui.show()
  await wait.started
  ui.unload()
  wait.release()
  await pending
  assert.equal(ui.receipt.value, null)
})

test('换号、切应用、停用、退出、身份变更与不明续登收回详情，恢复后不复用旧页', async () => {
  for (const mutate of [
    ui => { ui.profile.value = { user_no: 'b' } }, ui => { ui.signedIn.value = false },
    ui => { ui.app.value = 'testB' }, ui => { ui.configurationStatus.value = 'disabled' },
    ui => { ui.unverifiedRenewals.value++ },
  ]) {
    const ui = open([row(), row()])
    await ui.show()
    mutate(ui)
    ui.changed()
    assert.equal(ui.receipt.value, null)
    ui.profile.value = { user_no: 'a' }
    ui.signedIn.value = true
    ui.app.value = 'testA'
    ui.configurationStatus.value = 'ready'
    await ui.show()
    assert.equal(ui.calls.length, 2)
  }
  const ui = open([row(), ok(staff), ok(buyer), row()])
  await ui.show()
  ui.hide()
  await ui.switchSessionRole(await ui.switchSessionRole(ui.currentBuyerRole(), 'staff'), 'user')
  await ui.show()
  assert.equal(ui.receipt.value, null)
  assert.equal(ui.paths().filter(item => item === path).length, 1)
  for (const response of [ok(credential('b')), ok(credential(undefined)), ok(credential('a'))]) {
    const renewed = open([expired, response, row()])
    await renewed.show()
    assert.equal(renewed.receipt.value, null)
    assert.equal(renewed.paths().filter(item => item === path).length, 1)
  }
})

test('预览保留原操作，正式三套外观只展示读回的字段和重试，引用的图在发行目录存在', () => {
  const live = source(page) + source(logic) + source(third)
  assert.match(source(page, true), /currentOrder.*store\/booking/)
  assert.match(source(page, true), /@tap="returnToOrders"/)
  assert.doesNotMatch(source(page, true), /live-detail|receipt\.trip/)
  assert.match(live, /useAppointmentDetail as currentOrder/)
  assert.match(live, /:trip="receipt.trip"/)
  assert.doesNotMatch(live, /store\/(?:local|booking|orders)|\/mock\/|navigateTo|switchTab|@tap=|requestPayment|setStorage|待补时间|待确认地点/)
  for (const [, asset] of live.matchAll(/src="(\/static\/care\/[^"]+)"/g)) {
    assert.ok(existsSync(new URL('..' + asset, import.meta.url)), asset)
  }
})
