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
  fill: Boolean,
  art: String,
})
const emit = defineEmits(['primary', 'secondary'])
</script>

<template>
  <view class="page-status" :class="[themeClass ?? appearanceClass, { compact: compact && !fill, 'is-fill': fill, 'empty-result': fill && (kind === 'empty' || kind === 'error' || kind === 'pause'), standalone: !themeClass || themeClass.startsWith('appearance-themed') }]">
    <view class="status-card">
      <view class="status-message" role="status">
        <view
          v-if="(kind === 'pause' && art === 'pause') || (kind === 'empty' && ['feedback', 'pass', 'member', 'receipt', 'favorite', 'ticket', 'points', 'calendar', 'family', 'service', 'organization', 'invitation', 'provider'].includes(art))"
          class="art"
          :class="'art-' + art"
          aria-hidden="true"
        >
          <view class="art-ground" />
          <template v-if="art === 'pass' || art === 'member'">
            <view class="pass-back"><view class="pass-stripe" /></view>
            <view class="pass-front">
              <image v-if="art === 'member'" class="member-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
              <template v-else>
                <view class="pass-chip" />
                <view class="art-line" />
                <view class="art-line is-short" />
              </template>
            </view>
          </template>
          <view v-else-if="art === 'receipt'" class="receipt">
            <view class="receipt-paper">
              <view class="receipt-head" />
              <view class="receipt-line" />
              <view class="receipt-line" />
              <view class="receipt-total" />
            </view>
            <view class="receipt-edge"><view v-for="n in 5" :key="n" class="receipt-tooth" /></view>
          </view>
          <template v-else-if="art === 'favorite'">
            <view class="art-back" />
            <view class="bookmark"><view class="art-star" /></view>
          </template>
          <template v-else-if="art === 'ticket'">
            <view class="art-back" />
            <view class="ticket">
              <view class="art-line" />
              <view class="art-line is-short" />
              <view class="art-star" />
            </view>
          </template>
          <template v-else-if="art === 'points'">
            <view class="token-small" />
            <view class="token"><view class="art-star" /></view>
          </template>
          <template v-else-if="art === 'calendar'">
            <view class="calendar">
              <view class="calendar-head" />
              <view class="calendar-days">
                <view v-for="n in 6" :key="n" class="calendar-day" :class="{ 'is-marked': n === 5 }" />
              </view>
            </view>
            <view class="calendar-pin" />
            <view class="calendar-pin is-right" />
          </template>
          <template v-else-if="art === 'family'">
            <view class="person is-first" />
            <view class="person is-second" />
            <view class="person is-child" />
          </template>
          <template v-else-if="art === 'organization'">
            <view class="org-wing"><view class="org-window" /><view class="org-window is-low" /></view>
            <view class="org-wing is-right"><view class="org-window" /><view class="org-window is-low" /></view>
            <view class="org-cap" />
            <view class="org-main">
              <view class="org-window" />
              <view class="org-window is-right is-lit" />
              <view class="org-window is-low" />
              <view class="org-window is-right is-low" />
              <view class="org-door" />
            </view>
            <view class="org-roof" />
            <view class="org-base" />
          </template>
          <template v-else-if="art === 'service'">
            <view class="area-map"><view class="area-route" /></view>
            <view class="area-pin"><view class="care-heart" /></view>
          </template>
          <template v-else-if="art === 'invitation'">
            <view class="invite-back" />
            <view class="invite-paper" />
            <view class="invite-fold" />
            <view class="invite-clock" />
          </template>
          <template v-else-if="art === 'provider'">
            <view class="staff-card">
              <view class="staff-clip" />
              <view class="staff-photo" />
            </view>
            <view class="staff-emblem"><view class="care-heart" /></view>
          </template>
          <template v-else-if="art === 'feedback'">
            <view class="bubble echo" />
            <view class="bubble voice"><view class="ellipsis" /></view>
          </template>
          <template v-else-if="art === 'pause'">
            <view class="dial"><view class="hand" /></view>
            <view class="pause-badge" />
          </template>
          <view class="art-glint" />
          <view class="art-glint is-small" />
          <view class="art-dot" />
        </view>
        <view v-else-if="(themeClass === 'care-state' || themeClass === 'entry-second') && kind !== 'loading'" class="illustration" aria-hidden="true">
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
      <slot />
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
.page-status.standalone {
  display: flex;
  flex-direction: column;
  justify-content: center;
  padding: max(48px, env(safe-area-inset-top)) 32rpx max(48px, env(safe-area-inset-bottom));
  --status-ink: #155746;
  --status-action: linear-gradient(180deg, #258365, #104d40);
  --status-tint: #e8f2ec;
  background: #f1f7f4;
}
.page-status.standalone .status-card {
  width: 100%;
  border: 0;
  border-radius: 22rpx;
  box-shadow: 0 5px 18px rgba(30, 54, 47, .045);
}
.page-status.standalone .status-icon {
  width: 72px;
  height: 72px;
}
.page-status.standalone .status-symbol { transform: scale(1.35); }
.page-status.standalone .status-action { border-radius: 999px; }
.page-status.standalone.appearance-themed:not(.appearance-c) {
  --status-ink: #ad390a;
  --status-action: linear-gradient(180deg, #c84b0b, #ad390a);
  --status-tint: #fff1e5;
  background: #f8f6f3;
}
.page-status.standalone.appearance-themed:not(.appearance-c) .status-action { border-radius: 9rpx; }
.page-status.standalone.appearance-c {
  --status-ink: #096a69;
  --status-action: linear-gradient(180deg, #087d77, #066062);
  --status-tint: #e1f6f1;
  background: #f3f6f9;
}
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
.standalone .status-symbol.error { width: 4px; height: 14px; margin-bottom: 7px; border-radius: 2px; background: currentColor; }
.standalone .status-symbol.error::after { content: ""; position:absolute; top:17px; width:4px; left:0; height:4px; border-radius:50%; background:currentColor; }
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
.status-actions { display: flex; flex-direction: column; gap: 14px; max-width: 344rpx; margin: 32rpx auto 0; }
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
.care-state .status-action { border-radius: var(--care-button-radius, 999px); line-height: 44px; min-height: 44px; font-size: 15px; }
.care-state .status-primary {
  background: var(--care-cta, var(--care-status-action, linear-gradient(115deg, #308869, #185840)));
  line-height: 44px;
  min-height: 44px;
  box-shadow: var(--care-cta-shadow, 0 5px 13px rgba(26, 90, 71, .13));
  font-size: 15px;
}
.care-state .status-primary:active { opacity: .82; }
.illustration {
  position: relative;
  width: 148px;
  height: 112px;
  margin-bottom: 12px;
  background: radial-gradient(ellipse closest-side, #d4eae0 0%, rgba(213, 238, 225, 0) 100%);
}
/* 仅给插画底图换色，保留警示标记的暖色。 */
.illustration .leaf, .illustration .sheet { filter:var(--care-status-illustration, none); }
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
.is-fill .seal.page { background:var(--care-brand, #155746); }
.is-fill .seal.page .seal-mark { width:4px; height:13px; margin-top:7px; background:white; border-radius:2px; position:relative; }
.is-fill .seal.page .seal-mark::before { content:""; position:absolute; top:-8px; left:-1px; width:6px; height:6px; background:white; border-radius:50%; }
.seal.error { background: #bd7636; }
.seal.error .seal-mark::after { content: '!'; color: white; font-weight: 700; font-size: 22px; }

/* 空状态主题插画：纯 CSS 图形，颜色跟随外观变量 */
.art {
  --art-brand: var(--care-brand, #155746);
  --art-accent: var(--care-accent, #258365);
  --art-gold: #e5ad55;
  position: relative;
  flex: none;
  width: 144px;
  height: 112px;
  margin-bottom: 12px;
  background: radial-gradient(ellipse closest-side, var(--care-tint, #e6f2ec) 45%, rgba(255, 255, 255, 0));
}
.art .dial, .art .pause-badge, .art .bubble { position:absolute; box-sizing:border-box; }
.art .dial {
  left:28px; top:12px; width:84px; height:84px; border:6px solid var(--art-accent); border-radius:50%;
  background:linear-gradient(145deg, #fff 50%, var(--care-tint)); box-shadow:0 4px 0 var(--art-brand), inset 0 2px 4px #234c441c;
}
.dial::before, .dial::after, .hand, .hand::before {
  position:absolute; content:''; background:var(--art-brand); border-radius:5px;
}
.dial::before, .dial::after { width:4px; height:7px; top:5px; left:34px; opacity:.5; }
.dial::after { transform:rotate(-90deg); top:34px; left:7px; }
.hand { top:33px; left:33px; width:6px; height:6px; }
.hand::before { top:-21px; left:1px; width:4px; height:24px; transform-origin:2px 24px; transform:rotate(49deg); }
.hand::after { content:''; position:absolute; top:-14px; left:1px; width:4px; height:18px; background:var(--art-brand); border-radius:5px; transform-origin:2px 17px; transform:rotate(-53deg); }
.art .pause-badge {
  top:61px; right:21px; width:40px; height:40px; border:3px solid white; border-radius:50%;
  background:linear-gradient(160deg,var(--art-accent),var(--art-brand)); box-shadow:0 3px 8px #1d343328;
}
.pause-badge::before { position:absolute; top:10px; left:11px; content:''; width:4px; height:14px; border-radius:2px; background:white; box-shadow:8px 0 white; }
.art .bubble { border-radius:19px; }
.art .echo { width:68px; height:52px; top:35px; right:17px; background:#f3c87a; transform:rotate(6deg); }
.art .voice { width:84px; height:62px; top:17px; left:18px; transform:rotate(-6deg); background:linear-gradient(145deg,var(--art-accent),var(--art-brand)); box-shadow:0 5px 10px #17353526; }
.bubble::after { content:''; position:absolute; bottom:-8px; width:18px; height:18px; background:inherit; border-radius:3px; }
.echo::after { right:11px; transform:skewY(32deg); }
.voice::after { left:12px; transform:skewY(-32deg); background:var(--art-brand); }
.ellipsis { width:8px; height:8px; background:white; margin:27px auto 0; border-radius:50%; box-shadow:-16px 0 white, 16px 0 white; }
.care-state.compact .art { transform: scale(.65); margin: -20px 0 -14px; }
.art-ground, .art-glint, .art-dot, .art-line, .art-star, .art-back,
.pass-back, .pass-stripe, .pass-front, .pass-chip,
.receipt, .receipt-paper, .receipt-head, .receipt-line, .receipt-total, .receipt-edge,
.bookmark, .ticket, .token-small, .token,
.calendar, .calendar-head, .calendar-days, .calendar-pin,
.person, .area-map, .area-pin, .area-route, .care-heart,
.invite-back, .invite-paper, .invite-fold, .invite-clock,
.staff-card, .staff-clip, .staff-photo, .staff-emblem,
.org-wing, .org-cap, .org-main, .org-window, .org-door, .org-roof, .org-base { position: absolute; box-sizing: border-box; }
.art .art-ground { left: 30px; bottom: 5px; width: 84px; height: 8px; border-radius: 50%; background: var(--art-brand); opacity: .13; }
.art .art-glint { z-index: 2; top: 10px; right: 12px; width: 2px; height: 12px; border-radius: 2px; background: var(--art-gold); }
.art .art-glint::after { content: ''; position: absolute; top: 5px; left: -5px; width: 12px; height: 2px; border-radius: 2px; background: var(--art-gold); }
.art .art-glint.is-small { top: 76px; right: auto; left: 13px; transform: scale(.65); }
.art .art-dot { top: 24px; left: 18px; width: 5px; height: 5px; border-radius: 50%; background: var(--art-accent); opacity: .5; }
.art .art-line { left: 11px; bottom: 16px; width: 46px; height: 4px; border-radius: 4px; background: rgba(255, 255, 255, .85); }
.art .art-line.is-short { bottom: 8px; width: 28px; background: rgba(255, 255, 255, .55); }
.art .art-star {
  width: 26px;
  height: 26px;
  background: var(--art-gold);
  clip-path: polygon(50% 0, 62% 35%, 99% 36%, 69% 58%, 80% 93%, 50% 72%, 20% 93%, 31% 58%, 1% 36%, 38% 35%);
}
.art .art-back { left: 33px; top: 24px; width: 60px; height: 68px; border: 2px solid var(--art-accent); border-radius: 10px; background: #fff; transform: rotate(-9deg); }

.art .pass-back { left: 34px; top: 15px; width: 92px; height: 58px; overflow: hidden; border: 2px solid var(--art-accent); border-radius: 10px; background: #fff; transform: rotate(9deg); }
.art .pass-stripe { left: 0; right: 0; top: 9px; height: 10px; background: var(--art-brand); }
.art .pass-front {
  left: 19px; top: 35px; width: 100px; height: 62px; border: 2px solid #fff; border-radius: 11px;
  background: linear-gradient(135deg, var(--art-accent), var(--art-brand));
  box-shadow: 0 5px 10px rgba(25, 42, 40, .16); transform: rotate(-7deg);
}
.art .member-crown { position: absolute; left: 50%; top: 50%; width: 38px; height: 37px; transform: translate(-50%, -50%); }
.art .pass-chip { left: 11px; top: 11px; width: 18px; height: 13px; border-radius: 4px; background: linear-gradient(135deg, #fbe3ae, #d9a24f); }

.art .receipt { left: 42px; top: 8px; width: 60px; height: 88px; }
.art .receipt-paper { left: 0; top: 0; width: 100%; height: 100%; border: 2px solid var(--art-accent); border-bottom: 0; border-radius: 9px 9px 0 0; background: #fff; }
.art .receipt-head { left: 16px; top: 10px; width: 24px; height: 6px; border-radius: 4px; background: var(--art-brand); }
.art .receipt-line { left: 8px; top: 27px; width: 23px; height: 4px; border-radius: 4px; background: var(--art-accent); opacity: .4; }
.art .receipt-line::after { content: ''; position: absolute; left: 31px; top: 0; width: 9px; height: 4px; border-radius: 4px; background: var(--art-accent); }
.art .receipt-line + .receipt-line { top: 39px; width: 18px; }
.art .receipt-total { left: 8px; right: 8px; top: 54px; height: 15px; border-top: 2px dashed var(--art-accent); }
.art .receipt-total::after { content: ''; position: absolute; right: 0; bottom: 0; width: 20px; height: 7px; border-radius: 4px; background: var(--art-gold); }
.art .receipt-edge { left: 0; top: 100%; display: flex; width: 100%; height: 6px; }
.art .receipt-tooth { position: relative; flex: 1; height: 6px; }
.art .receipt-tooth::after {
  content: ''; position: absolute; box-sizing: border-box; left: 1.75px; top: -4.25px; width: 8.5px; height: 8.5px;
  border-right: 2px solid var(--art-accent); border-bottom: 2px solid var(--art-accent); background: #fff; transform: rotate(45deg);
}

.art .bookmark {
  left: 55px; top: 9px; width: 52px; height: 86px; border-radius: 9px 9px 0 0;
  background: linear-gradient(180deg, var(--art-accent), var(--art-brand));
  clip-path: polygon(0 0, 100% 0, 100% 100%, 50% 80%, 0 100%);
}
.art .bookmark .art-star { left: 12px; top: 19px; width: 28px; height: 28px; }
.art-favorite .art-back::after { content: ''; position: absolute; left: 7px; top: 16px; width: 12px; height: 4px; border-radius: 4px; background: var(--art-accent); box-shadow: 0 11px var(--art-accent); opacity: .35; }

.art-ticket .art-back { left: 31px; top: 20px; width: 92px; height: 54px; transform: rotate(8deg); }
.art .ticket {
  left: 19px; top: 34px; width: 104px; height: 60px; border-radius: 9px; transform: rotate(-6deg);
  background:
    radial-gradient(circle at left, transparent 8px, var(--art-brand) 8.5px) left / 51% 100% no-repeat,
    radial-gradient(circle at right, transparent 8px, var(--art-brand) 8.5px) right / 51% 100% no-repeat;
}
.art .ticket::after { content: ''; position: absolute; top: 7px; bottom: 7px; right: 33px; border-left: 2px dashed rgba(255, 255, 255, .65); }
.art .ticket .art-line { left: 17px; bottom: 32px; width: 36px; }
.art .ticket .art-line.is-short { bottom: 20px; width: 24px; }
.art .ticket .art-star { right: 10px; top: 21px; width: 18px; height: 18px; }

.art .token-small { left: 28px; top: 56px; width: 40px; height: 40px; border: 3px solid #fff; border-radius: 50%; background: var(--art-accent); }
.art .token {
  left: 43px; top: 17px; width: 72px; height: 72px; border: 5px solid #fbe8bb; border-radius: 50%;
  background: linear-gradient(135deg, #f8da96, #dca044); box-shadow: 0 5px 11px rgba(122, 82, 24, .18);
}
.art .token .art-star { left: 13px; top: 13px; width: 36px; height: 36px; background: var(--art-brand); }

.art .calendar { left: 33px; top: 21px; width: 78px; height: 74px; overflow: hidden; border: 2px solid var(--art-accent); border-radius: 11px; background: #fff; }
.art .calendar-head { left: 0; right: 0; top: 0; height: 20px; background: var(--art-brand); }
.art .calendar-days { left: 7px; top: 27px; display: flex; flex-wrap: wrap; width: 60px; }
.art .calendar-day { position: relative; width: 14px; height: 12px; margin: 3px; border-radius: 3px; background: var(--art-accent); opacity: .25; }
.art .calendar-day.is-marked { background: var(--art-gold); opacity: 1; }
.art .calendar-pin { left: 50px; top: 14px; width: 6px; height: 15px; border-radius: 4px; background: var(--art-gold); }
.art .calendar-pin.is-right { left: 88px; }

.art .person { border-radius: 22px 22px 8px 8px; }
.art .person::before { content: ''; position: absolute; box-sizing: border-box; left: 50%; bottom: calc(100% + 2px); border-radius: 50%; }
.art .person.is-first { left: 29px; top: 50px; width: 46px; height: 45px; background: var(--art-brand); }
.art .person.is-first::before { width: 24px; height: 24px; margin-left: -12px; background: var(--art-brand); }
.art .person.is-second { left: 75px; top: 58px; width: 40px; height: 37px; background: var(--art-accent); }
.art .person.is-second::before { width: 21px; height: 21px; margin-left: -10.5px; background: var(--art-accent); }
.art .person.is-child { left: 58px; top: 72px; width: 32px; height: 24px; border: 2px solid #fff; background: var(--art-gold); }
.art .person.is-child::before { width: 19px; height: 19px; margin-left: -9.5px; border: 2px solid #fff; background: var(--art-gold); }

/* 服务区域用折叠地图和爱心定位。 */
.art .area-map {
  left: 22px; top: 54px; width: 100px; height: 45px;
  background: var(--art-accent);
  clip-path: polygon(7% 14%, 35% 0, 65% 14%, 93% 0, 100% 84%, 66% 100%, 34% 86%, 0 100%);
}
.area-map::before {
  content: ''; position: absolute; inset: 3px; clip-path: inherit;
  background: linear-gradient(90deg, var(--care-tint, #e8f2ec) 34%, #fff 34%, #fff 66%, var(--care-tint, #e8f2ec) 66%);
}
.art .area-route {
  left: 13px; top: 17px; width: 75px; height: 10px;
  border: dashed var(--art-gold); border-width: 0 0 3px; transform: rotate(-7deg);
}
.area-route::before, .area-route::after {
  content: ''; position: absolute; bottom: -5px; width: 7px; height: 7px;
  border-radius: 50%; background: var(--art-gold);
}
.area-route::before { left: 0; }
.area-route::after { right: 0; }
.art .area-pin {
  left: 46px; top: 10px; width: 52px; height: 52px; border-radius: 50% 50% 50% 6px;
  transform: rotate(-45deg); background: linear-gradient(175deg, var(--art-accent), var(--art-brand));
  box-shadow: -3px 4px 6px rgba(25,42,40,.15);
}
.art .care-heart {
  width: 14px; height: 14px; left: 17px; top: 21px;
  background: white; border-radius: 0 0 0 2px;
}
.care-heart::before, .care-heart::after {
  content: ''; position: absolute; width: 14px; height: 14px; background: white; border-radius: 50%;
}
.care-heart::before { left: 0; top: -7px; }
.care-heart::after { left: 7px; top: 0; }

/* 待接单是一封待回复的邀请，跟交易凭据区分。 */
.art .invite-back, .art .invite-fold {
  left: 30px; top: 12px; width: 84px; height: 82px; border-radius: 9px;
}
.art .invite-back {
  background: var(--art-brand); clip-path: polygon(0 36%, 48% 1%, 52% 1%, 100% 36%, 100% 100%, 0 100%);
}
.art .invite-paper {
  left: 40px; top: 23px; width: 64px; height: 52px; border: 2px solid var(--art-accent);
  border-radius: 6px; background: #fff;
}
.invite-paper::before, .invite-paper::after {
  content: ''; position: absolute; left: 11px; height: 4px; border-radius: 4px;
}
.invite-paper::before { top: 10px; width: 24px; background: var(--art-gold); }
.invite-paper::after { top: 20px; width: 38px; background: var(--art-accent); opacity: .45; }
.art .invite-fold {
  overflow: hidden;
  background: linear-gradient(155deg, var(--art-brand) 34%, var(--art-accent) 73%);
  clip-path: polygon(0 36%, 50% 68%, 100% 36%, 100% 100%, 0 100%);
}
.invite-fold::after {
  content: ''; position: absolute; inset: 0; background: linear-gradient(160deg, var(--art-accent) 66%, var(--art-brand));
  clip-path: polygon(0 100%, 50% 61%, 100% 100%);
}
.art .invite-clock, .art .staff-emblem {
  left: 90px; top: 66px; width: 33px; height: 33px; border: 3px solid #fff;
  border-radius: 50%; background: linear-gradient(145deg, #f1c577, #d99639); box-shadow: 0 3px 6px rgba(25,42,40,.14);
}
.invite-clock::before, .invite-clock::after {
  content: ''; position: absolute; left: 12px; width: 3px; top: 5px; height: 10px; background: #fff; border-radius: 2px;
}
.invite-clock::after { top: 12px; height: 8px; transform-origin: center 1.5px; transform: rotate(-60deg); }

/* 陪诊师用人员工牌，家庭档案保留家庭头像。 */
.art .staff-card {
  width: 68px; height: 75px; left: 38px; top: 22px; border: 3px solid var(--art-accent);
  border-radius: 11px; background: linear-gradient(#fff, var(--care-tint, #e8f2ec)); box-shadow: 0 4px 7px rgba(25,42,40,.12);
}
.art .staff-clip {
  left: 19px; top: -13px; width: 24px; height: 18px; border-radius: 6px;
  background: var(--art-brand);
}
.staff-clip::before, .staff-card::after {
  content: ''; position: absolute; border-radius: 3px; height: 4px;
}
.staff-clip::before { left: 6px; top: 5px; width: 12px; background: #fff; }
.staff-card::after { left: 15px; bottom: 7px; width: 32px; background: var(--art-accent); opacity: .4; }
.art .staff-photo {
  top: 35px; left: 12px; width: 38px; height: 18px; border-radius: 21px 21px 5px 5px;
  background: var(--art-brand);
}
.staff-photo::before { content: ''; position: absolute; left: 9px; top: -23px; width: 20px; height: 20px; background: var(--art-accent); border-radius: 50%; }
.art .staff-emblem { left: 84px; top: 67px; }
.art .staff-emblem .care-heart { top: 8px; left: 6.5px; transform: rotate(-45deg) scale(.61); }

.art .org-wing { left: 25px; top: 52px; width: 28px; height: 50px; border: 2px solid var(--art-accent); border-bottom: 0; border-radius: 6px 6px 0 0; background: #fff; }
.art .org-wing.is-right { left: 91px; }
.art .org-wing .org-window { left: 5px; top: 8px; width: 8px; height: 8px; }
.art .org-wing.is-right .org-window { left: 11px; }
.art .org-wing .org-window.is-low { top: 24px; }
.art .org-cap { left: 60px; top: 13px; width: 24px; height: 11px; border-radius: 5px 5px 0 0; background: var(--art-accent); }
.art .org-main { left: 47px; top: 26px; width: 50px; height: 76px; border: 2px solid var(--art-accent); border-bottom: 0; background: #fff; }
.art .org-roof { left: 42px; top: 21px; width: 60px; height: 9px; border-radius: 4px; background: var(--art-brand); }
.art .org-window { left: 9px; top: 12px; width: 10px; height: 10px; border-radius: 3px; background: var(--art-accent); opacity: .35; }
.art .org-window.is-right { left: 27px; }
.art .org-window.is-low { top: 29px; }
.art .org-window.is-lit { background: var(--art-gold); opacity: 1; }
.art .org-door { left: 16px; bottom: 0; width: 14px; height: 21px; border-radius: 7px 7px 0 0; background: var(--art-gold); }
.art .org-base { left: 20px; top: 101px; width: 104px; height: 3px; border-radius: 3px; background: var(--art-brand); }

/* 整页空状态：占满 flex 父级剩余高度并居中 */
.page-status.is-fill {
  flex: 1 0 auto;
  display: flex;
  flex-direction: column;
  justify-content: center;
  width: 100%;
  min-height: 0;
  padding: clamp(16px, 4vh, 40px) 16px;
}
.is-fill .status-card { width: 100%; }
.is-fill .status-title { font-size: 19px; }
.is-fill .status-description { font-size: 14px; max-width: 280px; }
@media (max-height: 600px) {
  .page-status.is-fill { padding-top: 8px; padding-bottom: 8px; }
  .is-fill .art, .is-fill .illustration { transform: scale(.8); margin: -11px 0 1px; }
  .is-fill .status-actions { margin-top: 16px; }
}
/* #ifdef PEIZHEN_PREVIEW */
.page-status.entry-second {
  --status-action:var(--care-action);
  --status-ink:var(--care-link);
  --status-tint:var(--care-tint);
  padding:clamp(68px, 15vh, 136px) 32rpx calc(28px + env(safe-area-inset-bottom));
  min-height:0;
  background:transparent;
}
.page-status.entry-second.is-fill { padding-top:clamp(16px, 4vh, 40px); padding-bottom:clamp(16px, 4vh, 40px); }
.entry-second .status-card { padding:0; border:0; background:transparent; }
.entry-second .status-title { color:var(--care-text); font-size:17px; }
.entry-second .status-description { font-size:13px; color:var(--care-muted); max-width:265px; }
.entry-second .status-actions { max-width:176px; }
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
.entry-third .status-actions { max-width:420rpx; }
.entry-third .status-action { border-radius:var(--care-button-radius, 999px); font-size:15px; line-height:44px; min-height:44px; }
.entry-third .status-symbol.error, .entry-third .status-symbol.empty {
  width:32rpx; height:36rpx; border:3rpx solid; border-radius:6rpx;
}
.entry-third .status-symbol.error::after, .entry-third .status-symbol.empty::after {
  content:''; position:absolute; top:8rpx; left:6rpx; right:6rpx; height:3rpx;
  background:currentColor; box-shadow:0 8rpx currentColor;
}
/* #endif */
/* 空结果的图标与标题共用一组尺寸，边距对称。短屏内容可自然向下滚动。 */
.page-status.empty-result { padding:24px 16px; }
.empty-result .status-message { gap:10px; }
.empty-result .art { margin-bottom:2px; }
.empty-result .status-title { font-size:18px; font-weight:600; line-height:1.45; overflow-wrap:anywhere; }
.empty-result .status-actions { margin-top:20px; }
@media (max-height:600px) {
  .page-status.empty-result { padding-block:16px; }
  .empty-result .art { margin:-10px 0 -8px; }
}
</style>
