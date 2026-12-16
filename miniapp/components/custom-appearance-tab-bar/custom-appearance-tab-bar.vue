<script setup>
import { appearanceClass, appearanceTabBar, thirdAppearance } from '@/store/appearance.js'
import { feedbackUrl } from '@/config/appearance.js'
import { requestTabLogin } from '@/utils/guest-tab.js'
import { openPageLink } from '@/utils/page-link.js'

const props = defineProps({ current: { type: String, required: true } })

function open(item) {
  if (item.url === feedbackUrl) {
    if (item.url !== props.current) openPageLink({ ...item, url: item.url + '?tab=1' })
    return
  }
  if (item.url !== props.current) return openPageLink(item)
  if (item.url !== '/pages/index/index') requestTabLogin(item.url)
}

function icon(item) {
  const active = item.url === props.current
  if (active && thirdAppearance.value) return '/static/tabbar/third/' + item.icon + '.png'
  return '/static/tabbar/' + item.icon + (active ? '-active' : '') + '.png'
}
</script>

<template>
  <view class="tab-bar-space" />
  <view class="tab-bar" :class="appearanceClass">
    <button v-for="item in appearanceTabBar" :key="item.url" class="tab-item"
      :class="{ 'tab-selected': item.url === current }" :aria-label="item.label"
      :aria-current="item.url === current ? 'page' : undefined" hover-class="tab-pressed" @tap="open(item)">
      <image class="tab-icon" mode="aspectFit" aria-hidden="true"
        :src="icon(item)" />
      <text class="tab-label">{{ item.label }}</text>
    </button>
  </view>
</template>

<style scoped>
.tab-bar, .tab-bar-space { height: 104rpx; height: calc(104rpx + env(safe-area-inset-bottom)); }
.tab-bar {
  position: fixed;
  z-index: 5;
  right: 0;
  bottom: 0;
  left: 0;
  box-sizing: border-box;
  display: flex;
  padding-bottom: env(safe-area-inset-bottom);
  border-top: 1rpx solid #f6f6f6;
  background: #fff;
}
.tab-bar-space { flex: none; }
.tab-item {
  flex: 1 1 0;
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 6rpx;
  padding: 0 4rpx;
  margin: 0;
  border-radius: 0;
  background: transparent;
  color: #797979;
  font-size: 18rpx;
  line-height: 24rpx;
}
.tab-item::after { border: 0; }
.tab-selected { color: #557bc7; }
.appearance-c .tab-selected { color: var(--appearance-accent, #786438); }
.appearance-c .tab-pressed { background: #f7f3e9; }
.tab-pressed { background: #f6f8fb; }
.tab-icon { width: 52rpx; height: 52rpx; }
.tab-label { max-width: 100%; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
</style>
