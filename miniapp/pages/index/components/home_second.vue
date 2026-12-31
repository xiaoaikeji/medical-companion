<script setup>
import { directoryPanelKind } from '@/utils/empty-directory.js'
import { computed } from 'vue'
import { careIcons } from '@/config/care-icons.js'
const props = defineProps({
  appName: String, banner: Object, entries: Array, packages: Array, category: [String, Number], scenarios: Array,
  location: Object, directory: Object, featured: Boolean,
  showRecruitment: Boolean, applied: Boolean,
})
const emit = defineEmits(['region', 'closeRegion', 'selectArea', 'service', 'promo', 'shortcut', 'plan', 'plans', 'gift', 'select', 'orders', 'retry', 'scenario', 'join', 'shared'])
const { statusBarHeight = 0, windowWidth } = uni.getWindowInfo()
const capsule = uni.getMenuButtonBoundingClientRect()
const navStyle = {
  paddingTop: statusBarHeight + 'px',
  paddingRight: (capsule.left ? windowWidth - capsule.left + 8 : 100) + 'px',
  height: Math.max(statusBarHeight + 44, (capsule.bottom || 0) + 6) + 'px',
}
// #ifdef PEIZHEN_PREVIEW
const lines = ['从取号到就诊取药，', '小艾陪您一路走！']
const shortcuts = computed(() => props.banner ? [
  { name:'陪诊师', icon:'advisor' },
  { name:'半天陪诊', icon:'clock', category:'accompany', project:props.banner?.project },
  { name:'代办服务', icon:'agency', category:'agency' },
  { name:'护理服务', icon:'care', category:'nursing' },
  { name:'长者陪伴', icon:'family', category:'sharedchild' },
] : [])
// #endif
// #ifndef PEIZHEN_PREVIEW
const shortcuts = computed(() => props.entries || [])
// #endif
const fillCatalog = computed(() => !!directoryPanelKind(props.directory))
</script>

<template>
  <view class="care-page care-second home-second" :class="{ 'care-empty-screen': fillCatalog }">
    <view class="second-nav" :style="navStyle">
      <view class="city-box"><custom-region second :location="location" @open="emit('region')" /></view>
      <text class="brand">{{ appName }}</text>
    </view>
    <slot />
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="banner || shortcuts.length" :class="{ mast: banner }">
      <view v-if="banner" class="cover" aria-role="button" hover-class="bc-press" @tap="emit('promo', banner.project)">
        <view class="headline">{{ lines[0] }}<view>{{ lines[1] }}</view></view>
        <view class="sign">{{ appName }}</view>
        <image mode="widthFix" class="guide" src="/static/care/guide.png" />
      </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="shortcuts.length">
    <!-- #endif -->
      <view v-if="shortcuts.length" class="shortcuts">
        <view v-for="item in shortcuts" :key="item.icon" class="shortcut" :class="item.icon" aria-role="button" hover-class="bc-press" @tap="emit('shortcut', item)">
          <view class="disc"><image :src="careIcons[item.icon]" class="glyph" mode="aspectFit" /></view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <text v-if="item.icon === 'advisor'" class="flag">可指定</text>
          <!-- #endif -->
          {{ item.name }}
        </view>
      </view>
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="packages.length" class="offers">
      <view class="offers-title" aria-role="button" @tap="emit('plans')">优惠套餐<text class="all-plans">查看全部 ›</text></view>
      <scroll-view scroll-x enhanced :show-scrollbar="false" class="rail">
        <view class="track">
          <view v-for="plan in packages" :key="plan.name" class="deal" hover-class="bc-press" aria-role="button" @tap="emit('plan', plan.name)">
            <image class="ticket" mode="aspectFill" :src="plan.photo" />
            <view class="plan-copy"><view class="plan-name">{{ plan.name }}</view>
              <text class="cost">¥{{ plan.price }}</text><text class="avg">{{ plan.hint }}</text>
            </view>
          </view>
        </view>
      </scroll-view>
      <view class="gift" aria-role="button" hover-class="bc-press" @tap="emit('gift')">
        <image class="box" src="/static/care/gift.png" mode="aspectFit" />
        <view><view class="gift-title"><text class="gift-brand">孝心卡</text> 温暖相伴</view>把就医陪伴送给牵挂的家人</view>
        <text class="send">查看赠卡</text>
      </view>
      <view class="support">
        <custom-consultation><view class="contact"><image class="contact-icon" src="/static/care/guide.png" mode="aspectFill" />客服</view></custom-consultation>
      </view>
    </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-home-links />
    <!-- #endif -->
    <custom-catalog home second :class="{ 'care-empty-slot': fillCatalog }" :category="category" :featured="featured" :directory="directory"
      @select="emit('select', $event)" @service="emit('service', $event)" @retry="emit('retry')" @orders="emit('orders')" />
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view class="footer">
      <picker class="scenario" aria-label="开发预览，切换地区和服务场景" :range="scenarios" @change="emit('scenario', $event.detail.value)">
        <view class="scenario-text">{{ appName }} · {{ banner ? banner.footer : '切换场景' }}</view>
      </picker>
      <view class="links">
        <text @tap="emit('shared')">长者陪伴</text>
        <text v-if="showRecruitment" @tap="emit('join')">{{ applied ? '查看入驻进度' : '服务人员入驻' }}</text>
        <view><custom-consultation>咨询客服</custom-consultation></view>
      </view>
    </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view class="help-footer">
      <view class="help-panel">
        <custom-consultation label="联系客服">
          <view class="help-entry" hover-class="bc-press">
            <image class="help-icon" src="/static/care/support.svg" mode="aspectFit" aria-hidden="true" />
            <text>联系客服</text>
          </view>
        </custom-consultation>
      </view>
    </view>
    <!-- #endif -->
    <custom-appearance-tab-bar current="/pages/index/index" />
    <custom-region panel second :location="location" @close="emit('closeRegion')" @select="emit('selectArea', $event)" />
  </view>
</template>

<style scoped>
.second-nav { position:sticky; top:0; z-index:6; display:flex; align-items:center; padding-left:20rpx; background:var(--care-brand, #ce500e); background-image:var(--care-hero, linear-gradient(180deg,#d85c16,#c84b0b)); color:white; gap:12rpx; }
.city-box { min-width:0; max-width:50%; }
.brand,.sign,.plan-name { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; font-weight:650; }
.brand { font-size:28rpx; }
.mast { background:linear-gradient(#c84b0b 32rpx,white 32rpx); }
.cover { position:relative; overflow:hidden; margin:0 var(--care-gutter); height:220rpx; border-radius:20rpx; color:#bd481d;
  background:radial-gradient(ellipse 115% 160% at 9% -19%,white 36%,#fcf8eb 57%,#fff4e3 60%,#fffaf1 61%,transparent 67%),linear-gradient(155deg,#fff 25%,#ffebcc 48%,#f2a45f 64%,#fff1d3 83%,white 97%);
  box-shadow:0 4rpx 12rpx #36180f33; }
.headline { position:absolute; top:35rpx; left:30rpx; font-size:39rpx; line-height:1.18; font-weight:750; color:#b5381d; }
.sign { position:absolute; bottom:10rpx; left:30rpx; max-width:52%; font-size:29rpx; transform:skew(-7deg); }
/* #ifndef PEIZHEN_PREVIEW */
.headline { font-size:35rpx; }
.sign { bottom:22rpx; max-width:58%; font-size:26rpx; }
/* #endif */
.guide { position:absolute; top:4rpx; right:78rpx; width:222rpx; }
.shortcuts { display:flex; margin:var(--care-gutter) 0; }
.shortcut { flex:1; position:relative; text-align:center; font-size:25rpx; color:#1c1b1b; font-weight:500; }
.disc { display:flex; justify-content:center; align-items:center; border-radius:50%; background:linear-gradient(180deg,var(--care-accent, #ef792b) 0,var(--care-brand, #ce500e) 34%,var(--care-action, #bf4509) 100%); box-shadow:var(--care-cta-shadow, 0 3px 8px rgba(173,57,10,.22)); width:87rpx; height:87rpx; margin:0 auto 19rpx; }
.shortcut.advisor .glyph { transform:translateY(7rpx); }
.glyph { width:50rpx; height:50rpx; filter:brightness(0) invert(1) drop-shadow(0 2rpx 2rpx #8f2e0666); }
.flag { position:absolute; top:35rpx; left:54rpx; border:1px solid #fff; border-radius:30rpx; color:white; font-size:16rpx; background:#db7029; padding:0 5rpx; }
/* #ifdef PEIZHEN_PREVIEW */
.offers { position:relative; padding-bottom:22rpx; }
.offers-title { display:flex; align-items:center; justify-content:space-between; height:68rpx; padding:0 var(--care-gutter); font-weight:650; font-size:29rpx; }
.all-plans { font-size:22rpx; font-weight:400; color:var(--care-muted); }
.rail { white-space:nowrap; }
.track { display:inline-flex; gap:14rpx; padding:0 var(--care-gutter); }
.deal { display:flex; flex:none; align-items:center; gap:10rpx; width:322rpx; height:114rpx; padding:10rpx; background:white; border-radius:16rpx; }
.ticket { flex:none; width:84rpx; height:84rpx; border-radius:8rpx; }
.plan-copy { flex:1; min-width:0; line-height:34rpx; }
.plan-name { font-size:24rpx; }
.cost { color:#9e4517; font-weight:600; font-size:25rpx; }
.avg { color:#69594d; margin-left:5rpx; font-size:19rpx; }
.gift { display:flex; align-items:center; padding:0 80rpx 0 8rpx; gap:16rpx; height:102rpx; margin:var(--care-gutter) var(--care-gutter) 0; background:linear-gradient(110deg,#fff7e7,#fbeadd 65%,#fff3d1); color:#57341f; font-size:21rpx; border-radius:12rpx; }
.box { width:80rpx; height:86rpx; transform:rotate(-13deg); }
.gift-title { color:#352820; font-weight:650; font-size:28rpx; }
.gift-title .gift-brand { color:#b46222; font-style:italic; font-size:32rpx; }
.send { margin-left:auto; background:#af5824; color:white; border-radius:30rpx; padding:5rpx 12rpx; }
.support { position:absolute; right:0; bottom:22rpx; }
.contact { width:82rpx; height:136rpx; border-radius:10rpx 0 0 10rpx; background:#fff5ec; color:#c04a0d; border:1px solid #f2cdad; font-size:24rpx; font-weight:600; display:flex; align-items:center; justify-content:center; flex-direction:column; }
.contact .contact-icon { width:60rpx; height:68rpx; }
/* #endif */
.footer { text-align:center; padding:74rpx 0 84rpx; color:#75736f; }
.scenario { font-weight:600; font-size:28rpx; }
.scenario .scenario-text, .links { line-height:44px; }
.links { display:flex; font-size:22rpx; justify-content:center; gap:25rpx; }
/* #ifndef PEIZHEN_PREVIEW */
.help-footer { padding:var(--care-gutter, 20rpx) var(--care-gutter, 20rpx) 24rpx; text-align:center; }
.help-panel { overflow:hidden; border-radius:16rpx; background:#fff; box-shadow:0 4rpx 16rpx rgba(112,62,26,.07); }
.help-entry { display:flex; align-items:center; justify-content:center; gap:8px; min-height:48px; color:var(--care-link, #a8400c); font-size:14px; line-height:20px; }
/* 滤镜先把图标压成黑色，再调成接近 --care-link 的深橙。 */
.help-icon { flex:none; width:18px; height:18px; filter:brightness(0) invert(26.6%) sepia(100%) saturate(528%) hue-rotate(-25deg); }
/* #endif */
.care-empty-screen .help-footer { padding:var(--care-gutter); }
</style>
