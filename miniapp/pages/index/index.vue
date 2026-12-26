<script setup>
import { computed, ref, watch } from 'vue'
import { onPullDownRefresh, onShow, onHide } from '@dcloudio/uni-app'
import { firstAppearance, appearanceClass, customAppearance, customTabBar, thirdAppearance } from '@/store/appearance.js'
import { appName, configurationStatus, organizationProfile as organization, pageLinks } from '@/store/app-configuration.js'
import { handleTabShow } from '@/utils/guest-tab.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { callOrganization } from '@/utils/call-organization.js'
import { locationPoint, openLocation } from '@/utils/location.js'

import HomeFirst from './components/home_first.vue'
import HomeSecond from './components/home_second.vue'
import { secondAppearance } from '@/store/appearance.js'
import HomeThird from './components/home_third.vue'
// #ifdef PEIZHEN_PREVIEW
import { serviceCards } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'
import {
  catalog, error, region, regions, selectRegion,
  preview, startPreview, refreshCatalog, sheet, homeData, pending, openService, serviceCategory, serviceFocus, chooseScenario,
} from '@/store/catalog.js'
import { market, go, people, lab, user, requireUser } from '@/store/local.js'
import { openOrders } from '@/store/orders.js'
import { scenarios, cityProvinces, unopenedCity } from '@/mock/catalog.js'

const showSecond = computed(() => preview.value && secondAppearance.value)
const showThird = computed(() => preview.value && thirdAppearance.value)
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

const thirdTabs = [
  { id: 'accompany', name: '就医陪诊' },
  { id: 'agency', name: '代办服务' },
  { id: 'nursing', name: '护理服务' },
]
const thirdCategory = ref(thirdTabs[0].id)
const thirdCards = computed(() => serviceCards(catalog.value, thirdCategory.value, region.value))
const thirdScenarios = [...scenarios, '当地未开通']
const unavailableCity = ref('')
function previewThirdScene(index) {
  // 沿用无默认地区场景。未开通的示例城市不作为可下单地点，也不请求定位。
  const unopened = Number(index) === scenarios.length
  unavailableCity.value = unopened ? unopenedCity : ''
  chooseScenario(unopened ? scenarios.indexOf('无默认') : index)
  if (unopened) sheet.value = false
}
watch(region, city => { if (city) unavailableCity.value = '' })
watch([showThird, () => lab.epoch], (_, [wasVisible]) => {
  if (wasVisible) {
    sheet.value = false
    unavailableCity.value = ''
  }
})
onHide(() => { if (showThird.value) sheet.value = false })
function viewPrices() {
  if (!region.value) {
    sheet.value = regions.value.length > 1
    return
  }
  shortcut({ category: thirdCategory.value })
}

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

// #ifndef PEIZHEN_PREVIEW
import { useServiceBrowser } from '@/pages/service/browser.js'
import { serviceAreas, savingArea, areaError, confirmBrowsing, refreshServiceAreas } from '@/store/areas.js'

const {
  area, directory, category, select, openService, openDirectory, banner, openBanner, shortcuts, openShortcut, retry, refresh,
  location, openAreas, closeAreas, selectArea, openFeedback,
} = useServiceBrowser('home')
const secondBanner = computed(() => secondAppearance.value && area.value && banner.value
  ? { project: banner.value.serviceId, lines: banner.value.lines } : null)
const showAreas = computed(() => firstAppearance.value && configurationStatus.value === 'ready')
const shortcutNames = { care: '护理服务', agency: '代办服务', family: '长者陪伴' }
const homeData = computed(() => {
  const hero = { slogan: ['专业陪诊'] }
  const promo = showAreas.value && area.value && banner.value
  if (promo) Object.assign(hero, { project: promo.serviceId, title: promo.lines, action: promo.button })
  const channels = showAreas.value && area.value && shortcuts.value.length
    ? shortcuts.value.map(item => ({ ...item, name: shortcutNames[item.icon] })) : undefined
  return { banner: hero, banners: showAreas.value && !promo ? banners.value : [], channels }
})
// #endif

const home = '/pages/index/index'
const profile = '/pages/ucenter/index'
const banners = computed(() => pageLinks.value.home_banner.filter(item => item.image_url &&
  (item.link_type !== 'location' || locationPoint(organization.value))))
const showAbout = computed(() => ['company_name', 'address', 'introduction', 'image_url', 'time_range', 'mobile']
  .some(key => organization.value[key]))
const title = computed(() => organization.value.company_name || appName.value)
onShow(() => {
  handleTabShow(home)
})
onPullDownRefresh(async () => {
  // #ifdef PEIZHEN_PREVIEW
  if (showFirst.value || showSecond.value || showThird.value) {
    try { if (!sheet.value) await refreshCatalog() } finally { uni.stopPullDownRefresh() }
    return
  }
  // #endif
  try {
    // #ifdef PEIZHEN_PREVIEW
    await checkAppAccess()
    // #endif
    // #ifndef PEIZHEN_PREVIEW
    await refresh()
    // #endif
  } finally { uni.stopPullDownRefresh() }
})
</script>

<template>
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="location.panel ? 'overflow:hidden' : ''" />
  <template v-if="firstAppearance">
    <home-first :app-name="appName" :home-data="homeData" :location="location" :category="category"
      :directory="area ? directory : null" @region="openAreas" @select="select" @service="openService"
      @retry="retry" @all="openDirectory" @promo="openBanner" @shortcut="openShortcut" @close-region="closeAreas" @select-area="selectArea">
      <view v-if="configurationStatus === 'error'" class="area-row" role="status">
        <text class="area-value">暂时无法读取应用配置</text>
        <button class="area-action" @tap="checkAppAccess()">重新加载</button>
      </view>
      <view v-else-if="showAreas" class="areas">
        <view v-if="areaError" class="area-row" role="status">
          <text class="area-value">{{ areaError }}</text>
          <button class="area-action" @tap="refreshServiceAreas(true)">{{ confirmBrowsing ? '游客浏览' : '重新加载' }}</button>
        </view>
        <view v-else-if="!serviceAreas?.id || savingArea" class="area-hint" role="status">
          {{ savingArea ? '正在切换…' : !serviceAreas ? '加载中…' : serviceAreas.needsSelection ? '按实际服务地点选择' : serviceAreas.message }}
        </view>
        <view v-if="serviceAreas?.notice && !savingArea" class="area-hint">{{ serviceAreas.notice }}</view>
        <view v-if="serviceAreas && !serviceAreas.areas.length" class="area-hint">新预约暂未开放，已有订单不受影响</view>
      </view>
      <view v-if="organization.announcement" class="notice announcement">
        <text class="subtitle">公告</text><text class="copy">{{ organization.announcement }}</text>
      </view>
    </home-first>
    <custom-appearance-tab-bar v-if="customTabBar" :current="home" />
  </template>
  <home-second v-else-if="secondAppearance" :app-name="configurationStatus === 'ready' ? appName : ''"
    :location="location" :category="category" :directory="directory"
    :banner="secondBanner" :entries="shortcuts" @promo="openBanner" @shortcut="openShortcut"
    @region="openAreas" @close-region="closeAreas" @select-area="selectArea"
    @select="select" @service="openService" @retry="retry">
    <view v-if="area && serviceAreas?.notice" class="bc-section bc-note">{{ serviceAreas.notice }}</view>
    <view v-if="configurationStatus === 'ready' && organization.announcement" class="bc-section bc-note">
      <text class="bc-title">公告</text><text class="copy">{{ organization.announcement }}</text>
    </view>
  </home-second>
  <home-third v-else-if="thirdAppearance" :app-name="configurationStatus === 'ready' ? appName : ''"
    :region="area?.name || ''" :regions="location.areas" :current-id="location.id" :choosing="!!location.panel"
    :tabs="directory.tabs" :category="category" :cards="directory.cards" :status="directory.status"
    :notice="area ? serviceAreas?.notice : ''" :loading="directory.status?.kind === 'loading'"
    @select="select" @service="openService" @retry="retry" @prices="openDirectory" @feedback="openFeedback"
    @choose="openAreas" @cancel="closeAreas" @confirm="selectArea" />
  <template v-else>
  <!-- #endif -->
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="(showFirst || showSecond || showThird) && sheet ? 'overflow:hidden' : ''" />
  <home-first v-if="showFirst" :app-name="appName" :home-data="homeData" :people="people"
    :category="category" :show-recruitment="showRecruitment" :applied="!!application" :scenarios="scenarios"
    @select="category = $event" @service="openService" @promo="openService" @retry="refreshCatalog" @orders="openOrders('全部')"
    @shortcut="shortcut" @plans="go('benefits/cards')" @plan="openPlan"
    @gift="requireUser() && go('benefits/cards', { tab: 'gift' })"
    @people="go('people/index')" @person="go('people/profile', { id: $event })"
    @shared="go('people/shared')" @join="requireUser() && go('join/index')"
    @pending="pending" @scenario="chooseScenario" />
  <home-second v-else-if="showSecond" class="second-home" :app-name="appName" :banner="homeData.banner" :packages="packages"
    :category="secondCategory || 'nursing'" :featured="!secondCategory" :scenarios="scenarios" :show-recruitment="showRecruitment" :applied="!!application"
    @select="secondCategory = $event" @service="openService" @promo="openService" @retry="refreshCatalog" @orders="openOrders('全部')"
    @shortcut="shortcut" @plans="go('benefits/cards')" @plan="openPlan"
    @gift="requireUser() && go('benefits/cards', { tab: 'gift' })" @shared="go('people/shared')"
    @join="requireUser() && go('join/index')" @scenario="chooseScenario" />
  <home-third v-else-if="showThird" :app-name="appName" :banner="homeData.banner"
    :show-recruitment="showRecruitment" :applied="!!application" :scenarios="thirdScenarios"
    :region="region" :regions="regions" :provinces="cityProvinces" :unopened="unavailableCity" :choosing="sheet"
    :tabs="thirdTabs" :category="thirdCategory" :cards="thirdCards" :failed="error" :loading="!catalog"
    @select="thirdCategory = $event" @service="openService" @retry="refreshCatalog" @scenario="previewThirdScene"
    @choose="sheet = regions.length > 1" @cancel="sheet = false" @confirm="sheet && selectRegion($event)"
    @contact="go('ucenter/organization')" @prices="viewPrices" @orders="requireUser() && openOrders('全部')" @plans="go('benefits/cards')"
    @join="showRecruitment && requireUser() && go('join/index')" @people="go('people/index')"
    @shared="go('people/shared')" @feedback="go('ucenter/feedback')" />
  <custom-page-status v-else-if="secondAppearance || thirdAppearance" theme-class="care-state" kind="error"
    title="暂时无法读取应用配置" primary="重新加载" @primary="checkAppAccess()" />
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
  </template>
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
/* #ifndef PEIZHEN_PREVIEW */
.areas,.area-row,.announcement { margin:0 12px; color:#385747; font-size:14px; }
.announcement { margin-top:10px; padding:13px; }
.announcement .subtitle { color:#1a5a47; }
.area-row { display: flex; align-items: center; min-height: 44px; gap: 20rpx; }
.area-hint { color: #586966; font-size: 26rpx; }
.area-value { flex: 1; min-width: 0; font-size: 30rpx; font-weight: 600; overflow-wrap: anywhere; }
.area-action { color: #176b51; font-size: 28rpx; min-height: 44px; line-height: 44px; }
.area-action { padding: 0 12rpx; margin: 0; background: white; }
.area-hint { padding: 18rpx 0 0; line-height: 1.5; }
/* #endif */
</style>
