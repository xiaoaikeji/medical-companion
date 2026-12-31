import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'
import { localTime } from '../utils/format.js'

const buyer = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const staff = { ...buyer, role: 'staff', role_version: 'b'.repeat(64) }
const number = '001234567890'
const path = 'appointments/' + number
const order = {
  id: 1, number, version: 3, service_name: '短时陪诊', status: 'scheduled',
  payment_status: 'paid', refund_status: 'none', amount_due: 15901, paid: 15901, refunded: 0,
  scheduled_at: '2026-12-29T23:15:00.000Z', created_at: '2026-12-29T10:00:00.000Z', completed_at: null,
}
const row = fields => ok({ ...order, ...fields })
const working = fields => row({ status: 'in_service', ...fields })
const materials = ok({ number, version: 3, progress: 'ready', required: [], missing: [], pending: [], due_at: null })
const codeReply = (fields = {}) => ok({ number, version: 3, code: '000012', ...fields })
const agreement = (fields = {}) => ok({
  number, version: 4, state: 'in_service',
  early_agreed_at: '2026-12-30T00:00:00.000Z', expected_end_at: '2026-12-30T01:00:00.000Z', ...fields,
})

function evaluate(file, context, names) {
  const code = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
    .split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function open(replies, { appearance = 'A', role = buyer } = {}) {
  const session = accountRuntime('appointments', 'readAppointment', [ok(role), ...replies])
  session.profile.value = { user_no: 'a' }
  const hooks = {}, changes = [], routes = []
  const ref = value => ({ value })
  const context = {
    ...session, ...display, localTime, ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    uni: { navigateTo: options => routes.push(options), showToast() {} },
    watch: (_, handler) => changes.push(handler), checkAppAccess: async () => {},
    secondAppearance: ref(appearance === 'B'), thirdAppearance: ref(appearance === 'C'),
    onLoad: fn => { hooks.load = fn }, onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
  }
  for (const [file, names] of [
    ['request/account-page.js', 'readAccountItem,postAppointmentAction,nonEmptyText,nonNegativeInt,positiveInt,parseTimestamp'],
    ['request/appointment-progress.js', 'readAppointmentMaterials,readAppointmentCompletion'],
    ['request/appointment-feedback-status.js', 'readAppointmentFeedbackStatus'],
    ['request/appointment-cancellation.js', 'cancelAppointment'],
    ['request/appointment-completion.js', 'agreeAppointmentEarlyEnd,confirmAppointmentCompletion'],
    ['request/staff-orders.js', 'requestAppointmentStartCode'],
    ['pages/orders/live-actions.js', 'useBuyerActions'],
  ]) Object.assign(context, evaluate(file, context, names))
  const { useAppointmentDetail } = evaluate('pages/orders/live-detail.js', context, 'useAppointmentDetail')
  const ui = evaluate('pages/orders/detail.vue', { ...context, currentOrder: useAppointmentDetail },
    'order,statusText,progress,reload,buyerView,begin,dismiss,submit,check,openSection')
  hooks.load({ no: number })
  return {
    ...session, ...ui, ...hooks, routes,
    view: () => ui.buyerView.value,
    changed: () => changes.forEach(fn => fn()),
    paths: () => session.calls.map(call => call.url.split('/testA/')[1]),
    posts: () => session.calls.filter(call => call.method === 'POST'),
  }
}

async function scheduled(replies = [], options) {
  const ui = open([row(), materials, ...replies], options)
  await ui.show()
  return ui
}
async function inService(replies = [], options) {
  const ui = open([working(), ...replies], options)
  await ui.show()
  return ui
}
// 展示出来的任何内容里都不应带有验证码。
function assertNoCode(ui) {
  assert.equal(ui.view().code, '')
  assert.doesNotMatch(JSON.stringify([ui.order.value, ui.progress.value, ui.view(), ui.writes, ui.routes]), /000012/)
}

test('已付或权益结清的已排定原单，A/B/C 均须明确确认到场后读码；不自动读取，保留前导零', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    for (const fields of [{}, { payment_status: 'covered', amount_due: 0, paid: 0 }]) {
      const ui = open([row(fields), materials, codeReply(), codeReply()], { appearance })
      await ui.show()
      assert.equal(ui.view().canCode, true)
      assert.equal(ui.view().canEarly, false)
      await ui.submit()
      ui.begin('code')
      assert.equal(ui.view().panel, 'code')
      assert.equal(ui.posts().length, 0)
      await ui.submit()
      assert.equal(ui.view().code, '000012')
      const [post] = ui.posts()
      assert.ok(post.url.endsWith(path + '/start_code'))
      assert.deepEqual(plain(post.data), { arrived: true, version: 3 })
      assert.equal(post.header['X-Role-Version'], buyer.role_version)
      await ui.submit()
      assert.equal(ui.posts().length, 1)
      assert.equal(ui.writes.length, 0)
      assert.equal(ui.routes.length, 0)
      assert.equal(ui.view().notice, '')
      ui.dismiss()
      assertNoCode(ui)
      ui.begin('code')
      assert.equal(ui.view().code, '')
      assert.equal(ui.posts().length, 1)
      await ui.submit()
      assert.equal(ui.view().code, '000012')
      assert.equal(ui.posts().length, 2)
    }
  }
})

test('仅符合条件的原单开放读码与提前结束，服务人员身份两者都不开放', async () => {
  for (const [fields, code, early] of [
    [{ status: 'pending_confirmation' }, false, false],
    [{ payment_status: 'review' }, false, false],
    [{ payment_status: 'paying', paid: null }, false, false],
    [{ refund_status: 'processing' }, false, false],
    [{ refund_status: 'partial', refunded: 100 }, false, false],
    [{ amount_due: null }, false, false],
    [{ completed_at: '2026-12-30T01:00:00.000Z' }, false, false],
    [{ status: 'in_service' }, false, true],
    [{ status: 'in_service', completed_at: '2026-12-30T01:00:00.000Z' }, false, false],
    [{ status: 'pending_completion' }, false, false],
    [{ status: 'cancelled' }, false, false],
  ]) {
    const ui = open([row(fields), materials])
    await ui.show()
    assert.equal(ui.view().canCode, code, JSON.stringify(fields))
    assert.equal(ui.view().canEarly, early, JSON.stringify(fields))
    if (!code) ui.begin('code')
    if (!early) ui.begin('early')
    assert.equal(ui.view().panel, null)
    assert.equal(ui.posts().length, 0)
  }
  const ui = open([row(), materials], { role: staff })
  await ui.show()
  ui.begin('code')
  await ui.submit()
  assert.equal(ui.view().canCode, false)
  assert.equal(ui.posts().length, 0)
})

test('读码途中连点只请求一次，其他操作和本单入口暂停', async () => {
  const wait = delayed(codeReply())
  const ui = await scheduled([wait.handler])
  ui.begin('code')
  const first = ui.submit()
  const second = ui.submit()
  await wait.started
  assert.equal(ui.view().reading, true)
  assert.equal(ui.view().canCancel, false)
  assert.equal(ui.view().canCheck, false)
  ui.begin('cancel')
  ui.openSection('after')
  await ui.check()
  assert.equal(ui.view().panel, 'code')
  assert.equal(ui.routes.length, 0)
  wait.release()
  await Promise.all([first, second])
  assert.equal(ui.posts().length, 1)
  assert.equal(ui.view().code, '000012')
  ui.openSection('after')
  assert.equal(ui.routes.length, 0)
})

const interruptions = {
  hide: ui => ui.hide(),
  unload: ui => ui.unload(),
  reload: ui => ui.reload(),
  account: ui => { ui.profile.value = { user_no: 'b' }; ui.changed() },
  signOut: ui => { ui.signedIn.value = false; ui.changed() },
  renewal: ui => { ui.unverifiedRenewals.value++; ui.changed() },
  app: ui => { ui.app.value = 'testB'; ui.changed() },
  configuration: ui => { ui.configurationStatus.value = 'loading'; ui.changed() },
  role: ui => ui.switchSessionRole(ui.currentBuyerRole(), 'staff'),
}

test('页面或归属变化清除已显示的验证码，迟到的回执不回填', async () => {
  for (const [name, change] of Object.entries(interruptions)) {
    // 身份切换没有响应式通知，只能从另一页面发起，本页届时已隐藏。
    if (name !== 'role') {
      const shown = await scheduled([codeReply(), row(), materials])
      shown.begin('code')
      await shown.submit()
      assert.equal(shown.view().code, '000012', name)
      await change(shown)
      assert.equal(shown.view().panel, null, name)
      assertNoCode(shown)
    }
    const wait = delayed(codeReply())
    const extra = name === 'role' ? [ok(staff)] : [row(), materials]
    const ui = await scheduled([wait.handler, ...extra])
    ui.begin('code')
    const pending = ui.submit()
    await wait.started
    await change(ui)
    wait.release()
    await pending
    assertNoCode(ui)
    assert.equal(ui.posts().filter(call => call.url.endsWith('/start_code')).length, 1, name)
  }
})

test('确认到场前上下文已变化时不发请求', async () => {
  for (const [name, change] of Object.entries(interruptions)) {
    for (const [kind, load] of [['code', scheduled], ['early', inService]]) {
      const ui = await load(name === 'role' ? [ok(staff)] : [row(), materials])
      ui.begin(kind)
      await change(ui)
      await ui.submit()
      assert.equal(ui.posts().filter(call => call.url.includes(path)).length, 0, name + kind)
    }
  }
})

test('关闭弹层后丢弃迟到的验证码；版本前进时关闭后重读原单', async () => {
  const wait = delayed(codeReply())
  const closed = await scheduled([wait.handler])
  closed.begin('code')
  const pending = closed.submit()
  await wait.started
  closed.dismiss()
  closed.begin('code')
  assert.equal(closed.view().panel, null)
  wait.release()
  await pending
  assertNoCode(closed)
  assert.equal(closed.view().canCode, true)
  assert.equal(closed.paths().filter(item => item === path).length, 1)

  const ui = await scheduled([codeReply({ version: 4 }), row({ version: 4 }), ok({
    number, version: 4, progress: 'ready', required: [], missing: [], pending: [], due_at: null,
  })])
  ui.begin('code')
  await ui.submit()
  assert.equal(ui.view().code, '000012')
  await ui.dismiss()
  assertNoCode(ui)
  assert.equal(ui.paths().filter(item => item === path).length, 2)
})

test('读码失败只给本地提示，不原地重试，可刷新原单', async () => {
  for (const [bad, guidance] of [
    [{ statusCode: 409, data: { code: 'not_arrived', message: 'RAW' } }, /实际到场/],
    [Error('RAW'), /暂时无法读取/],
    [{ statusCode: 500, data: { message: 'RAW' } }, /暂时无法读取/],
    [codeReply({ code: 12 }), /暂时无法读取/],
    [codeReply({ number: '111122223333' }), /暂时无法读取/],
    [codeReply({ version: 2 }), /暂时无法读取/],
  ]) {
    const ui = await scheduled([bad, row(), materials])
    ui.begin('code')
    await ui.submit()
    assert.match(ui.view().error, guidance)
    assert.doesNotMatch(JSON.stringify(ui.view()), /RAW/)
    assertNoCode(ui)
    await ui.submit()
    assert.equal(ui.posts().length, 1)
    await ui.check()
    assert.equal(ui.view().panel, null)
    assert.equal(ui.view().error, '')
    assert.equal(ui.view().canCode, true)
    assert.equal(ui.posts().length, 1)
  }
  for (const reply of [{ statusCode: 403, data: {} }, { statusCode: 404, data: {} },
    { statusCode: 409, data: { code: 'role_changed' } }]) {
    const ui = await scheduled([reply])
    ui.begin('code')
    await ui.submit()
    assert.equal(ui.order.value, null)
    assert.equal(ui.view().panel, null)
  }
})

test('A/B/C 服务中单独确认提前结束，连点只写一次，回执匹配后重读原单且不确认完成', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    const wait = delayed(agreement())
    const ui = await inService([wait.handler, working({ version: 4 }), working({ version: 4 })], { appearance })
    assert.equal(ui.view().canEarly, true)
    assert.equal(ui.view().canConfirm, false)
    ui.begin('early')
    assert.equal(ui.view().panel, 'early')
    assert.equal(ui.posts().length, 0)
    const first = ui.submit()
    const second = ui.submit()
    await wait.started
    assert.equal(ui.view().info, '')
    ui.begin('early')
    assert.equal(ui.view().panel, null)
    wait.release()
    await Promise.all([first, second])
    assert.equal(ui.posts().length, 1)
    assert.ok(ui.posts()[0].url.endsWith(path + '/completion/early_agreement'))
    assert.deepEqual(plain(ui.posts()[0].data), { version: 3 })
    assert.equal(ui.posts()[0].header['X-Role-Version'], buyer.role_version)
    assert.deepEqual(ui.paths(), ['session/role', path, path + '/completion/early_agreement', path])
    assert.equal(ui.order.value.status, '服务中')
    assert.match(ui.view().info, /已记录您同意提前结束/)
    assert.equal(ui.view().canEarly, false)
    assert.equal(ui.view().canConfirm, false)
    assert.equal(ui.view().notice, '')
    ui.hide()
    assert.equal(ui.view().info, '')
    await ui.show()
    assert.match(ui.view().info, /已记录/)
    assert.equal(ui.view().canEarly, false)
    ui.openSection('extra')
    assert.equal(ui.routes.length, 1)
  }
})

test('提前结束 409 给出指引并等待手动刷新，不自动重试', async () => {
  const ui = await inService([{ statusCode: 409, data: { code: 'conflict', message: 'RAW' } }, working()])
  ui.begin('early')
  await ui.submit()
  assert.match(ui.view().notice, /可办理时间/)
  assert.doesNotMatch(JSON.stringify(ui.view()), /RAW/)
  assert.equal(ui.view().info, '')
  assert.equal(ui.view().canEarly, false)
  assert.equal(ui.view().canCheck, true)
  ui.begin('early')
  await ui.submit()
  assert.equal(ui.posts().length, 1)
  await ui.check()
  assert.equal(ui.view().notice, '')
  assert.equal(ui.view().canEarly, true)
  assert.equal(ui.posts().length, 1)
})

test('提前结束结果未知或回执不匹配时不报告同意', async () => {
  for (const bad of [Error('offline'), agreement({ version: 3 }), agreement({ number: '111122223333' }),
    agreement({ state: 'completed' }), agreement({ early_agreed_at: null })]) {
    const ui = await inService([bad, working()])
    ui.begin('early')
    await ui.submit()
    assert.equal(ui.view().info, '')
    assert.equal(ui.view().canEarly, false)
    assert.equal(ui.view().canCheck, true)
    assert.match(ui.view().notice, /未确认/)
    await ui.submit()
    assert.equal(ui.posts().length, 1)
  }
})

test('提前结束写入途中隐藏或换身份，迟到结果不重放，不回填旧页面', async () => {
  for (const [reply, recorded] of [[agreement(), true], [Error('offline'), false]]) {
    const wait = delayed(reply)
    const ui = await inService([wait.handler, working()])
    ui.begin('early')
    const pending = ui.submit()
    await wait.started
    ui.hide()
    await ui.show()
    assert.equal(ui.view().canEarly, false)
    wait.release()
    await pending
    assert.equal(!!ui.view().info, recorded)
    assert.equal(ui.view().canEarly, false)
    assert.equal(ui.view().canCheck, !recorded)
    assert.equal(ui.posts().length, 1)
  }
  for (const name of ['account', 'role', 'unload']) {
    const wait = delayed(agreement())
    const ui = await inService([wait.handler, ok(staff)])
    ui.begin('early')
    const pending = ui.submit()
    await wait.started
    await interruptions[name](ui)
    wait.release()
    await pending
    assert.equal(ui.order.value, null, name)
    assert.equal(ui.view().info, '', name)
    assert.equal(ui.view().canEarly, false, name)
  }
})

test('弹层保留到场警示和提前结束说明，不复制、不记录、不传递验证码', () => {
  const read = file => readFileSync(new URL('../pages/orders/' + file, import.meta.url), 'utf8')
  const component = read('components/buyer_actions.vue')
  assert.match(component, /实际到场前，请勿提供验证码/)
  assert.match(component, /我已当面见到服务人员/)
  assert.match(component, /不会提交或确认服务完成，也不会自动退款/)
  assert.doesNotMatch(component + read('live-actions.js'),
    /setClipboardData|setStorage|console\.|navigateTo|selectable|user-select|setInterval|setTimeout/)
})
