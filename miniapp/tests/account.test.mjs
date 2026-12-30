import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
const read = (path) => readFileSync(new URL('../' + path, import.meta.url), 'utf8')

// Only the page state and file cache are under test. No WeChat authorization is synthesized.
function fixture() {
  const storage = new Map(),
    removed = []
  const member = { id: 'a', nickname: '原昵称', avatar: 'old', phone: '业务电话', orders: [] }
  const ctx = {
    computed: (fn) => ({
      get value() {
        return fn()
      },
    }),
    ref: (value) => ({ value }),
    demoMode: true,
    user: { value: member },
    active: { value: 'a' },
    profile: { value: {} },
    lab: { epoch: 0, verifyMobile: true },
    bookingPolicy: { value: {} },
    bindPhone: async () => {
      throw Error('未接入')
    },
    toast: () => {},
    cacheKey: (id) => 'preview:' + id,
    uni: {
      getFileSystemManager() {
        return this
      },
      saveFile: ({ success }) => success({ savedFilePath: 'new' }),
      removeSavedFile: ({ filePath }) => removed.push(filePath),
      setStorageSync: (k, v) => storage.set(k, v),
    },
  }
  const source = read('store/account.js')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  const api = runInNewContext(
    source + '\n;({saveAccount,chooseAvatar,avatar,nickname,needsMobile,verifyPhone})',
    ctx,
  )
  return { member, ctx, storage, removed, ...api }
}
test('B06 · 取消、失败保留原头像，文件成功保存后同步账号和缓存', async () => {
  const f = fixture()
  await f.chooseAvatar('')
  assert.equal(f.storage.size, 0)
  await f.chooseAvatar('fixture-local-file')
  assert.equal(f.avatar.value, 'new')
  assert.equal(f.storage.get('preview:a').avatar, 'new')
  assert.deepEqual(f.removed, ['old'])
  f.ctx.uni.saveFile = ({ fail }) => fail(Error('fail'))
  await f.chooseAvatar('bad-file')
  assert.equal(f.member.avatar, 'new')
  await f.saveAccount({ nickname: '已修改' })
  assert.equal(f.nickname.value, '已修改')
  assert.equal(f.storage.get('preview:a').avatar, 'new')
})
test('B06 · 切号期间旧头像迟到，丢弃副本并维持原缓存', async () => {
  const f = fixture()
  const pending = f.chooseAvatar('temporary')
  f.ctx.lab.epoch++
  f.ctx.user.value = { id: 'b', avatar: 'b' }
  await pending
  assert.equal(f.avatar.value, 'b')
  assert.equal(f.member.avatar, 'old')
  assert.deepEqual(f.removed, ['new'])
  assert.equal(f.storage.size, 0)
})
test('B06 · 头像只显示加载成功的图片，加载失败恢复统一图形', () => {
  const s = read('components/custom-account-avatar/custom-account-avatar.vue')
  assert.match(s, /open-type="chooseAvatar"/)
  assert.match(s, /@error="loaded = false"/)
  assert.match(s, /v-if="!loaded" class="silhouette"/)
  assert.match(s, /opacity: loaded \? 1 : 0/)
  assert.match(read('pages/ucenter/account.vue'), /type="nickname"/)
})
test('C01 · 核验失败不会丢表单或创建订单，已有后台手机号仅解除门槛', async () => {
  const f = fixture()
  await f.verifyPhone({})
  assert.equal(f.needsMobile.value, true)
  f.ctx.demoMode = false
  f.ctx.profile.value = { mobile: '10000000000' }
  assert.equal(f.needsMobile.value, false)
  assert.equal(f.member.phone, '业务电话')
  assert.deepEqual(f.member.orders, [])
  const page = read('pages/booking/index.vue')
  assert.match(page, /@authorized="verifyPhone"/)
  assert.doesNotMatch(page, /允许验证|模拟微信授权|手机验证|授权成功/)
})
test('真实 AppID 与样例编译开关分离，发行不启用 PEIZHEN_PREVIEW', () => {
  const config = read('vite.config.js')
  assert.match(config, /!release && target === 'development'/)
  assert.doesNotMatch(config, /touristappid/)
  assert.match(read('pages.json'), /#ifdef PEIZHEN_PREVIEW\s*\{ "path": "pages\/join\/staff"[\s\S]*?#endif/)
})
