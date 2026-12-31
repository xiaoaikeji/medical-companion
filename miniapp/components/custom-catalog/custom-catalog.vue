<script setup>
import { directoryPanelKind } from '@/utils/empty-directory.js'
import { careIcons } from '@/config/care-icons.js'
import { computed, ref, watch } from 'vue'
const props = defineProps({
  category: [String, Number], home: Boolean, second: Boolean, featured: Boolean, focus: Object,
  directory: Object,
})
const emit = defineEmits(['select', 'service', 'retry', 'orders', 'all', 'next'])
const failed = ref({})
// #ifdef PEIZHEN_PREVIEW
import { catalog, error, region, regions, sheet } from '@/store/catalog.js'
import { serviceCards } from '@/utils/catalog.js'

const cards = computed(() => serviceCards(catalog.value, props.category, region.value))
const tabs = computed(() => (catalog.value?.categories || []).filter(t => !props.home || t.id !== 'agency'))
const visibleCards = computed(() => {
  if (props.focus?.project) return cards.value.filter(item => item.id === props.focus.project)
  const featured = props.featured && cards.value.find(item => item.id === 'elder-care')
  return featured ? [featured] : cards.value
})
const groups = computed(() => catalog.value?.categories || [])
function secondPrice(item) { return item.price.toFixed(2) }
const status = null
const more = false
const showAll = false
const panelKind = computed(() => catalog.value && region.value && !error.value && !visibleCards.value.length ? 'empty' : '')
// #endif
// #ifndef PEIZHEN_PREVIEW
const groups = computed(() => props.directory?.tabs || [])
const cards = computed(() => props.directory?.cards || [])
const status = computed(() => props.directory?.status)
const more = computed(() => props.directory?.more)
const showAll = computed(() => props.home)
const tabs = groups
const visibleCards = cards
const panelKind = computed(() => directoryPanelKind(props.directory))
// 浏览目录已将整数分换成元。B 只补齐原稿的两位小数。
function secondPrice(item) { return item.price.includes('.') ? item.price : item.price + '.00' }
// #endif
watch(cards, () => { failed.value = {} })
function failedCover(item) {
  return failed.value[item.id] === item.photo
}
</script>

<template>
  <view :class="[second ? (home ? 'second-list' : 'second-list compact') : 'bc-section', { 'empty-list': !!panelKind, 'care-empty-slot': !!panelKind }]">
    <view v-if="home && !second" class="hothead"><text class="b">热门服务</text>
      <text v-if="showAll" class="all-services" aria-role="button" @tap="emit('all')">全部服务 ›</text>
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-page-status v-if="error" compact art="service" theme-class="care-state" kind="error" title="服务加载失败"
      description="暂时无法获取服务项目，请稍后重试" primary="重新加载" @primary="emit('retry')" />
    <custom-page-status v-else-if="!region && regions.length" compact art="service" theme-class="care-state" kind="empty"
      title="请选择服务地区" description="选择就医地点所在的城市，查看当地服务" primary="选择地区" @primary="sheet = true" />
    <custom-page-status v-else-if="!region" compact art="service" theme-class="care-state" kind="empty" title="暂无可预约地区"
      description="已预约的服务仍可在订单中查看" primary="查看订单" @primary="emit('orders')" />
    <view v-else-if="!catalog" class="care-message">正在加载服务…</view>
    <template v-else>
    <!-- #endif -->
    <view v-if="second" :class="{ 'empty-panel': !!panelKind, 'care-empty-slot': !!panelKind }">
      <view v-if="!focus && tabs.length" class="categories">
        <view v-for="tab in tabs" :key="tab.id" class="category" :class="{ selected: category === tab.id }"
          aria-role="button" :aria-selected="category === tab.id" @tap="emit('select', tab.id)">{{ tab.name }}</view>
      </view>
      <view v-for="item in visibleCards" :key="item.id" class="product" hover-class="bc-press"
        aria-role="button" @tap="emit('service', item.id)">
        <image v-if="item.photo && !failedCover(item)" class="photo" :key="item.photo" :src="item.photo" mode="aspectFill"
          :data-photo="item.photo" @error="failed[item.id] = $event.currentTarget.dataset.photo" />
        <view v-else class="photo bc-empty-photo cover-missing">暂无图片</view>
        <view class="description">
          <view class="name">{{ item.name }}<text v-if="home" class="duration">{{ item.duration }}</text></view>
          <view v-if="item.reason || item.summary" class="summary" :class="{ reason: item.reason }">{{ item.reason || item.summary }}</view>
          <view class="price">¥{{ secondPrice(item) }}<text v-if="!home && item.unit" class="price-text">/{{ item.unit }}</text><text v-if="!home" class="price-text unit">{{ item.duration }}</text></view>
        </view>
        <view class="reserve">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          {{ item.reason ? '查看说明' : home ? '立即预约' : '预约' }}
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          查看说明
          <!-- #endif -->
        </view>
      </view>
      <custom-page-status v-if="panelKind" class="care-empty-slot" fill theme-class="care-state" :kind="panelKind" art="service"
        :title="status?.title || '此分类暂无服务'" :primary="status?.action" @primary="emit('retry')" />
      <custom-page-status v-else-if="status" compact art="service" theme-class="care-state" :kind="status.kind || (status.action ? 'error' : 'empty')"
        :title="status.title" :primary="status.action" @primary="emit('retry')" />
      <view v-else-if="more" class="more" aria-role="button" @tap="emit('next')">加载更多</view>
    </view>
    <template v-else>
      <view v-if="groups.length" class="svctabs">
        <view v-for="tab in groups" :key="tab.id" class="svctab" aria-role="button" :aria-selected="category === tab.id" :class="{ on: category === tab.id }" @tap="emit('select', tab.id)">{{ tab.name }}</view>
      </view>
      <view class="svclist" :class="{ 'care-empty-slot': !!panelKind }">
        <view v-for="item in cards" :key="item.id" class="svcitem" hover-class="touch" aria-role="button" @tap="emit('service', item.id)">
          <image v-if="item.photo && !failedCover(item)" class="si" :key="item.photo" :src="item.photo" mode="aspectFill"
            lazy-load :data-photo="item.photo" @error="failed[item.id] = $event.currentTarget.dataset.photo" />
          <view v-else class="si bc-empty-photo cover-missing">暂无图片</view>
          <view class="svcinfo">
            <view class="svctitle">{{ item.name }}</view>
            <view v-if="item.summary" class="svcdesc">{{ item.summary }}</view>
            <view v-if="item.duration" class="svcdur"><image class="art" :src="careIcons.clock" />{{ item.duration }}{{ item.advance ? ' · ' + item.advance : '' }}</view>
            <view class="svcbot">
              <view class="svcpr"><text class="b">{{ item.price }}</text><text class="i">元{{ item.unit ? ' / ' + item.unit : '' }}</text></view>
              <view class="svcbook">{{ item.reason || item.browseOnly ? '查看说明' : '预约' }}</view>
            </view>
            <text v-if="item.reason" class="svcdesc">{{ item.reason }}</text>
          </view>
        </view>
        <custom-page-status v-if="panelKind" class="care-empty-slot" fill theme-class="care-state" :kind="panelKind" art="service"
          :title="status?.title || '此分类暂无服务'" :primary="status?.action" @primary="emit('retry')" />
        <custom-page-status v-else-if="status" compact art="service" theme-class="care-state" :kind="status.action ? 'error' : status.kind || 'empty'"
          :title="status.title" :primary="status.action" @primary="emit('retry')" />
        <view v-else-if="more" class="more" aria-role="button" @tap="emit('next')">加载更多</view>
      </view>
    </template>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    </template>
    <!-- #endif -->
  </view>
</template>

<style scoped>
.svctabs { display:flex; flex-wrap:wrap; min-height:44px; background:var(--care-rail, linear-gradient(180deg,#258365 0,#155746 9px,#104d40 100%)); box-shadow:inset 0 1px 0 rgba(255,230,180,.42); border-radius:14px 14px 0 0; overflow:hidden; margin:0 -12px 4px; }
.svctab { box-sizing:border-box; flex:1 0 auto; min-width:44px; max-width:100%; min-height:44px; padding:10px 6px; text-align:center; overflow-wrap:anywhere; display:flex; align-items:center; justify-content:center; font-size:15px; line-height:1.35; color:#fff; position:relative; z-index:1 }
.svctab.on { color:var(--care-link, #126349); font-weight:600; z-index:3; }
/* 斜面以分界线为中心向两侧各伸 6px，斜边始终落在文字的内边距里。 */
.svctab.on:before { content:""; position:absolute; top:0; right:-6px; bottom:0; left:-6px; background:#fff; clip-path:polygon(12px 0,100% 0,calc(100% - 12px) 100%,0 100%); z-index:-1; pointer-events:none }
.svctab:first-child.on:before { left:0; clip-path:polygon(0 0,100% 0,calc(100% - 12px) 100%,0 100%); }
.svctab:last-child.on:before { right:0; clip-path:polygon(12px 0,100% 0,100% 100%,0 100%); }
.svctab:only-child.on:before { left:0; right:0; clip-path:none; }
.svctab:after { content:""; position:absolute; bottom:5px; left:50%; width:20px; height:3px; border-radius:3px; background:var(--care-gold, #c99132); z-index:1; pointer-events:none; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.svctab.on:after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
.svctab:active { opacity:.72; }
.svclist { display:flex; flex-direction:column; }
.svcitem { display:flex; padding:13px 0; align-items:center; border-bottom:1px solid #ecf2ef; }
.svcitem .si { width:90px; height:90px; border-radius:10px; flex:none; }
.svcinfo { flex:1; min-width:0; margin-left:12px; }
.svctitle { font-size:16px; font-weight:600; }
.svcdesc { display:block; color:var(--care-muted); font-size:11px; margin-top:4px; line-height:1.5; }
.svcdur { display:flex; align-items:center; font-size:11px; color:#587164; margin-top:5px; }
.svcdur .art { width:12px; height:12px; margin-right:3px }
.svcbot { display:flex; justify-content:space-between; align-items:center; margin-top:6px; flex-wrap:wrap; }
.svcpr { color:var(--care-price); font-weight:600; white-space:nowrap }
.svcpr .b { font-size:19px }
.svcpr .i { font-size:11px; margin-left:3px; font-weight:400; }
.svcbook { font-size:12px; font-weight:600; color:white; background:var(--care-cta, linear-gradient(180deg,#258365,#104d40)); box-shadow:var(--care-cta-shadow, none); padding:7px 18px; border-radius:var(--care-button-radius, 999px); transition:transform .12s; }
.hothead { display:flex; align-items:baseline; padding:14px 2px 10px; }
.hothead .b { font-size:16px; font-weight:650; }
.bc-section { padding-top:0; padding-bottom:var(--care-gutter); }
.b { font-weight:700; }

.touch .svcbook { transform:scale(.97); }
@media (prefers-reduced-motion: reduce) { .svcbook { transition:none; } }
.svcitem:last-child { border:0; padding-bottom:6px; }
.all-services { margin-left:auto; font-size:12px; color:#765726; }
.more { color:var(--care-link); text-align:center; font-size:14px; line-height:44px; }
.svcinfo { overflow-wrap:anywhere; }
.svcdur .art { flex:none; }
.second-list { margin:0 var(--care-gutter, 20rpx); }
.categories { box-sizing:border-box; display:flex; flex-wrap:wrap; padding:3px 3px 0; background:linear-gradient(180deg,var(--care-accent) 0,var(--care-brand) 9px,var(--care-action) 100%); box-shadow:inset 0 1px 0 rgba(255,214,168,.55); color:white; border-radius:13px 13px 0 0; overflow:hidden; }
.category { box-sizing:border-box; flex:1 0 72px; min-width:0; display:flex; align-items:center; justify-content:center; min-height:44px; padding:10px 4px; border-radius:10px 10px 0 0; text-align:center; overflow-wrap:anywhere; font-size:15px; font-weight:600; line-height:1.35; position:relative; }
.category:not(.selected) { text-shadow:0 1px 1px rgba(131,53,12,.22); }
.category.selected { background:white; color:var(--care-link); }
.category::after { content:''; position:absolute; bottom:5px; left:50%; width:22px; height:3px; border-radius:3px; background:var(--care-accent); pointer-events:none; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.category.selected::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
.category:active { opacity:.72; }
.category.selected:active { opacity:1; }
@media (prefers-reduced-motion: reduce) {
  .svctab:after,.svctab.on:after,.category::after,.category.selected::after { transform:translateX(-50%); transition:none; }
}
.product { border-radius:16rpx; display:flex; position:relative; align-items:flex-start; padding:22rpx; gap:22rpx; min-height:244rpx; background:white; margin-top:var(--care-gutter, 20rpx); }
.categories + .product { margin-top:0; border-radius:0 0 16rpx 16rpx; min-height:264rpx; }
.photo { width:238rpx; height:200rpx; border-radius:10rpx; flex:none; }
.description { flex:1; min-width:0; align-self:stretch; display:flex; flex-direction:column; }
.name { display:flex; gap:6rpx; align-items:center; justify-content:space-between; font-size:30rpx; font-weight:650; color:#211f1d; line-height:48rpx; }
.duration,.summary { font-size:23rpx; color:var(--care-muted); font-weight:400; line-height:40rpx; }
.duration { flex:none; }
.summary { margin:4rpx 0 8rpx; }
.price { color:var(--care-price); font-size:38rpx; font-weight:650; margin-top:auto; line-height:56rpx; font-variant-numeric:tabular-nums; }
.reserve { position:absolute; bottom:22rpx; right:22rpx; background:var(--care-cta, var(--care-action, #bf4509)); box-shadow:var(--care-cta-shadow, none); color:white; border-radius:var(--care-button-radius, 9rpx); font-size:26rpx; text-align:center; width:180rpx; line-height:56rpx; transition:transform 110ms cubic-bezier(.2,.8,.2,1); }
.product.bc-press .reserve { transform:scale(.97); }
@media (prefers-reduced-motion: reduce) {
  .reserve { transition:none; }
  .product.bc-press .reserve { transform:none; }
}
.compact .categories { margin:20rpx 0 0; }
.compact .product { align-items:center; padding:18rpx 0; min-height:184rpx; margin:0; border-bottom:1px solid var(--care-border); border-radius:0; }
.compact .photo { width:150rpx; height:150rpx; }
.compact .reserve { position:static; flex:none; width:106rpx; line-height:70rpx; font-size:23rpx; }
.compact .summary { white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.compact .price { font-size:32rpx; line-height:42rpx; }
.compact .price .price-text { font-size:22rpx; }
.compact .unit { font-size:22rpx; color:var(--care-muted); margin-left:8rpx; font-weight:400; white-space:nowrap; }
.compact .name { line-height:1.35; overflow-wrap:anywhere; }
.compact .summary.reason { white-space:normal; }
.compact .bc-empty-photo { text-align:center; font-size:23rpx; overflow:hidden; }
.second-list .price { display:flex; align-items:baseline; flex-wrap:wrap; }
.second-list:not(.compact) .price { padding-right:184rpx; }
.second-list:not(.compact) .name { flex-wrap:wrap; }
@media (max-width:340px) {
  .duration,.summary { font-size:11px; }
  .compact .name { flex-wrap:wrap; }
}
/* #ifndef PEIZHEN_PREVIEW */
.second-list { overflow-wrap:anywhere; }
.second-list .price { overflow-wrap:anywhere; }
/* #endif */
/* 目录主状态白底面板。首页外边距沿用原值，专用页补齐上下留白。 */
.bc-section.empty-list { padding-bottom:0; }
.second-list.empty-list { margin-top:var(--care-gutter); }
.empty-list.compact { margin-bottom:var(--care-gutter); }
.empty-panel { background:white; border-radius:13px; overflow:hidden; }
.empty-list .empty-panel .categories { margin:0; }
</style>
