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
  assert.match(home, /\.second-nav\s*\{[^}]+var\(--care-brand\)/)
  assert.match(catalog, /\.reserve\s*\{[^}]+var\(--care-action\)/)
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
