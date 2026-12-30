import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import test from 'node:test'
import assert from 'node:assert/strict'
import { midnight } from '../utils/schedule.js'
import { day, minute, localTime } from '../utils/format.js'
import { changeRequest, mayAmend, amend } from '../utils/arrangements.js'
import { finish } from '../utils/booking.js'
import { extraBlockReason } from '../utils/fulfillment.js'

const ref = value => ({ value })
const computed = get => ({ get value() { return get() } })
const noop = () => {}
const base = Date.parse('2026-12-17T09:00:00+08:00')
function mount(name, row, exports) {
  const script = readFileSync(new URL('../pages/orders/' + name + '.vue', import.meta.url), 'utf8')
    .split('<script setup>')[1].split('</script>')[0]
    .replace(/\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*$/gm, '')
  const account = { id:'mine', orders:[row] }
  const context = {
    currentOrder: () => ({ order: ref(row) }), user: ref(account), ref, computed, reactive: x => x,
    watch:noop, onLoad:fn=>fn(), onShow:noop, back:noop, thirdAppearance:ref(true), secondAppearance:ref(false),
    midnight, day, minute, localTime, businessTime:()=>base, finish, extraBlockReason, amend, mayAmend, changeRequest,
    checkSlot:(_, d)=>({ empty: localTime(d.start).endsWith('11:00') }),
  }
  return runInNewContext(script + '\n;({' + exports + '})', context)
}

test('C 改期快捷时段已满仍保留所选日，自选时分后提交一次，原预约不移动', () => {
  const o = { owner:'mine', version:1, status:'待服务', payment:'已付款', item:{}, days:5, start:base+day }
  const ui = mount('change',o,'switchTo,selectTime,dates,clockBase,patch,message,timeChange,reason,save')
  ui.switchTo('改期')
  ui.selectTime(ui.dates.value[3])
  assert.match(ui.message.value,/已满/)
  assert.equal(ui.patch.value.start,undefined)
  assert.equal(ui.clockBase.value,ui.dates.value[3])
  ui.timeChange({ detail:{ value:'13:35' } })
  assert.equal(ui.patch.value.summary,'2026-12-20 13:35')
  assert.equal(ui.clockBase.value,ui.patch.value.start)
  assert.equal(ui.dates.value.includes(ui.patch.value.start),false)
  ui.reason.value = '时间调整'
  ui.save()
  const pending = o.change
  ui.save()
  assert.equal(o.change,pending)
  assert.equal(o.change.patch.start,ui.patch.value.start)
  assert.equal(o.start,base+day)
})

test('C 变更只在原版本可提交，失效后无权打开联系人、地址或送出申请', () => {
  const o = { owner:'mine', version:1, status:'待服务', payment:'已付款', item:{}, days:2 }
  const ui = mount('change',o,'switchTo,canEdit,selectTime,patch,family,address,reason,save')
  ui.switchTo('改期')
  ui.selectTime(base+day)
  o.version++
  assert.equal(ui.canEdit.value,false)
  ui.reason.value='测试'
  ui.family()
  ui.address()
  ui.save()
  assert.equal(o.change,undefined)
})

test('C 改期选择器在换号失权后才返回，不读原订单或旧日期', () => {
  const row = {owner:'mine', version:1, status:'待服务', payment:'已付款', item:{}, days:3}
  const ui = mount('change',row,'switchTo,o,patch,timeChange')
  ui.switchTo('改期')
  ui.o.value = null
  ui.timeChange({ detail:{ value:'12:15' } })
  assert.equal(ui.patch.value.start,undefined)
})

test('C 加时按原单位和已生效延长试算，分段未明确只查原笔，交接不宣称延时', () => {
  const o = { owner:'mine', status:'服务中', started:base, item:{minutes:120,extraUnitMinutes:30,extra:18.01}, extended:20 }
  const ui = mount('extra',o,'extension,action,units,querying,canDismiss')
  ui.units.value = 3
  assert.equal(ui.extension.value.amount,5403)
  assert.equal(ui.extension.value.end,base+230*minute)
  for(const value of [0,-1,Number.MAX_SAFE_INTEGER,'']) {
    ui.units.value=value
    assert.equal(ui.extension.value,null)
  }
  o.extra = { minutes:60, amount:3602, status:'核实中', paymentNo:'original' }
  o.handover = { status:'待客服交接' }
  assert.equal(ui.extension.value.amount,3602)
  assert.equal(ui.querying.value,true)
  assert.equal(ui.canDismiss.value,false)
  assert.equal(ui.action.value,'查询原补款')
  assert.equal(o.extended,20)
})
