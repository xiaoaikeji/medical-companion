<script setup>
defineProps({
  identity: Object,
  invites: Number, today: Number, waiting: Number,
})
const emit = defineEmits(['rest', 'skills', 'invites', 'today', 'waiting'])
</script>

<template>
  <view v-if="identity" class="bc-card board">
    <view class="bc-between">
      <view class="bc-grow">
        <view class="identity">
          <text class="name">{{ identity.name }}</text>
          <text class="state" :class="{ resting: identity.rest || identity.expired }">{{ identity.state }}</text>
        </view>
        <view class="sub-info">{{ identity.expired ? '暂不能接新单，请核对资格' : identity.rest ? '仍可处理已接订单' : identity.region + ' · ' + identity.scope }}</view>
      </view>
      <view class="toggle" aria-role="button" hover-class="bc-press" @tap="identity.expired ? emit('skills') : emit('rest')">
        {{ identity.action }}
      </view>
    </view>
    <view class="metrics">
      <view class="invites" aria-role="button" hover-class="bc-press" @tap="emit('invites')">
        <text>{{ invites }}</text>待接邀请
      </view>
      <view class="today" aria-role="button" hover-class="bc-press" @tap="emit('today')">
        <text>{{ today }}</text>今日安排
      </view>
      <view class="waiting" aria-role="button" hover-class="bc-press" @tap="emit('waiting')">
        <text>{{ waiting }}</text>待确认完成
      </view>
    </view>
  </view>
</template>

<style scoped>
.board { background:linear-gradient(160deg,#d9f5f2,white 77%); padding:32rpx 26rpx 24rpx; }
.identity { display:flex; align-items:center; gap:12rpx; flex-wrap:wrap; }
.name { font-size:18px; font-weight:650; overflow-wrap:anywhere; }
.state { color:#0a635f; background:#c5efeb; font-size:12px; padding:3px 8px; border-radius:22px; }
.resting { background:#fff1de; color:#87461c; }
.sub-info { color:var(--care-muted); font-size:13px; margin-top:6px; }
.toggle { display:flex; align-items:center; justify-content:center; min-height:44px; padding:0 14px; flex:none; background:white; color:var(--care-link); border:1px solid #b8e1df; border-radius:24px; font-size:14px; }
.metrics { display:flex; border-top:1px solid #dceceb; margin-top:28rpx; padding-top:24rpx; text-align:center; }
.metrics view { flex:1; min-width:0; min-height:48px; font-size:13px; }
.metrics text { display:block; font-size:22px; line-height:1.35; font-weight:650; margin-bottom:3px; color:#095d5a; }
.metrics .invites text { color:#cf561c; }
</style>
