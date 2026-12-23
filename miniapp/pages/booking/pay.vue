<script setup>
import { ref, computed } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { careIcons } from '@/config/care-icons.js'
import { money } from '@/utils/format.js'
import { currentOrder } from '@/store/booking.js'
import { user,go } from '@/store/local.js'
import { checkout, channels } from '@/utils/settlement.js'
const { order: o, open } = currentOrder(true)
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
const querying = computed(() => o.value.payment === '核实中')
async function pay() {
  if (!o.value || o.value.busy) return
  await checkout(user.value, o.value, choice.value, querying.value)
  if (o.value && !o.value.review) open('booking/result', true)
}
</script>
<template>
  <view v-if="o" class="bc care-page">
    <view class="care-header"><custom-page-header inverse back title="支付订单" /></view>
    <view class="sum"
      ><view>支付金额</view>
      <view class="num"><text>¥</text>{{ money(o.amount) }}</view>
      <view v-if="querying" class="bc-alert">款项核实中，仅可查询原交易，请勿重复支付。</view>
      <view v-else-if="o.status === '待付款'" class="pay-time">
        {{ left ? '剩余付款时间 ' + countdown : '时间已到，请核实关单状态' }}
        <view v-if="left && o.hold" class="bc-note">该时段为你保留至付款截止时间</view>
      </view>
    </view>
    <view class="bc-card">
      <view class="bc-title">选择支付方式</view>
      <view class="bc-between way"
        ><image class="wx" :src="careIcons.payment" aria-hidden="true" /><text class="bc-grow">微信支付</text><view class="radio"
      /></view>
    </view>
    <view class="bc-card">
      <view class="bc-title">订单信息</view>
      <view class="bc-row"
        >{{o.kind==='fee'?'目标等级':o.kind?'所购套餐':'服务项目'}}<text>{{ o.name }}</text></view
      >
      <view class="bc-row"
        >订单编号<text>{{ o.no }}</text></view
      >
      <view class="bc-row" v-if="o.paymentNo"
        >支付编号<text>{{ o.paymentNo }}</text></view
      >
      <view v-if="o.review" class="bc-alert">{{ o.review }}</view>
    </view>
    <picker :range="channels" @change="choice = +$event.detail.value"
      ><view class="bc-spaced bc-note">开发预览 · {{ channels[choice] }} ›</view></picker
    >
    <view class="bc-bar"
      ><view class="bc-small"
        >实付 <text class="bc-money">¥{{ money(o.amount) }}</text></view
      >
      <view v-if="o.status !== '待付款' || o.review" class="bc-primary" @tap="o.kind?go('benefits/purchase',{no:o.no},true):open('orders/detail',true)"
        >查看订单</view
      >
      <view v-else class="bc-primary pay" @tap="pay">{{ querying || !left ? '查询原单' : '确认支付' }}</view>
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
</style>
