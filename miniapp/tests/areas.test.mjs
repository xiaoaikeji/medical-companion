import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'

const read = f => readFileSync(new URL('../' + f, import.meta.url), 'utf8')
function evaluate(file, context, names) {
  const body = read(file)
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
  return runInNewContext(body + '\n;({' + names + '})', context)
}
const ref = initial => {
  let value = initial
  const listeners = []
  return { listeners, get value() { return value }, set value(next) {
    if (next === value) return
    value = next
    listeners.forEach(fn => fn(next))
  } }
}
const watch = (source, fn, options) => {
  source.listeners.push(fn)
  if (options.immediate) fn(source.value)
}
const open = [37, 19].map((id, index) => ({
  id, name: '西湖区', path: ['杭州市', '南昌市'][index] + ' / 西湖区', hot: index === 0,
}))
const directory = (id, areas = open) => ({
  areas, current_area_id: id, can_switch: areas.length > 1, needs_selection: !id && !!areas.length,
  message: areas.length ? null : '暂无可预约地区',
})
const ok = data => ({ statusCode: 200, data })
const expired = { statusCode: 401, data: { code: 'session_expired' } }
const credential = no => ({ token: 'fixture-' + no, user_no: no, expires_at: new Date(Date.now() + 3600000).toISOString() })

// 使用原请求、会话和地区状态。只替换服务器、微信凭据和 Vue 的同步观察。
function runtime({ appid = 'fixtureA', user = '', saved = user && credential(user), replies = [] } = {}) {
  const calls = [], disabled = [], configurationStatus = ref('ready')
  const pauseApp = () => { configurationStatus.value = 'disabled'; disabled.forEach(fn => fn()) }
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: appid } }),
    getStorageSync: () => saved, setStorageSync() {}, removeStorageSync() {}, showToast() {},
    login: async () => ({ code: 'fixture' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!replies.length) throw Error('unexpected request')
      const result = replies.shift()
      if (result instanceof Error) throw result
      return result
    },
  }
  const api = evaluate('config/api.js', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://area.invalid' } } },
    'API_ORIGIN, buildApiUrl')
  const http = evaluate('request/http.js', { ...api, uni }, 'wechatAppId, requestApp')
  const common = { ...api, ...http, uni, ref, shallowRef: ref, watch, configurationStatus, pauseApp,
    onAppDisabled: fn => disabled.push(fn) }
  const auth = evaluate('store/session.js', { ...common, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {}, retry: async () => {} }),
  }, 'signedIn, sessionEndReason, unverifiedRenewals, readProfile, requestForUser, signOut, signIn')
  const transport = evaluate('request/areas.js', { ...http, ...auth }, 'readServiceAreas, saveServiceArea, readHospitals')
  const store = evaluate('store/areas.js', { ...common, ...auth, ...transport },
    'serviceAreas, areaError, savingArea, confirmBrowsing, refreshServiceAreas, chooseServiceArea')
  return { ...store, ...auth, hospitals: transport.readHospitals, calls, replies, pauseApp, configurationStatus,
    read: store.refreshServiceAreas, select: id => store.chooseServiceArea(store.serviceAreas.value, id),
    paths: () => calls.map(c => c.url.split('/').at(-1)) }
}

test('01 游客同名区按 ID 手选，只存本次浏览，应用隔离，登录后读本人的选择', async () => {
  const v = runtime({ replies: [ok(directory(19)), ok(directory(null))] })
  await v.read()
  await v.select('37')
  assert.equal(v.serviceAreas.value.id, 19)
  await v.select(37)
  assert.deepEqual(v.paths(), ['public_areas'])
  assert.equal(v.calls[0].header.Authorization, undefined)
  assert.equal(v.calls[0].data, undefined)
  await v.read()
  assert.equal(v.serviceAreas.value.id, 37)
  const b = runtime({ appid: 'fixtureB', replies: [ok(directory(19))] })
  await b.read()
  assert.equal(b.serviceAreas.value.id, 19)
  assert.match(b.calls[0].url, /\/fixtureB\/public_areas$/)
  const old = v.serviceAreas.value
  v.replies.push(ok(credential('u1')), ok({ user_no: 'u1' }), ok(directory(19)))
  await v.signIn()
  assert.equal(v.serviceAreas.value, null)
  await v.read()
  await v.chooseServiceArea(old, 37)
  assert.equal(v.serviceAreas.value.id, 19)
  assert.deepEqual(v.paths(), ['public_areas', 'public_areas', 'session', 'me', 'areas'])
  assert.equal(v.calls.at(-1).header.Authorization, 'Bearer fixture-u1')
  await v.signOut()
  v.replies.push(ok(directory(null)))
  await v.read()
  assert.equal(v.serviceAreas.value.id, null)
})

test('01 无入口、唯一、多地无默认、失效回退均不代写，异常响应有别于空态', async () => {
  const v = runtime({ user: 'u1', replies: [
    ok(directory(null, [])), ok(directory(19, open.slice(1))), ok(directory(null)),
    ok({ ...directory(19), previous_unavailable: true, confirm_service_location: true, notice: '请确认服务地点' }),
    ok(directory(505)), ok(directory(19, [open[1], open[1]])), ok({}), ok(directory(37)),
  ] })
  await v.read()
  assert.equal(v.serviceAreas.value.message, '暂无可预约地区')
  await v.read()
  assert.equal(v.serviceAreas.value.canSwitch, false)
  await v.select(19)
  await v.read()
  assert.equal(v.serviceAreas.value.needsSelection, true)
  assert.equal(v.serviceAreas.value.id, null)
  await v.read()
  assert.equal(v.serviceAreas.value.notice, '请确认服务地点')
  assert.ok(v.serviceAreas.value.confirmLocation)
  for (let i = 0; i < 3; ++i) {
    await v.read()
    assert.equal(v.serviceAreas.value, null)
    assert.ok(v.areaError.value)
  }
  await v.read()
  assert.equal(v.areaError.value, '')
  assert.ok(v.calls.every(c => c.method === 'GET' && c.url.endsWith('/fixtureA/areas')))
})

test('01 登录手选仅 PATCH area_id，写入中不连发，旧 GET 迟到不能反盖', async () => {
  const old = Promise.withResolvers(), save = Promise.withResolvers()
  const v = runtime({ user: 'u1', replies: [ok(directory(19)), old.promise, save.promise] })
  await v.read()
  const slow = v.read()
  await new Promise(setImmediate)
  const pending = v.select(37)
  await v.select(19)
  await v.read()
  assert.ok(v.savingArea.value)
  save.resolve(ok(directory(37)))
  await pending
  old.resolve(ok(directory(19)))
  await slow
  assert.equal(v.serviceAreas.value.id, 37)
  assert.deepEqual(v.paths(), ['areas', 'areas', 'area_selection'])
  const { method, header, data } = v.calls[2]
  assert.equal(method, 'POST')
  assert.equal(header['X-HTTP-Method-Override'], 'PATCH')
  assert.equal(header.Authorization, 'Bearer fixture-u1')
  assert.equal(JSON.stringify(data), '{"area_id":37}')
})

test('01 非 GET 过期不重放，422、断网、结果不符后仅重新读原结果', async () => {
  for (const response of [[expired, ok(credential('u1'))],
    [{ statusCode: 422, data: { code: 'area_unavailable' } }], [Error('offline')], [ok(directory(19))]]) {
    const v = runtime({ user: 'u1', replies: [ok(directory(19)), ...response, ok(directory(37))] })
    await v.read()
    await v.select(37)
    assert.equal(v.serviceAreas.value, null)
    assert.ok(v.areaError.value)
    if (response[0] === expired) assert.match(v.areaError.value, /重新选择/)
    await v.read()
    assert.equal(v.serviceAreas.value.id, 37)
    assert.equal(v.paths().filter(p => p === 'area_selection').length, 1)
    assert.equal(v.paths().at(-1), 'areas')
  }
})

test('01 过期 GET 仅恢复本人后重读，续登失败或账号停用不静默降级游客', async () => {
  const good = runtime({ user: 'u1', replies: [expired, ok(credential('u1')), ok(directory(37))] })
  await good.read()
  assert.deepEqual(good.paths(), ['areas', 'session', 'areas'])
  for (const replies of [[expired, { statusCode: 503 }], [{ statusCode: 403, data: { code: 'account_disabled' } }]]) {
    const v = runtime({ user: 'u1', replies })
    await v.read()
    await v.read()
    assert.equal(v.signedIn.value, false)
    assert.ok(v.confirmBrowsing.value && v.areaError.value)
    assert.ok(!v.paths().includes('public_areas'))
    v.replies.push(ok(directory(19)))
    await v.read(true)
    assert.equal(v.paths().at(-1), 'public_areas')
    assert.equal(v.serviceAreas.value.id, 19)
  }
})

test('01 停用使目录和在途结果失效，换号后旧响应不得覆盖另一人的选择', async () => {
  for (const user of ['', 'u1']) {
    const v = runtime({ user, replies: [ok(directory(19)),
      { statusCode: 403, data: { provider: 'wechat', appid: 'fixtureA', status: 'disabled' } }] })
    await v.read()
    await v.read()
    assert.equal(v.configurationStatus.value, 'disabled')
    assert.equal(v.serviceAreas.value, null)
  }
  const delayed = Promise.withResolvers()
  const v = runtime({ user: 'u1', replies: [ok(directory(19)), delayed.promise] })
  await v.read()
  const pending = v.select(37)
  await new Promise(setImmediate)
  await v.signOut()
  v.replies.push(ok(credential('u2')), ok({ user_no: 'u2' }), ok(directory(19)))
  await v.signIn()
  await v.read()
  delayed.resolve(ok(directory(37)))
  await pending
  assert.equal(v.serviceAreas.value.id, 19)
  assert.equal(v.calls.at(-1).header.Authorization, 'Bearer fixture-u2')
})

test('01 游客限流、网络失败、停用后恢复，迟到的旧目录不能恢复旧选择', async () => {
  const old = Promise.withResolvers()
  const v = runtime({ replies: [{ statusCode: 429 }, Error('offline'), ok(directory(19)), old.promise] })
  await v.read()
  assert.match(v.areaError.value, /频繁/)
  await v.read()
  assert.equal(v.serviceAreas.value, null)
  assert.match(v.areaError.value, /无法读取/)
  await v.read()
  await v.select(37)
  const pending = v.read()
  v.pauseApp()
  v.configurationStatus.value = 'ready'
  v.replies.push(ok(directory(null)))
  await v.read()
  old.resolve(ok(directory(19)))
  await pending
  assert.ok(v.serviceAreas.value.needsSelection)
  assert.equal(v.serviceAreas.value.id, null)
  assert.ok(v.paths().every(p => p === 'public_areas'))
})

// 旧版保留有效凭证，但 /me 尚未证明编号。只移动客户端时钟，不伪造已过期的写结果。
async function legacyDirectory(t) {
  t.mock.timers.enable({ apis: ['Date'], now: Date.now() })
  const saved = credential('u1')
  delete saved.user_no
  const v = runtime({ saved, replies: [{ statusCode: 503 }, ok(directory(19))] })
  await assert.rejects(v.readProfile(), { statusCode: 503 })
  await v.read()
  assert.equal(v.serviceAreas.value.id, 19)
  return v
}

test('01 旧编号未知，地区手选前本地过期，续登后不得把旧手选发给新账号', async t => {
  const v = await legacyDirectory(t)
  const stale = v.serviceAreas.value
  t.mock.timers.tick(3600001)
  v.replies.push(ok(credential('u2')), ok(directory(19)))
  await v.select(37)
  assert.equal(v.calls.find(c => c.url.endsWith('/area_selection'))?.header.Authorization, undefined)
  assert.deepEqual(v.paths(), ['me', 'areas', 'session'])
  assert.equal(v.serviceAreas.value, null)
  assert.ok(v.areaError.value && !v.savingArea.value)
  await v.read()
  assert.equal(v.calls.at(-1).header.Authorization, 'Bearer fixture-u2')
  await v.chooseServiceArea(stale, 37)
  assert.equal(v.serviceAreas.value.id, 19)
  v.replies.push(ok(directory(37)))
  await v.select(37)
  assert.equal(v.serviceAreas.value.id, 37)
  assert.deepEqual(v.paths(), ['me', 'areas', 'session', 'areas', 'area_selection'])
})

test('01 其他请求 401 续登后，旧编号未知的目录及弹层不能给新账号写入', async t => {
  const v = await legacyDirectory(t)
  const stale = v.serviceAreas.value
  v.replies.push(expired, ok(credential('u2')), ok({ user_no: 'u2' }), ok(directory(19)))
  await v.readProfile()
  await v.chooseServiceArea(stale, 37)
  assert.deepEqual(v.paths(), ['me', 'areas', 'me', 'session', 'me'])
  assert.equal(v.serviceAreas.value, null)
  assert.ok(v.areaError.value)
  await v.read()
  assert.equal(v.serviceAreas.value.id, 19)
})

test('01 旧编号未知，地区 GET 返回 401 不跨未核实的续登自动重读', async t => {
  const v = await legacyDirectory(t)
  v.replies.push(expired, ok(credential('u2')), ok(directory(19)))
  await v.read()
  assert.deepEqual(v.paths(), ['me', 'areas', 'areas', 'session'])
  assert.equal(v.serviceAreas.value, null)
  assert.ok(v.areaError.value)
  await v.read()
  assert.equal(v.serviceAreas.value.id, 19)
})

test('01 旧编号未知，原手选 401 后不重放，重新读取本人的目录', async t => {
  const v = await legacyDirectory(t)
  v.replies.push(expired, ok(credential('u2')), ok(directory(19)))
  await v.select(37)
  assert.deepEqual(v.paths(), ['me', 'areas', 'area_selection', 'session'])
  assert.equal(v.calls[2].header.Authorization, 'Bearer fixture-u1')
  assert.equal(v.serviceAreas.value, null)
  await v.read()
  assert.equal(v.serviceAreas.value.id, 19)
  assert.equal(v.calls.at(-1).header.Authorization, 'Bearer fixture-u2')
})

test('01 原凭证补齐本人编号，续登同一人仍能完成未发出的手选', async t => {
  const v = await legacyDirectory(t)
  v.replies.push(ok({ user_no: 'u1' }))
  await v.readProfile()
  t.mock.timers.tick(3600001)
  v.replies.push(ok({ ...credential('u1'), token: 'renewed' }), ok(directory(37)))
  await v.select(37)
  assert.deepEqual(v.paths(), ['me', 'areas', 'me', 'session', 'area_selection'])
  assert.equal(v.calls.at(-1).header.Authorization, 'Bearer renewed')
  assert.equal(v.serviceAreas.value.id, 37)
})

const disabledApp = { statusCode: 403, data: { provider: 'wechat', appid: 'fixtureA', status: 'disabled' } }
for (const [label, response] of [
  ['撤下所选地区', ok(directory(19, open.slice(1)))],
  ['停用应用', disabledApp],
  ['仍开放且目录更新', ok(directory(19, open.map(area => ({ ...area, hot: false }))))],
]) {
  test('01 游客刷新中从旧目录手选，新结果仍生效 · ' + label, async () => {
    const pending = Promise.withResolvers()
    const v = runtime({ replies: [ok(directory(19)), pending.promise] })
    await v.read()
    const reloading = v.read()
    await v.select(37)
    assert.equal(v.serviceAreas.value.id, 37)
    pending.resolve(response)
    await reloading
    assert.deepEqual(v.paths(), ['public_areas', 'public_areas'])
    if (response === disabledApp) {
      assert.equal(v.configurationStatus.value, 'disabled')
      assert.equal(v.serviceAreas.value, null)
    } else if (!response.data.can_switch) {
      assert.equal(v.serviceAreas.value.id, 19)
      assert.equal(v.serviceAreas.value.canSwitch, false)
      assert.match(v.serviceAreas.value.notice, /暂停预约/)
      v.replies.push(ok(directory(null)))
      await v.read()
      assert.equal(v.serviceAreas.value.id, null)
    } else {
      assert.equal(v.serviceAreas.value.id, 37)
      assert.equal(v.serviceAreas.value.areas[0].hot, false)
    }
  })
}

test('01 旧凭证不续登仍可用，续登后旧请求的迟到停用不能覆盖新目录', async t => {
  const v = await legacyDirectory(t)
  const late = Promise.withResolvers()
  v.replies.push(late.promise, expired, ok(credential('u2')), ok({ user_no: 'u2' }), ok(directory(19)))
  const saving = v.select(37)
  await new Promise(setImmediate)
  assert.equal(v.calls[2].header.Authorization, 'Bearer fixture-u1')
  await v.readProfile()
  assert.equal(v.serviceAreas.value, null)
  assert.equal(v.savingArea.value, false)
  await v.read()
  late.resolve(disabledApp)
  await saving
  assert.equal(v.configurationStatus.value, 'ready')
  assert.equal(v.serviceAreas.value.id, 19)
  assert.equal(v.areaError.value, '')
  assert.deepEqual(v.paths(), ['me', 'areas', 'area_selection', 'me', 'session', 'me', 'areas'])
})

test('01 当前账号或应用在手选时撤权，目录、在途标记和旧选择一起失效', async () => {
  for (const response of [disabledApp, { statusCode: 403, data: { code: 'account_disabled' } }]) {
    const v = runtime({ user: 'u1', replies: [ok(directory(19)), response] })
    await v.read()
    const stale = v.serviceAreas.value
    await v.select(37)
    await v.chooseServiceArea(stale, 37)
    await v.read()
    assert.equal(v.signedIn.value, false)
    assert.equal(v.serviceAreas.value, null)
    assert.equal(v.savingArea.value, false)
    if (response === disabledApp) assert.equal(v.configurationStatus.value, 'disabled')
    else assert.ok(v.confirmBrowsing.value)
    assert.deepEqual(v.paths(), ['areas', 'area_selection', 'session'])
    assert.equal(v.calls.at(-1).method, 'DELETE')
  }
})

test('01 游客手选再登录，原公共刷新迟到不能停用新会话或改写本人目录', async () => {
  const pending = Promise.withResolvers()
  const v = runtime({ replies: [ok(directory(19)), pending.promise,
    ok(credential('u1')), ok({ user_no: 'u1' }), ok(directory(19))] })
  await v.read()
  const reload = v.read()
  await v.select(37)
  await v.signIn()
  await v.read()
  pending.resolve(disabledApp)
  await reload
  assert.equal(v.configurationStatus.value, 'ready')
  assert.equal(v.serviceAreas.value.id, 19)
  assert.deepEqual(v.paths(), ['public_areas', 'public_areas', 'session', 'me', 'areas'])
})

// 正式院区查询复用应用会话。返回的院区可属于当前服务城市下的区县。
const campus = { id: 3, name: '市立医院西院', address: '新区院前路 3 号', area_id: 65, area_name: '新区' }
const hospitalPage = (items, page = 1, more = false) => ({
  status: items.length ? 'open' : 'empty', items, page, has_more: more,
})

test('02 按地区和医院名查院区，翻页保留查询条件，只取公开字段', async () => {
  const first = Array.from({ length: 20 }, (_, i) => ({ ...campus, id: i + 10 }))
  const v = runtime({ user: 'u1', replies: [
    ok(hospitalPage(first, 1, true)), ok(hospitalPage([{ ...campus, note: '内部备注' }], 2)),
  ] })
  const query = { areaId: 19, keyword: '  市立医院  ' }
  const a = await v.hospitals(query)
  assert.equal(a.hasMore, true)
  assert.equal(a.items.length, 20)
  const b = await v.hospitals({ ...query, page: 2 })
  assert.equal(b.hasMore, false)
  assert.equal(b.areaId, 19)
  assert.equal(b.keyword, '市立医院')
  assert.equal(b.page, 2)
  assert.equal(b.status, 'open')
  assert.deepEqual({ ...b.items[0] }, { id: 3, name: campus.name, address: campus.address, areaId: 65, areaName: '新区' })
  assert.deepEqual(v.paths(), ['hospitals', 'hospitals'])
  for (const [i, call] of v.calls.entries()) {
    assert.equal(call.method, 'GET')
    assert.equal(call.header.Authorization, 'Bearer fixture-u1')
    assert.deepEqual({ ...call.data }, { area_id: 19, q: '市立医院', page: i + 1 })
  }
})

test('02 总开关关闭、搜索无结果、撤回地区、限流和断网分别处理', async () => {
  const v = runtime({ user: 'u1', replies: [
    ok({ status: 'closed', items: [], has_more: false, message: '医院列表暂未开启，请联系客服核实' }),
    ok(hospitalPage([])), { statusCode: 422, data: { code: 'area_unavailable' } },
    { statusCode: 429 }, Error('offline'), ok(hospitalPage([campus])),
  ] })
  const read = () => v.hospitals({ areaId: 19 })
  const closed = await read()
  assert.equal(closed.status, 'closed')
  assert.match(closed.message, /客服/)
  const empty = await read()
  assert.equal(empty.status, 'empty')
  assert.match(empty.message, /手动填写/)
  await assert.rejects(read(), e => e.statusCode === 422 && e.code === 'area_unavailable')
  await assert.rejects(read(), e => e.statusCode === 429)
  await assert.rejects(read(), /网络连接失败/)
  assert.equal((await read()).items[0].id, 3)
})

test('02 游客不请求院区，过期只重读本人，退出后迟到响应失效', async () => {
  const query = { areaId: 19 }
  const guest = runtime()
  await assert.rejects(guest.hospitals(query), /登录/)
  assert.equal(guest.calls.length, 0)
  const good = runtime({ user: 'u1', replies: [expired, ok(credential('u1')), ok(hospitalPage([campus]))] })
  assert.equal((await good.hospitals(query)).items.length, 1)
  assert.deepEqual(good.paths(), ['hospitals', 'session', 'hospitals'])
  const changed = runtime({ user: 'u1', replies: [expired, ok(credential('u2'))] })
  await assert.rejects(changed.hospitals(query))
  assert.equal(changed.paths().filter(x => x === 'hospitals').length, 1)
  const pending = Promise.withResolvers()
  const late = runtime({ user: 'u1', replies: [pending.promise] })
  const result = late.hospitals(query)
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(late.paths(), ['hospitals'])
  await late.signOut()
  pending.resolve(ok(hospitalPage([campus])))
  await assert.rejects(result, /退出/)
})

test('02 错页、混乱的开关和重复或不完整的院区不能当作可选列表', async () => {
  const bad = runtime({ user: 'u1' })
  for (const params of [{ areaId: 0 }, { areaId: '19' }, { areaId: 19, page: 0 }, { areaId: 19, page: 1000001 }]) {
    await assert.rejects(bad.hospitals(params))
  }
  assert.equal(bad.calls.length, 0)
  for (const data of [
    null, hospitalPage([campus], 2), hospitalPage([campus, campus]), hospitalPage([{ ...campus, address: '' }]),
    { ...hospitalPage([campus]), status: 'closed' }, { ...hospitalPage([]), has_more: true },
    { ...hospitalPage([]), status: 'open' }, { ...hospitalPage([campus]), has_more: 'true' },
  ]) {
    bad.replies.push(ok(data))
    await assert.rejects(bad.hospitals({ areaId: 19 }), /院区信息/)
  }
})
