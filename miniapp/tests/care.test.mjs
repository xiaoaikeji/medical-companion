import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { test } from 'node:test'
import { resolveRegion, categoryItems, availability, latestRequest, bookingWindow, serviceDuration, formatMinutes } from '../utils/catalog.js'
import { loadCatalog } from '../request/catalog.js'
import { filters, ownOrders, identityMenu, orderCard } from '../utils/orders.js'
import { cards, orders } from '../mock/orders.js'
import { channels } from '../mock/home.js'
import { careIcons } from '../config/care-icons.js'
import { normalizePresentation, needsCustomTabBar, nativeTabs } from '../config/appearance.js'

const file = path => readFileSync(new URL('../' + path, import.meta.url))
function careArt(path) {
  const shared = 'static/care/' + path
  return file(existsSync(new URL('../' + shared, import.meta.url)) ? shared : 'mock/art/' + path)
}
test('tourist A registers four matching tabs with normal and selected icons', () => {
  const pages = JSON.parse(file('pages.json').toString()
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^\s*\/\/.*$/gm, ''))
  assert.equal(pages.tabBar.selectedColor, '#176b51')
  const presentation = normalizePresentation({ tab_bar: nativeTabs }, true)
  assert.ok(needsCustomTabBar(presentation))
  assert.deepEqual(presentation.tab_bar.map(tab => tab.label), ['首页','服务','订单','我的'])
  assert.deepEqual(pages.tabBar.list.map(item => '/' + item.pagePath), presentation.tab_bar.map(item => item.url))
  for (const [i, item] of pages.tabBar.list.entries()) {
    assert.ok(pages.pages.some(page => page.path === item.pagePath))
    const icon = presentation.tab_bar[i].icon
    assert.equal(item.iconPath, 'static/care/tabbar/' + icon + '.png')
    assert.equal(item.selectedIconPath, 'static/care/tabbar/' + icon + '-active.png')
  }
  for (const icon of ['home', 'service', 'order', 'profile', 'work', 'inbox']) {
    const files = ['', '-active'].map(suffix => careArt('tabbar/' + icon + suffix + '.png'))
    for (const image of files) assert.equal(image.subarray(1, 4).toString(), 'PNG')
    assert.notDeepEqual(...files)
  }
  assert.deepEqual(normalizePresentation({ appearance: 'B', tab_bar: nativeTabs }, true).tab_bar, presentation.tab_bar)
  assert.deepEqual(normalizePresentation({ appearance: 'C' }, true).tab_bar, presentation.tab_bar)
  assert.deepEqual(normalizePresentation().tab_bar, nativeTabs)
})

test('appearance A shares icons across channels, profiles, cards and navigation', () => {
  for (const item of [...channels, ...cards]) assert.ok(careIcons[item.icon], item.icon)
  const account = readFileSync(new URL('../pages/ucenter/account.vue', import.meta.url), 'utf8')
  assert.doesNotMatch(account, /profileAvatars|允许验证/)
  assert.match(account, /custom-account-avatar/)
  assert.equal(careIcons.person, '/static/care/tabbar/profile-active.png')
  assert.notEqual(careIcons.mobile, careIcons.person)
  for (const path of new Set(Object.values(careIcons))) {
    const icon = careArt(path.slice('/static/care/'.length))
    if (path.endsWith('.svg')) assert.match(icon.toString(), /<svg\b[^>]*viewBox=/, path)
    else assert.equal(icon.subarray(1, 4).toString(), 'PNG', path)
  }
})

test('B、C 的共用图只保留在 static/care，预览不能覆盖原图', () => {
  const shared = [
    'tabbar/b-home.svg', 'tabbar/b-home-active.svg', 'tabbar/b-profile.svg', 'tabbar/b-profile-active.svg',
    'tabbar/c-home.svg', 'tabbar/c-profile.svg',
    'c-city.svg', 'c-curve.svg', 'c-advisor.svg', 'c-plan.svg',
  ]
  for (const path of shared) {
    assert.match(file('static/care/' + path).toString(), /<svg\b[^>]*viewBox=/, path)
    assert.equal(existsSync(new URL('../mock/art/' + path, import.meta.url)), false, path)
  }
  assert.equal(file('static/care/shared.png').subarray(1, 4).toString(), 'PNG')
  assert.equal(existsSync(new URL('../mock/art/shared.png', import.meta.url)), false)
})

test('valid manual selection outranks defaults and never silently picks among several', () => {
  const list = ['北京','上海']
  assert.equal(resolveRegion(list,'上海','北京'), '上海')
  assert.equal(resolveRegion(list,'广州','北京'), '北京')
  assert.equal(resolveRegion(list,'广州','天津'), '')
  assert.equal(resolveRegion(['上海'],'广州','北京'), '上海')
  assert.equal(resolveRegion([], '上海','北京'), '')
})

test('late success and late failure cannot replace the latest data', async () => {
  const run = latestRequest()
  const log = []
  const write = value => log.push(value)
  const one = Promise.withResolvers()
  const two = Promise.withResolvers()
  const old = [run(() => one.promise, write, write), run(() => two.promise, write, write)]
  await run(async () => '广州', write, write)
  one.resolve('北京')
  two.reject(new Error('上海'))
  await Promise.all(old)
  assert.deepEqual(log, ['广州'])
})

test('all categories aggregate descendants without duplicates, same base price in each region', async () => {
  for (const region of ['北京','上海']) {
    const data = await loadCatalog(region)
    assert.equal(data.categories.length, 4)
    const cards = data.categories.flatMap(node => categoryItems(node, data.items))
    assert.equal(new Set(cards.map(item => item.id)).size, cards.length)
    assert.equal(cards.length, data.items.length)
    for (const item of cards) assert.ok(file('mock/art/' + item.photo.split('/').pop()).length)
    const report = cards.find(item => item.id === 'report')
    assert.equal(report.price, 188)
    assert.equal(report.extra, 0)
    assert.equal(report.minutes, 60)
    assert.equal(availability(report,region,7),'')
    assert.match(availability(report,region,null),/暂未开放/)
    assert.match(availability({ ...report, offSale:true },region,7),/旧卡/)
    assert.match(availability({ ...report, stopped:true, offSale:true },region,7),/停止履约/)
  }
})

test('orders include only owner, never carried over after logout, refund independent', () => {
  const all = ownOrders(orders,'demo')
  assert.equal(all.length,8)
  assert.deepEqual(ownOrders(orders,'demo','待付款').map(row => row.status), ['待付款'])
  assert.equal(ownOrders(orders,'demo','服务中').length,0)
  assert.equal(ownOrders(orders,undefined).length,0)
  assert.equal(ownOrders(orders,'demo','已取消')[0].refund,'退款处理中')
  assert.equal(filters.slice(1).flatMap(filter => ownOrders(orders,'demo',filter)).length,all.length)
})

test('A06 and D04 keep the edge switch tap target separate from its compact label', () => {
  const styles = file('pages/care.scss').toString()
  assert.match(styles, /\.role-switch\s*\{[^}]*min-height:\s*44px/)
  assert.match(styles, /\.role-face\s*\{[^}]*height:\s*3[0-2]px/)
  for (const [page, label, action] of [
    ['ucenter/components/mine_first', '进入工作台', "emit('roles')"],
    ['join/staff', '切回用户端', 'p && changeRole(false)'],
  ]) {
    const source = file('pages/' + page + '.vue').toString()
    const [entry, ...others] = source.match(/<view[^>]*class="role-switch"[^>]*>[\s\S]*?<\/view>/g) || []
    assert.equal(others.length, 0)
    assert.ok(entry?.includes('@tap.stop="' + action + '"'))
    assert.match(entry, /class="role-face">\s*<image[^>]+careIcons\.swap/)
    assert.ok(entry.includes(label))
  }
})

test('existing applications and earned income survive recruitment closing', () => {
  assert.deepEqual(identityMenu(null, false, false), {})
  assert.equal(identityMenu(null, true, false).title, '服务人员入驻')
  assert.equal(identityMenu({ status: '审核中', bound: true }, false, false).badge, '审核中')
  assert.equal(identityMenu({ status: '已驳回' }, false, false).title, '补交入驻资料')
  assert.equal(identityMenu({ status: '已通过', bound: false }, false, false).badge, '待绑定')
  assert.equal(identityMenu({ disabled: true }, false, false).income, true)
  assert.deepEqual(identityMenu({ rest: true }, false, true), { income: true, badge: '休息中' })
})

test('payment precedes dispatch for both platform assignment and requested staff', () => {
  const unpaid = ownOrders(orders, 'demo', '待付款')[0]
  assert.equal(unpaid.person, null)
  assert.equal(orderCard(unpaid).arrangement, '付款后由客服派单')
  const requested = orderCard({ ...unpaid, requestedPerson: '陈老师' })
  assert.equal(requested.arrangement, '已指定陈老师，付款后通知接单')
  assert.ok(requested.canPay)
  assert.equal(requested.amountLabel, '198')
  const paid = orderCard(ownOrders(orders, 'demo', '待确认')[0])
  assert.equal(paid.arrangement, '已付款，待客服派单')
  assert.ok(!paid.canPay)
})

test('coordination preserves a requested time and only an estimate, separate from paid confirmation', () => {
  const [row] = ownOrders(orders, 'demo', '待客服协调')
  assert.ok(filters.includes('待客服协调'))
  assert.equal(row.person, null)
  assert.match(row.time, /^2026-12-11 10:00$/)
  assert.equal(row.amount, undefined)
  const card = orderCard(row)
  assert.ok(card.coordinating && !card.canPay)
  assert.equal(card.amountLabel, '288')
  assert.equal(card.refund, undefined)
  const all = ownOrders(orders, 'demo').map(orderCard)
  assert.deepEqual(all.filter(c => c.canPay).map(c => c.status), ['待付款'])
  assert.ok(all.every(c => c.arrangement && !c.amountLabel.includes('NaN')))
})

const morning = Date.parse('2026-12-17T09:00:00+08:00')
const windowFor = (item, days = 7, now = morning) => bookingWindow(item, '上海', days, now)

test('only positive integer booking days and durations open new bookings', () => {
  for (const invalid of [null, 0, -2, 1.5, '7', true, NaN, Infinity]) {
    assert.match(windowFor({ minutes: 60 }, invalid).reason, /预约天数/)
    assert.match(windowFor({ minutes: invalid }).reason, /服务时长/)
    assert.equal(serviceDuration({ minutes: invalid, perVisit: true }), '')
  }
  assert.match(availability({ minutes: 60 }, '北京', undefined), /预约天数/)
  assert.match(windowFor({}).reason, /服务时长/)
  assert.equal(windowFor({ minutes: 1 }, 1).reason, '')
})

test('advance booking uses nonnegative minutes, with a zero default and no fractional hours', () => {
  for (const lead of [null, -1, 1.5, '60', false, Infinity, NaN]) {
    assert.match(windowFor({ minutes: 60, lead }).reason, /提前预约时间无效/)
  }
  for (const lead of [0, undefined]) {
    assert.equal(windowFor({ minutes: 60, lead }).advance, '无需提前预约')
  }
  assert.equal(formatMinutes(45), '45分钟')
  assert.equal(formatMinutes(90), '1小时30分钟')
  assert.equal(formatMinutes(2880), '48小时')
  assert.equal(windowFor({ minutes: 90, lead: 45 }, 7, morning + 1).earliest, morning + 46 * 60000)
  assert.equal(serviceDuration({ minutes: 60, perVisit: true }), '预计60分钟')
  assert.equal(serviceDuration({ minutes: 90 }), '1小时30分钟')
})

test('China calendar includes today plus seven future dates and excludes day eight', () => {
  const booked = windowFor({ minutes: 240, lead: 120 })
  assert.match(booked.start, /12月17日 11:00/)
  assert.match(booked.range, /今天及未来7天.*12月24日/)
  assert.equal(booked.end, Date.parse('2026-12-25T00:00:00+08:00'))
  assert.match(windowFor({ minutes: 240, lead: 2880 }).start, /12月19日 09:00/)
  const late = Date.parse('2026-12-31T23:30:00+08:00')
  assert.match(windowFor({ minutes: 60, lead: 45 }, 7, late).start, /1月1日 00:15/)
  assert.match(windowFor({ minutes: 60 }, 7, late).range, /1月7日/)
  assert.equal(windowFor({ minutes: 60, lead: 7 * 1440 + 29 }, 7, late).reason, '')
  assert.match(windowFor({ minutes: 60, lead: 7 * 1440 + 30 }, 7, late).reason, /开放日期内/)
})

test('all preview projects carry explicit scheduling minutes and consistent fee rules', async () => {
  const { items } = await loadCatalog('北京')
  for (const item of items) {
    assert.equal(windowFor(item).reason, '')
    assert.ok(serviceDuration(item))
    assert.doesNotMatch(item.notice, /超时按|需提前\s*\d/)
    if (item.category === 'agency') {
      assert.ok(item.perVisit)
      assert.equal(item.extra, 0)
    }
    if (item.id === 'surgery') assert.equal(item.lead, 2880)
  }
  for (const scene of ['零天数','未设时长','提前量超出范围','无效提前量']) {
    const data = await loadCatalog('上海', scene)
    assert.ok(data.items.every(item => availability(item, data.region, data.days)))
    assert.deepEqual(data.home.people, [])
  }
})

test('night accompaniment cannot promise a daytime start or overrun the overnight window', async () => {
  const { items } = await loadCatalog('上海')
  const night = items.find(item => item.id === 'emergency')
  assert.match(windowFor(night).start, /12月17日 22:00/)
  const midnight = Date.parse('2026-12-17T00:00:00+08:00')
  assert.match(windowFor(night, 7, midnight).start, /12月17日 02:00/)
  assert.match(windowFor(night, 7, midnight + 60000).start, /12月17日 22:00/)
})
