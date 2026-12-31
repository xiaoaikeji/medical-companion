<script setup>
import { appearanceClass } from '@/store/appearance.js'

defineProps({
  compact: Boolean,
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
  <view class="page-status" :class="[themeClass ?? appearanceClass, { compact }]">
    <view class="status-card">
      <view class="status-message" role="status">
        <view v-if="(themeClass === 'care-state' || themeClass === 'entry-second') && kind !== 'loading'" class="illustration" aria-hidden="true">
          <view class="leaf" />
          <view class="sheet"><view class="clip" /><view class="cross" /><view class="lines" /></view>
          <view class="seal" :class="kind"><view class="seal-mark" /></view>
        </view>
        <view v-else class="status-icon" aria-hidden="true">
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
.page-status.care-state {
  --status-ink: var(--care-status-ink, #217259);
  --status-tint: var(--care-tint, #e2f1e9);
  min-height: 0;
  padding: clamp(38px, 12vh, 126px) 16px 32px;
  background: transparent;
}
.care-state.compact { padding: 16px 4px; }
.care-state.compact .illustration { transform: scale(.65); margin: -20px 0 -14px; }
.care-state.compact .status-title { font-size: 16px; }
.care-state.compact .status-actions { margin-top: 15px; }
.care-state .status-card { padding: 0; border: none; background: transparent; }
.care-state .status-title { font-size: 18px; color: var(--care-status-ink, #183e31); }
.care-state .status-description { font-size: 13px; color: var(--care-status-muted, #60786d); max-width: 265px; }
.care-state .status-actions { margin-top: 24px; width: 156px; max-width: 100%; }
.care-state .status-action { border-radius: var(--care-button-radius, 999px); }
.care-state .status-primary {
  background: var(--care-status-action, linear-gradient(115deg, #308869, #185840));
  line-height: 44px;
  min-height: 44px;
  box-shadow: 0 5px 13px rgba(26, 90, 71, .13);
  font-size: 15px;
}
.care-state .status-primary:active { opacity: .82; }
.illustration {
  filter:var(--care-status-illustration, none);
  position: relative;
  width: 148px;
  height: 112px;
  margin-bottom: 12px;
  background: radial-gradient(ellipse closest-side, #d4eae0 0%, rgba(213, 238, 225, 0) 100%);
}
.illustration::before, .illustration::after {
  content: ''; position: absolute; border-radius: 50%; width: 6px; height: 6px; background: #e7bd77;
  top: 21px; right: 20px; box-shadow: -105px 18px #96ccb1, -13px -12px 0 -1px #badccb;
}
.illustration::after { left: 18px; top: 99px; width: 112px; height: 8px; background: #d8ebe1; box-shadow: none; }
.sheet {
  position: absolute; z-index: 1; left: 42px; top: 14px; width: 62px; height: 80px;
  border-radius: 10px; background: linear-gradient(130deg,#fff,#effaf4);
  border: 4px solid #5aa88b; transform: rotate(-8deg); box-sizing: border-box;
  box-shadow: -3px 4px #36866b, 0 6px 12px #b7d9c9;
}
.clip { position: absolute; top: -8px; left: 12px; width: 30px; height: 11px; border-radius: 4px; background: linear-gradient(#ffe1a9,#dba858); }
.cross, .cross::after { width: 16px; height: 5px; border-radius: 2px; background: #5aa88b; }
.cross { margin: 20px auto 15px; }
.cross::after { display: block; content: ''; transform: rotate(90deg); }
.lines { width: 32px; height: 4px; border-radius: 4px; background: #c0ded0; margin: auto; box-shadow: 0 9px #c0ded0; }
.leaf, .leaf::after { position: absolute; width: 16px; height: 31px; border-radius: 100% 0; background: #b0d9c2; bottom: 8px; left: 20px; transform: rotate(-76deg); }
.leaf::after { content: ''; bottom: 1px; left: 12px; transform: rotate(40deg); background: #8dc7ad; }
.seal {
  position: absolute; right: 21px; bottom: 9px; z-index: 2; border: 3px solid #f4fbf7;
  width: 36px; height: 36px; border-radius: 50%; background: linear-gradient(135deg,#3d9878,#14604b);
  box-shadow: 0 4px 8px #22594524; display: flex; align-items: center; justify-content: center; box-sizing: content-box;
}
.seal.lock .seal-mark { position: relative; margin-top: 5px; width: 16px; height: 12px; background: #fff; border-radius: 3px; }
.seal.lock .seal-mark::before { content: ''; position: absolute; left: 2px; top: -8px; width: 8px; height: 10px; border: 2px solid white; border-radius: 8px; }
.seal.empty .seal-mark { position: relative; width: 15px; height: 15px; border-radius: 50%; border: 2px solid white; transform: translate(-2px,-2px); }
.seal.empty .seal-mark::after { content: ''; position: absolute; width: 9px; height: 2px; right: -7px; bottom: -4px; transform: rotate(45deg); background: white; border-radius: 2px; }
.seal.error { background: #bd7636; }
.seal.error .seal-mark::after { content: '!'; color: white; font-weight: 700; font-size: 22px; }
/* #ifdef PEIZHEN_PREVIEW */
.page-status.entry-second {
  --status-action:var(--care-action);
  --status-ink:var(--care-link);
  --status-tint:var(--care-tint);
  padding:clamp(68px, 15vh, 136px) 32rpx calc(28px + env(safe-area-inset-bottom));
  min-height:0;
  background:transparent;
}
.entry-second .status-card { padding:0; border:0; background:transparent; }
.entry-second .status-title { color:var(--care-text); font-size:17px; }
.entry-second .status-description { font-size:13px; color:var(--care-muted); max-width:265px; }
.entry-second .status-actions { max-width:176px; gap:4px; }
.entry-second .status-action { font-size:14px; min-height:44px; line-height:44px; border-radius:var(--care-button-radius, 9rpx); }
.entry-second .status-secondary { background:transparent; color:var(--care-muted); }
.entry-second .seal.pause .seal-mark { box-sizing:content-box; width:6px; height:15px; border:solid white; border-width:0 4px; }
.entry-second .illustration { filter:none; transform:scale(.84); margin-bottom:4px; background:radial-gradient(ellipse closest-side,#ffe7ca,transparent); }
.entry-second .sheet { background:linear-gradient(130deg,#fff,#fff9f1); border-color:#e3a16e; box-shadow:0 8px 18px #bc733b24; }
.entry-second .cross,.entry-second .cross::after,.entry-second .seal { background:var(--care-brand); }
.entry-second .lines,.entry-second .illustration::after { background:#f7d8be; box-shadow:0 9px #f7d8be; }
.entry-second .illustration::after { box-shadow:none; }
.entry-second .leaf,.entry-second .leaf::after { background:#f6c592; }
.page-status.entry-third {
  --status-ink: #0c6866;
  --status-action: #0d7e79;
  --status-tint: #e0f5f2;
  background: linear-gradient(180deg,#d9f5f2,#f4f5f9 52%);
  padding:clamp(72rpx,16vh,240rpx) 24rpx calc(44rpx + env(safe-area-inset-bottom));
}
.entry-third .status-card { border:0; padding:60rpx 36rpx 48rpx; box-shadow:0 8rpx 28rpx #23395008; }
.entry-third .status-title { color:#252f37; font-size:18px; }
.entry-third .status-description { font-size:14px; color:#576777; line-height:1.6; }
.entry-third .status-actions { gap:12px; max-width:420rpx; }
.entry-third .status-action { border-radius:var(--care-button-radius, 999px); font-size:15px; line-height:44px; min-height:44px; }
.entry-third .status-symbol.error, .entry-third .status-symbol.empty {
  width:32rpx; height:36rpx; border:3rpx solid; border-radius:6rpx;
}
.entry-third .status-symbol.error::after, .entry-third .status-symbol.empty::after {
  content:''; position:absolute; top:8rpx; left:6rpx; right:6rpx; height:3rpx;
  background:currentColor; box-shadow:0 8rpx currentColor;
}
/* #endif */
</style>
