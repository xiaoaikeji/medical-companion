import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { loginFailureState } from '../utils/login-context.js'
import { careIcons } from '../config/care-icons.js'

const live = path => readFileSync(new URL('../pages/ucenter/' + path + '.vue', import.meta.url), 'utf8')
  .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
const ref = value => ({ value })
const computed = read => ({ get value() { return read() } })
function page(name, exports, overrides = {}) {
  const hooks = {}, calls = []
  const ctx = {
    ref, computed, careIcons, loginFailureState, signedIn: ref(false), profile: ref(null),
    firstAppearance: ref(true), appearanceClass: ref(''), configurationStatus: ref('ready'),
    organizationProfile: ref({}), pageLinks: ref({ profile_menu: [] }), checkAppAccess() {},
    locationPoint: row => row.address_longitude && row.address_latitude,
    getCurrentPages: () => [{}, {}], uni: {
      navigateBack: () => calls.push('back'), switchTab: ({ url }) => calls.push(url),
      showToast: ({ title }) => calls.push(title), canIUse: () => true,
    },
    watch(source, fn, options) { if (options?.immediate) fn(source.value) },
    onShow(fn) { hooks.show = fn }, onLoad(fn) { hooks.load = fn }, onHide(fn) { hooks.hide = fn },
    onUnload(fn) { hooks.unload = fn }, onTabItemTap(fn) { hooks.tap = fn },
    handleTabShow() {}, requestTabLogin() {}, retryEntryReports() {},
    useStaffEntry: () => ({ switching: ref(false), entryLabel: ref('') }),
    openEnterpriseChat: () => calls.push('chat'),
    ...overrides,
  }
  const script = live(name).split('</script>')[0].replace('<script setup>', '').replace(/^import .*$/gm, '')
  const vm = runInNewContext(script + '\n;({' + exports + '})', ctx)
  return { ...ctx, ...vm, hooks, calls }
}

test('三个外观使用同一份真实菜单和原组件，未开放入口和体验代码不编入', () => {
  const mine = live('components/personal_center'), index = live('index'), login = live('login')
  assert.match(index, /<personal-center[^>]*:theme="firstAppearance \? 'A' : thirdAppearance \? 'C' : 'B'"/)
  assert.doesNotMatch(index, /<mine-first|<mine-third|class="profile-page"|账号与服务|我的收入/)
  assert.match(index, /@edit="editNickname" @avatar="chooseAvatar" @phone="authorizePhone"/)
  assert.match(mine, /custom-account-avatar/)
  assert.match(mine, /custom-phone-authorization/)
  assert.match(mine, /custom-appearance-tab-bar v-if="showBar"/)
  assert.match(login, /care-logo[\s\S]*watermark\.png/)
  assert.match(login, /\.care-login \.permission \.login-button/)
  assert.doesNotMatch(login, /getPhoneNumber|bindPhone|本机体验|体验登录|重新注册/)
  for (const source of [mine, index, login, live('organization')]) {
    assert.doesNotMatch(source, /@\/mock\/|store\/(local|catalog|account|orders)|开发预览|进入工作台|切换身份|我的卡券/)
  }
  assert.match(index, /openPersonal\('\/pages\/ucenter\/account'\)/)
  assert.match(mine, /live-settings.*emit\('settings'\)/)
  const incomeRows = mine.match(/<view v-if="walletEntry"[^>]*@tap="emit\('wallet'\)"[^>]*>[^]*?我的收入<\/text>/g)
  assert.equal(incomeRows?.length, 1)
  assert.equal(mine.split('我的收入').length, 2)
  assert.match(index, /:wallet-entry="personalReady && !!incomeEntry" @wallet="openIncome"/)
  assert.match(index, /if \(incomeEntry.value\) openPersonal\('\/pages\/staff\/income\?tab=summary'\)/)
  assert.match(mine, /v-if="staffLabel && roleShortcut" class="live-identity switch"[^]*?emit\('identity'\)/)
  assert.match(mine, /v-if="staffLabel && !roleShortcut" class="mi live-identity"[^]*?emit\('identity'\)/)
  assert.match(index, /:role-shortcut="roleShortcut"/)
  assert.match(mine, /careIcons.favorite.*我的收藏/)
  assert.match(index, /@saved="openSaved"/)
  assert.match(mine, /emit\('orders'\)[^]*?我的订单/)
  assert.match(index, /@orders="openMyOrders"/)
  assert.doesNotMatch(index, /@tap="openMyOrders"/)
  assert.match(mine, /familyReady[\s\S]*tabbar\/b-profile\.svg[\s\S]*常用就诊人/)
  assert.match(index, /:family-ready="familyReady" @family="openFamily"/)
  for (const name of ['person','favorite','about','arrow','mobile','document']) assert.ok(readFileSync(new URL('..' + careIcons[name], import.meta.url)).length)
})

test('常用就诊人仅在当前应用 A 核实本人后打开，连点、换应用、未就绪均拦截', () => {
  const urls = []
  let current = true
  const p = page('index', 'openFamily, familyReady', {
    isSessionAppCurrent: () => current, readProfile: async () => {},
    uni: { navigateTo: ({ url }) => urls.push(url) },
  })
  p.openFamily()
  p.signedIn.value = true
  p.openFamily()
  p.profile.value = { user_no: 'a' }
  p.firstAppearance.value = false
  p.openFamily()
  p.firstAppearance.value = true
  p.configurationStatus.value = 'error'
  p.openFamily()
  p.configurationStatus.value = 'ready'
  current = false
  p.openFamily()
  assert.equal(urls.length, 0)
  current = true
  p.openFamily()
  p.openFamily()
  assert.deepEqual(urls, ['/pages/family/index'])
})

test('微信隐私拒绝不登录，再进入需主动登录，读取失败只重读本人资料，客服按原意图继续', async () => {
  let needs = true, signIns = 0, reads = 0
  const signedIn = ref(false)
  const options = { signedIn, wx: { getPrivacySetting: ({ success }) => success({ needAuthorization: needs }), openPrivacyContract() {} },
    signIn: async () => { signIns++; signedIn.value = true; throw Object.assign(Error('offline'), { stage: 'profile' }) },
    readProfile: async () => { reads++ } }
  const fields = 'login, rejectPrivacy, privacyVisible, careLogin, buttonText'
  const first = page('login', fields, options)
  assert.equal(first.careLogin.value, true)
  await first.login()
  first.rejectPrivacy()
  first.hooks.unload()
  assert.deepEqual(first.calls, ['back'])
  assert.equal(signIns, 0)
  const next = page('login', fields, options)
  next.hooks.load({ target: 'consultation' })
  needs = next.privacyVisible.value = false
  assert.equal(signIns, 0)
  await next.login()
  assert.equal(next.buttonText.value, '重新读取')
  await next.login()
  assert.deepEqual([signIns, reads, ...next.calls], [1, 1, 'chat'])
  const direct = page('login', fields, { getCurrentPages: () => [{}], signIn: async () => {} })
  await direct.login()
  assert.deepEqual(direct.calls, ['/pages/ucenter/index'])
})

test('我的只传确认的展示字段，保留菜单显隐、排序和有效目标，不按名称配图', async () => {
  const updates = []
  const p = page('index', 'account, accountLinks, editNickname, finishNickname, nicknameReviewed, chooseAvatar, phoneError',
    { updateProfile: async change => { updates.push(change) } })
  assert.equal(p.account.value, null)
  assert.equal(p.accountLinks.value.length, 0)
  p.signedIn.value = true
  assert.equal(p.account.value.ready, false)
  p.profile.value = { user_no: 'u1', display_name: '张晓', mobile: 'private', avatar_url: 'confirmed', balance: 200 }
  assert.deepEqual({ ...p.account.value }, { nickname: '张晓', avatar: 'confirmed', hasMobile: true, ready: true })
  const links = [
    { id: 1, name: '导航', link_type: 'location' }, { id: 2, name: '关于', link_type: 'page', url: '/pages/ucenter/feedback' },
    { id: 3, name: '咨询', link_type: 'contact' }, { id: 4, name: '失效', link_type: 'page', url: '/pages/orders/index' },
    { id: 5, name: '机构', link_type: 'page', url: '/pages/ucenter/organization' },
    { id: 6, name: '无效', link_type: 'webview', url: 'http://invalid.example' },
  ]
  p.pageLinks.value = { profile_menu: links }
  assert.deepEqual(Array.from(p.accountLinks.value, row => row.icon), [careIcons.document, careIcons.support, careIcons.about])
  p.organizationProfile.value = { address_longitude: 116, address_latitude: 39 }
  assert.deepEqual(Array.from(p.accountLinks.value, row => row.id), [1, 2, 3, 5])
  p.configurationStatus.value = 'error'
  assert.equal(p.accountLinks.value.length, 0)
  p.configurationStatus.value = 'ready'
  p.editNickname()
  p.finishNickname({ detail: { value: '审核前' } })
  p.hooks.hide()
  p.nicknameReviewed({ detail: { pass: true } })
  p.chooseAvatar('local')
  p.profile.value = { user_no: 'u2', nickname: '新账号' }
  await Promise.resolve()
  assert.deepEqual(updates, [])
  assert.equal(p.account.value.avatar, '')
  assert.equal(p.account.value.hasMobile, false)
  p.phoneError()
  assert.equal(p.account.value.nickname, '新账号')
  p.signedIn.value = false
  assert.equal(p.account.value, null)
})

test('关于我们只在当前已确认无资料时显示原空态，加载、错误、停用均收回旧内容', () => {
  const p = page('organization', 'aboutState, organization, careOrganization, leaveOrganization, imageRatio')
  assert.equal(p.aboutState.value, 'empty')
  p.organizationProfile.value = { company_name: ' 机构 ', mobile: '0000', introduction: '公开资料' }
  assert.equal(p.organization.value.company_name, '机构')
  for (const [status, state] of [['loading', 'loading'], ['error', 'error'], ['disabled', 'pause'], ['ready', 'profile']]) {
    p.configurationStatus.value = status
    assert.equal(p.aboutState.value, state)
    if (status !== 'ready') assert.equal(p.organization.value.mobile, undefined)
  }
  p.organizationProfile.value = { introduction: '  ', image_url: 'invalid' }
  p.imageRatio.value = 0
  assert.equal(p.aboutState.value, 'empty')
  p.leaveOrganization()
  assert.deepEqual(p.calls, ['back'])
})

test('收藏入口校验账号和应用，打开失败允许重试，连点只进一次', () => {
  const urls = []
  let current = true
  const p = page('index', 'openSaved', {
    isSessionAppCurrent: () => current,
    uni: { navigateTo: o => urls.push(o), showToast() {} },
  })
  p.openSaved()
  p.signedIn.value = true
  p.openSaved()
  p.profile.value = { user_no: 'a' }
  p.firstAppearance.value = false
  current = false
  p.openSaved()
  assert.equal(urls.length, 0)
  current = true
  p.openSaved()
  urls[0].fail()
  p.openSaved()
  p.openSaved()
  assert.deepEqual(urls.map(o => o.url), ['/pages/ucenter/saved', '/pages/ucenter/saved'])
})

test('仅已确认的账号能从我的进入四类权益，不传入账号、金额或未开放的购买动作', () => {
  assert.match(live('components/personal_center'), /emit\('member', link\.tab\)/)
  assert.match(live('index'), /@member="openBenefit"/)
  assert.doesNotMatch(live('index'), /@tap="openBenefit\(link.tab\)"/)
  for (const first of [true, false]) {
    const calls = []
    const p = page('index', 'openBenefit, benefitLinks', {
      isSessionAppCurrent: () => true, firstAppearance: ref(first),
      uni: { navigateTo: opts => calls.push(opts), showToast() {} },
    })
    p.openBenefit('member')
    p.signedIn.value = true
    p.openBenefit('points')
    p.profile.value = { user_no: 'a' }
    p.configurationStatus.value = 'disabled'
    p.openBenefit('coupons')
    p.configurationStatus.value = 'ready'
    p.openBenefit('member&records=1')
    p.openBenefit('purchase')
    assert.equal(calls.length, 0)
    assert.deepEqual([...p.benefitLinks].map(item => item.tab), ['coupons','member','points','cards'])
    for (const { tab } of p.benefitLinks) {
      p.openBenefit(tab)
      p.openBenefit(tab)
      calls.at(-1).fail()
    }
    assert.deepEqual(calls.map(o => o.url), [
      ...['coupons', 'member', 'points'].map(tab => '/pages/benefits/index?tab=' + tab), '/pages/benefits/cards',
    ])
  }
})

test('三种外观共用登录后订单入口，连点只开一次，只传列表路径', () => {
  const urls = []
  const p = page('index', 'openMyOrders', {
    isSessionAppCurrent: () => true, uni: { navigateTo: ({ url }) => urls.push(url) },
  })
  p.openMyOrders()
  p.signedIn.value = true
  p.openMyOrders()
  p.profile.value = { user_no: 'a' }
  p.openMyOrders()
  p.openMyOrders()
  assert.deepEqual(urls, ['/pages/orders/index'])
})

test('三套我的菜单共用本应用可用项、顺序和图标，独立于首页与登录后的个人入口', () => {
  const p = page('index', 'accountLinks')
  const links = ['contact', 'none', 'webview', 'tab', 'contact'].map((link_type, i) => ({
    id: 8 - i, name: '机构服务' + i, link_type, image_url: i === 0 ? 'custom.png' : undefined,
    url: i === 2 ? 'https://example.invalid' : i === 3 ? '/pages/ucenter/index' : '',
  }))
  p.pageLinks.value = { profile_menu: links, home_banner: [links[0]] }
  assert.deepEqual(Array.from(p.accountLinks.value, row => row.id), [8, 7, 6, 5, 4])
  assert.equal(p.accountLinks.value[0].icon, 'custom.png')
  assert.ok(p.accountLinks.value.every(row => row.icon))
  const center = live('components/personal_center')
  assert.match(live('index'), /:links="accountLinks"/)
  assert.match(center, /v-for="\(link, i\) in links"[^]*<custom-page-link :link="link">[^]*class="mi"[^]*:src="link.icon"/)
  assert.match(center, /\.items \.mi \{[^}]*border-bottom/)
  assert.doesNotMatch(center, /\.theme-B \.mi \{[^}]*flex-direction:column|\.pair |\.triple /)
  assert.match(center, /\.theme-B \.hero \.perk,\.theme-B \.oentry \{ flex:0 0 25%/)
  assert.match(live('index'), /profile\/return-home\.svg/)
  assert.match(readFileSync(new URL('../static/care/profile/return-home.svg', import.meta.url), 'utf8'), /fill="none"/)
  assert.match(center, /v-for="link in orderLinks"[^]*emit\('orders', link.status\)/)
  for (const key of ['pending_payment', 'scheduled', 'in_service', 'completed']) assert.ok(center.includes("status: '" + key + "'"))
  assert.match(center, /v-if="member && theme !== 'B'"/)
  assert.match(center, /v-if="member && theme === 'B'"/)
  assert.match(center, /class="section items"/)
  assert.equal((center.match(/class="items"/g) || []).length, 2)
  assert.equal((center.match(/class="logout"/g) || []).length, 1)
  p.pageLinks.value = { profile_menu: [], home_banner: links }
  assert.equal(p.accountLinks.value.length, 0)
})
