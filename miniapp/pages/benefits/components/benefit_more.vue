<script setup>
defineProps({ page: Object, empty: String })
const emit = defineEmits(['more'])
</script>

<template>
  <view v-if="page.loading" class="bc-note bc-spaced">正在读取…</view>
  <view v-else-if="page.error || page.cursor" class="bc-row bc-link" aria-role="button" hover-class="bc-press" @tap="emit('more')">
    {{ page.error ? '暂时无法读取，点击重试' : '加载更多' }}<text>›</text>
  </view>
  <view v-else-if="empty && page.loaded" class="bc-note bc-spaced">{{ empty }}</view>
</template>
