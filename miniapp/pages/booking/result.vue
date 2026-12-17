<script setup>
import { computed } from 'vue'
import { currentOrder } from '@/store/booking.js'
import { user, fallback,go } from '@/store/local.js'
import { settled, checkout } from '@/utils/settlement.js'
import { money } from '@/mock/booking.js'
const { order: o, open } = currentOrder(true)
const title = computed(
  () =>
    ({ 已付款: '支付成功', 权益结清: '权益已确认', 核实中: '支付结果核实中', 已关闭: '交易已关闭' })[
      o.value.payment
    ] ||
    o.value.result ||
    '尚未付款'
)
const hint = computed(() =>
  o.value.kind&&settled(o.value)?(o.value.card?'新卡已发放，预约时再选择服务对象':'新等级已生效，可在会员中心查看') :settled(o.value)
    ? o.value.payment === '权益结清'
      ? '已占用本次权益，验证开始后核销'
      : o.value.hold
        ? '已通知指定人员，请等待接单'
        : '客服将核实安排，请留意订单进度'
    : o.value.payment === '核实中'
      ? '查询原交易，不会重复扣款'
      : o.value.payment === '已关闭'
        ? '未支付，相关占用已释放'
        : '订单仍未支付，可在截止前继续支付'
)
function detail(){
 const x=o.value
 if(!x.kind)return open('orders/detail',true)
 if(!settled(x))return go('benefits/purchase',{no:x.no},true)
 return x.card?go('benefits/cards',{card:x.card},true):go('benefits/index',{},true)
}
function home() {
  uni.switchTab({ url: fallback })
}
function query() {
  if (o.value) checkout(user.value, o.value, 0, true)
}
</script>
<template>
  <view v-if="o" class="care-page bc">
    <view class="care-header"><custom-page-header inverse back title="支付结果" /></view>
    <view class="wrap">
      <view class="mark">{{ settled(o) ? '✓' : o.payment === '核实中' ? '…' : '!' }}</view>
      <view class="title">{{ title }}</view
      ><view class="bc-note"
        >{{ !o.kind&&settled(o) ? '您的陪诊服务已预约成功' : '' }}<view>{{ hint }}</view></view
      >
      <view class="amt">¥{{ money(o.amount) }}</view
      ><view class="bc-note">订单号 {{ o.no }}</view>
      <view class="bc-between actions">
        <view class="bc-line bc-grow detail" @tap="detail">{{o.kind&&settled(o)?o.card?'查看新卡':'会员中心':'查看订单'}}</view>
        <view v-if="o.payment === '核实中'" class="bc-primary bc-grow query" @tap="query">查原单</view>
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
  background: linear-gradient(135deg, #2e8b6e, #1a5a47);
  font-size: 38px;
  color: white;
  margin: 0 auto;
}
.title {
  font-size: 18px;
  font-weight: 700;
  color: #1a5a47;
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
</style>
