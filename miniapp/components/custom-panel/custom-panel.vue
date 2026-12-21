<script setup>
import { onUnmounted, ref, watch } from 'vue'
const props = defineProps({ title: String, timePicker: Boolean, sensitive: Boolean, dismiss: Boolean })
const emit = defineEmits(['close'])
const closing = ref(false)
let timer
function reset() {
  clearTimeout(timer)
  closing.value = false
}
function close() {
  if (closing.value) return
  closing.value = true
  // 仅延迟普通弹层的卸载。资料隐藏、选时及业务操作直接走原回调。
  if (props.sensitive || props.timePicker) return emit('close')
  uni.hideKeyboard()
  timer = setTimeout(() => emit('close'), 180)
}
watch(() => props.dismiss, (dismiss) => { if (dismiss) close() })
watch(() => props.title, reset)
onUnmounted(() => clearTimeout(timer))
</script>
<template>
  <view class="shade" :class="{ closing }" @touchmove.stop.prevent @tap="close" />
  <view class="sheet" :class="{ closing, standard: !timePicker }">
    <view v-if="!timePicker" class="grip" />
    <view class="top">
      {{ title }}
      <view class="close" aria-role="button" aria-label="关闭" :hover-class="timePicker ? 'none' : 'pressed'"
        :hover-start-time="0" :hover-stay-time="70" @tap="close">×</view>
    </view>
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
.standard {
  border-radius: 20px 20px 0 0;
  padding: 10px 14px calc(24px + env(safe-area-inset-bottom));
  animation: rise .24s cubic-bezier(.32,.72,0,1);
}
.standard .top {
  position: relative;
  padding: 14px 44px;
  line-height: 24px;
  overflow-wrap: anywhere;
}
.standard .close {
  right: -8px;
  top: 4px;
  width: 44px;
  line-height: 44px;
  border-radius: 50%;
}
.pressed { background: #edf6f0; color: #1a5a47; }
.grip { width: 32px; height: 4px; margin: 0 auto; border-radius: 4px; background: #dce7df; }
.shade.closing { animation: fade-out .18s ease-out forwards; }
.sheet.closing { pointer-events: none; animation: slide-out .18s ease-out forwards; }
@keyframes fade-out {
  to { opacity: 0; }
}
@keyframes slide-out {
  to { transform: translateY(105%); }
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
  .sheet,
  .shade.closing,
  .sheet.closing {
    animation: none;
  }
}
</style>
