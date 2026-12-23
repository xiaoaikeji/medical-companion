<script setup>
import { secondAppearance } from '@/store/appearance.js'
import { pointsUnavailable } from '@/utils/benefit-display.js'
import { computed, ref } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { handoverCandidates, coordinateHandover } from '@/utils/staff.js'
import { requestReminder } from '@/utils/native.js'
import { reminderTemplate } from '@/store/app-configuration.js'
import { currentOrder } from '@/store/booking.js'
import { openOrders } from '@/store/orders.js'
import { user, go, notice, accountSlot, team, businessTime } from '@/store/local.js'
import { documents } from '@/mock/booking.js'
import { localTime, money } from '@/utils/format.js'
import { finish, terminal, checkSlot } from '@/utils/booking.js'
import { settled, dispatch, expireInvitation, withdraw, updateStatus, invite, closeOrder } from '@/utils/settlement.js'
import { propose, previewOffer, chooseOfferPlan, confirmOffer, grant, reviewChange, lookupNotice } from '@/utils/arrangements.js'
import {score} from '@/utils/reviews.js'
import {commission,verifyPayee} from '@/utils/income.js'
import {payments} from '@/utils/refunds.js'
import {records,synchronizeOrders} from '@/store/local.js'
import { startService, resolve, confirmCompletion, cancel } from '@/utils/fulfillment.js'

const { order, card, open } = currentOrder()
const panel = ref(''),
  message = ref(''),
  reason = ref(''),cancelText=ref(''),
  seen = ref(0),
  stamp = ref(Date.now()),
  revealed = ref(false)
const editable = computed(
  () =>
    settled(order.value) &&
    !order.value.started &&
    !terminal(order.value) &&
    order.value.status !== '待用户确认完成'
)
const patient = computed(() => user.value?.family?.find((p) => p.id === order.value?.patientId))
const secondOrder = computed(() => secondAppearance.value &&
  (card.value?.coordinating || card.value?.canPay || order.value?.withdrawn || order.value?.coordinated ||
    order.value?.status === '待确认' || order.value?.payment === '已关闭'))
const trial = ref(null)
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
  if (price.id !== o.quote.id) return '已改选结算方式，按新方案核算。'
  if (price.points !== o.quote.points) return '积分抵扣有变化，请核对实付。'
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
const localDeadline = (ms) => localTime(ms).slice(5)
let timer
function hide() {
  clearInterval(timer)
  revealed.value = false
  panel.value = ''
}
onHide(hide)
onUnload(hide)
onLoad((q) => {
  if (q.action === 'cancel') order.value?.started?open('orders/after'):panel.value = '取消预约'
})
function tick() {
  const o = order.value
  stamp.value = Date.now()
  if(o)expireInvitation(o,stamp.value)
  if (o?.completeAt && stamp.value >= o.completeAt) confirmCompletion(o)
  if (o?.status === '待客服协调' && o.offer && o.offer.until <= stamp.value) {
    panel.value = ''
    closeOrder(user.value, o)
    info('答复期限已过，协调申请已关闭，未收费')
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
      result = '原券已失效，请重选优惠'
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
    const start = Date.parse('2026-12-18T11:00:00+08:00')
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
function confirmPlan() {
  const o = order.value
  if (!o?.offer) return
  const error = confirmOffer(user.value, o, o.offer.version)
  if (error) return info(error)
  open(o.payment === '未付' ? 'booking/pay' : 'booking/result')
}
async function subscribe() {
  const o = order.value
  if (!o) return
  const result = await requestReminder(uni, reminderTemplate.value)
  if (o === order.value) info(result)
}
function revokeOrGrant() {
  const o = order.value
  panel.value = ''
  if (o) info(grant(user.value, o, currentKey.value, seen.value))
}
const currentKey = ref('')
function grantPanel(k) {
  currentKey.value = k
  seen.value = order.value.version
  panel.value = order.value.grants[k] ? '撤销本项授权' : '授权当前承接人'
}
function endOrder() {
  if(!order.value)return
  if(!reason.value)return info('请选择取消原因')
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
  revealed.value = seen.value === order.value.version && !!order.value.arrived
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
  info(dispatch(user.value,o,id)||'邀请已发出，等待本人确认')
}
function again() {
  go('booking/index', { again: order.value.no, id: order.value.item.id })
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="{ 'care-second': secondOrder }" v-if="order">
    <view class="care-header"><custom-page-header :inverse="!secondOrder" back title="订单详情" /></view>
    <view class="bc-hero">
      <view class="bc-between"
        ><view class="bc-head status">{{ order.status }}</view
        ><text class="remind" @tap="subscribe">{{
          order.subscribed ? '已订阅' : '订阅提醒'
        }}</text></view
      >
      <view class="bc-sub">{{ card.arrangement }}</view>
      <view v-if="card.canPay" class="bc-sub">
        {{
          order.payment === '核实中'
            ? '款项核实中，暂不可重付'
            : remaining
              ? '剩余付款时间 ' + Math.floor(remaining / 60) + ':' + String(remaining % 60).padStart(2, '0')
              : '时间已到，请查询原单'
        }}
        <view v-if="order.start && order.hold">{{ order.payment === '核实中' || !remaining ? '核实期间保留原时段' : '该时段为你保留至付款截止时间' }}</view>
      </view>
    </view>
    <view v-if="message || order.review" class="bc-alert bc-spaced">{{ message || order.review }}</view>
    <view v-if="card.coordinating" class="bc-card coordination">
      <view class="bc-title">{{ order.offer ? '请确认客服方案' : '客服正在协调' }}</view>
      <view class="bc-note"
        >预估 ¥{{ card.amountLabel }} · 暂不收费，不占人和权益。保留申请时服务售价 ¥{{
          money(order.price)
        }}。</view
      >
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
          <text>{{ order.offer.minutes }} 分钟 · 用 {{ order.offer.price.points }} 分抵 ¥{{ money(order.offer.price.credit) }}</text>
          <text>{{ difference }}</text>
        </view>
        <view class="bc-note">{{ offerNote }}</view>
        <view class="bc-note"
          >{{ localDeadline(order.offer.until) }} 前答复，逾期关闭申请。确认前会再核人选和价格。</view
        >
        <view class="bc-between"
          ><view
            class="bc-line revise"
            @tap="order.offer = null; message = '已请求重新协调'"
            >重新协调</view
          ><view class="bc-primary agree" @tap="order.offer.price.reason ? editOffer() : confirmPlan()">{{ order.offer.price.reason ? '重选优惠' : '同意方案' }}</view></view
        >
      </template>
    </view>
    <view class="bc-card" v-if="order.change && editable">
      <view class="bc-title">{{ order.change.kind }} · {{ order.change.approved ? '待您确认' : '待复核' }}</view>
      <view class="bc-note">{{ order.change.patch.summary }} · 确认生效前保留原安排</view>
      <view class="bc-between"
        ><view
          class="bc-line withdraw"
          @tap="order.change = null; order.review = ''"
          >撤回申请</view
        ><view
          class="bc-primary accept-change"
          v-if="order.change.approved"
          @tap="info(reviewChange(user, order, false, true))"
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
        <view v-else class="bc-chip add-doc" @tap="go('family/documents', { id: order.patientId })">去补充</view>
      </view>
      <view class="bc-note bc-link docs" @tap="go('family/documents', { id: order.patientId })"
        >到原档案核对尾号或更正 ›</view
      >
    </view>
    <view class="bc-card" v-if="order.arrived && !terminal(order)">
      <view class="bc-title">{{
        order.ended ? '实际服务时间' : order.started ? '服务进度' : '已到场签到，尚未开始'
      }}</view>
      <template v-if="!order.started">
        <view class="bc-note">签到不计时、不核销。确认人员已到场再提供验证码，无法给码请联系客服核实。</view>
        <view v-if="revealed" class="bc-row hide" @tap="revealed = false">{{ order.code }}<text>隐藏</text></view>
        <view
          v-else-if="order.status === '待服务'"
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
          >加时与补款 ›</view
        >
      </template>
    </view>
    <view class="bc-card" v-if="order.status === '待用户确认完成' || order.status === '已完成'">
      <view class="bc-title">{{
        order.early ? (order.issues.length ? '提前中断，平台核实中' : '提前结束，已处理') : '本次反馈'
      }}</view>
      <view class="bc-note">{{ order.feedback || '暂无获授权的反馈' }}</view>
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
    <view class="bc-card">
      <view class="bc-between"
        ><view class="bc-title">{{ order.name }}</view
        ><text class="bc-tag">{{ order.region }}</text></view
      >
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
      <view v-if="order.remark" class="bc-note">{{ order.remark }}</view>
      <view v-for="(item, i) in order.changes" :key="i" class="bc-note">{{ item }}</view>
    </view>
    <view class="bc-card">
      <view class="bc-title">费用与订单</view>
      <view v-if="order.withdrawn" class="bc-note">协调已关闭，没有扣款或占用权益。</view>
      <view v-if="!order.withdrawn && order.quote.off" class="bc-row"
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
      <view class="bc-row"
        >{{ order.payment
        }}<text class="bc-money">{{ card.coordinating ? '预估 ' : '' }}¥{{ card.amountLabel }}</text></view
      >
      <view v-if="!order.withdrawn && order.quote.pass" class="bc-row"
        >次卡<text>{{
          card.coordinating ? '未占用' : order.used ? '已核销1次' : order.occupied ? '已占1次，未核销' : '已释放'
        }}</text></view
      >
      <view v-for="x in order.segments" :key="x.no" class="bc-row"
        >加时 {{ x.minutes }} 分钟<text>{{ x.status }} · ¥{{ money(x.amount) }}</text></view
      >
      <view class="bc-row" v-if="order.refund"
        >退款进度<text class="bc-link">{{ order.refund }}</text></view
      >
      <view class="bc-row"
        >订单号<text class="no">{{ order.no }}</text></view
      >
      <view v-if="order.paymentNo" class="bc-row"
        >支付编号<text>{{ order.paymentNo }}</text></view
      >
      <view class="bc-note">{{ order.created }} 下单 · {{ order.app }}</view>
      <view class="bc-note">{{ order.item.notice }}</view>
      <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
    </view>
    <view class="bc-card" v-if="!order.legacy">
      <view v-if="order.status==='已完成'&&order.finishedBy" class="bc-row review" @tap="open('orders/review')">服务评价<text class="bc-link">{{order.rating?'查看评价':'去评价'}} ›</text></view>
      <view v-if="settled(order)&&(order.started||order.status==='已取消')" class="bc-row after" @tap="open('orders/after')">售后与退款<text class="bc-link">{{order.refund||'查看或申请'}} ›</text></view>
      <view class="bc-row complain" @tap="open('orders/complaint')">订单投诉<text class="bc-link">{{order.complaints?.[0]?.status||'问题反馈'}} ›</text></view>
    </view>
    <view v-if="order.checkin && !order.arrived && editable" class="bc-alert bc-spaced">到场签到 · {{order.checkin.status}}</view>
    <view v-if="order.help || order.qualificationReview || order.handover" class="bc-alert bc-spaced">{{order.qualificationReview || order.help?.status || order.handover?.status}}</view>
    <view v-if="order.extra" class="bc-alert bc-spaced" @tap="open('orders/extra')">加时 {{order.extra.minutes}} 分钟 · {{order.extra.status}} ›</view>
    <view class="bc-card">
      <view class="bc-title">开发预览 · 双端联动</view>
      <picker v-for="line in decisions" :key="line.x.no" :range="line.options" @change="choosePayee(line,$event.detail.value)"><view class="bc-row">模拟核实计佣人<text>{{line.x.no}} ›</text></view></picker>
      <view v-if="order.handover && order.status==='服务中'" class="bc-row transfer" @tap="transfer">模拟客服核实交接<text>选择承接人 ›</text></view>
      <view v-if="worker && !order.legacy" class="bc-row switch-worker" @tap="accountSlot(worker.user,true)">切到服务测试账号<text>{{worker.name}} ›</text></view>
      <view v-else-if="editable && order.start" class="bc-row dispatch" @tap="chooseDispatcher">模拟客服派单<text>选择人员 ›</text></view>
    </view>
    <picker class="event" :range="events" @change="run"
      ><view class="bc-note bc-spaced">开发预览 · 模拟客服、接单或渠道事件 ›</view></picker
    >
    <view class="bc-bar">
      <view class="bc-link list" @tap="openOrders('全部')">我的订单</view>
      <view v-if="!terminal(order) && !order.ended" class="bc-line cancel" @tap="order.started?open('orders/after'):panel='取消预约'">{{
        card.coordinating ? '撤回' : order.started ? '申请退款' : '取消'
      }}</view>
      <view v-if="card.canPay" class="bc-primary pay" @tap="open('booking/pay')">{{
        order.payment === '核实中' || !remaining ? '查款' : '去支付'
      }}</view>
      <view v-else-if="editable" class="bc-primary modify" @tap="open('orders/change')">修改预约</view>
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
  </view>
  <custom-page-status
    v-else
    kind="lock"
    theme-class="care-state"
    title="当前订单不可访问"
    primary="我的订单"
    @primary="openOrders('全部')"
  />
</template>
<style scoped>
.care-second .bc-hero { border-radius:0; background:var(--care-hero); padding:32rpx 36rpx 58rpx; }
.care-second .coordination { position:relative; margin-top:-26rpx; }
.care-second .coordination .bc-note { line-height:1.65; margin:12rpx 0; }
.care-second .coordination .bc-between { gap:20rpx; margin-top:24rpx; }
.care-second .coordination .bc-between view { flex:1; }
.care-second .choose-offer,.delta { background:var(--care-tint); padding:14rpx; color:var(--care-link); }
.delta { display:flex; justify-content:space-between; gap:16rpx; flex-wrap:wrap; font-size:25rpx; }
.care-second .opt { padding:18rpx; margin:10rpx 0; border-radius:9rpx; }
.care-second .save-offer { margin-top:16rpx; }
.care-second .bc-val { overflow-wrap:anywhere; }

.remind {
  font-size: 12px;
  border-radius: 20px;
  padding: 9px 14px;
  border: 1px solid #ffffff75;
}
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
</style>
