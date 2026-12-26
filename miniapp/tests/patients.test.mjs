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
  }, 'signedIn, profile, isSessionAppCurrent, requestForUser, signOut')
  app.value = pageApp
  const patients = evaluate('request/patients', { ...common, ...auth }, 'readPatients, readPatientDirectory, createPatient')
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
