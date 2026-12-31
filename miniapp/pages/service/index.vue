<script setup>
import { appName, configurationStatus } from '@/store/app-configuration.js'
import { directoryPanelKind } from '@/utils/empty-directory.js'
import PriceThird from './components/price_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { serviceCards } from '@/utils/catalog.js'
import { cityProvinces } from '@/mock/catalog.js'
import { requireUser } from '@/store/local.js'
import { ref, watch } from 'vue'
import { onShow, onHide, onPullDownRefresh } from '@dcloudio/uni-app'
import { openOrders } from '@/store/orders.js'
import {
  preview, openService, startPreview, refreshCatalog, serviceCategory, serviceFocus, sheet,
  region, regions, catalog, error, selectRegion,
} from '@/store/catalog.js'
import { handleTabShow } from '@/utils/guest-tab.js'

const pageVisible = preview
const byline = '小艾陪诊'
const directory = null
const location = null
const events = {
  orders: () => openOrders('全部'),
  openAreas: () => { sheet.value = regions.value.length > 1 },
  closeAreas: () => { sheet.value = false },
  selectArea: id => sheet.value && selectRegion(id),
  pick: () => { picking.value = true }, close: () => { picking.value = false },
  priceOrders: () => requireUser() && openOrders('全部'),
}
const loading = computed(() => !catalog.value)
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
const showBar = true
const fillPrices = computed(() => !!(region.value && catalog.value && !error.value)
  && !priceGroups.value.some(group => group.items.length))
const fillList = computed(() => {
  if (error.value || !region.value || !catalog.value) return false
  const cards = serviceCards(catalog.value, serviceCategory.value, region.value)
  const project = focus.value?.project
  return project ? !cards.some(item => item.id === project) : !cards.length
})
watch(secondAppearance, () => { serviceFocus.value = null })
watch(serviceFocus, () => uni.pageScrollTo({ scrollTop: 0, duration: 0 }))
watch(configurationStatus, startPreview, { immediate: true })
onShow(() => handleTabShow(url))
onPullDownRefresh(async () => {
  try { if (!sheet.value) await refreshCatalog() } finally { uni.stopPullDownRefresh() }
})
// #endif
// #ifndef PEIZHEN_PREVIEW
import { ref } from 'vue'
import { onLoad, onPullDownRefresh, onReachBottom } from '@dcloudio/uni-app'
import { appearanceTabBar } from '@/store/appearance.js'
import { useServiceBrowser } from './browser.js'

const {
  category: serviceCategory, directory, focus, select, openService, nextPage, retry, refresh, area, priceGroups,
  location, openAreas, closeAreas, selectArea,
} = useServiceBrowser('list')
const events = { openAreas, closeAreas, selectArea, nextPage }
const pageVisible = true
const byline = computed(() => configurationStatus.value === 'ready' ? appName.value : '')
const region = computed(() => area.value?.path || '')
const regions = computed(() => location.value.areas)
const sheet = computed(() => !!location.value.panel)
const chooseGroup = select
const viewProject = openService
const cityProvinces = null
const picking = false
const loading = computed(() => directory.value.status?.kind === 'loading')
const error = false
function showAll() { return select(null) }
const back = true
const fillList = computed(() => !!directoryPanelKind(directory.value))
const fillPrices = computed(() => fillList.value && !priceGroups.value.some(group => group.items.length))
// 经底栏进入且当前配置仍含本页，才显示底栏。
const fromTab = ref(false)
const showBar = computed(() => fromTab.value && appearanceTabBar.value.some(tab => tab.url === '/pages/service/index'))
onLoad(options => { fromTab.value = options?.tab === '1' })
onReachBottom(nextPage)
onPullDownRefresh(async () => {
  try { await refresh() } finally { uni.stopPullDownRefresh() }
})
// #endif
</script>

<template>
  <page-meta :page-style="(sheet || picking) ? 'overflow:hidden' : ''" />
  <view v-if="pageVisible && thirdAppearance" class="prices-third care-palette-third"
    :class="{ 'care-empty-screen': fillPrices, 'empty-page': fillPrices, 'no-bar': fillPrices && !showBar }">
    <view class="price-header"><custom-page-header title="服务价格" back /></view>
    <price-third :class="{ 'care-empty-slot': fillPrices }" :fill="fillPrices" :byline="byline" :groups="priceGroups" :category="serviceCategory" :region="region" :switchable="regions.length > 1"
      :failed="error" :loading="loading" :status="directory?.status" :picking="picking" @group="chooseGroup" @service="viewProject"
      @choose="events.openAreas" @retry="retry" @orders="events.priceOrders"
      @pick="events.pick" @close="events.close" />
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-appearance-tab-bar :current="url" />
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-appearance-tab-bar v-if="showBar" current="/pages/service/index" />
    <!-- #endif -->
    <custom-region-third :choosing="sheet" :region="region" :current-id="location?.id" :regions="regions" :provinces="cityProvinces"
      @cancel="events.closeAreas" @confirm="events.selectArea" />
  </view>
  <template v-else-if="pageVisible">
  <view class="care-page" :class="{ 'care-second': secondAppearance, 'care-empty-screen': fillList, 'empty-page': fillList, 'no-bar': fillList && !showBar }">
    <view class="care-header"><custom-page-header :title="focus ? appName : '服务'" :back="back || !!focus" :inverse="!secondAppearance" /></view>
    <view v-if="focus" class="focused-list">
      <view class="bc-between">
        <text class="list-title">{{ focus.title }}</text>
        <text class="bc-link all-services" aria-role="button" @tap="showAll">全部服务 ›</text>
      </view>
      <view class="list-note"><view class="place"><custom-region dark :location="location" @open="events.openAreas" /></view></view>
    </view>
    <view v-if="!focus" class="region">
      <view class="place"><custom-region :second="secondAppearance" :location="location" @open="events.openAreas" /></view>
    </view>
    <custom-catalog :class="{ 'care-empty-slot': fillList }" :second="secondAppearance" :focus="focus || null" :category="serviceCategory" :directory="directory"
      @select="select" @service="openService" @retry="retry" @orders="events.orders" @next="events.nextPage" />
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-appearance-tab-bar :current="url" />
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-appearance-tab-bar v-if="showBar" current="/pages/service/index" />
    <!-- #endif -->
    <custom-region panel :second="secondAppearance" :location="location" @close="events.closeAreas" @select="events.selectArea" />
  </view>
  </template>
</template>

<style scoped>
/* #ifndef PEIZHEN_PREVIEW */
.care-page { padding-bottom:calc(12px + env(safe-area-inset-bottom)); }
/* #endif */
.region { background:linear-gradient(135deg,#123d30,var(--care-brand) 55%,var(--care-accent)); border-radius:0 0 20px 20px; color:#deeae3; padding:2px 16px; display:flex; justify-content:space-between; align-items:center; font-size:11px; }
.place { max-width:55%; }
.prices-third { min-height:100vh; background:var(--care-background); color:var(--care-text); }
.price-header { position:sticky; top:0; z-index:5; background:white; }
.care-second { background:white; }
.care-second .region { background:var(--care-rail, #bf4509); color:white; border-radius:0; margin:0; padding:0 20rpx; }
.care-second .place { background:transparent; }
.focused-list { padding:12rpx 20rpx 10rpx; font-size:24rpx; color:var(--care-muted); }
.list-title { font-size:32rpx; font-weight:650; color:var(--care-text); }
.all-services { line-height:44px; }
.list-note { display:flex; gap:24rpx; align-items:center; margin-top:-10rpx; }
/* 空目录：底栏自带占位和安全区；无底栏时只补安全区。 */
.care-page.empty-page,.prices-third.empty-page { padding-bottom:0; }
.care-page.empty-page.no-bar,.prices-third.empty-page.no-bar { padding-bottom:env(safe-area-inset-bottom); }
.care-second.empty-page { background:var(--care-background); }
.care-second.empty-page .care-header,.care-second.empty-page .focused-list { background:white; }
</style>
