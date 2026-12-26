<script setup>
// #ifdef PEIZHEN_PREVIEW
import { careIcons } from '@/config/care-icons.js'
import { computed, ref, watch } from 'vue'
import { catalog, error, region, regions, sheet } from '@/store/catalog.js'
import { serviceCards } from '@/utils/catalog.js'
const props = defineProps({ category: String, home: Boolean, second: Boolean, featured: Boolean, focus: Object })
const emit = defineEmits(['select', 'service', 'retry', 'orders'])
const layout = computed(() => props.second ? (props.home ? 'second-list' : 'second-list compact') : 'bc-section')
const failed = ref({})
watch(catalog, () => { failed.value = {} })
const cards = computed(() => serviceCards(catalog.value, props.category, region.value))
const tabs = computed(() => (catalog.value?.categories || []).filter(t => !props.home || t.id !== 'agency'))
const visibleCards = computed(() => {
  if (props.focus?.project) return cards.value.filter(item => item.id === props.focus.project)
  const featured = props.featured && cards.value.find(item => item.id === 'elder-care')
  return featured ? [featured] : cards.value
})
// #endif
// #ifndef PEIZHEN_PREVIEW
defineProps({ home: Boolean, category: Number, tabs: Array, cards: Array, status: Object, more: Boolean })
const layout = 'bc-section directory'
const emit = defineEmits(['select', 'service', 'retry', 'next'])
// #endif
</script>

<template>
  <view :class="layout">
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="home && !second" class="hothead"><text class="b">热门服务</text><text class="span">专业陪诊师陪同就医</text></view>
    <custom-page-status v-if="error" compact theme-class="care-state" kind="error" title="服务加载失败"
      description="暂时无法获取服务项目，请稍后重试" primary="重新加载" @primary="emit('retry')" />
    <custom-page-status v-else-if="!region && regions.length" compact theme-class="care-state" kind="empty"
      title="请选择服务地区" description="选择就医地点所在的城市，查看当地服务" primary="选择地区" @primary="sheet = true" />
    <custom-page-status v-else-if="!region" compact theme-class="care-state" kind="empty" title="暂无可预约地区"
      description="已预约的服务仍可在订单中查看" primary="查看订单" @primary="emit('orders')" />
    <view v-else-if="!catalog" class="care-message">正在加载服务…</view>
    <view v-else-if="second">
      <view v-if="!focus" class="categories">
        <view v-for="tab in tabs" :key="tab.id" class="category" :class="{ selected: category === tab.id }"
          aria-role="button" :aria-selected="category === tab.id" @tap="emit('select', tab.id)">{{ tab.name }}</view>
      </view>
      <view v-for="item in visibleCards" :key="item.id" class="product" hover-class="bc-press"
        aria-role="button" @tap="emit('service', item.id)">
        <image v-if="item.photo && !failed[item.id]" class="photo" :src="item.photo" mode="aspectFill" @error="failed[item.id] = true" />
        <view v-else class="photo bc-empty-photo">{{ item.name }}</view>
        <view class="description">
          <view class="name">{{ item.name }}<text v-if="home" class="duration">{{ item.duration }}</text></view>
          <view class="summary" :class="{ reason: item.reason }">{{ item.reason || item.summary }}</view>
          <view class="price">¥{{ item.price.toFixed(2) }}<text v-if="!home">/{{ item.unit }}</text><text v-if="!home" class="unit">{{ item.duration }}</text></view>
        </view>
        <view class="reserve">{{ item.reason ? '查看说明' : home ? '立即预约' : '预约' }}</view>
      </view>
      <custom-page-status v-if="!visibleCards.length" compact theme-class="care-state" kind="empty"
        title="此分类暂无服务" description="试试其他分类，或切换服务地区" />
    </view>
    <view v-else>
      <view class="svctabs">
        <view v-for="tab in catalog.categories" :key="tab.id" class="svctab" aria-role="button" :aria-selected="category === tab.id" :class="{ on: category === tab.id }" @tap="emit('select', tab.id)">{{ tab.name }}</view>
      </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="home" class="hothead">
      <text class="b">服务项目</text>
      <view class="all-services" aria-role="button" @tap="emit('select', null)">全部服务 ›</view>
    </view>
    <view v-if="tabs.length" class="svctabs filters">
      <view v-if="!home" class="svctab filter" :class="{ on: !category }" aria-role="button"
        :aria-selected="!category" @tap="emit('select', null)">全部</view>
      <view v-for="tab in tabs" :key="tab.id" class="svctab filter" :class="{ on: category === tab.id, shortcut: home }"
        aria-role="button" :aria-selected="!home && category === tab.id" @tap="emit('select', tab.id)">{{ tab.name }}</view>
    </view>
    <!-- #endif -->
      <view class="svclist">
        <view v-for="item in cards" :key="item.id" class="svcitem" hover-class="touch" aria-role="button" @tap="emit('service', item.id)">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <image v-if="item.photo && !failed[item.id]" class="si" :src="item.photo" mode="aspectFill" lazy-load @error="failed[item.id] = true" />
          <view v-else class="si bc-empty-photo">暂无图片</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <image class="si" :src="item.locationType === 'home' ? '/static/services/home.svg' : '/static/services/hospital.svg'"
            mode="aspectFill" :aria-label="item.locationType === 'home' ? '上门' : '到院'" />
          <!-- #endif -->
          <view class="svcinfo">
            <view class="svctitle">{{ item.name }}</view>
            <view v-if="item.summary" class="svcdesc">{{ item.summary }}</view>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <view v-if="item.duration" class="svcdur"><image class="art" :src="careIcons.clock" />{{ item.duration }}{{ item.advance ? ' · ' + item.advance : '' }}</view>
            <view class="svcbot">
              <view class="svcpr"><text class="b">{{ item.price }}</text><text class="i">元 / {{ item.unit }}</text></view>
              <view class="svcbook">{{ item.reason ? '查看说明' : '预约' }}</view>
            </view>
            <text v-if="item.reason" class="svcdesc">{{ item.reason }}</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <view class="svcdur"><image class="art" src="/static/services/clock.svg" />{{ item.duration }}{{ item.advance ? ' · ' + item.advance : '' }}</view>
            <view class="svcbot">
              <view class="svcpr">¥<text class="b">{{ item.price }}</text><text v-if="item.original" class="original">¥{{ item.original }}</text></view>
              <view class="svcbook">查看详情 ›</view>
            </view>
            <!-- #endif -->
          </view>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <custom-page-status v-if="!cards.length" compact theme-class="care-state" kind="empty"
          title="此分类暂无服务" description="试试其他分类，或切换服务地区" />
        <!-- #endif -->
      </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="status" class="notice" role="status">
      <text>{{ status.title }}</text>
      <text v-if="status.action" class="link" aria-role="button" @tap="emit('retry')">{{ status.action }}</text>
    </view>
    <view v-else-if="more" class="link" aria-role="button" @tap="emit('next')">加载更多</view>
    <!-- #endif -->
  </view>
</template>

<style scoped>
.svctabs { display:flex; height:44px; background:linear-gradient(135deg,#19765a,#17674f); border-radius:14px 14px 0 0; overflow:hidden; margin:0 -12px 4px; }
.svctab { flex:1; display:flex; align-items:center; justify-content:center; font-size:13px; color:#fff; position:relative; z-index:1 }
.svctab.on { color:#16614d; font-weight:600; z-index:3; }
.svctab.on:before { content:""; position:absolute; inset:0; background:#fff; clip-path:polygon(14% 0,100% 0,86% 100%,0 100%); z-index:-1 }
.svctab:first-child.on:before { clip-path:polygon(0 0,100% 0,86% 100%,0 100%); }
.svctab:last-child.on:before { clip-path:polygon(14% 0,100% 0,100% 100%,0 100%); }
.svctab:only-child.on:before { clip-path:none; }
.svctab.on:after { content:""; position:absolute; bottom:6px; left:32%; width:36%; height:2px; background:#0E9B88; border-radius:2px; z-index:1 }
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
.svcbook { font-size:12px; font-weight:600; color:white; background:linear-gradient(135deg,#19785a,#145e49); padding:7px 18px; border-radius:18px; transition:transform .12s; }
.hothead { display:flex; align-items:baseline; padding:14px 2px 10px; }
.hothead .b { font-size:16px; font-weight:650; }
.hothead .span { font-size:11px; color:#63796b; margin-left:8px; }
.bc-section { padding-top:0; padding-bottom:var(--care-gutter); }
.b { font-weight:700; }

.touch .svcbook { transform:scale(.97); }
@media (prefers-reduced-motion: reduce) { .svcbook { transition:none; } }
.svcitem:last-child { border:0; padding-bottom:6px; }
/* #ifndef PEIZHEN_PREVIEW */
.directory { background:var(--care-card); border-radius:var(--care-radius); box-shadow:var(--care-shadow); margin:10px var(--care-gutter); padding:0 var(--care-gutter) 10px; overflow-wrap:anywhere; }
.directory .hothead { justify-content:space-between; align-items:center; padding:3px 2px; }
.all-services { display:flex; align-items:center; color:#765726; font-size:13px; min-height:44px; }
.directory .svctabs { height:auto; flex-wrap:wrap; }
.directory .filter { min-height:44px; flex:1 1 25%; padding:9px 12px 11px; text-align:center; line-height:1.4; box-sizing:border-box; }
.directory .shortcut::after { content:'›'; margin-left:5px; }
.directory .svcdesc { font-size:12px; display:-webkit-box; -webkit-box-orient:vertical; -webkit-line-clamp:2; overflow:hidden; }
.directory .svcdur,.original { font-size:12px; }
.directory .svcdur .art { flex:none; }
.directory .svcpr { display:flex; align-items:baseline; flex-wrap:wrap; white-space:normal; }
.directory .svcbot { gap:6px; }
.directory .svcbook { padding:7px 13px; }
.original { margin-left:6px; text-decoration:line-through; color:#697870; font-weight:400; }
.notice,.link { display:flex; justify-content:center; align-items:center; min-height:44px; gap:12px; font-size:14px; color:#576660; }
.link { font-weight:600; color:#14664f; }
@media (max-width:340px) {
  .directory .filter { padding-inline:10px; font-size:12px; }
  .directory .si { width:76px; height:76px; }
  .directory .svcinfo { margin-left:9px; }
  .directory .svcbook { padding:7px 9px; }
  .directory .svcdur { font-size:11px; }
}
/* #endif */
/* #ifdef PEIZHEN_PREVIEW */
.second-list { margin:0 20rpx; }
.categories { display:flex; background:var(--care-brand); color:white; border-radius:16rpx 16rpx 0 0; overflow:hidden; }
.category { flex:1; display:flex; align-items:center; justify-content:center; min-height:84rpx; font-size:28rpx; position:relative; }
.category.selected { background:white; color:var(--care-brand); font-weight:650; }
.category.selected::after { content:''; position:absolute; bottom:0; left:42%; width:16%; height:5rpx; border-radius:4rpx; background:currentColor; }
.product { border-radius:16rpx; display:flex; position:relative; align-items:flex-start; padding:22rpx; gap:22rpx; min-height:244rpx; background:white; margin-top:22rpx; }
.categories + .product { margin-top:0; border-radius:0 0 16rpx 16rpx; min-height:264rpx; }
.photo { width:238rpx; height:200rpx; border-radius:10rpx; flex:none; }
.description { flex:1; min-width:0; align-self:stretch; display:flex; flex-direction:column; }
.name { display:flex; gap:6rpx; align-items:center; justify-content:space-between; font-size:30rpx; font-weight:650; color:#211f1d; line-height:48rpx; }
.duration,.summary { font-size:23rpx; color:var(--care-muted); font-weight:400; line-height:40rpx; }
.duration { flex:none; }
.summary { margin:4rpx 0 8rpx; }
.price { color:var(--care-price); font-size:38rpx; font-weight:650; margin-top:auto; line-height:56rpx; font-variant-numeric:tabular-nums; }
.reserve { position:absolute; bottom:22rpx; right:22rpx; background:var(--care-action); color:white; border-radius:8rpx; font-size:26rpx; text-align:center; width:180rpx; line-height:56rpx; }
.compact .categories { margin:20rpx 0; border-radius:12rpx; }
.compact .category { font-size:25rpx; }
.compact .product { align-items:center; padding:18rpx 0; min-height:184rpx; margin:0; border-bottom:1px solid var(--care-border); border-radius:0; }
.compact .photo { width:150rpx; height:150rpx; }
.compact .reserve { position:static; flex:none; width:106rpx; line-height:70rpx; font-size:23rpx; }
.compact .summary { white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.compact .price { font-size:32rpx; line-height:42rpx; }
.compact .price text { font-size:22rpx; }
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
/* #endif */
</style>
