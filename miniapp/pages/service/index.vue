<script setup>
import PriceThird from './components/price_third.vue'
import { serviceCards } from '@/utils/catalog.js'
import { cityProvinces } from '@/mock/catalog.js'
import { requireUser } from '@/store/local.js'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed, ref, watch } from 'vue'
import { onShow, onHide, onPullDownRefresh } from '@dcloudio/uni-app'
import { appName, configurationStatus } from '@/store/app-configuration.js'
import { openOrders } from '@/store/orders.js'
import {
  preview, openService, startPreview, refreshCatalog, serviceCategory, serviceFocus, sheet,
  region, regions, catalog, error, selectRegion,
} from '@/store/catalog.js'
import { handleTabShow } from '@/utils/guest-tab.js'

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
watch(secondAppearance, () => { serviceFocus.value = null })
watch(serviceFocus, () => uni.pageScrollTo({ scrollTop: 0, duration: 0 }))
watch(configurationStatus, startPreview, { immediate: true })
onShow(() => handleTabShow(url))
onPullDownRefresh(async () => {
  try { if (!sheet.value) await refreshCatalog() } finally { uni.stopPullDownRefresh() }
})
</script>

<template>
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
  <view v-else-if="preview" class="care-page" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :title="focus ? appName : '服务'" :back="!!focus" :inverse="!secondAppearance" /></view>
    <view v-if="focus" class="focused-list">
      <view class="bc-between">
        <text class="list-title">{{ focus.title }}</text>
        <text class="bc-link all-services" aria-role="button" @tap="serviceFocus = null">全部服务 ›</text>
      </view>
      <view class="list-note"><view class="place"><custom-region dark /></view>查看服务内容和预约条件</view>
    </view>
    <view v-else class="region"><view class="place"><custom-region /></view><text>请选择服务项目</text></view>
    <custom-catalog :second="secondAppearance" :focus="focus || null" :category="serviceCategory" @select="serviceCategory = $event"
      @service="openService" @retry="refreshCatalog" @orders="openOrders('全部')" />
    <custom-appearance-tab-bar :current="url" />
    <custom-region panel :second="secondAppearance" />
  </view>
</template>

<style scoped>
.prices-third { min-height:100vh; background:#f4f5f8; color:#29272a; }
.price-header { position:sticky; top:0; z-index:5; background:white; }
.region { background:linear-gradient(135deg,#123d30,var(--care-brand) 55%,var(--care-accent)); border-radius:0 0 20px 20px; color:#deeae3; padding:2px 16px; display:flex; justify-content:space-between; align-items:center; font-size:11px; }
.place { max-width:55%; }
.care-second { background:white; }
.care-second .region { background:var(--care-brand); color:white; border-radius:0; margin:0; padding:0 20rpx; }
.care-second .place { background:transparent; }
.focused-list { padding:12rpx 20rpx 10rpx; font-size:24rpx; color:var(--care-muted); }
.list-title { font-size:32rpx; font-weight:650; color:var(--care-text); }
.all-services { line-height:44px; }
.list-note { display:flex; gap:24rpx; align-items:center; margin-top:-10rpx; }
</style>
