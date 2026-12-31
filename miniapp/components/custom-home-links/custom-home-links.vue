<script setup>
import { computed } from 'vue'
import { configurationStatus } from '@/store/app-configuration.js'
import { appearanceTabBar, secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { peopleUrl } from '@/config/appearance.js'

const props = defineProps({ hasDirectory: Boolean })
const hidden = key => !appearanceTabBar.value.some(tab => tab.icon === key)
// 首页已有「全部服务」或「服务价格」时沿用原入口。订单始终可以从个人中心进入。
const links = computed(() => {
  if (configurationStatus.value !== 'ready') return []
  const rows = []
  if (!props.hasDirectory && hidden('service')) rows.push({ name: '全部服务', url: '/pages/service/index' })
  if (hidden('people')) rows.push({ name: '找陪诊师', url: peopleUrl })
  if (hidden('profile')) rows.push({ name: '个人中心', url: '/pages/ucenter/index', tab: true })
  return rows
})
</script>

<template>
  <view v-if="links.length" class="home-paths" :class="{ second: secondAppearance, third: thirdAppearance }">
    <navigator v-for="item in links" :key="item.url" class="path" :url="item.url"
      :open-type="item.tab ? 'switchTab' : 'navigate'">{{ item.name }} ›</navigator>
  </view>
</template>

<style scoped>
.home-paths { display: flex; justify-content: flex-end; color: #176b51; padding: 0 20rpx; flex-wrap: wrap; }
.path { padding: 16rpx 12rpx; font-size: 26rpx; font-weight: 500; }
.second { color: #a64a14; }
.third { color: #0e736e; }
</style>
