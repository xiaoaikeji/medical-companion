<script setup>
import { appearanceClass, appearanceTabBar, thirdAppearance } from '@/store/appearance.js'
import { feedbackUrl, userTabs } from '@/config/appearance.js'
import { requestTabLogin } from '@/utils/guest-tab.js'
import { openPageLink } from '@/utils/page-link.js'

let previewBar = false
// #ifdef PEIZHEN_PREVIEW
previewBar = true
// #endif
const emit=defineEmits(['select'])
const props = defineProps({ staffIndex: { type:Number, default:-1 }, current: { type: String, required: true } })

import { computed } from 'vue'
const tabs=computed(()=>{
  // #ifdef PEIZHEN_PREVIEW
  if (props.staffIndex >= 0) return userTabs.map((tab, index) => ({
    ...tab, index,
    icon: ['work', 'inbox', 'order', 'profile'][index],
    label: ['工作台', '接单', '服务订单', '我的'][index],
  }))
  // #endif
  return appearanceTabBar.value
})
function activeTab(item){return props.staffIndex>=0 ? item.index===props.staffIndex : item.url===props.current}
function open(item) {
  if(props.staffIndex>=0)return emit('select',item.index)
  if (item.url === feedbackUrl) {
    if (item.url !== props.current) openPageLink({ ...item, url: item.url + '?tab=1' })
    return
  }
  if (item.url !== props.current) return openPageLink(item)
  if ((!previewBar || appearanceClass.value) && item.url !== '/pages/index/index') requestTabLogin(item.url)
}

function icon(item) {
  const active = activeTab(item)
  // #ifdef PEIZHEN_PREVIEW
  if (props.staffIndex >= 0 || !appearanceClass.value) return '/static/care/tabbar/' + item.icon + (active ? '-active' : '') + '.png'
  // #endif
  if (active && thirdAppearance.value) return '/static/tabbar/third/' + item.icon + '.png'
  return '/static/tabbar/' + item.icon + (active ? '-active' : '') + '.png'
}
</script>

<template>
  <view class="tab-bar-space" :class="appearanceClass" />
  <view class="tab-bar" :class="appearanceClass">
    <button v-for="item in tabs" :key="item.url" class="tab-item"
      :class="{ 'tab-selected': activeTab(item) }" :aria-label="item.label"
      :aria-current="activeTab(item) ? 'page' : undefined" hover-class="tab-pressed" @tap="open(item)">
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
/* #ifdef PEIZHEN_PREVIEW */
.tab-bar:not(.appearance-themed), .tab-bar-space:not(.appearance-themed) { height: calc(58px + env(safe-area-inset-bottom)); }
.tab-bar:not(.appearance-themed) { border-color: #e2ebe5; }
.tab-bar:not(.appearance-themed) .tab-item { font-size: 11px; line-height: 15px; gap: 3px; color: #60766b; }
.tab-bar:not(.appearance-themed) .tab-selected { color: #176b51; font-weight: 600; }
.tab-bar:not(.appearance-themed) .tab-icon { width: 24px; height: 24px; }

/* #endif */
</style>
