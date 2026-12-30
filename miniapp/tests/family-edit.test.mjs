import test from 'node:test'
import assert from 'node:assert/strict'
import { familySession, formal } from './family-page.mjs'
import { ok, plain, delayed, expired, credential } from './account-runtime.mjs'

const self = { id: 21, version: 0, name: '同名', relationship: '本人', year: null, phone_tail: null }
const other = { ...self, id: 37, version: 3, relationship: '家人' }
const list = (row = other, first = self) => ok({ items: [first, row], patient_limit: 1 })
const detail = (row = other) => ok({ ...row, has_phone: true, phone_tail: '1234', phone: '不可回填', birthday: '1980-02-13',
  profile: { languages: ['粤语', '国语、英语'], mobility: '慢行', care_needs: ['提醒', '引导，等候'],
    emergency_contact: { name: '家属', phone_tail: '5678', phone: '不可回填' } } })
const newer = { ...other, version: 4, name: '新姓名' }
const receipt = ok({ id: other.id, version: 4 })
const conflict = code => ({ statusCode: 409, data: { code } })
const unavailable = { statusCode: 503, data: { message: '内部异常' } }

async function open(replies = []) {
  const context = familySession([list(), list(), detail(), ...replies])
  const index = context.mount('index')
  await index.show()
  index.openEdit(other.id)
  index.hide()
  const edit = context.mount('edit', context.entry())
  await edit.show()
  assert.equal(edit.valid.value, true)
  return { ...context, edit, index }
}

test('外观 A 只能从当前名单主动进入，拒绝旧参数、伪造、重放、错号和缺上限', async () => {
  assert.match(formal('pages/family/index.vue'), /@tap="openEdit\(p.id\)"/)
  const ctx = familySession([list(), ok({ items: [other] })])
  const index = ctx.mount('index')
  await index.show()
  assert.equal(index.canAdd.value, false)
  index.openAdd()
  index.openEdit('37')
  index.openEdit(99)
  assert.equal(ctx.routes.length, 0)
  index.openEdit(other.id)
  index.openEdit(self.id)
  assert.equal(ctx.routes.length, 1)
  assert.match(ctx.routes[0].url, /^\/pages\/family\/edit\?entry=\d+$/)
  const entry = ctx.entry()
  ctx.routes[0].fail()
  assert.equal(ctx.notices.length, 1)
  index.openEdit(other.id)
  index.hide()
  const valid = ctx.entry()
  for (const query of [{ pick: 'x' }, { id: '37' }, { entry: 'fake' }, entry]) {
    const page = ctx.mount('edit', query)
    await page.show()
    assert.equal(page.valid.value, false)
  }
  ctx.mount('edit', valid).unload()
  await ctx.mount('edit', valid).show()
  assert.equal(ctx.calls.length, 1)
  await index.show()
  index.openEdit(other.id)
  assert.equal(ctx.routes.length, 2)
  const otherSession = familySession([list()])
  const source = otherSession.mount('index')
  await source.show()
  source.openEdit(self.id)
  otherSession.profile.value = { user_no: 'b' }
  await otherSession.mount('edit', otherSession.entry()).show()
  assert.equal(otherSession.calls.length, 1)
})

test('降额后改同名档案，逐项保留照护、电话，取消或未改不写，成功核对名单与单档后返回', async () => {
  const draft = delayed(receipt)
  const ctx = await open([draft.handler, list(newer), detail(newer), list(newer)])
  const { edit, index } = ctx
  assert.equal(index.people.value.length, 0)
  assert.equal(edit.editing.value, true)
  assert.equal(edit.detail.value.id, other.id)
  assert.equal(edit.matches.value.length, 0)
  assert.equal(edit.form.phone + edit.form.emergencyPhone, '')
  assert.doesNotMatch(JSON.stringify(edit.detail.value), /不可回填/)
  assert.match(edit.phoneHint(edit.detail.value.phoneTail), /1234.*保留/)
  assert.match(edit.phoneHint(edit.detail.value.emergency.phoneTail), /5678.*保留/)
  assert.deepEqual(plain(edit.extra.needs), ['引导，等候'])
  assert.deepEqual(plain(edit.extra.languages), ['国语、英语'])
  await edit.save(false)
  assert.match(edit.message.value, /先修改/)
  edit.form.emergency = ''
  await edit.save(false)
  assert.equal(edit.expand.value, true)
  assert.equal(ctx.writesToServer().length, 0)
  edit.form.emergency = '新联系人'
  edit.form.name = '新姓名'
  edit.extra.needs.push('提醒用药')
  const first = edit.save(false)
  await draft.started
  await edit.save(false)
  const [request] = ctx.writesToServer()
  assert.equal(ctx.writesToServer().length, 1)
  assert.match(request.url, /\/patients\/37$/)
  assert.equal(request.header['X-HTTP-Method-Override'], 'PATCH')
  assert.deepEqual(plain(request.data), { version: 3, patient_form: { name: '新姓名', profile: {
    care_needs: ['提醒', '引导，等候', '提醒用药'], emergency_contact: { name: '新联系人' },
  } } })
  draft.release()
  await first
  assert.equal(edit.form.name, '')
  assert.equal(edit.detail.value, null)
  assert.deepEqual(ctx.calls.slice(-2).map(c => c.url.split('/').at(-1)), ['patients', '37'])
  assert.equal(ctx.routes.at(-1), 'back')
  await index.show()
  assert.equal(index.people.value[1].name, '新姓名')
  assert.equal(ctx.writes.length, 0)
})

test('明确清空、取消清空、换号和独立数组项互不混用', async () => {
  for (const clear of [true, false]) {
    const ctx = await open([receipt, list(newer), detail(newer)])
    const { edit } = ctx
    edit.form.phone = '10000000000'
    edit.togglePhone()
    edit.toggleContact()
    if (!clear) {
      edit.togglePhone()
      edit.toggleContact()
      edit.form.emergencyPhone = '10000000100'
    }
    edit.form.language = ''
    edit.form.birthday = ''
    edit.form.needs = ''
    edit.extra.needs[0] = ''
    edit.form.mobility = ''
    await edit.save(false)
    const expected = { birthday: null, profile: { care_needs: null, languages: ['国语、英语'], mobility: null,
      emergency_contact: clear ? null : { phone: '10000000100' } } }
    if (clear) expected.phone = null
    assert.deepEqual(plain(ctx.writesToServer()[0].data.patient_form), expected)
  }
})

test('替换本人随名单版本重问，改字和取消撤回确认，修改没有同名新增授权', async () => {
  const confirm = conflict('patient_confirmation_required')
  const after = { ...other, version: 4, relationship: '本人' }
  const ctx = await open([confirm, list(), detail(), confirm, list(), detail(), confirm,
    list(other, { ...self, version: 2 }), detail(), receipt, list(after, { ...self, relationship: null }), detail(after)])
  const { edit } = ctx
  edit.form.relation = '本人'
  await edit.save(true)
  assert.equal(ctx.writesToServer().length, 0)
  await edit.save(false)
  assert.equal(edit.panel.value, '更换本人')
  assert.equal(edit.previousSelf.value.id, self.id)
  edit.closePanel()
  await edit.save(true)
  assert.equal(ctx.writesToServer().length, 1)
  await edit.save(false)
  edit.extra.clearPhone = true
  assert.equal(edit.panel.value, '')
  await edit.save(true)
  assert.equal(ctx.writesToServer().length, 2)
  await edit.save(false)
  assert.equal(edit.panel.value, '更换本人')
  await edit.save(true)
  const bodies = plain(ctx.writesToServer().map(c => c.data))
  assert.ok(bodies.every(body => !body.same_name))
  assert.ok(bodies.slice(0, -1).every(body => !body.replace_self))
  assert.deepEqual(bodies.at(-1).replace_self, [self.id, 2])
  assert.equal(ctx.routes.at(-1), 'back')
})

test('版本变化、结果未明、保存后核对失败都只重读，回执错版不能返回成功', async () => {
  for (const result of [conflict('patient_changed'), unavailable, receipt]) {
    const ctx = await open([result, list(newer), unavailable, list(newer), detail(newer)])
    const { edit } = ctx
    edit.form.phone = '10000000000'
    await edit.save(false)
    assert.equal(edit.failed.value, true)
    assert.equal(edit.form.phone, '')
    assert.doesNotMatch(edit.status.value, /内部异常/)
    await edit.save(false)
    await edit.reload()
    assert.equal(ctx.writesToServer().length, 1)
    if (result === receipt) assert.equal(ctx.routes.at(-1), 'back')
    else {
      assert.equal(edit.form.name, newer.name)
      assert.equal(edit.detail.value.version, 4)
      assert.equal(ctx.routes.length, 1)
    }
  }
  const ctx = await open([receipt, list()])
  ctx.edit.form.name = newer.name
  await ctx.edit.save(false)
  assert.match(ctx.edit.status.value, /名单已变化/)
  assert.equal(ctx.routes.length, 1)
})

test('冲突重读不把之前的本人确认移到新版，校验失败与同号续登不自动重发', async () => {
  for (const result of [conflict('patient_changed'), conflict('patient_confirmation_required')]) {
    const ctx = await open([result, list(newer), detail(newer)])
    ctx.edit.form.relation = '本人'
    await ctx.edit.save(false)
    assert.equal(ctx.edit.panel.value, '')
    assert.equal(ctx.edit.form.relation, other.relationship)
    assert.match(ctx.edit.message.value, /变化/)
    await ctx.edit.save(true)
    assert.equal(ctx.writesToServer().length, 1)
  }
  const ctx = await open([{ statusCode: 422, data: { code: 'invalid_patient', message: '请核对出生日期' } },
    list(), detail(), expired, ok(credential('a')), list(), detail()])
  ctx.edit.form.birthday = '2099-01-01'
  await ctx.edit.save(false)
  assert.equal(ctx.edit.form.birthday, '2099-01-01')
  assert.match(ctx.edit.message.value, /核对/)
  ctx.edit.form.birthday = '1990-01-01'
  await ctx.edit.save(false)
  assert.match(ctx.edit.message.value, /重新确认/)
  assert.equal(ctx.writesToServer().filter(c => c.url.endsWith('/37')).length, 2)
})

test('取消返回、换号、切应用、停用、身份不可核实和迟到成功清理私密草稿', async () => {
  for (const lose of [ctx => ctx.edit.unload(), ctx => { ctx.app.value = 'testB' },
    ctx => { ctx.profile.value = { user_no: 'b' } }, ctx => { ctx.configurationStatus.value = 'disabled' },
    ctx => ctx.edit.changed(ctx.unverifiedRenewals), ctx => { ctx.firstAppearance.value = false }]) {
    const late = delayed(receipt)
    const ctx = await open([late.handler])
    ctx.edit.form.phone = '10000000000'
    const saving = ctx.edit.save(false)
    await late.started
    lose(ctx)
    ctx.edit.changed()
    late.release()
    await saving
    assert.equal(ctx.edit.valid.value, false)
    assert.equal(ctx.edit.form.phone + ctx.edit.form.name, '')
    assert.equal(ctx.edit.extra.languages.length, 0)
    assert.equal(ctx.routes.length, 1)
    assert.equal(ctx.calls.length, 4)
  }
  const ctx = await open()
  ctx.edit.form.phone = '10000000000'
  ctx.edit.hide()
  await ctx.edit.save(false)
  assert.equal(ctx.edit.form.phone, '')
  assert.equal(ctx.writesToServer().length, 0)
})

test('已核本人使用原身份版本，切回同一账号也不能把草稿交给新身份', async () => {
  const role = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
  const ctx = familySession([ok(role), list(), list(), detail(), ok({ ...role, role_version: 'b'.repeat(64) })])
  await ctx.readSessionRole()
  const index = ctx.mount('index')
  await index.show()
  index.openEdit(other.id)
  const edit = ctx.mount('edit', ctx.entry())
  await edit.show()
  assert.equal(edit.valid.value, true)
  assert.ok(ctx.calls.slice(1).every(c => c.header['X-Role-Version'] === role.role_version))
  edit.form.name = '不同身份'
  await ctx.readSessionRole()
  await edit.save(false)
  assert.equal(edit.form.name, '')
  assert.equal(ctx.writesToServer().length, 0)
})
