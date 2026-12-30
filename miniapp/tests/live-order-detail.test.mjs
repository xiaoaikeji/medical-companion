import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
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
    ...session, ...display, localTime, ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    watch: (_, handler) => changes.push(handler), checkAppAccess: async () => {},
    secondAppearance: ref(appearance === 'B'), thirdAppearance: ref(appearance === 'C'),
    onLoad: fn => { hooks.load = fn }, onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
  }
  Object.assign(context, evaluate('request/account-page.js', context, 'readAccountItem,nonEmptyText,nonNegativeInt,parseTimestamp'))
  Object.assign(context, evaluate('request/appointment-progress.js', context, 'readAppointmentMaterials,readAppointmentCompletion'))
  Object.assign(context, evaluate('request/appointment-feedback-status.js', context, 'readAppointmentFeedbackStatus'))
  const { useAppointmentDetail } = evaluate(logic, context, 'useAppointmentDetail')
  const ui = evaluate(page, { ...context, currentOrder: useAppointmentDetail },
    'order,journey,progress,progressError,statusText,failed,reload,itemized,showDetails,joinedQuote')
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
    assert.equal(ui.itemized.value, appearance !== 'A')
    assert.equal(ui.showDetails.value, appearance === 'A')
    assert.equal(ui.joinedQuote.value, false)
    assert.deepEqual(plain(ui.journey.value), {
      title: '待支付', name: '短时陪诊', time: '2026-12-30 07:15', expected: false, note: '',
    })
    assert.deepEqual(plain(ui.order.value), {
      status: '待支付', name: '短时陪诊', time: '2026-12-30 07:15', expected: false, note: '',
      no: number, created: '2026-12-29 18:00', completed: null,
      payment: '未支付', due: '¥159.01', paid: '¥0', refund: '无退款', returned: null,
    })
  }
})

test('原单应付、实付、已退与三种状态独立，未知、免现金、核账、分笔在途和取消不互相推断', async () => {
  for (const [fields, expected] of [
    [{ status: 'coordinating', amount_due: null, scheduled_at: null }, ['待客服协调', '未支付', '待确定', '¥0', '无退款', null]],
    [{ status: 'pending_settlement', payment_status: 'settling', amount_due: 0 }, ['待权益结清', '待权益结清', '¥0', '¥0', '无退款', null]],
    [{ status: 'in_service', payment_status: 'covered', amount_due: 0 }, ['服务中', '权益结清', '¥0', '¥0', '无退款', null]],
    [{ status: 'cancelled', payment_status: 'closed' }, ['已取消', '未付关闭', '¥159.01', '¥0', '无退款', null]],
    [{ payment_status: 'paying', paid: null }, ['待支付', '支付中', '¥159.01', '待核实', '无退款', null]],
    [{ status: 'cancelled', payment_status: 'review', paid: null }, ['已取消', '待核账', '¥159.01', '待核实', '无退款', null]],
    [{ status: 'cancelled', payment_status: 'paid', paid: 15901, refund_status: 'processing' },
      ['已取消', '已支付', '¥159.01', '¥159.01', '退款中', null]],
    [{ status: 'cancelled', payment_status: 'review', paid: 15901, refund_status: 'processing', refunded: 301 },
      ['已取消', '待核账', '¥159.01', '¥159.01', '退款中', '¥3.01']],
    [{ status: 'in_service', payment_status: 'paid', paid: 15901, refund_status: 'partial', refunded: 110 },
      ['服务中', '已支付', '¥159.01', '¥159.01', '部分退款', '¥1.10']],
    [{ status: 'cancelled', payment_status: 'paid', paid: 15901, refund_status: 'full', refunded: 15901 },
      ['已取消', '已支付', '¥159.01', '¥159.01', '全部退款', '¥159.01']],
  ]) {
    const ui = open([row(fields)])
    await ui.show()
    const r = ui.order.value
    assert.deepEqual([r.status, r.payment, r.due, r.paid, r.refund, r.returned], expected)
    if (fields.scheduled_at === null) assert.equal(r.time, null)
    if (fields.paid === null) assert.match(r.note, /勿重复付款/)
  }
  const ui = open([row({ amount_due: Number.MAX_SAFE_INTEGER })])
  await ui.show()
  assert.equal(ui.order.value.due, '¥90071992547409.91')
})

test('只接受单一字符串单号，拒绝访客和人员身份，404 不泄露是否有单', async () => {
  for (const query of [{}, { no: 123456789012 }, { no: [number] }, { no: '123' }, { no: number + ' ' },
    { no: number, owner: 'a' }, { no: number, pay: '1' }]) {
    const ui = open([], { query })
    await ui.show()
    assert.equal(ui.calls.length, 0)
    assert.equal(ui.order.value, null)
  }
  for (const opts of [{ role: staff }, { saved: null }]) {
    const ui = open([row()], opts)
    await ui.show()
    assert.ok(!ui.paths().includes(path))
    assert.equal(ui.order.value, null)
  }
  for (const statusCode of [403, 404]) {
    const ui = open([{ statusCode, data: { message: '隐私' } }, row()])
    await ui.show()
    await ui.reload()
    assert.equal(ui.order.value, null)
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
    assert.equal(ui.order.value, null)
    assert.equal(ui.failed.value, true)
    assert.doesNotMatch(ui.statusText.value, /隐私/)
    await ui.reload()
    assert.equal(ui.order.value.paid, '¥159.01')
    assert.equal(ui.failed.value, false)
  }
})

test('冷启动先核对本人和角色，已核对的角色直接使用，服务器撤权后旧页不再获取新版身份', async () => {
  const cold = open([row()], { profile: null })
  await cold.show()
  assert.deepEqual(cold.paths(), ['me', 'session/role', path])
  assert.equal(cold.order.value.no, number)
  const ui = open([{ statusCode: 409, data: { code: 'role_changed' } }, row()])
  await ui.readSessionRole()
  await ui.show()
  await ui.reload()
  assert.deepEqual(ui.paths(), ['session/role', path])
  assert.equal(ui.order.value, null)
  assert.match(ui.statusText.value, /身份已变化/)
  const disabled = open([{ statusCode: 403, data: { code: 'account_disabled' } }])
  await disabled.show()
  assert.equal(disabled.signedIn.value, false)
  assert.equal(disabled.order.value, null)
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
    assert.equal(ui.order.value.name, '新记录')
    assert.equal(ui.failed.value, false)
    ui.hide()
    assert.equal(ui.order.value, null)
  }
  const wait = delayed(row())
  const ui = open([wait.handler])
  const pending = ui.show()
  await wait.started
  ui.unload()
  wait.release()
  await pending
  assert.equal(ui.order.value, null)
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
    assert.equal(ui.order.value, null)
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
  assert.equal(ui.order.value, null)
  assert.equal(ui.paths().filter(item => item === path).length, 1)
  for (const response of [ok(credential('b')), ok(credential(undefined)), ok(credential('a'))]) {
    const renewed = open([expired, response, row()])
    await renewed.show()
    assert.equal(renewed.order.value, null)
    assert.equal(renewed.paths().filter(item => item === path).length, 1)
  }
})

test('三套外观复用定稿和原图位，预览保留原操作，正式只展示读回的字段和重试', () => {
  const live = source(page) + source(logic) + source(third)
  const preview = source(page, true) + source(third, true)
  assert.match(source(page, true), /currentOrder.*store\/booking/)
  assert.match(source(page, true), /@tap="returnToOrders"/)
  assert.doesNotMatch(preview, /live-detail|progressError/)
  assert.match(live, /useAppointmentDetail as currentOrder/)
  assert.match(live, /:trip="journey"/)
  assert.doesNotMatch(live, /store\/(?:local|booking|orders)|\/mock\/|navigateTo|switchTab|requestPayment|setStorage|待补时间|待确认地点/)
  assert.deepEqual(live.match(/@tap="[^"]+"/g), ['@tap="reload"'])
  for (const path of new Set(live.match(/\/static\/care\/[\w./-]+\.(?:svg|png)/g))) {
    assert.ok(readFileSync(new URL('..' + path, import.meta.url)).length, path)
  }
  for (const part of ['bc-hero', 'bc-card itinerary', 'bc-head status', 'order-watch.svg', 'c-clinic.svg', '费用与订单']) {
    assert.ok(live.includes(part) && preview.includes(part), part)
  }
})

const paid = { payment_status: 'paid', paid: 15901, version: 7 }
const waiting = { ...paid, status: 'pending_confirmation' }
const due = '2026-12-31T01:00:00.000Z'
const materials = { number, version: 7, progress: 'missing', required: [1, 2], missing: [1], pending: [1, 2], due_at: due }
const submitted = { ...paid, status: 'pending_completion' }
const completed = { ...paid, status: 'completed', completed_at: '2026-12-30T08:00:00.000Z' }
const completion = {
  number, version: 7, state: 'pending_completion', label: '待用户确认完成',
  ended_at: '2026-12-30T01:00:00.000Z', completed_at: null, due_at: due, review_due_at: null, paused: false, after_sales: false,
}
const done = { ...completion, state: 'completed', label: '已完成', due_at: null, completed_at: completed.completed_at, after_sales: true }
const feedback = { number, version: 7, required: true, status: 'submitted', access: 'unverified' }
const lines = ui => plain(ui.progress.value).map(({ label, value }) => [label, value])
const hidden = { statusCode: 404 }

test('材料只取本单进度和有效截止，不读号码，不从空清单或无权限推断齐备', async () => {
  for (const [fields, text] of [
    [{}, '待补材料'],
    [{ progress: 'consent', missing: [] }, '待逐项授权'],
    [{ progress: 'waiting', missing: [] }, '接单后授权'],
    [{ progress: 'ready', missing: [], pending: [] }, '材料已齐'],
    [{ progress: 'none', required: [], missing: [], pending: [], due_at: null }, '无需材料'],
  ]) {
    const ui = open([row({ ...waiting, status: fields.progress === 'ready' ? 'scheduled' : waiting.status }),
      ok({ ...materials, ...fields, attachment_ids: ['隐私'] })])
    await ui.show()
    assert.deepEqual(ui.paths(), ['session/role', path, path + '/materials'])
    assert.equal(ui.calls.at(-1).header['X-Role-Version'], buyer.role_version)
    const expected = [['本单材料', text]]
    if (['待补材料', '待逐项授权'].includes(text)) expected.push(['补交截止', '2026-12-31 09:00'])
    assert.deepEqual(lines(ui), expected)
  }
  const unconfirmed = open([row({ ...waiting, payment_status: 'covered', amount_due: 0, paid: 0 }), hidden])
  await unconfirmed.show()
  assert.equal(unconfirmed.paths().at(-1), path + '/materials')
  assert.deepEqual(lines(unconfirmed), [])
  assert.equal(unconfirmed.order.value.payment, '权益结清')
  for (const change of [{ refund_status: 'processing' }, { payment_status: 'review' }, { amount_due: null }]) {
    const ui = open([row({ ...waiting, ...change }), ok(materials)])
    await ui.show()
    assert.deepEqual(ui.paths(), ['session/role', path])
    assert.deepEqual(lines(ui), [])
  }
})

test('同单同版才续读反馈状态，区分暂停、选填跳过、正式完成和提前结束，无已读、回执、内容或支付请求', async () => {
  for (const [main, result, answer, expected] of [
    [submitted, completion, ok(feedback), [['自动确认', '2026-12-31 09:00'], ['服务反馈', '已提交']]],
    [submitted, { ...completion, paused: true, due_at: null }, hidden, [['自动确认', '已暂停']]],
    [completed, done, ok({ ...feedback, required: false, status: 'skipped', access: 'not_applicable' }), [['服务反馈', '选填，已跳过']]],
    [completed, { ...done, label: '提前结束，已处理' }, null, []],
  ]) {
    const ui = open([row(main), ok({ ...result, internal_note: '隐私' }), answer])
    await ui.show()
    const paths = ['session/role', path, path + '/completion']
    if (answer) paths.push(path + '/feedback/status')
    assert.deepEqual(ui.paths(), paths)
    assert.ok(ui.calls.slice(1).every(c => c.method === 'GET' && !c.data && c.header['X-Role-Version'] === buyer.role_version))
    assert.equal(ui.writes.length, 0)
    assert.equal(ui.order.value.status, result.label)
    assert.equal(ui.order.value.completed, main === completed ? '2026-12-30 16:00' : null)
    assert.deepEqual(lines(ui), [['服务结束', '2026-12-30 09:00'], ...expected])
  }
})

test('错版、错状态和完成时间变化不拼接，不续查反馈，须从原单重新加载', async () => {
  for (const [main, result] of [
    [waiting, ok({ ...materials, version: 8 })], [submitted, ok({ ...completion, version: 6 })],
    [submitted, ok(done)], [completed, ok({ ...done, completed_at: due })],
    [completed, { statusCode: 409, data: { code: 'progress_mismatch' } }],
  ]) {
    const ui = open([row(main), result, row(completed), ok(done), ok(feedback)])
    await ui.show()
    assert.equal(ui.order.value, null)
    assert.equal(ui.failed.value, true)
    assert.deepEqual(lines(ui), [])
    assert.equal(ui.calls.length, 3)
    await ui.reload()
    assert.deepEqual(ui.paths().slice(3), [path, path + '/completion', path + '/feedback/status'])
    assert.deepEqual(lines(ui).at(-1), ['服务反馈', '已提交'])
  }
})

test('错单、反馈错版、附带正文或断网不展示该项，保留已核实的主单并可重新读取', async () => {
  for (const data of [ok({ ...feedback, number: '111122223333' }), ok({ ...feedback, version: 9 }),
    ok({ ...feedback, text: '隐私' }), Error('offline')]) {
    const ui = open([row(completed), ok(done), data, row(completed), ok(done), ok(feedback)])
    await ui.show()
    assert.equal(ui.order.value.no, number)
    assert.deepEqual(lines(ui), [['服务结束', '2026-12-30 09:00']])
    assert.equal(ui.progressError.value, '反馈状态暂时无法核实')
    await ui.reload()
    assert.equal(ui.progressError.value, '')
    assert.deepEqual(lines(ui).at(-1), ['服务反馈', '已提交'])
  }
  const ui = open([row(waiting), ok({ ...materials, number: '111122223333' })])
  await ui.show()
  assert.deepEqual(lines(ui), [])
  assert.equal(ui.progressError.value, '材料进度暂时无法核实')
})

test('核对完成进度或反馈时失效和乱序，收回原单与进度，旧请求不再续查', async () => {
  for (const change of [ui => ui.hide(), ui => { ui.unverifiedRenewals.value++ },
    ui => { ui.profile.value = { user_no: 'b' } }, ui => { ui.app.value = 'testB' },
    ui => { ui.configurationStatus.value = 'disabled' }, ui => ui.switchSessionRole(ui.currentBuyerRole(), 'staff')]) {
    const wait = delayed(ok(completion))
    const ui = open([row(submitted), wait.handler, ok(staff)])
    const pending = ui.show()
    await wait.started
    await change(ui)
    wait.release()
    await pending
    assert.equal(ui.order.value, null)
    assert.deepEqual(lines(ui), [])
    assert.ok(!ui.paths().includes(path + '/feedback/status'))
  }
  const wait = delayed(ok(feedback))
  const ui = open([row(completed), ok(done), wait.handler, row({ ...paid, status: 'cancelled', version: 8 })])
  const stale = ui.show()
  await wait.started
  ui.hide()
  assert.deepEqual(lines(ui), [])
  await ui.show()
  wait.release()
  await stale
  assert.equal(ui.order.value.status, '已取消')
  assert.deepEqual(lines(ui), [])
})

test('入口状态失去确认立即收回旧单，恢复后重新读，履约进度请求遇到撤权不得继续', async () => {
  const ui = open([row(), row({ version: 8, service_name: '新记录' })])
  ui.configurationStatus.value = 'error'
  await ui.show()
  assert.equal(ui.failed.value, true)
  assert.equal(ui.calls.length, 0)
  ui.configurationStatus.value = 'ready'
  await ui.reload()
  assert.equal(ui.order.value.name, '短时陪诊')
  ui.configurationStatus.value = 'loading'
  ui.changed()
  assert.equal(ui.order.value, null)
  assert.equal(ui.journey.value, null)
  ui.configurationStatus.value = 'ready'
  ui.changed()
  assert.equal(ui.order.value, null)
  await ui.reload()
  assert.equal(ui.order.value.name, '新记录')

  const denied = open([row(submitted), ok(completion), { statusCode: 409, data: { code: 'role_changed' } }])
  await denied.show()
  assert.equal(denied.order.value, null)
  assert.deepEqual(lines(denied), [])
  assert.match(denied.statusText.value, /身份已变化/)
  await denied.reload()
  assert.equal(denied.calls.length, 4)
})
