<script setup>
import BookingThird from './components/booking_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { careIcons } from '@/config/care-icons.js'
import { serviceDuration } from '@/utils/catalog.js'
import { computed } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { addPoints, claim, refreshAccount } from '@/utils/benefits.js'
import { ref, reactive, watch } from 'vue'
import { onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { privatePage, user, go, back, selection, toast, lab, businessTime, bookingTeam, selectableWorkers } from '@/store/local.js'
import { binding, needsMobile, verifyPhone } from '@/store/account.js'
import { catalog, region, regions } from '@/store/catalog.js'
import { place } from '@/store/booking.js'
import { familyHint } from '@/utils/family.js'
import { cardLabel, pointsUnavailable } from '@/utils/benefit-display.js'
import { settle } from '@/utils/settlement.js'
import { applyBookingPlace, changeBookingRegion, checkSlot, windowFor, pickPatient, draftIssues, needsEmergency, previewPlan, confirmPlan, quote, submit } from '@/utils/booking.js'
import { bookingDays, bookingPeriods } from '@/utils/booking-time.js'
import { simulation } from '@/mock/booking.js'
import { localTime, formatTime, day, money } from '@/utils/format.js'

function useBookingForm() {
const valid = privatePage()

const d = reactive({
  key: 'D' + Date.now(),
  requested: '',
  patientId: '',
  contact: '',
  phone: '',
  location: '',
  region: '',
  task: '',
  delivery: '',
  ability: '',
  care: {},
  start: 0,
  remark: '',
  emergency: '',
  emergencyPhone: '',
  reuse: false,
  plan: '',
  usePoints: true,
  scenario: '',
})
const dismiss = ref(false)
const panel = ref(''),
  dayIndex = ref(0),
  message = ref(''),
  mode = ref(''),
  busy = ref(false),
  original = ref(''),
  error = ref(false)
watch(
  () => [d.patientId, d.item?.id, d.start],
  () => {
    duplicate = false
  }
)
const previous = ref(''),
  suggested = ref('')
const patient = computed(() => user.value?.family?.find((p) => p.id === d.patientId))
const person = computed(() => bookingTeam.value.find(p => p.id === d.requested))
const agency = computed(() => d.item.category === 'agency')
const elder = computed(() => d.item.category === 'sharedchild')
const home = computed(() => elder.value || d.item.category === 'nursing' || d.item.id === 'chronic')
const urgent = computed(() => needsEmergency(d.item))
const attempted = ref(false)
const checkedPhone = ref(false)
const checkedCare = ref(false)
const reviewed = ref(false)
const nextRegion = ref('')
const currency = (cents) => '¥' + (cents / 100).toFixed(2)
const addTime = computed(() => d.item.extra ? '加时每小时 ¥' + d.item.extra + '，需双方确认后另付' : '本项目不支持付费加时')
const notice = computed(() => addTime.value + '。' +
  (elder.value ? '代购、门票、交通' : '挂号、检查、药品、停车和寄送') + '等费用请直接付给收费方，平台及人员不垫付。')
const issues = computed(() => valid.value && d.item ? draftIssues(user.value, d) : {})
const firstIssue = computed(() => Object.values(issues.value)[0])
const errors = computed(() => attempted.value ? issues.value : {})
const emergencyError = computed(() => issues.value.emergency || issues.value.emergencyPhone)
const careLabel = computed(() => {
  if (emergencyError.value) return '请确认紧急联系人'
  if (d.ability) return '指定' + d.ability
  if (d.care.confirmed || (urgent.value && !emergencyError.value)) return '已确认'
  return '照护偏好与能力'
})
let baseItem
const trial = ref(null)
const total = computed(() => quote(user.value, d))
const selectedPass = computed(() =>
  total.value?.pass ? user.value?.passes?.find((c) => c.id === total.value.pass) || null : null,
)
const planDisplay = computed(() => {
  const t = total.value
  if (!t) return ''
  const labelFn = typeof cardLabel === 'function' ? cardLabel : (c) => '卡号 ' + c.id
  const passTag = selectedPass.value ? ' · ' + labelFn(selectedPass.value) : ''
  if (t.reason === '请先确认时间' && t.pass) return t.label + passTag + '（选时间后确认）'
  if (t.reason) return t.reason
  return t.label + passTag
})
// 勾选只针对当前显示的费用和方案，变价或重选权益需要再次核对。
watch(() => valid.value && d.item && [total.value.id, total.value.amount, total.value.reason].join('|'), () => {
  reviewed.value = false
})
const trialDuration = computed(() => trial.value && serviceDuration({ ...d.item, minutes: trial.value.minutes }))
const pointReason = computed(() => trial.value && pointsUnavailable(trial.value.total, d.item, user.value.points))
function choiceInfo(plan) {
  if (plan.pass) {
    const pass = user.value.passes.find((c) => c.id === plan.pass)
    return [pass && cardLabel(pass), plan.reason || plan.info].filter(Boolean).join(' · ')
  }
  return plan.reason || pointsUnavailable(plan, d.item, user.value.points) ||
    (plan.points ? '用 ' + plan.points + ' 分抵 ¥' + money(plan.credit) : '保留积分')
}
function openPlans() {
  trial.value = previewPlan(user.value, d, baseItem)
  panel.value = '结算方式'
}
function viewCoupons() {
  if (!valid.value || !trial.value || dismiss.value) return
  if (!detailed.value) return go('benefits/index', { tab: 'coupons' })
  // 领券后报价列表可能重新排序，仍沿用进弹层前的本单方案，确认才换券。
  if (!d.plan) d.plan = total.value.id
  go('benefits/index', { tab: 'coupons', service: d.item.id })
}
function choosePlan(plan) {
  if (dismiss.value || plan.reason) return
  trial.value = previewPlan(user.value, d, baseItem, plan.id, trial.value.usePoints)
}
function togglePoints() {
  if (dismiss.value || pointReason.value) return
  // 锁定试选方案，避免关闭积分后排序变化导致自动换券。
  trial.value = previewPlan(user.value, d, baseItem, trial.value.plan, !trial.value.usePoints)
}
function serviceChanged() {
  const live = catalog.value?.items.find(x => x.id === d.item.id)
  return !live || live.stopped || !!live.offSale !== !!baseItem.offSale || catalog.value.days !== d.days ||
    live.price !== baseItem.price || live.minutes !== baseItem.minutes
}
function savePlan() {
  if (!valid.value || dismiss.value || !trial.value) return
  if (trial.value.total.reason) return closePanel()
  if (serviceChanged()) return warn('项目或开放条件已变更，请返回项目重新核对')
  const result = confirmPlan(user.value, d, baseItem, trial.value, businessTime())
  if (result.error) {
    trial.value = previewPlan(user.value, d, baseItem, trial.value.plan, trial.value.usePoints)
    return toast(result.error)
  }
  if (result.changed) reviewed.value = false
  dismiss.value = true
}
const limit = computed(() => windowFor(d))
const constraints = computed(() => checkSlot(user.value, d))
const preferences = { language: '沟通语言', mobility: '行动情况', needs: '照护需求' }
const otherWorkers = computed(() => valid.value && d.item ? selectableWorkers(d, user.value) : [])
const staffName = computed(() => d.staffRequired ? '请选择安排方式' : d.requested ? person.value?.name || '原指定人员' : '平台安排')
const staffWarning = computed(() => {
  if (!valid.value || !d.item) return ''
  if (d.staffRequired) return '地区已变更，请重新指定人员或明确选择平台安排'
  if (!d.requested || otherWorkers.value.some(p => p.id === d.requested)) return ''
  if (d.start && constraints.value.error && !constraints.value.staffConflict) return ''
  if (d.start && constraints.value.empty) return ''
  return '原指定人员当前不可约，请换人或改期'
})
watch(staffWarning, value => { if (value) reviewed.value = false })
const fieldWarnings = computed(() => ({
  ...errors.value,
  phone: attempted.value || checkedPhone.value ? issues.value.phone : '',
  emergency: attempted.value ? emergencyError.value : '',
}))
const scheduleHint = computed(() => {
  if (limit.value.reason) return limit.value.reason
  if (!d.start || staffWarning.value) return ''
  const slot = constraints.value
  return slot.error || (slot.empty ? '该时段无人可接，可改期或申请客服协调。' : '')
})
const blocked = computed(() => {
  if (!d.item || previous.value) return ''
  const item = catalog.value?.items.find(s => s.id === d.item.id)
  if (!item || item.stopped) return item ? '项目已停止履约' : '项目已下架'
  return serviceChanged() ? '项目或预约条件有变化，请返回服务详情重新核对' : ''
})
function selectWorker(id) {
  if (dismiss.value) return
  if (id && !otherWorkers.value.some(p => p.id === id)) return toast('该人员已不可约，请重选')
  if (d.staffRequired || d.requested !== id) {
    reviewed.value = false
    d.grants = {}
    message.value = ''
  }
  d.requested = id
  d.staffRequired = false
  dismiss.value = true
}
onLoad((q) => {
  const item = catalog.value?.items.find((i) => i.id === q.id)
  if (!valid.value || !item) return
  const old = user.value.orders.find((o) => o.no === q.again)
  baseItem = { ...item }
  d.item = { ...item }
  d.region = old?.region || region.value
  d.price = Math.round(item.price * 100)
  d.days = catalog.value.days
  if (q.pass) {
    d.plan = q.group ? q.pass + '-' + q.group : q.pass
    const p = previewPlan(user.value, d, baseItem)
    if (p.total.pass === q.pass && (!p.total.reason || p.total.reason === '请先确认时间')) {
      d.item.minutes = p.minutes
    } else {
      message.value = '所选套餐卡当前不可用（' + (p.total.reason || '权益已变更') + '），请重新选择结算方式'
    }
  }
  d.requested = old?.assigned || old?.requested || q.person || ''
  if (old) {
    suggested.value = user.value.family.find((p) => p.id === old.patientId)?.name || '原档案已失效'
    message.value = '再次预约，请确认人员、服务对象和新的时段'
  }
})
onShow(() => {
  if (!valid.value) return
  d.clockAt = businessTime()
  refreshAccount(user.value)
  // 从领券页回来时更新可选权益，保留弹层里的试选，不写入预约。
  if (panel.value === '结算方式' && trial.value)
    trial.value = previewPlan(user.value, d, baseItem, trial.value.plan, trial.value.usePoints)
  if (selection.key === d.key) {
    if (pickPatient(d, selection.patientId)) {
      checkedCare.value = reviewed.value = false
      for (const key in fields) delete fields[key]
    }
    selection.key = selection.patientId = ''
  }
  if (place.key === d.key && place.result) {
    const next = place.result
    place.result = null
    if (!regions.value.includes(next.region)) return warn('该地区未开通，请重新选择服务地点')
    const moved = next.region !== d.region
    const recheck = !!(d.location || d.start || d.undecided || moved)
    if (moved) checkedCare.value = false
    if (applyBookingPlace(d, next) && recheck) {
      reviewed.value = false
      message.value = '服务地点已变更，请重新核对人员和时间'
    }
  }
})
onUnload(() => {
  if (place.key === d.key) {
    place.key = ''
    place.result = null
  }
})
function switchCity(city) {
  if (!regions.value.includes(city) || !changeBookingRegion(d, city)) return
  checkedCare.value = reviewed.value = false
  message.value = thirdAppearance.value ? '已切换服务地，服务对象与联系人已保留' : '已切换服务地，保留对象与联系人，请重新核对地点、人员和时间'
}
function chooseRegion(city) {
  if (city === d.region) return closePanel()
  nextRegion.value = city
  panel.value = '切换服务地区'
}
function family() {
  selection.key = d.key
  selection.patientId = ''
  go('family/index', { pick: d.key })
}
function location() {
  place.key = d.key
  // 编辑时只在当前草稿的地点通道回显，不把地址写进路由或持久化。
  place.result = thirdAppearance.value && d.location ? {
    region: d.region, campus: d.campus, location: d.location, district: d.district,
  } : null
  go('booking/place', { region: d.region, home: home.value ? 1 : 0 })
}
const fields = reactive({})
function care() {
  if (!patient.value) return toast('请先选择服务对象')
  for (const k in preferences) fields[k] = d.care[k] ?? patient.value[k] ?? ''
  panel.value = '本次照护'
}
function closePanel() {
  trial.value = null
  dismiss.value = false
  panel.value = ''
}
function saveCare() {
  checkedCare.value = true
  if (emergencyError.value) return
  d.care.confirmed = true
  dismiss.value = true
}
function selectTime(start, coordination = false) {
  if (dismiss.value) return
  const s = checkSlot(user.value, { ...d, start })
  if (s.error) return toast(s.error)
  if (s.empty && !coordination) return toast('该时段暂不可约，可改期或申请协调')
  if (d.start !== start || d.undecided) reviewed.value = false
  d.start = start
  d.undecided = false
  message.value = ''
  dismiss.value = true
}
function chooseDay(x) {
  if (!x.disabled) dayIndex.value = x.i
}
const dates = computed(() => bookingDays(d, limit.value))
const periods = computed(() =>
  bookingPeriods(user.value, d, dates.value[dayIndex.value], limit.value.earliest)
)
const dayFull = computed(() => periods.value.every((group) => group.slots.every((slot) => slot.disabled)))
const unstaffed = computed(() => periods.value.flatMap(g => g.slots).filter(s => s.unstaffed))
function calendar() {
  d.clockAt = businessTime()
  dayIndex.value = Math.max(
    0,
    dates.value.findIndex((x) => (d.start ? x.start <= d.start && x.start + day > d.start : !x.disabled))
  )
  panel.value = '服务时间'
}
function simulate(e) {
  const index = +e.detail.value
  mode.value = simulation[index]
  if (index === 17 || index === 18) lab.verifyMobile = index === 17
  d.scenario = [2, 3, 4, 5, 6, 15].includes(index) ? mode.value : ''
  message.value = ''
  d.unavailableId = index === 3 ? d.requested : ''
  if (index === 1)
    Object.assign(d, {
      contact: '体验家属',
      phone: '10000000000',
      task: agency.value ? '代取检查报告' : '',
      delivery: agency.value ? '当面交接' : '',
    })
  if (index === 7) {
    const a=user.value
    if(!a.level.rank)a.level={rank:1,source:'体验赠送'}
    if(!a.pointLog.some(l=>l.no==='体验积分'))addPoints(a,3000,'体验积分','活动赠分')
    claim(a,'service')
    d.plan = ''
  }
  if (index === 8 && user.value.coupons[0]) {
    d.plan = user.value.coupons[0].id
    user.value.coupons[0].expires = 0
  }
  if (index === 7 || index === 8) d.item.minutes = previewPlan(user.value, d, baseItem).minutes
  if (index === 11) d.offset = (d.offset || 0) + 1
  if (index === 12 && user.value.passes[0]) user.value.passes[0].expires = 0
  if (index === 16) error.value = true
}
function warn(s) {
  message.value = s
  panel.value = '请核对预约'
}
let duplicate = false
async function send(coordinate = false, confirming = false) {
  if (!valid.value || busy.value || dismiss.value) return
  panel.value = ''
  if (previous.value) return showOrder(user.value.orders.find((x) => x.no === previous.value))
  attempted.value = true
  if (firstIssue.value) {
    message.value = ''
    panel.value = '请核对预约'
    return
  }
  if (!regions.value.includes(d.region)) return warn('服务地区未开通')
  if (needsMobile.value) return warn('请先验证账号手机')
  if (staffWarning.value) return warn(staffWarning.value)
  if (d.start && constraints.value.error) return warn(constraints.value.error)
  if (total.value.reason) return warn(total.value.reason + '，请重新选择结算方式')
  if (secondAppearance.value && !reviewed.value) return warn('请阅读并确认服务内容和费用说明')
  if (detailed.value && !coordinate && !duplicate && !confirming) {
    panel.value = '确认预约信息'
    return
  }
  if (detailed.value && !reviewed.value) return warn('请重新核对预约信息')
  const shown = total.value
  d.clockAt = businessTime()
  if (mode.value === '提交时变价') {
    reviewed.value = false
    d.price += 1000
    d.item.price = d.price / 100
    mode.value = ''
    return warn('服务售价已从 ¥' + money(shown.price) + ' 变为 ¥' + money(d.price) + '，请确认新的合计后再提交')
  }
  busy.value = true
  if (mode.value === '慢响应') await new Promise((r) => setTimeout(r, 1800))
  busy.value = false
  if (!valid.value) return
  if (mode.value === '提交失败') {
    mode.value = ''
    return warn('网络不可用，已保留草稿，请重试')
  }
  if (serviceChanged())
    return warn('项目或开放条件已变更，请返回项目重新核对')
  if (needsMobile.value) return warn('请先验证账号手机')
  d.clockAt = businessTime()
  if (staffWarning.value) return warn(staffWarning.value)
  const r = submit(user.value, d, shown, { coordinate, duplicate, standardMinutes: baseItem.minutes })
  duplicate = false
  if (r.error) return warn(r.error)
  if (r.duplicate) {
    original.value = r.duplicate
    panel.value = '可能重复预约'
    return
  }
  if (r.empty) {
    panel.value = '暂无人可接'
    return
  }
  previous.value = r.order.no
  if (mode.value === '提交超时') return warn('提交超时，请重试以查询原单，不会重复下单')
  showOrder(r.order)
}
function reviewDraft() {
  if (thirdAppearance.value && !previous.value && total.value.reason)
    return total.value.reason === '请先确认时间' ? calendar() : openPlans()
  return send()
}
function confirmBooking() {
  if (!valid.value || panel.value !== '确认预约信息' || dismiss.value) return
  if (thirdAppearance.value && !reviewed.value) return toast('请核对服务内容和费用说明')
  return send(false, true)
}
function showOrder(o) {
  if (o.status === '待付款' && !o.amount) settle(user.value, o)
  go(
    o.status === '待付款' ? 'booking/pay' : o.status === '待客服协调' ? 'orders/detail' : 'booking/result',
    { no: o.no },
    true
  )
}
function refuse() {
  message.value = '未授权，预约草稿已保留，可重新验证账号手机'
  toast('未授权，预约草稿已保留')
  panel.value = ''
}
function again() {
  duplicate = true
  send()
}
  return {
    valid, d, panel, dismiss, busy, message, patient, home, urgent, checkedPhone, checkedCare, attempted,
    errors, issues, fieldWarnings, firstIssue, emergencyError, staffName, careLabel, reviewed, total, trial,
    trialDuration, choosePlan, togglePoints, savePlan, pointReason, planDisplay, choiceInfo, openPlans, notice, currency,
    family, location, care, saveCare, calendar, limit, dates, dayIndex, periods, chooseDay, selectTime, closePanel, reviewDraft,
    error, blocked, suggested, elder, agency, scheduleHint, person, staffWarning, constraints,
    mode, simulate, previous, refuse, addTime, chooseRegion, switchCity, nextRegion, confirmBooking, dayFull, unstaffed,
    otherWorkers, selectWorker, preferences, fields, viewCoupons, original, again, send, selectedPass,
  }
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useBookingForm } from './live-form.js'
import { localTime, formatTime } from '@/utils/format.js'
import { amount as money } from '../orders/display.js'
// #endif

const detailed = computed(() => secondAppearance.value || thirdAppearance.value)
const booking = useBookingForm()
const {
  valid, d, panel, dismiss, busy, message, patient, home, urgent, checkedPhone, checkedCare, attempted,
  errors, issues, fieldWarnings, firstIssue, emergencyError, staffName, careLabel, reviewed, total, trial,
  trialDuration, choosePlan, togglePoints, savePlan, pointReason, planDisplay, choiceInfo, openPlans, notice, currency,
  family, location, care, saveCare, calendar, limit, dates, dayIndex, periods, chooseDay, selectTime, closePanel, reviewDraft,
  confirmBooking,
} = booking
// #ifdef PEIZHEN_PREVIEW
const {
  error, blocked, suggested, elder, agency, scheduleHint, person, staffWarning, constraints,
  mode, simulate, previous, refuse, addTime, chooseRegion, switchCity, nextRegion, dayFull, unstaffed,
  otherWorkers, selectWorker, preferences, fields, viewCoupons, original, again, send, selectedPass,
} = booking
// #endif
// #ifndef PEIZHEN_PREVIEW
const {
  statusText, failed, reload, patients, patientLabel, selectPatient, maskedPhone, pickTime, pickDate, firstDate, selectedDate, last,
  receipt, viewOrder, overlaps, bookAnother, viewPrevious,
} = booking
// #endif
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view v-if="valid" class="care-page bc checkout" :class="{ 'care-second': secondAppearance, 'booking-c': thirdAppearance }">
    <view class="care-header"><custom-page-header :title="thirdAppearance ? '填写预约' : secondAppearance ? '填写服务订单' : '确认订单'" :inverse="!detailed" back /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-page-status
      v-if="error || !d.item"
      theme-class="care-state"
      kind="error"
      title="预约资料暂不可用"
      description="请返回重选或重试"
      :primary="d.item ? '重新加载' : '返回上一页'"
      @primary="d.item ? (error = false) : back()"
    />
    <custom-page-status v-else-if="thirdAppearance && blocked" theme-class="care-state" kind="empty"
      :title="blocked" primary="返回重选" @primary="back()" />
    <template v-else>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <template v-if="d.item">
    <!-- #endif -->
      <view v-if="busy" class="sending" @touchmove.stop.prevent>正在核对预约，请稍候</view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <booking-third v-if="thirdAppearance"
        :item="d.item" :region="d.region" :home="home" :elder="elder" :agency="agency" :urgent="urgent"
        :message="message" :errors="fieldWarnings" :patient="patient ? patient.name + ' · ' + familyHint(patient, user.family) : ''"
        :suggested="suggested" :contact="d.contact" :phone="d.phone" :task="d.task" :delivery="d.delivery"
        :location="d.location" :time="d.start ? formatTime(d.start) : d.undecided ? '待补时间' : ''"
        :time-hint="!d.start && !d.undecided && !limit.reason ? '最早可约 ' + formatTime(limit.earliest) : ''"
        :conflict="scheduleHint" :staff="d.staffRequired ? '请重新选择安排方式' : staffName" :staff-warning="d.staffRequired ? '' : staffWarning" :care-label="careLabel"
        :remark="d.remark" :plan="planDisplay" :notice="notice"
        @open="panel = $event" @family="family" @contact="d.contact = $event" @phone="d.phone = $event"
        @blur="checkedPhone = true" @task="d.task = $event" @location="location" @calendar="calendar"
        @care="care" @remark="d.remark = $event" @plans="openPlans" />
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <booking-third v-if="thirdAppearance" :item="d.item" :region="d.region" :home="home" :urgent="urgent"
        :message="message" :errors="fieldWarnings" :patient="patientLabel" :contact="d.contact" :phone="d.phone"
        :location="d.location" :time="d.start ? formatTime(d.start) : ''"
        :time-hint="!d.start && !limit.reason ? '最早可约 ' + formatTime(limit.earliest) : ''"
        :staff="staffName" :care-label="careLabel" :plan="planDisplay" :notice="notice"
        @open="panel = $event" @family="family" @contact="d.contact = $event" @phone="d.phone = $event"
        @blur="checkedPhone = true" @location="location" @calendar="calendar" @care="care" @plans="openPlans" />
      <!-- #endif -->
      <template v-else-if="secondAppearance">
        <view class="steps">
          <view class="progress" />
          <view class="step-names"><text>填写订单</text><text>{{ !total.reason && !total.amount ? '确认权益' : '在线支付' }}</text><text>专人服务</text><text>服务完成</text></view>
        </view>
        <view class="bc-card service-card bc-between" hover-class="bc-press" @tap="panel = '服务内容'">
          <view class="bc-grow"><text class="mark">小艾</text>{{ d.item.name }}</view>
          <text class="info">ⓘ  服务内容</text>
        </view>
        <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
        <view class="bc-card contacts">
          <view class="bc-row patient" hover-class="bc-press" @tap="family">
            <text class="required">服务对象</text>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <text class="bc-val" :class="{ placeholder: !patient }">{{
              patient ? patient.name + ' · ' + familyHint(patient, user.family) :
                suggested ? '原对象 ' + suggested + ' · 去确认' : '请选择服务对象'
            }} ›</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <text class="bc-val" :class="{ placeholder: !patient }">{{ patientLabel || '请选择服务对象' }} ›</text>
            <!-- #endif -->
          </view>
          <view v-if="errors.patient" class="field-error">{{ errors.patient }}</view>
          <view class="bc-row contact-pair">
            <text class="required">联系人</text>
            <input class="contact" aria-label="本单联系人" v-model="d.contact" :cursor-spacing="126" placeholder="姓名" />
            <text class="required">联系电话</text>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <input class="phone" aria-label="联系电话" v-model="d.phone" type="number" maxlength="11" :cursor-spacing="126"
              placeholder="请填写联系电话" @blur="checkedPhone = true" />
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <input class="phone" aria-label="联系电话" v-model="d.phone" type="text" maxlength="30" :cursor-spacing="126"
              placeholder="请填写联系电话" @blur="checkedPhone = true" />
            <!-- #endif -->
          </view>
          <view v-if="errors.contact" class="field-error">{{ errors.contact }}</view>
          <view v-if="issues.phone && (attempted || checkedPhone)" class="field-error">{{ issues.phone }}</view>
        </view>
        <view class="bc-card booking-info">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="bc-title">{{ agency ? '代办信息' : home ? '上门信息' : '预约信息' }}</view>
          <template v-if="agency">
            <view class="bc-row"><text class="required">办理事项</text>
              <input class="task" v-model="d.task" :cursor-spacing="126" placeholder="如代取检查报告" />
            </view>
            <view v-if="errors.task" class="field-error">{{ errors.task }}</view>
            <view class="bc-row delivery" @tap="panel = '交接方式'">
              <text class="required">交接方式</text><text class="bc-val">{{ d.delivery || '请选择' }} ›</text>
            </view>
            <view v-if="errors.delivery" class="field-error">{{ errors.delivery }}</view>
          </template>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="bc-title">{{ home ? '上门信息' : '预约信息' }}</view>
          <!-- #endif -->
          <view class="bc-row compact-row">
            <view class="required region" aria-role="button" hover-class="bc-press" @tap="panel = '服务地区'">{{ d.region }} ▾</view>
            <view class="location bc-between bc-grow" hover-class="bc-press" @tap="location">
              <!-- #ifdef PEIZHEN_PREVIEW -->
              <text :class="{ required: !agency }">{{ elder ? '长者所在地' : home ? '服务地址' : '就诊医院' }}</text>
              <text class="bc-val" :class="{ placeholder: !d.location }">{{ d.location || (agency ? '可后补' : home ? '请填写地址' : '请选择院区') }} ›</text>
              <!-- #endif -->
              <!-- #ifndef PEIZHEN_PREVIEW -->
              <text class="required">{{ home ? '服务地址' : '就诊医院' }}</text>
              <text class="bc-val" :class="{ placeholder: !d.location }">{{ d.location || (home ? '请填写地址' : '请选择院区') }} ›</text>
              <!-- #endif -->
            </view>
          </view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="hint" :class="{ invalid: errors.location }">{{ errors.location ||
            (agency ? '医院、证件可后补。时间未定可选择稍后补时间。' : elder ? '按长者所在地安排，可留家属电话，无需长者手机。' :
              home ? '请填写本次上门的详细地址。' : '按实际院区安排，可手动填写未收录的医院。') }}</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="hint" :class="{ invalid: errors.location }">{{ errors.location ||
            (home ? '请填写本次上门的详细地址。' : '按实际院区安排，可手动填写未收录的医院。') }}</view>
          <!-- #endif -->
          <view class="bc-row compact-row date" hover-class="bc-press" @tap="calendar">
            <text class="required">服务时间</text>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <text class="bc-val" :class="{ placeholder: !d.start }">{{ d.start ? formatTime(d.start) : d.undecided ? '待补时间' : '请选择时间' }} ›</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <text class="bc-val" :class="{ placeholder: !d.start }">{{ d.start ? formatTime(d.start) : '请选择时间' }} ›</text>
            <!-- #endif -->
          </view>
          <view class="hint" :class="{ invalid: errors.time || limit.reason }">{{ errors.time || limit.reason ||
            ('最早可约 ' + formatTime(limit.earliest) + '，' + serviceDuration(d.item) + (d.item.perVisit ? '，按次计费。' : '服务。')) }}</view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="bc-row staff" aria-role="button" hover-class="bc-press" @tap="panel = '服务人员'">
            <text>指定服务人员（{{ d.requested || d.staffRequired ? staffName : '默认由平台安排' }}）</text><view class="switch" :class="{ assigned: person }" />
          </view>
          <view v-if="staffWarning" class="bc-alert reselect" @tap="panel = '服务人员'">{{ staffWarning }} ›</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="bc-row staff" @tap="panel = '服务人员'">服务人员<text class="bc-val">{{ staffName }} ›</text></view>
          <!-- #endif -->
          <view v-if="urgent" class="bc-row care" @tap="care">
            <text class="required">照护与紧急联系</text><text class="bc-val">{{ careLabel }} ›</text>
          </view>
          <view v-if="attempted && emergencyError" class="field-error">{{ emergencyError }}</view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view v-if="d.start && !staffWarning && (constraints.error || constraints.empty)" class="bc-alert">{{
            constraints.error || '当前时段暂时无人可接，可改时间或提交客服协调' }}</view>
          <!-- #endif -->
          <view class="bc-between base-price">服务基础费用<text>{{ currency(d.price) }}</text></view>
          <view class="bc-between plan" hover-class="bc-press" @tap="openPlans">
            会员 / 次卡<text class="bc-val">{{ planDisplay }} ›</text>
          </view>
          <view class="bc-between bill" hover-class="bc-press" @tap="panel = '费用明细'">
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <text>{{ constraints.empty ? '预估金额' : '应付金额' }} ⓘ</text>
            <text>{{ total.reason ? '请重选' : currency(total.amount) }}</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <text>应付金额 ⓘ</text><text>{{ total.reason || currency(total.amount) }}</text>
            <!-- #endif -->
          </view>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="!agency" class="bc-card preference">
          <view class="bc-between care-link" @tap="care">
            <view class="bc-title">服务人员能力</view><text class="bc-link">{{ urgent ? '照护与紧急联系' : '本次照护' }} ›</text>
          </view>
          <view class="bc-options">
            <view v-for="v in ['', '英语', '日语']" :key="v" class="bc-chip"
              :class="{ 'bc-on': v === d.ability }" @tap="d.ability = v">{{ v === d.ability ? '●' : '○' }} {{ v || '不指定' }}</view>
          </view>
          <view class="hint">指定能力后，仅匹配具备该能力的服务人员。</view>
        </view>
        <view class="bc-card requirements">
          <view class="bc-title">服务需求</view>
          <textarea class="remark" v-model="d.remark" :cursor-spacing="126" maxlength="140" placeholder="请简要描述您的服务需求…" />
        </view>
        <view class="hint terms"><text>预约须知　</text>{{ d.item.extra ? '' : d.item.notice }} {{ notice }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="hint terms"><text>预约须知　</text>{{ notice }}</view>
        <!-- #endif -->
      </template>
      <template v-else>
      <view class="bc-card">
        <view class="bc-title">服务信息</view>
        <view class="bc-between"
          ><view class="icon"><image :src="careIcons.document" /></view
          ><view class="bc-grow"
            ><view class="name">{{ d.item.name }}</view
            ><view class="summary">{{ d.item.summary }}</view></view
          ><text class="price">¥{{ money(d.price) }}</text></view
        >
      </view>
      <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
      <view class="bc-card">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="bc-title">{{ agency ? '代办信息' : home ? '上门信息' : '就诊信息' }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="bc-title">{{ home ? '上门信息' : '就诊信息' }}</view>
        <!-- #endif -->
        <view class="bc-row patient" hover-class="bc-press" @tap="family">
          <text class="required">服务对象</text>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <text class="bc-val" :class="{ placeholder: !patient, pending: !patient && suggested }">{{
            patient ? patient.name + ' · ' + familyHint(patient, user.family) :
              suggested ? '原对象 ' + suggested + ' · 去确认' : '请选择服务对象'
          }} ›</text>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
            <text class="bc-val" :class="{ placeholder: !patient }">{{ patientLabel || '请选择服务对象' }} ›</text>
          <!-- #endif -->
        </view>
        <view v-if="errors.patient" class="field-error">{{ errors.patient }}</view>
        <view class="bc-row staff" hover-class="bc-press" @tap="panel = '服务人员'">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          服务人员<text class="bc-val">{{ d.requested ? '指定 ' + staffName : staffName }} ›</text>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          服务人员<text class="bc-val">{{ staffName }} ›</text>
          <!-- #endif -->
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="staffWarning" class="bc-alert reselect" @tap="panel = '服务人员'">{{ staffWarning }} ›</view>
        <!-- #endif -->
        <view class="bc-row">
          <text class="required">本单联系人</text>
          <input class="contact" v-model="d.contact" :cursor-spacing="120" placeholder="请填写联系人姓名" />
        </view>
        <view v-if="errors.contact" class="field-error">{{ errors.contact }}</view>
        <view class="bc-row">
          <text class="required">联系电话</text>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <input class="phone" v-model="d.phone" type="number" maxlength="11" :cursor-spacing="120"
            placeholder="本次可接听的电话" @blur="checkedPhone = true" />
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <input class="phone" v-model="d.phone" type="text" maxlength="30" :cursor-spacing="120"
            placeholder="本次可接听的电话" @blur="checkedPhone = true" />
          <!-- #endif -->
        </view>
        <view v-if="issues.phone && (checkedPhone || attempted)" class="field-error">{{ issues.phone }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <template v-if="agency">
          <view class="bc-row">
            <text class="required">办理事项</text>
            <input class="task" v-model="d.task" :cursor-spacing="120" placeholder="如代取检查报告" />
          </view>
          <view v-if="errors.task" class="field-error">{{ errors.task }}</view>
          <view class="bc-row delivery" hover-class="bc-press" @tap="panel = '交接方式'">
            <text class="required">交接方式</text>
            <text class="bc-val" :class="{ placeholder: !d.delivery }">{{ d.delivery || '请选择' }} ›</text>
          </view>
          <view v-if="errors.delivery" class="field-error">{{ errors.delivery }}</view>
        </template>
        <!-- #endif -->
        <view class="bc-row location" hover-class="bc-press" @tap="location">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <text :class="{ required: !agency }">{{ elder ? '长者所在地' : home ? '本次地址' : '服务医院' }}</text>
          <text class="bc-val" :class="{ placeholder: !d.location, pending: agency && !d.location }">{{
            d.location || d.region + (agency ? ' · 可后补' : ' · 请选择')
          }} ›</text>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <text class="required">{{ home ? '本次地址' : '服务医院' }}</text>
          <text class="bc-val" :class="{ placeholder: !d.location }">{{ d.location || d.region + ' · 请选择' }} ›</text>
          <!-- #endif -->
        </view>
        <view v-if="errors.location" class="field-error">{{ errors.location }}</view>
        <view class="bc-row date" hover-class="bc-press" @tap="calendar">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <text class="required">{{ agency ? '时间安排' : '服务时间' }}</text>
          <text class="bc-val" :class="{ placeholder: !d.start, pending: d.undecided }">{{
            d.start ? localTime(d.start) : d.undecided ? '待补时间' : agency ? '选择时段或稍后补' : '选择可约时段'
          }} ›</text>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <text class="required">服务时间</text>
          <text class="bc-val" :class="{ placeholder: !d.start }">{{ d.start ? localTime(d.start) : '选择服务时间' }} ›</text>
          <!-- #endif -->
        </view>
        <view v-if="errors.time" class="field-error">{{ errors.time }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="!agency" class="bc-row care" hover-class="bc-press" @tap="care">
          <text :class="{ required: urgent }">{{ urgent ? '照护与紧急联系' : '本次照护' }}</text>
          <text class="bc-val" :class="{ placeholder: emergencyError || careLabel === '照护偏好与能力' }">{{ careLabel }} ›</text>
        </view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="urgent" class="bc-row care" hover-class="bc-press" @tap="care">
          <text class="required">紧急联系</text><text class="bc-val">{{ careLabel }} ›</text>
        </view>
        <!-- #endif -->
        <view v-if="attempted && emergencyError" class="field-error">{{ emergencyError }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="bc-note" v-if="agency">医院、证件可后补。时间未定时，请在时间安排中选择稍后补时间。</view>
        <view v-if="elder" class="bc-note">按长者所在地安排服务，可留家属电话，无需长者手机或医疗资料。</view>
        <view v-if="d.start && !staffWarning && (constraints.error || constraints.empty)" class="bc-alert">{{
          constraints.error || '当前时段暂时无人可接，可改时间或提交客服协调'
        }}</view>
        <!-- #endif -->
      </view>
      <view class="bc-card">
        <view class="bc-title">费用明细</view>
        <view class="bc-row"
          >服务费用<text>¥{{ money(d.price) }}</text></view
        >
        <view class="bc-row" aria-role="button" hover-class="bc-press" @tap="openPlans"
          >结算与优惠<text class="bc-val">{{ planDisplay }} ›</text></view
        >
        <view class="bc-row" v-if="total.off"
          >{{ total.pass ? '占用1次' : '优惠' }}<text>−¥{{ money(total.off) }}</text></view
        >
        <view class="bc-row" v-if="total.points"
          >使用 {{ total.points }} 积分<text>−¥{{ money(total.credit) }}</text></view
        >
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="bc-row"
          >备注<input v-model="d.remark" :cursor-spacing="120" placeholder="选填，可填写特殊需求"
        /></view>
        <view class="bc-note"
          >{{ serviceDuration(d.item) }} · {{ d.item.includes.join('、') }}。{{ d.item.notice }}</view
        >
        <view class="bc-note"
          >{{
            d.item.extra ? '加时每小时 ¥' + d.item.extra + '，需双方确认后另付' : '本项目不支持付费加时'
          }}。挂号、检查、药品、停车等现场自付，平台及人员不垫付。</view
        >
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="bc-note">{{ serviceDuration(d.item) }} · {{ notice }}</view>
        <!-- #endif -->
      </view>
      </template>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <picker class="simulate" :range="simulation" @change="simulate"
        ><view class="bc-note bc-spaced">开发预览 · {{ mode || '切换预约样例' }} ›</view></picker
      >
      <!-- #endif -->
      <view class="bc-bar">
        <view v-if="thirdAppearance" class="fee-link" aria-role="button" hover-class="bc-press" @tap="panel = '费用明细'">
          <view class="fee">
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <text v-if="!total.reason">{{ constraints.empty ? '预估' : '应付' }}</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <text v-if="!total.reason">应付</text>
            <!-- #endif -->
            <text class="amount">{{ total.reason ? '费用待核对' : '¥' + money(total.amount) }}</text>
          </view>
          <text class="detail-label">明细</text>
        </view>
        <view v-else-if="secondAppearance" class="review">
          <view class="ack" aria-role="checkbox" :aria-checked="reviewed" @tap="reviewed = !reviewed">
            <text class="check" :class="{ checked: reviewed }">{{ reviewed ? '✓' : '' }}</text>我已阅读并确认
          </view>
          <text class="bc-link" @tap="panel = '服务内容'">《服务内容》</text>和<text class="bc-link" @tap="panel = '费用明细'">《费用说明》</text>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-else class="bc-small"
          >{{ constraints.empty ? '预估' : '合计' }}
          <text class="bc-money amount">{{ total.reason ? '请重选' : '¥' + money(total.amount) }}</text></view
        >
        <custom-phone-authorization class="account-gate" v-if="needsMobile && !previous" label="验证账号手机" :disabled="binding"
          @authorized="verifyPhone" @denied="refuse" @failed="toast('验证失败，预约草稿已保留')">
          <view class="bc-primary verify">{{ binding ? '正在验证…' : '验证账号手机' }}</view>
        </custom-phone-authorization>
        <view v-else class="bc-primary submit" :class="{ waiting: secondAppearance && !reviewed && !previous }" hover-class="bc-press" @tap="reviewDraft">{{
          busy
            ? '正在提交…'
            : previous
              ? '重试查询'
              : thirdAppearance ? (total.reason === '请先确认时间' ? '选择时间' : total.reason ? '核对费用' : '核对预约')
              : !total.amount && !total.reason
                ? '确认使用权益'
                : secondAppearance ? (total.reason ? '重新核对费用' : '确认订单（' + (constraints.empty ? '预估 ' : '应付 ') + currency(total.amount) + '）') : '提交订单'
        }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-else class="bc-small">合计 <text class="bc-money amount">{{ total.reason || currency(total.amount) }}</text></view>
        <view class="bc-primary submit" hover-class="bc-press" @tap="reviewDraft">
          {{ busy ? '正在核对…' : total.reason ? '核对费用' : '核对预约' }}
        </view>
        <!-- #endif -->
      </view>
      <custom-panel v-if="panel" :second="detailed" :title="panel === '服务时间' ? '选择服务时间' : panel === '服务内容' ? d.item.name + panel : panel" :dismiss="dismiss" @close="closePanel">
        <template v-if="panel === '服务内容'">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="explanation">{{ thirdAppearance ? '' : d.item.name }}{{ d.item.perVisit ? '按次收费，' : '含' }}{{ serviceDuration(d.item) }}。{{ d.item.includes.join('、') }}。{{ addTime }}。</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="explanation">{{ d.item.name }} · {{ serviceDuration(d.item) }}。{{ notice }}</view>
          <!-- #endif -->
          <view class="bc-primary understood" hover-class="bc-press" @tap="dismiss = true">{{ thirdAppearance ? '返回填写' : '我知道了，开始预约' }}</view>
        </template>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <template v-if="panel === '服务地区'">
          <view class="bc-options">
            <view v-for="city in regions" :key="city" class="bc-chip region-choice" :class="{ 'bc-on': d.region === city }"
              @tap="chooseRegion(city)">{{ city }}</view>
          </view>
          <view v-if="!regions.length" class="bc-note">暂无可预约地区，请返回服务列表查看。</view>
        </template>
        <template v-if="panel === '切换服务地区'">
          <view class="explanation">从{{ d.region }}切换至{{ nextRegion }}，保留服务对象和本单联系人。请重新确认地点、时间、指定人员与紧急联系。</view>
          <view class="bc-between">
            <view class="bc-line bc-grow" @tap="panel = '服务地区'">返回</view>
            <view class="bc-primary bc-grow confirm-region" @tap="switchCity(nextRegion); dismiss = true">确认切换</view>
          </view>
        </template>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <template v-if="panel === '选择服务对象'">
          <view v-for="p in patients" :key="p.id" class="bc-row patient" hover-class="bc-press" @tap="selectPatient(p)">
            <view class="bc-grow">{{ p.label }}</view><text class="bc-link">{{ patient?.id === p.id ? '✓ 已选' : '选择' }}</text>
          </view>
          <view v-if="!patients.length" class="bc-note">暂无可用档案，请先在家庭档案中添加服务对象。</view>
        </template>
        <template v-if="panel === '服务地区'">
          <view class="bc-row">当前地区<text class="bc-val">{{ d.region }}</text></view>
          <view class="bc-note">如需切换地区，请返回后重新选择服务项目。</view>
        </template>
        <!-- #endif -->
        <template v-if="panel === '确认预约信息'">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="bc-row">服务对象<text class="bc-val">{{ patient?.name }}</text></view>
          <view class="bc-row">本单联系人<text class="bc-val">{{ d.contact }} · {{ d.phone.slice(0, 3) }}****{{ d.phone.slice(-4) }}</text></view>
          <view class="bc-row">服务地点<text class="bc-val">{{ d.campus || !d.location ? d.region + ' · ' : '' }}{{ d.location || '待核实' }}</text></view>
          <view class="bc-row">服务时间<text class="bc-val">{{ d.start ? localTime(d.start) : '下单后补时间' }}</text></view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="bc-row">服务对象<text class="bc-val">{{ patientLabel }}</text></view>
          <view class="bc-row">本单联系人<text class="bc-val">{{ d.contact }} · {{ maskedPhone }}</text></view>
          <view v-if="urgent" class="bc-row">紧急联系<text class="bc-val">{{ d.reuse ? '沿用本单联系人' : d.emergency + ' · 尾号 ' + d.emergencyPhone.trim().slice(-4) }}</text></view>
          <view class="bc-row">服务地点<text class="bc-val">{{ d.region }} · {{ d.location }}</text></view>
          <view class="bc-row">服务时间<text class="bc-val">{{ localTime(d.start) }}</text></view>
          <!-- #endif -->
          <view class="bc-row">服务人员<text class="bc-val">{{ staffName }}</text></view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <template v-if="agency">
            <view class="bc-row">办理事项<text class="bc-val">{{ d.task }}</text></view>
            <view class="bc-row">交接方式<text class="bc-val">{{ d.delivery }}</text></view>
          </template>
          <!-- #endif -->
          <view class="bc-row">{{ d.item.name }} · {{ serviceDuration(d.item) }}<text class="bc-val">{{ planDisplay }}</text></view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view v-if="thirdAppearance" class="bc-note">{{ d.item.includes.join('、') }}</view>
          <view class="bc-between bill">{{ constraints.empty ? '预估金额' : '应付金额' }}<text>{{ total.reason || currency(total.amount) }}</text></view>
          <view class="bc-note">{{ constraints.empty ? '暂时无人可接，客服协调前不收费。' : total.pass ? '确认后占用 1 次卡次，不发起支付。' : notice }}</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view v-if="total.off" class="bc-row">优惠<text>−{{ currency(total.off) }}</text></view>
          <view v-if="total.points" class="bc-row">使用 {{ total.points }} 积分<text>−{{ currency(total.credit) }}</text></view>
          <view class="bc-between bill">应付金额<text>{{ currency(total.amount) }}</text></view>
          <view class="bc-note">{{ total.info }}</view>
          <view class="bc-note">{{ notice }}</view>
          <view class="bc-note">{{ total.pass ? '提交后占用 1 次卡次。' : total.coupon || total.points ? '提交后占用所选权益。' : '' }}{{ total.amount ? '提交后仍需付款，不会自动扣款。' : '提交后仍需单独确认权益结清。' }}</view>
          <!-- #endif -->
          <view v-if="thirdAppearance" class="ack" aria-role="checkbox" :aria-checked="reviewed" @tap="reviewed = !reviewed">
            <view class="check" :class="{ checked: reviewed }" />已核对服务内容和费用说明
          </view>
          <view class="bc-between">
            <view class="bc-line bc-grow" @tap="dismiss = true">返回修改</view>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <view class="bc-primary bc-grow confirm-order" :class="{ locked: thirdAppearance && !reviewed }" @tap="confirmBooking">{{ busy ? '正在提交…' : thirdAppearance && total.pass && !constraints.empty ? '确认用卡' : '确认提交' }}</view>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <view class="bc-primary bc-grow confirm-order" :class="{ locked: thirdAppearance && !reviewed }" @tap="confirmBooking">{{ busy ? '正在提交…' : '确认提交' }}</view>
            <!-- #endif -->
          </view>
        </template>
        <template v-if="panel === '费用明细'">
          <view class="bc-row">{{ d.item.name }} · {{ serviceDuration(d.item) }}<text v-if="!thirdAppearance || total.off || total.credit || total.reason">{{ currency(d.price) }}</text></view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="bc-note"><text v-if="!thirdAppearance || user.points > 0">可用 {{ Math.max(0, user.points) }} 分 · </text>{{ pointsUnavailable(total, d.item, user.points) || (total.points ? '已计入本次抵扣' : '本次保留积分') }}</view>
          <view v-if="total.reason" class="bc-alert">{{ total.reason }}，请重新选择</view>
          <template v-else>
            <view class="bc-row">{{ thirdAppearance && total.id === 'member' ? '会员优惠' : total.label }}{{ total.pass ? ' · 占用1次' : '' }}<text>{{ total.off ? '−' + currency(total.off) : '无抵扣' }}</text></view>
            <view v-if="total.points" class="bc-row">使用 {{ total.points }} 积分<text>−{{ currency(total.credit) }}</text></view>
            <view class="bc-between bill">{{ constraints.empty ? '预估金额' : '应付金额' }}<text>{{ currency(total.amount) }}</text></view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view v-if="total.reason" class="bc-alert">{{ total.reason }}</view>
          <template v-else>
            <view class="bc-row">{{ planDisplay }}<text>{{ total.pass ? '使用 1 次' : total.off ? '−' + currency(total.off) : '无优惠' }}</text></view>
            <view v-if="total.points" class="bc-row">使用 {{ total.points }} 积分<text>−{{ currency(total.credit) }}</text></view>
            <view class="bc-between bill">应付金额<text>{{ currency(total.amount) }}</text></view>
          <!-- #endif -->
          </template>
          <view class="bc-note">{{ notice }}</view>
          <view class="bc-between">
            <view class="bc-line bc-grow" @tap="openPlans">选择结算方式</view>
            <view class="bc-primary done bc-grow" @tap="dismiss = true">返回填写</view>
          </view>
        </template>
        <template v-if="panel === '服务时间'">
          <view v-if="limit.reason" class="bc-alert">{{ limit.reason }}</view>
          <view v-else class="calendar">
            <view class="calendar-heading">
              <view class="bc-title">服务日期</view>
              <view>
                <text v-if="dates.length > 5" :class="{ 'narrow-only': dates.length === 6 }">左右滑动 · </text>
                <!-- #ifdef PEIZHEN_PREVIEW -->
                可约至 {{ dates[dates.length - 1].date }}
                <!-- #endif -->
                <!-- #ifndef PEIZHEN_PREVIEW -->
                可约至 {{ last }}
                <!-- #endif -->
              </view>
            </view>
            <scroll-view class="date-rail" scroll-x enhanced :show-scrollbar="false"
              :scroll-into-view="'date-' + Math.max(0, dayIndex - 2)">
              <view class="days">
                <view v-for="x in dates" :key="x.i" :id="'date-' + x.i"
                  class="day" :class="{ 'bc-on': dayIndex === x.i, 'bc-muted': x.disabled }"
                  aria-role="button" :aria-disabled="x.disabled" :aria-pressed="dayIndex === x.i"
                  :hover-class="x.disabled ? 'none' : 'slot-pressed'" :hover-start-time="0"
                  :hover-stay-time="70" @tap="chooseDay(x)">
                  <text class="weekday">{{ x.label }}</text>
                  <text>{{ x.date }}</text>
                </view>
              </view>
            </scroll-view>
            <view class="calendar-heading">
              <view class="bc-title">开始时间</view>
              <view class="duration"><image :src="careIcons.clock" mode="aspectFit" />{{ serviceDuration(d.item) }}</view>
            </view>
            <view class="period" v-for="group in periods" :key="group.label">
              <text class="period-label">{{ group.label }}</text>
              <view class="slots">
                <view v-for="x in group.slots" :key="x.start" class="time"
                  :class="{ 'bc-muted': x.disabled, 'bc-on': x.start === d.start }"
                  aria-role="button" :aria-disabled="x.disabled" :aria-pressed="x.start === d.start"
                  :hover-class="x.disabled ? 'none' : 'slot-pressed'" :hover-start-time="0"
                  :hover-stay-time="70" @tap="selectTime(x.start)">
                  <text>{{ x.label }}</text>
                  <text v-if="detailed" class="time-state">{{ x.disabled ? '不可约' : x.start === d.start ? '已选' : '可选' }}</text>
                </view>
              </view>
            </view>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <view v-if="dayFull" class="bc-alert">当天暂无可约时段，请换个日期{{ d.requested ? '或重新选人' : '' }}。</view>
            <view v-if="d.requested && dayFull" class="bc-link reselect" @tap="panel = '服务人员'">重新选人 ›</view>
            <view v-if="unstaffed.length && !d.requested" class="coord-slots">
              <view class="bc-note">以下时段暂无人可接，可选意向时间再申请协调，暂不收费。</view>
              <view class="bc-options"><view v-for="s in unstaffed" :key="s.start" class="bc-chip wish"
                @tap="selectTime(s.start, true)">{{ s.label }} 待协调</view></view>
            </view>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <picker v-if="d.days >= 31" mode="date" :start="firstDate" :end="last" :value="selectedDate" @change="pickDate">
              <view class="bc-row">更多日期<text class="bc-link">{{ selectedDate }} ›</text></view>
            </picker>
            <picker mode="time" @change="pickTime">
              <view class="bc-row">其他开始时间<text class="bc-link">选择时分 ›</text></view>
            </picker>
            <!-- #endif -->
            <view class="earliest">最早可约 {{ formatTime(limit.earliest).replace('-', '/') }} · 具体以排班为准</view>
          </view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view v-if="agency" class="bc-line undecided" hover-class="bc-press"
            @tap="d.start = 0; d.undecided = true; reviewed = false; dismiss = true">稍后与客服补时间</view>
          <!-- #endif -->
        </template>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <template v-if="panel === '交接方式'"
          ><view
            v-for="s in ['当面交接', '寄送到家', '由客服联系确认']"
            :key="s"
            class="bc-row delivery-option"
            @tap="d.delivery = s; dismiss = true"
            >{{ s }}<text>›</text></view
          ></template
        >
        <template v-if="panel === '服务人员'">
          <view v-if="staffWarning" class="bc-alert">{{ staffWarning }}</view>
          <view v-if="detailed && !otherWorkers.length" class="bc-note">暂时没有可指定的人员，请改选时间或由平台安排。</view>
          <view
            class="bc-row platform"
            @tap="selectWorker('')"
            >平台安排<text class="bc-link">{{ !d.requested && !d.staffRequired ? '✓ 已选' : '选择 ›' }}</text></view
          >
          <view
            class="bc-row option"
            v-for="p in otherWorkers"
            :key="p.id"
            @tap="selectWorker(p.id)"
            >{{ p.name }}<text>{{ p.district || d.region }} {{ d.requested === p.id ? '✓ 已选' : '›' }}</text></view
          >
        </template>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <template v-if="panel === '服务人员'">
          <view class="bc-row platform" @tap="dismiss = true">{{ staffName }}<text class="bc-link">✓ 已选</text></view>
        </template>
        <!-- #endif -->
        <template v-if="panel === '本次照护'">
          <view class="bc-note">修改仅对本单生效，不影响家庭档案。</view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view v-for="(v, k) in preferences" :key="k" class="bc-row"
            >{{ v }}<input v-model="fields[k]" :cursor-spacing="120" placeholder="选填" /><text
              class="bc-link"
              @tap="d.care[k] = fields[k]"
              >{{ d.care[k] === fields[k] ? '已确认' : '确认' }}</text
            ></view
          >
          <view class="bc-note">指定能力才限制人选</view>
          <view class="bc-options"
            ><view
              v-for="x in ['', '英语', '日语']"
              :key="x"
              class="bc-chip ability"
              :class="{ 'bc-on': d.ability === x }"
              @tap="d.ability = x"
              >{{ x || '不指定' }}</view
            ></view
          >
          <!-- #endif -->
          <template v-if="urgent">
            <view class="bc-row reuse" hover-class="bc-press" @tap="d.reuse = !d.reuse">
              <text class="required">紧急联系</text>
              <text class="bc-link">{{ d.reuse ? '✓ 同本单联系人 · 改填' : '沿用本单联系人' }}</text>
            </view>
            <template v-if="!d.reuse">
              <view class="bc-row">
                <text class="required">紧急联系人</text>
                <input class="emergency" v-model="d.emergency" placeholder="请填写姓名" :cursor-spacing="100" />
              </view>
              <view class="bc-row">
                <text class="required">紧急电话</text>
                <!-- #ifdef PEIZHEN_PREVIEW -->
                <input class="emergency-phone" v-model="d.emergencyPhone" type="number" maxlength="11"
                  placeholder="请填写联系电话" :cursor-spacing="100" />
                <!-- #endif -->
                <!-- #ifndef PEIZHEN_PREVIEW -->
                <input class="emergency-phone" v-model="d.emergencyPhone" type="text" maxlength="30"
                  placeholder="请填写联系电话" :cursor-spacing="100" />
                <!-- #endif -->
              </view>
              <view v-if="(attempted || checkedCare) && emergencyError" class="field-error">{{ emergencyError }}</view>
            </template>
          </template>
          <view class="bc-primary done" hover-class="bc-press" @tap="saveCare">保存已确认内容</view>
        </template>
        <template v-if="panel === '结算方式' && trial">
          <view class="bc-note">仅试算，不扣权益。会员优惠与优惠券二选一。</view>
          <view v-for="p in trial.choices" :key="p.id" :id="'plan-' + p.id" class="bc-row choice"
            :class="{ selected: !p.reason && trial.total.id === p.id, unavailable: p.reason }"
            :hover-class="p.reason ? 'none' : 'bc-press'" @tap="choosePlan(p)">
            <view class="bc-grow">
              <text v-if="!p.reason && trial.total.id === p.id" class="selected-label">✓ 已选</text>
              {{ p.label }}
              <view v-if="!thirdAppearance || p.pass || p.reason || trial.total.id !== p.id" class="bc-note">{{ choiceInfo(p) }}</view>
            </view>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <text v-if="!p.reason && (!thirdAppearance || trial.total.id !== p.id)" class="bc-link">实付 ¥{{ money(p.amount) }}</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <text v-if="!p.reason && (!thirdAppearance || trial.total.id !== p.id)" class="bc-link">应付 {{ currency(p.amount) }}</text>
            <!-- #endif -->
          </view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="bc-row coupons" hover-class="bc-press" @tap="viewCoupons">
            领取优惠券<text class="bc-link">去领券 ›</text>
          </view>
          <view class="bc-row points" :hover-class="pointReason ? 'none' : 'bc-press'" @tap="togglePoints">
            <view class="bc-grow">
              可用积分 {{ Math.max(user.points, 0) }}
              <view class="bc-note">{{ pointReason ||
                (d.item.pointsRate ?? 100) + ' 分抵 1 元，最多抵 ' + (d.item.pointsCap ?? 10) + '%' }}</view>
            </view>
            <text v-if="!pointReason" class="toggle" :class="{ enabled: trial.usePoints }">
              {{ trial.usePoints ? '✓ 已启用' : '使用积分' }}
            </text>
          </view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view v-if="trial.canToggle || pointReason" class="bc-row points" @tap="togglePoints">
            <view class="bc-grow">
              <text v-if="trial.total.available !== null">可用积分 {{ trial.total.available }}</text>
              <view class="bc-note">{{ pointReason }}</view>
            </view>
            <text v-if="trial.canToggle" class="toggle" :class="{ enabled: trial.usePoints }">{{ trial.usePoints ? '✓ 已启用' : '使用积分' }}</text>
          </view>
          <!-- #endif -->
          <view class="plan-summary">
            <view v-if="!trial.total.reason && detailed" class="bc-note breakdown">
              <text v-if="!thirdAppearance || trial.total.off || trial.total.credit">售价 {{ currency(d.price) }} · </text>{{ trial.total.pass ? '用卡 1 次' : trial.total.coupon ? '用券 1 张' : thirdAppearance && trial.total.id === 'member' ? '会员优惠' : trial.total.label }}{{ trial.total.off ? ' −' + currency(trial.total.off) : '' }} · {{ trialDuration }}
            </view>
            <view class="bc-between payable" v-if="!trial.total.reason">
              <text v-if="!thirdAppearance || trial.total.points">本次用 {{ trial.total.points }} 分，抵 ¥{{ money(trial.total.credit) }}</text>
              <text class="due">应付 ¥{{ money(trial.total.amount) }}</text>
            </view>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <view v-else class="bc-alert">{{ trial.total.reason }}，请重新选择</view>
            <view class="bc-primary done save-plan" hover-class="bc-press" @tap="savePlan">{{ trial.total.reason ? '返回' : '确认选择' }}</view>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <view v-else class="bc-alert">{{ trial.total.reason }}</view>
            <view v-if="!trial.total.reason" class="bc-primary done save-plan" hover-class="bc-press" @tap="savePlan">{{ busy ? '正在试算…' : '确认选择' }}</view>
            <!-- #endif -->
          </view>
        </template>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <template v-if="panel === '请核对预约'"
          ><view class="bc-alert">{{ message || firstIssue }}</view
          ><view v-if="staffWarning && (message === staffWarning || firstIssue === issues.staff && issues.staff)" class="bc-between">
            <view class="bc-line bc-grow" @tap="calendar">改时间</view>
            <view class="bc-primary bc-grow" @tap="panel = '服务人员'">重新选人</view>
          </view>
          <view v-else class="bc-primary done" hover-class="bc-press" @tap="dismiss = true">知道了</view></template
        >
        <template v-if="panel === '可能重复预约'">
          <view class="bc-note">该对象已有相同项目预约 {{ original }}</view>
          <view class="bc-between"
            ><view class="bc-line original" @tap="go('orders/detail', { no: original })">查看原单</view
            ><view class="bc-primary again" @tap="again">仍要另约</view></view
          >
        </template>
        <template v-if="panel === '暂无人可接'">
          <view class="bc-note">该时段暂时无人可接，可改时间或提交客服协调，暂不收费。</view>
          <view class="bc-between"
            ><view class="bc-line" @tap="calendar">改时间</view
            ><view class="bc-primary coordinate" @tap="send(true)">提交客服协调</view></view
          >
        </template>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <template v-if="panel === '请核对预约'">
          <view class="bc-alert">{{ message || firstIssue }}</view>
          <view class="bc-primary done" @tap="dismiss = true">知道了</view>
        </template>
        <template v-if="panel === '可能重复预约'">
          <view class="bc-note">该对象已有相同项目的重叠预约，请先核对原单。另约需要重新试算并确认。</view>
          <view v-for="no in overlaps" :key="no" class="bc-row original" hover-class="bc-press" @tap="viewPrevious(no)">
            {{ no }}<text class="bc-link">查看原单 ›</text>
          </view>
          <view class="bc-primary again" @tap="bookAnother">仍要另约</view>
        </template>
        <!-- #endif -->
      </custom-panel>
    </template>
  </view>
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-else class="care-page bc checkout care-empty-screen care-safe-end" :class="{ 'care-second': secondAppearance, 'booking-c': thirdAppearance }">
    <view class="care-header"><custom-page-header :title="thirdAppearance ? '填写预约' : secondAppearance ? '填写服务订单' : '确认订单'" :inverse="!detailed" back /></view>
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" :kind="failed ? 'error' : 'page'" :title="statusText" :description="receipt ? '订单号 ' + receipt.number : ''"
      :primary="receipt ? '查看订单' : failed ? '重新加载' : ''" @primary="receipt ? viewOrder() : reload()" />
  </view>
  <!-- #endif -->
</template>
<style scoped src="./checkout-second.css"></style>
<style scoped>
.sending {
  position: fixed;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  color: white;
  background: #082a20ad;
  z-index: 45;
}
.checkout .bc-title {
  font-size: 14px;
  margin-bottom: 13px;
}
.name,
.price {
  font-size: 15px;
  font-weight: 700;
  color: var(--care-brand);
}
.price {
  color: var(--care-price, #d96b3b);
}
.summary {
  white-space: nowrap;
  text-overflow: ellipsis;
  overflow: hidden;
  font-size: 12px;
  color: #62786e;
  margin-top: 4px;
}
.icon {
  width: 46px;
  height: 46px;
  border-radius: 12px;
  background: var(--care-action);
  display: flex;
  align-items: center;
  justify-content: center;
}
.icon image {
  width: 24px;
  height: 24px;
  filter: brightness(0) invert(1);
}
.checkout .bc-row {
  font-size: 13px;
  min-height: 44px;
  padding: 5px 0;
}
.checkout .placeholder { color: #76877f; font-weight: 400; }
.checkout .pending { color: #8a5c23; }
.required { flex: none; }
.required::after { content: '*'; margin-left: 3px; color: #c13e31; }
.field-error { padding: 5px 0; font-size: 12px; color: #ae3c2c; text-align: right; }
.checkout .choice {
  border: 1px solid #deebe3;
  border-radius: 10px;
  padding: 8px 10px;
  margin: 7px 0;
}
.checkout .selected { background: var(--care-tint, #eff8f3); border-color: var(--care-accent, #258365); }
.selected-label { margin-right: 6px; font-weight: 600; color: var(--care-link, #126349); }
.choice .bc-note, .points .bc-note { margin: 3px 0 0; line-height: 1.4; }
.choice .bc-link, .due { flex: none; font-weight: 600; font-variant-numeric: tabular-nums; }
.checkout .unavailable { color: #62736a; background: #f5f7f6; }
.unavailable .bc-note { color: #725628; }
.toggle { border-radius: 18px; padding: 6px 10px; color: var(--care-link, #126349); background: var(--care-tint, #edf5ef); }
.toggle.enabled { color: white; background: var(--care-link, #126349); }
.payable { font-size: 12px; color: #496557; margin: 12px 0; flex-wrap: wrap; }
.due { font-size: 16px; color: #194f3e; }
.checkout .bc-row input {
  font-size: 13px;
}
.calendar {
  font-variant-numeric: tabular-nums;
  padding: 3px 2px 0;
}
.calendar-heading,
.duration {
  display: flex;
  align-items: center;
  font-size: 12px;
  color: #536f61;
}
.calendar-heading {
  justify-content: space-between;
  margin-bottom: 12px;
}
.calendar-heading .bc-title {
  margin: 0;
  font-size: 15px;
}
.duration image {
  width: 15px;
  height: 15px;
  margin-right: 4px;
}
.date-rail {
  height: 64px;
  margin-bottom: 20px;
}
.days,
.period,
.slots {
  display: flex;
  gap: 7px;
}
.day,
.time {
  display: flex;
  justify-content: center;
  align-items: center;
  box-sizing: border-box;
  border-radius: 10px;
  font-size: 14px;
  font-weight: 600;
  color: #205f49;
}
.day {
  flex: none;
  width: calc((100% - 35px) / 6);
  height: 62px;
  flex-direction: column;
  gap: 4px;
  color: #28503f;
  background: #f1f6f3;
  white-space: nowrap;
}
.narrow-only { display: none; }
@media (max-width: 359px) {
  .narrow-only { display: inline; }
  .day { width: calc((100% - 28px) / 5); }
}
.weekday {
  font-size: 12px;
  font-weight: 400;
}
.period {
  margin-bottom: 9px;
}
.period-label {
  font-size: 13px;
  line-height: 44px;
  color: #50695e;
  flex: none;
  padding-right: 3px;
}
.slots {
  flex: 1;
  min-width: 0;
  flex-wrap: wrap;
}
.time {
  position: relative;
  width: calc(25% - 5.25px);
  min-height: 44px;
  border: 1px solid #b8d8c8;
  background: #f4faf6;
}
.calendar .bc-on {
  color: white;
  border-color: transparent;
  background: var(--care-action, linear-gradient(145deg, #258365, #104d40));
}
.time.bc-on:not(.bc-muted)::after {
  content: '';
  position: absolute;
  right: 6px;
  bottom: 6px;
  width: 7px;
  height: 4px;
  border: solid #ffda94;
  border-width: 0 0 2px 2px;
  transform: rotate(-45deg);
}
.calendar .bc-muted {
  color: #87948e;
  background: #f5f6f6;
  border-color: transparent;
  opacity: 1;
  font-weight: 400;
}
.time.bc-muted { text-decoration: line-through; }
.slot-pressed { transform: scale(.96); }
.earliest {
  color: #597365;
  text-align: center;
  font-size: 12px;
  line-height: 18px;
  margin-top: 16px;
}
.undecided { margin-top: 14px; }
.submit {
  padding: 12px 26px;
}
</style>
<style scoped lang="scss" src="./checkout-third.scss"></style>
