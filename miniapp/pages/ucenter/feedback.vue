<script setup>
import { ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { appearanceClass, customTabBar } from '@/store/appearance.js'
const fromTab = ref(false)
onLoad(options => { fromTab.value = options.tab === '1' })
</script>

<template>
  <view class="feedback-page" :class="[appearanceClass, { withTab: fromTab && customTabBar }]">
    <view class="feedback-header"><custom-page-header title="意见反馈" back /></view>
    <view class="feedback-form">
      <button open-type="feedback" type="primary">通过微信提交意见反馈</button>
    </view>
    <custom-appearance-tab-bar v-if="fromTab && customTabBar" current="/pages/ucenter/feedback" />
  </view>
</template>
<style scoped>
.feedback-page { min-height:100vh; background:#f3f3f5; }
.feedback-form { padding:40rpx; }
</style>
