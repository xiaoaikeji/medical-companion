<script setup>
defineProps({ guest: Boolean, disabledAccount: Boolean, rows: Array, state: String, filter: String, now: Number, message: String, hint: String, retryable: Boolean })
const emit = defineEmits(['login', 'more', 'retry', 'visit'])
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="!guest && (state === 'loading' || state === 'idle')" class="loading" role="status">正在加载订单…</view>
  <view v-else-if="guest || state === 'error' || !rows.length" class="blank">
    <view class="scene" aria-hidden="true">
      <image class="sky" src="/static/care/c-clinic.svg" />
      <image class="guide" src="/static/care/guide.png" mode="aspectFit" />
    </view>
    <template v-if="guest">
      <view class="heading">{{ disabledAccount ? '账号已停用' : '暂未登录' }}</view>
      <button class="start login" hover-class="pressed" @tap="emit('login')">{{ disabledAccount ? '查看提示' : '立即登录' }}</button>
    </template>
    <template v-else-if="state === 'error'">
      <view class="heading">订单加载失败</view>
      <view class="hint">已保留当前筛选</view>
      <button class="start retry" hover-class="pressed" @tap="emit('retry')">重新加载</button>
    </template>
    <template v-else>
      <view class="heading">{{ filter === '全部' ? '暂无订单' : '暂无' + filter + '订单' }}</view>
      <view v-if="filter === '全部'" class="hint">预约后可在这里查看进度</view>
      <button class="start more" hover-class="pressed" @tap="emit('more')">{{ filter === '全部' ? '去预约' : '查看全部订单' }}</button>
    </template>
  </view>
  <view v-else class="records">
    <view v-for="o in rows" :key="o.no" class="record" hover-class="pressed" :hover-stay-time="60" @tap="emit('visit',o)">
      <view class="id-row">
        <text>订单号 {{ o.no }}</text>
        <text class="status" :class="{ quiet: o.status === '已取消' || o.status === '已完成', due: o.canPay }">{{ o.status }}</text>
      </view>
      <view class="subject">
        <image v-if="o.photo" class="photo" mode="aspectFill" :src="o.photo" aria-hidden="true" />
        <view class="details">
          <view class="name">{{ o.name }}<text v-if="o.patient" class="patient">{{ o.patient }}</text></view>
          <view class="when">{{ o.coordinating ? '期望 ' : '' }}{{ o.time || '待补时间' }}</view>
          <view>{{ o.location || '地点待核实' }}</view>
          <view>{{ o.arrangement || '人员待安排' }}</view>
        </view>
      </view>
      <view v-if="o.coordinating" class="note">暂不收费，不占用时段和权益</view>
      <view v-if="o.progress" class="note">{{ o.progress }}</view>
      <view class="bottom">
        <view class="price">
          <text>{{ o.coordinating ? '预估应付' : o.payment || '订单金额' }}</text>
          <text v-if="o.amountLabel === '待核实'"> · 金额待核实</text>
          <text v-else class="amount">{{ o.amountLabel }}<text class="unit">元</text></text>
        </view>
        <view class="actions">
          <view v-if="o.coordinating || (o.canPay && o.payment !== '核实中')" class="cancel"
            aria-role="button" hover-stop-propagation hover-class="pressed" @tap.stop="emit('visit',o,'cancel')">{{ o.coordinating ? '撤回' : '取消' }}</view>
          <view v-if="o.canPay" class="action pay" aria-role="button" hover-stop-propagation hover-class="pressed"
            @tap.stop="emit('visit',o,'pay')"><text>{{ o.payment === '核实中' || o.deadline <= now ? '查原单' : '去支付' }}</text></view>
          <view v-else class="action open" aria-role="button"><text>{{ o.next }}</text></view>
        </view>
      </view>
    </view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-if="state === 'loading' || state === 'idle'" class="loading" role="status">正在加载订单…</view>
  <custom-page-status v-else-if="state === 'ready' && !rows.length" class="care-empty-panel" fill theme-class="care-state" art="calendar" kind="empty"
    :title="'暂无' + (filter || '') + '订单'" />
  <view v-else-if="state !== 'ready'" class="blank order-empty">
    <view class="scene" aria-hidden="true">
      <image class="sky" src="/static/care/c-clinic.svg" />
      <image class="guide" src="/static/care/guide.png" mode="aspectFit" />
    </view>
    <view class="heading">{{ message || '订单加载失败' }}</view>
    <view v-if="hint" class="hint">{{ hint }}</view>
    <button v-if="retryable && state === 'error'" class="start retry" hover-class="pressed" @tap="emit('retry')">重新加载</button>
  </view>
  <view v-else class="records">
    <view v-for="o in rows" :key="o.no" class="record" hover-class="pressed" :hover-stay-time="60" @tap="emit('visit', o)">
      <view class="id-row">
        <text>订单号 {{ o.no }}</text>
        <text class="status" :class="{ quiet: o.doneTone, due: o.dueTone }">{{ o.status }}</text>
      </view>
      <view class="subject">
        <view class="details">
          <view class="name">{{ o.name }}</view>
          <view class="when">{{ o.timeTitle }} {{ o.scheduledLabel }}</view>
          <view>下单时间 {{ o.createdLabel }}</view>
          <view>支付状态 {{ o.paymentLabel }}</view>
          <view>退款状态 {{ o.refundLabel }}</view>
        </view>
      </view>
      <view class="bottom">
        <view class="price">
          <text v-if="o.hasAmount" class="amount">{{ o.amountLabel }}<text class="unit">元</text></text>
          <text v-else>金额{{ o.amountLabel }}</text>
        </view>
        <view class="actions">
          <view class="action open" aria-role="button"><text>查看详情</text></view>
        </view>
      </view>
    </view>
  </view>
  <!-- #endif -->
</template>

<style scoped>
.blank { text-align:center; padding: min(238rpx, 15vh) 24rpx 40rpx; color:#262c32; }
.scene { margin:0 auto 63rpx; width:320rpx; height:300rpx; position:relative; }
.sky,.guide { position:absolute; }
.sky { inset:0; width:100%; height:100%; }
.guide { height:278rpx; width:232rpx; top:20rpx; left:53rpx; }
.scene::after { content:''; position:absolute; bottom:-2rpx; left:0; width:100%; height:86rpx; background:linear-gradient(transparent,#f4f5f9 96%); }
.heading { font-size:46rpx; font-weight:500; line-height:1.45; }
.hint,.loading { font-size:max(13px,28rpx); color:#63686e; line-height:1.6; margin-top:8rpx; }
.loading { padding:25vh 0; text-align:center; }
.start { margin:36rpx auto 0; padding:0; width:294rpx; border-radius:var(--care-button-radius, 999px); font-size:max(16px,35rpx); line-height:max(44px,96rpx); color:white; background:var(--care-cta, #087772); box-shadow:var(--care-cta-shadow, none); }
.hint + .start { margin-top:42rpx; }
.start::after { border:0; }
.pressed { opacity:.76; }
.records { margin:0 24rpx; }
/* #ifndef PEIZHEN_PREVIEW */
.records { padding-top:22rpx; }
/* #endif */
.record { background:white; padding:0 26rpx 8rpx; margin-bottom:24rpx; border-radius:16rpx; color:#60676d; font-size:max(13px,26rpx); overflow-wrap:anywhere; font-variant-numeric:tabular-nums; box-shadow:0 5rpx 20rpx #293a4208; }
.record:first-child { border-radius:0 0 16rpx 16rpx; }
.id-row,.subject,.bottom,.actions,.action,.cancel { display:flex; align-items:center; }
.id-row,.bottom { justify-content:space-between; flex-wrap:wrap; gap:8rpx; }
.id-row { font-size:max(11px,24rpx); color:#727980; padding:23rpx 0 18rpx; }
.status { color:var(--care-link, #096a69); font-weight:600; font-size:max(13px,27rpx); }
.quiet { color:#70777e; font-weight:400; }
.due { color:#ce5b1c; }
.subject { align-items:flex-start; gap:22rpx; line-height:1.55; padding-bottom:18rpx; }
.photo { width:170rpx; height:170rpx; flex:none; border-radius:19rpx; background:#edf7f7; }
.details { flex:1; min-width:0; }
.name { font-size:max(16px,32rpx); color:#252a31; font-weight:600; margin-bottom:4rpx; }
.patient { font-size:max(12px,25rpx); margin-left:16rpx; color:#61686e; font-weight:400; white-space:nowrap; }
.when { color:#42494e; }
.note { color:var(--care-link, #096a69); margin:0 0 16rpx; }
.bottom { border-top:1px solid #f0f1f3; padding-top:7rpx; }
.price { font-size:max(12px,25rpx); }
.amount { margin-left:10rpx; color:var(--care-price, #bf4e1c); font-size:max(18px,38rpx); font-weight:600; }
.unit { font-size:25rpx; font-weight:400; margin-left:3rpx; }
.actions { margin-left:auto; gap:8rpx; }
.action,.cancel { min-height:44px; justify-content:center; }
.cancel { min-width:44px; }
.action text { min-width:146rpx; box-sizing:border-box; padding:0 24rpx; line-height:max(32px,64rpx); border-radius:var(--care-button-radius, 999px); text-align:center; background:var(--care-cta, #087772); box-shadow:var(--care-cta-shadow, none); color:white; font-weight:500; }
@media(max-width:340px) {
  .record { padding-left:20rpx; padding-right:20rpx; }
  .subject { gap:16rpx; }
  .photo { width:146rpx; height:146rpx; }
}
.blank.order-empty { display:flex; flex:1 0 auto; flex-direction:column; justify-content:center; align-items:center; padding:24px 16px; }
</style>
