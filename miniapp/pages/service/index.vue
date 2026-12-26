<script setup>
import { appName, configurationStatus } from '@/store/app-configuration.js'
// #ifdef PEIZHEN_PREVIEW
import PriceThird from './components/price_third.vue'
import { serviceCards } from '@/utils/catalog.js'
import { cityProvinces } from '@/mock/catalog.js'
import { requireUser } from '@/store/local.js'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed, ref, watch } from 'vue'
import { onShow, onHide, onPullDownRefresh } from '@dcloudio/uni-app'
import { openOrders } from '@/store/orders.js'
import {
  preview, openService, startPreview, refreshCatalog, serviceCategory, serviceFocus, sheet,
  region, regions, catalog, error, selectRegion,
} from '@/store/catalog.js'
import { handleTabShow } from '@/utils/guest-tab.js'

const directory = null
const location = null
const events = { orders: () => openOrders('全部') }
const back = false
function select(id) { serviceCategory.value = id }
function retry() { return refreshCatalog() }
const url = '/pages/service/index'
const picking = ref(false)
const priceGroups = computed(() => {
  if (!thirdAppearance.value || !region.value || !catalog.value || error.value) return []
  return catalog.value.categories.map(({ id, name }) => ({
    id, name, items: serviceCards(catalog.value, id, region.value),
  }))
})
function viewProject(id) {
  if (!priceGroups.value.some(group => group.items.some(item => item.id === id))) return
  picking.value = false
  openService(id)
}
function chooseGroup(id) {
  if (!priceGroups.value.some(group => group.id === id)) return
  serviceCategory.value = id
}
watch(serviceCategory, () => {
  if (thirdAppearance.value) uni.pageScrollTo({ scrollTop: 0, duration: 0 })
})
watch([thirdAppearance, region, error], () => { picking.value = false })
onHide(() => {
  if (thirdAppearance.value) {
    sheet.value = false
    picking.value = false
  }
})
const focus = computed(() => secondAppearance.value && serviceFocus.value)
function showAll() { serviceFocus.value = null }
watch(secondAppearance, () => { serviceFocus.value = null })
watch(serviceFocus, () => uni.pageScrollTo({ scrollTop: 0, duration: 0 }))
watch(configurationStatus, startPreview, { immediate: true })
onShow(() => handleTabShow(url))
onPullDownRefresh(async () => {
  try { if (!sheet.value) await refreshCatalog() } finally { uni.stopPullDownRefresh() }
})
// #endif
// #ifndef PEIZHEN_PREVIEW
import { onPullDownRefresh, onReachBottom } from '@dcloudio/uni-app'
import { useServiceBrowser } from './browser.js'
import { secondAppearance } from '@/store/appearance.js'

const {
  category: serviceCategory, directory, focus, select, openService, nextPage, retry, refresh,
  location, openAreas, closeAreas, selectArea,
} = useServiceBrowser('list')
const events = { openAreas, closeAreas, selectArea, nextPage }
function showAll() { return select(null) }
const back = true
onReachBottom(nextPage)
onPullDownRefresh(async () => {
  try { await refresh() } finally { uni.stopPullDownRefresh() }
})
// #endif
</script>

<template>
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="location.panel ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="(sheet || picking) ? 'overflow:hidden' : ''" />
  <view v-if="preview && thirdAppearance" class="prices-third">
    <view class="price-header"><custom-page-header title="服务价格" back /></view>
    <price-third :groups="priceGroups" :category="serviceCategory" :region="region" :switchable="regions.length > 1"
      :failed="error" :loading="!catalog" :picking="picking" @group="chooseGroup" @service="viewProject"
      @choose="sheet = regions.length > 1" @retry="refreshCatalog" @orders="requireUser() && openOrders('全部')"
      @pick="picking = true" @close="picking = false" />
    <custom-appearance-tab-bar :current="url" />
    <custom-region-third :choosing="sheet" :region="region" :regions="regions" :provinces="cityProvinces"
      @cancel="sheet = false" @confirm="sheet && selectRegion($event)" />
  </view>
  <template v-else-if="preview">
  <!-- #endif -->
  <view class="care-page" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :title="focus ? appName : '服务'" :back="back || !!focus" :inverse="!secondAppearance" /></view>
    <view v-if="focus" class="focused-list">
      <view class="bc-between">
        <text class="list-title">{{ focus.title }}</text>
        <text class="bc-link all-services" aria-role="button" @tap="showAll">全部服务 ›</text>
      </view>
      <view class="list-note"><view class="place"><custom-region dark :location="location" @open="events.openAreas" /></view>查看服务内容和预约条件</view>
    </view>
    <view v-if="!focus" class="region">
      <view class="place"><custom-region :second="secondAppearance" :location="location" @open="events.openAreas" /></view>
      <text>请选择服务项目</text>
    </view>
    <custom-catalog :second="secondAppearance" :focus="focus || null" :category="serviceCategory" :directory="directory"
      @select="select" @service="openService" @retry="retry" @orders="events.orders" @next="events.nextPage" />
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-appearance-tab-bar :current="url" />
    <!-- #endif -->
    <custom-region panel :second="secondAppearance" :location="location" @close="events.closeAreas" @select="events.selectArea" />
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  </template>
  <!-- #endif -->
</template>

<style scoped>
/* #ifndef PEIZHEN_PREVIEW */
.care-page { padding-bottom:calc(12px + env(safe-area-inset-bottom)); }
/* #endif */
.region { background:linear-gradient(135deg,#123d30,var(--care-brand) 55%,var(--care-accent)); border-radius:0 0 20px 20px; color:#deeae3; padding:2px 16px; display:flex; justify-content:space-between; align-items:center; font-size:11px; }
.place { max-width:55%; }
/* #ifdef PEIZHEN_PREVIEW */
.prices-third { min-height:100vh; background:#f4f5f8; color:#29272a; }
.price-header { position:sticky; top:0; z-index:5; background:white; }
/* #endif */
.care-second { background:white; }
.care-second .region { background:var(--care-brand); color:white; border-radius:0; margin:0; padding:0 20rpx; }
.care-second .place { background:transparent; }
.focused-list { padding:12rpx 20rpx 10rpx; font-size:24rpx; color:var(--care-muted); }
.list-title { font-size:32rpx; font-weight:650; color:var(--care-text); }
.all-services { line-height:44px; }
.list-note { display:flex; gap:24rpx; align-items:center; margin-top:-10rpx; }
</style>
