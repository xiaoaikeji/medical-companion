<script setup>
defineProps({ staff: Boolean, free: String, waiting: String, paused: String, frozen: String })
</script>

<template>
  <view class="bc-card balance">
    <view class="bc-between">
      <text>可用余额（元）</text>
      <text class="identity">{{ staff ? '服务人员' : '本人账号' }}</text>
    </view>
    <view class="total">{{ free }}</view>
    <view class="bc-between line"><text>待结算</text><text class="value">{{ waiting }}</text></view>
    <view class="bc-between line"><text>暂停结算</text><text class="value">{{ paused }}</text></view>
    <view class="bc-between line"><text>提现冻结</text><text class="value">{{ frozen }}</text></view>
  </view>
</template>

<style scoped>
.balance { color:white; background:var(--care-hero); padding:30rpx 32rpx 22rpx; }
.identity { color:#dff8f5; font-size:12px; border:1px solid #ffffff60; border-radius:22px; padding:3px 10px; }
.total { font-size:32px; font-weight:650; margin:14rpx 0 20rpx; overflow-wrap:anywhere; }
.line { min-height:36px; border-top:1px solid #ffffff29; color:#dcf7f6; font-size:13px; }
.value { max-width:68%; overflow-wrap:anywhere; color:white; font-weight:600; text-align:right; font-size:15px; }
</style>
