<script setup>
import { computed, watch } from 'vue'
import { onPullDownRefresh, onShow } from '@dcloudio/uni-app'
import { appearanceClass, customAppearance, customTabBar, thirdAppearance } from '@/store/appearance.js'
import { appName, configurationStatus, organizationProfile as organization, pageLinks } from '@/store/app-configuration.js'
import { handleTabShow } from '@/utils/guest-tab.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { callOrganization } from '@/utils/call-organization.js'
import { locationPoint, openLocation } from '@/utils/location.js'

// #ifdef PEIZHEN_PREVIEW
import { ref } from 'vue'
import HomeSecond from './components/home_second.vue'
import { money } from '@/utils/format.js'
import HomeFirst from './components/home_first.vue'
import { firstAppearance, secondAppearance } from '@/store/appearance.js'
import {
  preview, startPreview, refreshCatalog, sheet, homeData, pending, openService, serviceCategory, serviceFocus, chooseScenario,
} from '@/store/catalog.js'
import { market, go, people, lab, user, requireUser } from '@/store/local.js'
import { openOrders } from '@/store/orders.js'
import { scenarios } from '@/mock/catalog.js'

const showSecond = computed(() => preview.value && secondAppearance.value)
const secondCategory = ref('')
const packages = computed(() => {
  if (!homeData.value.packages) return []
  return market.plans.filter(plan => plan.enabled && homeData.value.packages.some(p => p.name === plan.name))
    .map(p => {
      const count = p.groups.reduce((sum, group) => sum + group.total, 0)
      return { name: p.name, photo: p.photo, price: money(p.price), count,
        hint: count > 1 ? '约¥' + (p.price / 100 / count).toFixed(2) + '/次' : p.tag }
    }).sort((a,b) => Number(a.count === 1) - Number(b.count === 1))
})
const showFirst = computed(() => preview.value && firstAppearance.value)
watch(configurationStatus, startPreview, { immediate: true })
const category = ref('accompany')
const application = computed(() => user.value?.application)
const showRecruitment = computed(() => {
  const app = application.value
  return app ? !app.deleted && !app.disabled && (!app.bound || app.status !== '已通过') : lab.open
})

function openPlan(name) {
  const plan = market.plans.find(item => item.name === name)
  go('benefits/cards', { plan: plan?.id })
}

function shortcut(item) {
  if (item.icon === 'advisor') return go('people/index')
  if (item.icon === 'family' && (showSecond.value || !item.category)) return go('people/shared')
  if (!item.category) return pending(item.name)
  serviceFocus.value = showSecond.value ? { title: item.name, project: item.project || '' } : null
  serviceCategory.value = item.category
  uni.switchTab({ url: '/pages/service/index' })
}
// #endif

const home = '/pages/index/index'
const profile = '/pages/ucenter/index'
const banners = computed(() => pageLinks.value.home_banner.filter(item => item.image_url &&
  (item.link_type !== 'location' || locationPoint(organization.value))))
const showAbout = computed(() => ['company_name', 'address', 'introduction', 'image_url', 'time_range', 'mobile']
  .some(key => organization.value[key]))
const title = computed(() => organization.value.company_name || appName.value)
onShow(() => handleTabShow(home))
onPullDownRefresh(async () => {
  // #ifdef PEIZHEN_PREVIEW
  if (showFirst.value || showSecond.value) {
    try { if (!sheet.value) await refreshCatalog() } finally { uni.stopPullDownRefresh() }
    return
  }
  // #endif
  try { await checkAppAccess() } finally { uni.stopPullDownRefresh() }
})
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="(showFirst || showSecond) && sheet ? 'overflow:hidden' : ''" />
  <home-first v-if="showFirst" :app-name="appName" :home-data="homeData" :people="people"
    :category="category" :show-recruitment="showRecruitment" :applied="!!application" :scenarios="scenarios"
    @select="category = $event" @service="openService" @retry="refreshCatalog" @orders="openOrders('全部')"
    @shortcut="shortcut" @plans="go('benefits/cards')" @plan="openPlan"
    @gift="requireUser() && go('benefits/cards', { tab: 'gift' })"
    @people="go('people/index')" @person="go('people/profile', { id: $event })"
    @shared="go('people/shared')" @join="requireUser() && go('join/index')"
    @pending="pending" @scenario="chooseScenario" />
  <home-second v-else-if="showSecond" class="second-home" :app-name="appName" :banner="homeData.banner" :packages="packages"
    :category="secondCategory" :scenarios="scenarios" :show-recruitment="showRecruitment" :applied="!!application"
    @select="secondCategory = $event" @service="openService" @retry="refreshCatalog" @orders="openOrders('全部')"
    @shortcut="shortcut" @plans="go('benefits/cards')" @plan="openPlan"
    @gift="requireUser() && go('benefits/cards', { tab: 'gift' })" @shared="go('people/shared')"
    @join="requireUser() && go('join/index')" @scenario="chooseScenario" />
  <template v-else>
  <!-- #endif -->
  <view class="home" :class="[appearanceClass, { grid: customAppearance && !thirdAppearance }]">
    <custom-page-header title="首页" />
    <view class="inner">
      <view v-if="configurationStatus === 'error'" class="notice" role="status">
        <text>暂时无法读取应用配置</text>
        <button class="retry" @tap="checkAppAccess()">重新加载</button>
      </view>
      <swiper v-if="banners.length" class="banner" :indicator-dots="banners.length > 1"
        :autoplay="banners.length > 1" :circular="banners.length > 1">
        <swiper-item v-for="banner in banners" :key="banner.id">
          <custom-page-link :link="banner">
            <image class="cover" :src="banner.image_url" mode="aspectFill" :aria-label="banner.name" />
          </custom-page-link>
        </swiper-item>
      </swiper>
      <view v-else class="banner welcome">
        <text class="caption">欢迎使用</text>
        <text class="title">{{ title }}</text>
        <text v-if="organization.time_range" class="hours">{{ organization.time_range }}</text>
      </view>
      <view v-if="organization.announcement" class="notice">
        <text class="subtitle">公告</text>
        <text class="copy">{{ organization.announcement }}</text>
      </view>
      <view class="heading">常用服务</view>
      <view class="actions">
        <navigator v-if="showAbout" url="/pages/ucenter/organization" class="action">
          <text class="symbol">i</text>关于我们
        </navigator>
        <custom-consultation><view class="action"><text class="symbol">…</text>在线客服</view></custom-consultation>
        <view v-if="organization.show_phone_on_homepage && organization.mobile" class="action"
          aria-role="button" @tap="callOrganization(organization.mobile)"><text class="symbol">☎</text>联系电话</view>
        <view v-if="locationPoint(organization)" class="action" aria-role="button" @tap="openLocation()">
          <text class="symbol">↗</text>地图导航
        </view>
        <navigator url="/pages/ucenter/feedback" class="action"><text class="symbol">✎</text>意见反馈</navigator>
        <navigator open-type="switchTab" :url="profile" class="action"><text class="symbol">◎</text>个人中心</navigator>
      </view>
    </view>
    <custom-appearance-tab-bar v-if="customTabBar" :current="home" />
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  </template>
  <!-- #endif -->
</template>

<style scoped>
.home { --ink: #168e87; background: #f4f6f7; color: #222b35; min-height: 100vh; font-size: 32rpx; }
.home.appearance-themed { --ink: var(--appearance-action); background: var(--appearance-surface); }
.inner { padding: 32rpx 32rpx 58rpx; }
.banner { height: 302rpx; border-radius: 20rpx; overflow: hidden; }
.cover { display: block; width: 100%; height: 100%; }
.welcome { display: flex; flex-direction: column; justify-content: center; gap: 18rpx; color: white; background: var(--ink); padding: 0 40rpx; }
.caption, .hours { font-size: 29rpx; }
.title { font-size: 48rpx; font-weight: 600; display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; overflow-wrap: anywhere; }
.heading { font-size: 38rpx; font-weight: 600; color: var(--ink); margin: 52rpx 0 26rpx; }
.actions { display: grid; gap: 22rpx; }
.action, .notice { border-radius: 22rpx; background: #fff; padding: 30rpx; }
.notice { margin: 20rpx 0; }
.subtitle, .retry { font-weight: 600; color: var(--ink); }
.copy { display: block; white-space: pre-wrap; overflow-wrap: anywhere; margin-top: 16rpx; line-height: 1.65; }
.action { display: flex; gap: 22rpx; align-items: center; min-height: 72rpx; line-height: 1.4; }
.action::after { margin-left: auto; color: var(--ink); content: "›"; font-size: 44rpx; }
.symbol { display: block; width: 64rpx; line-height: 64rpx; text-align: center; font-weight: 600; border-radius: 18rpx; color: #fff; background: var(--ink); }
.grid .banner { border-radius: 40rpx; }
.grid .actions { grid-template-columns: repeat(2, minmax(0, 1fr)); }
.grid .action { flex-direction: column; align-items: flex-start; }
.grid .action::after { display: none; }
.appearance-c .actions { gap: 1rpx; background: var(--appearance-tint); border-radius: 18rpx; overflow: hidden; }
.appearance-c .action { border-radius: 0; }
.appearance-c .symbol { border-radius: 50%; }
</style>
