<script setup>
defineProps({ failed: Boolean, rows: Array, results: Array, emptyText: String, more: Boolean, notice: String })
const emit = defineEmits(['visit', 'retry', 'more'])
</script>

<template>
  <view v-if="failed" class="blank">
    <view class="failure-icon">!</view>
    <view>加载失败，已保留当前筛选</view>
    <view class="link retry" aria-role="button" hover-class="bc-press" @tap="emit('retry')">重新加载</view>
  </view>
  <view v-else>
    <view v-if="notice" class="notice">{{ notice }}</view>
    <view v-if="!rows.length && !results.length" class="blank">
      <image class="receipt" src="/static/care/order-blank.svg" aria-hidden="true" />
      <view>{{ emptyText }}</view>
    </view>
    <view v-if="results.length" class="record">
      <view v-for="(item, i) in results" :key="i" class="result">
        <text>{{ item.result }}</text><text class="muted">{{ item.time }}</text>
      </view>
    </view>
    <view v-for="(item, i) in rows" :key="item.no" :id="'job-' + i" class="record job"
      aria-role="button" hover-class="bc-press" @tap="emit('visit', item)">
      <view class="top">
        <text class="number">订单号 {{ item.no }}</text>
        <view v-if="item.deadline" class="countdown" :class="{ urgent: item.deadline.urgent }">
          <image src="/static/care/order-watch.svg" aria-hidden="true" />{{ item.deadline.label }}
        </view>
        <text v-else class="status" :class="{ muted: item.title === '已完成' || item.title === '已取消' }">{{ item.title }}</text>
      </view>
      <view class="subject">
        <text>{{ item.name }}</text>
        <text v-if="item.deadline" class="person">{{ item.person }} · {{ item.type }}</text>
      </view>
      <view class="line"><text>服务时间</text><view class="period">{{ item.period }}</view></view>
      <view class="line"><text>服务地点</text><view>{{ item.area }}</view></view>
      <view v-if="item.warning && item.warning !== notice" class="warning">{{ item.warning }}</view>
      <view class="bottom">
        <view v-if="item.commission" class="commission">预估佣金<text>{{ item.commission }}</text></view>
        <view v-else class="person">{{ item.person }} · {{ item.type }}</view>
        <view class="link">{{ item.action }}<view class="arrow" /></view>
      </view>
    </view>
    <view v-if="more" class="link" aria-role="button" hover-class="bc-press" @tap="emit('more')">查看更多</view>
  </view>
</template>

<style scoped>
.blank { text-align:center; color:var(--care-muted); font-size:max(12px,25rpx); padding-top:46rpx; }
.receipt { display:block; width:176rpx; height:184rpx; margin:0 auto 21rpx; }
.failure-icon { width:72rpx; line-height:72rpx; margin:56rpx auto 30rpx; color:var(--care-brand); border:3rpx solid; border-radius:50%; font-size:48rpx; }
.record { margin:22rpx 24rpx; background:white; border-radius:20rpx; padding:0 28rpx; font-size:max(12px,26rpx); color:var(--care-text); overflow-wrap:anywhere; }
.top,.bottom,.result,.line,.countdown,.link { display:flex; align-items:center; gap:14rpx; }
.top,.bottom,.result { justify-content:space-between; }
.result { padding:28rpx 0; font-size:max(13px,28rpx); }
.result + .result { border-top:1px solid var(--care-border); }
.top { min-height:83rpx; border-bottom:1px solid var(--care-border); }
.number,.person,.muted { min-width:0; font-size:max(12px,24rpx); color:var(--care-muted); }
.number { padding:14rpx 0; }
.status,.countdown { flex:none; color:var(--care-link); font-weight:600; }
.status.muted { color:var(--care-muted); }
.countdown { gap:6rpx; font-variant-numeric:tabular-nums; color:#48382c; }
.countdown image { width:32rpx; height:32rpx; }
.urgent { color:#bd420d; background:var(--care-tint); padding:5rpx 14rpx; border-radius:9rpx; }
.subject { display:flex; align-items:center; flex-wrap:wrap; gap:10rpx 16rpx; font-size:max(15px,32rpx); font-weight:650; line-height:1.4; padding:21rpx 0 10rpx; }
.subject .person { font-weight:400; }
.line { align-items:baseline; padding:5rpx 0; line-height:1.5; }
.line text { flex:none; width:116rpx; color:var(--care-muted); }
.line view { min-width:0; }
.period { font-variant-numeric:tabular-nums; font-weight:500; }
.notice,.warning { font-size:max(12px,25rpx); background:var(--care-tint); color:var(--care-link); }
.notice { padding:17rpx 30rpx; }
.warning { padding:14rpx 18rpx; margin-top:14rpx; border-radius:9rpx; }
.bottom { margin-top:18rpx; border-top:1px solid var(--care-border); min-height:98rpx; }
.commission { font-size:max(12px,24rpx); }
.commission text { display:inline-block; margin-left:10rpx; color:var(--care-price); font-size:max(16px,34rpx); font-weight:650; }
.link { flex:none; min-height:44px; justify-content:center; color:var(--care-link); font-size:max(13px,27rpx); font-weight:500; }
.arrow { width:12rpx; height:12rpx; margin-right:4rpx; border:solid currentColor; border-width:3rpx 3rpx 0 0; transform:rotate(45deg); }
</style>
