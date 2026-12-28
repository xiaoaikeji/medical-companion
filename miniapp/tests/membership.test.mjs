import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'

function evaluate(path, context, names) {
  const source = readFileSync(new URL('../' + path + '.js', import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
  return runInNewContext(source + '\n;({' + names + '})', context)
}

const ref = value => ({ value })
const plain = value => JSON.parse(JSON.stringify(value))
const credential = user_no => ({ token: 'test-' + user_no, expires_at: new Date(Date.now() + 3600000).toISOString(), user_no })
const ok = data => ({ statusCode: 200, data })
const expired = { statusCode: 401, data: { code: 'session_expired' } }

const offer = {
  target: 'silver', title: '银卡', plan: 'silver-v1', mode: 'difference',
  price: 500, credit: 0, due: 500, revision: '3-0',
}
const basicPayload = {
  level: { code: 'basic', name: '普通会员' },
  source: 'basic',
  progress: { amount: 0, count: 0 },
  basis: 'count',
  next_level: { code: 'silver', name: '银卡', count: 3 },
  remaining: 3,
  offers: [offer],
}
const topPayload = {
  level: { code: 'silver', name: '银卡', description: '专属权益', minimum: 2000, discount: 200, services: ['1'] },
  source: 'paid',
  progress: { amount: 3600, count: 5 },
  basis: 'amount',
  next_level: null,
  remaining: null,
  offers: [],
}

function delayed(reply) {
  let sent, release
  const started = new Promise(resolve => { sent = resolve })
  const response = new Promise(resolve => { release = () => resolve(reply) })
  return {
    started,
    release,
    handler: () => {
      sent()
      return response
    },
  }
}

function runtime(replies, saved = credential('a'), pageApp = 'testA', { demo } = {}) {
  const app = ref('testA'), configurationStatus = ref('ready'), calls = [], writes = []
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => saved, setStorageSync: (_, data) => writes.push(data), removeStorageSync() {}, showToast() {},
    login: async () => ({ code: 'test' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!replies.length) throw Error('offline')
      const next = replies.shift()
      const response = typeof next === 'function' ? await next(options) : await next
      if (response instanceof Error) throw response
      return response
    },
  }
  const api = evaluate('config/api', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://membership.invalid' } } },
    'API_ORIGIN, buildApiUrl')
  const http = evaluate('request/http', { ...api, uni }, 'wechatAppId, requestApp')
  const common = { ...api, ...http, uni, ref, configurationStatus, onAppDisabled() {},
    pauseApp: () => { configurationStatus.value = 'disabled' } }
  const auth = evaluate('store/session', { ...common, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, profile, isSessionAppCurrent, requestForUser, signOut, readProfile, unverifiedRenewals, demoMode')
  app.value = pageApp
  const membershipContext = demo === undefined ? { ...common, ...auth } : { ...common, ...auth, demoMode: demo }
  const membership = evaluate('request/membership', membershipContext, 'readMembership, readMembershipQuote')
  return { ...auth, ...membership, app, configurationStatus, calls, writes }
}

test('仅以当前登录会话只读会员信息，不传账号或筛选参数，白名单投影并保持原字段名且不存储', async () => {
  const richBasic = {
    ...basicPayload,
    user_no: 'secret',
    extra: 'ignored',
    level: { ...basicPayload.level, description: '忽略', minimum: 100, discount: 50, services: ['1'] },
    progress: { ...basicPayload.progress, extra: 1 },
    next_level: { ...basicPayload.next_level, amount: 9999, description: '忽略' },
    offers: [{ ...offer, discount: 100, internal_id: 9 }],
  }
  const v = runtime([ok(richBasic), ok({ ...topPayload, extra: 'ignored' })])
  const first = await v.readMembership({ user_no: 'b', basis: 'amount' })
  assert.equal(v.calls.length, 1)
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://membership.invalid/api/apps/wechat/testA/membership')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.equal(v.writes.length, 0)
  assert.deepEqual(plain(first), basicPayload)

  const second = await v.readMembership()
  assert.deepEqual(plain(second), {
    level: { code: 'silver', name: '银卡' },
    source: 'paid',
    progress: { amount: 3600, count: 5 },
    basis: 'amount',
    next_level: null,
    remaining: null,
    offers: [],
  })
  assert.equal(v.writes.length, 0)
})

test('支持全部合法枚举、amount 门槛、remaining 为 0、due 为 0、full 报价及安全整数与编号边界', async () => {
  const maxCode = 'A_b-9.'.repeat(16) + 'abcd'
  assert.equal(maxCode.length, 100)
  for (const source of ['basic', 'auto', 'gift', 'paid', 'manual']) {
    const payload = {
      level: { code: 'a', name: '初始' },
      source,
      progress: { amount: Number.MAX_SAFE_INTEGER, count: 0 },
      basis: 'amount',
      next_level: { code: maxCode, name: '黑卡', amount: Number.MAX_SAFE_INTEGER },
      remaining: 0,
      offers: [
        { target: 'gold_1.0', title: '金卡', plan: 'p-1', mode: 'difference', price: 500, credit: 500, due: 0, revision: 'rev-a' },
        { target: maxCode, title: '黑卡', plan: maxCode, mode: 'full', price: Number.MAX_SAFE_INTEGER, credit: 0, due: Number.MAX_SAFE_INTEGER, revision: ' 12-9 ' },
      ],
    }
    const v = runtime([ok(payload)])
    const result = await v.readMembership()
    assert.deepEqual(plain(result), payload)
    assert.equal(v.writes.length, 0)
  }
})

test('拒绝畸形结构、非法枚举、门槛不匹配、剩余要求与下一级不匹配、非法报价及非 200 响应', async () => {
  const longCode = 'a'.repeat(101)
  const malformedPayloads = [
    null,
    [],
    'invalid',
    { ...basicPayload, level: null },
    { ...basicPayload, level: [] },
    { ...basicPayload, level: { code: '', name: '普通会员' } },
    { ...basicPayload, level: { code: longCode, name: '普通会员' } },
    { ...basicPayload, level: { code: 'bad/code', name: '普通会员' } },
    { ...basicPayload, level: { code: '普通', name: '普通会员' } },
    { ...basicPayload, level: { code: 'basic', name: '   ' } },
    { ...basicPayload, source: 'vip' },
    { ...basicPayload, source: 'BASIC' },
    { ...basicPayload, source: null },
    { ...basicPayload, progress: null },
    { ...basicPayload, progress: [] },
    { ...basicPayload, progress: { amount: -1, count: 0 } },
    { ...basicPayload, progress: { amount: -0, count: 0 } },
    { ...basicPayload, progress: { amount: 1.5, count: 0 } },
    { ...basicPayload, progress: { amount: '0', count: 0 } },
    { ...basicPayload, progress: { amount: Number.MAX_SAFE_INTEGER + 1, count: 0 } },
    { ...basicPayload, progress: { amount: 0, count: -1 } },
    { ...basicPayload, basis: 'points' },
    { ...basicPayload, basis: null },
    { ...basicPayload, next_level: undefined },
    { ...basicPayload, next_level: [] },
    { ...basicPayload, next_level: { code: 'silver', name: '银卡', amount: 300 } },
    { ...basicPayload, basis: 'amount', next_level: { code: 'silver', name: '银卡', count: 3 } },
    { ...basicPayload, next_level: { code: 'silver', name: '银卡', count: 0 } },
    { ...basicPayload, next_level: { code: 'silver', name: '银卡', count: -1 } },
    { ...basicPayload, next_level: { code: 'silver', name: '银卡', count: 1.5 } },
    { ...basicPayload, next_level: { code: 'silver', name: '银卡', count: Number.MAX_SAFE_INTEGER + 1 } },
    { ...basicPayload, next_level: { code: 'bad code', name: '银卡', count: 3 } },
    { ...basicPayload, next_level: { code: 'silver', name: '', count: 3 } },
    { ...basicPayload, next_level: null, remaining: 0 },
    { ...basicPayload, next_level: null, remaining: undefined },
    { ...basicPayload, remaining: null },
    { ...basicPayload, remaining: undefined },
    { ...basicPayload, remaining: -1 },
    { ...basicPayload, remaining: -0 },
    { ...basicPayload, remaining: 0.5 },
    { ...basicPayload, remaining: '3' },
    { ...basicPayload, remaining: Number.MAX_SAFE_INTEGER + 1 },
    { ...basicPayload, offers: null },
    { ...basicPayload, offers: {} },
    { ...basicPayload, offers: [null] },
    { ...basicPayload, offers: Array(1) },
    { ...basicPayload, offers: [[]] },
    { ...basicPayload, offers: [offer, { ...offer, plan: 'silver-v2' }] },
    { ...basicPayload, offers: [{ ...offer, target: '' }] },
    { ...basicPayload, offers: [{ ...offer, target: longCode }] },
    { ...basicPayload, offers: [{ ...offer, title: '  ' }] },
    { ...basicPayload, offers: [{ ...offer, plan: 'bad/plan' }] },
    { ...basicPayload, offers: [{ ...offer, mode: 'discount' }] },
    { ...basicPayload, offers: [{ ...offer, price: 0, credit: 0, due: 0 }] },
    { ...basicPayload, offers: [{ ...offer, price: -100, credit: 0, due: -100 }] },
    { ...basicPayload, offers: [{ ...offer, price: 10.5, credit: 0, due: 10.5 }] },
    { ...basicPayload, offers: [{ ...offer, price: Number.MAX_SAFE_INTEGER + 1, credit: 0, due: Number.MAX_SAFE_INTEGER + 1 }] },
    { ...basicPayload, offers: [{ ...offer, credit: -1, due: 501 }] },
    { ...basicPayload, offers: [{ ...offer, credit: -0 }] },
    { ...basicPayload, offers: [{ ...offer, credit: 501, due: -1 }] },
    { ...basicPayload, offers: [{ ...offer, mode: 'full', credit: 100, due: 400 }] },
    { ...basicPayload, offers: [{ ...offer, credit: 100, due: 401 }] },
    { ...basicPayload, offers: [{ ...offer, due: -0, credit: 500 }] },
    { ...basicPayload, offers: [{ ...offer, due: '500' }] },
    { ...basicPayload, offers: [{ ...offer, revision: '' }] },
    { ...basicPayload, offers: [{ ...offer, revision: '   ' }] },
    { ...basicPayload, offers: [{ ...offer, revision: 3 }] },
    { ...basicPayload, offers: [{ ...offer, revision: null }] },
  ]
  for (const data of malformedPayloads) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readMembership(), /会员信息未获确认/)
    assert.equal(v.writes.length, 0)
  }

  for (const statusCode of [204, 403, 404, 500]) {
    const v = runtime([{ statusCode, data: basicPayload }])
    await assert.rejects(v.readMembership())
    assert.equal(v.writes.length, 0)
  }
  await assert.rejects(runtime([new Error('offline')]).readMembership())
})

test('拦截游客、预览模式、应用停用及切应用，不发网络请求', async () => {
  const guest = runtime([ok(basicPayload)], null)
  await assert.rejects(guest.readMembership(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok(basicPayload)], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readMembership(), /预览/)
  assert.equal(preview.calls.length, 0)

  for (const status of ['disabled', 'loading', 'error']) {
    const paused = runtime([ok(basicPayload)])
    paused.configurationStatus.value = status
    await assert.rejects(paused.readMembership(), /应用状态已变化/)
    assert.equal(paused.calls.length, 0)
  }

  const switched = runtime([ok(basicPayload)], credential('a'), 'testB')
  await assert.rejects(switched.readMembership(), /应用已切换/)
  assert.equal(switched.calls.length, 0)
})

test('会话过期仅允许同号续期重读，拒绝跨号、身份不明和失败的续期', async () => {
  const renewed = runtime([expired, ok(credential('a')), ok(basicPayload)], credential('a'))
  const result = await renewed.readMembership()
  assert.deepEqual(plain(result), basicPayload)
  assert.deepEqual(renewed.calls.map(c => c.method), ['GET', 'POST', 'GET'])
  assert.equal(renewed.calls[2].header.Authorization, 'Bearer test-a')

  const unidentified = { token: 'test-anon', expires_at: new Date(Date.now() + 3600000).toISOString() }
  for (const reply of [ok(credential('b')), ok(unidentified), new Error('offline')]) {
    const v = runtime([expired, reply, ok(basicPayload)], credential('a'))
    await assert.rejects(v.readMembership())
    assert.equal(v.calls.filter(c => c.method === 'GET').length, 1)
  }
})

test('拦截在途切应用、停用、退出登录及换号的迟到结果，允许同号并发载入资料', async () => {
  const appSwitch = delayed(ok(basicPayload))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readMembership()
  await appSwitch.started
  assert.equal(vApp.calls.length, 1)
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const disabled = delayed(ok(basicPayload))
  const vDisabled = runtime([disabled.handler])
  const pendingDisabled = vDisabled.readMembership()
  await disabled.started
  assert.equal(vDisabled.calls.length, 1)
  vDisabled.configurationStatus.value = 'disabled'
  disabled.release()
  await assert.rejects(pendingDisabled)
  assert.equal(vDisabled.writes.length, 0)

  const signedOut = delayed(ok(basicPayload))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readMembership()
  await signedOut.started
  await vOut.signOut()
  // 退出会记录待注销凭据。迟到的会员结果不能再写入任何数据。
  const beforeReply = plain(vOut.writes)
  assert.deepEqual(beforeReply, [{ revocations: ['test-a'] }])
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)

  for (const nextProfile of [{ user_no: 'b' }, null]) {
    const accountSwitch = delayed(ok(basicPayload))
    const vSwitch = runtime([accountSwitch.handler])
    vSwitch.profile.value = { user_no: 'a' }
    const pendingSwitch = vSwitch.readMembership()
    await accountSwitch.started
    assert.equal(vSwitch.calls.length, 1)
    vSwitch.profile.value = nextProfile
    accountSwitch.release()
    await assert.rejects(pendingSwitch, /账号已切换/)
    assert.equal(vSwitch.writes.length, 0)
  }

  const profileLoaded = delayed(ok(basicPayload))
  const vSame = runtime([profileLoaded.handler])
  vSame.profile.value = null
  const pendingSame = vSame.readMembership()
  await profileLoaded.started
  vSame.profile.value = { user_no: 'a' }
  profileLoaded.release()
  assert.deepEqual(plain(await pendingSame), basicPayload)
  assert.equal(vSame.writes.length, 0)
})

test('只读升级报价仅传目标等级，原样返回限时凭据并允许零差额且不自动提交或存储', async () => {
  const zeroOffer = { ...offer, credit: 500, due: 0 }
  const v = runtime([
    ok({ offer: { ...offer, discount: 100 }, confirmation: 'tok:v1+a/b==', user_no: 'secret' }),
    ok({ offer: zeroOffer, confirmation: ' zero-due/1 ' }),
  ])
  const first = await v.readMembershipQuote('silver', { user_no: 'b' })
  assert.equal(v.calls.length, 1)
  assert.equal(v.calls[0].method, 'GET')
  assert.equal(v.calls[0].url, 'https://membership.invalid/api/apps/wechat/testA/membership/quote')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.deepEqual(plain(v.calls[0].data), { target: 'silver' })
  assert.deepEqual(plain(first), { offer, confirmation: 'tok:v1+a/b==' })

  const zero = await v.readMembershipQuote('silver')
  assert.deepEqual(plain(zero), { offer: zeroOffer, confirmation: ' zero-due/1 ' })
  assert.equal(v.calls.length, 2)
  assert.equal(v.calls.every(c => c.method === 'GET'), true)
  assert.equal(v.writes.length, 0)
})

test('升级报价拒绝非法目标、错目标、金额冲突、空凭据并透传 409 冲突原错且不回退旧报价', async () => {
  const badTarget = runtime([])
  for (const target of [undefined, null, '', ' silver', 'silver ', 'bad/code', '银卡', 'a'.repeat(101), 123]) {
    await assert.rejects(badTarget.readMembershipQuote(target))
  }
  assert.equal(badTarget.calls.length, 0)

  const malformed = [
    null,
    [],
    { confirmation: 'c-1' },
    { offer: { ...offer, target: 'gold' }, confirmation: 'c-1' },
    { offer: { ...offer, credit: 100, due: 401 }, confirmation: 'c-1' },
    { offer: { ...offer, mode: 'full', credit: 100, due: 400 }, confirmation: 'c-1' },
    { offer: { ...offer, price: 0, credit: 0, due: 0 }, confirmation: 'c-1' },
    { offer, confirmation: '' },
    { offer, confirmation: '   ' },
    { offer, confirmation: null },
    { offer, confirmation: 123 },
    { offer },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readMembershipQuote('silver'), /会员信息未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const conflict = { statusCode: 409, data: { code: 'membership_conflict' } }
  const v = runtime([ok({ offer, confirmation: 'c-1' }), conflict])
  assert.deepEqual(plain(await v.readMembershipQuote('silver')), { offer, confirmation: 'c-1' })
  await assert.rejects(v.readMembershipQuote('silver'), { statusCode: 409, code: 'membership_conflict' })
  assert.equal(v.calls.length, 2)
  assert.equal(v.writes.length, 0)
})

test('升级报价拦截权限异常、跨号续期及在途换号或切应用的迟到响应', async () => {
  const guest = runtime([ok({ offer, confirmation: 'c-1' })], null)
  await assert.rejects(guest.readMembershipQuote('silver'), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ offer, confirmation: 'c-1' })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readMembershipQuote('silver'), /预览/)
  assert.equal(preview.calls.length, 0)

  const paused = runtime([ok({ offer, confirmation: 'c-1' })])
  paused.configurationStatus.value = 'disabled'
  await assert.rejects(paused.readMembershipQuote('silver'), /应用状态已变化/)
  assert.equal(paused.calls.length, 0)

  const switched = runtime([ok({ offer, confirmation: 'c-1' })], credential('a'), 'testB')
  await assert.rejects(switched.readMembershipQuote('silver'), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const crossRenew = runtime([expired, ok(credential('b')), ok({ offer, confirmation: 'c-1' })], credential('a'))
  await assert.rejects(crossRenew.readMembershipQuote('silver'))
  assert.equal(crossRenew.calls.filter(c => c.method === 'GET').length, 1)

  const accountSwitch = delayed(ok({ offer, confirmation: 'c-1' }))
  const vSwitch = runtime([accountSwitch.handler])
  vSwitch.profile.value = { user_no: 'a' }
  const pendingSwitch = vSwitch.readMembershipQuote('silver')
  await accountSwitch.started
  assert.equal(vSwitch.calls.length, 1)
  vSwitch.profile.value = { user_no: 'b' }
  accountSwitch.release()
  await assert.rejects(pendingSwitch, /账号已切换/)
  assert.equal(vSwitch.writes.length, 0)

  const appSwitch = delayed(ok({ offer, confirmation: 'c-1' }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readMembershipQuote('silver')
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)
})
