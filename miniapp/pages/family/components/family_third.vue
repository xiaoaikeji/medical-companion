<script setup>
defineProps({ rows: Array, pick: Boolean })
const emit = defineEmits(['visit', 'docs'])
</script>

<template>
  <view v-for="row in rows" :key="row.id" class="bc-card person">
    <view class="bc-between main-row" hover-class="bc-press" aria-role="button" @tap.stop="emit('visit', row.id)">
      <view class="avatar" aria-hidden="true">{{ Array.from(row.name)[0] }}</view>
      <view class="bc-grow">
        <view class="name">{{ row.name }}</view>
        <view v-if="row.hint" class="hint details">
          <text v-for="(part, index) in row.hint.split(' · ')" :key="index" class="detail">{{ part }}</text>
        </view>
      </view>
      <text class="action" :class="{ pick }">{{ pick ? '选择' : '编辑' }}</text>
    </view>
    <view class="bc-between docs" hover-class="bc-press" aria-role="button" @tap.stop="emit('docs', row.id)">
      <text>证件管理</text>
      <text class="hint">{{ row.docs }} ›</text>
    </view>
  </view>
</template>

<style scoped>
.person { padding:0 28rpx; }
.main-row { padding:28rpx 0; min-height:72px; gap:20rpx; }
.avatar { flex:none; width:44px; line-height:44px; color:var(--care-link); background:var(--care-tint); font-size:17px; font-weight:600; border-radius:50%; text-align:center; }
.name { font-weight:600; font-size:16px; margin-bottom:4px; }
.hint { font-size:13px; line-height:1.55; color:var(--care-muted); }
.details { display:flex; flex-wrap:wrap; gap:2px 10px; }
.detail { flex:none; max-width:100%; overflow-wrap:anywhere; font-variant-numeric:tabular-nums; }
.action { flex:none; padding:6px 16px; font-size:13px; border-radius:32px; color:var(--care-link); background:var(--care-tint); }
.action.pick { background:var(--care-action); color:white; }
.docs { border-top:1px solid var(--care-border); min-height:48px; }
</style>
