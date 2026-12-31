<script setup>
// #ifdef PEIZHEN_PREVIEW
import { reactive } from 'vue'
// #endif

defineProps({ people: { type: Array, required: true } })
const emit = defineEmits(['open'])
// #ifdef PEIZHEN_PREVIEW
const failed = reactive({})
// #endif
</script>

<template>
  <view class="people-list">
    <view v-for="p in people" :key="p.id" class="person-card" hover-class="pressed" @tap="emit('open', p)">
      <view class="card-main">
        <view class="portrait">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <image v-if="p.avatar && failed[p.id] !== p.avatar" class="avatar" mode="aspectFill"
            :src="'/static/care/' + p.avatar + '.png'" :data-avatar="p.avatar"
            @error="failed[p.id] = $event.currentTarget.dataset.avatar" />
          <view v-else class="avatar fallback">{{ p.name.slice(0, 1) }}</view>
          <view class="verified">平台认证</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="avatar fallback">{{ p.initial || p.name.slice(0, 1) }}</view>
          <!-- #endif -->
        </view>
        <view class="bio">
          <view class="headline">
            <text class="name">{{ p.name }}</text>
            <text v-if="p.title" class="title">{{ p.title }}</text>
          </view>
          <view class="meta">
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <text v-if="p.exp">{{ p.exp }}</text>
            <text v-if="p.score" class="score"><text class="bc-star filled" aria-hidden="true" /> {{ p.score }}</text>
            <text v-else>暂无评价</text>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <text v-if="p.score" class="score"><text class="bc-star filled" aria-hidden="true" /> {{ p.score }}</text>
            <text v-if="p.reviews">{{ p.reviews }}</text>
            <text v-else-if="!p.score">暂无评价</text>
            <!-- #endif -->
          </view>
          <view v-if="p.intro" class="intro">{{ p.intro }}</view>
          <view v-if="p.tags && p.tags.length" class="tags"><text v-for="tag in p.tags" :key="tag">{{ tag }}</text></view>
        </view>
      </view>
      <view class="actions">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="price">{{ p.price }}<text>元/次起</text></view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="price">{{ p.price }}<text>元起</text></view>
        <!-- #endif -->
        <view class="buttons">
          <view @tap.stop>
            <custom-consultation><view class="ask">咨询</view></custom-consultation>
          </view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="choose" aria-role="button" hover-class="pressed" @tap.stop="emit('open', p)">选服务</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="choose" aria-role="button" hover-class="pressed" @tap.stop="emit('open', p)">查看主页</view>
          <!-- #endif -->
        </view>
      </view>
    </view>
  </view>
</template>

<style scoped>
.people-list { padding:0 24rpx calc(24rpx + env(safe-area-inset-bottom)); color:#272d32; overflow-wrap:anywhere; }
.person-card { padding:28rpx 26rpx 10rpx; margin-bottom:var(--care-gutter, 24rpx); background:white; border-radius:18rpx; box-shadow:0 5rpx 20rpx #293a4208; }
.person-card:first-child { border-radius:0 0 18rpx 18rpx; }
.card-main { display:flex; align-items:flex-start; gap:22rpx; }
.portrait { flex:none; width:max(50px,112rpx); }
.verified { margin-top:8rpx; color:var(--care-link, #096a69); font-size:max(11px,22rpx); text-align:center; }
.avatar { display:block; width:100%; height:max(50px,112rpx); border-radius:50%; background:var(--care-tint, #e8f8f6); }
.fallback { display:flex; align-items:center; justify-content:center; font-size:40rpx; color:var(--care-link, #096a69); }
.bio { flex:1; min-width:0; }
.headline,.meta,.tags,.actions,.buttons { display:flex; align-items:center; flex-wrap:wrap; gap:8rpx 16rpx; }
.name { font-size:max(16px,32rpx); font-weight:650; }
.title,.tags text { font-size:max(12px,23rpx); color:var(--care-link, #096a69); line-height:1.5; }
.title { font-weight:500; }
.meta { margin-top:6rpx; font-size:max(12px,24rpx); color:#636d77; }
.score { color:#b65010; }
.intro { margin:12rpx 0; font-size:max(13px,26rpx); color:#49535e; line-height:1.55; }
.tags { gap:10rpx; }
.tags text { padding:5rpx 14rpx; background:var(--care-tint, #e8f8f6); border-radius:8rpx; }
.actions { margin-top:20rpx; padding-top:10rpx; border-top:1px solid #eff1f4; }
.price { font-size:max(19px,39rpx); font-weight:650; color:var(--care-price, #bf4e1c); font-variant-numeric:tabular-nums; }
.price text { font-size:max(12px,25rpx); font-weight:500; margin-left:4rpx; }
.buttons { margin-left:auto; }
.ask,.choose { display:flex; align-items:center; justify-content:center; position:relative; min-height:44px; min-width:44px; padding:0 24rpx; font-size:max(13px,26rpx); font-weight:550; color:var(--care-link, #096a69); isolation:isolate; }
.ask::before,.choose::before { content:''; position:absolute; z-index:-1; inset:5px 0; border-radius:var(--care-button-radius, 999px); border:1px solid #93d6cf; }
.choose { color:white; padding-inline:32rpx; }
.choose::before { background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); border:none; }
.pressed { opacity:.74; }
</style>
