import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as display from '../pages/orders/display.js'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'
import { localTime } from '../utils/format.js'

const page = 'pages/orders/complaint.vue'
const logic = 'pages/orders/live-complaint.js'
const style = 'pages/orders/live-complaint.scss'

const ORDER_NO = '001234567890'
const ORDER_NO_2 = '009876543210'
const CLAIM_NO = '002345678901'
const CLAIM_NO_2 = '003456789012'
const CLAIM_NO_3 = '004567890123'
const T0 = '2026-12-30T01:00:00.000Z'
const T1 = '2026-12-30T02:30:00.000Z'
const T2 = '2026-12-31T01:00:00.000Z'
const T3 = '2027-01-02T01:00:00.000Z'
const T4 = '2026-12-30T05:00:00.000Z'
const buyer = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const KEY_PATTERN = /^[A-Za-z0-9_-]{1,64}$/

const makeOrder = (fields = {}) => ({
  id: 1,
  number: ORDER_NO,
  version: 3,
  service_name: '短时陪诊',
  status: 'in_service',
  payment_status: 'paid',
  refund_status: 'none',
  amount_due: 15900,
  paid: 15900,
  refunded: 0,
  scheduled_at: T0,
  created_at: T0,
  completed_at: null,
  ...fields,
})

const makeItem = (fields = {}) => ({
  no: CLAIM_NO,
  type: '服务过程',
  version: 1,
  order_version: 3,
  status: 'pending',
  description: '希望核对到场时间',
  submitted_at: T0,
  respond_by: T2,
  resolve_by: T3,
  withdrawn_at: null,
  closed_at: null,
  updates: [],
  ...fields,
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

function mount(replies, { orders = [makeOrder()], appearance = 'A', owner = 'a', onReload, skipRefresh = false } = {}) {
  const session = accountRuntime(
    'appointment-complaints',
    'requestAppointmentComplaint, withdrawAppointmentComplaint',
    [ok(buyer), ...replies],
  )
  session.profile.value = { user_no: owner }
  const ref = value => ({ value })
  const computed = getter => ({ get value() { return getter() } })
  const accountPage = evaluate('request/account-page.js', { ...session },
    'readAccountItem, nonEmptyText, nonNegativeInt, parseTimestamp')
  const feedback = evaluate('request/appointment-feedback.js', { ...accountPage },
    'readAppointmentComplaints')

  const orderQueue = Array.isArray(orders) ? [...orders] : null
  const context = ref(null)
  const message = ref('正在读取订单…')
  const failed = ref(false)
  let visible = false
  let blocked = false
  let generation = 0
  let activeRole = null
  let capturedReset = null
  let capturedLoad = null
  let deniedCount = 0

  function nextOrder() {
    if (orderQueue) return orderQueue.length ? orderQueue.shift() : makeOrder()
    if (typeof orders === 'function') return orders()
    return orders
  }

  function stop(reason = '当前订单不可访问') {
    blocked = true
    generation += 1
    context.value = null
    failed.value = false
    message.value = reason
    deniedCount += 1
    if (capturedReset) capturedReset()
  }

  function hide() {
    visible = false
    generation += 1
    context.value = null
    failed.value = false
    message.value = '正在读取订单…'
    if (capturedReset) capturedReset()
  }

  async function reload() {
    if (blocked || !visible) return
    if (skipRefresh && context.value) return
    generation += 1
    const gen = generation
    context.value = null
    failed.value = false
    message.value = '正在读取订单…'
    if (capturedReset) capturedReset()
    if (onReload) {
      return onReload({
        gen,
        isCurrent: () => visible && !blocked && gen === generation,
        setContext: ctx => { context.value = ctx },
        runLoad: ctx => capturedLoad(ctx),
      })
    }
    try {
      const row = nextOrder()
      if (row instanceof Error) throw row
      if (row && typeof row.statusCode === 'number') {
        const error = new Error(row.data?.message || 'err')
        error.statusCode = row.statusCode
        error.code = row.data?.code
        throw error
      }
      if (!activeRole) activeRole = session.currentBuyerRole() || await session.readSessionRole()
      if (!visible || blocked || gen !== generation) return
      const isCurrent = () => visible && !blocked && gen === generation &&
        session.currentBuyerRole() === activeRole &&
        session.profile.value?.user_no === owner &&
        session.signedIn.value
      const target = Object.freeze({ owner, number: row.number, version: row.version })
      const ctx = {
        row,
        target,
        async request(fn, ...args) {
          try {
            return await session.asBuyer(activeRole, fn, ...args)
          } catch (error) {
            if (gen === generation && (error.statusCode === 403 || ['role_changed', 'role_unavailable'].includes(error.code))) stop()
            throw error
          }
        },
        current: () => isCurrent(),
        deny: () => { if (gen === generation && !blocked) stop('当前订单不可访问') },
      }
      context.value = ctx
      await capturedLoad(ctx)
    } catch (error) {
      if (!visible || blocked || gen !== generation) return
      context.value = null
      if (capturedReset) capturedReset()
      if (error?.statusCode === 403 || error?.statusCode === 404) {
        blocked = true
        deniedCount += 1
        failed.value = false
        message.value = '当前订单不可访问'
        return
      }
      failed.value = true
      message.value = '暂时无法读取订单'
    }
  }

  function useBuyerOrder(reset, load) {
    capturedReset = reset
    capturedLoad = load
    return { context, message, failed, reload }
  }

  const runtime = {
    ref,
    shallowRef: ref,
    computed,
    localTime,
    states: display.states,
    readAppointmentComplaints: feedback.readAppointmentComplaints,
    requestAppointmentComplaint: session.requestAppointmentComplaint,
    withdrawAppointmentComplaint: session.withdrawAppointmentComplaint,
    useBuyerOrder,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
  }
  const mod = evaluate(logic, runtime, 'COMPLAINT_TYPES, useLiveComplaint')
  const ui = evaluate(page, { ...runtime, ...mod },
    'COMPLAINT_TYPES, order, items, expanded, formOpen, showForm, type, text, textLength, formError, notice, pendingAction, busy, uncertain, statusText, failed, reload, toggleCase, openForm, closeForm, selectType, requestSubmit, openWithdraw, cancelConfirm, confirmAction')

  return {
    ...session,
    ...ui,
    context,
    get deniedCount() { return deniedCount },
    open: () => { visible = true; return reload() },
    reopen: () => { visible = true; return reload() },
    hide,
    paths: () => session.calls.map(call => call.url.split('/testA/')[1]),
    writesCalls: () => session.calls.filter(call => call.method === 'POST'),
  }
}

test('empty list and multi-item list render readable Chinese labels, times, replies, next steps and independent expansion', async () => {
  const emptyUi = mount([ok({ number: ORDER_NO, items: [] })])
  await emptyUi.open()
  assert.deepEqual(plain(emptyUi.order.value), {
    no: ORDER_NO, name: '短时陪诊', status: '服务中', version: 3,
  })
  assert.deepEqual(plain(emptyUi.items.value), [])
  assert.equal(emptyUi.showForm.value, true)
  assert.equal(emptyUi.failed.value, false)

  const list = [
    makeItem({
      no: CLAIM_NO,
      type: '服务过程',
      version: 2,
      order_version: 3,
      status: 'processing',
      submitted_at: T0,
      respond_by: T2,
      resolve_by: T3,
      updates: [
        { step: 'reply', at: T1, reply: '已收到反馈并开始核对', next_step: null },
        { step: 'progress', at: T4, reply: null, next_step: '明日上午回访' },
      ],
    }),
    makeItem({
      no: CLAIM_NO_2,
      type: '收费问题',
      version: 3,
      order_version: 2,
      status: 'pending',
      description: '旧订单版本待核对',
      updates: [],
    }),
    makeItem({
      no: CLAIM_NO_3,
      type: '隐私安全',
      version: 4,
      order_version: 3,
      status: 'closed',
      description: '已结案记录',
      closed_at: T4,
      updates: [{ step: 'close', at: T4, reply: '已核实处理完毕', next_step: '如有新问题可另行提交' }],
    }),
  ]
  const ui = mount([ok({ number: ORDER_NO, items: list })], { appearance: 'C' })
  await ui.open()
  assert.equal(ui.showForm.value, false)
  assert.equal(ui.items.value.length, 3)

  const [first, second, third] = ui.items.value
  assert.equal(first.statusLabel, '处理中')
  assert.equal(first.canWithdraw, true)
  assert.equal(first.staleVersion, false)
  assert.equal(first.submittedAt, '2026-12-30 09:00')
  assert.equal(first.respondBy, '2026-12-31 09:00')
  assert.equal(first.resolveBy, '2027-01-02 09:00')
  assert.deepEqual(plain(first.updates), [
    { step: 'reply', label: '平台回复', at: '2026-12-30 10:30', reply: '已收到反馈并开始核对', nextStep: '' },
    { step: 'progress', label: '处理进度', at: '2026-12-30 13:00', reply: '', nextStep: '明日上午回访' },
  ])
  assert.equal(second.statusLabel, '待回应')
  assert.equal(second.canWithdraw, false)
  assert.equal(second.staleVersion, true)
  assert.equal(third.statusLabel, '已结案')
  assert.equal(third.canWithdraw, false)
  assert.equal(third.staleVersion, false)
  assert.equal(third.closedAt, '2026-12-30 13:00')
  assert.equal(third.updates[0].label, '处理结案')
  assert.equal(third.updates[0].nextStep, '如有新问题可另行提交')

  ui.toggleCase(CLAIM_NO)
  assert.deepEqual(plain(ui.expanded.value), { [CLAIM_NO]: true })
  ui.toggleCase(CLAIM_NO_3)
  assert.deepEqual(plain(ui.expanded.value), { [CLAIM_NO]: true, [CLAIM_NO_3]: true })
  ui.toggleCase(CLAIM_NO)
  assert.deepEqual(plain(ui.expanded.value), { [CLAIM_NO]: false, [CLAIM_NO_3]: true })
  ui.toggleCase('999999999999')
  assert.deepEqual(plain(ui.expanded.value), { [CLAIM_NO]: false, [CLAIM_NO_3]: true })
})

test('submission requires confirmation, sends text-only payload with unique key, reloads before notice, and allows second distinct complaint', async () => {
  const secretText = '到场时间晚了二十分钟'
  const firstItem = makeItem({ no: CLAIM_NO, type: '服务过程', version: 1, order_version: 4, status: 'pending', description: secretText })
  const secondItem = makeItem({ no: CLAIM_NO_2, type: '收费问题', version: 1, order_version: 5, status: 'pending', description: '想核对收费明细' })

  const ui = mount([
    ok({ number: ORDER_NO, items: [] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }),
    ok({ number: ORDER_NO, items: [firstItem] }),
    ok({ number: ORDER_NO, version: 5, no: CLAIM_NO_2, complaint_version: 1, status: 'pending' }),
    ok({ number: ORDER_NO, items: [secondItem, firstItem] }),
  ], {
    orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 }), makeOrder({ version: 5 })],
  })

  await ui.open()
  ui.selectType('服务过程')
  ui.text.value = '  ' + secretText + '  '
  assert.equal(ui.textLength.value, Array.from(secretText).length)

  ui.requestSubmit()
  assert.equal(ui.pendingAction.value.kind, 'create')
  assert.equal(ui.writesCalls().length, 0)
  const key1 = ui.pendingAction.value.key
  assert.match(key1, KEY_PATTERN)
  assert.match(key1, /^c[0-9a-z]+_[0-9a-z]+_[0-9a-z]{8,12}$/)
  assert.ok(!key1.includes(ORDER_NO) && !key1.includes(secretText))

  ui.cancelConfirm()
  assert.equal(ui.pendingAction.value, null)
  assert.equal(ui.writesCalls().length, 0)

  ui.requestSubmit()
  const key2 = ui.pendingAction.value.key
  assert.match(key2, KEY_PATTERN)
  assert.notEqual(key2, key1)
  await ui.confirmAction()

  assert.equal(ui.writesCalls().length, 1)
  const req1 = ui.writesCalls()[0]
  assert.equal(req1.header['X-Role-Version'], buyer.role_version)
  assert.deepEqual(plain(Object.keys(req1.data).sort()), ['description', 'key', 'type', 'version'])
  assert.deepEqual(plain(req1.data), { version: 3, key: key2, type: '服务过程', description: secretText })
  assert.equal(ui.order.value.version, 4)
  assert.equal(ui.notice.value, '投诉已记录（编号 ' + CLAIM_NO + '）')
  assert.equal(ui.items.value.length, 1)

  ui.openForm()
  assert.equal(ui.showForm.value, true)
  ui.selectType('收费问题')
  ui.text.value = '想核对收费明细'
  ui.requestSubmit()
  const key3 = ui.pendingAction.value.key
  assert.match(key3, KEY_PATTERN)
  assert.notEqual(key3, key2)
  await ui.confirmAction()

  assert.equal(ui.writesCalls().length, 2)
  assert.equal(ui.writesCalls()[1].data.version, 4)
  assert.equal(ui.writesCalls()[1].data.key, key3)
  assert.equal(ui.notice.value, '投诉已记录（编号 ' + CLAIM_NO_2 + '）')
  assert.equal(ui.items.value.length, 2)
})

test('validates type, blank text, 300 code-point limit, sensitive digits, and mutated draft after confirm', async () => {
  const ui = mount([ok({ number: ORDER_NO, items: [] })])
  await ui.open()

  ui.selectType('无效类型')
  assert.equal(ui.type.value, '')
  ui.text.value = '说明内容'
  ui.requestSubmit()
  assert.equal(ui.formError.value, '请选择投诉类型')
  assert.equal(ui.pendingAction.value, null)

  ui.selectType('其他')
  ui.text.value = '   \n  '
  ui.requestSubmit()
  assert.equal(ui.formError.value, '请填写投诉说明')

  ui.text.value = '😀'.repeat(301)
  ui.requestSubmit()
  assert.equal(ui.formError.value, '投诉说明不能超过 300 字')

  for (const digits of ['编号1234567', '138-1234-5678', '1 2 3 4 5 6 7', '123- 4567']) {
    ui.text.value = '联系 ' + digits
    ui.requestSubmit()
    assert.equal(ui.formError.value, '请勿填写手机号、证件号等连续数字')
    assert.equal(ui.pendingAction.value, null)
  }

  ui.text.value = '短编号123456 ' + '😀'.repeat(290)
  assert.equal(ui.textLength.value, 300)
  ui.requestSubmit()
  assert.equal(ui.pendingAction.value.kind, 'create')
  ui.text.value = '修改后的说明内容'
  await ui.confirmAction()
  assert.equal(ui.formError.value, '投诉内容已变化，请重新确认提交')
  assert.equal(ui.pendingAction.value, null)
  assert.equal(ui.writesCalls().length, 0)
})

test('withdrawal requires confirmation, sends matching versions, reloads, and blocks ineligible records', async () => {
  const openItem = makeItem({ no: CLAIM_NO, version: 2, order_version: 3, status: 'processing' })
  const staleOrder = makeItem({ no: CLAIM_NO_2, version: 1, order_version: 2, status: 'pending' })
  const zeroVer = makeItem({ no: CLAIM_NO_3, version: 0, order_version: 3, status: 'pending' })
  const closedItem = makeItem({ no: '005678901234', version: 4, order_version: 3, status: 'closed', closed_at: T1 })
  const withdrawnAfter = { ...openItem, version: 3, order_version: 4, status: 'withdrawn', withdrawn_at: T1 }

  const ui = mount([
    ok({ number: ORDER_NO, items: [openItem, staleOrder, zeroVer, closedItem] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 3, status: 'withdrawn' }),
    ok({ number: ORDER_NO, items: [withdrawnAfter, staleOrder, zeroVer, closedItem] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })] })

  await ui.open()
  ui.openWithdraw('999999999999')
  assert.equal(ui.pendingAction.value, null)
  ui.openWithdraw(closedItem.no)
  assert.equal(ui.pendingAction.value, null)
  ui.openWithdraw(staleOrder.no)
  assert.equal(ui.pendingAction.value, null)
  assert.equal(ui.notice.value, '订单或投诉已更新，请刷新核对后再撤销')
  ui.openWithdraw(zeroVer.no)
  assert.equal(ui.pendingAction.value, null)
  assert.equal(ui.notice.value, '订单或投诉已更新，请刷新核对后再撤销')
  assert.equal(ui.writesCalls().length, 0)

  ui.openWithdraw(CLAIM_NO)
  assert.deepEqual(plain(ui.pendingAction.value), {
    kind: 'withdraw',
    no: CLAIM_NO,
    type: '服务过程',
    complaintVersion: 2,
    orderVersion: 3,
  })
  assert.equal(ui.writesCalls().length, 0)
  await ui.confirmAction()

  assert.equal(ui.writesCalls().length, 1)
  assert.deepEqual(plain(ui.writesCalls()[0].data), {
    version: 3,
    no: CLAIM_NO,
    complaint_version: 2,
  })
  assert.equal(ui.writesCalls()[0].header['X-Role-Version'], buyer.role_version)
  assert.equal(ui.notice.value, '已撤销投诉（编号 ' + CLAIM_NO + '）')
  assert.equal(ui.items.value[0].status, 'withdrawn')
  assert.equal(ui.items.value[0].canWithdraw, false)
})

test('blocks double-tap and cross-action writes so only one write is in flight', async () => {
  const openItem = makeItem({ no: CLAIM_NO, version: 1, order_version: 3, status: 'pending' })
  const createGate = delayed(ok({ number: ORDER_NO, version: 4, no: CLAIM_NO_2, complaint_version: 1, status: 'pending' }))
  const ui = mount([
    ok({ number: ORDER_NO, items: [openItem] }),
    createGate.handler,
    ok({ number: ORDER_NO, items: [makeItem({ no: CLAIM_NO_2, type: '收费问题', order_version: 4, description: '收费明细疑问' }), { ...openItem, order_version: 4 }] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })] })

  await ui.open()
  ui.openForm()
  ui.selectType('收费问题')
  ui.text.value = '收费明细疑问'
  ui.requestSubmit()
  const p1 = ui.confirmAction()
  await createGate.started
  assert.equal(ui.busy.value, true)
  const p2 = ui.confirmAction()
  ui.requestSubmit()
  ui.openWithdraw(CLAIM_NO)
  ui.openForm()
  await p2
  assert.equal(ui.writesCalls().length, 1)
  assert.equal(ui.pendingAction.value, null)

  createGate.release()
  await p1
  assert.equal(ui.busy.value, false)
  assert.equal(ui.notice.value, '投诉已记录（编号 ' + CLAIM_NO_2 + '）')

  const withdrawGate = delayed(ok({ number: ORDER_NO, version: 5, no: CLAIM_NO, complaint_version: 2, status: 'withdrawn' }))
  const ui2 = mount([
    ok({ number: ORDER_NO, items: [openItem] }),
    withdrawGate.handler,
    ok({ number: ORDER_NO, items: [{ ...openItem, version: 2, order_version: 5, status: 'withdrawn', withdrawn_at: T1 }] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 5 })] })
  await ui2.open()
  ui2.openWithdraw(CLAIM_NO)
  const w1 = ui2.confirmAction()
  await withdrawGate.started
  assert.equal(ui2.busy.value, true)
  await ui2.confirmAction()
  ui2.openWithdraw(CLAIM_NO)
  assert.equal(ui2.writesCalls().length, 1)
  withdrawGate.release()
  await w1
  assert.equal(ui2.notice.value, '已撤销投诉（编号 ' + CLAIM_NO + '）')
})

test('handles 409 conflicts, 403/404/role_changed denials, and load failures safely', async () => {
  const conflictUi = mount([
    ok({ number: ORDER_NO, items: [] }),
    { statusCode: 409, data: { code: 'version_conflict', message: '隐私错误细节' } },
    ok({ number: ORDER_NO, items: [] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })] })
  await conflictUi.open()
  conflictUi.selectType('服务过程')
  conflictUi.text.value = '需要核对情况'
  conflictUi.requestSubmit()
  await conflictUi.confirmAction()
  assert.equal(conflictUi.uncertain.value, true)
  assert.equal(conflictUi.deniedCount, 0)
  assert.doesNotMatch(conflictUi.notice.value, /隐私错误细节/)
  conflictUi.requestSubmit()
  assert.equal(conflictUi.pendingAction.value, null)
  await conflictUi.reload()
  assert.equal(conflictUi.uncertain.value, false)
  assert.equal(conflictUi.order.value.version, 4)

  for (const deniedReply of [
    { statusCode: 403, data: { message: '秘密' } },
    { statusCode: 404, data: { message: '秘密' } },
    { statusCode: 409, data: { code: 'role_changed', message: '秘密' } },
  ]) {
    const deniedUi = mount([ok({ number: ORDER_NO, items: [] }), deniedReply])
    await deniedUi.open()
    deniedUi.selectType('服务过程')
    deniedUi.text.value = '核对服务情况'
    deniedUi.requestSubmit()
    await deniedUi.confirmAction()
    assert.equal(deniedUi.deniedCount, 1)
    assert.equal(deniedUi.order.value, null)
    assert.deepEqual(plain(deniedUi.items.value), [])
    assert.doesNotMatch(deniedUi.statusText.value, /秘密/)
  }

  for (const statusCode of [403, 404]) {
    const loadDenied = mount([{ statusCode, data: { message: '隐私' } }])
    await loadDenied.open()
    assert.equal(loadDenied.deniedCount, 1)
    assert.equal(loadDenied.order.value, null)
    assert.equal(loadDenied.statusText.value, '当前订单不可访问')
  }

  const loadRetry = mount([Error('offline'), ok({ number: ORDER_NO, items: [] })])
  await loadRetry.open()
  assert.equal(loadRetry.failed.value, true)
  assert.equal(loadRetry.order.value, null)
  assert.doesNotMatch(loadRetry.statusText.value, /offline/)
  await loadRetry.reload()
  assert.equal(loadRetry.failed.value, false)
  assert.equal(loadRetry.order.value.no, ORDER_NO)

  const badInputUi = mount([
    ok({ number: ORDER_NO, items: [] }),
    { statusCode: 422, data: { message: '敏感校验详情' } },
  ])
  await badInputUi.open()
  badInputUi.selectType('其他')
  badInputUi.text.value = '需要说明问题'
  badInputUi.requestSubmit()
  await badInputUi.confirmAction()
  assert.equal(badInputUi.uncertain.value, false)
  assert.equal(badInputUi.formError.value, '投诉暂未提交，请核对内容后重试')
  assert.doesNotMatch(badInputUi.formError.value, /敏感校验详情/)
})

test('uncertain writes require fresh reload and never show receipt-only success', async () => {
  for (const uncertainReply of [
    Error('offline'),
    { statusCode: 500, data: { code: 'server_error', message: 'db down' } },
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 0, status: 'pending' }),
  ]) {
    const ui = mount([ok({ number: ORDER_NO, items: [] }), uncertainReply, ok({ number: ORDER_NO, items: [] })], {
      orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })],
    })
    await ui.open()
    ui.selectType('服务过程')
    ui.text.value = '核对时间'
    ui.requestSubmit()
    await ui.confirmAction()
    assert.equal(ui.uncertain.value, true)
    assert.equal(ui.writesCalls().length, 1)
    assert.match(ui.notice.value, /未确认/)
    assert.doesNotMatch(ui.notice.value, /db down|已记录/)
    ui.requestSubmit()
    assert.equal(ui.pendingAction.value, null)
    assert.equal(ui.writesCalls().length, 1)
    await ui.reload()
    assert.equal(ui.uncertain.value, false)
    assert.equal(ui.writesCalls().length, 1)
  }

  let failSecondReload = false
  const reloadFailUi = mount([
    ok({ number: ORDER_NO, items: [] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }),
  ], {
    onReload: async ({ setContext, runLoad, isCurrent }) => {
      if (failSecondReload) throw new Error('reload failed')
      failSecondReload = true
      const row = makeOrder({ version: 3 })
      const ctx = {
        row,
        target: Object.freeze({ owner: 'a', number: ORDER_NO, version: 3 }),
        request: (fn, ...args) => reloadFailUi.asBuyer(reloadFailUi.currentBuyerRole(), fn, ...args),
        current: isCurrent,
        deny: () => {},
      }
      setContext(ctx)
      await runLoad(ctx)
    },
  })
  await reloadFailUi.readSessionRole()
  await reloadFailUi.open()
  reloadFailUi.selectType('服务过程')
  reloadFailUi.text.value = '提交核对'
  reloadFailUi.requestSubmit()
  await reloadFailUi.confirmAction()
  assert.equal(reloadFailUi.order.value, null)
  assert.doesNotMatch(reloadFailUi.notice.value, /已记录/)

  const missingUi = mount([
    ok({ number: ORDER_NO, items: [] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }),
    ok({ number: ORDER_NO, items: [] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })] })
  await missingUi.open()
  missingUi.selectType('服务过程')
  missingUi.text.value = '核对回执'
  missingUi.requestSubmit()
  await missingUi.confirmAction()
  assert.match(missingUi.notice.value, /暂未查到/)

  const openItem = makeItem({ no: CLAIM_NO, version: 1, order_version: 3, status: 'processing' })
  const unconfirmedWithdraw = mount([
    ok({ number: ORDER_NO, items: [openItem] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 2, status: 'withdrawn' }),
    ok({ number: ORDER_NO, items: [{ ...openItem, version: 2, order_version: 4, status: 'processing' }] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })] })
  await unconfirmedWithdraw.open()
  unconfirmedWithdraw.openWithdraw(CLAIM_NO)
  await unconfirmedWithdraw.confirmAction()
  assert.match(unconfirmedWithdraw.notice.value, /以列表为准/)
  assert.doesNotMatch(unconfirmedWithdraw.notice.value, /已撤销/)

  const noopReloadUi = mount([
    ok({ number: ORDER_NO, items: [] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }),
  ], { skipRefresh: true })
  await noopReloadUi.open()
  noopReloadUi.selectType('服务过程')
  noopReloadUi.text.value = '等待刷新'
  noopReloadUi.requestSubmit()
  await noopReloadUi.confirmAction()
  assert.equal(noopReloadUi.uncertain.value, true)
  assert.match(noopReloadUi.notice.value, /暂未刷新/)
})

test('a receipt and matching complaint number cannot verify different content', async () => {
  const ui = mount([
    ok({ number: ORDER_NO, items: [] }),
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }),
    ok({ number: ORDER_NO, items: [makeItem({ no: CLAIM_NO, type: '服务过程', order_version: 4, description: '其他记录' })] }),
  ], { orders: [makeOrder({ version: 3 }), makeOrder({ version: 4 })] })
  await ui.open()
  ui.selectType('服务过程')
  ui.text.value = '请核对时间'
  ui.requestSubmit()
  await ui.confirmAction()
  assert.equal(ui.uncertain.value, true)
  assert.doesNotMatch(ui.notice.value, /已记录/)
  ui.openForm()
  ui.requestSubmit()
  assert.equal(ui.pendingAction.value, null)
  assert.equal(ui.writesCalls().length, 1)
})

test('hide clears draft and pending confirmation; stale write finally cannot clear a newer write busy flag', async () => {
  for (const lateReply of [
    ok({ number: ORDER_NO, version: 4, no: CLAIM_NO, complaint_version: 1, status: 'pending' }),
    Error('offline'),
  ]) {
    const gate1 = delayed(lateReply)
    const gate2 = delayed(ok({ number: ORDER_NO_2, version: 6, no: CLAIM_NO_2, complaint_version: 1, status: 'pending' }))
    const ui = mount([
      ok({ number: ORDER_NO, items: [] }),
      gate1.handler,
      ok({ number: ORDER_NO_2, items: [] }),
      gate2.handler,
      ok({ number: ORDER_NO_2, items: [makeItem({ no: CLAIM_NO_2, type: '收费问题', version: 1, order_version: 6, description: '第二单问题' })] }),
    ], {
      orders: [
        makeOrder({ number: ORDER_NO, version: 3 }),
        makeOrder({ number: ORDER_NO_2, version: 5 }),
        makeOrder({ number: ORDER_NO_2, version: 6 }),
      ],
    })

    await ui.open()
    ui.selectType('服务过程')
    ui.text.value = '第一单问题'
    ui.requestSubmit()
    const p1 = ui.confirmAction()
    await gate1.started
    assert.equal(ui.busy.value, true)

    ui.hide()
    assert.equal(ui.order.value, null)
    assert.equal(ui.busy.value, false)
    assert.equal(ui.pendingAction.value, null)
    assert.equal(ui.text.value, '')
    assert.equal(ui.type.value, '')

    await ui.reopen()
    assert.equal(ui.order.value.no, ORDER_NO_2)
    ui.selectType('收费问题')
    ui.text.value = '第二单问题'
    ui.requestSubmit()
    const p2 = ui.confirmAction()
    await gate2.started
    assert.equal(ui.busy.value, true)

    gate1.release()
    await p1
    assert.equal(ui.busy.value, true)
    assert.equal(ui.uncertain.value, false)
    assert.equal(ui.notice.value, '')
    assert.equal(ui.order.value.no, ORDER_NO_2)

    gate2.release()
    await p2
    assert.equal(ui.busy.value, false)
    assert.equal(ui.notice.value, '投诉已记录（编号 ' + CLAIM_NO_2 + '）')
  }
})

test('preserves preview blocks and isolates live complaint page from preview stores, mocks, photos and supplements', () => {
  const preview = source(page, true)
  const live = source(page) + source(logic) + source(style)

  assert.match(preview, /currentOrder.*store\/booking/)
  assert.match(preview, /store\/local/)
  assert.match(preview, /utils\/reviews/)
  assert.match(preview, /custom-case-images/)
  assert.match(preview, /开发预览 · 客服答复/)
  assert.doesNotMatch(preview, /live-complaint|useLiveComplaint|COMPLAINT_TYPES|pendingAction/)

  assert.match(live, /useLiveComplaint/)
  assert.match(live, /useBuyerOrder/)
  assert.match(live, /readAppointmentComplaints/)
  assert.match(live, /requestAppointmentComplaint/)
  assert.match(live, /withdrawAppointmentComplaint/)
  assert.match(live, /:maxlength="-1"/)
  assert.match(live, /custom-page-header/)
  assert.match(live, /custom-panel/)
  assert.match(live, /care-second/)
  assert.match(live, /adjust-third/)
  assert.match(live, /case-third/)
  assert.doesNotMatch(live, /store\/(?:local|booking|orders)|utils\/reviews|custom-case-images|\/mock\/|console\.|Storage|supplement|photos|无附件|没有附件|无图片|没有图片|不含附件/)
})
