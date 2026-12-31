<script setup>
import { reactive, ref } from 'vue'

defineProps({ city: String, canPick: Boolean, rows: { type: Array, required: true } })
const emit = defineEmits(['region', 'visit'])
const heroFailed = ref(false)
const failed = reactive({})
function photoError({ currentTarget }) {
  const { id, photo } = currentTarget.dataset
  failed[id] = photo
}
const hasPrice = price => Number.isFinite(price) && price >= 0
</script>

<template>
  <view class="shared-list">
    <view class="hero" :class="{ plain: heroFailed }">
      <image v-if="!heroFailed" class="hero-img" src="/static/care/shared.png" mode="aspectFill"
        aria-hidden="true" @error="heroFailed = true" />
      <view class="hero-body">
        <view class="hero-title">为家中长者<view>预约陪伴</view></view>
        <view class="hero-sub">谈心 · 兴趣陪练 · 探访</view>
      </view>
    </view>
    <view class="card location">
      <view class="city-row" :aria-role="canPick ? 'button' : 'text'" :hover-class="canPick ? 'pressed' : 'none'"
        @tap="canPick && emit('region')">
        <view class="city-main">
          <view class="city-label">长者所在地</view>
          <view class="city-value">{{ city || (canPick ? '请选择城市' : '暂无可预约地区') }}</view>
        </view>
        <view v-if="canPick" class="city-action">切换城市 ›</view>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="notice">可在异地为家人代订，普通陪伴无需医疗资料。</view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view class="notice">可在异地为家人代订，所需资料以所选服务为准。</view>
      <!-- #endif -->
    </view>
    <view v-if="rows.length" class="section-title">陪伴项目</view>
    <view v-for="row in rows" :key="row.id" class="card service-card" hover-class="pressed"
      aria-role="button" @tap="emit('visit', { id: row.id, city })">
      <view class="thumb">
        <image v-if="row.photo && failed[row.id] !== row.photo" :key="row.photo" class="thumb-img"
          :src="row.photo" mode="aspectFill" :data-id="row.id" :data-photo="row.photo" @error="photoError" />
        <text v-else>{{ row.name.slice(0,1) }}</text>
      </view>
      <view class="info">
        <view class="item-name">{{ row.name }}</view>
        <view v-if="row.tag || row.duration" class="meta">
          <text v-if="row.tag" class="item-tag">{{ row.tag }}</text>
          <text v-if="row.duration">{{ row.duration }}</text>
        </view>
        <view v-if="row.desc" class="item-desc">{{ row.desc }}</view>
        <view v-if="row.reason" class="reason">{{ row.reason }}</view>
        <view class="item-footer">
          <text v-if="hasPrice(row.price)" class="price">¥{{ row.price.toFixed(2) }}<text class="unit"> / 次</text></text>
          <text class="action" :class="{ note: row.reason }">{{ row.reason ? '查看说明' : '查看服务' }}</text>
        </view>
      </view>
    </view>
  </view>
</template>

<style scoped>
.shared-list { padding:var(--care-gutter, 24rpx) var(--care-gutter, 24rpx) 0; color:#272d32; font-size:max(12px,24rpx); line-height:1.5; overflow-wrap:anywhere; }
.hero { position:relative; overflow:hidden; border-radius:20rpx; background:#fff0da; margin-bottom:var(--care-gutter, 24rpx); }
.hero-img { position:absolute; top:0; right:0; width:53%; height:100%; }
.hero-body { position:relative; padding:22rpx 30rpx; min-height:212rpx; display:flex; flex-direction:column; justify-content:center; color:#613911; background:linear-gradient(90deg,#fff0da 45%,#fff0da00 63%); }
.plain .hero-body { background:linear-gradient(115deg,#fff0da,#ffdaa5); }
.hero-title { font-size:max(17px,38rpx); font-weight:650; line-height:1.35; }
.hero-sub { margin-top:8rpx; }
.card { background:white; border-radius:20rpx; padding:24rpx; margin-bottom:var(--care-gutter, 24rpx); }
.location { padding-top:18rpx; }
.city-row { display:flex; gap:16rpx; align-items:center; min-height:44px; }
.city-main,.info { flex:1; min-width:0; }
.city-label,.item-desc,.meta,.unit { color:#5b6773; }
.city-value { font-size:max(16px,34rpx); font-weight:650; }
.city-action,.item-tag { color:var(--care-link, #096a69); background:var(--care-tint, #e8f7f5); }
.city-action { flex:none; padding:10rpx 22rpx; border-radius:var(--care-button-radius, 999px); font-weight:550; }
.notice { margin-top:14rpx; padding-top:14rpx; border-top:1px solid #edf2f3; color:#536b6a; }
.section-title { font-weight:650; font-size:max(15px,30rpx); margin:30rpx 4rpx 16rpx; }
.service-card { display:flex; gap:22rpx; align-items:flex-start; }
.thumb { width:140rpx; height:140rpx; border-radius:16rpx; overflow:hidden; flex:none; background:var(--care-tint, #e8f7f5); display:flex; align-items:center; justify-content:center; font-size:42rpx; color:var(--care-link, #096a69); }
.thumb-img { width:100%; height:100%; }
.item-name { font-size:max(16px,32rpx); font-weight:650; }
.meta,.item-footer { display:flex; flex-wrap:wrap; gap:10rpx; align-items:center; }
.meta,.item-desc { margin-top:6rpx; }
.item-tag { padding:2rpx 12rpx; border-radius:8rpx; }
.reason { color:#a34c13; margin-top:8rpx; }
.item-footer { margin-top:16rpx; }
.price { color:var(--care-price, #bf4e1c); font-weight:650; font-size:max(17px,34rpx); }
.unit { font-size:max(12px,24rpx); font-weight:400; }
.action { margin-left:auto; color:white; background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); border-radius:var(--care-button-radius, 999px); padding:10rpx 22rpx; }
.note { background:var(--care-tint, #e8f7f5); color:var(--care-link, #096a69); box-shadow:none; }
.pressed { opacity:.76; }
</style>
