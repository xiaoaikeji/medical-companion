<script setup>
// #ifdef PEIZHEN_PREVIEW
import { ref } from 'vue'
const broken = ref(false)
// #endif

// 只接收本次行程的展示字段。原单、收款、材料和所有操作留在路由页。
defineProps({ trip: Object, clock: String })
</script>

<template>
  <view class="overview">
    <view class="headline">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <image src="/static/care/c-clinic.svg" mode="aspectFit" class="clinic" aria-hidden="true" />
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <image src="/static/care/c-city.svg" mode="aspectFit" class="clinic" aria-hidden="true" />
      <!-- #endif -->
      <view class="state">{{ trip.title }}</view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="clock" class="clock"><view class="dial" aria-hidden="true" />剩余付款时间 {{ clock }}</view>
      <!-- #endif -->
      <view v-if="trip.note" class="hint">{{ trip.note }}</view>
    </view>
    <view class="ticket">
      <view class="project">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <image v-if="trip.photo && !broken" :src="trip.photo" mode="aspectFill" class="photo" aria-hidden="true" @error="broken = true" />
        <!-- #endif -->
        <view class="body">
          <view class="name">{{ trip.name }}</view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="person"><text v-if="trip.region">{{ trip.region }}</text><text v-if="trip.patient">服务对象　{{ trip.patient }}</text></view>
          <!-- #endif -->
        </view>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="cut" />
      <view class="line"><text>{{ trip.expected ? '期望时间' : '预约时间' }}</text><view>{{ trip.time || '待补时间' }}</view></view>
      <view class="line"><text>服务地点</text><view>{{ trip.location || '待确认地点' }}</view></view>
      <view v-if="trip.worker" class="line"><text>{{ trip.role }}</text><view>{{ trip.worker }}</view></view>
      <view v-if="trip.contact" class="line"><text>本单联系人</text><view>已填写 · 仅本单有效</view></view>
      <view v-if="trip.task" class="line"><text>办理事项</text><view>{{ trip.task }}<text v-if="trip.delivery"> · {{ trip.delivery }}</text></view></view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <template v-if="trip.time">
        <view class="cut" />
        <view class="line"><text>{{ trip.expected ? '期望时间' : '预约时间' }}</text><view>{{ trip.time }}</view></view>
      </template>
      <!-- #endif -->
    </view>
  </view>
</template>

<style scoped>
.overview { background:linear-gradient(180deg,#d2f6f2,transparent 390rpx); padding:0 24rpx; overflow-wrap:anywhere; }
.headline { position:relative; padding:36rpx 150rpx 34rpx 22rpx; min-height:148rpx; }
.clinic { position:absolute; width:168rpx; height:158rpx; bottom:-13rpx; right:8rpx; opacity:.77; }
.state { font-weight:650; font-size:max(21px,44rpx); line-height:1.35; }
.hint,.clock { color:#155f60; font-size:max(13px,26rpx); line-height:1.5; margin-top:10rpx; }
.clock { display:inline-flex; align-items:center; gap:10rpx; background:#ffffffc9; border-radius:40rpx; padding:5rpx 18rpx; font-variant-numeric:tabular-nums; }
.dial { position:relative; border:1px solid currentColor; border-radius:50%; width:13px; height:13px; flex:none; }
.dial::after { content:''; position:absolute; top:2px; left:5px; height:4px; width:3px; border-left:1px solid currentColor; border-bottom:1px solid currentColor; transform:skewY(25deg); }
.ticket { position:relative; background:#fff; border-radius:28rpx; padding:30rpx 32rpx 24rpx; overflow:hidden; }
.project { display:flex; align-items:center; gap:22rpx; }
.photo { flex:none; width:110rpx; height:110rpx; border-radius:20rpx; }
.body { min-width:0; }
.name { color:var(--care-text); font-weight:600; font-size:max(17px,34rpx); }
.person { display:flex; flex-wrap:wrap; column-gap:22rpx; margin-top:8rpx; color:var(--care-muted); font-size:max(13px,26rpx); }
.cut { border-top:2rpx dashed #dde6e9; position:relative; margin:26rpx -20rpx 12rpx; }
.cut::before,.cut::after { content:''; width:26rpx; height:26rpx; border-radius:50%; position:absolute; top:-14rpx; background:var(--care-background); }
.cut::before { left:-25rpx; }
.cut::after { right:-25rpx; }
.line { display:flex; align-items:baseline; justify-content:space-between; gap:20rpx; padding:10rpx 0; font-size:max(14px,28rpx); line-height:1.5; }
.line>text { color:var(--care-muted); flex:none; }
.line>view { text-align:right; min-width:0; white-space:pre-wrap; }
</style>
