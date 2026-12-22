<script setup>
defineProps({ fields: Array, urgent: Boolean })
defineEmits(['close', 'urgent'])
</script>
<template>
  <custom-panel sensitive v-if="fields.length" title="本单授权资料" @close="$emit('close')">
    <view class="bc-note">仅限本次履约使用，每次查看都会记录。离开页面后自动隐藏。</view>
    <view v-for="field in fields" :key="field[0]" class="bc-row"
      >{{ field[0] }}<text class="bc-val">{{ field[1] }}</text></view
    >
    <view v-if="urgent" class="bc-row" @tap="$emit('urgent')">需要紧急联系时查看应急电话<text>›</text></view>
    <view class="bc-primary conceal" @tap="$emit('close')">隐藏资料</view>
  </custom-panel>
</template>
<style scoped>
.bc-val { color:#243c32; line-height:1.6; }
.conceal { margin:18px 0 4px; }
</style>
