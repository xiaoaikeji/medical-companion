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
function runtime({ appid = 'fixtureA', user = '', replies = [] } = {}) {
  const calls = [], disabled = [], configurationStatus = ref('ready')
  const pauseApp = () => { configurationStatus.value = 'disabled'; disabled.forEach(fn => fn()) }
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: appid } }),
    getStorageSync: () => user && credential(user), setStorageSync() {}, removeStorageSync() {}, showToast() {},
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
  }, 'signedIn, sessionEndReason, requestForUser, signOut, signIn')
  const transport = evaluate('request/areas.js', { ...http, ...auth }, 'readServiceAreas, saveServiceArea')
  const store = evaluate('store/areas.js', { ...common, ...auth, ...transport },
    'serviceAreas, areaError, savingArea, confirmBrowsing, refreshServiceAreas, chooseServiceArea')
  return { ...store, ...auth, calls, replies, pauseApp, configurationStatus,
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
