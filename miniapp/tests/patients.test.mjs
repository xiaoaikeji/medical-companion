import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'
import { familyHint } from '../utils/family-hint.js'

function evaluate(path, context, names) {
  const source = readFileSync(new URL('../' + path + '.js', import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
  return runInNewContext(source + '\n;({' + names + '})', context)
}
const ref = value => ({ value })
const credential = user_no => ({ token: 'test-' + user_no, expires_at: new Date(Date.now() + 3600000).toISOString(), user_no })
const ok = data => ({ statusCode: 200, data })
const expired = { statusCode: 401, data: { code: 'session_expired' } }
const row = { id: 4, version: 0, name: '同名', relationship: null, year: null, phone_tail: null }
const list = ok({ items: [row] })

function runtime(replies, saved = credential('a'), pageApp = 'testA') {
  const app = ref('testA'), configurationStatus = ref('ready'), calls = [], writes = []
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => saved, setStorageSync: (_, data) => writes.push(data), removeStorageSync() {}, showToast() {},
    login: async () => ({ code: 'test' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!replies.length) throw Error('offline')
      return replies.shift()
    },
  }
  const api = evaluate('config/api', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://patients.invalid' } } },
    'API_ORIGIN, buildApiUrl')
  const http = evaluate('request/http', { ...api, uni }, 'wechatAppId, requestApp')
  const common = { ...api, ...http, uni, ref, configurationStatus, onAppDisabled() {},
    pauseApp: () => { configurationStatus.value = 'disabled' } }
  const auth = evaluate('store/session', { ...common, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, profile, isSessionAppCurrent, requestForUser, signOut, readProfile, unverifiedRenewals')
  app.value = pageApp
  const patients = evaluate('request/patients', { ...common, ...auth }, 'readPatients, readPatientDirectory, createPatient, readPatientDetails, updatePatient')
  return { ...auth, ...patients, app, configurationStatus, calls, writes }
}

test('会话先于档案模块初始化，切应用后即使旧配置仍就绪也不能发送旧会话', async () => {
  for (const pageApp of ['testB', 'touristappid']) {
    const v = runtime([list], credential('a'), pageApp)
    await assert.rejects(v.readPatients(), /重新打开小程序/)
    assert.equal(v.calls.length, 0)
    assert.equal(v.writes.length, 0)
  }
})

test('家庭档案仅按当前会话读取，不默认选人，不保存或转发额外字段', async () => {
  const v = runtime([ok({ items: [] }), ok({ items: [{ ...row, relationship: '本人', phone: 'private',
    documents: { identity: 'private' }, selected: true }] })])
  assert.equal((await v.readPatients()).length, 0)
  const family = await v.readPatients()
  assert.deepEqual({ ...family[0] }, { id: 4, version: 0, name: row.name, relation: '本人', year: null, phoneTail: null })
  assert.equal(familyHint(family[0], family), '本人')
  assert.equal(v.writes.length, 0)
  for (const call of v.calls) {
    assert.equal(call.method, 'GET')
    assert.equal(call.url, 'https://patients.invalid/api/apps/wechat/testA/patients')
    assert.equal(call.header.Authorization, 'Bearer test-a')
    assert.equal(call.data, undefined)
  }
})

test('同名档案沿原提示依次按关系、年份、尾号区分，仍相同按独立编号选', async () => {
  const data = [row, { ...row, id: 5, year: 1992, phone_tail: '0001' },
    { ...row, id: 7, year: 1992, phone_tail: '0002' }, { ...row, id: 8, year: 1993 },
    { ...row, id: 9, relationship: '家人' }, { ...row, id: 10 }]
  const family = await runtime([ok({ items: data })]).readPatients()
  const hints = family.map(p => familyHint(p, family))
  assert.equal(hints[1], '未填关系 · 1992 年生 · 电话尾号 0001')
  assert.equal(hints[3], '未填关系 · 1993 年生')
  assert.equal(hints[4], '家人')
  assert.notEqual(hints[0], hints[5])
  assert.equal(familyHint(family[1], [family[1]]), '未填关系')
})

test('游客、失效、停用、换号或无法核实原身份时，不转公开请求或显示旧名单', async () => {
  const guest = runtime([list], null)
  await assert.rejects(guest.readPatients(), /请先登录/)
  assert.equal(guest.calls.length, 0)
  const valid = runtime([expired, ok(credential('a')), list])
  assert.equal((await valid.readPatients())[0].id, row.id)
  assert.deepEqual(valid.calls.map(c => c.method), ['GET', 'POST', 'GET'])
  for (const v of [runtime([expired, ok(credential('b')), list]), runtime([expired]),
    runtime([expired, ok(credential('a')), list], credential(undefined)),
    runtime([{ statusCode: 403, data: { code: 'account_disabled' } }]),
    runtime([{ statusCode: 403, data: { provider: 'wechat', appid: 'testA', status: 'disabled' } }])]) {
    await assert.rejects(v.readPatients())
    assert.equal(v.calls.filter(c => c.method === 'GET').length, 1)
  }
})

test('迟到响应不能跨退出、应用或停用，异常数据不能冒充空列表', async () => {
  for (const change of [v => v.signOut(), v => { v.app.value = 'testB' }, v => { v.configurationStatus.value = 'disabled' }]) {
    let finish
    const v = runtime([new Promise(resolve => { finish = resolve })])
    const pending = v.readPatients()
    await new Promise(resolve => setImmediate(resolve))
    assert.equal(v.calls.length, 1)
    await change(v)
    finish(list)
    await assert.rejects(pending)
  }
  for (const items of [null, [null], [row, row], [{ ...row, version: -1 }], [{ ...row, name: '' }],
    [{ ...row, phone_tail: '13900000001' }], [{ ...row, year: '2020-01-01' }]]) {
    await assert.rejects(runtime([ok({ items })]).readPatients(), /未获确认/)
  }
  await assert.rejects(runtime([]).readPatients(), /网络连接失败/)
})

const created = { statusCode: 201, data: { id: 14, version: 0 } }
const current = { ...row, relationship: '本人', version: 2 }
const directory = ok({ items: [current], patient_limit: 2 })
const confirmation = { statusCode: 409, data: { code: 'patient_confirmation_required', message: '请确认同名档案' } }

async function editor(replies) {
  const v = runtime(replies)
  v.profile.value = { user_no: 'a' }
  const snapshot = await v.readPatientDirectory()
  return { ...v, snapshot, save: (form, confirm) => v.createPatient(snapshot, form, confirm) }
}

test('仅姓名即可新增，按返回编号及版本重读，不默认选择或回传其它个人资料', async () => {
  const items = [current, { ...row, ...created.data, name: '新档案' }]
  const v = await editor([directory, created, ok({ items, patient_limit: 2 })])
  assert.equal(v.snapshot.limit, 2)
  const result = await v.save({ name: ' 新档案 ', documents: { identity: '不提交' }, user_id: 22 })
  assert.deepEqual(JSON.parse(JSON.stringify(v.calls[1].data)), { patient_form: { name: '新档案' } })
  assert.equal(v.calls[1].header.Authorization, 'Bearer test-a')
  const next = await v.readPatientDirectory()
  assert.deepEqual(v.calls.map(c => c.method), ['GET', 'POST', 'GET'])
  assert.equal(next.items.find(p => p.id === result.id).version, result.version)
  assert.equal(next.items.length, 2)
  assert.equal(v.writes.length, 0)
})

test('同名与本人替换以当前名单分别确认，不能拿旧版本或他人编号确认', async () => {
  const v = await editor([directory, confirmation, directory, created])
  const form = { name: row.name, relation: '本人' }
  await assert.rejects(v.save(form), { code: 'patient_confirmation_required' })
  assert.equal(v.calls[1].data.same_name, undefined)
  assert.equal(v.calls[1].data.replace_self, undefined)
  const fresh = await v.readPatientDirectory()
  await assert.rejects(v.createPatient(fresh, form, { sameName: [6] }), /同名/)
  await assert.rejects(v.createPatient(fresh, form, { replaceSelf: [4, 1] }), /本人/)
  await v.createPatient(fresh, form, { sameName: [4], replaceSelf: [4, 2] })
  assert.deepEqual(JSON.parse(JSON.stringify(v.calls[3].data)), {
    patient_form: { name: row.name, relationship: '本人' }, same_name: [4], replace_self: [4, 2],
  })
})

test('原额外资料逐项映射，连点拦截，登录恢复后不自动重放新增', async () => {
  const v = await editor([directory, expired, ok(credential('a'))])
  await assert.rejects(v.save({ name: '甲', emergency: '乙' }), /紧急联系人/)
  const form = { name: '甲', language: '粤语', mobility: '慢行', needs: '轮椅', emergency: '乙', emergencyPhone: '10000000001' }
  const pending = v.save(form)
  await assert.rejects(v.save(form), /正在保存/)
  await assert.rejects(pending, { code: 'confirmation_required' })
  assert.equal(v.calls.filter(c => c.method === 'POST' && c.url.endsWith('/patients')).length, 1)
  assert.deepEqual(JSON.parse(JSON.stringify(v.calls[1].data.patient_form.profile)), {
    languages: ['粤语'], mobility: '慢行', care_needs: ['轮椅'], emergency_contact: { name: '乙', phone: '10000000001' },
  })
})

test('读取途中用户编号变化不交付旧档案，资料未就绪也不能新增', async () => {
  const v = runtime([directory, directory])
  const first = await v.readPatientDirectory()
  await assert.rejects(v.createPatient(first, { name: '甲' }), /重新读取/)
  v.profile.value = { user_no: 'a' }
  const pending = v.readPatientDirectory()
  v.profile.value = { user_no: 'b' }
  await assert.rejects(pending, /账号已切换/)
  assert.equal(v.calls.filter(c => c.method === 'POST').length, 0)
})

test('旧响应无上限、已满、切号、切应用或暂停时不发送草稿，旧请求成功也不交给新号', async () => {
  for (const data of [list, ok({ items: [row], patient_limit: 1 })]) {
    const v = await editor([data])
    await assert.rejects(v.save({ name: '甲' }))
    assert.equal(v.calls.length, 1)
  }
  for (const change of [v => { v.profile.value = { user_no: 'b' } }, v => { v.app.value = 'testB' },
    v => { v.configurationStatus.value = 'disabled' }]) {
    let finish
    const v = await editor([directory, new Promise(resolve => { finish = resolve })])
    const pending = v.save({ name: '甲' })
    await new Promise(resolve => setImmediate(resolve))
    change(v)
    finish(created)
    await assert.rejects(pending)
    await assert.rejects(v.save({ name: '乙' }))
    assert.equal(v.calls.length, 2)
  }
})

function familyPage(replies, name = 'edit', query = {}, theme = 'A') {
  const session = runtime(replies)
  session.profile.value = { user_no: 'a' }
  const hooks = {}, changes = [], navigation = []
  const ctx = {
    ...session, ref, shallowRef: ref, reactive: form => form,
    firstAppearance: ref(theme === 'A'), secondAppearance: ref(theme === 'B'), thirdAppearance: ref(theme === 'C'),
    computed: get => ({ get value() { return get() } }),
    watch: (source, fn) => changes.push({ source, fn }),
    onLoad: fn => { hooks.load = fn }, onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
    checkAppAccess: async () => {}, familyHint,
    getCurrentPages: () => [{ route: 'pages/family/index' }, { route: 'pages/family/edit' }],
    uni: { navigateTo: ({ url }) => navigation.push(url), navigateBack: () => navigation.push('back') },
  }
  const { useFamilyDirectory } = evaluate('pages/family/directory', ctx, 'useFamilyDirectory')
  const script = readFileSync(new URL('../pages/family/' + name + '.vue', import.meta.url), 'utf8')
    .split('</script>')[0].replace('<script setup>', '').replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*$/gm, '')
  const fields = name === 'edit' ? 'form, panel, message, expand, matches, save, closePanel' : 'canAdd, people, openAdd'
  const page = runInNewContext(script + '\n;({valid, failed, status, reload, ' + fields + '})', { ...ctx, useFamilyDirectory })
  hooks.load(query)
  return { ...ctx, ...page, ...hooks, navigation,
    changed(source) {
      for (const item of changes) {
        if (source === item.source || (!source && Array.isArray(item.source))) item.fn()
      }
    },
    posts: () => session.calls.filter(c => c.method === 'POST' && c.url.endsWith('/patients')),
  }
}

test('三套外观共用名单、新建和证件入口，旧参数、游客和停用应用不读档', async () => {
  const live = file => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
  const config = JSON.parse(live('pages.json').replace(/^\s*\/\/.*$/gm, ''))
  assert.deepEqual(config.pages.map(p => p.path).filter(p => p.startsWith('pages/family/')),
    ['pages/family/index', 'pages/family/edit', 'pages/family/documents'])
  const index = live('pages/family/index.vue'), edit = live('pages/family/edit.vue')
  assert.match(index, /bc-default-avatar[\s\S]*familyHint[\s\S]*新建档案/)
  assert.match(edit, /基础信息[\s\S]*照护与紧急联系人[\s\S]*custom-panel[\s\S]*familyHint/)
  assert.match(index, /openEdit\(p.id\)/)
  assert.match(index, /openDocs\(p.id\)/)
  assert.match(edit, /remove\(true\)/)
  assert.doesNotMatch(index + edit + live('pages/family/documents.vue'), /store\/local|utils\/family\.js|@\/mock|保存并选择|选择此人|pickExisting|@tap="choose|\.id\s*}}/)
  for (const theme of ['A', 'B', 'C']) {
    for (const page of ['index', 'edit']) {
      for (const query of [{ id: '12' }, { pick: 'x' }, { entry: '1' }]) {
        const old = familyPage([directory], page, query, theme)
        await old.show()
        assert.equal(old.valid.value, false)
        assert.equal(old.calls.length, 0)
      }
      for (const state of ['guest', 'disabled', 'ready']) {
        const v = familyPage([directory], page, {}, theme)
        if (state === 'guest') v.signedIn.value = false
        if (state === 'disabled') v.configurationStatus.value = 'disabled'
        await v.show()
        assert.equal(v.valid.value, state === 'ready', theme + ' ' + page + ' ' + state)
        assert.deepEqual(v.calls.map(c => c.method), state === 'ready' ? ['GET'] : [])
      }
    }
  }
})

test('列表返回重读，缺上限或名额不足只读，重试与迟到不覆盖新名单', async () => {
  let resolve
  const v = familyPage([new Promise(done => { resolve = done }), list, ok({ items: [row, current].map((p, i) => ({ ...p, id: i + 1 })), patient_limit: 1 }),
    ok({ items: [], patient_limit: 3 })], 'index')
  const old = v.show()
  await new Promise(done => setImmediate(done))
  v.hide()
  await v.show()
  resolve(directory)
  await old
  assert.equal(v.canAdd.value, false)
  assert.equal(v.people.value[0].relation, null)
  v.openAdd()
  v.hide()
  assert.equal(v.people.value.length, 0)
  await v.show()
  assert.equal(v.people.value.length, 2)
  v.openAdd()
  assert.equal(v.navigation.length, 0)
  await v.reload()
  assert.equal(v.people.value.length, 0)
  v.openAdd()
  v.openAdd()
  assert.deepEqual(v.navigation, ['/pages/family/edit'])
})

test('同名并更换本人经冲突重读再确认，重复冲突按新编号集合和原本人新版本重问', async () => {
  const newer = ok({ items: [{ ...current, version: 3 }, { ...row, id: 7 }], patient_limit: 3 })
  const final = ok({ items: [{ ...row, ...created.data }], patient_limit: 3 })
  const v = familyPage([directory, confirmation, directory, confirmation, newer, created, final])
  await v.show()
  await v.save(false)
  assert.match(v.message.value, /姓名/)
  Object.assign(v.form, { name: row.name, relation: '本人', emergency: '甲' })
  await v.save(false)
  assert.equal(v.expand.value, true)
  v.form.emergency = ''
  await v.save(true)
  assert.equal(v.posts().length, 0)
  await Promise.all([v.save(false), v.save(false)])
  assert.equal(v.panel.value, '同名并更换本人')
  await v.save(false)
  assert.equal(v.posts().length, 1)
  await v.save(true)
  assert.equal(v.matches.value.length, 2)
  assert.equal(v.panel.value, '同名并更换本人')
  await v.save(true)
  const payloads = JSON.parse(JSON.stringify(v.posts().map(c => c.data)))
  assert.equal(payloads[0].same_name, undefined)
  assert.deepEqual(payloads[1].replace_self, [4, 2])
  assert.deepEqual(payloads[2].same_name, [4, 7])
  assert.deepEqual(payloads[2].replace_self, [4, 3])
  assert.deepEqual(v.navigation, ['back'])
})

test('单项冲突只确认该项，取消、改字、离页和冲突消失都不能沿用确认', async () => {
  for (const self of [true, false]) {
    const v = familyPage([directory, confirmation, directory, confirmation, directory, confirmation, ok({ items: [], patient_limit: 2 })])
    await v.show()
    Object.assign(v.form, self ? { name: '甲', relation: '本人' } : { name: row.name })
    await v.save(false)
    assert.equal(v.panel.value, self ? '更换本人' : '重名')
    v.closePanel()
    await v.save(true)
    assert.equal(v.posts().length, 1)
    await v.save(false)
    v.form.phone = '1'
    v.changed(v.form)
    await v.save(true)
    assert.equal(v.posts().length, 2)
    await v.save(false)
    assert.equal(v.panel.value, '')
    assert.match(v.message.value, /重新核对/)
    v.hide()
    await v.save(false)
    assert.equal(v.posts().length, 3)
  }
})

test('续登、结果未明与保存后的核对失败均不自动重发，成功回执须匹配编号和版本', async () => {
  const found = ok({ items: [{ ...row, ...created.data }], patient_limit: 2 })
  const expiredPage = familyPage([directory, expired, ok(credential('a')), directory])
  await expiredPage.show()
  expiredPage.form.name = '甲'
  await expiredPage.save(false)
  assert.match(expiredPage.message.value, /重新确认/)
  assert.equal(expiredPage.posts().length, 1)
  assert.equal(expiredPage.calls.at(-1).method, 'GET')
  for (const reply of [created, { statusCode: 500 }]) {
    const v = familyPage([directory, reply, { statusCode: 502 }, found])
    await v.show()
    v.form.name = row.name
    await v.save(false)
    assert.equal(v.failed.value, true)
    await v.save(false)
    await v.reload()
    if (reply === created) {
      assert.equal(v.form.name, '')
      await v.save(false)
    } else {
      assert.equal(v.form.name, row.name)
      assert.match(v.message.value, /未确认保存结果/)
    }
    assert.equal(v.posts().length, 1)
    assert.deepEqual(v.navigation, reply === created ? ['back'] : [])
  }
  const v = familyPage([directory, created, ok({ items: [{ ...row, id: 14, version: 1 }], patient_limit: 2 })])
  await v.show()
  v.form.name = row.name
  await v.save(false)
  assert.match(v.status.value, /名单已变化/)
  assert.equal(v.navigation.length, 0)
})

test('切应用、换号、停用、续登身份不明或卸载立即清表单，迟到的保存不返回或重读', async () => {
  for (const change of [v => { v.profile.value = { user_no: 'b' } }, v => { v.app.value = 'testB' },
    v => { v.configurationStatus.value = 'disabled' }, v => v.changed(v.unverifiedRenewals), v => v.unload()]) {
    let finish
    const v = familyPage([directory, new Promise(resolve => { finish = resolve })])
    await v.show()
    Object.assign(v.form, { name: row.name, phone: '10000000000', needs: '照护' })
    const pending = v.save(false)
    await new Promise(resolve => setImmediate(resolve))
    change(v)
    v.changed()
    assert.ok(Object.values(v.form).every(field => field === ''))
    finish(created)
    await pending
    assert.equal(v.valid.value, false)
    assert.equal(v.calls.length, 2)
    assert.equal(v.navigation.length, 0)
  }
})

const other = { ...row, id: 9, version: 1, name: '家人' }
const full = ok({ items: [current, other], patient_limit: 1 })
const detailData = { id: other.id, version: other.version, name: other.name, relationship: null,
  birthday: '1990-01-01', has_phone: true, phone_tail: '2345', profile: {
    languages: ['国语', '粤语'], mobility: '慢行', care_needs: ['提醒', '协助'],
    emergency_contact: { name: '亲属', phone_tail: '1234' },
  } }
const detail = ok(detailData)
const updated = ok({ id: other.id, version: 2 })
async function openDetails(replies) {
  const v = await editor([full, detail, ...replies])
  const record = await v.readPatientDetails(v.snapshot, other.id)
  return { ...v, record, change: (fields, options) => v.updatePatient(v.snapshot, record, fields, options) }
}

test('按有效名单的编号和版本读取单档，回传只取可用字段，屏蔽额外资料与完整电话', async () => {
  const v = await editor([full, ok({ ...detailData, gender: 1, phone: '13900002345', id_number: 'TEST-DOC',
    profile: { ...detailData.profile, emergency_contact: { name: '亲属', phone_tail: '1234', phone: '13900001234' } } })])
  for (const id of [null, 1, '9', 'p1', '9?pick=demo', -1, 0]) await assert.rejects(v.readPatientDetails(v.snapshot, id))
  assert.equal(v.calls.length, 1)
  const record = await v.readPatientDetails(v.snapshot, other.id)
  assert.equal(record.phoneTail, '2345')
  assert.equal(record.emergency.phoneTail, '1234')
  assert.deepEqual(Array.from(record.languages), ['国语', '粤语'])
  assert.deepEqual(Array.from(record.needs), ['提醒', '协助'])
  assert.doesNotMatch(JSON.stringify(record), /1390000|TEST-DOC|id_number|gender/)
  assert.equal(v.calls[1].url, 'https://patients.invalid/api/apps/wechat/testA/patients/9')
  assert.equal(v.calls[1].method, 'GET')
  assert.equal(v.calls[1].data, undefined)
  assert.equal(v.writes.length, 0)
  for (const patch of [{ id: 2 }, { version: 0 }, { name: '他人' }, { phone_tail: '13900002345' },
    { has_phone: false }, { profile: { care_needs: 'x' } }, { profile: { emergency_contact: { name: '亲属' } } }]) {
    const stale = await editor([full, ok({ ...detailData, ...patch })])
    await assert.rejects(stale.readPatientDetails(stale.snapshot, other.id))
  }
})

test('上限已下调仍可按版本修改，同名不覆盖，未改不提交，明确清空与局部资料分开', async () => {
  const v = await openDetails([updated])
  const pending = v.change({ name: row.name, birthday: null, phone: null, mobility: '慢走', emergency: { name: '乙' } })
  await assert.rejects(v.change({ name: '重复' }), /正在保存/)
  assert.deepEqual({ ...await pending }, updated.data)
  const call = v.calls[2]
  assert.equal(call.method, 'POST')
  assert.equal(call.header['X-HTTP-Method-Override'], 'PATCH')
  assert.equal(call.url, v.calls[1].url)
  assert.equal(call.header.Authorization, 'Bearer test-a')
  assert.deepEqual(JSON.parse(JSON.stringify(call.data)), { version: 1, patient_form: { name: row.name,
    birthday: null, phone: null, profile: { mobility: '慢走', emergency_contact: { name: '乙' } } } })
  const clear = await openDetails([updated])
  await clear.change({ relation: null, languages: ['甲', '乙'], needs: null, emergency: null })
  assert.deepEqual(JSON.parse(JSON.stringify(clear.calls[2].data.patient_form)), {
    relationship: null, profile: { languages: ['甲', '乙'], care_needs: null, emergency_contact: null } })
})

test('查改要求目标与原本人均为当前版本，不接受身份、证件、假选择参数或空变更', async () => {
  const v = await openDetails([confirmation, updated])
  for (const bad of [{}, { id: row.id }, { pick: true }, { user_id: 1 }, { name: '' }, { phone: '' },
    { gender: 1 }, { id_number: 'test' }, { documents: {} }, { emergency: { phoneTail: '2345' } }]) {
    await assert.rejects(v.change(bad))
  }
  const fields = { relation: '本人' }
  for (const replaceSelf of [[9, 1], [4, 1], [4], ['4', 2]]) {
    await assert.rejects(v.change(fields, { replaceSelf }), /重新确认/)
  }
  await assert.rejects(v.updatePatient(v.snapshot, { ...v.record, version: 0 }, fields), { code: 'patient_changed' })
  assert.equal(v.calls.length, 2)
  await assert.rejects(v.change(fields), { code: 'patient_confirmation_required' })
  assert.equal(v.calls.length, 3)
  await v.change(fields, { replaceSelf: [4, 2] })
  assert.deepEqual(JSON.parse(JSON.stringify(v.calls[3].data)), {
    version: 1, patient_form: { relationship: '本人' }, replace_self: [4, 2] })
})

test('续登和版本冲突不重放修改，应用或账号变化后旧详情、提交、迟到成功均失效', async () => {
  const stale = { statusCode: 409, data: { code: 'patient_changed' } }
  for (const response of [[expired, ok(credential('a'))], [stale], [ok({ id: 4, version: 2 })], [ok({ id: 9, version: 0 })]]) {
    const v = await openDetails(response)
    await assert.rejects(v.change({ relation: '家人' }))
    assert.equal(v.calls.filter(c => c.header['X-HTTP-Method-Override']).length, 1)
  }
  for (const change of [v => { v.profile.value = { user_no: 'b' } }, v => { v.app.value = 'other' },
    v => { v.configurationStatus.value = 'disabled' }]) {
    for (const write of [false, true]) {
      let finish
      const waiting = new Promise(resolve => { finish = resolve })
      const v = write ? await openDetails([waiting]) : await editor([full, waiting])
      const pending = write ? v.change({ phone: '13900001234' }) : v.readPatientDetails(v.snapshot, other.id)
      await new Promise(resolve => setImmediate(resolve))
      change(v)
      finish(write ? updated : detail)
      await assert.rejects(pending)
      await assert.rejects(v.readPatientDetails(v.snapshot, other.id))
      if (write) await assert.rejects(v.change({ relation: '家人' }))
      assert.equal(v.calls.length, write ? 3 : 2)
    }
  }
})
