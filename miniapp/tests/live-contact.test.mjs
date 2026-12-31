import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { localTime } from '../utils/format.js'
import { accountRuntime, credential, delayed, ok, plain } from './account-runtime.mjs'

const page = 'pages/orders/change.vue'
const logic = 'pages/orders/live-contact.js'
const ORDER_NO = '001234567890'
const CONTACT_PATH = 'appointments/' + ORDER_NO + '/contact'
const BUYER = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }

const makeOrder = (overrides = {}) => ({
  id: 1,
  number: ORDER_NO,
  version: 3,
  service_name: '短时陪诊',
  status: 'pending_confirmation',
  payment_status: 'paid',
  refund_status: 'none',
  amount_due: 15901,
  paid: 15901,
  refunded: 0,
  scheduled_at: '2026-12-29T23:15:00.000Z',
  created_at: '2026-12-29T10:00:00.000Z',
  completed_at: null,
  ...overrides,
})

const makeContact = (overrides = {}) => ({
  number: ORDER_NO,
  version: 3,
  name: '林某',
  phone_tail: '0845',
  remark: '门口集合',
  ...overrides,
})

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

function createHarness({
  orders = [],
  replies = [],
  appearance = 'A',
  owner = 'a',
  requestOverride = null,
} = {}) {
  const session = accountRuntime(
    'appointment-contact',
    'readAppointmentContact,updateAppointmentContact',
    [ok(BUYER), ...replies],
    credential(owner)
  )
  session.profile.value = { user_no: owner }

  const ref = value => ({ value })
  const reactive = obj => obj
  const computed = get => ({ get value() { return get() } })
  const watchers = []
  const watch = (_sources, handler) => {
    watchers.push(handler)
    return () => {}
  }

  let capturedReset = null
  let capturedLoad = null
  const scopeContext = ref(null)
  const scopeMessage = ref('正在读取订单…')
  const scopeFailed = ref(false)
  let generation = 0
  let denied = false
  let orderIndex = 0
  let rolePromise = session.readSessionRole()
  let activeRole = null

  function createCtx(row) {
    const myGen = ++generation
    const target = Object.freeze({ owner, number: row.number, version: row.version })
    const current = () => !denied && myGen === generation
    return {
      row,
      target,
      current,
      deny() {
        if (denied) return
        denied = true
        generation += 1
        scopeContext.value = null
        scopeFailed.value = false
        scopeMessage.value = '当前订单不可访问'
        capturedReset?.()
      },
      async request(apiFn, ...args) {
        if (!activeRole) activeRole = await rolePromise
        if (requestOverride) return requestOverride(apiFn, args, () => session.asBuyer(activeRole, apiFn, ...args))
        return session.asBuyer(activeRole, apiFn, ...args)
      },
    }
  }

  async function runReload() {
    if (denied) return
    const myReloadGen = ++generation
    scopeContext.value = null
    scopeFailed.value = false
    scopeMessage.value = '正在读取订单…'
    capturedReset?.()
    if (orderIndex >= orders.length) {
      scopeFailed.value = true
      scopeMessage.value = '暂时无法读取订单'
      return
    }
    const nextOrder = orders[orderIndex++]
    const row = typeof nextOrder === 'function' ? await nextOrder() : nextOrder
    if (denied || myReloadGen !== generation) return
    if (row instanceof Error) {
      scopeFailed.value = true
      scopeMessage.value = '暂时无法读取订单'
      return
    }
    if (row && (row.statusCode === 403 || row.statusCode === 404)) {
      denied = true
      scopeMessage.value = '当前订单不可访问'
      capturedReset?.()
      return
    }
    const ctx = createCtx(row)
    scopeContext.value = ctx
    try {
      await capturedLoad(ctx)
    } catch (error) {
      if (!ctx.current()) return
      if (error?.statusCode === 403 || error?.statusCode === 404) {
        ctx.deny()
        return
      }
      scopeContext.value = null
      scopeFailed.value = true
      scopeMessage.value = '暂时无法读取联系信息'
      capturedReset?.()
    }
  }

  function useBuyerOrder(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return {
      context: scopeContext,
      message: scopeMessage,
      failed: scopeFailed,
      reload: runReload,
    }
  }

  const baseCtx = {
    ref,
    shallowRef: ref,
    reactive,
    computed,
    watch,
    localTime,
    ...display,
    readAppointmentContact: session.readAppointmentContact,
    updateAppointmentContact: session.updateAppointmentContact,
    useBuyerOrder,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }
  const { useLiveContact } = evaluate(logic, baseCtx, 'useLiveContact')
  const ui = evaluate(
    page,
    { ...baseCtx, useLiveContact },
    'order,contact,ineligible,canEdit,maskedPhone,hasSavedRemark,willClearRemark,remarkLength,form,clearingRemark,pendingConfirm,formError,notice,noticeTone,needsVerification,verificationMessage,submitting,reloading,statusText,failed,canSave,toggleClearRemark,requestSave,cancelConfirm,confirmSave,acknowledgeVerification,reload'
  )

  return {
    ...session,
    ...ui,
    scopeContext,
    scopeFailed,
    scopeMessage,
    isDenied: () => denied,
    paths: () => session.calls.map(call => call.url.split('/testA/')[1]),
    contactPosts: () => session.calls.filter(call => call.method === 'POST' && call.url.endsWith('/' + CONTACT_PATH)),
    contactGets: () => session.calls.filter(call => call.method === 'GET' && call.url.endsWith('/' + CONTACT_PATH)),
    triggerWatch: () => watchers.forEach(fn => fn()),
    hide() {
      generation += 1
      scopeContext.value = null
      capturedReset?.()
    },
    async show() {
      return runReload()
    },
    deny() {
      if (denied) return
      denied = true
      generation += 1
      scopeContext.value = null
      scopeFailed.value = false
      scopeMessage.value = '当前订单不可访问'
      capturedReset?.()
    },
  }
}

test('允许待确认/待服务且已支付或权益结清、无退款无完成时间的订单（含 version 0），外观 A/B/C 只显示尾号与空新号码', async () => {
  for (const appearance of ['A', 'B', 'C']) {
    const h = createHarness({
      appearance,
      orders: [makeOrder({ version: 0, status: 'pending_confirmation', payment_status: 'paid' })],
      replies: [ok(makeContact({ version: 0, phone: '13800000845', extra: 'drop' }))],
    })
    await h.show()
    assert.equal(h.canEdit.value, true)
    assert.equal(h.ineligible.value, false)
    assert.equal(h.maskedPhone.value, '****0845')
    assert.equal(h.form.name, '林某')
    assert.equal(h.form.phone, '')
    assert.equal(h.form.remark, '门口集合')
    assert.deepEqual(plain(h.contact.value), {
      number: ORDER_NO,
      version: 0,
      name: '林某',
      phoneTail: '0845',
      remark: '门口集合',
    })
    assert.equal(h.contactGets().length, 1)
    assert.equal(h.contactGets()[0].header['X-Role-Version'], BUYER.role_version)
    assert.equal(h.writes.length, 0)
  }

  const covered = createHarness({
    orders: [makeOrder({ version: 0, status: 'scheduled', payment_status: 'covered', amount_due: 0, paid: 0 })],
    replies: [ok(makeContact({ version: 0, remark: '' }))],
  })
  await covered.show()
  assert.equal(covered.canEdit.value, true)
  assert.equal(covered.hasSavedRemark.value, false)
  assert.equal(covered.form.phone, '')
})

test('不符合状态的原单不读取联系信息，也不开放编辑', async () => {
  const ineligibleCases = [
    { status: 'pending_payment' },
    { status: 'coordinating' },
    { status: 'pending_settlement' },
    { status: 'in_service' },
    { status: 'pending_completion' },
    { status: 'completed' },
    { status: 'cancelled' },
    { payment_status: 'unpaid' },
    { payment_status: 'paying' },
    { payment_status: 'review' },
    { payment_status: 'settling' },
    { payment_status: 'closed' },
    { refund_status: 'processing' },
    { refund_status: 'partial' },
    { refund_status: 'full' },
    { refunded: 1 },
    { completed_at: '2026-12-30T08:00:00.000Z' },
  ]
  for (const overrides of ineligibleCases) {
    const h = createHarness({ orders: [makeOrder(overrides)], replies: [ok(makeContact())] })
    await h.show()
    assert.equal(h.ineligible.value, true)
    assert.equal(h.canEdit.value, false)
    assert.equal(h.contact.value, null)
    assert.equal(h.contactGets().length, 0)
  }
})

test('仅提交改动字段并要求确认：改姓名不改电话、全量修改后回读并清空新号码输入', async () => {
  const h = createHarness({
    orders: [
      makeOrder({ version: 0 }),
      makeOrder({ version: 1 }),
      makeOrder({ version: 2 }),
    ],
    replies: [
      ok(makeContact({ version: 0 })),
      ok(makeContact({ version: 1, name: '陈某' })),
      ok(makeContact({ version: 1, name: '陈某' })),
      ok(makeContact({ version: 2, name: '周某', phone_tail: '1234', remark: '序号123456' })),
      ok(makeContact({ version: 2, name: '周某', phone_tail: '1234', remark: '序号123456' })),
    ],
  })
  await h.show()
  h.form.name = '  陈某  '
  assert.equal(h.requestSave(), true)
  assert.equal(h.pendingConfirm.value.changes.contact.phone, undefined)
  assert.deepEqual(plain(h.pendingConfirm.value.changes), { contact: { name: '陈某' } })
  await h.confirmSave()

  assert.equal(h.contactPosts().length, 1)
  assert.deepEqual(plain(h.contactPosts()[0].data), { contact: { name: '陈某' }, version: 0 })
  assert.equal('owner' in h.contactPosts()[0].data, false)
  assert.equal(h.contact.value.version, 1)
  assert.equal(h.form.phone, '')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.needsVerification.value, false)

  h.form.name = '周某'
  h.form.phone = ' +86 (138) 0000-1234 '
  h.form.remark = '  序号123456  '
  assert.equal(h.requestSave(), true)
  assert.ok(h.pendingConfirm.value.changes.contact.phone)
  await h.confirmSave()

  assert.equal(h.contactPosts().length, 2)
  assert.deepEqual(plain(h.contactPosts()[1].data), {
    contact: { name: '周某', phone: '+86 (138) 0000-1234' },
    remark: '序号123456',
    version: 1,
  })
  assert.equal(h.maskedPhone.value, '****1234')
  assert.equal(h.form.phone, '')
  assert.equal(h.form.remark, '序号123456')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.writes.length, 0)
})

test('仅改备注不传 contact、阻止无变化提交、严格校验掩码/长度/控制字符/证件号并防确认后篡改', async () => {
  const h = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    replies: [
      ok(makeContact({ version: 3 })),
      ok(makeContact({ version: 4, remark: '大厅门口见' })),
      ok(makeContact({ version: 4, remark: '大厅门口见' })),
    ],
  })
  await h.show()

  // 无变化或仅空白差异
  assert.equal(h.requestSave(), false)
  h.form.name = '  林某  '
  h.form.remark = '  门口集合  '
  assert.equal(h.requestSave(), false)
  assert.equal(h.contactPosts().length, 0)

  // 非法姓名、电话与备注均在本地拦截
  const invalidMutations = [
    f => { f.name = '   ' },
    f => { f.name = '😀'.repeat(101) },
    f => { f.name = '林\n某' },
    f => { f.phone = '****0845' },
    f => { f.phone = '0845' },
    f => { f.phone = '1234567890123456' },
    f => { f.phone = '138abc0845' },
    f => { f.phone = '138\t0845' },
    f => { f.phone = '1'.repeat(14) + ' '.repeat(16) + '1' },
    f => { f.remark = '第一行\n第二行' },
    f => { f.remark = '😀'.repeat(301) },
    f => { f.remark = '1234567' },
    f => { f.remark = '138-1234-5678' },
    f => { f.remark = '证件A123456(7)' },
  ]
  for (const mutate of invalidMutations) {
    h.form.name = '林某'
    h.form.phone = ''
    h.form.remark = '门口集合'
    mutate(h.form)
    assert.equal(h.requestSave(), false)
    assert.ok(h.formError.value.length > 0)
  }
  assert.equal(h.contactPosts().length, 0)

  // 确认后改动表单必须拦截，不发旧确认内容（含触发 watch 清空确认弹窗）
  h.form.name = '林某'
  h.form.phone = ''
  h.form.remark = '大厅门口见'
  assert.equal(h.requestSave(), true)
  h.form.remark = '另一段备注'
  await h.confirmSave()
  assert.equal(h.contactPosts().length, 0)
  assert.equal(h.pendingConfirm.value, null)

  assert.equal(h.requestSave(), true)
  h.form.remark = '大厅门口见'
  h.triggerWatch()
  assert.equal(h.pendingConfirm.value, null)

  // 正常仅改备注，留空电话不发送 contact
  assert.equal(h.requestSave(), true)
  assert.deepEqual(plain(h.pendingConfirm.value.changes), { remark: '大厅门口见' })
  await h.confirmSave()
  assert.equal(h.contactPosts().length, 1)
  assert.deepEqual(plain(h.contactPosts()[0].data), { remark: '大厅门口见', version: 3 })
})

test('显式清空备注需确认，支持恢复，已为空时禁止无意义清空', async () => {
  const h = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    replies: [
      ok(makeContact({ version: 3, remark: '门口集合' })),
      ok(makeContact({ version: 4, remark: '' })),
      ok(makeContact({ version: 4, remark: '' })),
    ],
  })
  await h.show()

  h.toggleClearRemark()
  assert.equal(h.clearingRemark.value, true)
  assert.equal(h.willClearRemark.value, true)
  assert.equal(h.form.remark, '')

  // 可恢复原备注
  h.toggleClearRemark()
  assert.equal(h.clearingRemark.value, false)
  assert.equal(h.form.remark, '门口集合')

  // 再次显式清空并确认提交
  h.toggleClearRemark()
  assert.equal(h.requestSave(), true)
  assert.equal(h.pendingConfirm.value.clearingRemark, true)
  assert.deepEqual(plain(h.pendingConfirm.value.changes), { remark: '' })
  await h.confirmSave()

  assert.equal(h.contactPosts().length, 1)
  assert.deepEqual(plain(h.contactPosts()[0].data), { remark: '', version: 3 })
  assert.equal(h.contact.value.remark, '')
  assert.equal(h.hasSavedRemark.value, false)
  assert.equal(h.noticeTone.value, 'success')

  // 备注为空时点击清空属于无操作
  h.toggleClearRemark()
  assert.equal(h.clearingRemark.value, false)
  assert.equal(h.requestSave(), false)
  assert.equal(h.contactPosts().length, 1)
})

test('读取失败、版本/单号不匹配只提示重试且可恢复，403/404 不可逆拦截', async () => {
  for (const bad of [
    ok(makeContact({ version: 4 })),
    ok(makeContact({ number: '999999999999' })),
    ok(makeContact({ phone_tail: '084' })),
    { statusCode: 409, data: { message: '隐私' } },
    Error('offline'),
  ]) {
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 })],
      replies: [bad, ok(makeContact({ version: 3 }))],
    })
    await h.show()
    assert.equal(h.contact.value, null)
    assert.equal(h.failed.value, true)
    assert.equal(h.isDenied(), false)
    await h.reload()
    assert.equal(h.contact.value.version, 3)
    assert.equal(h.failed.value, false)
  }

  for (const statusCode of [403, 404]) {
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 })],
      replies: [{ statusCode, data: { message: '隐私' } }, ok(makeContact({ version: 3 }))],
    })
    await h.show()
    assert.equal(h.isDenied(), true)
    assert.equal(h.contact.value, null)
    await h.reload()
    assert.equal(h.contactGets().length, 1)
  }
})

test('409 版本冲突触发重读并要求人工核对，role_changed 与 403/404 直接终止', async () => {
  const h = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeContact({ version: 3 })),
      { statusCode: 409, data: { code: 'version_conflict', message: '隐私原文' } },
      ok(makeContact({ version: 4, name: '他人已改' })),
      ok(makeContact({ version: 5, name: '确认后修改' })),
      ok(makeContact({ version: 5, name: '确认后修改' })),
    ],
  })
  await h.show()
  h.form.name = '我想改'
  assert.equal(h.requestSave(), true)
  await h.confirmSave()

  assert.equal(h.contactPosts().length, 1)
  assert.equal(h.needsVerification.value, true)
  assert.equal(h.contact.value.version, 4)
  assert.equal(h.contact.value.name, '他人已改')
  assert.doesNotMatch(h.notice.value, /隐私原文/)
  assert.doesNotMatch(h.verificationMessage.value, /隐私原文/)

  // 未人工确认前禁止继续保存
  assert.equal(h.requestSave(), false)
  await h.confirmSave()
  assert.equal(h.contactPosts().length, 1)

  // 确认核对后同步至最新版本并可提交
  h.acknowledgeVerification()
  assert.equal(h.needsVerification.value, false)
  assert.equal(h.form.name, '他人已改')
  assert.equal(h.form.phone, '')
  h.form.name = '确认后修改'
  assert.equal(h.requestSave(), true)
  await h.confirmSave()
  assert.equal(h.contactPosts().length, 2)
  assert.equal(h.contactPosts()[1].data.version, 4)
  assert.equal(h.contact.value.version, 5)
  assert.equal(h.noticeTone.value, 'success')

  for (const deniedReply of [
    { statusCode: 409, data: { code: 'role_changed' } },
    { statusCode: 403, data: { message: 'forbidden' } },
    { statusCode: 404, data: { message: 'missing' } },
  ]) {
    const d = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
      replies: [ok(makeContact({ version: 3 })), deniedReply],
    })
    await d.show()
    d.form.remark = '尝试修改'
    assert.equal(d.requestSave(), true)
    await d.confirmSave()
    assert.equal(d.isDenied(), true)
    assert.equal(d.contact.value, null)
    assert.equal(d.contactGets().length, 1)
  }
})

test('断网/500/回执异常/并发漂移与回读失败都不暗示成功且不自动重放，均需人工核对', async () => {
  for (const ambiguous of [
    Error('offline'),
    { statusCode: 500, data: { message: 'server error' } },
    { statusCode: 200, data: { number: ORDER_NO, version: 3, name: '林某', phone_tail: '0845', remark: '新备注' } },
  ]) {
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
      replies: [
        ok(makeContact({ version: 3 })),
        ambiguous,
        ok(makeContact({ version: 4, remark: '新备注' })),
      ],
    })
    await h.show()
    h.form.remark = '新备注'
    assert.equal(h.requestSave(), true)
    await h.confirmSave()
    assert.equal(h.contactPosts().length, 1)
    assert.equal(h.needsVerification.value, true)
    assert.notEqual(h.noticeTone.value, 'success')
    assert.equal(h.contact.value.version, 4)
  }

  // 会话刷新导致的 confirmation_required 不自动重发，重读后需人工核对
  let refreshedOnce = true
  const refreshed = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 })],
    replies: [
      ok(makeContact({ version: 3 })),
      ok(makeContact({ version: 3 })),
    ],
    requestOverride: (apiFn, _args, runReal) => {
      if (apiFn.name === 'updateAppointmentContact' && refreshedOnce) {
        refreshedOnce = false
        const error = new Error('登录已恢复，请重新确认')
        error.code = 'confirmation_required'
        return Promise.reject(error)
      }
      return runReal()
    },
  })
  await refreshed.show()
  refreshed.form.remark = '新备注'
  assert.equal(refreshed.requestSave(), true)
  await refreshed.confirmSave()
  assert.equal(refreshed.contactPosts().length, 0)
  assert.equal(refreshed.needsVerification.value, true)
  assert.notEqual(refreshed.noticeTone.value, 'success')
  assert.equal(refreshed.verificationMessage.value, '登录已恢复，未再次提交修改，请核对联系信息。')

  // synthetic malformed receipt via requestOverride (bypasses projectContact to test page-layer check too)
  let firstPost = true
  const malformed = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    replies: [
      ok(makeContact({ version: 3 })),
      ok(makeContact({ version: 4, remark: '新备注' })),
    ],
    requestOverride: (apiFn, _args, runReal) => {
      if (apiFn.name === 'updateAppointmentContact' && firstPost) {
        firstPost = false
        return Promise.resolve({ number: ORDER_NO, version: 99, name: '林某', phone_tail: '0845', remark: '新备注' })
      }
      return runReal()
    },
  })
  await malformed.show()
  malformed.form.remark = '新备注'
  assert.equal(malformed.requestSave(), true)
  await malformed.confirmSave()
  assert.equal(malformed.needsVerification.value, true)
  assert.notEqual(malformed.noticeTone.value, 'success')

  // 合法回执后回读发现版本已继续变化
  const drifted = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 5 })],
    replies: [
      ok(makeContact({ version: 3 })),
      ok(makeContact({ version: 4, remark: '新备注' })),
      ok(makeContact({ version: 5, remark: '再次变更' })),
    ],
  })
  await drifted.show()
  drifted.form.remark = '新备注'
  assert.equal(drifted.requestSave(), true)
  await drifted.confirmSave()
  assert.equal(drifted.needsVerification.value, true)
  assert.notEqual(drifted.noticeTone.value, 'success')
  assert.equal(drifted.contact.value.version, 5)

  // 回读失败时提示需重试，后续重读成功仍要求人工核对
  const rereadFail = createHarness({
    orders: [makeOrder({ version: 3 }), Error('offline'), makeOrder({ version: 4 })],
    replies: [
      ok(makeContact({ version: 3 })),
      ok(makeContact({ version: 4, remark: '新备注' })),
      ok(makeContact({ version: 4, remark: '新备注' })),
    ],
  })
  await rereadFail.show()
  rereadFail.form.remark = '新备注'
  assert.equal(rereadFail.requestSave(), true)
  await rereadFail.confirmSave()
  assert.equal(rereadFail.contact.value, null)
  assert.equal(rereadFail.failed.value, true)
  assert.notEqual(rereadFail.noticeTone.value, 'success')
  await rereadFail.reload()
  assert.equal(rereadFail.contact.value.version, 4)
  assert.equal(rereadFail.needsVerification.value, true)
})

test('单次写入防重复点击，提交中忽略二次确认与编辑入口', async () => {
  const gate = delayed(ok(makeContact({ version: 4, remark: '已保存' })))
  const h = createHarness({
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    replies: [
      ok(makeContact({ version: 3 })),
      gate.handler,
      ok(makeContact({ version: 4, remark: '已保存' })),
    ],
  })
  await h.show()
  h.form.remark = '已保存'
  assert.equal(h.requestSave(), true)

  const p1 = h.confirmSave()
  const p2 = h.confirmSave()
  assert.equal(h.submitting.value, true)
  assert.equal(h.requestSave(), false)
  await gate.started
  assert.equal(h.contactPosts().length, 1)

  gate.release()
  await Promise.all([p1, p2])
  assert.equal(h.submitting.value, false)
  assert.equal(h.contact.value.version, 4)
  assert.equal(h.noticeTone.value, 'success')
})

test('迟到读取、迟到写入（含陈旧 finally）、重置与拒绝访问都不串改新状态', async () => {
  // 迟到读取（成功或失败）不覆盖新页面数据
  for (const lateReply of [ok(makeContact({ version: 3, name: '旧联系人' })), Error('offline')]) {
    const readGate = delayed(lateReply)
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
      replies: [readGate.handler, ok(makeContact({ version: 4, name: '新联系人' }))],
    })
    const first = h.show()
    await readGate.started
    h.hide()
    assert.equal(h.contact.value, null)
    assert.equal(h.form.name, '')
    await h.show()
    readGate.release()
    await first
    assert.equal(h.contact.value.name, '新联系人')
    assert.equal(h.failed.value, false)
  }

  // 迟到写入（成功或失败）的 finally 不能清掉新一次提交的 submitting 或触发旧重读
  // 用 requestOverride 挂起第一次写入，避免同单号模块级锁提前拦截第二次写入的实测请求
  for (const lateResult of [makeContact({ version: 4, remark: '旧写入' }), Error('offline')]) {
    const firstWrite = delayed(lateResult)
    const secondWrite = delayed(ok(makeContact({ version: 4, remark: '新写入' })))
    let interceptFirst = true
    const h = createHarness({
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 3 }), makeOrder({ version: 4 })],
      replies: [
        ok(makeContact({ version: 3 })),
        ok(makeContact({ version: 3 })),
        secondWrite.handler,
        ok(makeContact({ version: 4, remark: '新写入' })),
      ],
      requestOverride: async (apiFn, _args, runReal) => {
        if (apiFn.name === 'updateAppointmentContact' && interceptFirst) {
          interceptFirst = false
          const res = await firstWrite.handler()
          if (res instanceof Error) throw res
          return res
        }
        return runReal()
      },
    })
    await h.show()
    h.form.remark = '旧写入'
    assert.equal(h.requestSave(), true)
    const p1 = h.confirmSave()
    await firstWrite.started

    // 隐藏清空后重进，启动第二次写入
    h.hide()
    assert.equal(h.submitting.value, false)
    assert.equal(h.form.name, '')
    assert.equal(h.form.phone, '')
    assert.equal(h.form.remark, '')
    await h.show()
    h.form.remark = '新写入'
    assert.equal(h.requestSave(), true)
    const p2 = h.confirmSave()
    await secondWrite.started
    assert.equal(h.submitting.value, true)

    // 第一次写入迟到结束，不得清除第二次的 submitting 或触发重读
    firstWrite.release()
    await p1
    assert.equal(h.submitting.value, true)
    assert.equal(h.contactGets().length, 2)

    secondWrite.release()
    await p2
    assert.equal(h.submitting.value, false)
    assert.equal(h.contact.value.version, 4)
    assert.equal(h.contact.value.remark, '新写入')
    assert.equal(h.noticeTone.value, 'success')
  }

  // 写入后重读途中隐藏页面，迟到的重读结果不得回填提示或联系信息
  const rereadGate = delayed(makeOrder({ version: 4 }))
  const hr = createHarness({
    orders: [makeOrder({ version: 3 }), rereadGate.handler],
    replies: [
      ok(makeContact({ version: 3 })),
      ok(makeContact({ version: 4, remark: '已写入' })),
      ok(makeContact({ version: 4, remark: '已写入' })),
    ],
  })
  await hr.show()
  hr.form.remark = '已写入'
  assert.equal(hr.requestSave(), true)
  const writeAndReload = hr.confirmSave()
  await rereadGate.started
  hr.hide()
  rereadGate.release()
  await writeAndReload
  assert.equal(hr.contact.value, null)
  assert.equal(hr.notice.value, '')
  assert.equal(hr.needsVerification.value, false)
  assert.equal(hr.reloading.value, false)

  // 拒绝访问同步清空敏感输入且迟到写回不回填
  const deniedGate = delayed(ok(makeContact({ version: 4, name: '不应出现' })))
  const d = createHarness({
    orders: [makeOrder({ version: 3 })],
    replies: [ok(makeContact({ version: 3 })), deniedGate.handler],
  })
  await d.show()
  d.form.phone = '13800001111'
  d.form.remark = '新备注'
  assert.equal(d.requestSave(), true)
  const pending = d.confirmSave()
  await deniedGate.started
  d.deny()
  assert.equal(d.contact.value, null)
  assert.equal(d.form.name, '')
  assert.equal(d.form.phone, '')
  assert.equal(d.form.remark, '')
  assert.equal(d.submitting.value, false)
  deniedGate.release()
  await pending
  assert.equal(d.contact.value, null)
  assert.equal(d.notice.value, '')
})

test('预览模式完整保留原功能，正式模式隔离其余业务、存储与日志', () => {
  const preview = source(page, true)
  const live = source(page) + '\n' + source(logic)

  for (const token of ['mayAmend', 'amend', 'changeRequest', '改期', '换人', '换对象', '变更地点', '换项目']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-contact/)

  for (const token of ['useBuyerOrder', 'readAppointmentContact', 'updateAppointmentContact']) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|booking|orders)|\/mock\/|改期|换人|换对象|变更地点|换项目|setStorage|getStorage|console\.|\bonLoad\b|\bonShow\b|\bonHide\b|\bonUnload\b/
  )
})
