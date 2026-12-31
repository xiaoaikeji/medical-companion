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
  assert.match(login, /class="brand-lockup"[\s\S]*companion-mark\.svg[\s\S]*小艾陪诊/)
  assert.match(login, /:class="\[loginClass, themeClass,/)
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
  assert.match(mine, /v-if="ready" class="section items">\s*<view class="mi family"[^>]*@tap="emit\('family'\)"/)
  assert.match(mine, /class="mi family"[\s\S]*tabbar\/b-profile\.svg[\s\S]*常用就诊人/)
  assert.equal(mine.match(/emit\('family'\)/g).length, 1)
  assert.match(mine, /v-if="ready && theme === 'B'" class="perk saved"/)
  assert.match(mine, /v-if="theme !== 'B'" class="mi saved end"/)
  assert.match(index, /:ready="personalReady"[^>]*@family="openFamily"/)
  for (const name of ['person','favorite','about','arrow','mobile','document']) assert.ok(readFileSync(new URL('..' + careIcons[name], import.meta.url)).length)
})

test('正式版登录页三种外观各用本主题色，共用品牌标识和按钮圆角', () => {
  for (const [theme, classes] of [
    ['A', 'care-page theme-A'], ['B', 'care-page care-second theme-B'], ['C', 'care-page care-third theme-C'],
  ]) {
    const p = page('login', 'themeClass, careLogin, buttonText', {
      firstAppearance: ref(theme === 'A'), secondAppearance: ref(theme === 'B'), thirdAppearance: ref(theme === 'C'),
    })
    assert.equal(p.themeClass.value, classes)
    assert.equal(p.careLogin.value, theme === 'A')
    assert.equal(p.buttonText.value, '微信登录')
  }
  const login = live('login')
  assert.doesNotMatch(login, /watermark\.png|app-logo\.png|#5ba6e7|--appearance-/)
  assert.match(login, /\.brand-mark \{[^}]*border-radius: 25%; background: var\(--care-brand\)/)
  assert.match(login, /\.login-button \{[^}]*border-radius: var\(--care-button-radius/)
  assert.match(login, /\.login-button \{[^}]*min-height: 50px/)
  assert.match(login, /wx\.requirePrivacyAuthorize\(/)
  assert.doesNotMatch(login, /privacy-(mask|dialog|reject|agree)|agreePrivacyAuthorization|onNeedPrivacyAuthorization|wx\.showModal/)
  assert.match(login, /\.theme-A \.brand-lockup::after \{[^}]*var\(--care-gold\)/)
  assert.match(login, /\.login-button \{[^}]*background: var\(--care-cta, var\(--care-brand\)\)/)
  const theme = file => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  assert.match(theme('App.vue'), /\.care-second\s*\{[^}]*--care-cta:\s*linear-gradient\(180deg, #c84b0b, #ad390a\)/)
  assert.match(theme('pages/care-third.scss'), /\.care-palette-third,[^{]+\{[^}]*--care-cta:\s*linear-gradient\(180deg, #087d77, #066062\)/)
  assert.match(login, /env\(safe-area-inset-bottom\)/)
  assert.ok(readFileSync(new URL('../static/ucenter/companion-mark.svg', import.meta.url)).length)
})

test('三套外观仅在当前应用核实本人后打开常用就诊人，切换中、连点和未就绪均拦截', () => {
  for (const theme of ['A', 'B', 'C']) {
    const routes = [], switching = ref(false)
    let current = true
    const p = page('index', 'openFamily, personalReady', {
      firstAppearance: ref(theme === 'A'), secondAppearance: ref(theme === 'B'), thirdAppearance: ref(theme === 'C'),
      isSessionAppCurrent: () => current, useStaffEntry: () => ({ switching }),
      uni: { navigateTo: options => routes.push(options), showToast() {} },
    })
    p.openFamily()
    p.signedIn.value = true
    p.openFamily()
    p.profile.value = { user_no: 'a' }
    for (const status of ['error', 'disabled', 'loading']) {
      p.configurationStatus.value = status
      assert.equal(p.personalReady.value, false)
      p.openFamily()
    }
    p.configurationStatus.value = 'ready'
    current = false
    p.openFamily()
    current = true
    switching.value = true
    p.openFamily()
    assert.equal(routes.length, 0, theme)
    switching.value = false
    assert.equal(p.personalReady.value, true)
    p.openFamily()
    p.openFamily()
    assert.equal(routes.length, 1, theme)
    routes[0].fail()
    p.openFamily()
    assert.deepEqual(routes.map(r => r.url), ['/pages/family/index', '/pages/family/index'])
  }
})

test('微信隐私拒绝不登录，再进入需主动登录，读取失败只重读本人资料，客服按原意图继续', async () => {
  let refuse = true, signIns = 0, reads = 0, prompts = 0
  const signedIn = ref(false)
  const options = { signedIn, wx: { requirePrivacyAuthorize({ success, fail }) {
      prompts++
      if (refuse) fail({ errMsg: 'requirePrivacyAuthorize:fail privacy permission is not authorized' })
      else success()
    } },
    signIn: async () => { signIns++; signedIn.value = true; throw Object.assign(Error('offline'), { stage: 'profile' }) },
    readProfile: async () => { reads++ } }
  const fields = 'login, careLogin, buttonText'
  const first = page('login', fields, options)
  assert.equal(first.careLogin.value, true)
  await first.login()
  assert.equal(prompts, 1)
  first.hooks.unload()
  assert.deepEqual(first.calls, ['back'])
  assert.equal(signIns, 0)
  const next = page('login', fields, options)
  next.hooks.load({ target: 'consultation' })
  refuse = false
  assert.equal(signIns, 0)
  await next.login()
  assert.equal(next.buttonText.value, '重新读取')
  await next.login()
  assert.deepEqual([signIns, reads, ...next.calls], [1, 1, 'chat'])
  assert.equal(prompts, 2, '只重读资料时不重复请求授权')
  const direct = page('login', fields, { wx: options.wx, getCurrentPages: () => [{}], signIn: async () => {} })
  await direct.login()
  assert.deepEqual(direct.calls, ['/pages/ucenter/index'])
})

test('微信原生授权只由主动点按触发，缺失、失败及返回后迟到的回调均不能继续登录', async () => {
  for (const name of ['A', 'B', 'C']) {
    let logins = 0, prompts = 0, complete
    const wx = { requirePrivacyAuthorize({ success }) { prompts++; complete = success } }
    const ctx = { wx, signIn: async () => { logins++ }, firstAppearance: ref(name === 'A'),
      secondAppearance: ref(name === 'B'), thirdAppearance: ref(name === 'C') }
    const p = page('login', 'login', ctx)
    p.hooks.load({})
    assert.equal(prompts, 0)
    const pending = p.login()
    await p.login()
    assert.equal(prompts, 1)
    p.hooks.unload()
    complete()
    await pending
    assert.equal(logins, 0)
    assert.deepEqual(p.calls, [])
    for (const method of [{}, { requirePrivacyAuthorize: ({ fail }) => fail({ errMsg: 'service unavailable' }) }]) {
      const retry = page('login', 'login, feedback, busy', { ...ctx, wx: method })
      await retry.login()
      assert.match(retry.feedback.value, /隐私授权/)
      assert.equal(retry.busy.value, false)
      assert.equal(logins, 0)
      assert.deepEqual(retry.calls, [])
    }
  }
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
  assert.deepEqual(Array.from(p.accountLinks.value, row => row.icon), [careIcons.feedback, careIcons.support, careIcons.about])
  assert.equal(careIcons.feedback, '/static/care/tabbar/feedback.svg')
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
  const p = page('organization', 'aboutState, organization, careOrganization, imageRatio')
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
  assert.match(live('organization'), /<custom-page-header title="关于我们" inverse back/)
  assert.doesNotMatch(live('organization'), /(?:primary|secondary)="返回"/)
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

test('账号固定功能完全按后台返回显示，设置隐藏时仍可从头部进入账号页', () => {
  const p = page('index', 'accountActions, accountLinks')
  p.pageLinks.value = { profile_menu: ['settings', 'bind_phone', 'logout'].map((link_type, i) => ({ id: i + 1, name: link_type, link_type })) }
  assert.deepEqual(Array.from(p.accountActions.value), ['settings', 'bind_phone', 'logout'])
  assert.equal(p.accountLinks.value.length, 0)
  p.configurationStatus.value = 'error'
  assert.equal(p.accountActions.value.length, 0)

  const source = live('components/personal_center')
  const script = source.split('</script>')[0].replace('<script setup>', '').replace(/^import .*$/gm, '')
  const rows = props => Array.from(runInNewContext(script + '\n;accountRows.value', {
    computed, careIcons, defineEmits: () => {}, defineProps: () => ({ benefits: [], actions: [], ...props }),
  }))
  const staff = { walletEntry: true, staffLabel: '切换身份' }
  assert.deepEqual(rows({ ...staff, actions: ['bind_phone', 'settings'] }), ['bind_phone', 'wallet', 'identity', 'settings'])
  assert.deepEqual(rows({ ...staff, actions: ['settings', 'bind_phone'] }), ['wallet', 'identity', 'settings', 'bind_phone'])
  assert.deepEqual(rows({}), [])
  assert.match(source, /v-if="ready && !actions\.includes\('settings'\)" class="settings-entry"[^]*?aria-label="账号设置"/)
  assert.match(source, /v-if="ready && accountRows\.length" class="section account-section"/)
  const condition = source.match(/<view v-if="([^"]+)" class="logout"/)[1]
  const logout = state => !!runInNewContext(condition, { ready: true, actions: ['logout'], recovery: false, ...state })
  assert.equal(logout({}), true)
  assert.equal(logout({ ready: false }), false)
  assert.equal(logout({ actions: [] }), false)
  assert.equal(logout({ ready: false, actions: [], recovery: true }), true)
})

test('退出恢复仅在本应用已登录且账号设置进不去时出现，正常刷新不闪现', async () => {
  let current = true, fail = true
  const p = page('index', 'logoutRecovery', {
    isSessionAppCurrent: () => current,
    readProfile: async () => { if (fail) throw Error('offline') },
  })
  const show = async () => { p.hooks.show(); await new Promise(resolve => setImmediate(resolve)) }
  p.configurationStatus.value = 'error'
  assert.equal(p.logoutRecovery.value, false)
  p.signedIn.value = true
  assert.equal(p.logoutRecovery.value, true)
  p.configurationStatus.value = 'ready'
  assert.equal(p.logoutRecovery.value, false)
  await show()
  assert.equal(p.logoutRecovery.value, true)
  current = false
  assert.equal(p.logoutRecovery.value, false)
  current = true
  p.profile.value = { user_no: 'a' }
  for (const [status, expected] of [['ready', false], ['loading', false], ['error', true], ['disabled', false]]) {
    p.configurationStatus.value = status
    assert.equal(p.logoutRecovery.value, expected, status)
  }
  fail = false
  p.profile.value = null
  p.configurationStatus.value = 'ready'
  await show()
  assert.equal(p.logoutRecovery.value, false)
  assert.match(live('index'), /:recovery="logoutRecovery"/)
})

test('设置图标与切换身份同时出现时上下分开，其他情况保持原样', () => {
  const source = live('components/personal_center')
  const condition = source.match(/class="person" :class="\{ stacked: ([^}]+) \}"/)[1]
  const stacked = state => !!runInNewContext(condition, state)
  const dual = { staffLabel: '切换身份', roleShortcut: true, ready: true, actions: [] }
  assert.equal(stacked(dual), true)
  for (const change of [{ staffLabel: '' }, { roleShortcut: false }, { ready: false }, { actions: ['settings'] }]) {
    assert.equal(stacked({ ...dual, ...change }), false)
  }

  const px = pattern => {
    const found = source.match(pattern)
    assert.ok(found, String(pattern))
    return Number(found[1])
  }
  const height = px(/\.person \{[^}]*min-height:(\d+)px/)
  const switchHeight = px(/\.switch \{[^}]*min-height:(\d+)px/)
  const shift = px(/\n\.person\.stacked \.switch \{ top:(\d+)px; \}/)
  const gearHeight = px(/\n\.person\.stacked \.settings-entry \{[^}]*height:(\d+)px/)
  const offset = px(/\n\.person\.stacked \.settings-entry \{ top:calc\(50% - (\d+)px\)/)
  const offsetB = px(/\.theme-B \.person\.stacked \.settings-entry \{ top:calc\(50% - (\d+)px\)/)
  const paddingB = px(/\.theme-B \.person \{ padding-bottom:(\d+)px/)
  for (const [gearOffset, padding] of [[offset, 0], [offsetB, paddingB]]) {
    const gearTop = height / 2 - gearOffset
    const switchTop = (height - padding - switchHeight) / 2 + shift
    assert.ok(gearTop >= 0 && gearHeight >= 40 && switchHeight >= 44)
    assert.equal(switchTop - (gearTop + gearHeight), 4)
    assert.ok(switchTop + switchHeight <= height)
  }
})

test('游客的 account 为 null，模板中的账号字段一律安全访问', () => {
  // 小程序编译器可能把 v-else-if 里的取值提到分支判断之外，不能依赖前一分支挡住 null。
  const template = live('components/personal_center').match(/<template>[\s\S]*<\/template>/)[0]
  assert.doesNotMatch(template, /\baccount\.[A-Za-z_]/)
  for (const field of ['ready', 'nickname', 'hasMobile', 'avatar']) {
    assert.ok(template.includes('account?.' + field), field)
    assert.equal(runInNewContext('account?.' + field, { account: null }), undefined)
  }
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
