<script setup>
import { ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { appearanceClass, customTabBar } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import FeedbackThird from './components/feedback_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #endif
const fromTab = ref(false)
onLoad(options => { fromTab.value = options.tab === '1' })
</script>

<template>
  <view class="feedback-page" :class="[appearanceClass, { withTab: fromTab && customTabBar }]">
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="secondAppearance || thirdAppearance" class="care-page opinions"
      :class="thirdAppearance ? 'care-third' : 'care-second'">
      <view class="care-header"><custom-page-header title="意见反馈" back /></view>
      <feedback-third v-if="thirdAppearance" />
      <template v-else>
        <view class="lead">
          <image src="/static/care/order-report.svg" aria-hidden="true" />
          <view class="bc-grow">
            <view class="lead-title">小程序使用反馈</view>
            <view class="hint">遇到页面异常、操作不便，或有改进建议，可通过微信反馈。</view>
          </view>
        </view>
        <view class="guide">
          <view class="guide-title">与某次服务有关？</view>
          <view class="hint">进入「订单」，打开对应订单详情。</view>
          <view class="line"><text>订单投诉</text><text>反映履约问题，跟进处理进度</text></view>
          <view class="line"><text>服务反馈</text><text>查看本次已授权的服务记录</text></view>
          <view class="line"><text>服务评价</text><text>服务完成后评价本次体验</text></view>
        </view>
      </template>
      <view class="bc-bar send">
        <view class="hint">请勿填写证件号码、病历等敏感信息</view>
        <button class="bc-primary" open-type="feedback">通过微信反馈</button>
      </view>
    </view>
    <template v-else>
    <!-- #endif -->
    <view class="feedback-header"><custom-page-header title="意见反馈" back /></view>
    <view class="feedback-form">
      <button open-type="feedback" type="primary">通过微信提交意见反馈</button>
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    </template>
    <!-- #endif -->
    <custom-appearance-tab-bar v-if="fromTab && customTabBar" current="/pages/ucenter/feedback" />
  </view>
</template>
<style scoped>
.feedback-page { min-height:100vh; background:#f3f3f5; }
.feedback-form { padding:40rpx; }
/* 本页根节点不是 .care-page，三套外观各给对应的主按钮回退色。 */
.feedback-form button { background:var(--care-cta, linear-gradient(180deg,#217a5e,#104d40)); box-shadow:var(--care-cta-shadow, none); color:#fff; }
.appearance-themed .feedback-form button { background:var(--care-cta, linear-gradient(180deg,#c94d0c,#b54108)); }
.appearance-themed.appearance-c .feedback-form button { background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); }
.feedback-form button.button-hover { opacity:.82; }
/* #ifdef PEIZHEN_PREVIEW */
.opinions { box-sizing:border-box; padding-bottom:calc(118px + env(safe-area-inset-bottom)); line-height:1.55; font-size:14px; }
.lead { display:flex; gap:20rpx; padding:38rpx 32rpx; background:linear-gradient(115deg,#ffeed7,#fff9f1); }
.lead image { flex:none; width:25px; height:25px; margin-top:2px; }
.lead-title { font-size:18px; font-weight:650; }
.hint { font-size:13px; color:var(--care-muted); margin-top:5px; }
.lead .hint { color:#765039; }
.guide { background:white; padding:32rpx 32rpx 0; }
.guide-title { font-size:16px; font-weight:600; }
.guide .hint { margin-bottom:24rpx; }
.line { display:flex; align-items:baseline; justify-content:space-between; gap:16rpx; padding:14px 0; border-top:1px solid var(--care-border); }
.line text:first-child { flex:none; font-weight:500; }
.line text:last-child { color:var(--care-muted); text-align:right; font-size:13px; }
.send { display:block; text-align:center; box-shadow:none; }
.send .hint { font-size:12px; margin:0 0 8px; }
.send button::after { border:0; }
.care-third .send { border-top:0; }
.care-third .send button { width:100%; }
.withTab .care-third { padding-bottom:calc(175px + env(safe-area-inset-bottom)); }
.withTab .care-third .send { bottom:calc(58px + env(safe-area-inset-bottom)); padding-bottom:8px; }
/* #endif */
</style>
