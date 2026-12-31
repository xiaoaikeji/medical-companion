<script setup>
import DetailThird from './components/detail_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { pointsUnavailable } from '@/utils/benefit-display.js'
import { ref, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { handoverCandidates, coordinateHandover } from '@/utils/staff.js'
import { currentOrder } from '@/store/booking.js'
import { openOrders } from '@/store/orders.js'
import { user, go, notice, accountSlot, team, businessTime } from '@/store/local.js'
import { documents } from '@/mock/booking.js'
import { orderMoney as money } from '@/utils/orders.js'
import { localTime, day, minute } from '@/utils/format.js'
import { finish, terminal, checkSlot } from '@/utils/booking.js'
import { settled, dispatch, expireInvitation, withdraw, updateStatus, invite, closeOrder } from '@/utils/settlement.js'
import { mayAmend, propose, previewOffer, chooseOfferPlan, confirmOffer, grant, reviewChange, lookupNotice } from '@/utils/arrangements.js'
import {score} from '@/utils/reviews.js'
import {commission,verifyPayee} from '@/utils/income.js'
import {payments} from '@/utils/refunds.js'
import {records,synchronizeOrders} from '@/store/local.js'
import { startService, resolve, confirmCompletion, cancel } from '@/utils/fulfillment.js'
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useAppointmentDetail as currentOrder } from './live-detail.js'
import BuyerActions from './components/buyer_actions.vue'
// #endif

const detail = currentOrder()
const { order } = detail
const joinedQuote = computed(() => !!detail.card?.value?.coordinating)
const secondOrder = secondAppearance
// B、C 按原交易合并展示费用和退回进度，A 保持原布局。
const itemized = computed(() => secondOrder.value || thirdAppearance.value)
// #ifdef PEIZHEN_PREVIEW
const { card, open } = detail
const panel = ref(''),
  message = ref(''),
  reason = ref(''),cancelText=ref(''),
  seen = ref(0),
  stamp = ref(Date.now()),
  revealed = ref(false)
const editable = computed(() => mayAmend(user.value, order.value))
// C 的旧样单也可能已有承接人，不能再给一个点开就被拦下的派单入口。
const showDispatch = computed(() => editable.value && !!order.value.start &&
  (!thirdAppearance.value || (!order.value.assigned && !order.value.invitation)))
const patient = computed(() => user.value?.family?.find((p) => p.id === order.value?.patientId))
const canCancel = computed(() => {
  const o = order.value
  return o && !(thirdAppearance.value && o.busy) && !terminal(o) && !o.ended && !o.cancelReview &&
    o.status !== '待用户确认完成' && o.payment !== '核实中'
})
// 顶部只提示下一步，金额和售后结果跟随各自的原交易。
const hint = computed(() => {
  const o = order.value
  if (!o || o.cancelReview || o.change || terminal(o)) return ''
  if (o.status === '待服务' && !o.arrived && !o.checkin) return '请按预约时间与服务人员会合'
  if (o.status === '待确认' && !o.assigned && !o.review && o.start)
    return o.invitation ? '等待服务人员接单' : '等待平台派单'
  if (o.status === '待用户确认完成' && !o.issues.length) return '请核对服务反馈'
  return ''
})

function refundResult(bill) {
  const records = bill.refunds || []
  const pending = records.filter(r => !r.closed)
  const last = records[records.length - 1]
  if (bill.returned) return '已退回原卡 1 次'
  if (pending.length) {
    const status = pending.map(r => r.conflict || (r.status === '待补记' ? '渠道已退，权益待补记' : r.status)).join(' · 另笔')
    return bill.refunded ? '已退 ¥' + money(bill.refunded) + ' · 另笔' + status : status
  }
  // 现金可已退回，原券或积分仍需复核。
  if (last?.conflict && !bill.refunded) return last.conflict
  if (bill.refunded) {
    const result = bill.refund === '部分退款' ? '已部分退款 ¥' + money(bill.refunded) : bill.refund
    return last?.conflict ? result + ' · ' + last.conflict : result
  }
  if (bill.refund === '已结案' && last) return last.status
  return bill.refund || ''
}
const paymentLabel = computed(() => {
  const o = order.value
  if (o.payment === '已关闭') return '未付关闭 · 原应付'
  if (thirdAppearance.value && card.value.canPay) {
    if (o.amount === 0) return '现金应付'
    if (o.payment === '核实中' || !remaining.value) return '原应付'
  }
  if (card.value.canPay) return o.amount ? '本单应付' : '待确认权益'
  if (o.payment === '已付款' && (o.refund || o.refunds?.length)) return '原实付'
  return o.payment
})
const refundRows = computed(() => {
  const o = order.value
  if (!itemized.value || !o) return []
  const rows = []
  const base = refundResult(o)
  if (base) rows.push({
    name: o.quote.pass ? '退次进度' : o.amount ? '服务退款' : '权益返还',
    result: base,
  })
  o.segments.forEach((x, i) => {
    const result = refundResult(x)
    if (result) rows.push({ name: '加时 ' + (i + 1) + ' 退款', result })
  })
  return rows
})
const changeNotes = computed(() => {
  const o = order.value
  const notes = o?.changes || []
  // reviewChange 驳回时把同一条复核结果同时写入当前提示和变更历史。只将当前这次留在提示区。
  if (itemized.value && !o?.change && o?.review && notes[notes.length - 1] === o.review &&
      (!message.value || message.value === o.review)) return notes.slice(0, -1)
  return notes
})
const stage = computed(() => {
  const o = order.value
  if (!o || terminal(o) && o.status !== '已完成' || o.status === '待客服协调') return []
  return ['已提交', o.quote.pass ? '权益确认' : '付款', '开始服务', '确认完成']
})
const reached = computed(() => {
  const o = order.value
  return o.status === '已完成' ? 3 : o.started || o.status === '待用户确认完成' ? 2 : settled(o) ? 1 : 0
})
function returnToOrders() {
  const pages = getCurrentPages()
  const index = pages.findIndex(page => page.route === 'pages/orders/index')
  if (index < 0) return openOrders('全部')
  uni.navigateBack({ delta: pages.length - 1 - index })
}
watch(() => [order.value?.version, order.value?.code, order.value?.status], () => {
  revealed.value = false
})
const trial = ref(null)
// 同一订单版本可撤回后再申请，旧按钮不能处理后来那一笔。
const changeStep = ref(0)
// 切号、失权或原单轮次变化后，不保留原弹层的验证码、授权和试算。
watch(() => {
  const o = order.value
  return [o, o?.version, o?.status, o?.payment, o?.offer?.version, o?.assigned, o?.code, o?.cancelReview, o?.change, o?.change?.approved]
}, () => {
  if (!thirdAppearance.value) return
  changeStep.value++
  panel.value = ''
  trial.value = null
  revealed.value = false
  reason.value = cancelText.value = message.value = ''
}, { flush: 'sync' })
const difference = computed(() => {
  const o = order.value
  if (!o?.offer || o.offer.price.reason) return ''
  const diff = o.offer.price.amount - o.estimate
  return diff ? (diff > 0 ? '多付' : '少付') + ' ¥' + money(Math.abs(diff)) : '金额不变'
})
const offerNote = computed(() => {
  const o = order.value
  const price = o.offer.price
  if (price.reason) return '原优惠不可用，请重选结算方式。'
  if (o.quote.coupon && o.quote.coupon !== price.coupon) {
    const old = user.value.coupons.find(c => c.id === o.quote.coupon)
    if (!old || old.expires <= businessTime()) return '原券已失效，按新选择核算。'
  }
  if (itemized.value && !o.quote.id) return ''
  if (price.id !== o.quote.id) return '已改选结算方式，按新方案核算。'
  if (price.points !== o.quote.points) return '积分抵扣有变化，请核对实付。'
  if (itemized.value && price.amount === o.estimate) return ''
  return price.amount === o.estimate ? '保留申请时的售价。' : '当前可用优惠已变化，请核对实付。'
})
const pointReason = computed(() => trial.value && pointsUnavailable(trial.value.total, order.value.item, user.value.points))
function editOffer() {
  const o = order.value
  if (!o?.offer) return
  seen.value = o.offer.version
  trial.value = previewOffer(user.value, o)
  panel.value = '重选结算方式'
}
function chooseOffer(p, points) {
  if (!order.value?.offer || p.reason) return
  trial.value = previewOffer(user.value, order.value, p.id, points)
}
function saveOffer() {
  const o = order.value
  if (!o?.offer || !trial.value) return
  const error = chooseOfferPlan(user.value, o, seen.value, trial.value)
  trial.value = null
  panel.value = ''
  info(error || '已更新试算，请核对后再同意方案')
}
const events = [
  '客服提出新方案',
  '原券已失效',
  '方案人员已不可用',
  '方案答复超时',
  '客服选择人员派单',
  '客服确认两项材料',
  '客服确认无需材料',
  '改期冲突',
  '客服复核通过',
  '人员到场签到',
  '旧码验证',
  '模拟人员验证正确',
  '客服核实协助开始',
  '人员提交完成',
  '反馈未获授权',
  '人员提前中断',
  '解除投诉',
  '解除退款',
  '客服核实部分履约',
  '确认退款到账',
  '核实到场未开始',
  '打开上次提醒',
  '补时间为次日11点',
  '模拟满24小时',
  '回复时会员优惠变更',
  '平台无法安排',
  '撤回本轮邀请',
  '本轮超时',
  '授权本单反馈展示',
  '本单需核实身份证',
]
const titles = ['时间变化', '不再需要', '价格原因', '人员原因', '其他']
const countdown = computed(() => Math.max(0, Math.ceil(((order.value.completeAt || 0) - stamp.value) / 60000)))
const remaining = computed(() => Math.max(0, Math.ceil((order.value.deadline - stamp.value) / 1000)))
// C 只给出能进入原收银台的操作。付款与查款仍由原单支付页再次校验。
const paymentAction = computed(() => {
  const o = order.value
  if (!o || !card.value.canPay || o.busy || !Number.isSafeInteger(o.amount) || o.amount < 0) return ''
  if (o.payment === '核实中') return '查询原单'
  if (o.payment !== '未付') return ''
  if (o.amount && !remaining.value) return '查询原单'
  if (o.review) return ''
  return o.amount ? '去支付' : '确认权益'
})
const paymentClock = computed(() => paymentAction.value === '去支付'
  ? Math.floor(remaining.value / 60) + ':' + String(remaining.value % 60).padStart(2, '0') : '')
const trip = computed(() => {
  const o = order.value
  if (!o) return null
  let title = o.status
  let note = ''
  if (card.value.canPay) {
    const held = o.start && o.hold
    if (o.busy) title = '正在核对支付结果'
    else if (o.payment === '核实中') {
      title = '款项核实中'
      note = held ? '核实期间保留原时段，请勿重复付款' : '请查询原单，勿重复付款'
    } else if (paymentAction.value === '查询原单') {
      title = '付款时间已到'
      note = held ? '请查原单，核实期间保留原时段' : '请查询原单确认付款结果'
    } else if (paymentAction.value === '确认权益') title = '待确认权益'
    else if (!paymentAction.value) title = '暂不能付款'
    else if (held) note = '指定人员和时段保留至付款截止'
    else if (!o.start) note = '付款后请补充服务时间'
  } else if (!message.value && !o.review && !o.change && !o.cancelReview) {
    if (o.status === '待确认' && o.assigned && o.requirements.length) note = '人员已接单，请核对本单材料'
    else if (o.status === '待确认' && !o.start) note = '请补充服务时间'
    else note = hint.value
  }
  return {
    title, note, name: o.name, patient: o.patient, region: o.region,
    photo: o.item?.photo?.startsWith('/static/care/') ? o.item.photo : '',
    expected: card.value.coordinating, time: o.time, location: o.location,
    role: o.person ? '服务人员' : o.invitation ? '已邀人员' : o.requestedPerson ? '指定意向' : '安排方式',
    worker: o.withdrawn ? '' : o.person || o.invitation?.name || o.requestedPerson || '平台安排',
    contact: !!o.contact && !terminal(o) && !o.ended, task: o.task, delivery: o.delivery,
  }
})
function openPayment() {
  if (paymentAction.value) open('booking/pay')
}
const localDeadline = (ms) => localTime(ms).slice(5)
let timer
function hide() {
  clearInterval(timer)
  if (itemized.value) message.value = ''
  if (thirdAppearance.value) trial.value = null
  revealed.value = false
  panel.value = ''
}
onHide(hide)
onUnload(hide)
onLoad((q) => {
  if (q.action === 'cancel' && canCancel.value) order.value?.started?open('orders/after'):panel.value = '取消预约'
})
function tick() {
  const o = order.value
  stamp.value = Date.now()
  if(o)expireInvitation(o,stamp.value)
  if (o?.completeAt && stamp.value >= o.completeAt) confirmCompletion(o)
  if (o?.status === '待客服协调' && o.offer && o.offer.until <= stamp.value) {
    panel.value = ''
    closeOrder(user.value, o)
    info(itemized.value ? '已超过方案答复期限' : '答复期限已过，协调申请已关闭，未收费')
  }
}
onShow(() => {
  clearInterval(timer)
  tick()
  timer = setInterval(tick, 1000)
})
function info(text = '') {
  message.value = text || ''
  if (text) uni.pageScrollTo({ scrollTop: 0, duration: 160 })
}
function previewFeedback(src) {
  const o=order.value
  if(o?.feedbackGrant && o.report?.authorized && o.report.images.includes(src))uni.previewImage({current:src,urls:o.report.images})
}
function run(e) {
  const i = +e.detail.value,
    o = order.value,
    a = user.value
  if (!o) return
  panel.value = ''
  let result
  if (i === 0) result = propose(a, o)
  if (i === 1 && o.status === '待客服协调') {
    const c = a.coupons.find((x) => x.id === o.quote.coupon)
    if (c) c.expires = 0
    if (c && o.offer && o.offer.price.coupon === c.id) {
      o.offer.price = { reason: '原券已失效' }
      if (!itemized.value) result = '原券已失效，请重选优惠'
    }
  }
  if (i === 2 && o.offer) {
    o.offer.invalid = true
    result = '人选可用性有变化，确认时将重新检查'
  }
  if (i === 3 && o.offer) {
    o.offer.until = 0
    tick()
  }
  if (i===4) return chooseDispatcher()
  if (i===26 && o.invitation) result=withdraw(o,o.invitation.id)
  if (i===27 && o.invitation) {o.invitation.until=Date.now();result=withdraw(o,o.invitation.id,'已超时')}
  if (i===28 && !o.ended) {o.feedbackGrant=true;result='本地样例已授权本单反馈'}
  if (i===29 && editable.value && o.assigned) {o.requirements=['identity'];o.materialDeadline=o.time;updateStatus(a,o)}
  if ((i === 5 || i === 6) && editable.value && o.item.category === 'agency') {
    o.materialsReviewed = true
    o.requirements = i === 5 ? ['identity', 'medical'] : []
    if (!o.requirements.length) o.grants = {}
    o.materialDeadline = localTime(o.start)
    updateStatus(a, o)
  }
  if (i === 7 || i === 8) result = reviewChange(a, o, i === 7)
  if ([9,10,11,13,15].includes(i)) result='请切到对应服务人员测试账号操作'
  if (i===12 && o.help && !o.restricted) {
    result = startService(a,o,o.version,'',true,businessTime())
    revealed.value = false
  }
  if (i === 14 && o.ended) {o.feedbackGrant=false;o.feedback=''}
  if (i === 16 && !o.complaints?.length || i === 17 && ![o,...o.segments].some(x=>x.refunds?.length) || i === 18) resolve(o, ['投诉', '退款', '提前中断'][i - 16])
  if (i === 19 && !o.refunds?.length && o.refund === '退款处理中') o.refund = '已到账'
  if (i === 20 && o.cancelReview) result = cancel(a, o, o.cancelReason, true)
  if (i === 21) {
    const r = lookupNotice(a, notice.value)
    result = r.error || '已核对当前登录身份，已是最新进度'
    if (r.order && r.order.no !== o.no) go('orders/detail', { no: r.order.no })
  }
  if (i === 22 && !o.start && editable.value) {
    const start = Math.floor((businessTime() + 480 * minute) / day) * day + day + 180 * minute
    const s = checkSlot(a, { ...o, start })
    if (s.person) {
      o.start = start
      o.time = localTime(start)
      invite(a, o)
    } else result = s.error || '未找到合适人员'
  }
  if (i === 23 && o.completeAt) confirmCompletion(o)
  if (i === 24 && !a.level.rank) a.level={rank:1,source:'体验赠送'}
  if (i === 25 && editable.value && !o.arrived) cancel(a, o, '平台无法安排')
  info(result)
  uni.pageScrollTo({ scrollTop: 0, duration: 100 })
}
function answerChange(event, confirm = false) {
  const o = order.value
  if (!o?.change) return
  if (thirdAppearance.value && (!editable.value || Number(event.currentTarget.dataset.step) !== changeStep.value ||
    (confirm && !o.change.approved))) return
  if (confirm) return info(reviewChange(user.value, o, false, true))
  o.change = null
  o.review = ''
}
function answerOffer(event, revise = false) {
  const o = order.value
  if (!o?.offer) return
  if (thirdAppearance.value && Number(event.currentTarget.dataset.version) !== o.offer.version)
    return info('方案已更新，请重新核对')
  if (revise) {
    o.offer = null
    message.value = '已请求重新协调'
  } else if (o.offer.price.reason) editOffer()
  else confirmPlan()
}
function confirmPlan() {
  const o = order.value
  if (!o?.offer) return
  const error = confirmOffer(user.value, o, o.offer.version)
  if (error) return info(error)
  open(o.payment === '未付' ? 'booking/pay' : 'booking/result')
}
function revokeOrGrant() {
  const o = order.value
  if (!o || !['授权当前承接人','撤销本项授权'].includes(panel.value)) return
  const wasGranted = panel.value === '撤销本项授权'
  panel.value = ''
  if (!!o.grants[currentKey.value] !== wasGranted) return info('授权状态已变化，请重新核对')
  info(grant(user.value, o, currentKey.value, seen.value))
}
const currentKey = ref('')
function grantPanel(k) {
  if (thirdAppearance.value && !order.value?.requirements.includes(k)) return
  currentKey.value = k
  seen.value = order.value.version
  panel.value = order.value.grants[k] ? '撤销本项授权' : '授权当前承接人'
}
function endOrder() {
  if (!canCancel.value || panel.value !== '取消预约') return
  if (!reason.value) return uni.showToast({ title:'请选择取消原因', icon:'none' })
  if(order.value.started)return info('服务已开始，请从售后申请')
  order.value.cancelText=cancelText.value.trim()
  panel.value = ''
  if (order.value) info(cancel(user.value, order.value, reason.value))
}
function dispute(s) {
  open(s==='投诉'?'orders/complaint':'orders/after')
  panel.value = ''
}
function confirmStart() {
  if (thirdAppearance.value && panel.value !== '确认人员已到场') return
  const o = order.value
  revealed.value = !!o && seen.value === o.version && !!o.arrived && !o.cancelReview && o.status === '待服务' && !!o.code
  panel.value = ''
}
const worker=computed(()=>team.find(w=>w.id===(order.value?.assigned||order.value?.invitation?.staff)))
const candidates=ref([])
const decisions=computed(()=>{
 const o=order.value
 if(!o||o.status!=='已完成'||!o.finishedBy)return []
 return payments(o).filter(x=>x.started&&!x.earning&&!x.posted&&(o.early||o.commissionReview||x.status==='部分履约待核实')).map(x=>{
 const staff=[...new Set([o.finishedBy,...(o.serviceHistory||[]).map(h=>h.staff)])]
 return {x,staff,options:staff.map(id=>'核实由'+(team.find(w=>w.id===id)?.name||id)+'收款') }
 })
})
function choosePayee(line,i){
 const o=order.value
 if(!o||!payments(o).includes(line.x))return
 const staff=line.staff[i]
 const error=verifyPayee(o,line.x,staff,commission(o,line.x),'本地客服按当次实际履约记录核定')
 if(error)return info(error)
 line.x.decision.account=team.find(w=>w.id===staff)?.user
 synchronizeOrders()
}
function transfer(){
  if(!order.value)return
  candidates.value=handoverCandidates(user.value,order.value,businessTime())
  if(!candidates.value.length)return info('暂无合格人选或补款待核实，请继续联系客服')
  seen.value=order.value.version
  panel.value='客服核实交接 · 本地预览'
}
function acceptTransfer(id){
  panel.value=''
  if(order.value)info(coordinateHandover(user.value,order.value,id,seen.value,businessTime(),true)||'交接已生效，请重新确认资料授权')
}
function chooseDispatcher(){
  const o=order.value
  if(!o || !editable.value || !o.start || o.invitation || o.assigned)return info('请先核对时间和现有派单')
  const pool=checkSlot(user.value,{...o,requested:''}).pool || []
  candidates.value=pool.filter(w=>!o.requested||w.id===o.requested)
  if(!candidates.value.length)return info('暂无合格人选，请申请换人或改期')
  panel.value='客服派单 · 本地预览'
}
function sendTo(id){
  panel.value=''
  const o=order.value
  if(!o)return
  info(dispatch(user.value,o,id) || (itemized.value ? '' : '邀请已发出，等待本人确认'))
}
function again() {
  if (thirdAppearance.value && (!order.value || !terminal(order.value))) return
  go('booking/index', { again: order.value.no, id: order.value.item.id })
}
// #endif
// #ifndef PEIZHEN_PREVIEW
const { journey, progress, progressError, message: statusText, failed, reload, actions, canChange, canReview, checkout, canExtend, openSection } = detail
const { view: buyerView, begin, dismiss, pick, write, submit, check } = actions
// #endif
const showDetails = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (itemized.value && (order.value?.remark || changeNotes.value.length)) return true
  // #endif
  return !itemized.value
})
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <view class="care-page bc" :class="{ 'care-second': secondOrder, 'order-third': thirdAppearance }" v-if="order">
    <view class="care-header"><custom-page-header :inverse="!itemized" back title="订单详情" /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <detail-third v-if="thirdAppearance" :trip="trip" :clock="paymentClock" />
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <detail-third v-if="thirdAppearance" :trip="journey" />
    <!-- #endif -->
    <view v-else :class="secondOrder ? 'timeline' : 'bc-hero'">
      <view class="bc-head status">{{ order.status }}</view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="!secondOrder" class="bc-sub">{{ card.arrangement }}</view>
      <view v-else-if="hint" class="hint">{{ hint }}</view>
      <view v-if="secondOrder && stage.length" class="progress">
        <view v-for="(label,i) in stage" :key="label" :class="{ reached:i <= reached }"><view class="dot" />{{ label }}</view>
      </view>
      <view v-if="card.canPay && (!secondOrder || order.amount || order.payment === '核实中')" class="bc-sub">
        {{
          order.payment === '核实中'
            ? '款项核实中，暂不可重付'
            : remaining
              ? '剩余付款时间 ' + Math.floor(remaining / 60) + ':' + String(remaining % 60).padStart(2, '0')
              : '时间已到，请查询原单'
        }}
        <view v-if="order.start && order.hold">{{ order.payment === '核实中' || !remaining ? '核实期间保留原时段' : '该时段为你保留至付款截止时间' }}</view>
      </view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="order.note" class="bc-sub">{{ order.note }}</view>
      <!-- #endif -->
    </view>
    <view v-if="secondOrder" class="bc-card itinerary" :class="{ joined: joinedQuote }">
      <view class="bc-between service-line">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view>{{ order.name }}<text class="region">{{ order.region }}</text></view>
        <text v-if="order.patient" class="subject">{{ order.patient }}</text>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view>{{ order.name }}</view>
        <!-- #endif -->
      </view>
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="order.time" class="stop"><image src="/static/care/order-watch.svg" />{{ order.time }}</view>
      <!-- #endif -->
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="stop"><image src="/static/care/order-watch.svg" />{{ order.time || '待补时间' }}</view>
      <view class="stop"><image src="/static/care/order-visit.svg" />{{ order.location || '待确认地点' }}</view>
      <view v-if="!order.withdrawn" class="assigned">
        {{ order.person ? '服务人员' : order.invitation ? '已邀人员' : order.requestedPerson ? '指定意向' : '安排方式' }}
        <text>{{ order.person || order.invitation?.name || order.requestedPerson || '平台安排' }}</text>
      </view>
      <view v-if="order.contact && !terminal(order) && !order.ended" class="assigned">本单联系人<text>已填写 · 仅本单有效</text></view>
      <view v-if="order.task" class="case-note">{{ order.task }} · {{ order.delivery }}</view>
      <!-- #endif -->
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="message || (order.review && (!itemized || !order.change || !editable))" class="bc-alert bc-spaced">{{ message || order.review }}</view>
    <view v-if="card.coordinating" class="bc-card coordination">
      <template v-if="itemized">
        <view class="bc-title">{{ order.offer ? '请确认客服方案' : '费用预估' }}</view>
        <view class="bc-note">确认方案前不收费，不占用人员和权益。</view>
        <view v-if="order.quote.off || order.quote.points" class="bc-row">
          申请时售价<text>¥{{ money(order.price) }}</text>
        </view>
        <view v-if="!order.offer" class="bc-row estimate">
          {{ order.quote.label || '单次付费' }}<text class="bc-money">¥{{ card.amountLabel }}</text>
        </view>
      </template>
      <template v-else>
        <view class="bc-title">{{ order.offer ? '请确认客服方案' : '客服正在协调' }}</view>
        <view class="bc-note"
          >预估 ¥{{ card.amountLabel }} · 暂不收费，不占人和权益。保留申请时服务售价 ¥{{
            money(order.price)
          }}。</view
        >
      </template>
      <template v-if="order.offer">
        <view class="bc-row"
          >{{ order.offer.requestedPerson }}<text>{{ localTime(order.offer.start) }}</text></view
        >
        <view class="bc-row">原方案<text class="bc-val">{{ order.quote.label || '申请时预估' }} · ¥{{ money(order.estimate) }}</text></view>
        <view class="bc-row choose-offer" hover-class="bc-press" @tap="editOffer"
          >最新方案<text class="bc-val"
            >{{
              order.offer.price.reason || order.offer.price.label + ' · ¥' + money(order.offer.price.amount)
            }}
            ›</text
          ></view
        >
        <view v-if="difference" class="delta">
          <text>{{ order.offer.minutes }} 分钟<text v-if="!itemized || order.offer.price.points"> · 用 {{ order.offer.price.points }} 分抵 ¥{{ money(order.offer.price.credit) }}</text></text>
          <text>{{ difference }}</text>
        </view>
        <view v-if="offerNote" class="bc-note">{{ offerNote }}</view>
        <view class="bc-note"
          >{{ localDeadline(order.offer.until) }} 前答复，逾期关闭申请。确认前会再核人选和价格。</view
        >
        <view class="bc-between"
          ><view
            class="bc-line revise"
            :data-version="order.offer.version" @tap="answerOffer($event, true)"
            >重新协调</view
          ><view class="bc-primary agree" :data-version="order.offer.version" @tap="answerOffer">{{ order.offer.price.reason ? '重选优惠' : '同意方案' }}</view></view
        >
      </template>
    </view>
    <view class="bc-card" v-if="order.change && editable">
      <view class="bc-title">{{ order.change.kind }} · {{ order.change.approved ? '待您确认' : '待复核' }}</view>
      <view class="bc-note">{{ order.change.patch.summary }} · 确认生效前保留原安排</view>
      <view class="bc-between"
        ><view
          class="bc-line withdraw"
          :data-step="changeStep" @tap="answerChange($event)"
          >撤回申请</view
        ><view
          class="bc-primary accept-change"
          v-if="order.change.approved"
          :data-step="changeStep" @tap="answerChange($event, true)"
          >确认变更</view
        ></view
      >
    </view>
    <view class="bc-card" v-if="(editable || order.status==='服务中') && order.assigned && order.requirements.length">
      <view class="bc-title">本单材料 · {{ order.person }}</view>
      <view class="bc-note"
        >请在 {{ order.materialDeadline }} 前补齐。保存和授权分开，仅授权当前承接人本次办理。</view
      >
      <view v-for="k in order.requirements" :key="k" class="bc-row">
        {{ documents[k]
        }}<text class="bc-val">{{
          patient && patient.documents[k] ? (order.grants[k] ? '已授权' : '已保存，未授权') : '待补充'
        }}</text>
        <view v-if="patient && patient.documents[k]" class="bc-chip grant" @tap="grantPanel(k)">{{
          order.grants[k] ? '撤销' : '授权'
        }}</view>
        <view v-else-if="patient" class="bc-chip add-doc" @tap="go('family/documents', { id: order.patientId })">去补充</view>
      </view>
      <view v-if="!patient" class="bc-note">原档案已失效，请联系客服核实</view>
      <view v-else class="bc-note bc-link docs" @tap="go('family/documents', { id: order.patientId })"
        >到原档案核对尾号或更正 ›</view
      >
    </view>
    <view class="bc-card" v-if="order.arrived && !terminal(order) && (!itemized || !order.cancelReview)">
      <view class="bc-title">{{
        order.ended ? '实际服务时间' : order.started ? '服务进度' : '已到场签到，尚未开始'
      }}</view>
      <template v-if="!order.started">
        <view class="bc-note">签到不计时、不核销。确认人员已到场再提供验证码，无法给码请联系客服核实。</view>
        <view v-if="revealed && order.status === '待服务' && !order.cancelReview" class="bc-row hide" @tap="revealed = false">{{ order.code }}<text>隐藏</text></view>
        <view
          v-else-if="order.status === '待服务' && !order.cancelReview"
          class="bc-line code"
          @tap="seen = order.version; panel = '确认人员已到场'"
          >查看验证码</view
        >
      </template>
      <template v-else>
        <view class="bc-note">{{ order.method }}</view>
        <view class="bc-row"
          >实际开始<text>{{ localTime(order.started) }}</text></view
        >
        <view class="bc-row"
          >{{ order.ended ? '实际结束' : '预计结束'
          }}<text>{{ localTime(order.ended || finish(order)) }}</text></view
        >
        <view
          class="bc-line extra"
          v-if="order.status === '服务中' && order.item.extra"
          @tap="open('orders/extra')"
          >{{ itemized && order.extra ? '加时 ' + order.extra.minutes + ' 分钟 · ' + order.extra.status : '加时与补款' }} ›</view
        >
      </template>
    </view>
    <view class="bc-card" v-if="order.status === '待用户确认完成' || order.status === '已完成'">
      <view class="bc-title">{{
        order.early ? (order.issues.length ? '提前中断，平台核实中' : '提前结束，已处理') : '本次反馈'
      }}</view>
      <view class="bc-note">{{ order.feedbackGrant && order.report?.authorized ? order.report.text || '查看本次图片反馈' : '暂无获授权的反馈' }}</view>
      <view v-if="order.feedbackGrant && order.report?.authorized" class="bc-options">
        <image v-for="src in order.report.images" :key="src" :src="src" mode="aspectFill" style="width:80px;height:80px;border-radius:8px" @tap="previewFeedback(src)" />
      </view>
      <template v-if="order.status === '待用户确认完成'">
        <view v-if="order.issues.length" class="bc-alert"
          >已暂停自动确认 · 未结事项 {{ order.issues.join('、') }}</view
        >
        <view class="bc-note" v-else
          >服务人员已提交完成，{{ Math.floor(countdown / 60) }}小时{{ countdown % 60 }}分钟后自动确认</view
        >
        <view class="bc-between"
          ><view class="bc-line issue" @tap="panel = '提交异议'">有异议</view
          ><view class="bc-primary complete" v-if="!order.issues.length" @tap="info(confirmCompletion(order))"
            >确认完成</view
          ></view
        >
      </template>
    </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="progress.length || progressError" class="bc-card">
      <view class="bc-title">服务进度</view>
      <view v-for="line in progress" :key="line.label" class="bc-row">
        {{ line.label }}<text>{{ line.value }}</text>
      </view>
      <view v-if="progressError" class="bc-between">
        <view class="bc-note">{{ progressError }}</view>
        <view class="bc-link" role="button" @tap="reload">重新加载</view>
      </view>
    </view>
    <!-- #endif -->
    <view class="bc-card" v-if="showDetails">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="thirdAppearance" class="bc-title">{{ order.remark ? (changeNotes.length ? '备注与变更' : '服务备注') : '变更记录' }}</view>
      <!-- #endif -->
      <template v-if="!itemized">
      <view class="bc-between">
        <view class="bc-title">{{ order.name }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <text class="bc-tag">{{ order.region }}</text>
        <!-- #endif -->
      </view>
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="order.time" class="bc-row">
        {{ order.expected ? '期望时间' : '预约时间' }}<text>{{ order.time }}</text>
      </view>
      <!-- #endif -->
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="bc-row"
        >服务对象<text class="bc-val">{{ order.patient }}</text></view
      >
      <view class="bc-row"
        >预约时间<text>{{ order.time }}</text></view
      >
      <view class="bc-row"
        >地点<text class="bc-val">{{ order.location }}</text></view
      >
      <view class="bc-row" v-if="order.task"
        >办理事项<text class="bc-val">{{ order.task }} · {{ order.delivery }}</text></view
      >
      <view v-if="order.contact && !terminal(order) && !order.ended" class="bc-row"
        >本单联系人<text>已填写 · 仅本单有效</text></view
      >
      <!-- #endif -->
      </template>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="order.remark" class="bc-note">{{ order.remark }}</view>
      <view v-for="(item, i) in changeNotes" :key="i" class="bc-note">{{ item }}</view>
      <!-- #endif -->
    </view>
    <view class="bc-card">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="bc-title">{{ itemized && (card.coordinating || order.withdrawn) ? '订单信息' : '费用与订单' }}</view>
      <view v-if="itemized && !card.coordinating && !order.withdrawn" class="bc-row total">
        <view>
          <view>{{ paymentLabel }}</view>
          <view v-if="!order.quote.off" class="method">{{ order.quote.label || (order.quote.pass ? '使用次卡' : '单次付费') }}</view>
        </view>
        <text class="bc-money">{{ card.amountLabel === '待核实' ? '金额待核实' : '¥' + card.amountLabel }}</text>
      </view>
      <view v-if="order.withdrawn" class="bc-note">协调已关闭，没有扣款或占用权益。</view>
      <view v-if="!order.withdrawn && (order.quote.off || (itemized && order.quote.points)) && (!itemized || !card.coordinating)" class="bc-row"
        >服务售价<text>¥{{ money(order.price) }}</text></view
      >
      <view v-if="!order.withdrawn && order.quote.off" class="bc-row"
        >{{ order.quote.label }}<text>−¥{{ money(order.quote.off) }}</text></view
      >
      <view v-if="!order.withdrawn && order.quote.points" class="bc-row"
        >{{ card.coordinating ? '预计用' : '使用' }} {{ order.quote.points }} 积分<text
          >−¥{{ money(order.quote.credit) }}</text
        ></view
      >
      <view v-if="!itemized" class="bc-row"
        >{{ order.payment
        }}<text class="bc-money">{{ card.coordinating ? '预估 ' : '' }}¥{{ card.amountLabel }}</text></view
      >
      <view v-if="!order.withdrawn && order.quote.pass && (!itemized || !card.coordinating)" class="bc-row"
        >次卡<text>{{
          card.coordinating || (thirdAppearance && card.canPay && !order.occupied) ? '未占用' : thirdAppearance && order.returned ? '原核销 1 次' : order.used ? '已核销1次' : order.occupied ? '已占1次，未核销' : '已释放'
        }}</text></view
      >
      <view v-for="(x,i) in order.segments" :key="x.no" class="bc-row">
        加时 {{ itemized ? (i + 1) + ' · ' : '' }}{{ x.minutes }} 分钟
        <text>{{ itemized && x.status === '未履行已退' && x.refund ? '未履行' : x.status }} · ¥{{ money(x.amount) }}</text>
      </view>
      <view v-for="row in refundRows" :key="row.name" class="bc-row refund-result">
        {{ row.name }}<text class="bc-val">{{ row.result }}</text>
      </view>
      <view class="bc-row" v-if="!itemized && card.progress"
        >售后进度<text class="bc-link">{{ card.progress }}</text></view
      >
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view class="bc-title">费用与订单</view>
      <view class="bc-row total">
        <view>原单应付<view class="method">{{ order.payment }}</view></view>
        <text class="bc-money">{{ order.due }}</text>
      </view>
      <view class="bc-row">原单实付<text>{{ order.paid }}</text></view>
      <view class="bc-row refund-result">
        退款状态<text :class="{ 'bc-val': order.returned }">{{ order.refund }}{{ order.returned ? ' · 已退 ' + order.returned : '' }}</text>
      </view>
      <!-- #endif -->
      <view class="bc-row"
        >订单号<text class="no">{{ order.no }}</text></view
      >
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="order.completed" class="bc-row">完成时间<text>{{ order.completed }}</text></view>
      <view class="bc-note">{{ order.created }} 下单</view>
      <!-- #endif -->
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="order.paymentNo" class="bc-row"
        >支付编号<text>{{ order.paymentNo }}</text></view
      >
      <view class="bc-note">{{ order.created }} 下单 · {{ order.app }}</view>
      <view class="bc-note">{{ order.item.notice }}</view>
      <custom-consultation><view :class="itemized ? 'contact-support' : 'bc-line'">联系客服</view></custom-consultation>
      <!-- #endif -->
    </view>
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="!buyerView.notice" class="bc-card">
      <view v-if="checkout" class="bc-row live-pay" role="button" @tap="openSection('pay')">
        预约结算<text class="bc-link">{{ checkout }} ›</text>
      </view>
      <view v-if="canExtend" class="bc-row live-extra" role="button" @tap="openSection('extra')">
        服务加时<text class="bc-link">查看安排 ›</text>
      </view>
      <view v-if="canChange" class="bc-row live-change" role="button" @tap="openSection('change')">
        联系人与备注<text class="bc-link">修改 ›</text>
      </view>
      <view v-if="canReview" class="bc-row live-review" role="button" @tap="openSection('review')">
        服务评价<text class="bc-link">查看评价 ›</text>
      </view>
      <view class="bc-row live-after" role="button" @tap="openSection('after')">
        售后与退款<text class="bc-link">查看记录 ›</text>
      </view>
      <view class="bc-row live-complaint" role="button" @tap="openSection('complaint')">
        订单投诉<text class="bc-link">问题反馈 ›</text>
      </view>
    </view>
    <buyer-actions class="live-actions" :state="buyerView" @begin="begin" @dismiss="dismiss" @pick="pick" @write="write"
      @submit="submit" @check="check" />
    <!-- #endif -->
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view class="bc-card" v-if="!order.legacy">
      <view v-if="order.status==='已完成'&&order.finishedBy" class="bc-row review" @tap="open('orders/review')">服务评价<text class="bc-link">{{order.rating?'查看评价':'去评价'}} ›</text></view>
      <view v-if="settled(order)&&(order.started||order.status==='已取消')" class="bc-row after" @tap="open('orders/after')">售后与退款<text class="bc-link">{{itemized ? (refundRows.length ? '查看明细' : '查看或申请') : order.refund||'查看或申请'}} ›</text></view>
      <view class="bc-row complain" @tap="open('orders/complaint')">订单投诉<text class="bc-link">{{order.complaints?.[0]?.status||'问题反馈'}} ›</text></view>
    </view>
    <view v-if="order.checkin && !order.arrived && editable" class="bc-alert bc-spaced">到场签到 · {{order.checkin.status}}</view>
    <view v-if="order.help || order.qualificationReview || order.handover" class="bc-alert bc-spaced">{{order.qualificationReview || order.help?.status || order.handover?.status}}</view>
    <view v-if="order.extra && (!itemized || order.status !== '服务中' || !order.item.extra || !order.arrived)" class="bc-alert bc-spaced" @tap="open('orders/extra')">加时 {{order.extra.minutes}} 分钟 · {{order.extra.status}} ›</view>
    <view v-if="!itemized || decisions.length || (order.handover && order.status==='服务中') || (worker && !order.legacy) || showDispatch" class="bc-card">
      <view class="bc-title">开发预览 · 双端联动</view>
      <picker v-for="line in decisions" :key="line.x.no" :range="line.options" @change="choosePayee(line,$event.detail.value)"><view class="bc-row">模拟核实计佣人<text>{{line.x.no}} ›</text></view></picker>
      <view v-if="order.handover && order.status==='服务中'" class="bc-row transfer" @tap="transfer">模拟客服核实交接<text>选择承接人 ›</text></view>
      <view v-if="worker && !order.legacy" class="bc-row switch-worker" @tap="accountSlot(worker.user,true)">切到服务测试账号<text>{{worker.name}} ›</text></view>
      <view v-else-if="showDispatch" class="bc-row dispatch" @tap="chooseDispatcher">模拟客服派单<text>选择人员 ›</text></view>
    </view>
    <picker class="event" :range="events" @change="run"
      ><view class="bc-note bc-spaced">开发预览 · 模拟客服、接单或渠道事件 ›</view></picker
    >
    <view class="bc-bar">
      <view class="bc-link list" @tap="returnToOrders">我的订单</view>
      <view v-if="canCancel" class="bc-line cancel" @tap="order.started?open('orders/after'):panel='取消预约'">{{
        card.coordinating ? '撤回' : order.started ? '申请退款' : '取消'
      }}</view>
      <view v-if="thirdAppearance && paymentAction" class="bc-primary pay" aria-role="button" @tap="openPayment">{{ paymentAction }}</view>
      <view v-else-if="!thirdAppearance && card.canPay" class="bc-primary pay" @tap="open('booking/pay')">{{
        itemized && order.amount === 0 && order.payment === '未付' ? '确认权益' : order.payment === '核实中' || !remaining ? '查款' : '去支付'
      }}</view>
      <view v-else-if="editable && !order.cancelReview" class="bc-primary modify" @tap="open('orders/change')">修改预约</view>
      <view v-else-if="terminal(order)" class="bc-primary reorder" @tap="again">再次预约</view>
    </view>
    <custom-panel v-if="panel" :second="!!secondOrder" :title="panel" @close="panel = ''; trial = null">
      <template v-if="panel==='客服核实交接 · 本地预览'">
        <view class="bc-note">仅在客服已核实新旧人员与下单人同意后确认交接。原人员立即失权，费用由客服逐段核实。</view>
        <view v-for="w in candidates" :key="w.id" class="bc-row successor" @tap="acceptTransfer(w.id)">{{w.name}}<text class="bc-link">已核实，确认交接 ›</text></view>
      </template>
      <template v-if="panel==='客服派单 · 本地预览'">
        <view class="bc-note">一次仅邀一位，接单前由对方确认。</view>
        <view v-for="w in candidates" :key="w.id" class="bc-row candidate" @tap="sendTo(w.id)">{{w.name}} · {{score(records(),w.id)||'暂无评价'}}<text class="bc-link">发出邀请 ›</text></view>
      </template>
      <template v-if="panel === '取消预约'">
        <view class="bc-note">{{
          card.coordinating
            ? '撤回后无需退款'
            : order.started
              ? '服务已开始，将由客服核实'
              : order.arrived
                ? '已签到，客服核实尚未开始后全退'
                : card.canPay
                  ? '确认未付且关单后才释放相关占用'
                  : order.quote.pass?'取消后释放本次占用，不退购卡款':'未开始将按原支付全退，退清后核对抵扣积分和优惠券'
        }}</view>
        <view v-if="order.quote.pass && !card.coordinating && (!itemized || card.canPay || order.arrived || order.started)" class="bc-note">未开始只释放本次占用，不退购卡款。</view>
        <view class="bc-options"
          ><view
            v-for="s in titles"
            :key="s"
            class="bc-chip reason"
            :class="{ 'bc-on': s === reason }"
            @tap="reason = s"
            >{{ s }}</view
          ></view
        >
        <input class="bc-input cancel-note" placeholder="补充说明（选填）" v-model="cancelText" :cursor-spacing="90"/>
        <view class="bc-primary end" @tap="endOrder">{{ order.started ? '提交核实' : '确认取消' }}</view>
      </template>
      <template v-if="panel === '重选结算方式' && trial && order.offer">
        <view class="bc-note">仅试算。同意客服方案时再核对并占用权益。</view>
        <view v-for="p in trial.choices" :key="p.id" class="bc-row opt" :class="{ 'bc-on': !p.reason && trial.plan === p.id }"
          @tap="chooseOffer(p, trial.usePoints)">
          <view class="bc-grow">{{ !p.reason && trial.plan === p.id ? '✓ 已选 ' : '' }}{{ p.label }}
            <view v-if="p.reason || p.info" class="bc-note">{{ p.reason || p.info }}</view>
          </view>
          <text v-if="!p.reason">¥{{ money(p.amount) }}</text>
        </view>
        <view class="bc-row points" @tap="!pointReason && chooseOffer(trial.total, !trial.usePoints)">
          <view class="bc-grow">可用 {{ Math.max(user.points,0) }} 积分<view class="bc-note">{{ pointReason || '本次用 ' + trial.total.points + ' 分抵 ¥' + money(trial.total.credit) }}</view></view>
          <text v-if="!pointReason">{{ trial.usePoints ? '✓ 已启用' : '使用积分' }}</text>
        </view>
        <view v-if="trial.total.reason" class="bc-alert">{{ trial.total.reason }}</view>
        <view v-else class="bc-primary save-offer" @tap="saveOffer">确认选择 · {{ trial.minutes }} 分钟 · ¥{{ money(trial.total.amount) }}</view>
      </template>
      <template v-if="panel === '确认人员已到场'">
        <view class="bc-note">请核对本次安排。仅在准备开始服务时将验证码告知当前承接人。</view>
        <view class="bc-primary reveal" @tap="confirmStart">已到场，查看本次验证码</view>
      </template>
      <template v-if="panel === '撤销本项授权' || panel === '授权当前承接人'">
        <view class="bc-note"
          >{{ order.person }} · {{ documents[currentKey] }} ·
          仅限当前订单和本次安排。撤销后需要重新授权才可办理。</view
        >
        <view class="bc-primary consent" @tap="revokeOrGrant">确认{{ panel }}</view>
      </template>
      <template v-if="panel === '提交异议'">
        <view class="bc-note">模拟登记后，未结事项将暂停自动确认。</view>
        <view class="bc-row complaint" @tap="dispute('投诉')">提交服务投诉 ›</view
        ><view class="bc-row refund" @tap="dispute('退款')">提交退款申请 ›</view>
      </template>
    </custom-panel>
    <!-- #endif -->
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-else :class="thirdAppearance ? 'care-page order-third' : secondAppearance ? 'care-page care-second' : ''">
    <view v-if="itemized" class="care-header"><custom-page-header back title="订单详情" /></view>
    <custom-page-status kind="lock" theme-class="care-state" title="当前订单不可访问"
      primary="我的订单" @primary="openOrders('全部')" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-else class="care-page bc care-empty-screen care-safe-end" :class="{ 'care-second': secondOrder, 'order-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!itemized" back title="订单详情" /></view>
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" :kind="failed ? 'error' : 'page'" :title="statusText"
      :primary="failed ? '重新加载' : ''" @primary="reload" />
  </view>
  <!-- #endif -->
</template>
<style scoped lang="scss">
@import "./case.scss";
/* #ifndef PEIZHEN_PREVIEW */
.care-page.bc { padding-bottom:calc(24rpx + env(safe-area-inset-bottom)); overflow-wrap:anywhere; }
.bc .total { flex-wrap:wrap; }
.bc .total .bc-money { margin-left:auto; max-width:100%; white-space:normal; }
.itinerary .service-line:last-child { margin-bottom:0; }
.bc .bc-between .bc-link { flex:none; line-height:44px; text-align:right; }
/* #endif */
.timeline { background:linear-gradient(white,var(--care-tint, #fff1e5)); padding:2rpx 32rpx 60rpx; }
.timeline .status { color:var(--care-text); font-size:42rpx; }
.timeline .bc-sub,.timeline .hint { color:var(--care-link); font-size:max(13px,25rpx); line-height:1.55; }
.progress { display:flex; margin:34rpx -8rpx 0; }
.progress>view { position:relative; flex:1; text-align:center; color:#796e67; font-size:max(11px,23rpx); }
.progress>view:not(:first-child)::before { content:''; position:absolute; top:9rpx; height:3rpx; width:100%; right:50%; background:#d9ccc0; }
.progress .dot { position:relative; z-index:1; width:20rpx; height:20rpx; border-radius:50%; background:#d9ccc0; box-shadow:0 0 0 6rpx #fff7ef; margin:0 auto 14rpx; }
.progress .reached { color:var(--care-link); font-weight:600; }
.progress .reached .dot,.progress>view.reached::before { background:var(--care-brand); }
.care-second .itinerary { position:relative; margin-top:-30rpx; }
.care-second .itinerary.joined { margin-bottom:0; border-radius:18rpx 18rpx 0 0; }
.service-line { font-size:max(16px,32rpx); line-height:1.5; font-weight:650; margin-bottom:24rpx; }
.region { font-size:23rpx; margin-left:16rpx; color:var(--care-link); background:var(--care-tint); padding:5rpx 12rpx; border-radius:6rpx; font-weight:400; }
.subject { max-width:40%; font-weight:500; font-size:27rpx; }
.stop,.assigned { display:flex; gap:16rpx; align-items:flex-start; font-size:max(13px,27rpx); line-height:1.5; margin-top:15rpx; }
.stop image { width:33rpx; height:33rpx; flex:none; margin-top:4rpx; }
.assigned { color:var(--care-muted); margin-top:24rpx; }
.assigned text { color:var(--care-text); }
.contact-support { margin-top:18rpx; color:var(--care-link); line-height:44px; text-align:right; }
.assigned + .assigned { margin-top:12rpx; }
.care-second .total { font-size:max(14px,28rpx); padding:10rpx 0 24rpx; }
.care-second .total .bc-money { flex:none; font-size:max(22px,46rpx); line-height:1.25; }
.method { font-size:max(12px,24rpx); color:var(--care-muted); margin-top:6rpx; }
.refund-result .bc-val { color:var(--care-link); font-weight:600; }
.care-second .bc-bar .bc-primary { min-width:0; }
.care-second .grant,.care-second .add-doc { flex:none; }
.care-second .bc-tag { flex:none; color:var(--care-link); background:var(--care-tint); }
.care-second .coordination { position:relative; margin-top:0; border-radius:0 0 18rpx 18rpx; border-top:1px dashed #f0e3d6; }
.care-second .coordination .bc-note { line-height:1.65; margin:12rpx 0; }
.care-second .coordination .bc-between { gap:20rpx; margin-top:24rpx; }
.care-second .coordination .bc-between view { flex:1; }
.care-second .choose-offer,.delta { background:var(--care-tint); padding:14rpx; color:var(--care-link); }
.delta { display:flex; justify-content:space-between; gap:16rpx; flex-wrap:wrap; font-size:25rpx; }
.care-second .opt { padding:18rpx; margin:10rpx 0; border-radius:9rpx; }
.care-second .save-offer { margin-top:16rpx; }
.care-second .bc-val { overflow-wrap:anywhere; }

.bc-bar .bc-line,
.bc-bar .bc-primary {
  padding: 9px 14px;
  font-size: 13px;
}
.care-second .bc-bar .cancel { border-color:var(--care-brand); color:var(--care-link); }
.bc-bar .cancel { min-width:80px; flex:none; border-color:#c0d1c8; color:#465e53; }
.bc-bar .bc-primary { flex:1; max-width:48%; }
.bc-bar .list {
  padding: 12px 0;
  font-size: 13px;
}
.bc-hero {
  padding: 16px 18px 19px;
}
.bc-title {
  margin-bottom: 6px;
}
.order-third {
  --care-background:#f4f5f9;
  --care-text:#21242a;
  --care-muted:#606b77;
  --care-link:#096a69;
  --care-accent:#19928e;
  --care-price:#bf4e1c;
  --care-action:#087772;
  --care-tint:#e9f9f6;
  --care-gold:#4dbcb4;
  --care-border:#ebeff2;
  --care-status-action:#087772;
  --care-status-ink:#244145;
  --care-radius:28rpx;
  --care-shadow:none;
  overflow-wrap:anywhere;
  line-height:1.5;
  .care-header { background:#fff; }
  .bc-card { margin:var(--care-gutter); padding:26rpx 32rpx; }
  .bc-title { color:var(--care-text); font-size:max(16px,32rpx); border:0; padding:0; margin-bottom:16rpx; }
  .bc-title::before { content:''; display:inline-block; width:6rpx; height:28rpx; background:var(--care-gold); border-radius:5rpx; vertical-align:-2rpx; margin-right:14rpx; }
  .bc-note { color:var(--care-muted); font-size:max(13px,26rpx); }
  .bc-row { color:var(--care-muted); font-size:max(14px,28rpx); min-height:44px; border-color:var(--care-border); }
  .bc-row>text { min-width:0; max-width:68%; text-align:right; color:var(--care-text); }
  .bc-row .bc-link,.refund-result .bc-val { color:var(--care-link); }
  .bc-row .bc-money,.bc-money { color:var(--care-price); font-size:max(21px,44rpx); font-weight:600; font-variant-numeric:tabular-nums; }
  .total { color:var(--care-text); padding:8rpx 0 18rpx; flex-wrap:wrap; }
  .total .bc-money { max-width:100%; margin-left:auto; }
  .refund-result { align-items:baseline; }
  .bc-line { color:var(--care-link); border-color:#86cbc6; }
  .bc-primary,.bc-line { padding:16rpx 26rpx; font-weight:500; }
  .bc-chip { min-height:44px; color:var(--care-link); background:var(--care-tint); }
  .bc-on { color:#fff; background:var(--care-action, #087772); }
  .bc-on .bc-note,.bc-on>text { color:inherit; }
  .bc-input { color:var(--care-text); min-height:44px; }
  .bc-between { gap:20rpx; margin-top:22rpx; }
  .bc-between>view { flex:1; min-width:0; }
  .grant,.add-doc { flex:none; }
  .docs,.hide { line-height:44px; color:var(--care-link); }
  .choose-offer,.delta { padding:16rpx 18rpx; background:var(--care-tint); color:var(--care-link); border:0; }
  .choose-offer { border-radius:18rpx; }
  .opt { padding:20rpx; border-radius:16rpx; }
  .opt>text { flex:none; }
  .bc-spaced { margin:var(--care-gutter); }
  .contact-support { text-align:center; border-top:1px solid var(--care-border); margin:22rpx 0 -14rpx; }
  .bc-bar { padding:16rpx 26rpx calc(16rpx + env(safe-area-inset-bottom)); border-radius:28rpx 28rpx 0 0; box-shadow:0 -4rpx 24rpx #232d4008; border:0; }
  .bc-bar .list { color:var(--care-link); font-size:max(13px,27rpx); }
  .bc-bar .cancel { margin-left:auto; border-color:#dbe0e5; color:var(--care-muted); }
  .bc-bar .bc-primary { font-size:max(14px,30rpx); min-width:0; min-height:max(44px,90rpx); padding:16rpx; }
  .event .bc-note { text-align:center; line-height:44px; }
}
</style>
