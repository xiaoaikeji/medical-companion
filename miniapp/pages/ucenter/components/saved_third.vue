<script setup>
import { reactive } from 'vue'

defineProps({ group: { type: String, required: true }, rows: { type: Array, required: true } })
const emit = defineEmits(['visit', 'remove'])
const failed = reactive({})
const hasPrice = price => Number.isFinite(price) && price >= 0
function onPhotoError({ currentTarget }) {
  const { item, photo } = currentTarget.dataset
  failed[item] = photo
}
</script>

<template>
  <view class="saved-list">
    <view v-for="row in rows" :key="row.key" class="saved-card" hover-class="pressed" @tap="emit('visit', row)">
      <view class="media" :class="{ portrait: group === 'p', muted: row.reason }">
        <image v-if="row.photo && failed[row.key] !== row.photo" :key="row.photo" class="photo" mode="aspectFill"
          :src="row.photo" :data-item="row.key" :data-photo="row.photo" @error="onPhotoError" />
        <text v-else>{{ row.name.slice(0,1) }}</text>
      </view>
      <view class="content">
        <view class="name" :class="{ unavailable: row.reason }">{{ row.name }}</view>
        <view v-if="row.info" class="info" :class="{ title: group === 'p' }">{{ row.info }}</view>
        <view class="footer">
          <text v-if="row.reason" class="reason">{{ row.reason }}</text>
          <view v-else-if="hasPrice(row.price)" class="price">¥{{ row.price.toFixed(2) }}<text v-if="group === 'p'">起</text></view>
          <view class="remove-hit" aria-role="button" :aria-label="'取消收藏' + row.name"
            hover-class="pressed" @tap.stop="emit('remove', row.key)"><text>取消收藏</text></view>
        </view>
      </view>
    </view>
  </view>
</template>

<style scoped>
.saved-list { padding:0 24rpx; color:#272d32; overflow-wrap:anywhere; }
.saved-card { display:flex; align-items:flex-start; gap:22rpx; background:white; padding:26rpx 26rpx 14rpx; margin-bottom:var(--care-gutter, 24rpx); border-radius:18rpx; box-shadow:0 5rpx 20rpx #293a4208; }
.saved-card:first-child { border-radius:0 0 18rpx 18rpx; }
.media { width:max(56px,128rpx); height:max(56px,128rpx); border-radius:14rpx; background:var(--care-tint, #e8f7f5); color:var(--care-link, #096a69); font-size:40rpx; flex:none; overflow:hidden; display:flex; align-items:center; justify-content:center; }
.portrait { border-radius:50%; }
.muted { opacity:.72; }
.photo { display:block; width:100%; height:100%; }
.content { flex:1; min-width:0; }
.name { font-size:max(16px,32rpx); font-weight:650; }
.info { font-size:max(12px,24rpx); margin-top:6rpx; line-height:1.5; }
.unavailable,.info { color:#636d77; }
.title { color:var(--care-link, #096a69); }
.footer { display:flex; align-items:center; flex-wrap:wrap; gap:0 12rpx; margin-top:6rpx; }
.reason { color:#a34c13; font-size:max(12px,24rpx); }
.price { color:var(--care-price, #bf4e1c); font-weight:650; font-size:max(17px,34rpx); font-variant-numeric:tabular-nums; }
.price text { color:#636d77; font-size:max(12px,24rpx); font-weight:400; margin-left:6rpx; }
.remove-hit { flex:none; margin-left:auto; min-height:44px; display:flex; align-items:center; }
.remove-hit text { font-size:max(12px,24rpx); line-height:2.25; color:var(--care-link, #096a69); background:#f6fcfb; border:1px solid #c5e4e0; padding:0 20rpx; border-radius:40rpx; }
.pressed { opacity:.76; }
</style>
