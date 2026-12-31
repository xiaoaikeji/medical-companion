import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'

// Exercise the project HTTP and session code with a local WeChat transport.
function evaluate(path, context, names) {
  const source = readFileSync(new URL('../' + path, import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
  return runInNewContext(source + '\n;({' + names + '})', context)
}
const ref = value => ({ value })
const credential = no => ({ token: 'fake-' + no, expires_at: new Date(Date.now() + 3600000).toISOString(), user_no: no })
const ok = data => ({ statusCode: 200, data })
const expired = { statusCode: 401, data: { code: 'session_expired' } }
const item = { id: 15, category_id: 2, name: '半日陪诊', price_cents: 29800, original_price_cents: 32800,
  duration_minutes: 240, advance_minutes: 120, location_type: 'hospital', intro: '协助办理手续',
  tags: null, recommend: true, on_homepage: false }
const page = { area_id: 7, category_id: null, page: 1, max_days: 7, has_more: false,
  categories: [{ id: 2, name: '就医陪诊', on_homepage: true }], items: [item] }
const detail = { area_id: 7, max_days: 7, item: { ...item, steps: '会合', requires_presence: true,
  included: '陪同就诊', excluded: '检查费用', notice: '请带就诊材料', fee_notice: '挂号费等直接付给收费方',
  overtime: { unit_minutes: 60, unit_cents: 5000 } } }

function runtime(replies, user = null) {
  const calls = [], app = ref('fixtureA'), configurationStatus = ref('ready')
  const serviceAreas = ref({ id: 7 }), confirmBrowsing = ref(false), savingArea = ref(false)
  const pauseApp = () => { configurationStatus.value = 'disabled' }
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => user && credential(user), setStorageSync() {}, removeStorageSync() {}, showToast() {},
    login: async () => ({ code: 'fixture' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      const response = replies.shift()
      if (!response || response instanceof Error) throw Error('offline')
      return response
    },
  }
  const api = evaluate('config/api.js', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://services.invalid' } } },
    'API_ORIGIN, buildApiUrl')
  const http = evaluate('request/http.js', { ...api, uni }, 'wechatAppId, requestApp')
  const common = { ...api, ...http, uni, ref, configurationStatus, pauseApp, onAppDisabled() {} }
  const auth = evaluate('store/session.js', { ...common, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, sessionEndReason, requestForUser, signOut')
  const services = evaluate('request/services.js', { ...common, ...auth, serviceAreas, confirmBrowsing, savingArea },
    'readServices, readService')
  return { ...services, ...auth, calls, app, configurationStatus, serviceAreas, savingArea, confirmBrowsing }
}
const list = v => v.readServices({ areaId: 7 })
const show = v => v.readService({ areaId: 7, id: 15 })

test('三种外观共用目录首笔的四个固定入口，已关闭时不回退，活动链接不能注入', async () => {
  const config = { ...page, home_shortcuts: { care: 2, family: 2, agency: 43, half_day_service_id: 15, another: 2 },
    home_promo: { service_id: 15, line_one: '门诊就医', line_two: '陪同办理', button: '查看', url: 'ignored' } }
  const value = await list(runtime([ok(config)]))
  assert.deepEqual(JSON.parse(JSON.stringify(value.home)), {
    banner: { serviceId: 15, lines: ['门诊就医', '陪同办理'], button: '查看' },
    shortcuts: [{ icon: 'clock', target: 15 }, { icon: 'care', target: 2 }, { icon: 'family', target: 2 }],
  })
  const hidden = await list(runtime([ok({ ...page, home_shortcuts: {}, service_shortcuts: { family: 2 } })]))
  assert.equal(hidden.home.shortcuts.length, 0)
  const second = await runtime([ok({ ...config, page: 2 })]).readServices({ areaId: 7, page: 2 })
  assert.equal(second.home, null)
  const filtered = await runtime([ok({ ...config, category_id: 2 })]).readServices({ areaId: 7, categoryId: 2 })
  assert.equal(filtered.home, null)
})

test('B 只接首笔明确的两行、半天项目和真实一级分类，不从 A、名称或时长推导', async () => {
  const title = { service_id: 98, line_one: '从取号到就诊取药，', line_two: '小艾陪您一路走！', url: 'unused', button: 'unused' }
  const options = { care: 2, agency: 9, half_day_service_id: 15, family: 2, advisor: 9 }
  const value = { ...page, categories: [...page.categories, { id: 9, name: '同名', on_homepage: false }],
    second_banner: title, second_shortcuts: options }
  const read = async changes => {
    const data = { ...value, ...changes }
    return runtime([ok(data)]).readServices({ areaId: 7, categoryId: data.category_id, page: data.page })
  }
  const first = await read({})
  assert.deepEqual(JSON.parse(JSON.stringify(first.secondBanner)), { serviceId: 98, lines: [title.line_one, title.line_two] })
  assert.deepEqual(JSON.parse(JSON.stringify(first.secondShortcuts)), [
    { icon: 'clock', target: 15 }, { icon: 'agency', target: 9 }, { icon: 'care', target: 2 },
  ])
  assert.equal(first.banner, null)
  assert.equal(first.shortcuts.length, 0)
  for (const change of [{ page: 2 }, { category_id: 2 }, { second_banner: undefined, second_shortcuts: undefined,
    service_banner: { ...title, button: '查看' }, service_shortcuts: options },
    { second_banner: { ...title, line_two: '字'.repeat(10) }, second_shortcuts: { half_day_service_id: '15', care: 7, agency: '2' } }]) {
    const v = await read(change)
    assert.equal(v.secondBanner, null)
    assert.equal(v.secondShortcuts.length, 0)
  }
  assert.deepEqual(Array.from((await read({ second_shortcuts: { care: 2 } })).secondShortcuts, row => row.icon), ['care'])
})

test('快捷入口按固定图标顺序读取有效一级分类，拒绝无关键、伪目标和非首页响应', async () => {
  const read = async (value, extra = {}) => {
    const categories = [ ...page.categories, { id: 4, name: '同名', on_homepage: false }, { id: 9, name: '同名', on_homepage: false } ]
    const v = runtime([ok({ ...page, ...extra, categories, service_shortcuts: value })])
    const result = await v.readServices({ areaId: 7, page: extra.page, categoryId: extra.category_id })
    assert.equal(result.items.length, 1)
    return Array.from(result.shortcuts, item => [item.icon, item.category])
  }
  for (const value of [null, undefined, {}, [], 'invalid', { advisor: 4, training: 2, agency: 99, family: '2', care: [2] }]) {
    assert.deepEqual(await read(value), [])
  }
  const mapping = { family: 4, agency: 9, care: 2, url: '/other', image_url: 'unused' }
  assert.deepEqual(await read(mapping), [['care', 2], ['agency', 9], ['family', 4]])
  assert.deepEqual(await read(mapping, { page: 2 }), [])
  assert.deepEqual(await read(mapping, { category_id: 2 }), [])
})

test('横幅仅认无分类首笔的完整数据，旧响应、非法目标和文案不阻断目录', async () => {
  const banner = { service_id: 21, line_one: '第一行', line_two: '第二行', button: '查看项目' }
  const read = async (value, extra = {}) => {
    const v = runtime([ok({ ...page, ...extra, service_banner: value })])
    const result = await v.readServices({ areaId: 7, page: extra.page, categoryId: extra.category_id })
    assert.equal(result.items[0].id, item.id)
    return result.banner
  }
  for (const row of [null, undefined, {}, { ...banner, service_id: 0 }, { ...banner, service_id: '21' },
    { ...banner, line_one: ' ' }, { ...banner, button: ' 查看' }, { ...banner, line_two: '坏\n行' }, { ...banner, button: '长'.repeat(13) }]) {
    assert.equal(await read(row), null)
  }
  assert.equal(await read(banner, { page: 2 }), null)
  assert.equal(await read(banner, { category_id: 2 }), null)
  const promo = await read({ ...banner, url: '/other', image_url: 'unused' })
  assert.deepEqual(JSON.parse(JSON.stringify(promo)), { serviceId: 21, lines: ['第一行', '第二行'], button: '查看项目' })
})

test('封面仅可来自当前应用、项目和地区的受控接口，缺失和不安全地址不影响目录', async () => {
  const key = 'a'.repeat(64)
  const url = 'https://services.invalid/api/apps/wechat/fixtureA/services/15/cover/' + key + '?area_id=7'
  for (const cover_url of [url, undefined, null, 12, '', 'https://other.invalid/secret', '/admins/services/15/image',
    url.replace('fixtureA', 'other'), url.replace('/15/', '/16/'), url.replace('area_id=7', 'area_id=8'),
    url.replace(key, '../private'), url.replace(key, key + 'a'), url + '&next=elsewhere', url.replace('https:', 'http:')]) {
    const v = runtime([ok({ ...page, items: [{ ...item, cover_url }] }), ok({ ...detail, item: { ...detail.item, cover_url } })])
    const expected = cover_url === url ? url : null
    assert.equal((await list(v)).items[0].coverUrl, expected)
    assert.equal((await show(v)).item.coverUrl, expected)
  }
})

test('目录和详情只发本次查询，保留整数分、分钟及公开费用边界', async () => {
  const v = runtime([ok({ ...page, category_id: 2, page: 2 }), ok(detail), ok({ ...page, items: [], max_days: null })])
  const result = await v.readServices({ areaId: 7, categoryId: 2, page: 2 })
  assert.equal(v.calls[0].url, 'https://services.invalid/api/apps/wechat/fixtureA/services')
  assert.deepEqual({ ...v.calls[0].data }, { page: 2, category_id: 2, area_id: 7 })
  const row = (await show(v)).item
  assert.equal(row.priceCents, result.items[0].priceCents)
  assert.equal(result.categories[0].onHomepage, true)
  assert.equal(row.onHomepage, false)
  assert.deepEqual([row.priceCents, row.originalPriceCents, row.durationMinutes, row.advanceMinutes], [29800, 32800, 240, 120])
  assert.deepEqual({ ...row.overtime }, { unitMinutes: 60, unitCents: 5000 })
  assert.equal(row.excluded, '检查费用')
  assert.equal(v.calls[1].url, v.calls[0].url + '/15')
  assert.deepEqual({ ...v.calls[1].data }, { area_id: 7 })
  const empty = await list(v)
  assert.equal(empty.items.length, 0)
  assert.equal(empty.maxDays, null)
  assert(v.calls.every(c => c.method === 'GET' && !c.header.Authorization))
})

test('过期仅恢复原账号后重读，切号、续登失败或退出均不转游客', async () => {
  const v = runtime([expired, ok(credential('A')), ok(page)], 'A')
  await list(v)
  assert.deepEqual(v.calls.map(c => c.method), ['GET', 'POST', 'GET'])
  assert.equal(v.calls[2].header.Authorization, 'Bearer fake-A')
  for (const renewal of [ok(credential('B')), new Error('offline')]) {
    const other = runtime([expired, renewal, ok(page)], 'A')
    await assert.rejects(list(other))
    assert.equal(other.calls.filter(c => c.method === 'GET').length, 1)
  }
  const quit = runtime([ok(detail)], 'A')
  const old = show(quit)
  await quit.signOut()
  await assert.rejects(old)
})

test('切地区、切应用或浏览状态变化后不接收旧结果，也不让旧失败暂停新应用', async () => {
  for (const change of [v => { v.serviceAreas.value = { id: 8 } }, v => { v.serviceAreas.value = { id: 7 } },
    v => { v.app.value = 'fixtureB' }, v => { v.signedIn.value = true }, v => { v.savingArea.value = true }]) {
    const v = runtime([ok(detail)])
    const old = show(v)
    change(v)
    await assert.rejects(old, { code: 'service_context_changed' })
  }
  const disabled = { statusCode: 403, data: { status: 'disabled', provider: 'wechat', appid: 'fixtureA' } }
  const v = runtime([disabled])
  const old = list(v)
  v.app.value = 'fixtureB'
  await assert.rejects(old, { code: 'service_context_changed' })
  assert.equal(v.configurationStatus.value, 'ready')
  const paused = runtime([disabled])
  await assert.rejects(list(paused), { appDisabled: true })
  assert.equal(paused.configurationStatus.value, 'disabled')
  await assert.rejects(show(paused))
  assert.equal(paused.calls.length, 1)
})

test('非法输入和未确认地区不发请求', async () => {
  const v = runtime([])
  for (const arg of [{ areaId: 8 }, { areaId: 7, categoryId: 0 }, { areaId: 7, page: 0 }, { areaId: 7, page: 1000001 }]) {
    await assert.rejects(v.readServices(arg))
  }
  await assert.rejects(v.readService({ areaId: 7, id: '15?user=1' }))
  v.confirmBrowsing.value = true
  await assert.rejects(list(v))
  assert.equal(v.calls.length, 0)
})

test('拒绝串页、重复项目、错误编号、币值及畸形字段，未知字段不透传', async () => {
  for (const change of [{ area_id: 8 }, { page: 2 }, { category_id: 2 }, { max_days: 0 }, { has_more: true },
    { items: [item, item] }, { categories: [] }, { items: [{ ...item, price_cents: 0.1 }] }, { items: [null] }]) {
    await assert.rejects(list(runtime([ok({ ...page, ...change })])), /未获确认/)
  }
  for (const change of [{ id: 16 }, { notice: {} }, { requires_presence: 1 }, { overtime: { unit_minutes: 30 } }]) {
    await assert.rejects(show(runtime([ok({ ...detail, item: { ...detail.item, ...change } })])), /未获确认/)
  }
  const v = runtime([ok({ ...detail, item: { ...detail.item, overtime: null, note: 'private', rules: {} } })])
  const { item: result } = await show(v)
  assert.equal(result.overtime, null)
  assert.equal('note' in result || 'rules' in result, false)
})

test('空目录与停售、地区失效、限流、网络异常严格分开', async () => {
  for (const [statusCode, code] of [[404, 'service_unavailable'], [422, 'area_unavailable'], [429, 'rate_limited']]) {
    const v = runtime([{ statusCode, data: { code } }])
    await assert.rejects(show(v), { code, statusCode })
    assert.equal(v.calls.length, 1)
  }
  await assert.rejects(list(runtime([new Error('offline')])), /网络连接失败/)
  await assert.rejects(list(runtime([{ statusCode: 204 }])), /尚未确认/)
})

test('列表与详情共同保留安全非负整数 version，兼容旧响应缺失且不透传 lock_version', async () => {
  for (const version of [0, 1, Number.MAX_SAFE_INTEGER]) {
    const v = runtime([
      ok({ ...page, items: [{ ...item, version, lock_version: version }] }),
      ok({ ...detail, item: { ...detail.item, version, lock_version: version } }),
    ])
    const listed = (await list(v)).items[0]
    const shown = (await show(v)).item
    assert.equal('version' in listed, true)
    assert.equal('version' in shown, true)
    assert.equal(listed.version, version)
    assert.equal(shown.version, version)
    assert.equal('lock_version' in listed || 'lockVersion' in listed, false)
    assert.equal('lock_version' in shown || 'lockVersion' in shown, false)
  }

  const updated = runtime([
    ok({ ...page, items: [{ ...item, price_cents: 29800, version: 0 }] }),
    ok({ ...detail, item: { ...detail.item, price_cents: 29800, version: 0 } }),
    ok({ ...page, items: [{ ...item, price_cents: 29801, version: 1 }] }),
    ok({ ...detail, item: { ...detail.item, price_cents: 29801, version: 1 } }),
  ])
  const beforeList = (await list(updated)).items[0]
  const beforeShow = (await show(updated)).item
  const afterList = (await list(updated)).items[0]
  const afterShow = (await show(updated)).item
  assert.deepEqual([beforeList.priceCents, beforeList.version], [29800, 0])
  assert.deepEqual([beforeShow.priceCents, beforeShow.version], [29800, 0])
  assert.deepEqual([afterList.priceCents, afterList.version], [29801, 1])
  assert.deepEqual([afterShow.priceCents, afterShow.version], [29801, 1])

  const legacy = runtime([
    ok({ ...page, items: [{ ...item, lock_version: 2 }] }),
    ok({ ...detail, item: { ...detail.item, lock_version: 2 } }),
  ])
  const legacyList = (await list(legacy)).items[0]
  const legacyShow = (await show(legacy)).item
  assert.equal('version' in legacyList, false)
  assert.equal(legacyList.version, undefined)
  assert.equal('version' in legacyShow, false)
  assert.equal(legacyShow.version, undefined)
  assert.equal('lock_version' in legacyList || 'lockVersion' in legacyList, false)
  assert.equal('lock_version' in legacyShow || 'lockVersion' in legacyShow, false)
})

test('列表与详情出现非法 version 字段值时均按未获确认拒绝', async () => {
  const invalidValues = [
    undefined, null, '', '0', '1', true, false, -1, -100, -0, 0.1, 1.5,
    NaN, Infinity, -Infinity, Number.MAX_SAFE_INTEGER + 1, Number.MIN_SAFE_INTEGER, {}, [], [0],
  ]
  for (const version of invalidValues) {
    await assert.rejects(list(runtime([ok({ ...page, items: [{ ...item, version }] })])), /未获确认/)
    await assert.rejects(show(runtime([ok({ ...detail, item: { ...detail.item, version } })])), /未获确认/)
  }
  const secondInvalid = { ...item, id: 16, version: null }
  await assert.rejects(list(runtime([ok({ ...page, items: [{ ...item, version: 0 }, secondInvalid] })])), /未获确认/)
})
