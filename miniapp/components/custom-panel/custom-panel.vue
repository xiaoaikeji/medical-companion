<script setup>
defineProps({ title: String })
defineEmits(['close'])
</script>
<template>
  <view class="shade" @touchmove.stop.prevent @tap="$emit('close')" />
  <view class="sheet">
    <view class="top"
      >{{ title }}<view class="close" aria-role="button" aria-label="关闭" @tap="$emit('close')">×</view></view
    >
    <scroll-view class="content" scroll-y enhanced :show-scrollbar="false"><slot /></scroll-view>
  </view>
</template>
<style scoped>
.shade {
  position: fixed;
  inset: 0;
  background: #092f237d;
  z-index: 40;
  animation: fade 0.16s ease-out;
}
.sheet {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  background: white;
  border-radius: 22px 22px 0 0;
  z-index: 41;
  padding: 0 18px calc(18px + env(safe-area-inset-bottom));
  animation: rise 0.22s cubic-bezier(0.2, 0.8, 0.2, 1);
}
.top {
  line-height: 58px;
  text-align: center;
  font-size: 17px;
  color: #1a5a47;
  font-weight: 600;
}
.close {
  position: absolute;
  top: 0;
  right: 6px;
  width: 48px;
  font-size: 24px;
  color: #648476;
  font-weight: 400;
}
.content {
  max-height: 68vh;
}
@keyframes fade {
  from {
    opacity: 0;
  }
}
@keyframes rise {
  from {
    transform: translateY(100%);
  }
}
@media (prefers-reduced-motion: reduce) {
  .shade,
  .sheet {
    animation: none;
  }
}
</style>
