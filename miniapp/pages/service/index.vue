<script setup>
import { watch } from 'vue'
import { onShow, onPullDownRefresh } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { preview, startPreview, refreshCatalog, serviceCategory, sheet } from '@/store/catalog.js'
import { handleTabShow } from '@/utils/guest-tab.js'

const url = '/pages/service/index'
watch([configurationStatus, preview], startPreview, { immediate: true })
onShow(() => handleTabShow(url))
onPullDownRefresh(async () => {
  try { if (!sheet.value) await refreshCatalog() } finally { uni.stopPullDownRefresh() }
})
</script>

<template>
  <page-meta :page-style="sheet ? 'overflow:hidden' : ''" />
  <view v-if="preview" class="care-page">
    <view class="care-header"><custom-page-header title="服务" inverse /></view>
    <view class="region"><view class="place"><custom-region /></view><text>请选择服务项目</text></view>
    <custom-catalog :category="serviceCategory" @select="serviceCategory = $event" />
    <custom-appearance-tab-bar :current="url" />
    <custom-region panel />
  </view>
</template>

<style scoped>
.region { background:linear-gradient(135deg,#123d30,#1a5a47 55%,#2e8b6e); border-radius:0 0 20px 20px; color:#deeae3; padding:2px 16px; display:flex; justify-content:space-between; align-items:center; font-size:11px; }
.place { max-width:55%; }
</style>
