<script setup>
import { pausedAppearanceClass } from '@/store/appearance.js'
</script>

<template>
  <custom-page-status kind="pause" :theme-class="pausedAppearanceClass" title="当前小程序已暂停服务"
    description="请稍后重新打开小程序查看服务状态。" />
</template>
