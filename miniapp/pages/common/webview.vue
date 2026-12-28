<script setup>
import { ref, watch } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { configurationStatus, pageLinks } from '@/store/app-configuration.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { effectiveWebviewUrl } from '@/utils/page-link.js'

// #ifdef PEIZHEN_PREVIEW
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #endif

const id = ref('')
const openUrl = ref('')
const webviewFailed = ref(false)
const canGoBack = ref(false)

watch([configurationStatus, pageLinks, id], ([status, links, id]) => {
  const url = effectiveWebviewUrl({ status, links, id, openUrl: openUrl.value })
  if (url === openUrl.value) return
  webviewFailed.value = false
  openUrl.value = url
})

onLoad(options => {
  // 每次直达先发起读取，避免用其他页面缓存的配置提前打开网页。
  checkAppAccess()
  id.value = options.id ?? ''
  canGoBack.value = getCurrentPages().length > 1
})

async function retry() {
  await checkAppAccess()
  if (configurationStatus.value === 'ready') webviewFailed.value = false
}

function returnHome() {
  uni.reLaunch({ url: '/pages/index/index' })
}

function leaveWebpage() {
  if (canGoBack.value) uni.navigateBack({ fail: returnHome })
  else returnHome()
}
</script>

<template>
  <web-view v-if="openUrl && !webviewFailed" :src="openUrl" @error="webviewFailed = true" />
  <custom-service-paused v-else-if="configurationStatus === 'disabled'" />
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-else-if="secondAppearance || thirdAppearance" class="care-page" :class="thirdAppearance ? 'care-third' : 'care-second'">
    <custom-page-status v-if="configurationStatus === 'loading'" class="entry" :theme-class="thirdAppearance ? 'entry-third' : 'entry-second'" kind="loading" title="正在打开网页…" />
    <custom-page-status v-else-if="configurationStatus === 'error' || webviewFailed" class="entry" :theme-class="thirdAppearance ? 'entry-third' : 'entry-second'" kind="error"
      :title="webviewFailed ? '暂时无法加载网页' : '暂时无法打开网页'" description="请稍后重试。" primary="重试"
      :secondary="canGoBack ? '返回上一页' : '返回首页'" @primary="retry" @secondary="leaveWebpage" />
    <custom-page-status v-else class="entry" :theme-class="thirdAppearance ? 'entry-third' : 'entry-second'" kind="empty" title="网页暂不可用"
      description="链接可能已失效，请从原入口重试。" :primary="canGoBack ? '返回上一页' : '返回首页'" @primary="leaveWebpage" />
  </view>
  <!-- #endif -->
  <custom-page-status v-else-if="configurationStatus === 'loading'" kind="loading" title="正在打开网页…" />
  <custom-page-status v-else-if="configurationStatus === 'error' || webviewFailed"
    :title="webviewFailed ? '暂时无法加载网页' : '暂时无法打开网页'"
    description="请稍后重试。" primary="重试" :secondary="canGoBack ? '返回上一页' : '返回首页'"
    @primary="retry" @secondary="leaveWebpage" />
  <custom-page-status v-else title="网页暂不可用" description="链接可能已失效，请从原入口重试。"
    :primary="canGoBack ? '返回上一页' : '返回首页'" @primary="leaveWebpage" />
</template>
