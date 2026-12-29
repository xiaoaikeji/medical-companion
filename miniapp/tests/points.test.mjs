import test from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, credential, plain, delayed, expired } from './account-runtime.mjs'

const runtime = (...args) => accountRuntime('points', 'readPoints', ...args)

test('仅以当前登录会话无参只读本人可用积分，支持零值、安全整数与白名单投影且不存储', async () => {
  const v = runtime([
    ok({ available: 0, user_id: 1, frozen: 50, expired: 10 }),
    ok({ available: Number.MAX_SAFE_INTEGER, extra: 'ignored' }),
  ])
  const zero = await v.readPoints({ user_no: 'b' })
  assert.equal(v.calls.length, 1)
  assert.equal(v.calls[0].method, 'GET')
  const url = new URL(v.calls[0].url)
  assert.equal(url.pathname, '/api/apps/wechat/testA/points')
  assert.equal(url.search, '')
  assert.equal(v.calls[0].header.Authorization, 'Bearer test-a')
  assert.equal(v.calls[0].data, undefined)
  assert.deepEqual(plain(zero), { available: 0 })

  const max = await v.readPoints()
  assert.deepEqual(plain(max), { available: Number.MAX_SAFE_INTEGER })
  assert.equal(v.writes.length, 0)
})

test('拒绝畸形响应及非 200 状态或离线错误，不回退假零也不存储', async () => {
  const malformed = [
    null,
    [],
    {},
    { available: null },
    { available: -1 },
    { available: -0 },
    { available: 1.5 },
    { available: '0' },
    { available: true },
    { available: Number.MAX_SAFE_INTEGER + 1 },
  ]
  for (const data of malformed) {
    const v = runtime([ok(data)])
    await assert.rejects(v.readPoints(), /积分信息未获确认/)
    assert.equal(v.writes.length, 0)
  }

  const mismatch = runtime([{ statusCode: 409, data: { code: 'points_mismatch' } }])
  await assert.rejects(mismatch.readPoints(), { statusCode: 409, code: 'points_mismatch' })
  assert.equal(mismatch.writes.length, 0)

  for (const reply of [{ statusCode: 404, data: {} }, { statusCode: 400, data: { code: 'invalid_query' } }, { statusCode: 204 }, new Error('offline')]) {
    const v = runtime([reply])
    await assert.rejects(v.readPoints())
    assert.equal(v.writes.length, 0)
  }
})

test('拦截游客、预览、停用及切应用，会话过期仅允许同号续期重读', async () => {
  const guest = runtime([ok({ available: 10 })], null)
  await assert.rejects(guest.readPoints(), /请先登录/)
  assert.equal(guest.calls.length, 0)

  const preview = runtime([ok({ available: 10 })], credential('a'), 'testA', { demo: true })
  await assert.rejects(preview.readPoints(), /预览/)
  assert.equal(preview.calls.length, 0)

  const paused = runtime([ok({ available: 10 })])
  paused.configurationStatus.value = 'disabled'
  await assert.rejects(paused.readPoints(), /应用状态已变化/)
  assert.equal(paused.calls.length, 0)

  const switched = runtime([ok({ available: 10 })], credential('a'), 'testB')
  await assert.rejects(switched.readPoints(), /应用已切换/)
  assert.equal(switched.calls.length, 0)

  const renewed = runtime([expired, ok(credential('a')), ok({ available: 120 })], credential('a'))
  assert.deepEqual(plain(await renewed.readPoints()), { available: 120 })
  assert.deepEqual(renewed.calls.map(c => c.method), ['GET', 'POST', 'GET'])

  const unidentified = { token: 'test-anon', expires_at: new Date(Date.now() + 3600000).toISOString() }
  for (const reply of [ok(credential('b')), ok(unidentified), new Error('offline')]) {
    const v = runtime([expired, reply, ok({ available: 120 })], credential('a'))
    await assert.rejects(v.readPoints())
    assert.equal(v.calls.filter(c => c.method === 'GET').length, 1)
  }
})

test('拦截在途切应用、停用、退出登录及换号的迟到结果，允许同号并发载入资料', async () => {
  const appSwitch = delayed(ok({ available: 120 }))
  const vApp = runtime([appSwitch.handler])
  const pendingApp = vApp.readPoints()
  await appSwitch.started
  vApp.app.value = 'testB'
  appSwitch.release()
  await assert.rejects(pendingApp)
  assert.equal(vApp.writes.length, 0)

  const disabled = delayed(ok({ available: 120 }))
  const vDisabled = runtime([disabled.handler])
  const pendingDisabled = vDisabled.readPoints()
  await disabled.started
  vDisabled.configurationStatus.value = 'disabled'
  disabled.release()
  await assert.rejects(pendingDisabled)
  assert.equal(vDisabled.writes.length, 0)

  const signedOut = delayed(ok({ available: 120 }))
  const vOut = runtime([signedOut.handler])
  const pendingOut = vOut.readPoints()
  await signedOut.started
  await vOut.signOut()
  const beforeReply = plain(vOut.writes)
  signedOut.release()
  await assert.rejects(pendingOut)
  assert.deepEqual(plain(vOut.writes), beforeReply)

  for (const nextProfile of [{ user_no: 'b' }, null]) {
    const accountSwitch = delayed(ok({ available: 120 }))
    const vSwitch = runtime([accountSwitch.handler])
    vSwitch.profile.value = { user_no: 'a' }
    const pendingSwitch = vSwitch.readPoints()
    await accountSwitch.started
    vSwitch.profile.value = nextProfile
    accountSwitch.release()
    await assert.rejects(pendingSwitch, /账号已切换/)
    assert.equal(vSwitch.writes.length, 0)
  }

  const profileLoaded = delayed(ok({ available: 120 }))
  const vSame = runtime([profileLoaded.handler])
  vSame.profile.value = null
  const pendingSame = vSame.readPoints()
  await profileLoaded.started
  vSame.profile.value = { user_no: 'a' }
  profileLoaded.release()
  assert.deepEqual(plain(await pendingSame), { available: 120 })
  assert.equal(vSame.writes.length, 0)
})
