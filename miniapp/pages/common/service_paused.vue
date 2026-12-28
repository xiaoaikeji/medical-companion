<script setup>
import { onShow } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'

onShow(() => uni.hideHomeButton())
// #ifdef PEIZHEN_PREVIEW
import { pausedAppearanceClass } from '@/store/appearance.js'
import { checkAppAccess } from '@/utils/app-access.js'
// #endif
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <!-- 暂停时当前外观已清空。沿用暂停前保存的主题，C 带有独立的 appearance-c。 -->
  <view v-if="pausedAppearanceClass && configurationStatus === 'disabled'" class="care-page"
    :class="pausedAppearanceClass === 'appearance-themed appearance-c' ? 'care-third' : 'care-second'">
    <custom-page-status class="entry" :theme-class="pausedAppearanceClass === 'appearance-themed appearance-c' ? 'entry-third' : 'entry-second'" kind="pause" title="当前小程序已暂停服务"
      description="服务恢复后可继续使用，请稍后重试。" primary="重试" @primary="checkAppAccess()" />
  </view>
  <template v-else>
  <!-- #endif -->
  <custom-service-paused v-if="configurationStatus === 'disabled'" />
  <!-- #ifdef PEIZHEN_PREVIEW -->
    <button class="resume" @tap="checkAppAccess()">重试</button>
  </template>
  <!-- #endif -->
</template>

<style scoped>
.resume { position:fixed; bottom:15vh; left:20%; width:60%; }
</style>
