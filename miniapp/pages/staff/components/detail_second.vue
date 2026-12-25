<script setup>
import { computed } from 'vue'
import { localTime } from '@/utils/format.js'
import { staffMoney } from '@/utils/staff-display.js'

const props = defineProps({ order: Object, deadline: Object, action: String, message: String })
const emit = defineEmits(['request', 'reveal', 'help', 'income', 'review'])
const live = computed(() => props.order.stage === 'active')
const period = computed(() => {
  const start = props.order.time || localTime(props.order.start)
  const end = localTime(props.order.end)
  return start + ' – ' + (start.slice(0, 10) === end.slice(0, 10) ? end.slice(11) : end.slice(5))
})
const hint = computed(() => {
  const r = props.order
  if (r.restricted || r.warning) return r.restricted || r.warning
  if (props.deadline) return '请在倒计时结束前答复，超时自动撤回。'
  if (!live.value) {
    if (r.paused && r.status === '待用户确认完成') return '自动完成已暂停，等待客服处理'
    if (r.early) return '提前结束，已处理'
    return '本单授权资料已收回'
  }
  if (r.missing.length) return '已接单，资料齐全后才能开始服务'
  if (r.help || r.handover || r.exit === '待审核') return ''
  if (r.started) return r.required ? '提交完成前，请填写本单反馈' : '请在服务结束后提交完成'
  if (r.arrived) return '已签到，请与用户核对验证码'
  if (r.checkin === '客服核实中') return '客服正在核实签到，请留意进度'
  return r.checkinResult || '到场后先签到，再验证开始'
})
</script>

<template>
  <view class="overview">
    <view class="heading">
      <text>{{ order.title }}</text>
      <view v-if="deadline" class="timer" :class="{ urgent: deadline.urgent }">
        <image src="/static/care/order-watch.svg" />{{ deadline.label }}
      </view>
    </view>
    <view v-if="hint" class="hint">{{ hint }}</view>
  </view>
  <view class="paper itinerary">
    <view class="subject"><view>{{ order.name }}<text class="kind">{{ order.type }}</text></view><text class="surname">{{ order.person }}</text></view>
    <view class="stop"><image src="/static/care/order-watch.svg" />{{ period }}</view>
    <view class="stop"><image src="/static/care/order-visit.svg" />{{ order.area }}</view>
    <template v-if="live && !order.restricted">
      <view v-if="order.ability" class="stop">指定能力 · {{ order.ability }}</view>
      <view v-if="order.task" class="task">{{ order.task }}<text v-if="order.delivery"> · {{ order.delivery }}</text></view>
      <view class="link reveal" aria-role="button" hover-class="bc-press" @tap="emit('reveal')">本单授权资料<text>查看 ›</text></view>
    </template>
  </view>
  <view v-if="live" class="paper progress">
    <view class="heading">
      <text>履约进度</text>
      <view v-if="action" class="request" aria-role="button" hover-class="bc-press" @tap="emit('request')">{{ action }} ›</view>
    </view>
    <view v-if="order.missing.length" class="notice">
      <view>待下单人补齐并授权 · {{ order.missing.join('、') }}</view>
      <view v-if="!order.help && !order.restricted" class="help" aria-role="button" hover-class="bc-press" @tap="emit('help')">联系平台协助 ›</view>
    </view>
    <view v-if="order.help" class="notice">{{ order.help }}</view>
    <view v-if="order.handover" class="notice">{{ order.handover }}，客服确认前保留原安排</view>
    <view v-else-if="order.exit" class="notice">退出申请 · {{ order.exit }}<text v-if="order.exitResult">，{{ order.exitResult }}</text><text v-else-if="order.exit === '待审核'">，原安排保留</text></view>
    <view class="steps">
      <view :class="{ done: order.arrived }">到场签到<view>{{ order.arrived ? localTime(order.arrived).slice(5) : order.checkin || '未签到' }}</view></view>
      <view :class="{ done: order.started }">验证开始<view>{{ order.started ? localTime(order.started).slice(5) : '未开始' }}</view></view>
    </view>
    <view v-if="order.late" class="note">迟到 {{ order.late }} 分钟，已提醒客服核实</view>
  </view>
  <view class="paper record">
    <template v-if="deadline || live">
      <view class="heading">预估基础佣金<text class="amount">{{ staffMoney(order.estimate) }}</text></view>
      <view class="note">{{ order.formula }}，有争议时暂停结算</view>
    </template>
    <view v-else class="link income" aria-role="button" hover-class="bc-press" @tap="emit('income')">我的收入<text>查看明细 ›</text></view>
    <view v-if="order.status === '已完成'" class="link review" aria-role="button" hover-class="bc-press" @tap="emit('review')">评价下单人<text>仅平台可见 ›</text></view>
    <view class="number">订单号 {{ order.no }}</view>
  </view>
  <view v-if="message && message !== hint" class="feedback">{{ message }}</view>
</template>

<style scoped lang="scss">
.overview { background:linear-gradient(white,#fff2e7); padding:12rpx 32rpx 58rpx; }
.heading,.subject,.link { display:flex; align-items:center; justify-content:space-between; gap:14rpx; font-weight:600; font-size:max(15px,30rpx); }
.overview .heading { font-size:42rpx; flex-wrap:wrap; }
.hint,.notice,.feedback { color:var(--care-link); font-size:max(13px,26rpx); line-height:1.55; margin-top:10rpx; }
.timer,.stop { display:flex; gap:12rpx; }
.timer { color:var(--care-text); font-size:max(14px,29rpx); align-items:center; font-variant-numeric:tabular-nums; }
.timer.urgent { color:#bc400e; }
.timer image,.stop image { flex:none; width:34rpx; height:34rpx; }
.paper { margin:20rpx 24rpx; padding:26rpx 28rpx; border-radius:18rpx; background:white; color:var(--care-text); font-size:max(13px,27rpx); line-height:1.55; overflow-wrap:anywhere; }
.itinerary { position:relative; margin-top:-30rpx; }
.subject { align-items:baseline; font-size:max(16px,32rpx); margin-bottom:22rpx; }
.kind { display:inline-block; margin-left:14rpx; font-size:max(11px,23rpx); padding:3rpx 12rpx; border-radius:6rpx; font-weight:400; background:var(--care-tint); color:var(--care-link); }
.surname { flex:none; font-weight:400; color:var(--care-muted); font-size:max(13px,26rpx); }
.stop { align-items:flex-start; margin-top:14rpx; }
.stop image { margin-top:4rpx; }
.task,.notice { padding:14rpx 18rpx; border-radius:9rpx; background:var(--care-tint); margin-top:16rpx; }
.link,.request,.help { min-height:44px; display:flex; align-items:center; font-size:max(13px,27rpx); font-weight:500; }
.link text,.request,.help { color:var(--care-link); }
.reveal,.review,.number { border-top:1px solid var(--care-border); }
.reveal { margin:20rpx 0 -16rpx; }
.progress { padding-top:10rpx; }
.steps { display:flex; margin-top:16rpx; gap:12rpx; font-size:max(12px,25rpx); color:var(--care-muted); }
.steps > view { position:relative; flex:1; padding-left:26rpx; }
.steps > view::before { position:absolute; left:0; top:.5em; content:''; border:4rpx solid #dcd7d1; border-radius:50%; width:8rpx; height:8rpx; }
.steps .done::before { background:var(--care-brand); border-color:var(--care-brand); }
.steps view view { color:var(--care-text); font-weight:500; margin-top:5rpx; }
.amount { color:var(--care-price); font-size:max(17px,35rpx); }
.note,.number { color:var(--care-muted); font-size:max(12px,25rpx); margin-top:10rpx; }
.number { margin-top:22rpx; padding-top:19rpx; }
.income { margin-top:-16rpx; }
.review + .number { margin-top:0; }
.feedback { margin:0 32rpx; }
</style>
