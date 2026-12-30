import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import * as schedule from '../utils/schedule.js'
import { finish, checkSlot } from '../utils/booking.js'
import { switchable } from '../utils/family.js'
import { staffView } from '../utils/staff.js'
import { day, minute, localTime } from '../utils/format.js'
import { services } from '../mock/services.js'

const script = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
  .split('</script>')[0].replace('<script setup>', '')
  .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '').replace(/^export /gm, '')
const plain = (value) => JSON.parse(JSON.stringify(value))
const today = schedule.toMs('2026-12-31', '00:00')
const hour = 60 * minute
const ref = (value) => ({ value })
const computed = (read) => ({ get value() { return read() } })

// 运行原 useStaff 与页面脚本，替换 uni 生命周期、导航和时钟。
function mount(second = true) {
  const team = schedule.createTeam()
  const p = team.find(x => x.id === 'chen')
  const active = ref(p.user)
  const user = ref({ id: p.user, application: p })
  const lab = { epoch: 1, role: '服务人员' }
  const clock = ref(today + 12 * hour)
  const orders = []
  const routes = [], notices = []
  const watchList = []
  function watch(source, change) {
    const get = typeof source === 'function' ? source : () => source.value
    let before = get()
    watchList.push(() => {
      const after = get()
      if (after === before) return
      const old = before
      before = after
      change(after, old)
    })
  }
  const flush = () => watchList.forEach(f => f())
  const bindings = {
    ...schedule, ref, computed, watch, services, localTime, finish, checkSlot, staffView, day,
    active, user, lab, team, secondAppearance: ref(second),
    allowed: computed(() => switchable(user.value.application, user.value)),
    businessTime: () => clock.value,
    records: () => orders.map(order => ({ order, account: { id: order.owner, team, orders } })),
    toast: msg => notices.push(msg), back: () => routes.push(['back']),
    go: (path, args) => routes.push([path, args]),
    setInterval: () => 1, clearInterval() {}, onUnload() {}, synchronizeOrders() {}, changeRole() {},
  }
  function page(name, query, expose) {
    const show = [], hide = [], load = []
    const context = { ...bindings, onLoad: f => load.push(f), onShow: f => show.push(f), onHide: f => hide.push(f) }
    const api = runInNewContext(script('store/staff.js') + '\n' + script('pages/staff/' + name + '.vue') +
      '\n;({' + expose + '})', context)
    load.forEach(f => f(query))
    show.forEach(f => f())
    return { ...api, hide: () => hide.forEach(f => f()) }
  }
  const calendar = page('schedule', {}, 'selected,move,calendar,agenda,reception,edit,detail,leave,expired')
  function editor(weekly = '0', date = today) {
    const vm = page('edit', { date: String(date), weekly },
      'rows,change,check,confirm,close,preview,error,available,stale,load')
    return {
      ...vm,
      save(id = vm.preview.value?.id) { vm.confirm({ currentTarget: { dataset: { id } } }) },
      set(kind, value, index = 0) { vm.change({ kind, value, index }) },
    }
  }
  const job = (data = {}) => {
    const order = {
      no: 'J' + orders.length, version: 1, owner: 'demo', status: '服务中', payment: '已付款',
      hold: p.id, assigned: p.id, start: today + 10 * hour, started: today + 10 * hour,
      item: { id: 'halfday', minutes: 240 }, name: '半天陪诊', extended: 30, reserved: 60,
      phone: '不可见', task: '不可见', patient: '不可见', segments: [], requirements: [], grants: {},
      ...data,
    }
    orders.push(order)
    return order
  }
  return { p, active, user, lab, clock, orders, routes, notices, calendar, editor, job, flush }
}

test('D06 北京时间跨年、月历固定六行，回今天、编辑和请假沿用选中日', () => {
  const { calendar: c, routes, clock } = mount()
  assert.equal(c.calendar.value.length, 42)
  assert.equal(c.calendar.value.find(d => d.today).t, today)
  c.move(1)
  assert.equal(c.selected.value, today + day)
  c.edit(true)
  c.leave()
  assert.deepEqual(plain(routes), [
    ['staff/edit', { date: today + day, weekly: 1 }], ['staff/leave', { date: today + day }],
  ])
  c.move(1)
  assert.equal(c.calendar.value.length, 42)
  c.move(-1)
  assert.equal(c.selected.value, today + day)
  clock.value = today + day
  c.reception()
  c.move(0)
  assert.equal(c.selected.value, today + day)
})

test('D06 保留同日请假与占用，区分加时和预留，隐藏未授权资料，拒绝旧详情', () => {
  const { calendar: c, p, job, routes } = mount()
  const o = job()
  job({ hold: 'other', name: '不可见' })
  p.leaves.push({ start: today + 17 * hour, end: today + 18 * hour, status: '待处理', reason: '不可见' })
  const d = c.calendar.value.find(x => x.today)
  assert.ok(d.busy && d.leave)
  const { events, free } = c.agenda.value
  assert.equal(events.length, 2)
  assert.equal(events[0].span, '10:00 – 14:30')
  assert.equal(events[0].reservedTo, '15:30')
  assert.equal(free, '08:00–10:00、15:30–17:00、18:00–20:00')
  assert.doesNotMatch(JSON.stringify(c.agenda.value), /不可见/)
  c.detail(events[0].link)
  o.version++
  c.detail(events[0].link)
  assert.equal(routes.length, 1)
  assert.equal(routes[0][0], 'staff/detail')
})

test('D06 暂停接单保留安排，资格到期不能误恢复，失权收回安排', () => {
  const { calendar: c, p, clock, routes, job } = mount()
  job()
  c.reception()
  assert.ok(p.rest)
  assert.equal(c.agenda.value.events.length, 1)
  p.until = clock.value
  c.reception()
  assert.equal(routes[0][0], 'staff/skills')
  assert.ok(p.rest)
  p.disabled = true
  assert.equal(c.agenda.value, undefined)
  assert.equal(c.calendar.value.length, 0)
  c.leave()
  assert.equal(routes.length, 1)
})

test('D07 单日全天休息、周重复跳过例外、恢复当前周规则，重复保存不生效', () => {
  const { p, calendar, editor, job } = mount()
  const order = job()
  const a = editor()
  a.set('rest')
  a.check()
  assert.equal(a.preview.value.affected.length, 1)
  assert.equal(a.preview.value.affected[0].held, '15:30')
  assert.equal(p.history.length, 0)
  const token = a.preview.value.id
  a.save(token)
  a.save(token)
  assert.equal(p.history.length, 1)
  assert.equal(order.assigned, p.id)
  assert.equal(order.reserved, 60)
  assert.match(order.scheduleReview, /原安排保留/)
  assert.equal(calendar.agenda.value.shifts.length, 0)
  const w = editor('1')
  w.set('from', '09:00')
  w.check()
  assert.equal(w.preview.value.affected.length, 0)
  w.save()
  assert.equal(calendar.agenda.value.daily, true)
  const r = editor()
  r.check(true)
  assert.equal(r.preview.value.slots[0].from, '09:00')
  r.save()
  assert.equal(calendar.agenda.value.daily, false)
  assert.equal(calendar.agenda.value.shifts[0].span, '09:00 – 20:00')
})

test('D07 相邻多段、项目选择、跨日和 24:00 由原校验裁定', () => {
  const { editor, p } = mount()
  const e = editor()
  e.set('to', '05:00')
  e.check()
  assert.match(e.error.value, /跨日/)
  e.set('to', '12:00')
  e.set('add')
  e.set('from', '11:59', 1)
  e.check()
  assert.match(e.error.value, /重叠/)
  e.set('from', '12:00', 1)
  e.set('midnight', null, 1)
  e.set('restrict')
  e.check()
  assert.match(e.error.value, /至少选择/)
  e.set('limit', 'halfday')
  e.check()
  e.save()
  assert.deepEqual(plain(schedule.ranges(p, today)), [[480,720,['halfday']],[720,1440]])
})

test('D07 同编号同版本新增占用或加时变化，旧弹层不能提交，须重新核对', () => {
  const { p, editor, job, routes } = mount()
  const o = job({ reserved: 0 })
  const e = editor()
  e.set('to', '15:00')
  e.check()
  const first = e.preview.value.id
  assert.equal(e.preview.value.affected.length, 0)
  o.reserved = 60
  e.save(first)
  assert.equal(p.revision, 1)
  assert.equal(e.preview.value.affected[0].held, '15:30')
  o.reserved = 90
  e.save()
  assert.equal(e.preview.value.affected[0].held, '16:00')
  assert.ok(e.preview.value.changed)
  e.save(first)
  assert.equal(routes.length, 0)
  e.save()
  assert.equal(p.revision, 2)
  assert.equal(routes.length, 1)
})

test('D07 付款暂留仅列占用时间，撤销原占用后重新预览', () => {
  const { p, editor, job, calendar } = mount()
  const o = job({ assigned: '', status: '待付款', name: '不可见', no: '不可见', started: 0, extended: 0, reserved: 0 })
  const e = editor()
  e.set('rest')
  e.check()
  assert.doesNotMatch(JSON.stringify([calendar.agenda.value, e.preview.value]), /不可见/)
  assert.match(e.preview.value.affected[0].time, /10:00.*14:00/)
  o.hold = ''
  e.save()
  assert.equal(e.preview.value.affected.length, 0)
  assert.equal(p.history.length, 0)
})

test('D07 拒绝被替换的草稿、旧版本、已关闭或切后台的确认，允许重读最新周排班', () => {
  const { p, editor } = mount()
  const e = editor()
  e.check()
  e.rows.value[0][0] = 510
  e.save()
  assert.match(e.error.value, /重新预览/)
  e.check()
  p.revision++
  p.week[schedule.weekday(today)] = [[600, 720]]
  e.save()
  assert.equal(e.stale.value, true)
  e.load()
  assert.equal(e.rows.value[0][0], 600)
  e.check()
  const old = e.preview.value.id
  e.close()
  e.check()
  e.save(old)
  e.hide()
  e.save()
  assert.equal(e.preview.value, null)
  assert.equal(p.history.length, 0)
})

test('D07 停用、换号、切回用户均收回原弹层，旧事件不能落到另一人', () => {
  for (const invalidate of [
    x => { x.p.disabled = true },
    x => { x.active.value = 'other' },
    x => { x.lab.role = '用户'; x.lab.epoch++ },
  ]) {
    const ctx = mount()
    const page = ctx.editor()
    page.check()
    invalidate(ctx)
    page.save()
    ctx.flush()
    assert.equal(page.preview.value, null)
    assert.equal(page.rows.value.length, 0)
    assert.equal(ctx.p.history.length, 0)
  }
})

test('D06 D07 保持 A/C 原月历与共享保存，拒绝无效日期直达', () => {
  const { calendar, editor, p } = mount(false)
  assert.equal(calendar.calendar.value.length, 33)
  assert.equal(editor('0', 'bad').available.value, false)
  const e = editor()
  e.set('rest')
  e.check()
  e.save()
  assert.equal(p.history.length, 1)
})
