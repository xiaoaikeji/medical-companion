import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { loginFailureState } from '../utils/login-context.js'

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const script = path => read(path).split('</script>')[0].replace('<script setup>', '')
  .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
  .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
const ref = value => ({ value })
const computed = read => ({ get value() { return read() } })

// 直接执行预览页脚本。只替代微信回调、会话和页面栈，不访问外部服务。
function mount(lab = { closed: true, epoch: 1, successor: 'new' }, target = {}, theme = 'B') {
  const state = { calls: 0, chats: 0, returns: 0, login: async () => {}, privacy: 'clear' }
  let load, unload, hide
  const signedIn = ref(false)
  const api = {
    ref, computed, lab, signedIn, appearanceClass: ref('appearance-themed'), loginFailureState, demoMode: true, preview: ref(true),
    secondAppearance: ref(theme === 'B'), thirdAppearance: ref(theme === 'C'), careAppearance: ref(true), configurationStatus: ref('demo'),
    onLoad(fn) { load = fn }, onUnload(fn) { unload = fn }, onHide(fn) { hide = fn },
    watch(source, fn, options) { if (options?.immediate) fn(source.value) },
    getCurrentPages: () => [{}, {}], uni: { navigateBack() { state.returns++ } },
    consume() { return false },
    wx: {
      openPrivacyContract() {},
      getPrivacySetting({ success, fail }) {
        if (state.privacy === 'error') return fail(Error('读取失败'))
        if (state.privacy === 'pending') { state.resume = () => success({}); return }
        success({ needAuthorization: state.privacy === 'ask' })
      },
    },
    async signIn() {
      state.calls++
      await state.login()
      signedIn.value = true
    },
    openEnterpriseChat() { state.chats++ },
  }
  const page = runInNewContext(script('pages/ucenter/login.vue') +
    '\n;({ login, rejectPrivacy, privacyVisible, register, feedback, buttonText, loginBlocked, loginClass, careLogin })', api)
  load(target)
  return { ...page, lab, state, unload, hide: () => hide?.() }
}
test('B05 隐私读取失败、拒绝和登录失败均保留重注要求，重进第一击不登录', async () => {
  for (const reason of ['ask', 'error', 'login']) {
    const v = mount()
    v.state.privacy = reason
    if (reason === 'login') v.state.login = async () => { throw Error('登录失败') }
    await v.login()
    assert.equal(v.buttonText.value, '确认重新注册')
    await v.login()
    if (reason === 'ask') {
      assert.ok(v.privacyVisible.value)
      v.rejectPrivacy()
      assert.equal(v.state.returns, 1)
    }
    assert.equal(v.lab.closed, true, reason)
    v.unload()
    const again = mount(v.lab)
    await again.login()
    assert.equal(again.state.calls, 0)
    assert.equal(again.buttonText.value, '确认重新注册')
    await again.login()
    assert.equal(again.lab.closed, false)
    assert.equal(again.state.returns, 1)
  }
})
test('B05 等隐私时离页、换号或停用，迟到回调不能继续重注', async () => {
  for (const change of [v => v.unload(), v => v.hide(), v => v.lab.epoch++,
    v => { v.lab.disabled = true }, v => { v.lab.successor = 'another' }]) {
    const v = mount()
    await v.login()
    v.state.privacy = 'pending'
    const pending = v.login()
    change(v)
    v.state.resume()
    await pending
    assert.equal(v.lab.closed, true, String(change))
    assert.equal(v.state.calls, 0)
    assert.equal(v.state.returns, 0)
  }
})
test('B05 登录成功才结束本次重注，连点、过期和失败重试不自动注册', async () => {
  for (const stale of [true, false]) {
    const v = mount()
    let finish
    v.state.login = () => new Promise(resolve => { finish = resolve })
    await v.login()
    const pending = v.login()
    await v.login()
    assert.equal(v.state.calls, 1)
    assert.equal(v.lab.closed, true)
    if (stale) v.lab.epoch++
    finish()
    await pending
    assert.equal(v.lab.closed, stale)
    assert.equal(v.state.returns, stale ? 0 : 1)
  }
})
test('B05 普通登录仍可重试，客服来源只在登录成功后继续', async () => {
  const v = mount({ closed: false, epoch: 1 }, { target: 'consultation' })
  v.state.login = async () => { throw Error('暂时失败') }
  await v.login()
  assert.equal(v.feedback.value, '暂时失败')
  assert.equal(v.state.chats, 0)
  v.state.login = async () => {}
  await v.login()
  assert.equal(v.state.chats, 1)
  assert.equal(v.state.returns, 0)
})

test('C 登录只走原有隐私回调，拒绝或关闭不登录，重进后主动登录并返回原页', async () => {
  const lab = { closed: false, epoch: 1 }
  const first = mount(lab, {}, 'C')
  assert.equal(first.loginClass.value, 'login-third')
  assert.equal(first.careLogin.value, false)
  first.state.privacy = 'ask'
  await first.login()
  assert.equal(first.privacyVisible.value, true)
  await first.login()
  first.rejectPrivacy()
  first.unload()
  assert.equal(first.state.calls, 0)
  assert.equal(first.state.returns, 1)
  const second = mount(lab, {}, 'C')
  assert.equal(second.buttonText.value, '体验登录')
  second.state.privacy = 'pending'
  const pending = second.login()
  await second.login()
  second.unload()
  second.state.resume()
  await pending
  assert.equal(second.state.calls, 0)
  const retry = mount(lab, {}, 'C')
  retry.state.privacy = 'ask'
  await retry.login()
  retry.privacyVisible.value = false // 微信发回同意事件，只关闭指引
  retry.state.privacy = 'clear'
  assert.equal(retry.state.calls, 0)
  await retry.login()
  assert.equal(retry.state.calls, 1)
  assert.equal(retry.state.returns, 1)
  const login = read('pages/ucenter/login.vue')
  assert.match(login, /open-type="agreePrivacyAuthorization"/)
  assert.doesNotMatch(login, /getPhoneNumber|bindPhone|手机号快捷登录/i)
})

test('C 停用后不再显示可登录状态，注销后仍须另作确认，A、B 原入口不变', async () => {
  const lab = { closed: false, disabled: true, epoch: 3 }
  const v = mount(lab, {}, 'C')
  assert.equal(v.loginBlocked.value, true)
  assert.equal(v.buttonText.value, '暂不能登录')
  await v.login()
  assert.equal(v.state.calls, 0)
  lab.disabled = false
  lab.closed = true
  assert.equal(v.buttonText.value, '重新注册')
  await v.login()
  assert.equal(v.buttonText.value, '确认重新注册')
  assert.equal(v.state.calls, 0)
  assert.equal(mount(lab, {}, 'A').careLogin.value, true)
  assert.match(mount(lab).loginClass.value, /login-second/)
})

test('F02 B/C 只展示当前有效机构数据，加载、失败和停用收回旧资料，C 可在离线预览查看联系平台', () => {
  const organizationProfile = ref({ company_name: '虚构机构', mobile: ' 0000-0000000 ', address: '示例地址',
    address_longitude: 115, address_latitude: 35, image_url: '' })
  const configurationStatus = ref('ready'), secondAppearance = ref(true), thirdAppearance = ref(false)
  const location = read('utils/location.js').split('export async function openLocation')[0]
    .replace(/^import .*$/gm, '').replace('export function', 'function')
  const page = runInNewContext(location + script('pages/ucenter/organization.vue') +
    '\n;({ orgTitle, showDesk, aboutState, organization, canNavigate, hasContact, imageRatio })', {
    organizationProfile, configurationStatus, secondAppearance, thirdAppearance, ref, computed, watch() {}, onShow() {}, checkAppAccess() {},
  })
  assert.equal(page.aboutState.value, 'profile')
  assert.equal(page.organization.value.mobile, '0000-0000000')
  assert.ok(page.canNavigate.value)
  for (const [state, expected] of [['loading','loading'], ['error','error'], ['disabled','pause']]) {
    configurationStatus.value = state
    assert.equal(page.aboutState.value, expected)
    assert.equal(page.organization.value.mobile, undefined)
    assert.equal(page.canNavigate.value, false)
  }
  configurationStatus.value = 'ready'
  assert.equal(page.aboutState.value, 'profile')
  organizationProfile.value = { company_name: '  ', mobile: '', address_longitude: 0, address_latitude: 0 }
  assert.ok(!page.hasContact.value)
  assert.equal(page.aboutState.value, 'empty')
  organizationProfile.value.image_url = '/static/local.png'
  assert.equal(page.aboutState.value, 'profile')
  page.imageRatio.value = 0
  assert.equal(page.aboutState.value, 'empty')
  secondAppearance.value = false
  assert.equal(page.organization.value, organizationProfile.value)
  thirdAppearance.value = true
  assert.equal(page.orgTitle.value, '联系平台')
  assert.equal(page.showDesk.value, true)
  organizationProfile.value = { mobile: ' 0000-0000000 ' }
  assert.equal(page.organization.value.mobile, '0000-0000000')
  for (const status of ['demo', 'loading', 'disabled', 'error']) {
    configurationStatus.value = status
    assert.equal(page.showDesk.value, status === 'demo')
    assert.equal(page.organization.value.mobile, undefined)
  }
  assert.match(read('pages/index/components/home_third.vue'), /@tap="emit\('contact'\)"/)
  assert.match(read('pages/index/index.vue'), /@contact="go\('ucenter\/organization'\)"/)
  assert.match(read('pages/ucenter/organization.vue'), /<custom-consultation label="在线咨询">/)
})

test('F01 暂停后的错误仍留在暂停状态，明确恢复才退出', async () => {
  let result = { status: 'error' }
  const state = runInNewContext(script('store/app-configuration.js').replace(/^export /gm, '') +
    '\n;({ markAppDisabled, refreshAppConfiguration, configurationStatus })', {
    ref, computed, wechatAppId: () => 'current', clearPresentationForPause() {}, applyPresentation() {}, loadAppConfiguration: async () => result,
  })
  state.markAppDisabled()
  await state.refreshAppConfiguration()
  assert.equal(state.configurationStatus.value, 'disabled')
  result = { status: 'ready', config: {} }
  await state.refreshAppConfiguration()
  assert.equal(state.configurationStatus.value, 'ready')
})
