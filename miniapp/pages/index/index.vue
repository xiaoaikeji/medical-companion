<script setup>
import { computed, ref, watch } from 'vue'
import { onPullDownRefresh, onShow, onHide } from '@dcloudio/uni-app'
import { firstAppearance, secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { appName, configurationStatus } from '@/store/app-configuration.js'
import { handleTabShow } from '@/utils/guest-tab.js'
import { checkAppAccess } from '@/utils/app-access.js'

import HomeFirst from './components/home_first.vue'
import HomeSecond from './components/home_second.vue'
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
import { customTabBar } from '@/store/appearance.js'
import { organizationProfile as organization, pageLinks } from '@/store/app-configuration.js'
import { locationPoint } from '@/utils/location.js'
import { useServiceBrowser } from '@/pages/service/browser.js'
import { serviceAreas, savingArea, areaError, confirmBrowsing, refreshServiceAreas } from '@/store/areas.js'

const {
  area, directory, category, select, openService, openDirectory, banner, openBanner, shortcuts, openShortcut, retry, refresh,
  location, openAreas, closeAreas, selectArea, openFeedback,
} = useServiceBrowser('home')
const secondBanner = computed(() => secondAppearance.value && area.value && banner.value
  ? { project: banner.value.serviceId, lines: banner.value.lines, action: banner.value.button } : null)
const showAreas = computed(() => firstAppearance.value && configurationStatus.value === 'ready')
const banners = computed(() => configurationStatus.value === 'ready' ? pageLinks.value.home_banner.filter(item => item?.image_url &&
  (item.link_type !== 'location' || locationPoint(organization.value))) : [])
const shortcutNames = { care: '护理服务', agency: '代办服务', family: '长者陪伴' }
const homeData = computed(() => {
  const hero = { slogan: ['专业陪诊'] }
  const promo = showAreas.value && area.value && banner.value
  if (promo) Object.assign(hero, { project: promo.serviceId, title: promo.lines, action: promo.button })
  const channels = showAreas.value && area.value && shortcuts.value.length
    ? shortcuts.value.map(item => ({ ...item, name: item.name || shortcutNames[item.icon] })) : undefined
  return { banner: hero, banners: showAreas.value && !promo ? banners.value : [], channels }
})
// #endif

const home = '/pages/index/index'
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
  <!-- #endif -->
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="(showFirst || showSecond || showThird) && sheet ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <custom-service-paused v-if="configurationStatus === 'disabled'" />
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <template v-else-if="firstAppearance">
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
      <view v-if="showAreas && organization.announcement" class="notice announcement">
        <text class="subtitle">公告</text><text class="copy">{{ organization.announcement }}</text>
      </view>
      <custom-home-carousel v-if="area && banner && banners.length" :items="banners" />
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
    <custom-home-carousel v-if="banners.length" :items="banners" />
  </home-second>
  <home-third v-else-if="thirdAppearance" :app-name="configurationStatus === 'ready' ? appName : ''"
    :promotion="area ? banner : null" :entries="area ? shortcuts : []" @promo="openBanner" @shortcut="openShortcut"
    :region="area?.name || ''" :regions="location.areas" :current-id="location.id" :choosing="!!location.panel"
    :tabs="directory.tabs" :category="category" :cards="directory.cards" :status="directory.status"
    :notice="area ? serviceAreas?.notice : ''" :loading="directory.status?.kind === 'loading'"
    @select="select" @service="openService" @retry="retry" @prices="openDirectory" @feedback="openFeedback"
    @choose="openAreas" @cancel="closeAreas" @confirm="selectArea">
    <custom-home-carousel v-if="banners.length" :items="banners" />
  </home-third>
  <!-- #endif -->
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <home-first v-else-if="showFirst" :app-name="appName" :home-data="homeData" :people="people"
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
  <custom-page-status v-else theme-class="care-state" kind="error"
    title="暂时无法读取应用配置" primary="重新加载" @primary="checkAppAccess()" />
  <!-- #endif -->
</template>

<style scoped>
/* #ifndef PEIZHEN_PREVIEW */
.notice { border-radius: 22rpx; background: #fff; }
.copy { display: block; white-space: pre-wrap; overflow-wrap: anywhere; margin-top: 16rpx; line-height: 1.65; }
.areas,.area-row,.announcement { margin:0 12px; color:#385747; font-size:14px; }
.announcement { margin-top:10px; padding:13px; }
.announcement .subtitle { font-weight:600; color:#1a5a47; }
.area-row { display: flex; align-items: center; min-height: 44px; gap: 20rpx; }
.area-hint { color: #586966; font-size: 26rpx; }
.area-value { flex: 1; min-width: 0; font-size: 30rpx; font-weight: 600; overflow-wrap: anywhere; }
.area-action { color: #176b51; font-size: 28rpx; min-height: 44px; line-height: 44px; }
.area-action { padding: 0 12rpx; margin: 0; background: white; }
.area-hint { padding: 18rpx 0 0; line-height: 1.5; }
/* #endif */
</style>
