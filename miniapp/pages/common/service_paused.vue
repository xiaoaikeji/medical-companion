<script setup>
import { onShow } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
// #ifdef PEIZHEN_PREVIEW
import { pausedAppearanceClass } from '@/store/appearance.js'
import { checkAppAccess } from '@/utils/app-access.js'
// #endif

onShow(() => uni.hideHomeButton())
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <!-- 仅离线预览保留恢复演示的操作。暂停后使用清空配置前保存的外观。 -->
  <view class="care-page care-empty-screen care-safe-end"
    :class="{ 'care-second': pausedAppearanceClass === 'appearance-themed', 'care-third': pausedAppearanceClass === 'appearance-themed appearance-c' }">
    <custom-page-status v-if="configurationStatus === 'disabled'" fill class="care-empty-panel" theme-class="care-state"
      kind="pause" art="pause" title="服务已暂停" primary="重试" @primary="checkAppAccess()" />
    <custom-page-status v-else fill class="care-empty-panel" theme-class="care-state" kind="loading" title="正在检查服务状态…" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <custom-service-paused v-if="configurationStatus === 'disabled'" />
  <!-- #endif -->
</template>
