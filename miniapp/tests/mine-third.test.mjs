import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { badgeText, identityMenu } from '../utils/orders.js'

const read = name => readFileSync(new URL('../pages/ucenter/' + name + '.vue', import.meta.url), 'utf8')
const page = read('index')
const mine = read('components/mine_third')
const ref = value => ({ value })

function setup() {
  const owner = ref('demo'), allowed = ref(false), changes = []
  const user = ref({ application: null, points: 15, passes: [], wallet: { log: [], commission: [], requests: [] } })
  const source = page.slice(page.indexOf('const rolePanel ='), page.indexOf('const options ='))
  const values = runInNewContext(source + '\n;({ account, cards, rolePanel, openRolePanel, enterStaff, closeRolePanel })', {
    ref, computed: get => ({ get value() { return get() } }), watch() {}, onHide() {},
    owner, allowed, user, previewAvatar: ref(''), previewNickname: ref('小林'), mobile: ref('13800000000'),
    market: { levels: [{ name: '普通会员' }] }, orderCount: ref(8), lab: { open: true },
    showCare: ref(true), identityMenu, couponCount: () => 0, businessTime: () => 0,
    changeRole: active => changes.push(active),
  })
  return { ...values, allowed, owner, user, changes }
}

test('C14 reuses the preview shell and never enters connected builds', () => {
  const live = page.replace(/^[ \t]*(?:\/\/|<!--) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--) #endif.*$/gm, '')
  assert.doesNotMatch(live, /mine_third|mine-third|MineThird/)
  assert.doesNotMatch(live, /<mine-first|<mine-second|账号与服务/)
  assert.match(live, /<personal-center[^>]+thirdAppearance \? 'C' : 'B'/)
  assert.match(page, /<mine-third v-else-if="showCare && thirdAppearance"/)
  assert.doesNotMatch(mine, /@\/(store|mock|request)\/|uni\.(request|navigateTo|switchTab)/)
  assert.match(mine, /custom-phone-authorization/)
  assert.match(mine, /custom-account-avatar/)
  assert.match(mine, /custom-appearance-tab-bar current="\/pages\/ucenter\/index"/)
})

test('C14 a guest has no account summary, cards, or role switch even with a previous user loaded', () => {
  const ctx = setup()
  assert.equal(ctx.account.value.hasMobile, true)
  assert.equal(ctx.account.value.hasIncome, false)
  assert.equal(ctx.account.value.identity.title, '服务人员入驻')
  assert.doesNotMatch(JSON.stringify(ctx.account.value), /13800000000|wallet|application/)
  ctx.owner.value = ''
  ctx.allowed.value = true
  ctx.openRolePanel()
  assert.equal(ctx.rolePanel.value, false)
  assert.equal(ctx.account.value, null)
  assert.equal(ctx.cards.value.length, 0)
})

test('C14 income history does not grant staff access, and dismissal or loss of permission blocks a stale tap', () => {
  const ctx = setup()
  ctx.user.value.wallet.log.push({ amount: 5 })
  assert.equal(ctx.account.value.hasIncome, true)
  ctx.openRolePanel()
  assert.equal(ctx.rolePanel.value, false)
  ctx.allowed.value = true
  ctx.user.value.application = { rest: true }
  assert.equal(ctx.account.value.identity.badge, '休息中')
  ctx.openRolePanel()
  ctx.closeRolePanel()
  ctx.enterStaff()
  ctx.openRolePanel()
  ctx.allowed.value = false
  ctx.enterStaff()
  assert.deepEqual(ctx.changes, [])
  ctx.closeRolePanel()
  ctx.allowed.value = true
  ctx.openRolePanel()
  ctx.enterStaff()
  ctx.enterStaff()
  assert.deepEqual(ctx.changes, [true])
  assert.equal(ctx.user.value.application.rest, true)
})

test('C14 order counts preserve the original filters and the all-orders total', () => {
  assert.deepEqual([0, 1, 9, 10, 99, 100, 156].map(badgeText), ['', '1', '9', '10', '99', '99+', '99+'])
  assert.match(mine, /badgeText\(entry.count\)/)
  assert.match(mine, /emit\('orders', entry.name\)/)
  assert.match(mine, /emit\('orders', '全部'\)/)
  assert.match(mine, /account.orders/)
  assert.match(mine, /emit\('card', card.id\)/)
})

test('C 我的只预览前两张卡，保留真实总数、查看全部和原卡入口', () => {
  const loop = mine.match(/v-for="card in ([^"]+)"/)
  assert.ok(loop)
  for (const count of [0, 1, 2, 3, 12]) {
    const cards = Object.freeze(Array.from({ length: count }, (_, id) => ({ id })))
    const preview = runInNewContext(loop[1], { cards })
    assert.deepEqual(Array.from(preview), cards.slice(0, 2))
  }
  assert.match(mine, /{{ cards\.length }}<\/view>我的卡券/)
  assert.match(mine, /v-if="cards\.length"[^]*?@tap="emit\('cards'\)"[^]*?查看全部/)
  assert.match(mine, /:key="card\.id"[^]*?@tap="emit\('card', card\.id\)"/)
})
