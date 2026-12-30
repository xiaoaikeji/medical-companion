import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'

const code = readFileSync(new URL('../pages/orders/buyer-order.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace(/^export /gm, '')
const buyer = { role: 'user', role_version: 'a'.repeat(64), status: 1, can_enter: true }
const number = '001234567890'
const row = {
  id: 9, number, version: 0, service_name: '门诊陪诊', status: 'pending_payment',
  payment_status: 'unpaid', refund_status: 'none', amount_due: 29800, paid: 0, refunded: 0,
  scheduled_at: '2027-01-02T02:00:00.000Z', created_at: '2026-12-28T03:00:00.000Z', completed_at: null,
}
const ref = value => ({ value })
function open(replies, query = { no: number }) {
  const auth = accountRuntime('appointments', 'readAppointment', replies)
  auth.profile.value = { user_no: 'a' }
  const hooks = {}, loaded = []
  const useBuyerOrder = runInNewContext(code + '\nuseBuyerOrder', {
    ...auth, ref, shallowRef: ref, computed: fn => ({ get value() { return fn() } }),
    checkAppAccess: async () => {}, watch: (_, cb) => { hooks.change = cb },
    onShow: fn => { hooks.show = fn }, onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
    onLoad: fn => { hooks.load = fn },
  })
  const scope = useBuyerOrder(() => { loaded.length = 0 }, ctx => { loaded.push(ctx) })
  hooks.load(query)
  return { ...auth, ...scope, ...hooks, loaded }
}

test('订单子页只接受原编号，拒绝冒名、换应用、无登录和人员身份直达', async () => {
  for (const query of [null, {}, { no: 123456789012 }, { no: number, owner: 'b' }, { no: '1' }, { id: number }]) {
    const p = open([], query)
    await p.show()
    assert.equal(p.calls.length, 0)
    assert.match(p.message.value, /有效/)
  }
  for (const change of [p => { p.signedIn.value = false }, p => { p.app.value = 'testB' },
    p => { p.configurationStatus.value = 'disabled' }]) {
    const p = open([])
    change(p)
    await p.show()
    assert.equal(p.calls.length, 0)
    assert.equal(p.context.value, null)
  }
  const p = open([ok({ ...buyer, role: 'staff' })])
  await p.show()
  assert.equal(p.calls.length, 1)
  assert.match(p.message.value, /用户身份/)
})

test('编号前导零和初始版本均保留，重进只取新版本，旧请求不得补写或清理新页', async () => {
  const p = open([ok(buyer), ok(row), ok({ ...row, version: 7 })])
  await p.show()
  const ctx = p.context.value
  assert.deepEqual(plain(ctx.target), { owner: 'a', number, version: 0 })
  assert.ok(Object.isFrozen(ctx.target))
  const response = delayed('first')
  const pending = ctx.request(response.handler)
  await response.started
  p.hide()
  assert.equal(p.context.value, null)
  assert.equal(p.loaded.length, 0)
  await p.show()
  response.release()
  await assert.rejects(pending)
  ctx.deny()
  let writes = 0
  await assert.rejects(ctx.request(() => ++writes))
  assert.equal(writes, 0)
  assert.equal(p.context.value.target.version, 7)
  const current = p.context.value
  await assert.rejects(current.request(async () => { throw { statusCode: 403 } }))
  assert.equal(p.loaded.length, 0)
  await p.reload()
  assert.equal(p.calls.length, 3)
  assert.match(p.message.value, /不可访问/)
})

test('换号、续签或权限变化立即撤掉旧内容，缺失原单不重试，网络故障可重新读取', async () => {
  for (const change of [p => { p.profile.value = { user_no: 'b' } }, p => p.unverifiedRenewals.value++,
    p => { p.configurationStatus.value = 'disabled' }, p => { p.signedIn.value = false }, p => p.unload()]) {
    const p = open([ok(buyer), ok(row)])
    await p.show()
    assert.equal(p.loaded.length, 1)
    change(p)
    p.change()
    await p.reload()
    assert.equal(p.context.value, null)
    assert.equal(p.loaded.length, 0)
    assert.equal(p.calls.length, 2)
  }
  const p = open([ok(buyer), new Error('offline'), { statusCode: 404, data: {} }])
  await p.show()
  assert.equal(p.failed.value, true)
  await p.reload()
  assert.equal(p.failed.value, false)
  await p.reload()
  assert.equal(p.calls.length, 3)
  assert.match(p.message.value, /不可访问/)
})
