<script setup>
import { ref } from 'vue'

defineProps({ title: String, subtitle: String, detail: String, badge: String, photo: String })
const failed = ref('')
</script>

<template>
  <view class="pass-card">
    <image v-if="photo && failed !== photo" :key="photo" class="pass-photo" :src="photo" :data-url="photo"
      mode="aspectFill" @error="failed = $event.currentTarget.dataset.url" />
    <view class="bc-grow">
      <view class="head">
        <text class="title">{{ title }}</text>
        <text v-if="badge" class="state">{{ badge }}</text>
      </view>
      <view v-if="subtitle" class="description">{{ subtitle }}</view>
      <view v-if="detail" class="description">{{ detail }}</view>
    </view>
  </view>
</template>

<style scoped>
.pass-card { display:flex; gap:22rpx; margin:20rpx var(--care-gutter); padding:30rpx; border-radius:24rpx; background:linear-gradient(120deg,#0b6767,#13817b); color:#fff; }
.pass-photo { flex:none; width:128rpx; height:128rpx; border-radius:16rpx; }
.head { display:flex; flex-wrap:wrap; gap:12rpx; align-items:center; justify-content:space-between; }
.title { font-size:18px; font-weight:650; overflow-wrap:anywhere; }
.state { background:#e5faf4; color:#0a625b; padding:4px 10px; border-radius:16px; font-size:12px; }
.description { margin-top:7px; line-height:1.6; font-size:13px; color:#e3fffb; }
</style>
