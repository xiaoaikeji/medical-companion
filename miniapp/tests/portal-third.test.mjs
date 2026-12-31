import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import test from 'node:test'
import { runInNewContext } from 'node:vm'
import { familyHint } from '../utils/family-hint.js'

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const page = route => read('pages/' + route + '.vue')
const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })

function section(route, start, end, names, context) {
  const source = page(route)
  const from = source.indexOf(start)
  const to = source.indexOf(end, from)
  assert.ok(from >= 0 && to > from, route)
  return runInNewContext(source.slice(from, to) + '\n;({' + names + '})', { ref, computed, ...context })
}

test('C15–C20 新组件只渲染页面传入的资料，公共入口不向联调和发行包引入离线页面', () => {
  const components = [
    'ucenter/account', 'ucenter/closure', 'ucenter/feedback', 'family/family',
    'benefits/benefit', 'benefits/pass', 'join/board', 'staff/balance',
  ]
  for (const item of components) {
    const [dir, name] = item.split('/')
    const source = page(dir + '/components/' + name + '_third')
    assert.doesNotMatch(source, /@\/(?:store|request|mock)\/|\b(?:uni|wx)\.|getApp\(/, item)
  }
  for (const path of ['App.vue', 'components/custom-page-status/custom-page-status.vue',
    'pages/family/index.vue', 'pages/family/edit.vue', 'pages/family/documents.vue', 'pages/ucenter/feedback.vue',
    'pages/common/service_paused.vue', 'pages/common/webview.vue']) {
    const live = read(path).replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
    assert.doesNotMatch(live, /entry-third|_third\.vue|@\/store\/local/, path)
    if (path === 'App.vue') {
      assert.match(live, /@import "\.\/pages\/care-third\.scss";/)
      assert.doesNotMatch(live, /staff\/work\.scss|@\/mock\//)
      assert.match(read('pages/care-third.scss'), /\.care-third\s*\{[\s\S]*?\.care-header\s*\{[^}]*background: white/)
    } else if (path.startsWith('pages/family/')) {
      assert.match(live, /class="care-page bc" :class="\{ 'care-second': secondAppearance, 'care-third': thirdAppearance/, path)
      assert.match(live, /:inverse="!secondAppearance && !thirdAppearance"/, path)
      assert.doesNotMatch(live, /family-third|FamilyThird|@\/mock\/|secondAppearance \|\| thirdAppearance\) \? 'lock'/, path)
      if (!path.endsWith('/index.vue')) assert.match(live, /<custom-panel\b[^>]*:second="!!secondAppearance"/, path)
    } else if (path === 'pages/ucenter/feedback.vue') {
      assert.match(live, /'care-second': secondAppearance, 'care-third': thirdAppearance/)
      assert.match(live, /art="feedback"/)
      assert.equal(live.match(/open-type="feedback"/g)?.length, 1)
      assert.doesNotMatch(live, /<textarea|@tap=|@click=/)
    } else if (path === 'pages/common/webview.vue') {
      assert.match(live, /'care-second': secondAppearance, 'care-third': thirdAppearance/)
      assert.match(live, /class="care-page care-empty-screen care-safe-end"/)
      assert.doesNotMatch(live, /@\/mock\/|entry-second|appearance-themed/)
      assert.match(live, /kind="error"[\s\S]*?@primary="retry" @secondary="leaveWebpage"/)
    } else assert.doesNotMatch(live, /care-third/, path)
  }
})

test('家庭档案按应用、登录和本人身份验证，不按外观限制', () => {
  const directory = read('pages/family/directory.js')
  assert.doesNotMatch(directory, /store\/appearance|(?:first|second|third)Appearance/)
  assert.match(directory, /!isSessionAppCurrent\(\)[\s\S]*?!signedIn\.value[\s\S]*?owner !== profile\.value\?\.user_no[\s\S]*?role !== buyerRole\(\)/)
  assert.match(directory, /configurationStatus\.value === 'disabled'\) stop\(/)
})

test('C15 昵称整行输入，原生核验与手机号授权仍由账号页处理', () => {
  const form = page('ucenter/components/account_third')
  assert.match(form, /<label[^>]+for="account-nickname">昵称/)
  assert.match(form, /<input id="account-nickname"[^>]+type="nickname"[^>]+maxlength="100"/)
  assert.match(form, /\.field-block\s*\{[^}]+flex-direction:column/)
  assert.match(form, /\.nick-input\s*\{[^}]+box-sizing:border-box;[^}]+width:100%/)
  assert.match(form, /@nicknamereview="emit\('review', \$event.detail\)"/)
  const usage = page('ucenter/account').match(/<account-third[^>]+\/>/)[0]
  assert.match(usage, /mobile\.slice\(-4\)/)
  assert.match(usage, /@authorized="verifyPhone"/)
  assert.match(usage, /@save="save"/)
  assert.doesNotMatch(usage, /:mobile=|:account=/)
})

test('C15 注销列表使用带版本的原行，受限履约记录不展示原文，过期点击不跳转', () => {
  const result = ref({ locks: [
    { title: '服务中', note: '不应展示的详细地址', page: 'staff/detail' },
    { title: '订单', note: '未完成', page: 'orders/detail' },
  ] })
  const listVersion = ref(7), visits = []
  const ui = section('ucenter/closure', 'const fundKeys =', 'function visit(index)', 'groups, visitRow', {
    account: {}, result, listVersion, totals: () => ({}), visit: i => visits.push(i),
    groupOf: () => '订单', staffLink: x => x.page === 'staff/detail',
    canReadJob: () => false, action: () => '看订单',
  })
  const [staff, order] = ui.groups.value[0].rows
  assert.equal(staff.link, '')
  assert.doesNotMatch(staff.note, /详细地址/)
  ui.visitRow(order.id)
  listVersion.value++
  ui.visitRow(order.id)
  ui.visitRow('1')
  assert.deepEqual(visits, ['1'])
  assert.match(page('ucenter/components/closure_third'), /row.link && emit\('visit', row.id\)/)
})

test('C15 注销待办按组收起，保留所有原始行号和总数', () => {
  const expanded = {}
  const { visibleRows } = section('ucenter/components/closure_third', 'function visibleRows', '</script>',
    'visibleRows', { expanded })
  const orders = { name: '订单与售后', rows: Array.from({ length: 6 }, (_, i) => ({ id: '2-' + i })) }
  const cards = { name: '会员与权益', rows: orders.rows.slice(0, 4) }
  assert.deepEqual(visibleRows(orders), orders.rows.slice(0, 2))
  expanded[orders.name] = true
  assert.equal(visibleRows(orders).length, 6)
  assert.equal(visibleRows(orders)[5].id, '2-5')
  assert.equal(visibleRows(cards).length, 2)
  assert.equal(visibleRows({ ...cards, rows: cards.rows.slice(0, 3) }).length, 3)
})

test('C16 微信原生反馈保留，暂停页取暂停前的外观，网页重试沿用访问检查', () => {
  assert.match(page('ucenter/feedback'), /<button class="bc-primary" open-type="feedback">/)
  assert.match(page('common/service_paused'), /pausedAppearanceClass === 'appearance-themed appearance-c'/)
  assert.match(page('common/webview'), /@primary="retry" @secondary="leaveWebpage"/)
  assert.doesNotMatch(page('ucenter/components/feedback_third'), /open-type|@tap|@click/)
})

function directory() {
  const valid = ref(true), selection = { key: 'booking' }, actions = []
  const user = ref({ family: ['0001', '0002'].map(id => ({
    id, name: '小林', relation: '家人', birthday: '1990-01-01', phone: '1000000' + id,
    documents: { identity: 'DEMO-NOT-FOR-LIST' },
  })) })
  const ui = section('family/index', 'const valid = privatePage()', '// #endif', 'familyRows, choose, openDocs', {
    thirdAppearance: ref(true), secondAppearance: ref(false), user, selection, familyHint,
    privatePage: () => valid, onLoad: fn => fn({ pick: 'booking' }), onShow: fn => fn(),
    go: (route, args) => actions.push([route, args.id]), back: () => actions.push('back'),
    toast: msg => actions.push(msg),
  })
  return { ...ui, valid, selection, actions, user }
}

test('C17 同名档案只传必要的区分信息，证件入口和选人互不触发', () => {
  const d = directory()
  const rows = d.familyRows.value
  assert.match(rows[1].hint, /电话尾号 0002/)
  assert.doesNotMatch(JSON.stringify(rows), /1000000000|DEMO-|1990-01-01/)
  assert.equal(rows[0].docs, '已保存 1 项')
  assert.match(page('family/edit'), /新增将创建独立档案，已有档案保持不变/)
  d.openDocs(rows[0].id)
  assert.equal(d.selection.patientId, undefined)
  d.choose(rows[1].id)
  d.choose(rows[0].id)
  assert.equal(d.selection.patientId, rows[1].id)
  assert.deepEqual(d.actions, [['family/documents', '0001'], 'back'])
})

test('C17 预约过期、档案已删除和切换身份时，旧行不能回填', () => {
  const d = directory()
  d.selection.key = 'new-booking'
  d.choose('0001')
  d.user.value.family.pop()
  d.openDocs('0002')
  d.valid.value = false
  d.choose('0001')
  d.openDocs('0001')
  assert.equal(d.familyRows.value.length, 0)
  assert.equal(d.selection.patientId, undefined)
  assert.deepEqual(d.actions, ['预约已失效', '档案已失效'])
})

test('C18 会员进度跟随原升级依据，略过停用等级，最高级不显示下一档', () => {
  const a = ref({ level: { rank: 0 } })
  const m = { basis: 'count', levels: [
    { rank: 0 }, { rank: 1, enabled: false, count: 1 },
    { rank: 2, enabled: true, count: 5, amount: 50000 },
  ] }
  const ui = section('benefits/index', 'const level = computed', 'const purchases =', 'delta, next, amount', {
    a, m, progress: () => ({ count: 2, amount: 28000 }),
  })
  assert.equal(ui.delta.value, 3)
  m.basis = 'amount'
  assert.equal(ui.amount.value, true)
  assert.equal(ui.delta.value, 22000)
  a.value.level.rank = 2
  assert.equal(ui.next.value, undefined)
  assert.equal(ui.delta.value, 0)
  assert.match(page('benefits/cards'), /<pass-third[^>]+:badge="passState\(card, at\)"/)
})

test('C19 工作台按原身份和到期时刻显示操作，过期入口只能查看资格', () => {
  const p = ref({ name: '小林', rest: true, until: 101 }), time = ref(100)
  const ui = section('join/staff', 'const identity = computed', 'function toggleRest()', 'identity', { p, time })
  assert.equal(ui.identity.value.action, '恢复接单')
  p.value.rest = false
  assert.equal(ui.identity.value.action, '暂停接单')
  time.value++
  assert.equal(ui.identity.value.action, '查看资格')
  assert.match(page('join/components/board_third'), /identity\.expired \? emit\('skills'\) : emit\('rest'\)/)
  const mine = page('join/staff').split('class="bc-hero staff-hero"')[1].split('class="bc-hero staff-profile"')[0]
  assert.match(mine, /identity\.state/)
  assert.match(mine, /@tap="thirdReception"[\s\S]*identity\.action/)
  p.value = null
  assert.equal(ui.identity.value, null)
})

test('C20 收入分项沿用原金额格式，不向组件传订单或收款资料', () => {
  const source = page('staff/income')
  const binding = source.match(/<balance-third[^>]+\/>/)[0]
  for (const key of ['free', 'waiting', 'paused', 'frozen']) {
    assert.ok(binding.includes(':' + key + '="staffMoney(balance.' + key + ', \'\')"'))
  }
  assert.doesNotMatch(binding, /:order=|:wallet=|:dest=/)
  assert.match(source, /v-if="balance.owed"/)
})
