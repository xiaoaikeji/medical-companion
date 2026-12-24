<script setup>
import { computed, ref } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { secondAppearance } from '@/store/appearance.js'
import { currentOrder, returnToMember } from '@/store/booking.js'
import { user, fallback,go } from '@/store/local.js'
import { settled, queryOriginal, queryChannels } from '@/utils/settlement.js'
import { money } from '@/utils/format.js'
const { order: o, open } = currentOrder(true)
const queryChoice = ref(0)
const expired = ref(false)
let timer
function stop() { clearTimeout(timer) }
onShow(() => {
  stop()
  const remaining = (o.value?.deadline || 0) - Date.now()
  expired.value = remaining <= 0
  if (remaining > 0) timer = setTimeout(() => { expired.value = true }, remaining)
})
onHide(stop)
onUnload(stop)
const querying = computed(() => o.value.payment === '核实中' || (expired.value && o.value.status === '待付款'))
const title = computed(
  () =>
    ({ 已付款: '支付成功', 权益结清: '权益已确认', 核实中: '支付结果核实中', 已关闭: '交易已关闭' })[
      o.value.payment
    ] ||
    (querying.value && '付款时间已到') || o.value.result ||
    '尚未付款'
)
const hint = computed(() =>
  o.value.kind&&settled(o.value)?(o.value.card?'新卡已发放，预约时再选择服务对象':'新等级已生效，可在会员中心查看') :settled(o.value)
    ? o.value.payment === '权益结清'
      ? '已占用本次权益，验证开始后核销'
      : o.value.hold
        ? '已通知指定人员，请等待接单'
        : '客服将核实安排，请留意订单进度'
    : querying.value
      ? '查询原交易，不会重复扣款'
      : o.value.payment === '已关闭'
        ? '未支付，相关占用已释放'
        : '订单仍未支付，可在截止前继续支付'
)
function detail(){
 const x=o.value
 if(!x)return
 if(!x.kind)return open('orders/detail',true)
 if(!settled(x))return go('benefits/purchase',{no:x.no},true)
 if(secondAppearance.value && x.kind==='fee')return returnToMember()
 return x.card?go('benefits/cards',{card:x.card},true):go('benefits/index',{},true)
}
function home() {
  uni.switchTab({ url: fallback })
}
function query() {
  if (!o.value || o.value.busy) return
  queryOriginal(user.value, o.value, queryChoice.value)
  queryChoice.value = 0
}
</script>
<template>
  <view v-if="o" class="care-page bc" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back title="支付结果" /></view>
    <view v-if="secondAppearance" class="band" />
    <view class="wrap">
      <view class="mark">{{ settled(o) ? '✓' : o.payment === '核实中' ? '…' : '!' }}</view>
      <view class="title">{{ title }}</view
      ><view class="bc-note"
        >{{ !secondAppearance && !o.kind && settled(o) ? o.name : '' }}<view>{{ hint }}</view></view
      >
      <view class="amt">¥{{ money(o.amount) }}</view
      ><view class="bc-note">订单号 {{ o.no }}</view>
      <view v-if="secondAppearance && !o.kind" class="service">{{ o.name }} · {{ o.status }}</view>
      <picker v-if="querying && o.paymentNo" class="query-channel" :range="queryChannels" :value="queryChoice" @change="queryChoice = +$event.detail.value">
        <view class="bc-note">开发预览 · {{ queryChannels[queryChoice] }} ›</view>
      </picker>
      <view class="bc-between actions">
        <view class="bc-line bc-grow detail" @tap="detail">{{o.kind&&settled(o)?o.card?'查看新卡':'会员中心':'查看订单'}}</view>
        <view v-if="querying" class="bc-primary bc-grow query" @tap="query">{{ o.busy ? '核实中…' : '查原单' }}</view>
        <view v-else-if="o.status === '待付款'" class="bc-primary bc-grow retry" @tap="open('booking/pay', true)"
          >继续支付</view
        >
        <view v-else class="bc-primary bc-grow home" @tap="home">返回首页</view>
      </view>
    </view>
  </view>
</template>
<style scoped>
.wrap {
  text-align: center;
  padding: 50px 20px 20px;
}
.mark {
  width: 70px;
  line-height: 70px;
  border-radius: 50%;
  background: var(--care-action);
  font-size: 38px;
  color: white;
  margin: 0 auto;
}
.title {
  font-size: 18px;
  font-weight: 700;
  color: var(--care-brand);
  margin-top: 18px;
}
.amt {
  font-size: 26px;
  font-weight: 700;
  color: #d96b3b;
  margin-top: 14px;
}
.actions {
  margin-top: 40px;
}
.query-channel { display:block; padding-top:22px; min-height:44px; }
.care-second .band { height:185rpx; background:var(--care-hero); }
.care-second .wrap { position:relative; margin:-112rpx 22rpx 0; border-radius:18rpx; padding:52rpx 34rpx 44rpx; background:white; }
.care-second .mark { width:116rpx; line-height:116rpx; font-size:66rpx; }
.care-second .title { color:var(--care-text); font-size:36rpx; margin:28rpx 0 16rpx; }
.care-second .amt { color:var(--care-price); font-size:55rpx; font-variant-numeric:tabular-nums; }
.service { margin-top:35rpx; padding:24rpx 16rpx; background:var(--care-tint); font-size:27rpx; overflow-wrap:anywhere; }
.care-second .actions { gap:20rpx; margin-top:52rpx; }
.care-second .actions .bc-grow { flex:1; min-height:44px; box-sizing:border-box; }
</style>
