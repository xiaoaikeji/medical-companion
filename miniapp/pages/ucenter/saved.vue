<script setup>
import { computed, ref } from 'vue'
import SavedThird from './components/saved_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'

const group = ref('s')
const failed = ref({})
// #ifdef PEIZHEN_PREVIEW
import { onShow } from '@dcloudio/uni-app'
import { cityProvinces } from '@/mock/catalog.js'
import { privatePage, user, toggleSave, go, people, toast, refreshPeople } from '@/store/local.js'
import { catalog, openService, region, regions, sheet, selectRegion, error, refreshCatalog, serviceFocus } from '@/store/catalog.js'
import { availability, serviceDuration } from '@/utils/catalog.js'

const valid = privatePage()
const location = null
const more = false
const status = computed(() => error.value ? { kind: 'error', title: '收藏加载失败', action: '重新加载' }
  : !catalog.value ? { kind: 'loading', title: '正在读取收藏…' } : null)
onShow(refreshPeople)
const rows = computed(() => {
  if (!valid.value || !catalog.value) return []
  const service = group.value === 's'
  return user.value.saved.filter(key => key.startsWith(group.value + ':')).map(key => {
    const id = key.slice(2)
    const item = (service ? catalog.value.items : catalog.value.people).find(p => p.id === id)
    const person = !service && people.value.find(p => p.id === id)
    const reason = service ? availability(item, region.value, catalog.value.days)
      : !person ? '当前地区暂不可约' : ''
    return {
      id, key, reason, name: item?.name || (service ? '项目已下架' : '服务人员暂不可用'),
      photo: service ? item?.photo : item?.avatar && '/static/care/' + item.avatar + '.png',
      info: service ? item && serviceDuration(item) : item?.title,
      price: service ? item?.price : person?.price,
    }
  })
})
function browse() {
  if (group.value === 'p') return go('people/index')
  serviceFocus.value = null
  uni.switchTab({ url: '/pages/service/index' })
}
function visit(row) {
  if (!valid.value) return
  if (!region.value) return toast('请先选择服务地区')
  if (group.value === 's') openService(row.id)
  else go('people/profile', { id: row.id })
}
function remove(key) { if (valid.value) toggleSave(key) }
function openAreas() { sheet.value = regions.value.length > 1 }
function closeAreas() { sheet.value = false }
function selectArea(id) { if (sheet.value) selectRegion(id) }
function reload() { refreshCatalog() }
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useSavedList } from './saved-list.js'
const valid = true
const cityProvinces = null
const { rows, region, regions, sheet, location, status, openAreas, closeAreas, selectArea,
  visit, browse, remove, more, loading, failure, nextPage, reload } = useSavedList(group)
// #endif
</script>
<template>
  <page-meta :page-style="sheet ? 'overflow:hidden' : ''" />
  <view v-if="valid" class="care-page bc" :class="{ 'care-second': secondAppearance, 'saved-third': thirdAppearance, 'saved-fill': status ? status.kind !== 'loading' : !rows.length }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="我的收藏" />
      <view v-if="thirdAppearance">
        <view v-if="regions.length" class="area-third">
          <view class="city" :aria-role="regions.length > 1 ? 'button' : 'text'" @tap="openAreas">
            <view class="pin" />{{ region || '选择地区' }}<view v-if="regions.length > 1" class="caret" />
          </view>
          <text v-if="!status">{{ rows.length }}{{ more ? '+' : '' }} {{ group === 's' ? '项服务' : '位人员' }}</text>
        </view>
        <view class="saved-tabs">
          <view v-for="kind in ['s', 'p']" :key="kind" class="tab" :class="{ on: group === kind }"
            aria-role="button" :aria-selected="group === kind" @tap="group = kind">
            <image v-if="group === kind" class="curve" src="/static/care/c-curve.svg" aria-hidden="true" />
            <text>{{ kind === 's' ? '服务项目' : '服务人员' }}</text>
          </view>
        </view>
      </view>
      <view v-if="secondAppearance" class="tabs">
        <view class="services" :class="{ selected: group === 's' }" @tap="group = 's'">服务项目</view>
        <view class="people" :class="{ selected: group === 'p' }" @tap="group = 'p'">服务人员</view>
      </view>
    </view>
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="!secondAppearance && !thirdAppearance && regions.length" class="bc-card">
      <custom-region dark :location="location" @open="openAreas" />
    </view>
    <!-- #endif -->
    <view v-if="!secondAppearance && !thirdAppearance" class="bc-options bc-spaced">
      <view class="bc-chip services" :class="{ 'bc-on': group === 's' }" @tap="group = 's'">服务项目</view>
      <view class="bc-chip people" :class="{ 'bc-on': group === 'p' }" @tap="group = 'p'">服务人员</view>
    </view>
    <view v-else-if="secondAppearance" class="location"><custom-region dark :location="location" @open="openAreas" /></view>
    <custom-page-status v-if="status" :fill="status.kind !== 'loading'" :class="{ 'saved-status': status.kind !== 'loading' }"
      theme-class="care-state" :kind="status.kind" :title="status.title"
      :primary="status.action || ''" @primary="reload" />
    <saved-third v-else-if="thirdAppearance && rows.length" :group="group" :rows="rows"
      @visit="visit" @remove="remove" />
    <view v-else-if="rows.length">
      <view class="bc-card bc-between row" v-for="r in rows" :key="r.key" hover-class="bc-press" @tap="visit(r)">
        <image v-if="r.photo && !failed[r.key]" class="bc-icon" mode="aspectFill" :src="r.photo" @error="failed[r.key] = true" />
        <view v-else class="bc-icon bc-empty-photo">{{ group === 'p' ? r.name.slice(0,1) : '暂无图片' }}</view>
        <view class="bc-grow">
          <view class="name">{{ r.name }}</view>
          <view class="bc-note">{{ r.reason || (secondAppearance ? r.info : region + ' · 查看详情 ›') }}</view>
          <view v-if="secondAppearance && !r.reason" class="price">¥{{ r.price.toFixed(2) }}<text>{{ location ? '' : '/次' }}{{ group === 'p' ? '起' : '' }}</text></view>
        </view>
        <view class="bc-chip remove" aria-role="button" @tap.stop="remove(r.key)">取消收藏</view>
      </view>
    </view>
    <custom-page-status v-else fill class="care-empty-panel" theme-class="care-state" kind="empty" art="favorite" title="暂无收藏"
      description="在项目详情或人员主页点星标即可收藏"
      :primary="location || secondAppearance || thirdAppearance ? (group === 'p' ? '去选人员' : '去选服务') : ''" @primary="browse" />
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="rows.length && more" class="bc-note more" aria-role="button" @tap="failure ? reload() : nextPage()">
      {{ failure ? '加载失败，点此重试' : loading ? '正在加载…' : '加载更多' }}
    </view>
    <view v-if="rows.length && group === 'p'" class="bc-link more" aria-role="button" @tap="browse">查看全部服务人员 ›</view>
    <!-- #endif -->
    <custom-region-third v-if="thirdAppearance && regions.length > 1" :choosing="sheet"
      :region="region" :current-id="location?.id" :regions="regions" :provinces="cityProvinces"
      @cancel="closeAreas" @confirm="selectArea" />
    <custom-region v-else-if="regions.length > 1" :second="secondAppearance" panel
      :location="location" @close="closeAreas" @select="selectArea" />
  </view>
</template>
<style scoped>
.saved-fill { padding-bottom:env(safe-area-inset-bottom); display:flex; flex-direction:column; box-sizing:border-box; min-height:100vh; }
.saved-status { display:flex; flex:1 0 auto; flex-direction:column; }
.more { text-align:center; line-height:44px; }
.bc-options .bc-chip { box-sizing:border-box; min-height:44px; display:flex; align-items:center; justify-content:center; }
.bc-options .bc-chip.bc-on { color:#16614d; background:#e7f3ee; box-shadow:inset 0 0 0 1px #16614d; }
.bc-options .bc-chip:active { opacity:.72; }
.tabs { background:white; display:flex; padding-top:12rpx; }
.tabs view { position:relative; flex:1; text-align:center; line-height:44px; font-size:28rpx; color:#746a62; }
.tabs .selected { color:#b94711; font-weight:650; }
.tabs view::after { content:''; pointer-events:none; width:22px; height:3px; border-radius:3px; position:absolute; left:50%; bottom:5px; background:#e76f28; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.tabs .selected::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
.tabs view:active { opacity:.72; }
.location { display:flex; align-items:center; justify-content:space-between; padding:0 24rpx; background:white; font-size:23rpx; color:var(--care-muted); }
.location text { flex:none; }
.care-second .row { gap:20rpx; padding:22rpx; }
.care-second .bc-icon { width:144rpx; height:144rpx; flex:none; border-radius:9rpx; }
.care-second .name { font-weight:600; font-size:29rpx; overflow-wrap:anywhere; }
.care-second .remove { display:flex; min-height:44px; align-items:center; color:var(--care-link); flex:none; background:none; font-size:24rpx; padding:0; }
.price { margin-top:6rpx; color:var(--care-price); font-weight:600; font-size:32rpx; }
.price text { font-weight:400; font-size:22rpx; }
.saved-third {
  padding-bottom:calc(28rpx + env(safe-area-inset-bottom));
  --care-background:#f4f5f9;
  --care-text:#272d32;
  --care-tint:#e8f8f6;
  --care-brand:#0a7776;
  --care-accent:#19928e;
  --care-status-ink:#272d32;
  --care-status-muted:#636d77;
  --care-status-action:#ed742b;
}
.saved-third .care-header { background:linear-gradient(white 40%,#f4f5f9); }
.area-third,.city { display:flex; align-items:center; gap:14rpx; }
.area-third { justify-content:space-between; padding:0 32rpx; background:linear-gradient(#e0f7f9,#f4f5f9); color:#566870; font-size:max(12px,25rpx); }
.area-third text { flex:none; }
.city { min-height:44px; overflow-wrap:anywhere; font-size:max(14px,28rpx); color:var(--care-text); }
.pin { flex:none; width:.68em; height:.68em; border:.09em solid; border-radius:60% 60% 60% 15%; transform:rotate(-45deg); display:flex; align-items:center; justify-content:center; }
.pin::after { content:''; width:.25em; height:.25em; background:currentColor; border-radius:50%; }
.caret { border:8rpx solid transparent; border-top-color:currentColor; margin-top:8rpx; }
.saved-tabs { display:flex; margin:0 24rpx; border-radius:18rpx 18rpx 0 0; overflow:hidden; background:linear-gradient(102deg,#167a70,#12767e); }
.tab { flex:1; position:relative; text-align:center; font-size:max(14px,29rpx); color:white; line-height:max(44px,90rpx); }
.on { color:#0b746f; font-weight:600; }
.curve { position:absolute; inset:0; width:100%; height:100%; }
.tab text { position:relative; }
.on:first-child::before,.on:last-child::before { content:''; position:absolute; top:0; bottom:0; width:50%; background:white; }
.on:first-child::before { left:0; }
.on:last-child::before { right:0; }
.tab::after { content:''; pointer-events:none; position:absolute; width:20px; height:3px; background:#0b746f; border-radius:3px; left:50%; bottom:5px; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.tab.on::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
.tab:active { opacity:.72; }
@media (prefers-reduced-motion:reduce) {
  .tabs view::after,.tabs .selected::after,.tab::after,.tab.on::after { transform:translateX(-50%); transition:none; }
}
.saved-fill .bc-options { margin-block:0; }
.saved-fill.saved-third { padding-bottom:env(safe-area-inset-bottom); }
.saved-third .care-empty-panel { margin-top:0; border-top-left-radius:0; border-top-right-radius:0; }
</style>
