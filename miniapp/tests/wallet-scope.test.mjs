import test from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, delayed, ok } from './account-runtime.mjs'

const role = (name, status) => ({ role: name, role_version: 'a'.repeat(64), can_enter: status === 1 || status === 4, status })
const disabled = role('user', 3)
const summary = { balance: 500, frozen: 0, available: 500, pending: 0, paused: 0, review_count: 0, recovery_due: 0, can_apply: true }
const paths = page => page.calls.map(call => call.url.split('/testA/')[1])

function load(file, name, answers) {
  const state = accountRuntime('income', 'readIncome', answers)
  state.profile.value = { user_no: 'a' }
  const hooks = {}, watchers = []
  const code = readFileSync(new URL('../pages/' + file + '.js', import.meta.url), 'utf8')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  const use = runInNewContext(code + '\n' + name, {
    ...state, ref: value => ({ value }), watch: (_, fn) => watchers.push(fn),
    checkAppAccess: async () => {}, onShow: fn => { hooks.show = fn }, onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
  })
  return { state, use, hooks, change: () => watchers.forEach(fn => fn()) }
}

function scoped(answers, name = 'useIncomeScope') {
  const { state, use, hooks, change } = load('staff/live-scope', name, answers)
  let shown
  const view = use(() => { shown = undefined }, async ctx => {
    const row = await ctx.request(() => state.readIncome())
    if (ctx.current()) shown = row
  })
  return { ...state, ...view, hooks, change, value: () => shown }
}

function entry(answers) {
  const { state, use, hooks, change } = load('ucenter/staff-entry', 'useStaffEntry', answers)
  return { ...state, ...use(), hooks, change }
}

test('停用人员账号正常时可读本人收入，工作台仍不可进入', async () => {
  const wallet = scoped([ok(disabled), ok(summary)])
  await wallet.hooks.show()
  assert.equal(wallet.ready.value, true)
  assert.equal(wallet.value().available, 500)
  assert.equal(wallet.current().owner, 'a')
  assert.equal(wallet.currentStaffRole(), null)
  assert.deepEqual(paths(wallet), ['session/role', 'income'])

  const workspace = scoped([ok(disabled), ok(summary)], 'useStaffScope')
  await workspace.hooks.show()
  assert.equal(workspace.ready.value, false)
  assert.equal(workspace.current(), null)
  assert.deepEqual(paths(workspace), ['session/role'])
})

test('例外只限停用状态；在职与休息人员沿用原路径', async () => {
  for (const status of [null, 0, 1, 2, 4]) {
    const page = scoped([ok(role('user', status)), ok(summary)])
    await page.hooks.show()
    assert.equal(page.ready.value, false, String(status))
    assert.deepEqual(paths(page), ['session/role'])
  }
  for (const name of ['useIncomeScope', 'useStaffScope']) {
    for (const status of [1, 4]) {
      const page = scoped([ok(role('staff', status)), ok(summary)], name)
      await page.hooks.show()
      assert.equal(page.ready.value, true)
    }
  }
})

test('会话无效、账号停用或读取期间换号、换应用时不展示收入', async () => {
  const guest = scoped([])
  guest.signedIn.value = false
  await guest.hooks.show()
  assert.equal(guest.ready.value, false)
  assert.equal(guest.calls.length, 0)

  const stopped = scoped([ok(disabled), { statusCode: 403, data: { code: 'account_disabled' } }])
  await stopped.hooks.show()
  assert.equal(stopped.ready.value, false)
  assert.equal(stopped.current(), null)
  assert.equal(stopped.value(), undefined)

  for (const leave of [p => { p.profile.value = { user_no: 'b' } }, p => { p.app.value = 'another' },
    p => { p.unverifiedRenewals.value++ }, p => p.hooks.unload()]) {
    const late = delayed(ok(summary))
    const page = scoped([ok(disabled), late.handler])
    const showing = page.hooks.show()
    await late.started
    leave(page)
    page.change()
    late.release()
    await showing
    assert.equal(page.ready.value, false)
    assert.equal(page.value(), undefined)
    assert.equal(page.current(), null)
  }
})

test('个人中心只在停用身份且本人收入读取成功时给出入口', async () => {
  const allowed = entry([ok(disabled), ok(summary)])
  await allowed.hooks.show()
  assert.equal(allowed.incomeEntry.value, true)
  assert.equal(allowed.entryLabel.value, '入驻进度')
  assert.deepEqual(paths(allowed), ['session/role', 'income'])
  allowed.profile.value = { user_no: 'b' }
  allowed.change()
  assert.equal(allowed.incomeEntry.value, false)

  const refused = entry([ok(disabled), { statusCode: 403, data: {} }])
  await refused.hooks.show()
  assert.equal(refused.incomeEntry.value, false)

  const rejected = entry([ok(role('user', 2)), ok(summary)])
  await rejected.hooks.show()
  assert.equal(rejected.incomeEntry.value, false)
  assert.deepEqual(paths(rejected), ['session/role'])

  const late = delayed(ok(summary))
  const hidden = entry([ok(disabled), late.handler])
  const showing = hidden.hooks.show()
  await late.started
  hidden.hooks.hide()
  late.release()
  await showing
  assert.equal(hidden.incomeEntry.value, false)
})

test('停用人员例外仅用于本人收支页面', () => {
  const root = new URL('../pages/', import.meta.url)
  const users = readdirSync(root, { recursive: true })
    .map(file => String(file).replaceAll('\\', '/'))
    .filter(file => /\.(js|vue)$/.test(file) && readFileSync(new URL(file, root), 'utf8').includes('useIncomeScope'))
  assert.deepEqual(users.sort(), ['staff/live-income.js', 'staff/live-scope.js'])
})
