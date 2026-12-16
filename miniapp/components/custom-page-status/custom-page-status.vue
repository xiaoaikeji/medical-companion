<script setup>
import { appearanceClass } from '@/store/appearance.js'

defineProps({
  kind: { type: String, default: 'page' },
  themeClass: String,
  title: { type: String, required: true },
  description: String,
  primary: String,
  secondary: String,
})
const emit = defineEmits(['primary', 'secondary'])
</script>

<template>
  <view class="page-status" :class="themeClass ?? appearanceClass">
    <view class="status-card">
      <view class="status-message" role="status">
        <view class="status-icon" aria-hidden="true">
          <view class="status-symbol" :class="kind" />
        </view>
        <text class="status-title">{{ title }}</text>
        <text v-if="description" class="status-description">{{ description }}</text>
      </view>
      <view v-if="primary || secondary" class="status-actions">
        <button v-if="primary" class="status-action status-primary" @tap="emit('primary')">{{ primary }}</button>
        <button v-if="secondary" class="status-action status-secondary" @tap="emit('secondary')">{{ secondary }}</button>
      </view>
    </view>
  </view>
</template>

<style scoped>
.page-status {
  --status-ink: #276595;
  --status-action: #3176a8;
  --status-tint: #e8f3fb;
  box-sizing: border-box;
  min-height: 100vh;
  padding: clamp(64rpx, 12vh, 144rpx) 32rpx calc(48rpx + env(safe-area-inset-bottom));
  background: #f5f7f9;
}
.page-status.appearance-themed {
  --status-ink: var(--appearance-accent);
  --status-action: var(--appearance-action);
  --status-tint: var(--appearance-tint);
  background: linear-gradient(180deg, var(--status-tint), var(--appearance-surface) 58%);
}
.page-status.appearance-c .status-card { border-color: #e8e1d3; border-radius: var(--appearance-radius); }
.status-card {
  box-sizing: border-box;
  max-width: 600rpx;
  margin: 0 auto;
  padding: 48rpx 32rpx 36rpx;
  border: 1rpx solid #e8ecf0;
  border-radius: 24rpx;
  background: #fff;
  text-align: center;
}
.status-message { display: flex; flex-direction: column; align-items: center; gap: 16rpx; }
.status-icon {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 96rpx;
  height: 96rpx;
  margin-bottom: 8rpx;
  border-radius: 50%;
  color: var(--status-ink);
  background: var(--status-tint);
}
.status-symbol { position: relative; box-sizing: border-box; }
.status-symbol.page { width: 38rpx; height: 32rpx; border: 3rpx solid currentColor; border-radius: 6rpx; }
.status-symbol.page::after { position: absolute; inset: 7rpx 0 auto; height: 3rpx; background: currentColor; content: ''; }
.status-symbol.pause { width: 28rpx; height: 32rpx; }
.status-symbol.pause::before, .status-symbol.pause::after {
  position: absolute;
  top: 0;
  width: 8rpx;
  height: 100%;
  border-radius: 4rpx;
  background: currentColor;
  content: '';
}
.status-symbol.pause::before { left: 0; }
.status-symbol.pause::after { right: 0; }
.status-symbol.loading {
  width: 34rpx;
  height: 34rpx;
  border: 4rpx solid currentColor;
  border-right-color: transparent;
  border-radius: 50%;
  animation: status-spin .85s linear infinite;
}
.status-title { font-size: 34rpx; font-weight: 600; line-height: 1.45; color: #182531; }
.status-description { font-size: 27rpx; line-height: 1.65; color: #556271; }
.status-actions { display: flex; flex-direction: column; gap: 12rpx; max-width: 344rpx; margin: 32rpx auto 0; }
.status-action { width: 100%; min-height: 88rpx; margin: 0; border-radius: 16rpx; font-size: 28rpx; line-height: 88rpx; }
.status-action::after { border: 0; }
.status-primary { background: var(--status-action); color: #fff; font-weight: 600; }
.status-secondary { background: var(--status-tint); color: var(--status-ink); }
@keyframes status-spin { to { transform: rotate(360deg); } }
@media (prefers-reduced-motion: reduce) { .status-symbol.loading { animation: none; } }
</style>
