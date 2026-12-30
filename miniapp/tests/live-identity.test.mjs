import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, delayed, ok } from './account-runtime.mjs'

const user = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
const staff = { role: 'staff', role_version: 'b'.repeat(64), can_enter: true, status: 4 }
const person = { status: 4, can_enter: true, nickname: '小林' }
const paths = page => page.calls.map(call => call.url.split('/testA/')[1])

function page(answers, staffPage = false) {
  const state = accountRuntime('staff-self', 'readStaffProfile', answers)
  state.profile.value = { user_no: 'a' }
  const hooks = {}, modals = [], routes = [], watchers = []
  const source = staffPage ? 'staff/live-scope' : 'ucenter/staff-entry'
  const code = readFileSync(new URL('../pages/' + source + '.js', import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  Object.assign(state.uni, { showModal: dialog => modals.push(dialog), reLaunch: opts => routes.push(opts) })
  const use = runInNewContext(code + (staffPage ? '\nuseStaffScope' : '\nuseStaffEntry'), {
    ...state, ref: value => ({ value }), watch: (_, fn) => watchers.push(fn),
    checkAppAccess: async () => {}, onShow: fn => { hooks.show = fn }, onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
  })
  let shown
  const view = use(() => { shown = undefined }, async ctx => {
    const row = await ctx.request((role, path) => state.requestForStaff(role, path), 'staff/appointments')
    if (ctx.current()) shown = row
  })
  return { ...state, ...view, modals, routes, hooks, value: () => shown, change: () => watchers.forEach(fn => fn()) }
}

test('普通账号、待审核、驳回、停用和未登录都不能发起切换', async () => {
  for (const status of [null, 0, 2, 3]) {
    const p = page([ok({ status, can_enter: false, nickname: null })])
    await p.hooks.show()
    p.enterWorkbench()
    assert.equal(p.entryLabel.value, '')
    assert.deepEqual(paths(p), ['staff/profile'])
    assert.equal(p.modals.length, 0)
  }
  const p = page([])
  p.signedIn.value = false
  await p.hooks.show()
  assert.equal(p.calls.length, 0)
})

test('切换前明确确认，重复点击只发一次，休息中可进入工作台，原用户角色作废', async () => {
  const p = page([ok(person), ok(user), ok(staff)])
  await p.hooks.show()
  assert.equal(p.entryLabel.value, '切换身份')
  const original = p.currentBuyerRole()
  p.enterWorkbench()
  p.enterWorkbench()
  assert.equal(p.modals.length, 1)
  await p.modals[0].success({ confirm: false })
  assert.equal(p.calls.length, 2)
  p.enterWorkbench()
  await p.modals[1].success({ confirm: true })
  assert.deepEqual(paths(p), ['staff/profile', 'session/role', 'session/role/staff'])
  assert.equal(p.calls[2].data.role_version, user.role_version)
  assert.equal(p.currentBuyerRole(), null)
  assert.equal(p.currentStaffRole()?.status, 4)
  assert.deepEqual(p.routes.map(r => r.url), ['/pages/staff/home'])
  await assert.rejects(p.asBuyer(original, () => 1), { code: 'role_changed' })
})

test('隐藏、掉线换号、重登、应用切换后废弃确认，丢响应只查不重提', async () => {
  for (const retire of [p => p.hooks.hide(), p => { p.profile.value = { user_no: 'b' } },
    p => { p.unverifiedRenewals.value++ }, p => { p.app.value = 'another' }]) {
    const p = page([ok(person), ok(user)])
    await p.hooks.show()
    p.enterWorkbench()
    retire(p)
    await p.modals[0].success({ confirm: true })
    assert.equal(p.calls.length, 2)
    assert.equal(p.routes.length, 0)
  }
  const p = page([ok(person), ok(user), new Error('offline'), ok(person), ok(staff)])
  await p.hooks.show()
  p.enterWorkbench()
  await p.modals[0].success({ confirm: true })
  assert.equal(p.calls.filter(r => r.method === 'POST').length, 1)
  assert.equal(p.routes.length, 1)
})

test('人员子页面重新取身份，拒绝用户直达，权限变更立即清除原数据', async () => {
  const buyer = page([ok(user)], true)
  await buyer.hooks.show()
  assert.equal(buyer.current(), null)
  assert.deepEqual(paths(buyer), ['session/role'])
  const p = page([ok(staff), ok({ one: 1 }), { statusCode: 403, data: { code: 'staff_unavailable' } }], true)
  await p.hooks.show()
  assert.equal(p.ready.value, true)
  assert.equal(p.value().one, 1)
  const ctx = p.current()
  assert.equal(ctx.role, p.currentStaffRole())
  await assert.rejects(ctx.request(p.requestForStaff, 'staff/appointments'))
  assert.equal(p.current(), null)
  assert.equal(p.value(), undefined)
  assert.ok(p.error.value)
  await p.reload()
  assert.equal(p.calls.length, 3)
})

test('子页面旧请求返回不能复活已清除的数据，已确认的旧身份也不能继续写入', async () => {
  for (const stop of [p => p.hooks.hide(), p => p.hooks.unload(), p => { p.unverifiedRenewals.value++ },
    p => { p.configurationStatus.value = 'disabled' }, p => { p.profile.value = { user_no: 'b' } }]) {
    const old = delayed(ok({ old: true }))
    const p = page([ok(staff), old.handler], true)
    const showing = p.hooks.show()
    await old.started
    stop(p)
    p.change()
    old.release()
    await showing
    assert.equal(p.value(), undefined)
    assert.equal(p.ready.value, false)
    assert.equal(p.current(), null)
  }
  const p = page([ok(staff), ok({ one: 1 }), ok(user)], true)
  await p.hooks.show()
  const old = p.current()
  await p.switchSessionRole(old.role, 'user')
  let submitted = false
  await assert.rejects(old.request(() => { submitted = true }))
  assert.equal(submitted, false)
  assert.equal(p.value(), undefined)
})
