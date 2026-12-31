import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'

const read = file => readFileSync(new URL('../' + file, import.meta.url), 'utf8')

test('服务者身份卡独立于头图和菜单，只由切换按钮发起身份确认', () => {
  const page = read('pages/staff/home.vue')
  const start = page.indexOf('class="staff-hero mine-header"')
  const middle = page.indexOf('class="bc-card mine-access"', start)
  const end = page.indexOf('class="bc-card mine-menu"', middle)
  assert.ok(start >= 0 && middle > start && end > middle)
  const hero = page.slice(start, middle)
  assert.match(hero, /displayName/)
  assert.doesNotMatch(hero, /statusLabel|statusSubtext|requestSwitchBack/)
  const panel = page.slice(middle, end)
  const split = panel.indexOf('class="switch-btn"')
  assert.ok(split > 0)
  const info = panel.slice(0, split)
  assert.match(info, /statusLabel/)
  assert.match(info, /statusSubtext/)
  assert.doesNotMatch(info, /@tap|@click|aria-role="button"/)
  assert.match(panel.slice(split), /@tap="requestSwitchBack"/)
  assert.equal(page.match(/@tap="requestSwitchBack"/g)?.length, 1)
  assert.match(page.slice(end), /v-for="link in mineLinks"/)
  assert.match(page.slice(end), /v-for="link in staffLinks"/)
})

test('外观 B 分类栏与顶栏及查看说明共用配色，三套分类保留选中反馈', () => {
  const catalog = read('components/custom-catalog/custom-catalog.vue')
  const home = read('pages/index/components/home_second.vue')
  const curve = read('pages/index/components/home_third.vue')
  const rail = catalog.match(/\.categories\s*\{([^}]+)\}/)?.[1] || ''
  assert.match(rail, /var\(--care-brand\)/)
  assert.match(rail, /var\(--care-action\)/)
  assert.match(home, /\.second-nav\s*\{[^}]+var\(--care-brand,\s*#ce500e\)[^}]+var\(--care-hero,/)
  assert.match(catalog, /\.reserve\s*\{[^}]+var\(--care-cta,\s*var\(--care-action,\s*#bf4509\)\)/)
  assert.match(catalog, /\.svctab\.on:{1,2}before\s*\{[^}]*clip-path/)
  assert.match(curve, /c-curve\.svg/)
  for (const source of [catalog, curve]) {
    assert.match(source, /:aria-selected=/)
    assert.match(source, /prefers-reduced-motion:\s*reduce/)
    assert.doesNotMatch(source, /transition:\s*all\b/)
  }
})

test('同级板块和主按钮使用外观变量，身份卡与账号表单保留触控反馈', () => {
  const app = read('App.vue')
  const common = read('pages/care.scss')
  assert.match(app, /\.care-second\s*\{[^}]*--care-button-radius:/)
  assert.match(common, /\.bc-card,[^{]+\{[^}]+margin:\s*var\(--care-gutter\)/)
  assert.match(common, /\.bc-primary,[^{]*\{[^}]*border-radius:\s*var\(--care-button-radius/)
  assert.match(read('pages/ucenter/components/live_account.vue'), /class="bc-primary save-btn"/)
  for (const file of [
    'pages/ucenter/login.vue',
    'pages/staff/live-home.scss',
    'pages/service/detail.vue',
    'pages/benefits/live-purchase.scss'
  ]) {
    assert.match(read(file), /var\(--care-button-radius\b/, file)
  }
  assert.match(read('pages/staff/live-home.scss'), /\.switch-btn\s*\{[^}]+min-height:\s*44px/)
  assert.match(common, /prefers-reduced-motion:\s*reduce/)
})

test('权益空页只提示结果，套餐卡与购卡记录分别用卡片和单据', () => {
  const cards = read('pages/benefits/components/live_cards.vue')
  const status = read('components/custom-page-status/custom-page-status.vue')
  assert.doesNotMatch(cards, /这里展示你持有的卡|当前账号名下暂无持有的套餐卡|lc-helper/)
  for (const [art, title] of [['pass', '暂无套餐卡'], ['receipt', '暂无购卡记录']]) {
    const node = cards.match(/<custom-page-status\b[^>]*\/>/g)?.find(tag => tag.includes('title="' + title + '"'))
    assert.ok(node?.includes('art="' + art + '"'), title)
    assert.match(node, /\sfill\s/)
    assert.doesNotMatch(node, /description=/)
    assert.ok(status.includes("art === '" + art + "'"))
  }
  assert.match(status, /\.page-status\.is-fill\s*\{[^}]*justify-content:\s*center/)
  assert.match(read('App.vue'), /\.care-empty-slot\s*\{[^}]*flex:\s*1/)
  assert.match(read('pages/ucenter/saved.vue'), /art="favorite"/)
  assert.match(read('pages/orders/index.vue'), /art="calendar"/)
})

test('同一接单状态不重复说明，保留休息时的可用操作', () => {
  const staff = read('pages/staff/home.vue')
  const panel = staff.slice(staff.indexOf('class="bc-card mine-access"'), staff.indexOf('class="switch-btn"'))
  assert.match(panel, /v-if="statusSubtext"[^>]*>\{\{ statusSubtext \}\}/)
  assert.doesNotMatch(panel, /当前正常接收新派单/)
  assert.match(read('pages/staff/live-home.js'), /可查看当前邀请与服务单/)
})

test('首页客服沿用原组件，C 的反馈入口独立于客服点击区', () => {
  for (const theme of ['first', 'second', 'third']) {
    const page = read('pages/index/components/home_' + theme + '.vue')
    const content = page.slice(page.indexOf(theme === 'first' ? 'class="promise"' : 'class="help-panel"'))
    assert.match(content, /<custom-consultation label="联系客服">[\s\S]*?<\/custom-consultation>/)
    assert.match(content, /min-height:\s*48px/)
    if (theme === 'third') {
      const support = content.slice(0, content.indexOf('</custom-consultation>'))
      assert.doesNotMatch(support, /emit\('feedback'\)/)
      assert.match(content.slice(support.length), /@tap="emit\('feedback'\)"/)
    }
  }
})

test('机构资料为空、读取失败和加载中都占满可用空间，已停用另行处理', () => {
  const organization = read('pages/ucenter/organization.vue')
  assert.match(organization, /v-else-if="aboutState === 'empty' \|\| aboutState === 'loading' \|\| aboutState === 'error'"[^>]*care-empty-screen/)
  assert.match(organization, /fill class="care-empty-panel" theme-class="care-state" :kind="aboutState"/)
  assert.match(organization, /:primary="aboutState === 'error' \? '重试' : ''" @primary="checkAppAccess\(\)"/)
  assert.match(organization, /v-else-if="aboutState === 'error'" fill class="care-empty-panel"[^>]*@primary="checkAppAccess\(\)"/)
  assert.match(organization, /art="organization" fill\s+title="暂无机构资料"/)
  assert.doesNotMatch(organization, /机构简介和联系方式尚未发布/)
  assert.match(read('components/custom-page-status/custom-page-status.vue'), /art === 'organization'/)
  for (const state of ['loading', 'error', 'pause']) {
    assert.ok(organization.includes("aboutState === '" + state + "'"))
  }
})

test('注销申请进度不复述同一状态，账号状态和办理范围保留', () => {
  const page = read('pages/ucenter/components/live_closure.vue')
  assert.equal(page.match(/check\.progress\.statusLabel/g)?.length, 1)
  assert.match(page, /check\.progress\.accountLabel/)
  assert.match(page, /v-if="check\.progress\.note"/)
  assert.match(page, /不能提交或撤回注销申请/)
})

test('首页、服务和两端列表在首屏出错时保留各自的重试入口', () => {
  for (const name of ['first', 'second', 'third']) {
    const home = read('pages/index/components/home_' + name + '.vue')
    assert.match(home, /'care-empty-screen': fillCatalog/)
    assert.match(home, /'care-empty-slot': fillCatalog/)
    assert.match(home, /emit\('retry'\)/)
  }
  const catalog = read('components/custom-catalog/custom-catalog.vue')
  assert.equal(catalog.match(/v-if="panelKind"[^>]*fill[^>]*:kind="panelKind"[^>]*@primary="emit\('retry'\)"/g)?.length, 2)
  const staff = read('pages/staff/home.vue')
  for (const key of ['invitations', 'appointments']) {
    const name = key.slice(0, -1)
    assert.ok(staff.includes("activeTab === '" + key + "' && (" + name + "State !== 'ready' || !" + key + ".length)"))
    const action = 'retry' + key.charAt(0).toUpperCase() + key.slice(1)
    assert.ok(staff.includes('@primary="' + action + '"'))
    assert.ok(staff.includes('@tap="' + action + '"'))
  }
})

test('两端详情与表单的主状态有可伸展的容器，不给已隐藏的操作栏留位', () => {
  for (const route of [
    'booking/index', 'booking/pay', 'booking/result', 'service/detail', 'people/profile',
    ...['detail', 'review', 'after', 'complaint', 'change', 'extra'].map(key => 'orders/' + key),
    ...['edit', 'schedule', 'skills', 'components/live_arrival', 'components/live_detail', 'components/live_service',
      'components/live_income', 'components/live_leave'].map(key => 'staff/' + key),
  ]) {
    const page = read('pages/' + route + '.vue')
    for (const mark of ['care-empty-screen', 'care-safe-end', 'care-empty-panel']) assert.ok(page.includes(mark), route + ' ' + mark)
    assert.match(page, /<custom-page-status\b[^>]*\bfill\b[^>]*care-empty-panel/, route)
  }
})

test('状态页主次操作等高且留出间隔，服务暂停沿用停用前主题并居中呈现', () => {
  const status = read('components/custom-page-status/custom-page-status.vue')
  const pause = read('components/custom-service-paused/custom-service-paused.vue')
  assert.match(status, /\.status-actions\s*\{[^}]*flex-direction:\s*column;[^}]*gap:\s*14px;/)
  assert.doesNotMatch(status, /\.entry-(?:second|third) \.status-actions\s*\{[^}]*gap:/)
  assert.match(status, /\.care-state \.status-action\s*\{[^}]*min-height:\s*44px;/)
  assert.match(pause, /pausedAppearanceClass === 'appearance-themed'/)
  assert.match(pause, /pausedAppearanceClass === 'appearance-themed appearance-c'/)
  assert.match(pause, /<custom-page-status fill class="care-empty-panel" theme-class="care-state" kind="pause" art="pause"/)
  assert.doesNotMatch(pause, /@tap|primary=|<button|@primary|navigateTo/)
})

test('优惠券的汇总只在内容区可用时出现，保留领券、分页重试和展开使用条件', () => {
  const page = read('pages/benefits/index.vue')
  const start = page.indexOf('class="ledger-tabs wallet-tabs"')
  const live = page.slice(start, page.indexOf('<!-- #endif -->', start))
  assert.match(live, /v-if="!emptyBenefit && !couponPanel" class="wallet-summary"/)
  assert.match(live, /ticket\.discount[\s\S]*ticket\.threshold[\s\S]*ticket\.period[\s\S]*ticket\.claimPeriod/)
  assert.match(live, /@tap\.stop="collect\(ticket\.id, ticket\.version, ticket\.visit\)"/)
  assert.match(live, /@tap="expand\('owned', ticket\.id\)"[\s\S]*scopeText/)
  assert.match(live, /@more="more\(block\.key\)"/)
})
