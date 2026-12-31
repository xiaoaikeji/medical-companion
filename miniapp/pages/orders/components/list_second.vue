<script setup>
defineProps({ rows: Array, state: String, filter: String, now: Number, message: String, hint: String, retryable: Boolean })
const emit = defineEmits(['more', 'retry', 'visit'])
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="state === 'loading' || state === 'idle'" class="blank" role="status">正在加载订单…</view>
  <view v-else-if="state === 'error'" class="blank failure">
    <view class="failure-icon">!</view>
    <view>订单加载失败，已保留当前筛选</view>
    <view class="action retry" aria-role="button" hover-class="pressed" @tap="emit('retry')">重新加载</view>
  </view>
  <view v-else-if="!rows.length" class="blank">
    <image class="receipt" src="/static/care/order-blank.svg" aria-hidden="true" />
    <view>{{ filter === '全部' ? '还没有订单' : '暂无' + filter + '订单' }}</view>
    <view class="action more" aria-role="button" hover-class="pressed" @tap="emit('more')">{{ filter === '全部' ? '浏览服务' : '查看全部订单' }} ›</view>
  </view>
  <view v-else class="records">
    <view v-for="(o,i) in rows" :id="'order-' + i" :key="o.no" class="record" hover-class="pressed" :hover-stay-time="65" @tap="emit('visit', o)">
      <view class="top">
        <text>订单号 {{ o.no }}</text>
        <text class="status" :class="{ muted: o.status === '已取消' || o.status === '已完成' }">{{ o.status }}</text>
      </view>
      <view class="subject">{{ o.name }}<text v-if="o.patient" class="patient">{{ o.patient }}</text></view>
      <view class="line"><text>{{ o.coordinating ? '期望时间' : '服务时间' }}</text>{{ o.time || '待补时间' }}</view>
      <view class="line"><text>服务地点</text>{{ o.location || '待核实' }}</view>
      <view class="line"><text>服务人员</text>{{ o.arrangement || '待安排' }}</view>
      <view v-if="o.coordinating" class="notice">暂不收费，不占用时段和权益</view>
      <view v-if="o.progress" class="notice">{{ o.progress }}</view>
      <view class="bottom">
        <view class="total">{{ o.coordinating ? '预估' : o.payment || '订单金额' }}
          <text v-if="o.amountLabel !== '待核实'" class="amount">¥{{ o.amountLabel }}</text><text v-else> · 金额待核实</text>
        </view>
        <view class="buttons">
          <view v-if="o.coordinating || (o.canPay && o.payment !== '核实中')" class="action cancel" hover-stop-propagation hover-class="pressed" @tap.stop="emit('visit', o, 'cancel')">{{ o.coordinating ? '撤回' : '取消' }}</view>
          <view v-if="o.canPay" class="action primary pay" hover-stop-propagation hover-class="pressed" @tap.stop="emit('visit', o, 'pay')">{{ o.payment === '核实中' || o.deadline <= now ? '查原单' : '去支付' }}</view>
          <view v-else class="action open" :class="{ primary: o.next !== '查看详情' }">{{ o.next }} ›</view>
        </view>
      </view>
    </view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-if="state === 'loading' || state === 'idle'" class="blank" role="status">正在加载订单…</view>
  <view v-else-if="state === 'guest' || state === 'role_denied' || state === 'blocked' || state === 'error'" class="blank failure order-empty">
    <view class="failure-icon">!</view>
    <view>{{ message || '订单加载失败' }}</view>
    <view v-if="hint">{{ hint }}</view>
    <view v-if="retryable" class="action retry" aria-role="button" hover-class="pressed" @tap="emit('retry')">重新加载</view>
  </view>
  <custom-page-status v-else-if="!rows.length" class="care-empty-panel" fill theme-class="care-state" art="calendar" kind="empty"
    :title="filter ? '暂无' + filter + '订单' : '暂无订单'" />
  <view v-else class="records">
    <view v-for="(o,i) in rows" :id="'order-' + i" :key="o.no" class="record" hover-class="pressed" :hover-stay-time="65" @tap="emit('visit', o)">
      <view class="top">
        <text>订单号 {{ o.no }}</text>
        <text class="status" :class="{ muted: o.doneTone }">{{ o.status }}</text>
      </view>
      <view class="subject">{{ o.name }}</view>
      <view class="line"><text>{{ o.timeTitle }}</text>{{ o.scheduledLabel }}</view>
      <view class="line"><text>下单时间</text>{{ o.createdLabel }}</view>
      <view class="line"><text>支付状态</text>{{ o.paymentLabel }}</view>
      <view class="line"><text>退款状态</text>{{ o.refundLabel }}</view>
      <view class="bottom">
        <view class="total">
          <text v-if="o.hasAmount" class="amount">¥{{ o.amountLabel }}</text>
          <text v-else>金额{{ o.amountLabel }}</text>
        </view>
        <view class="buttons">
          <view class="action open">查看详情 ›</view>
        </view>
      </view>
    </view>
  </view>
  <!-- #endif -->
</template>
<style scoped>
.blank { text-align:center; color:var(--care-muted); font-size:25rpx; padding-top:46rpx; }
.receipt { display:block; width:176rpx; height:184rpx; margin:0 auto 21rpx; }
.failure-icon { width:72rpx; line-height:72rpx; margin:56rpx auto 30rpx; color:var(--care-brand); border:3rpx solid; border-radius:50%; font-size:48rpx; }
.record { margin:var(--care-gutter, 20rpx); background:white; border-radius:20rpx; padding:0 28rpx; font-size:max(12px,26rpx); color:var(--care-text); overflow-wrap:anywhere; }
.top,.bottom,.subject,.buttons,.line { display:flex; gap:14rpx; align-items:center; }
.top,.bottom { justify-content:space-between; flex-wrap:wrap; }
.top { padding:21rpx 0; font-size:24rpx; color:var(--care-muted); border-bottom:1px solid var(--care-border); }
.status { color:var(--care-link); font-weight:600; font-size:26rpx; }
.muted { color:var(--care-muted); }
.subject { font-size:32rpx; font-weight:650; padding:23rpx 0 10rpx; }
.patient { font-weight:400; font-size:25rpx; padding:3rpx 12rpx; border-radius:6rpx; background:#f6f5f3; }
.line { align-items:baseline; padding:5rpx 0; line-height:1.5; }
.line text { flex:none; color:var(--care-muted); width:116rpx; }
.notice { padding:14rpx 18rpx; margin-top:14rpx; border-radius:9rpx; background:var(--care-tint); color:var(--care-link); }
.bottom { border-top:1px solid var(--care-border); margin-top:18rpx; padding:11rpx 0; min-height:44px; }
.total { font-size:24rpx; font-variant-numeric:tabular-nums; }
.amount { font-size:34rpx; color:var(--care-price); font-weight:650; margin-left:9rpx; }
.buttons { margin-left:auto; gap:4rpx; }
.action { display:inline-flex; align-items:center; justify-content:center; box-sizing:border-box; min-height:44px; min-width:44px; padding:0 20rpx; font-size:max(13px,26rpx); color:var(--care-link); position:relative; }
.primary::after { content:''; position:absolute; inset:5px 0; border:1px solid var(--care-accent, #ef792b); border-radius:var(--care-button-radius, 9rpx); }
.cancel { color:var(--care-muted); padding:0 12rpx; }
.pressed { opacity:.72; }
.blank.order-empty { display:flex; flex:1 0 auto; flex-direction:column; justify-content:center; align-items:center; padding:24px 16px; }
</style>
