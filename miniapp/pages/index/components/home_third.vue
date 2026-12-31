<script setup>
import { computed, ref, watch } from 'vue'
// #ifndef PEIZHEN_PREVIEW
import { careIcons } from '@/config/care-icons.js'
// #endif

const props = defineProps({
  // #ifndef PEIZHEN_PREVIEW
  entries: Array,
  // #endif
  appName: String, banner: Object, scenarios: Array, showRecruitment: Boolean, applied: Boolean,
  region: String, regions: Array, provinces: Object, choosing: Boolean, unopened: String,
  status: Object, currentId: Number, notice: String,
  category: [String, Number], tabs: Array, cards: Array, failed: Boolean, loading: Boolean,
})
const emit = defineEmits([
  // #ifndef PEIZHEN_PREVIEW
  'shortcut',
  // #endif
  'choose', 'confirm', 'cancel', 'scenario', 'orders', 'select', 'service', 'retry',
  'prices', 'join', 'contact', 'plans', 'shared', 'people', 'feedback',
])
const title = computed(() => props.appName.length > 7 ? props.appName.slice(0, 6) + '…' : props.appName)
const canChoose = computed(() => props.regions.length > 1)
const failure = computed(() => props.failed || (props.status?.action && props.status.target !== 'areas'))
const fillCatalog = computed(() => !props.cards.length && !!(props.region || failure.value || props.loading && props.status))
const cityText = computed(() => props.region || props.unopened ||
  (props.status && (props.loading || failure.value) ? '服务地区' : canChoose.value ? '选城市' : '未开通'))
const missing = ref({})
watch(() => props.cards, () => { missing.value = {} })
</script>

<template>
  <view class="third-home care-palette-third" :class="{ 'care-empty-screen': fillCatalog }">
    <view class="nav"><custom-page-header :title="title" /></view>
    <view class="wash" :class="{ loading: loading && !failed && !status }">
      <view class="mast">
        <view class="city" :aria-role="canChoose ? 'button' : 'text'" :aria-label="cityText"
          hover-class="press" @tap="canChoose && emit('choose')">
          <view class="pin" /><text class="city-text">{{ cityText }}</text><view v-if="canChoose" class="caret" />
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <text class="wordmark">{{ appName }}</text>
        <!-- #endif -->
        <view v-if="regions.length" class="prices" aria-role="button" hover-class="press" @tap="emit('prices')"><text class="coin">¥</text>服务价格</view>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <template v-if="banner">
        <swiper class="carousel" :circular="showRecruitment" :duration="280">
          <swiper-item v-if="showRecruitment">
            <view class="poster recruit" aria-role="button" hover-class="press" @tap="emit('join')">
              <view class="ribbon" />
              <image class="guide" src="/static/care/guide.png" mode="aspectFit" />
              <view class="poster-copy">
                <view class="lead">小艾陪诊师</view>
                <view class="accent">{{ applied ? '申请进度' : '入驻申请' }}</view>
                <view class="subtitle">{{ applied ? '查看本次申请进度' : '了解要求 · 提交资料' }}</view>
              </view>
              <view class="seal">{{ applied ? '查看' : '加入' }}</view>
            </view>
          </swiper-item>
          <swiper-item>
            <view class="poster family" aria-role="button" hover-class="press" @tap="emit('shared')">
              <image class="family-art" mode="aspectFill" src="/static/care/shared.png" />
              <view class="family-copy">为家人预约<view class="family-accent">长者陪伴</view></view>
              <view class="seal">查看</view>
            </view>
          </swiper-item>
        </swiper>
        <view class="quick">
          <view class="entry contact" hover-class="press" aria-role="button" @tap="emit('contact')">
            <image class="entry-icon" src="/static/care/c-chat.svg" />在线咨询<text class="entry-desc">联系平台</text>
          </view>
          <view class="entry plan" hover-class="press" aria-role="button" @tap="emit('plans')">
            <image class="entry-icon" src="/static/care/c-plan.svg" />服务套餐<text class="entry-desc">按需选卡</text>
          </view>
          <view class="entry elder" hover-class="press" aria-role="button" @tap="emit('shared')">
            <image class="entry-icon" src="/static/care/c-elder.svg" />长者陪伴<text class="entry-desc">上门与探访</text>
          </view>
          <view class="entry advisor" hover-class="press" aria-role="button" @tap="emit('people')">
            <image class="entry-icon" src="/static/care/c-advisor.svg" />陪诊师<text class="entry-desc">按专长选人</text>
          </view>
        </view>
      </template>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <slot />
      <view v-if="entries && entries.length" class="quick">
        <view v-for="item in entries" :key="item.icon" class="entry" aria-role="button" hover-class="press" @tap="emit('shortcut', item)">
          <view class="shortcut-icon"><image :src="careIcons[item.icon]" mode="aspectFit" /></view>{{ item.name }}
        </view>
      </view>
      <!-- #endif -->
    </view>
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-home-links :has-directory="!!regions.length" />
    <!-- #endif -->
    <view class="catalog" :class="{ 'care-empty-slot': fillCatalog }">
      <view v-if="notice" class="empty sub">{{ notice }}</view>
      <view v-if="tabs.length" class="choices" role="tablist">
        <view v-for="tab in tabs" :key="tab.id" class="choice" :class="{ active: tab.id === category }"
          aria-role="tab" :aria-selected="tab.id === category" hover-class="press" @tap="emit('select', tab.id)">
          <image v-if="tab.id === category" class="curve" src="/static/care/c-curve.svg" />
          <text class="choice-label">{{ tab.name }}</text>
        </view>
      </view>
      <custom-page-status v-if="loading && status" class="care-empty-slot care-empty-surface"
        :class="{ 'under-tabs': tabs.length }" fill theme-class="care-state" kind="loading" :title="status.title" />
      <custom-page-status v-else-if="failure" :fill="fillCatalog" :compact="!fillCatalog"
        :class="{ 'care-empty-slot': fillCatalog, 'care-empty-surface': fillCatalog, 'under-tabs': tabs.length }"
        theme-class="care-state" :kind="status?.kind || 'error'" art="service"
        :title="status ? status.title : '服务加载失败'" :description="status ? '' : '暂时无法读取服务项目'"
        :primary="status ? status.action : '重新加载'" @primary="emit('retry')" />
      <view v-else-if="!region" class="empty">
        <image class="town" src="/static/care/c-city.svg" />
        <view>{{ status ? status.title : unopened ? unopened + '暂未开通服务' : canChoose ? '请选择服务城市' : '暂无可预约地区' }}</view>
        <view v-if="canChoose" class="sub"><view v-if="unopened" class="pin" />{{ unopened || '按实际服务地点选择' }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-else class="sub">已预约的订单仍可查看</view>
        <!-- #endif -->
        <view v-if="canChoose" class="action switch" aria-role="button" hover-class="press"
          @tap="emit('choose')">{{ unopened ? '切换城市' : '选择城市' }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-else class="action orders" aria-role="button" hover-class="press" @tap="emit('orders')">查看订单</view>
        <!-- #endif -->
      </view>
      <view v-else-if="loading" class="empty sub">正在加载服务…</view>
      <custom-page-status v-else-if="!cards.length" class="care-empty-slot care-empty-surface"
        :class="{ 'under-tabs': tabs.length }" fill theme-class="care-state" kind="empty" art="service"
        :title="status ? status.title : '此分类暂无服务'" :primary="canChoose ? '切换城市' : ''" @primary="emit('choose')" />
      <template v-else>
        <view v-for="item in cards" :key="item.id" class="product" aria-role="button"
          hover-class="press" @tap="emit('service', item.id)">
          <image v-if="item.photo && missing[item.id] !== item.photo" class="photo" mode="aspectFill" :src="item.photo"
            :key="item.photo" :data-photo="item.photo" @error="missing[item.id] = $event.currentTarget.dataset.photo" />
          <view v-else class="photo bc-empty-photo cover-missing">暂无图片</view>
          <view class="info">
            <view class="name">{{ item.name }}</view>
            <view v-if="item.reason || item.summary" class="summary" :class="{ restricted: item.reason }">{{ item.reason || item.summary }}</view>
            <view v-if="item.duration && !item.perVisit" class="duration"><view class="clock" />{{ item.duration }}</view>
            <view class="amount">
              <view class="price">{{ item.price }}<text class="price-unit">元{{ item.unit ? '/' + item.unit : '' }}</text></view>
              <view class="reserve" :class="{ unavailable: item.reason }">
                <!-- #ifdef PEIZHEN_PREVIEW -->
                {{ item.reason ? '查看说明' : '预约' }}
                <!-- #endif -->
                <!-- #ifndef PEIZHEN_PREVIEW -->
                查看说明
                <!-- #endif -->
              </view>
            </view>
          </view>
        </view>
      </template>
    </view>

    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view class="foot">
      <view class="motto">{{ appName }}<text v-if="banner"> · {{ banner.footer }}</text></view>
      <view v-if="!status || appName" class="links">
        <text class="link-item" aria-role="button" @tap="emit('orders')">我的订单</text>
        <text v-if="showRecruitment" class="link-item" aria-role="button" @tap="emit('join')">{{ applied ? '入驻进度' : '申请入驻' }}</text>
        <text class="link-item" aria-role="button" @tap="emit('feedback')">意见反馈</text>
      </view>
      <picker :range="scenarios" @change="emit('scenario', $event.detail.value)">
        <view class="lab">开发预览 · 切换场景</view>
      </picker>
    </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view class="help-footer">
      <view class="help-panel">
        <view class="help-side">
          <custom-consultation label="联系客服">
            <view class="help-entry" hover-class="press">
              <image class="help-icon" src="/static/care/support.svg" mode="aspectFit" aria-hidden="true" />
              <text>联系客服</text>
            </view>
          </custom-consultation>
        </view>
        <template v-if="!status || appName">
          <view class="help-divider" aria-hidden="true" />
          <view class="help-side help-entry" hover-class="press" aria-role="button" aria-label="意见反馈"
            @tap="emit('feedback')">
            <view class="help-bubble" aria-hidden="true" />
            <text>意见反馈</text>
          </view>
        </template>
      </view>
    </view>
    <!-- #endif -->
    <custom-appearance-tab-bar current="/pages/index/index" />
    <custom-region-third :current-id="currentId" :choosing="choosing" :region="region" :regions="regions" :provinces="provinces"
      @cancel="emit('cancel')" @confirm="emit('confirm', $event)" />
  </view>
</template>

<style scoped>
.third-home {
  --care-gutter:24rpx;
  --ocean:#53bfc1;
  --orange:#e77938;
  --ink:#282e32;
  --muted:#687177;
  --mist:linear-gradient(110deg,#59c7a0,#58c6ce);
  --shadow:0 6rpx 27rpx rgba(53,82,89,.065);
  color:var(--ink);
  background:#f4f6f7;
  min-height:100vh;
  font-size:28rpx;
  line-height:1.45;
}
.nav { position:sticky; top:0; z-index:20; background:#fff; }
.wash { padding:0 var(--care-gutter) var(--care-gutter); background:linear-gradient(180deg,rgba(26,176,196,.15),rgba(25,146,142,.1) 50%,rgba(25,146,142,0)) #fff; }
.wash.loading { min-height:578rpx; }
.mast { display:grid; grid-template-columns:1fr 1.15fr 1fr; align-items:center; height:116rpx; }
.wordmark { font-size:37rpx; letter-spacing:-1rpx; font-weight:850; text-align:center; }
.city,.prices { display:flex; align-items:center; font-size:27rpx; min-width:0; min-height:44px; color:#1f282e; }
.city .city-text,.wordmark,.summary { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.caret { flex:none; border:7rpx solid transparent; border-bottom:0; border-top:10rpx solid; margin-left:8rpx; }
.pin { flex:none; width:.68em; height:.68em; position:relative; border:.085em solid; border-radius:60% 60% 60% 15%; transform:rotate(-45deg); margin:-.12em .38em 0 .12em; }
.pin::after { content:''; position:absolute; inset:22%; border:.08em solid; border-radius:50%; }
.prices { justify-content:flex-end; padding-right:18rpx; }
.coin { width:24rpx; height:24rpx; margin-right:7rpx; border:2rpx solid; background:#fff080; box-sizing:border-box; border-radius:50%; display:flex; align-items:center; justify-content:center; font-size:17rpx; font-weight:700; }

.carousel { height:181rpx; border-radius:19rpx; overflow:hidden; box-shadow:0 5rpx 23rpx #355e711e; }
.poster { position:relative; width:100%; height:100%; overflow:hidden; border-radius:19rpx; background:linear-gradient(114deg,#ffd29b,#fff3dc 50%,#fce5d2); }
.poster::before { position:absolute; content:''; inset:0 0 0 67%; background:radial-gradient(#ffc979 1.5rpx,transparent 2rpx) 0 0/14rpx 14rpx; opacity:.36; transform:rotate(-15deg); }
.ribbon { position:absolute; bottom:-125rpx; left:-178rpx; width:490rpx; height:215rpx; border-radius:50%; transform:rotate(13deg); background:linear-gradient(100deg,#ff7849,#ffb43a); }
.guide { width:230rpx; height:220rpx; position:absolute; left:-6rpx; top:2rpx; transform:scaleX(-1); }
.poster-copy,.family-copy { position:absolute; left:29%; width:47%; text-align:center; top:12rpx; font-size:49rpx; font-weight:900; line-height:1.11; color:#271b1b; transform:rotate(-3deg) skewX(-9deg); }
.lead,.accent { -webkit-text-stroke:1.2rpx currentColor; text-shadow:-4rpx 0 #fff,4rpx 0 #fff,0 -4rpx #fff,0 4rpx #fff,3rpx 3rpx #fff,-3rpx -3rpx #fff,-3rpx 3rpx #fff,3rpx -3rpx #fff; }
.accent { color:#ee693b; letter-spacing:4rpx; font-size:51rpx; }
.subtitle { font-size:max(10px,20rpx); color:#914322; font-weight:500; margin-top:11rpx; transform:skewX(9deg) rotate(3deg); }
.seal { position:absolute; right:29rpx; top:30rpx; height:119rpx; width:119rpx; display:flex; align-items:center; justify-content:center; font-size:39rpx; font-style:italic; font-weight:800; border-radius:50%; background:linear-gradient(145deg,#ff9346,#ef6136); color:#fff9e9; box-shadow:0 6rpx 17rpx #c1541e50,inset 0 3rpx 3rpx #ffe6a0; }
.family-art { width:39%; height:100%; mask-image:linear-gradient(90deg,#000 67%,transparent); }
.family-copy { left:34%; width:41%; font-size:40rpx; top:39rpx; }
.family-copy .family-accent { color:#d46031; font-size:46rpx; }
.quick { display:flex; margin:0 -8rpx; padding:var(--care-gutter) 0 0; }
.entry { flex:1; min-width:0; display:flex; flex-direction:column; align-items:center; font-size:27rpx; line-height:38rpx; font-weight:600; text-align:center; }
.entry .entry-icon { width:96rpx; height:96rpx; margin-bottom:22rpx; }
.entry .entry-desc { color:#60686d; font-size:max(11px,23rpx); font-weight:400; line-height:34rpx; margin-top:5rpx; }

.catalog { padding:0 var(--care-gutter); background:linear-gradient(#fff,#f4f6f7 295rpx); }
.choices { display:flex; background:var(--care-rail); height:max(44px,84rpx); border-radius:20rpx 20rpx 0 0; overflow-x:auto; overflow-y:hidden; box-shadow:inset 0 1px 0 rgba(190,249,255,.48),0 -4rpx 20rpx #2747430d; }
.choice { flex:1; min-width:max-content; padding:0 10rpx; color:white; display:flex; align-items:center; justify-content:center; font-size:max(15px,31rpx); font-weight:500; white-space:nowrap; position:relative; }
.choice .choice-label { position:relative; }
/* #ifndef PEIZHEN_PREVIEW */
.choices { overflow-x:auto; }
.choice { min-width:max-content; padding:0 10rpx; }
.summary { overflow-wrap:anywhere; }
.shortcut-icon { display:flex; align-items:center; justify-content:center; width:86rpx; height:86rpx; margin-bottom:16rpx;
  border-radius:32rpx; background:linear-gradient(180deg,var(--care-accent) 0,var(--care-brand) 45%,var(--care-action) 100%); box-shadow:var(--care-cta-shadow); transition:transform 110ms cubic-bezier(.2,.8,.2,1); }
.entry.press .shortcut-icon { transform:scale(.95); }
.shortcut-icon image { width:48rpx; height:48rpx; filter:brightness(0) invert(1); }
/* #endif */
.active { color:var(--care-link); font-weight:650; }
.curve { width:100%; height:100%; position:absolute; inset:0; }
.active:first-child::before,.active:last-child::before { position:absolute; content:''; background:white; width:50%; height:100%; top:0; }
.active:first-child::before { left:0; }
.active:last-child::before { right:0; }
.choice::after { content:''; position:absolute; bottom:5px; left:50%; width:20px; height:3px; border-radius:3px; background:var(--care-link); pointer-events:none; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.choice.active::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
@media (prefers-reduced-motion: reduce) {
  .choice::after,.choice.active::after { transform:translateX(-50%); transition:none; }
}
.product,.empty { border-radius:0 0 20rpx 20rpx; background:#fff; box-shadow:var(--shadow, 0 4rpx 16rpx #26444f0c); }
.product { display:flex; align-items:center; padding:32rpx; gap:26rpx; }
.product + .product { margin-top:var(--care-gutter); border-radius:20rpx; }
.photo { width:204rpx; height:204rpx; flex:none; border-radius:25rpx; background:#eaf5f6; }
.info { min-width:0; flex:1; display:flex; flex-direction:column; min-height:204rpx; }
.name { font-size:35rpx; font-weight:650; line-height:49rpx; overflow-wrap:anywhere; }
.summary { color:var(--care-muted); font-size:27rpx; line-height:39rpx; margin-top:4rpx; }
.restricted { white-space:normal; color:#9b5b2f; }
.duration { display:flex; align-items:center; gap:9rpx; line-height:40rpx; margin:4rpx 0; font-size:26rpx; color:var(--care-muted); }
.clock { width:22rpx; height:22rpx; border-radius:50%; background:var(--care-accent); position:relative; }
.clock::before,.clock::after { position:absolute; content:''; width:2rpx; height:7rpx; background:#fff; left:10rpx; bottom:10rpx; }
.clock::after { transform-origin:bottom; transform:rotate(126deg); }
.amount { margin-top:auto; display:flex; gap:6rpx; align-items:flex-end; justify-content:space-between; flex-wrap:wrap; }
.price { color:var(--care-price); font-size:44rpx; line-height:1.2; font-weight:500; }
.price .price-unit { font-size:25rpx; margin-left:4rpx; font-weight:500; }
.reserve { border-radius:var(--care-button-radius, 999px); min-width:145rpx; text-align:center; font-size:27rpx; font-weight:550; line-height:64rpx; color:#fff; background:var(--care-cta, var(--care-action, #087772)); box-shadow:var(--care-cta-shadow, none); transition:transform 110ms cubic-bezier(.2,.8,.2,1); }
.unavailable { color:#277c80; background:#e5f8f7; box-shadow:none; font-size:24rpx; }
.product.press .reserve { transform:scale(.97); }
.empty { text-align:center; font-size:37rpx; font-weight:600; color:#61676a; padding:44rpx 30rpx 78rpx; }
.town { display:block; width:150rpx; height:150rpx; margin:0 auto 42rpx; }
.sub { display:flex; justify-content:center; align-items:center; color:#788388; font-weight:400; font-size:30rpx; margin-top:40rpx; }
.empty.sub { margin:0; min-height:200rpx; }
.action { min-height:44px; display:flex; align-items:center; justify-content:center; background:var(--care-cta, var(--care-action, #087772)); box-shadow:var(--care-cta-shadow, none); color:white; border-radius:var(--care-button-radius, 999px); font-size:34rpx; width:69%; margin:60rpx auto 0; line-height:88rpx; transition:transform 110ms cubic-bezier(.2,.8,.2,1); }
.action.press { transform:scale(.985); }
@media (prefers-reduced-motion: reduce) {
  .reserve,.action,.shortcut-icon { transition:none; }
  .product.press .reserve,.action.press,.entry.press .shortcut-icon { transform:none; }
}
.foot { text-align:center; padding:50rpx 26rpx 24rpx; color:#707e84; font-size:max(11px,22rpx); }
.motto { font-size:26rpx; font-weight:600; color:#73868c; }
.links,.lab { display:flex; align-items:center; justify-content:center; }
.links .link-item { padding:0 22rpx; min-height:42px; display:flex; align-items:center; }
.links .link-item + .link-item::before { content:''; margin-left:-22rpx; margin-right:22rpx; height:20rpx; border-left:1px solid #cfd4d6; }
.lab { min-height:40px; }
.press { opacity:.72; }
/* #ifndef PEIZHEN_PREVIEW */
.mast { grid-template-columns: 1fr auto; height: 88rpx; }
.help-footer { padding:var(--care-gutter) var(--care-gutter) 24rpx; text-align:center; }
.help-panel { display:flex; align-items:center; overflow:hidden; border-radius:32rpx; background:#fff; box-shadow:var(--shadow, 0 4rpx 16rpx #26444f0c); }
.help-side { flex:1; min-width:0; }
.help-entry { display:flex; align-items:center; justify-content:center; gap:8px; min-height:48px; color:var(--care-link); font-size:14px; line-height:20px; }
/* 滤镜先把图标压成黑色，再调成 --care-link 的青色。 */
.help-icon { flex:none; width:18px; height:18px; filter:brightness(0) invert(27.5%) sepia(100%) saturate(364%) hue-rotate(130deg); }
.help-divider { flex:none; width:1px; height:20px; background:#dbe5e7; }
.help-bubble { flex:none; position:relative; box-sizing:border-box; width:17px; height:14px; margin-bottom:2px; border:1.5px solid; border-radius:6px; }
.help-bubble::after { content:''; position:absolute; left:2px; bottom:-4px; box-sizing:border-box; width:5px; height:4px; border-left:1.5px solid; border-bottom:1.5px solid; background:#fff; transform:skewY(-40deg); }
/* #endif */
.care-empty-screen .catalog { background:transparent; }
.under-tabs { border-top-left-radius:0; border-top-right-radius:0; }
.care-empty-screen .help-footer { padding:var(--care-gutter); }
</style>
