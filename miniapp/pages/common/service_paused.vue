<script setup>
import { onShow } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'

onShow(() => uni.hideHomeButton())
// #ifdef PEIZHEN_PREVIEW
import { checkAppAccess } from '@/utils/app-access.js'
// #endif
</script>

<template>
  <custom-service-paused v-if="configurationStatus === 'disabled'" />
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <button class="resume" @tap="checkAppAccess()">重试</button>
  <!-- #endif -->
</template>

<style scoped>
.resume { position:fixed; bottom:15vh; left:20%; width:60%; }
</style>
