<script setup>
import { pausedAppearanceClass } from '@/store/appearance.js'
</script>

<template>
  <view class="care-page care-empty-screen care-safe-end"
    :class="{ 'care-second': pausedAppearanceClass === 'appearance-themed', 'care-third': pausedAppearanceClass === 'appearance-themed appearance-c' }">
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" kind="pause" art="pause"
      title="服务已暂停" description="请稍后重新打开小程序" />
  </view>
</template>
