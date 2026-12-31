import test from 'node:test'
import assert from 'node:assert/strict'
import { familySession, formal } from './family-page.mjs'
import { plain, ok, delayed, expired, credential } from './account-runtime.mjs'

const other = { id: 14, version: 0, name: '家人', relationship: '本人', year: null, phone_tail: null }
const row = { ...other, id: 15, version: 2, relationship: '母亲' }
const directory = (version = 2) => ok({ items: [other, { ...row, version }], patient_limit: 2 })
const details = ok({ ...row, has_phone: false, birthday: null, profile: {} })
const documents = (version = 2, saved = [1]) => ok({ id: row.id, version, saved, id_number: '不得显示' })
const rejected = (code, message = '不可透传') => ({ statusCode: 409, data: { code, message } })
const offline = { statusCode: 503 }
const role = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }

async function fromList(page, replies = [], record = page === 'documents' ? documents() : details) {
  const ctx = familySession([ok(role), directory(), directory(), record, ...replies])
  await ctx.readSessionRole()
  const index = ctx.mount('index')
  await index.show()
  if (page === 'documents') index.openDocs(row.id)
  else index.openEdit(row.id)
  index.hide()
  const view = ctx.mount(page, ctx.entry())
  await view.show()
  return { ...ctx, index, view }
}

test('三套外观的证件管理及删除入口均无预览样例、证件原文、恢复或订单授权操作', () => {
  const index = formal('pages/family/index.vue')
  const edit = formal('pages/family/edit.vue')
  const docs = formal('pages/family/documents.vue')
  assert.match(index, /@tap="openDocs\(p.id\)"/)
  assert.match(edit, /@tap="openDocs\(detail.id\)"/)
  assert.match(edit, /@tap="remove\(false\)"[\s\S]*?@tap="remove\(true\)"/)
  assert.match(docs, /仅显示保存状态[\s\S]*?sensitive[\s\S]*?password[\s\S]*?确认清空/)
  assert.doesNotMatch(index + edit + docs, /store\/local|@\/mock|utils\/family\.js|DEMO-|虚构|核验后查看|\{\{\s*value\s*\}\}|\.id\s*\}\}|restorePatient|readArchivedPatients/)
})

test('三套外观从名单进入编辑和证件页，按本人身份补证件，旧入口和切号后的确认均失效', async () => {
  for (const theme of ['A', 'B', 'C']) {
    const ctx = familySession([ok(role), directory(), directory(), details, directory(), documents(),
      documents(3, [1, 2]), directory(3), documents(3, [1, 2])], theme)
    await ctx.readSessionRole()
    const index = ctx.mount('index')
    await index.show()
    index.openEdit(row.id)
    index.hide()
    assert.match(ctx.routes[0].url, /^\/pages\/family\/edit\?entry=\d+$/)
    const edit = ctx.mount('edit', ctx.entry())
    await edit.show()
    assert.equal(edit.detail.value.id, row.id)
    edit.openDocs(row.id)
    edit.hide()
    assert.match(ctx.routes[1].url, /^\/pages\/family\/documents\?entry=\d+$/)
    const docs = ctx.mount('documents', ctx.entry())
    await docs.show()
    assert.deepEqual(plain(docs.states.value), { identity: true, medical: false })
    assert.doesNotMatch(JSON.stringify(docs.selected.value), /不得显示/)
    await ctx.mount('documents', ctx.entry()).show()
    assert.equal(ctx.calls.length, 6)
    docs.openItem('medical')
    docs.value.value = 'TEST-CARD'
    await docs.submitItem(true)
    assert.deepEqual(plain(docs.states.value), { identity: true, medical: true })
    assert.deepEqual(plain(ctx.writesToServer().map(c => c.data)), [{ version: 2, insurance_number: 'TEST-CARD' }])
    assert.ok(ctx.calls.slice(1).every(c => c.header['X-Role-Version'] === role.role_version))
    docs.openItem('identity')
    assert.equal(docs.value.value, '')
    docs.value.value = 'TEST-STALE'
    ctx.profile.value = { user_no: 'b' }
    docs.changed()
    await docs.submitItem(true)
    assert.equal(docs.value.value + docs.edit.value, '')
    assert.ok(!docs.selected.value)
    assert.equal(ctx.writesToServer().length, 1)
    assert.equal(ctx.writes.length, 0)
  }
})

test('证件入口绑定应用、当前本人、已选标识和页别，名单与编辑页可达，直达和重复使用不读档', async () => {
  const ctx = familySession([directory(), directory(), documents()])
  const index = ctx.mount('index')
  for (const query of [{}, { id: '15' }, { pick: 'x' }, { entry: '1' }]) {
    await ctx.mount('documents', query).show()
  }
  assert.equal(ctx.calls.length, 0)
  await index.show()
  index.openDocs(row.id)
  index.openEdit(row.id)
  assert.equal(ctx.routes.length, 1)
  assert.match(ctx.routes[0].url, /^\/pages\/family\/documents\?entry=\d+$/)
  await ctx.mount('edit', ctx.entry()).show()
  assert.equal(ctx.calls.length, 1)
  const docs = ctx.mount('documents', ctx.entry())
  await docs.show()
  assert.equal(docs.selected.value.id, row.id)
  assert.equal(docs.hint.value, '母亲')
  assert.deepEqual(plain(docs.states.value), { identity: true, medical: false })
  assert.equal(ctx.calls.at(-1).url.endsWith('/patients/15/documents'), true)
  await ctx.mount('documents', ctx.entry()).show()
  assert.equal(ctx.calls.length, 3)

  const edit = await fromList('edit', [directory(), documents()])
  edit.view.form.name = '未保存'
  edit.view.openDocs(row.id)
  assert.match(edit.view.message.value, /先保存/)
  edit.view.form.name = row.name
  edit.view.openDocs(other.id)
  assert.equal(edit.routes.length, 1)
  edit.view.openDocs(row.id)
  edit.view.hide()
  const fromEdit = edit.mount('documents', edit.entry())
  await fromEdit.show()
  assert.equal(fromEdit.selected.value.id, row.id)
  assert.equal(edit.writesToServer().length, 0)
})

test('证件补充、更正、清空只提交目标项及版本，留白或取消不写，回读两项后才继续', async () => {
  const reply = delayed(documents(3, [1, 2]))
  const ctx = await fromList('documents', [reply.handler, directory(3), documents(3, [1, 2]),
    documents(4, [1, 2]), directory(4), documents(4, [1, 2]),
    documents(5, [2]), directory(5), documents(5, [2])])
  const { view } = ctx
  view.openItem('unsupported')
  assert.equal(view.edit.value, '')
  view.openItem('identity')
  view.value.value = 'TEST-CANCEL'
  view.closeItem()
  assert.equal(view.value.value, '')
  view.openItem('medical')
  view.toggleClear()
  assert.equal(view.clearing.value, false)
  for (const invalid of ['', '   ', 'x'.repeat(33), 'TEST\nCARD']) {
    view.value.value = invalid
    await view.submitItem(true)
    assert.match(view.invalid.value, /请核对/)
  }
  view.value.value = ' TEST-CARD-x '
  await view.submitItem(false)
  assert.equal(ctx.writesToServer().length, 0)
  const saving = view.submitItem(true)
  await reply.started
  await view.submitItem(true)
  assert.equal(view.value.value + view.edit.value, '')
  assert.equal(ctx.writesToServer().length, 1)
  reply.release()
  await saving
  assert.deepEqual(plain(view.states.value), { identity: true, medical: true })
  assert.match(view.message.value, /已保存/)
  view.openItem('identity')
  view.value.value = 'TEST-DROP'
  view.toggleClear()
  view.toggleClear()
  assert.equal(view.value.value, '')
  await view.submitItem(true)
  assert.equal(ctx.writesToServer().length, 1)
  view.value.value = 'TEST-ID-X'
  await view.submitItem(true)
  view.openItem('identity')
  view.toggleClear()
  await view.submitItem(false)
  assert.equal(ctx.writesToServer().length, 2)
  await view.submitItem(true)
  assert.deepEqual(plain(view.states.value), { identity: false, medical: true })
  assert.match(view.message.value, /已清空/)
  assert.deepEqual(plain(ctx.writesToServer().map(c => c.data)), [
    { version: 2, insurance_number: 'TEST-CARD-x' }, { version: 3, id_number: 'TEST-ID-X' }, { version: 4, id_number: null },
  ])
  assert.ok(ctx.calls.slice(1).every(c => c.header['X-Role-Version'] === role.role_version))
  assert.equal(ctx.writes.length, 0)
})

test('证件状态错版、冲突、重复、网络异常与回读失败只重读，不显示接口原文或伪成功', async () => {
  const stale = await fromList('documents', [directory(3), documents(3)], documents(3))
  assert.equal(stale.view.failed.value, true)
  stale.view.openItem('identity')
  assert.equal(stale.view.edit.value, '')
  await stale.view.reload()
  assert.equal(stale.view.selected.value.version, 3)
  for (const [reply, expected] of [
    [rejected('patient_changed'), /已变化/],
    [rejected('invalid_patient', '身份证号已绑定，请查看已有档案'), /已绑定/],
    [offline, /未确认/],
    [documents(3, [1, 2]), /未确认/],
    [documents(3, [1]), /状态已变化/],
  ]) {
    const ctx = await fromList('documents', [reply, directory(4), documents(4)])
    ctx.view.openItem('identity')
    ctx.view.value.value = 'TEST-ID'
    await ctx.view.submitItem(true)
    assert.match(ctx.view.message.value, expected)
    assert.doesNotMatch(ctx.view.message.value, /不可透传|TEST-ID|已保存/)
    assert.equal(ctx.view.value.value, '')
    assert.equal(ctx.writesToServer().length, 1)
  }
  const ctx = await fromList('documents', [documents(3, [1, 2]), offline, directory(3), documents(3, [1, 2])])
  ctx.view.openItem('medical')
  ctx.view.value.value = 'TEST-CARD'
  await ctx.view.submitItem(true)
  assert.equal(ctx.view.failed.value, true)
  assert.match(ctx.view.status.value, /暂时无法核对/)
  await ctx.view.submitItem(true)
  await ctx.view.reload()
  assert.equal(ctx.writesToServer().length, 1)
  assert.equal(ctx.view.states.value.medical, true)
})

test('切换账号、身份、应用和离页不保留证件输入，迟到写入及续登不重放', async () => {
  for (const change of [ctx => ctx.view.hide(), ctx => ctx.view.unload(), ctx => { ctx.app.value = 'testB' },
    ctx => { ctx.profile.value = { user_no: 'b' } }, ctx => { ctx.configurationStatus.value = 'disabled' },
    ctx => ctx.view.changed(ctx.unverifiedRenewals)]) {
    const ctx = await fromList('documents')
    ctx.view.openItem('medical')
    ctx.view.value.value = 'TEST-PRIVATE'
    change(ctx)
    ctx.view.changed()
    await ctx.view.submitItem(true)
    assert.equal(ctx.view.value.value + ctx.view.edit.value, '')
    assert.ok(!ctx.view.selected.value)
    assert.equal(ctx.writesToServer().length, 0)
  }
  const late = delayed(documents(3, [1, 2]))
  const ctx = await fromList('documents', [late.handler])
  ctx.view.openItem('medical')
  ctx.view.value.value = 'TEST-LATE'
  const write = ctx.view.submitItem(true)
  await late.started
  ctx.profile.value = { user_no: 'b' }
  ctx.view.changed()
  late.release()
  await write
  assert.equal(ctx.view.message.value, '')
  assert.equal(ctx.calls.length, 5)
  const renewed = await fromList('documents', [expired, ok(credential('a'))])
  renewed.view.openItem('medical')
  renewed.view.value.value = 'TEST-RENEW'
  await renewed.view.submitItem(true)
  assert.equal(renewed.view.value.value, '')
  assert.equal(renewed.writesToServer().filter(c => c.url.endsWith('/documents')).length, 1)
  assert.ok(!renewed.view.selected.value)

  const switched = await fromList('documents', [ok({ ...role, role_version: 'b'.repeat(64) })])
  switched.view.openItem('medical')
  switched.view.value.value = 'TEST-STALE'
  await switched.readSessionRole()
  await switched.view.submitItem(true)
  assert.equal(switched.view.value.value, '')
  assert.equal(switched.writesToServer().length, 0)
})

test('删除需本人当前版本、手选原因和单独确认，订单或权益未核实保留原档与同版修改', async () => {
  for (const [error, expected] of [
    [rejected('patient_dependencies_unverified'), /尚未核实/],
    [rejected('invalid_patient', '请先处理未完成订单'), /未完成订单/],
    [rejected('invalid_patient', '请先处理绑定的有效套餐'), /有效套餐/],
    [rejected('patient_changed'), /已变化/],
    [offline, /未确认/],
  ]) {
    const blocked = delayed(error)
    const ctx = await fromList('edit', [blocked.handler, directory(), details])
    const { view } = ctx
    view.form.name = '待保存'
    view.remove(false)
    assert.equal(view.panel.value, '删除')
    await view.save(true)
    await view.remove(true)
    view.reason.value = 'unused'
    view.closePanel()
    await view.remove(true)
    view.remove(false)
    assert.equal(view.reason.value, '')
    view.reason.value = 'needed'
    await view.remove(true)
    assert.equal(ctx.writesToServer().length, 0)
    view.reason.value = 'duplicate'
    const saving = view.remove(true)
    await blocked.started
    await view.remove(true)
    blocked.release()
    await saving
    assert.equal(view.valid.value, true)
    assert.equal(view.form.name, '待保存')
    assert.equal(view.panel.value, '')
    assert.match(view.message.value, expected)
    assert.equal(ctx.routes.length, 1)
    assert.equal(ctx.writesToServer().length, 1)
    assert.match(ctx.writesToServer()[0].url, /\/patients\/15\/archive$/)
    assert.deepEqual(plain(ctx.writesToServer()[0].data), { version: 2, reason: 'duplicate' })
  }
})

test('仅用替身模拟未来可核实删除，成功回执后仍需确认目标已离开现有名单', async () => {
  for (const removed of [true, false]) {
    const result = removed ? ok({ items: [other], patient_limit: 2 }) : directory()
    const ctx = await fromList('edit', [ok({ id: row.id, version: 3 }), offline, result])
    ctx.view.remove(false)
    ctx.view.reason.value = 'mistake'
    await ctx.view.remove(true)
    assert.equal(ctx.view.failed.value, true)
    await ctx.view.remove(true)
    await ctx.view.reload()
    assert.equal(ctx.writesToServer().length, 1)
    if (removed) assert.equal(ctx.routes.at(-1), 'back')
    else assert.match(ctx.view.status.value, /核对删除结果/)
  }
})

test('恢复仅验原请求链，无页面入口时不混入当前名单，满额拦截、本人冲突须重读和复核', async () => {
  const archived = ok({ items: [{ id: row.id, version: 3, name: '家人', relationship: '本人',
    archived_at: '2026-12-28T10:00:00.000Z' }], next_before_id: null })
  const active = ok({ items: [other], patient_limit: 2 })
  const restoredList = ok({ items: [{ ...other, relationship: null, version: 1 },
    { ...row, relationship: '本人', version: 4 }], patient_limit: 2 })
  const ctx = familySession([ok(role), ok({ items: [other], patient_limit: 1 }), archived, active,
    rejected('patient_confirmation_required'), active, archived, ok({ id: 15, version: 4 }), restoredList])
  const auth = await ctx.readSessionRole()
  const buyer = (action, ...args) => ctx.asBuyer(auth, action, ...args)
  const full = await buyer(ctx.readPatientDirectory)
  const first = (await buyer(ctx.readArchivedPatients)).items[0]
  await assert.rejects(buyer(ctx.restorePatient, full, first, 'needed'), /上限/)
  const available = await buyer(ctx.readPatientDirectory)
  await assert.rejects(buyer(ctx.restorePatient, available, first, 'needed'), { code: 'patient_confirmation_required' })
  await assert.rejects(buyer(ctx.restorePatient, available, first, 'needed', [other.id, other.version]))
  const next = await buyer(ctx.readPatientDirectory)
  const latest = (await buyer(ctx.readArchivedPatients)).items[0]
  await assert.rejects(buyer(ctx.restorePatient, next, latest, 'needed', [other.id, 7]))
  const result = await buyer(ctx.restorePatient, next, latest, 'needed', [other.id, other.version])
  const restored = (await buyer(ctx.readPatientDirectory)).items
  assert.equal(result.version, restored.find(item => item.id === result.id).version)
  assert.deepEqual(plain(restored.filter(item => item.relation === '本人').map(item => item.id)), [row.id])
  assert.deepEqual(plain(ctx.writesToServer().map(c => c.data)), [
    { version: 3, reason: 'needed' }, { version: 3, reason: 'needed', replace_self: [14, 0] },
  ])
})
