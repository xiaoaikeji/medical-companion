<script setup>
import { ref, computed } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { careIcons } from '@/config/care-icons.js'
import { secondAppearance } from '@/store/appearance.js'
import { localTime, money } from '@/utils/format.js'
import { currentOrder } from '@/store/booking.js'
import { user,go } from '@/store/local.js'
import { checkout, channels, queryOriginal, queryChannels } from '@/utils/settlement.js'
const { order: o, open } = currentOrder(true)
const queryChoice = ref(0)
const modes = [...channels, '模拟付款期限已到']
function simulate(e) {
  if (!o.value || o.value.busy) return
  const index = +e.detail.value
  if (querying.value) queryChoice.value = index
  else if (index === channels.length) {
    o.value.deadline = Date.now()
    tick.value = Date.now()
  } else choice.value = index
}
const tick = ref(Date.now()),
  choice = ref(0)
let timer
function stop() {
  clearInterval(timer)
}
onShow(() => {
  stop()
  tick.value = Date.now()
  timer = setInterval(() => (tick.value = Date.now()), 1000)
})
onHide(stop)
onUnload(stop)
const left = computed(() => Math.max(0, Math.ceil((o.value.deadline - tick.value) / 1000)))
const countdown = computed(() => Math.floor(left.value / 60) + ':' + String(left.value % 60).padStart(2, '0'))
const querying = computed(() => o.value.status === '待付款' && (o.value.payment === '核实中' || !left.value))
async function pay() {
  if (!o.value || o.value.busy) return
  const current = o.value
  if (querying.value) await queryOriginal(user.value, current, queryChoice.value)
  else await checkout(user.value, current, choice.value)
  if (o.value === current && !current.review) open('booking/result', true)
}
</script>
<template>
  <view v-if="o" class="bc care-page" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back :title="querying ? '查询原单' : '支付订单'" /></view>
    <view class="sum"
      ><view>{{ querying ? '原单金额' : '支付金额' }}</view>
      <view class="num"><text>¥</text>{{ money(o.amount) }}</view>
      <view v-if="querying" class="bc-alert">{{ o.payment === '核实中' ? '款项核实中，请勿重复支付。' : '付款时间已到，请查询原单。' }}</view>
      <view v-else-if="o.status === '待付款'" class="pay-time">
        剩余付款时间 {{ countdown }}
        <view v-if="left && o.hold" class="bc-note">该时段为你保留至付款截止时间</view>
      </view>
    </view>
    <view v-if="!querying && o.status === '待付款'" class="bc-card method">
      <view class="bc-title">选择支付方式</view>
      <view class="bc-between way"
        ><image class="wx" :src="careIcons.payment" aria-hidden="true" /><text class="bc-grow">微信支付</text><view class="radio"
      /></view>
    </view>
    <view class="bc-card">
      <view class="bc-title">订单信息</view>
      <template v-if="secondAppearance && !o.kind">
        <view class="bc-row">服务时间<text class="bc-val">{{ localTime(o.start) }}</text></view>
        <view class="bc-row">服务人员<text class="bc-val">{{ o.requestedPerson || o.person || '平台安排' }}</text></view>
        <view class="bc-row" v-if="o.quote?.label">结算方式<text class="bc-val">{{ o.quote.label }}{{ o.quote.points ? ' · 用 ' + o.quote.points + ' 积分' : '' }}</text></view>
      </template>
      <view class="bc-row"
        >{{o.kind==='fee'?'目标等级':o.kind?'所购套餐':'服务项目'}}<text class="bc-val">{{ o.name }}</text></view
      >
      <view class="bc-row"
        >订单编号<text>{{ o.no }}</text></view
      >
      <view class="bc-row" v-if="o.paymentNo"
        >支付编号<text>{{ o.paymentNo }}</text></view
      >
      <view v-if="o.review" class="bc-alert">{{ o.review }}</view>
    </view>
    <picker v-if="o.status === '待付款' && (!querying || o.paymentNo)" class="channel" :range="querying ? queryChannels : modes" :value="querying ? queryChoice : choice" @change="simulate"
      ><view class="bc-spaced bc-note">开发预览 · {{ querying ? queryChannels[queryChoice] : modes[choice] }} ›</view></picker
    >
    <view class="bc-bar"
      ><view class="bc-small"
        >{{ querying ? '原单' : '应付' }} <text class="bc-money">¥{{ money(o.amount) }}</text></view
      >
      <view v-if="o.status !== '待付款' || o.review" class="bc-primary" @tap="o.kind?go('benefits/purchase',{no:o.no},true):open('orders/detail',true)"
        >查看订单</view
      >
      <view v-else class="bc-primary pay" hover-class="bc-press" @tap="pay">{{ o.busy ? '正在核对…' : querying ? '查询原单' : '确认支付' }}</view>
    </view>
  </view>
</template>
<style scoped>
.sum {
  text-align: center;
  padding: 26px 0 10px;
  color: #526c5f;
  font-size: 12px;
}
.num {
  font-size: 38px;
  font-weight: 700;
  color: var(--care-price);
  margin-top: 6px;
}
.num text {
  font-size: 18px;
}
.way {
  font-size: 13px;
  padding: 12px;
}
.wx { width:30px; height:30px; }
.pay-time { font-size:13px; font-weight:500; color:#87501b; font-variant-numeric:tabular-nums; margin-top:5px; }
.radio {
  border: 2px solid var(--care-accent);
  background: var(--care-accent);
  box-shadow: inset 0 0 0 4px white;
  border-radius: 50%;
  width: 18px;
  height: 18px;
}
.pay {
  padding: 12px 26px;
}
.care-second .sum { background:var(--care-hero); color:white; padding:44rpx 34rpx 65rpx; font-size:27rpx; }
.care-second .sum + .bc-card { position:relative; margin-top:-32rpx; }
.care-second .num { font-size:80rpx; font-weight:650; color:white; line-height:1.35; }
.care-second .pay-time,.care-second .pay-time .bc-note { color:white; margin-top:12rpx; }
.care-second .way { padding:28rpx 0 6rpx; font-size:29rpx; }
.care-second .radio { border-color:var(--care-brand); background:var(--care-brand); }
.care-second .bc-bar .bc-primary { flex:1; }
.care-second .bc-small { min-width:35%; }
.care-second .bc-money { font-size:35rpx; }
.care-second .channel { min-height:44px; display:block; }
.care-second .bc-row text { min-width:0; max-width:70%; overflow-wrap:anywhere; text-align:right; }
</style>
