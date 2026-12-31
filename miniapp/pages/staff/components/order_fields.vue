<script setup>
import { computed } from 'vue'
const props = defineProps({ fields: Array, urgent: Boolean, second: Boolean })
const canReveal = computed(() => props.urgent && (!props.second || !props.fields.some(f => f[0] === '紧急电话')))
defineEmits(['close', 'urgent'])
</script>
<template>
  <custom-panel sensitive :second="second" v-if="fields.length" title="本单授权资料" @close="$emit('close')">
    <view v-if="second" class="policy">仅限本单服务使用，每次查看都会记录。离开页面后自动隐藏。</view>
    <view v-else class="bc-note">仅限本单服务使用，每次查看都会记录。离开页面后自动隐藏。</view>
    <view v-for="field in fields" :key="field[0]" class="bc-row" :class="{ grant: second }"
      >{{ field[0] }}<text class="bc-val">{{ field[1] }}</text></view
    >
    <view v-if="canReveal" class="bc-row emergency" @tap="$emit('urgent')">需要紧急联系时查看应急电话<text>›</text></view>
    <view class="bc-primary conceal" @tap="$emit('close')">隐藏资料</view>
  </custom-panel>
</template>
<style scoped>
.bc-val { color:#243c32; line-height:1.6; }
.conceal { margin:18px 0 4px; }
.policy { background:var(--care-tint); color:var(--care-link); font-size:max(12px,25rpx); margin-bottom:12rpx; padding:16rpx 20rpx; border-radius:9rpx; line-height:1.6; }
.grant { color:var(--care-muted); font-size:max(13px,27rpx); }
.grant .bc-val { color:var(--care-text); overflow-wrap:anywhere; }
.policy ~ .emergency { color:var(--care-link); }
</style>
