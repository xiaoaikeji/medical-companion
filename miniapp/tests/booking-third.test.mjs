import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount } from '../utils/family.js'
import { services } from '../mock/services.js'
import { now, hospitalList } from '../mock/booking.js'
import { minute, day } from '../utils/format.js'
import { createTeam } from '../utils/schedule.js'
import { workerOptions } from '../utils/people.js'
import { bookingDays, bookingPeriods } from '../utils/booking-time.js'
import { homeAddress } from '../utils/native.js'
import * as booking from '../utils/booking.js'

const ref = value => ({ value })
const computed = read => ({ get value() { return read() } })
function page(name, context, fields) {
  const body = readFileSync(new URL('../pages/booking/' + name + '.vue', import.meta.url), 'utf8')
    .split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '').replace(/^import .*$/gm, '')
  return runInNewContext(body + '\n;({' + fields + '})', { ref, computed, reactive: v => v, watch() {}, ...context })
}

function form(id = 'halfday', person = '') {
  const account = localAccount('demo')
  account.team = createTeam()
  // 与 store/local.js 的离线体验账号保持一致。
  Object.assign(account.passes.find(c => c.id === 'first'), { ids: ['halfday'], minutes: 120 })
  const item = { ...services.find(x => x.id === id) }
  const routes = [], tips = [], place = {}, selection = {}, valid = ref(true)
  const common = {
    thirdAppearance: ref(true), secondAppearance: ref(false), privatePage: () => valid, place,
    regions: ref(['上海','北京']), toast: value => tips.push(value),
  }
  let show
  const vm = page('index', {
    ...common, ...booking, minute, day, bookingDays, bookingPeriods, selection,
    onLoad: fn => fn({ id, person }), onShow: fn => { show = fn }, onUnload() {},
    user: ref(account), businessTime: () => now, region: ref('上海'), refreshAccount() {},
    catalog: ref({ items: [item], days: 7 }), needsMobile: ref(false),
    bookingTeam: ref(account.team), selectableWorkers: (d, a) => workerOptions(a, d),
    go: (path, args) => routes.push({path, args}),
  }, 'd,send,reviewed,confirmBooking,closePanel,panel,blocked,errors,location,family,calendar,periods,chooseDay,dates,selectTime,selectWorker,openPlans,trial,choosePlan,viewCoupons,savePlan,total')
  const d = vm.d
  const pick = id => {
    vm.family()
    selection.patientId = id
    show()
  }
  const edit = (native) => {
    vm.location()
    assert.equal(routes.at(-1).path, 'booking/place')
    assert.deepEqual(Object.keys(routes.at(-1).args).sort(), ['home', 'region'])
    return page('place', {
      ...common, onLoad: fn => fn(routes.at(-1).args), back: show,
      uni: { chooseAddress: native }, homeAddress, hospitalList,
    }, 'city,campus,panel,value,message,search,list,choose,chooseHome')
  }
  show()
  return { vm, d, account, pick, edit, valid, show, item, tips, routes, place }
}

test('C 本人也需主动选择，预览后换人清除旧需求与授权，原单只提交一次', async () => {
  const { vm, d, account, pick, edit, routes } = form()
  Object.assign(d, { contact:'体验家人', phone:'10000000000', remark:'原备注' })
  await vm.send()
  assert.match(vm.errors.value.patient, /请选择/)
  assert.equal(account.orders.length, 0)
  vm.closePanel()
  pick('p1')
  assert.equal(d.remark, '原备注')
  const hospital = edit()
  hospital.search.value = '浦东'
  assert.equal(hospital.list.value.length, 1)
  hospital.choose(hospital.list.value[0])
  vm.calendar()
  vm.chooseDay(vm.dates.value[1])
  const target = vm.periods.value.flatMap(g => g.slots).find(s => !s.disabled)
  vm.selectTime(target.start)
  vm.closePanel()
  assert.equal(edit().campus.value, d.campus)
  assert.equal(d.start, target.start)
  await vm.send()
  assert.equal(vm.panel.value, '确认预约信息')
  await vm.confirmBooking()
  assert.equal(account.orders.length, 0)
  vm.closePanel()
  account.family.push({ id: 'p2', name: '体验家人' })
  d.grants = { medical: true }
  pick('p2')
  assert.equal(d.remark, '')
  assert.deepEqual(Object.keys(d.grants), [])
  await vm.send()
  vm.reviewed.value = true
  await Promise.all([vm.confirmBooking(), vm.confirmBooking()])
  assert.equal(account.orders.length, 1)
  assert.equal(account.orders[0].patientId, 'p2')
  assert.equal(account.orders[0].amount, 29800)
  assert.equal(routes.at(-1).path, 'booking/pay')
})

test('C 手填和微信地址都先确认跨城，取消与过期回调不改本单', async () => {
  const { d, pick, edit, valid, place } = form('home-nursing', 'chen')
  pick('p1')
  Object.assign(d, { contact:'体验',phone:'10000000000',start:now + 180 * minute, location:'上海 · 本次地址' })
  const old = edit(async () => { throw Error('deny') })
  await old.chooseHome()
  assert.equal(old.value.value, '本次地址')
  assert.match(old.message.value, /手动/)
  old.city.value = '北京'
  old.choose()
  assert.equal(old.panel.value, '切换服务地区')
  assert.equal(d.region, '上海')
  const other = edit(async () => ({ cityName:'北京市', countyName:'朝阳区', detailInfo:'示例路' }))
  await other.chooseHome()
  other.choose()
  assert.equal(d.region, '上海')
  other.choose(null, true)
  assert.deepEqual([d.region, d.patientId, d.contact, d.start, d.staffRequired], ['北京', 'p1','体验',0,true])
  assert.equal(d.location, '北京 · 朝阳区 示例路')
  const last = edit(async () => ({cityName:'上海',detailInfo:'无效输入'}))
  const pending = last.chooseHome()
  valid.value = false
  await pending
  last.choose(null, true)
  assert.equal(last.value.value, '朝阳区 示例路')
  assert.equal(place.result, null)
})

test('C 权益试选、领券返回不改已选方案，资料或账号失效不得提交', async () => {
  const { vm, d, pick, routes, show, item, valid, account } = form()
  Object.assign(d, { location:'体验医院',contact:'测试',phone:'10000000000',start: now + 120 * minute })
  pick('p1')
  vm.openPlans()
  vm.choosePlan(vm.trial.value.choices.find(p => p.id === 'first'))
  assert.equal(vm.trial.value.total.amount, 0)
  vm.viewCoupons()
  assert.equal(routes.at(-1).args.service, 'halfday')
  show()
  assert.equal(vm.trial.value.total.amount, 0)
  vm.closePanel()
  assert.equal(vm.total.value.amount, 29800)
  assert.equal(d.item.minutes, 240)
  assert.equal(account.passes.find(c => c.id === 'first').count, 1)
  await vm.send()
  vm.reviewed.value = true
  item.stopped = true
  assert.equal(vm.blocked.value, '项目已停止履约')
  await vm.confirmBooking()
  assert.equal(account.orders.length, 0)
  item.stopped = false
  vm.closePanel()
  await vm.send()
  valid.value = false
  await vm.confirmBooking()
  assert.equal(account.orders.length, 0)
})
