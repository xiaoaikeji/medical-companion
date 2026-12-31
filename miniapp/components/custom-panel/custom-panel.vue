<script setup>
import { onUnmounted, ref, watch } from 'vue'
const props = defineProps({ title: String, sensitive: Boolean, dismiss: Boolean, second: Boolean })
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
  // 仅延迟普通弹层的卸载。资料隐藏及业务操作直接走原回调。
  if (props.sensitive) return emit('close')
  uni.hideKeyboard()
  timer = setTimeout(() => emit('close'), 180)
}
watch(() => props.dismiss, (dismiss) => { if (dismiss) close() })
watch(() => props.title, reset)
onUnmounted(() => clearTimeout(timer))
</script>
<template>
  <view class="shade" :class="{ closing, second }" @touchmove.stop.prevent @tap="close" />
  <view class="sheet" :class="{ closing, second }">
    <view class="grip" />
    <view class="top">
      {{ title }}
      <view class="close" aria-role="button" aria-label="关闭" hover-class="pressed"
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
  border-radius: 20px 20px 0 0;
  z-index: 41;
  padding: 10px 14px calc(24px + env(safe-area-inset-bottom));
  animation: rise .24s cubic-bezier(.32,.72,0,1);
}
.top {
  position: relative;
  padding: 14px 44px;
  line-height: 24px;
  overflow-wrap: anywhere;
  text-align: center;
  font-size: 17px;
  color: var(--care-brand, #1a5a47);
  font-weight: 600;
}
.close {
  position: absolute;
  right: -8px;
  top: 4px;
  width: 44px;
  line-height: 44px;
  border-radius: 50%;
  font-size: 24px;
  color: var(--care-muted, #648476);
  font-weight: 400;
}
.content {
  max-height: 68vh;
}
.pressed { background: var(--care-tint, #edf6f0); color: var(--care-link, #1a5a47); }
.grip { width: 32px; height: 4px; margin: 0 auto; border-radius: 4px; background: var(--care-border, #dce7df); }
/* B 的弹层标题与遮罩在正式版也用中性色。 */
.shade.second { background: rgba(0,0,0,.48); }
.sheet.second .top { color: var(--care-text, #2b2622); }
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
/* #ifdef PEIZHEN_PREVIEW */
.shade.second { background:rgba(0,0,0,.48); }
.sheet.second { padding:0 38rpx calc(28rpx + env(safe-area-inset-bottom)); border-radius:22rpx 22rpx 0 0; }
.second .grip { display:none; }
.second .top { padding:36rpx 70rpx; line-height:48rpx; font-size:30rpx; color:var(--care-text); }
.second .close { left:-30rpx; right:auto; top:50%; transform:translateY(-50%); color:#333; }
.second .content { max-height:66vh; }
/* #endif */
</style>
