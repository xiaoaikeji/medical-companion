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
.people-list { display:flex; flex-direction:column; gap:var(--care-gutter, 24rpx); padding:var(--care-gutter, 24rpx) var(--care-gutter, 24rpx) calc(var(--care-gutter, 24rpx) + env(safe-area-inset-bottom)); color:#272d32; overflow-wrap:anywhere; }
.person-card { padding:16px 14px 12px; background:white; border-radius:var(--care-radius, 18rpx); box-shadow:0 5rpx 20rpx #293a4208; }
.card-main { display:flex; align-items:flex-start; gap:12px; }
.portrait { flex:none; width:52px; }
.verified { margin-top:6px; color:var(--care-link, #096a69); font-size:11px; line-height:16px; white-space:nowrap; text-align:center; }
.avatar { display:block; width:52px; height:52px; border-radius:50%; background:var(--care-tint, #e8f8f6); }
.fallback { display:flex; align-items:center; justify-content:center; font-size:20px; font-weight:600; line-height:1; color:var(--care-link, #096a69); }
.bio { flex:1; min-width:0; padding-top:2px; }
.headline,.meta,.tags { display:flex; flex-wrap:wrap; }
.headline { align-items:baseline; gap:2px 8px; }
.name { min-width:0; font-size:17px; font-weight:650; line-height:26px; }
.title { min-width:0; font-size:12px; font-weight:500; line-height:18px; color:var(--care-link, #096a69); }
.meta { align-items:center; gap:2px 10px; margin-top:4px; font-size:12px; line-height:18px; color:#636d77; }
.score { color:#b65010; }
.intro { margin-top:10px; font-size:13px; line-height:20px; color:#49535e; }
.tags { gap:8px; margin-top:12px; }
.tags text { min-width:0; padding:3px 9px; font-size:12px; line-height:18px; color:var(--care-link, #096a69); background:var(--care-tint, #e8f8f6); border-radius:6px; }
.actions,.buttons { display:flex; align-items:center; flex-wrap:wrap; gap:8px; }
.actions { justify-content:space-between; margin-top:16px; padding-top:12px; border-top:1px solid #eff1f4; }
.price { min-width:0; font-size:19px; font-weight:650; line-height:26px; color:var(--care-price, #bf4e1c); font-variant-numeric:tabular-nums; }
.price text { margin-left:3px; font-size:12px; font-weight:500; }
.buttons { justify-content:flex-end; margin-left:auto; }
.buttons > view:first-child { display:flex; }
.ask,.choose { display:flex; align-items:center; justify-content:center; position:relative; box-sizing:border-box; min-height:44px; min-width:44px; padding:0 15px; font-size:13px; font-weight:550; line-height:18px; white-space:nowrap; color:var(--care-link, #096a69); isolation:isolate; }
.ask::before,.choose::before { content:''; position:absolute; z-index:-1; inset:4px 0; border-radius:var(--care-button-radius, 999px); border:1px solid #b9e0dc; }
.choose { padding:0 18px; color:white; }
.choose::before { background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); border:none; }
.pressed { opacity:.74; }
</style>
