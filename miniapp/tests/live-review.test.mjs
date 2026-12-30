import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'
import { localTime } from '../utils/format.js'

const page = 'pages/orders/review.vue'
const logic = 'pages/orders/live-review.js'
const buyer = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const number = '001234567890'
const otherNumber = '001234567899'
const completedAt = '2026-12-29T23:15:00.000Z'
const dueAt = '2026-12-31T01:00:00.000Z'
const editUntil = '2026-12-30T16:30:00.000Z'
const baseNow = Date.parse('2026-12-30T08:00:00.000Z')
const keyPattern = /^[A-Za-z0-9_-]{1,64}$/

const orderRow = (fields = {}) => ({
  id: 1,
  number,
  version: 7,
  service_name: '短时陪诊',
  status: 'completed',
  payment_status: 'paid',
  refund_status: 'none',
  amount_due: 15900,
  paid: 15900,
  refunded: 0,
  scheduled_at: '2026-12-29T20:00:00.000Z',
  created_at: '2026-12-29T10:00:00.000Z',
  completed_at: completedAt,
  ...fields,
})

const reviewPayload = (fields = {}, reviewFields = null) => ({
  number,
  version: 0,
  due_at: dueAt,
  review: reviewFields,
  ...fields,
})

const publishedReview = (fields = {}) => ({
  rating: 4,
  content: '准时耐心',
  status: '已公开',
  edits: 0,
  edit_until: editUntil,
  photo_count: 0,
  issues: [],
  message: null,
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

async function createHarness(replies, {
  initialRow = orderRow(),
  now = baseNow,
  appearance = 'A',
  createKey,
  usePage = false,
} = {}) {
  const session = accountRuntime('appointments', 'readAppointment', [ok(buyer), ...replies])
  session.profile.value = { user_no: 'a' }
  const role = await session.readSessionRole()

  const ref = value => ({ value })
  const computed = get => ({ get value() { return get() } })
  const clock = { value: now }

  let resetCb = null
  let loadCb = null
  let currentRow = initialRow
  let owner = 'a'
  let visible = true
  let blocked = false
  let generation = 0
  let deniedCount = 0
  const contextRef = ref(null)
  const message = ref('')
  const failed = ref(false)

  function clearPage() {
    generation += 1
    contextRef.value = null
    if (resetCb) resetCb()
  }

  function deny() {
    if (blocked) return
    blocked = true
    deniedCount += 1
    message.value = '当前订单不可访问'
    failed.value = false
    clearPage()
  }

  function makeCtx(row) {
    const gen = generation
    const ctxOwner = owner
    const target = { owner: ctxOwner, number: row.number, version: row.version }
    return {
      row,
      target,
      current: () => visible && !blocked && generation === gen && session.profile.value?.user_no === ctxOwner,
      deny,
      request: (apiFn, ...args) => session.asBuyer(role, apiFn, ...args),
    }
  }

  async function runLoad(nextRow) {
    if (nextRow !== undefined) currentRow = nextRow
    if (!visible || blocked || !currentRow) return
    clearPage()
    failed.value = false
    message.value = '正在读取订单…'
    const ctx = makeCtx(currentRow)
    contextRef.value = ctx
    try {
      await loadCb(ctx)
      if (!ctx.current()) return
      message.value = ''
    } catch (err) {
      if (!ctx.current()) return
      if (err?.statusCode === 403 || err?.statusCode === 404) {
        deny()
        return
      }
      contextRef.value = null
      if (resetCb) resetCb()
      failed.value = true
      message.value = '暂时无法读取订单'
    }
  }

  const useBuyerOrder = (reset, load) => {
    resetCb = reset
    loadCb = load
    return {
      context: contextRef,
      message,
      failed,
      reload: () => runLoad(currentRow),
    }
  }

  const vmContext = {
    ...session,
    localTime,
    ref,
    shallowRef: ref,
    computed,
    useBuyerOrder,
    secondAppearance: ref(appearance === 'B'),
    thirdAppearance: ref(appearance === 'C'),
    crypto: globalThis.crypto,
  }
  Object.assign(vmContext, evaluate('request/account-page.js', vmContext,
    'readAccountItem,postAppointmentAction,nonEmptyText,nonNegativeInt,parseTimestamp'))
  Object.assign(vmContext, evaluate('request/appointment-feedback.js', vmContext, 'readAppointmentReview'))
  Object.assign(vmContext, evaluate('request/appointment-reviews.js', vmContext, 'submitAppointmentReview'))

  const { useLiveReview } = evaluate(logic, vmContext, 'useLiveReview')
  const opts = { now: () => clock.value }
  if (createKey) opts.createKey = createKey

  const ui = usePage
    ? evaluate(page, { ...vmContext, useLiveReview: () => useLiveReview(opts) },
      'order,review,dueAt,version,mode,canSubmit,reason,editing,confirming,submitting,needsRefresh,formVisible,formTitle,submitLabel,confirmText,draftRating,draftContent,error,notice,statusText,failed,reload,beginEdit,cancelEdit,setRating,setContent,requestConfirm,cancelConfirm,confirmSubmit')
    : useLiveReview(opts)

  const apiCalls = () => session.calls.slice(1)
  const postCalls = () => apiCalls().filter(c => c.method === 'POST')
  const getCalls = () => apiCalls().filter(c => c.method === 'GET')

  return {
    ...session,
    ui,
    clock,
    contextRef,
    message,
    failed,
    apiCalls,
    postCalls,
    getCalls,
    deniedCount: () => deniedCount,
    open: (row = currentRow) => runLoad(row),
    reloadWith: row => runLoad(row),
    hide: () => { visible = false; clearPage() },
    reopen: row => { visible = true; return runLoad(row ?? currentRow) },
    unload: () => { visible = false; blocked = true; clearPage() },
    switchOwner: nextOwner => {
      owner = nextOwner
      session.profile.value = { user_no: nextOwner }
      clearPage()
    },
  }
}

test('仅正式完单且有 completed_at 的原单可读取或提交评价', async () => {
  for (const row of [
    orderRow({ status: 'in_service', completed_at: null }),
    orderRow({ status: 'pending_completion', completed_at: null }),
    orderRow({ status: 'cancelled', completed_at: null }),
    orderRow({ status: 'completed', completed_at: null }),
    orderRow({ status: 'completed', completed_at: 'invalid' }),
  ]) {
    const h = await createHarness([], { initialRow: row })
    await h.open()
    assert.equal(h.apiCalls().length, 0)
    assert.equal(h.ui.order.value.eligible, false)
    assert.equal(h.ui.formVisible.value, false)
    assert.equal(h.ui.canSubmit.value, false)
    h.ui.setRating(5)
    h.ui.requestConfirm()
    await h.ui.confirmSubmit()
    assert.equal(h.postCalls().length, 0)
  }
})

test('首次评价须显式选星和确认，提交后重读确认才显示成功，支持北京时间与纯星级', async () => {
  const freshRead = delayed(ok(reviewPayload(
    { version: 1 },
    publishedReview({ rating: 5, content: '态度很好', status: '待检测', edits: 0, edit_until: null }),
  )))
  const h = await createHarness([
    ok(reviewPayload()),
    ok({ number, version: 8, review_version: 1, rating: 5, status: '待检测', edits: 0 }),
    freshRead.handler,
  ])
  await h.open()
  assert.equal(h.ui.order.value.completed, '2026-12-30 07:15')
  assert.equal(h.ui.dueAt.value, '2026-12-31 09:00')
  assert.equal(h.ui.version.value, 0)
  assert.equal(h.ui.mode.value, 'create')
  assert.equal(h.ui.formVisible.value, true)

  h.ui.requestConfirm()
  assert.equal(h.ui.error.value, '请选择 1 至 5 星')
  assert.equal(h.ui.confirming.value, false)
  assert.equal(h.postCalls().length, 0)

  h.ui.setRating(5)
  h.ui.setContent('  态度很好  ')
  h.ui.requestConfirm()
  assert.equal(h.ui.confirming.value, true)
  assert.equal(h.postCalls().length, 0)

  // 修改内容会取消原确认，避免提交未确认的新内容。
  h.ui.setRating(4)
  assert.equal(h.ui.confirming.value, false)
  h.ui.setRating(5)
  h.ui.requestConfirm()
  assert.equal(h.ui.confirming.value, true)

  const submitTask = h.ui.confirmSubmit()
  await freshRead.started
  // 仅收到写回执时，不得显示成功文案。
  assert.equal(h.ui.notice.value, '')
  assert.equal(h.postCalls().length, 1)
  const sent = h.postCalls()[0].data
  assert.equal(sent.version, 7)
  assert.equal(sent.review_version, 0)
  assert.equal(sent.rating, 5)
  assert.equal(sent.content, '态度很好')
  assert.match(sent.key, keyPattern)
  assert.match(sent.key, /^r[0-9a-z]+_[0-9a-z]{12,16}$/)
  assert.ok(!sent.key.includes(number) && !sent.key.includes('态度'))

  freshRead.release()
  await submitTask
  assert.equal(h.getCalls().length, 2)
  assert.equal(h.ui.version.value, 1)
  assert.equal(h.ui.review.value.status, '待检测')
  assert.equal(h.ui.review.value.content, '态度很好')
  assert.equal(h.ui.notice.value, '评价已提交，当前待检测')
  assert.equal(h.ui.formVisible.value, false)
  assert.equal(h.writes.length, 0)

  // 纯星级（空白正文不传入请求体）。
  const starsOnly = await createHarness([
    ok(reviewPayload()),
    ok({ number, version: 7, review_version: 1, rating: 3, status: '已公开', edits: 0 }),
    ok(reviewPayload({ version: 1 }, publishedReview({ rating: 3, content: null, status: '已公开', edits: 0 }))),
  ])
  await starsOnly.open()
  starsOnly.ui.setRating(3)
  starsOnly.ui.setContent('   ')
  starsOnly.ui.requestConfirm()
  await starsOnly.ui.confirmSubmit()
  assert.deepEqual(Object.keys(starsOnly.postCalls()[0].data).sort(), ['key', 'rating', 'review_version', 'version'])
  assert.equal(starsOnly.ui.notice.value, '评价已提交，当前已公开')
  assert.equal(starsOnly.ui.review.value.content, '')
})

test('首次评价与常规修改截止时间均按左闭右开判定，超时后本地拦截提交', async () => {
  const dueMs = Date.parse(dueAt)
  const beforeDue = await createHarness([ok(reviewPayload())], { now: dueMs - 1 })
  await beforeDue.open()
  assert.equal(beforeDue.ui.mode.value, 'create')
  beforeDue.ui.setRating(5)
  beforeDue.ui.requestConfirm()
  assert.equal(beforeDue.ui.confirming.value, true)
  // 打开确认后跨过截止时间，实际提交前仍须拦截。
  beforeDue.clock.value = dueMs
  await beforeDue.ui.confirmSubmit()
  assert.equal(beforeDue.postCalls().length, 0)
  assert.equal(beforeDue.ui.mode.value, 'expired')
  assert.equal(beforeDue.ui.confirming.value, false)

  const atDue = await createHarness([ok(reviewPayload())], { now: dueMs })
  await atDue.open()
  assert.equal(atDue.ui.mode.value, 'expired')
  assert.equal(atDue.ui.canSubmit.value, false)
  assert.equal(atDue.ui.formVisible.value, false)

  const editMs = Date.parse(editUntil)
  const beforeEdit = await createHarness([ok(reviewPayload({ version: 1 }, publishedReview()))], { now: editMs - 1 })
  await beforeEdit.open()
  assert.equal(beforeEdit.ui.mode.value, 'edit')
  assert.equal(beforeEdit.ui.canSubmit.value, true)

  const atEdit = await createHarness([ok(reviewPayload({ version: 1 }, publishedReview()))], { now: editMs })
  await atEdit.open()
  assert.equal(atEdit.ui.mode.value, 'readonly')
  assert.equal(atEdit.ui.canSubmit.value, false)

  const nullEdit = await createHarness([ok(reviewPayload({ version: 1 }, publishedReview({ edit_until: null })))], { now: editMs - 1 })
  await nullEdit.open()
  assert.equal(nullEdit.ui.mode.value, 'readonly')
  assert.equal(nullEdit.ui.canSubmit.value, false)
})

test('常规修改使用新 key 与 review_version，已用尽修改机会不可常规改，但检测未通过可更正', async () => {
  const edit = await createHarness([
    ok(reviewPayload({ version: 1 }, publishedReview({ rating: 4, content: '原评价' }))),
    ok({ number, version: 8, review_version: 2, rating: 5, status: '待检测', edits: 1 }),
    ok(reviewPayload({ version: 2 }, publishedReview({ rating: 5, content: '补充说明', status: '待检测', edits: 1, edit_until: null }))),
  ], { initialRow: orderRow({ version: 8 }) })
  await edit.open()
  assert.equal(edit.ui.mode.value, 'edit')
  edit.ui.beginEdit()
  assert.equal(edit.ui.draftRating.value, 4)
  assert.equal(edit.ui.draftContent.value, '原评价')
  edit.ui.setRating(5)
  edit.ui.setContent('补充说明')
  edit.ui.requestConfirm()
  await edit.ui.confirmSubmit()
  assert.equal(edit.postCalls()[0].data.version, 8)
  assert.equal(edit.postCalls()[0].data.review_version, 1)
  const firstKey = edit.postCalls()[0].data.key
  assert.match(firstKey, keyPattern)
  assert.equal(edit.ui.version.value, 2)
  assert.equal(edit.ui.notice.value, '修改已提交，当前待检测')
  assert.equal(edit.ui.canSubmit.value, false)

  const exhausted = await createHarness([
    ok(reviewPayload({ version: 2 }, publishedReview({ edits: 1, issues: [] }))),
  ])
  await exhausted.open()
  assert.equal(exhausted.ui.mode.value, 'readonly')
  assert.equal(exhausted.ui.canSubmit.value, false)

  for (const status of ['检测异常', '待检测']) {
    const correct = await createHarness([
      ok(reviewPayload({ version: 3 }, publishedReview({
        status,
        edits: 1,
        edit_until: null,
        issues: ['文字未通过'],
        message: '请移除敏感信息后重提',
      }))),
      ok({ number, version: 8, review_version: 4, rating: 4, status: '待检测', edits: 1 }),
      ok(reviewPayload({ version: 4 }, publishedReview({ content: '已修改文字', status: '待检测', edits: 1, edit_until: null, issues: [], message: null }))),
    ], { initialRow: orderRow({ version: 8 }), now: Date.parse(editUntil) + 1000 })
    await correct.open()
    assert.equal(correct.ui.mode.value, 'correct')
    assert.equal(correct.ui.review.value.message, '请移除敏感信息后重提')
    assert.deepEqual(plain(correct.ui.review.value.issues), ['文字未通过'])
    correct.ui.beginEdit()
    correct.ui.setContent('已修改文字')
    correct.ui.requestConfirm()
    await correct.ui.confirmSubmit()
    assert.equal(correct.postCalls()[0].data.review_version, 3)
    assert.equal(correct.postCalls()[0].data.version, 8)
    assert.notEqual(correct.postCalls()[0].data.key, firstKey)
    assert.equal(correct.ui.notice.value, '更正已提交，当前待检测')
  }
})

test('待检测无异常、已隐藏与含图片评价均禁止纯文字修改或更正', async () => {
  for (const [fields, expectedMode] of [
    [{ status: '待检测', issues: [] }, 'readonly'],
    [{ status: '已隐藏', issues: [] }, 'readonly'],
    [{ status: '已隐藏', issues: ['文字未通过'] }, 'readonly'],
    [{ status: '已公开', edits: 0, photo_count: 1, issues: [] }, 'photo-blocked'],
    [{ status: '检测异常', edits: 1, photo_count: 2, issues: ['图片未通过'] }, 'photo-blocked'],
    [{ status: '待检测', edits: 0, photo_count: 3, issues: ['文字未通过'] }, 'photo-blocked'],
  ]) {
    const h = await createHarness([ok(reviewPayload({ version: 1 }, publishedReview(fields)))])
    await h.open()
    assert.equal(h.ui.mode.value, expectedMode)
    assert.equal(h.ui.canSubmit.value, false)
    assert.equal(h.ui.review.value.photoCount, fields.photo_count ?? 0)
    h.ui.beginEdit()
    assert.equal(h.ui.editing.value, false)
    h.ui.requestConfirm()
    await h.ui.confirmSubmit()
    assert.equal(h.postCalls().length, 0)
  }
})

test('防连点与单写并发锁：在途期间只发一次 POST 且阻止重读', async () => {
  const write = delayed(ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }))
  const h = await createHarness([
    ok(reviewPayload()),
    write.handler,
    ok(reviewPayload({ version: 1 }, publishedReview({ rating: 5, content: null, status: '已公开', edits: 0 }))),
  ])
  await h.open()
  h.ui.setRating(5)
  h.ui.requestConfirm()

  const first = h.ui.confirmSubmit()
  const second = h.ui.confirmSubmit()
  h.ui.requestConfirm()
  h.ui.reload()
  assert.equal(h.ui.submitting.value, true)
  await write.started
  assert.equal(h.postCalls().length, 1)
  assert.equal(h.getCalls().length, 1)

  write.release()
  await Promise.all([first, second])
  assert.equal(h.ui.submitting.value, false)
  assert.equal(h.postCalls().length, 1)
  assert.equal(h.getCalls().length, 2)
  assert.equal(h.ui.notice.value, '评价已提交，当前已公开')
})

test('409、错版本回执、网络异常与陈旧重读均锁写且不自动重提，需重读并重新确认', async () => {
  for (const reply of [
    { statusCode: 409, data: { message: '内部冲突详情' } },
    Error('offline'),
    { statusCode: 500, data: { message: '服务端堆栈' } },
    ok({ number, version: 7, review_version: 0, rating: 5, status: '已公开', edits: 0 }),
    ok({ number, version: 7, review_version: 1, rating: 4, status: '已公开', edits: 0 }),
  ]) {
    const h = await createHarness([
      ok(reviewPayload()),
      reply,
      ok(reviewPayload()),
      ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }),
      ok(reviewPayload({ version: 1 }, publishedReview({ rating: 5, content: null }))),
    ])
    await h.open()
    h.ui.setRating(5)
    h.ui.requestConfirm()
    await h.ui.confirmSubmit()
    assert.equal(h.ui.needsRefresh.value, true)
    assert.equal(h.ui.notice.value, '')
    assert.equal(h.ui.canSubmit.value, false)
    assert.doesNotMatch(h.ui.error.value, /内部冲突详情|服务端堆栈|offline/)
    assert.equal(h.postCalls().length, 1)

    // 未重读前不得再次提交。
    h.ui.requestConfirm()
    await h.ui.confirmSubmit()
    assert.equal(h.postCalls().length, 1)

    // 重读后仍须重新选择并显式确认，并使用新的请求键。
    const firstKey = h.postCalls()[0].data.key
    await h.ui.reload()
    assert.equal(h.ui.needsRefresh.value, false)
    assert.equal(h.ui.confirming.value, false)
    h.ui.setRating(5)
    h.ui.requestConfirm()
    await h.ui.confirmSubmit()
    assert.equal(h.postCalls().length, 2)
    assert.notEqual(h.postCalls()[1].data.key, firstKey)
    assert.equal(h.ui.notice.value, '评价已提交，当前已公开')
  }

  // 写回执正常但重读返回旧 review_version，不得提示成功。
  const staleRead = await createHarness([
    ok(reviewPayload()),
    ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }),
    ok(reviewPayload()),
  ])
  await staleRead.open()
  staleRead.ui.setRating(5)
  staleRead.ui.requestConfirm()
  await staleRead.ui.confirmSubmit()
  assert.equal(staleRead.ui.needsRefresh.value, true)
  assert.equal(staleRead.ui.notice.value, '')

  // 写回执正常但重读断网，不得提示成功。
  const failedRead = await createHarness([
    ok(reviewPayload()),
    ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }),
    Error('offline'),
  ])
  await failedRead.open()
  failedRead.ui.setRating(5)
  failedRead.ui.requestConfirm()
  await failedRead.ui.confirmSubmit()
  assert.equal(failedRead.ui.failed.value, true)
  assert.equal(failedRead.ui.notice.value, '')
})

test('403/404 与角色变更调用 deny 并不可逆清空状态', async () => {
  for (const deniedReply of [{ statusCode: 403 }, { statusCode: 404 }]) {
    const onRead = await createHarness([deniedReply])
    await onRead.open()
    assert.equal(onRead.deniedCount(), 1)
    assert.equal(onRead.ui.order.value, null)
    assert.equal(onRead.ui.review.value, null)
  }
  for (const deniedWrite of [
    { statusCode: 403 },
    { statusCode: 404 },
    { statusCode: 409, data: { code: 'role_changed' } },
  ]) {
    const onWrite = await createHarness([ok(reviewPayload()), deniedWrite])
    await onWrite.open()
    onWrite.ui.setRating(5)
    onWrite.ui.requestConfirm()
    await onWrite.ui.confirmSubmit()
    assert.equal(onWrite.deniedCount(), 1)
    assert.equal(onWrite.ui.order.value, null)
    assert.equal(onWrite.ui.notice.value, '')
    assert.equal(onWrite.postCalls().length, 1)
  }
})

test('隐藏重开、卸载与旧写迟到不覆盖新状态，且旧 finally 不清除新写入锁', async () => {
  // 迟到读响应（成功与失败）均不覆盖重开状态。
  for (const late of [ok(reviewPayload({ version: 1 }, publishedReview({ rating: 2 }))), Error('offline')]) {
    const read = delayed(late)
    const h = await createHarness([read.handler, ok(reviewPayload({ version: 1 }, publishedReview({ rating: 5 })))])
    const first = h.open()
    await read.started
    h.hide()
    assert.equal(h.ui.order.value, null)
    await h.reopen()
    read.release()
    await first
    assert.equal(h.ui.review.value.rating, 5)
    assert.equal(h.ui.error.value, '')
  }

  // 卸载后迟到写响应不触发重读或回填。
  const lateWrite = delayed(ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }))
  const unloaded = await createHarness([ok(reviewPayload()), lateWrite.handler])
  await unloaded.open()
  unloaded.ui.setRating(5)
  unloaded.ui.requestConfirm()
  const writeTask = unloaded.ui.confirmSubmit()
  await lateWrite.started
  unloaded.unload()
  lateWrite.release()
  await writeTask
  assert.equal(unloaded.getCalls().length, 1)
  assert.equal(unloaded.ui.order.value, null)

  // 同单重开后迟到写响应不得触发重读或改写新状态。
  const sameOrderLate = delayed(ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }))
  const sameOrder = await createHarness([
    ok(reviewPayload()),
    sameOrderLate.handler,
    ok(reviewPayload({ version: 1 }, publishedReview({ rating: 3 }))),
  ])
  await sameOrder.open()
  sameOrder.ui.setRating(5)
  sameOrder.ui.requestConfirm()
  const sameTask = sameOrder.ui.confirmSubmit()
  await sameOrderLate.started
  sameOrder.hide()
  await sameOrder.reopen()
  sameOrderLate.release()
  await sameTask
  assert.equal(sameOrder.getCalls().length, 2)
  assert.equal(sameOrder.ui.review.value.rating, 3)
  assert.equal(sameOrder.ui.notice.value, '')

  // 切单重开后开始写 #2，旧写 #1 迟到结算（成功与失败）不得清除写 #2 的 submitting 锁。
  for (const oldReply of [
    ok({ number, version: 7, review_version: 1, rating: 5, status: '已公开', edits: 0 }),
    Error('offline'),
  ]) {
    const w1 = delayed(oldReply)
    const w2 = delayed(ok({ number: otherNumber, version: 9, review_version: 1, rating: 4, status: '待检测', edits: 0 }))
    const h = await createHarness([
      ok(reviewPayload()),
      w1.handler,
      ok(reviewPayload({ number: otherNumber })),
      w2.handler,
      ok(reviewPayload({ number: otherNumber, version: 1 }, publishedReview({ rating: 4, content: null, status: '待检测', edit_until: null }))),
    ])
    await h.open()
    h.ui.setRating(5)
    h.ui.requestConfirm()
    const t1 = h.ui.confirmSubmit()
    await w1.started

    h.hide()
    await h.reopen(orderRow({ number: otherNumber, version: 9 }))
    h.ui.setRating(4)
    h.ui.requestConfirm()
    const t2 = h.ui.confirmSubmit()
    await w2.started
    assert.equal(h.ui.submitting.value, true)

    w1.release()
    await t1
    // 旧写 finally 不得解除当前写 #2 的锁或污染提示。
    assert.equal(h.ui.submitting.value, true)
    assert.equal(h.ui.error.value, '')
    assert.equal(h.ui.notice.value, '')
    assert.equal(h.ui.needsRefresh.value, false)

    w2.release()
    await t2
    assert.equal(h.ui.submitting.value, false)
    assert.equal(h.ui.notice.value, '评价已提交，当前待检测')
  }
})

test('保留全部预览及员工申诉逻辑，正式代码隔离且支持外观 A/B/C', async () => {
  const preview = source(page, true)
  const live = source(page) + source(logic)
  for (const part of ['appeal', 'appealResult', 'moderate', 'custom-case-images', 'custom-panel', 'store/local.js', 'utils/reviews.js', '开发预览']) {
    assert.ok(preview.includes(part), 'preview missing ' + part)
  }
  assert.doesNotMatch(preview, /live-review/)
  assert.doesNotMatch(live, /store\/local|utils\/reviews|\/mock\/|console\.|setStorage|getStorage|navigateTo|switchTab|开发预览|onLoad|onShow|onHide|onUnload/)
  assert.match(live, /请勿填写姓名、病历、证件或联系方式/)
  assert.match(live, /useLiveReview/)
  assert.match(live, /care-second/)
  assert.match(live, /case-third/)

  for (const appearance of ['A', 'B', 'C']) {
    const h = await createHarness([ok(reviewPayload({ version: 1 }, publishedReview()))], { appearance, usePage: true })
    await h.open()
    assert.equal(h.ui.order.value.no, number)
    assert.equal(h.ui.review.value.rating, 4)
    assert.equal(h.ui.mode.value, 'edit')
  }
})

test('评分和版本相同但回读的文字或图片不同，不提示提交成功', async () => {
  for (const fields of [{ content: '另一笔提交' }, { content: '耐心细致', photo_count: 1 }]) {
    const h = await createHarness([
      ok(reviewPayload()),
      ok({ number, version: 8, review_version: 1, rating: 5, status: '待检测', edits: 0 }),
      ok(reviewPayload({ version: 1 }, publishedReview({ rating: 5, ...fields }))),
    ])
    await h.open()
    h.ui.setRating(5)
    h.ui.setContent('耐心细致')
    h.ui.requestConfirm()
    await h.ui.confirmSubmit()
    assert.equal(h.ui.notice.value, '')
    assert.equal(h.ui.needsRefresh.value, true)
    assert.match(h.ui.error.value, /不一致/)
    assert.equal(h.postCalls().length, 1)
  }
})
