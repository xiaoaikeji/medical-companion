<script setup>
import { appearanceClass, appearanceTabBar, secondAppearance, thirdAppearance } from '@/store/appearance.js'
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
const secondBar = computed(() => secondAppearance.value && (previewBar || props.current === '/pages/index/index'))
const barClass = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (thirdAppearance.value && props.staffIndex < 0) return 'appearance-themed care-third'
  // #endif
  if (secondBar.value) return 'care-second'
  return appearanceClass.value
})
function activeTab(item){return props.staffIndex>=0 ? item.index===props.staffIndex : item.url===props.current}
function open(item) {
  if(props.staffIndex>=0)return emit('select',item.index)
  if (item.url === feedbackUrl) {
    if (item.url !== props.current) openPageLink({ ...item, url: item.url + '?tab=1' })
    return
  }
  if (item.url !== props.current) return openPageLink(item)
  // #ifdef PEIZHEN_PREVIEW
  if (secondAppearance.value || thirdAppearance.value) return
  // #endif
  if ((!previewBar || appearanceClass.value) && item.url !== '/pages/index/index') requestTabLogin(item.url)
}

function icon(item) {
  const active = activeTab(item)
  // #ifdef PEIZHEN_PREVIEW
  if (thirdAppearance.value && props.staffIndex < 0) return '/static/care/tabbar/c-' + item.icon + '.svg'
  // #endif
  if (secondBar.value && item.icon !== 'feedback')
    return '/static/care/tabbar/b-' + item.icon + (active ? '-active' : '') + '.svg'
  if ((props.staffIndex >= 0 || !appearanceClass.value) && item.icon !== 'feedback') return '/static/care/tabbar/' + item.icon + (active ? '-active' : '') + '.png'
  if (active && thirdAppearance.value) return '/static/tabbar/third/' + item.icon + '.png'
  return '/static/tabbar/' + item.icon + (active ? '-active' : '') + '.png'
}
</script>

<template>
  <view class="tab-bar-space" :class="barClass" />
  <view class="tab-bar" :class="barClass">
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
.tab-bar:not(.appearance-themed), .tab-bar-space:not(.appearance-themed) { height: calc(58px + env(safe-area-inset-bottom)); }
.tab-bar:not(.appearance-themed) { border-color: #e2ebe5; }
.tab-bar:not(.appearance-themed) .tab-item { font-size: 11px; line-height: 15px; gap: 3px; color: #60766b; }
.tab-bar:not(.appearance-themed) .tab-selected { color: #176b51; font-weight: 600; }
.tab-bar:not(.appearance-themed) .tab-icon { width: 24px; height: 24px; }

.tab-bar.care-second, .tab-bar-space.care-second { height:calc(96rpx + env(safe-area-inset-bottom)); min-height:calc(47px + env(safe-area-inset-bottom)); }
.tab-bar.care-second .tab-item { color:#333; gap:2rpx; font-size:21rpx; line-height:26rpx; }
.tab-bar.care-second .tab-selected { color:var(--care-brand); }
.tab-bar.care-second .tab-icon { width:max(20px,44rpx); height:max(20px,44rpx); }
.tab-bar.care-second .tab-pressed { background:#fff5ec; }

/* #ifdef PEIZHEN_PREVIEW */
.tab-bar.care-third, .tab-bar-space.care-third { height:calc(max(49px, 108rpx) + env(safe-area-inset-bottom)); }
.tab-bar.care-third { border-color:#edf1f2; }
.care-third .tab-item { color:#767e80; font-size:max(11px,23rpx); line-height:1.25; gap:5rpx; }
.care-third .tab-icon { width:max(18px,35rpx); height:max(18px,35rpx); filter:grayscale(1); }
.care-third .tab-selected { color:#269e9f; font-weight:600; }
.care-third .tab-selected .tab-icon { filter:none; }
.care-third .tab-pressed { background:#eefafa; }
/* #endif */
</style>
