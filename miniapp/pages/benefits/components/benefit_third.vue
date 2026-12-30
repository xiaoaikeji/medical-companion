<script setup>
defineProps({ tab: String, title: String, subtitle: String, detail: String, progressText: String, percent: Number })
</script>

<template>
  <view class="benefit" :class="{ member: tab === 'member' }">
    <view class="bc-between">
      <view class="title">{{ title }}</view>
      <text v-if="tab === 'member'" class="permanent">永久有效</text>
    </view>
    <view v-if="subtitle" class="subtitle">{{ subtitle }}</view>
    <template v-if="progressText">
      <view v-if="percent != null" class="track"><view class="fill" :style="{ width: percent + '%' }" /></view>
      <view class="progress-text">{{ progressText }}</view>
    </template>
    <view v-if="detail" class="detail">{{ detail }}</view>
  </view>
</template>

<style scoped>
.benefit { margin:20rpx var(--care-gutter); padding:32rpx; color:#164d4d; border-radius:24rpx; background:linear-gradient(110deg,#d4f5ee,#e9faf8); }
.title { font-size:24px; font-weight:650; min-width:0; overflow-wrap:anywhere; }
.member { background:linear-gradient(120deg,#105d5e,#117a76); color:white; }
.member .title { font-size:20px; }
.permanent { flex:none; background:#fff2d6; color:#80501d; font-weight:500; font-size:12px; border-radius:20px; padding:4px 10px; }
.subtitle, .detail { font-size:13px; margin-top:8px; line-height:1.6; }
.member .detail { color:#d8f7f5; }
.track { margin:28rpx 0 18rpx; border-radius:10px; height:6px; overflow:hidden; background:#ffffff40; }
.fill { background:#ffdc9d; height:100%; border-radius:10px; }
.progress-text { font-size:14px; font-weight:600; }
</style>
