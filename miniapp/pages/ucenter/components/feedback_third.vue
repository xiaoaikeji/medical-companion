<script setup>
import { ref } from 'vue'
const iconFailed = ref(false)
</script>

<template>
  <view class="bc-card intro">
    <image v-if="!iconFailed" class="icon" src="/static/care/order-report.svg" mode="aspectFit"
      aria-hidden="true" @error="iconFailed = true" />
    <view class="bc-grow">
      <view class="bc-head">小程序使用反馈</view>
      <view class="hint">遇到页面异常、操作不便，或有改进建议，可通过微信反馈。</view>
    </view>
  </view>
  <view class="bc-card guide">
    <view class="bc-title">与某次服务有关？</view>
    <view class="hint">进入「订单」，打开对应订单详情。</view>
    <view class="bc-row"><text>订单投诉</text><text class="hint">反映履约问题，跟进处理进度</text></view>
    <view class="bc-row"><text>服务反馈</text><text class="hint">查看已授权的服务记录</text></view>
    <view class="bc-row"><text>服务评价</text><text class="hint">服务完成后评价本次体验</text></view>
  </view>
</template>

<style scoped>
.intro { display:flex; gap:20rpx; background:linear-gradient(115deg,#d8f5f1,#edf9f8); color:#095f5a; }
.icon { width:26px; height:26px; flex:none; }
.hint { font-size:13px; color:var(--care-muted); line-height:1.65; margin-top:6px; }
.intro .hint { color:#3c6361; }
.guide .bc-title { margin-bottom:4px; }
.guide .bc-row { align-items:baseline; padding:14px 0; }
.bc-row .hint { text-align:right; margin:0; max-width:66%; }
</style>
