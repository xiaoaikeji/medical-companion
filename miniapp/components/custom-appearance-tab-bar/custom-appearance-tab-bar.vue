<script setup>
import { appearanceClass, appearanceTabBar, secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { nativeTabs, userTabs } from '@/config/appearance.js'
import { configurationStatus } from '@/store/app-configuration.js'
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
const secondBar = computed(() => secondAppearance.value)
const thirdBar = computed(() => thirdAppearance.value && props.staffIndex < 0)
const barClass = computed(() => {
  if (thirdBar.value) return 'appearance-themed care-third'
  if (secondBar.value) return 'care-second'
  return appearanceClass.value
})
function activeTab(item){return props.staffIndex>=0 ? item.index===props.staffIndex : item.url===props.current}
let opening = false
// 普通页面用 ?tab=1 标记底栏进入。它们之间互相替换，页面栈里最多留一个。
function openOrdinary(item) {
  if (opening) return
  const method = nativeTabs.some(tab => tab.url === props.current) ? 'navigateTo' : 'redirectTo'
  opening = true
  uni[method]({
    url: item.url + '?tab=1',
    fail: () => uni.showToast({ title: '暂时无法打开', icon: 'none' }),
    complete: () => { opening = false },
  })
}
function open(item) {
  if(props.staffIndex>=0)return emit('select',item.index)
  // 配置更新后不接受已隐藏的入口或上一次渲染的旧目标。
  if (!previewBar && (configurationStatus.value !== 'ready' || !tabs.value.some(tab =>
    tab.icon === item.icon && tab.url === item.url && tab.link_type === item.link_type))) return
  if (item.link_type === 'page') {
    if (item.url !== props.current) openOrdinary(item)
    else if (item.icon === 'order') requestTabLogin(item.url)
    return
  }
  if (item.url !== props.current) return openPageLink(item)
  // #ifdef PEIZHEN_PREVIEW
  if (secondAppearance.value || thirdAppearance.value) return
  // #endif
  if ((!previewBar || appearanceClass.value) && item.url !== '/pages/index/index') requestTabLogin(item.url)
}

function icon(item) {
  const base = '/static/care/tabbar/'
  if (thirdBar.value) return base + 'c-' + item.icon + '.svg'
  const name = item.icon + (activeTab(item) ? '-active' : '')
  if (secondBar.value) return base + 'b-' + name + '.svg'
  return base + name + (item.icon === 'people' ? '.svg' : '.png')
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
.tab-selected { color: #557bc7; font-weight: 700; }
.appearance-c .tab-selected { color: #0b6f6a; }
.tab-icon { flex: none; width: 52rpx; height: 52rpx; transition: transform 100ms cubic-bezier(.2,.8,.2,1); }
.tab-pressed .tab-icon { transform: scale(.95); }
.tab-label { max-width: 100%; text-align: center; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.tab-bar:not(.appearance-themed), .tab-bar-space:not(.appearance-themed) { height: calc(58px + env(safe-area-inset-bottom)); }
.tab-bar:not(.appearance-themed) { border-color: #e2ebe5; }
.tab-bar:not(.appearance-themed) .tab-item { font-size: 11px; line-height: 15px; gap: 3px; color: #60766b; }
.tab-bar:not(.appearance-themed) .tab-selected { color: var(--care-brand, #155746); font-weight: 700; }
.tab-bar:not(.appearance-themed) .tab-icon { width: 24px; height: 24px; }

.tab-bar.care-second, .tab-bar-space.care-second { height:calc(96rpx + env(safe-area-inset-bottom)); min-height:calc(47px + env(safe-area-inset-bottom)); }
.tab-bar.care-second .tab-item { color:#726f6b; gap:2rpx; font-size:21rpx; line-height:26rpx; }
.tab-bar.care-second .tab-selected { color:var(--care-action, #bf4509); }
.tab-bar.care-second { border-color:var(--care-border, #f1ebe4); }
.tab-bar.care-second .tab-icon { width:max(20px,44rpx); height:max(20px,44rpx); }

.tab-bar.care-third, .tab-bar-space.care-third { height:calc(max(49px, 108rpx) + env(safe-area-inset-bottom)); }
.tab-bar.care-third { border-color:#edf1f2; }
.care-third .tab-item { color:#767e80; font-size:max(11px,23rpx); line-height:1.25; gap:5rpx; }
.care-third .tab-icon { width:max(18px,35rpx); height:max(18px,35rpx); filter:grayscale(1); }
.care-third .tab-selected { color:var(--care-link, #096a69); font-weight:700; }
.care-third .tab-selected .tab-icon { filter:none; }
@media (prefers-reduced-motion: reduce) {
  .tab-icon { transition: none; }
  .tab-pressed .tab-icon { transform: none; }
}
</style>
