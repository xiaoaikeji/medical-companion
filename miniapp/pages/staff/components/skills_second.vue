<script setup>
defineProps({
  overall: { type: Object, required: true },
  summary: { type: Object, required: true },
  certs: { type: Array, default: () => [] },
  regionInfo: { type: Object, required: true },
  projects: { type: Array, default: () => [] },
  demoMode: Boolean,
  pendingReviewLabels: { type: Array, default: () => [] },
  blockedCount: { type: Number, default: 0 },
})

const emit = defineEmits([
  'open-renew',
  'set-preference',
  'toggle-project',
  'blocked-tap',
  'preview-review',
  'preview-block',
])

function onSwitchChange(item) {
  if (item.blocked) {
    emit('blocked-tap', item.id)
    return
  }
  emit('toggle-project', item.id)
}
function onBlockedTap(item) {
  if (item.blocked) emit('blocked-tap', item.id)
}
</script>

<template>
  <view class="b-skills">
    <view class="overview">
      <view class="who-row">
        <view class="who-main">
          <text class="who-name">{{ overall.name }}</text>
          <text v-if="overall.title" class="who-title">{{ overall.title }}</text>
        </view>
        <view class="state-pill" :class="overall.tone">
          <text class="state-dot" aria-hidden="true" />
          <text>{{ overall.badge }}</text>
        </view>
      </view>
      <view v-if="overall.overallExpired" class="overall-alert" role="alert">
        <image class="alert-icon" src="/static/care/order-watch.svg" aria-hidden="true" />
        <text class="alert-text">{{ overall.note }}</text>
      </view>
      <view v-else class="overview-note">{{ overall.note }}</view>
    </view>

    <view class="paper stats-card">
      <view class="stat-col">
        <text class="stat-num">{{ summary.validCerts }}<text class="stat-den">/{{ summary.totalCerts }}</text></text>
        <text class="stat-label">有效能力</text>
      </view>
      <view class="stat-sep" aria-hidden="true" />
      <view class="stat-col">
        <text class="stat-num" :class="{ warn: summary.attentionCerts > 0 }">{{ summary.attentionCerts }}</text>
        <text class="stat-label">待核/续审</text>
      </view>
      <view class="stat-sep" aria-hidden="true" />
      <view class="stat-col">
        <text class="stat-num">{{ summary.willingProjects }}<text class="stat-den">/{{ summary.totalProjects }}</text></text>
        <text class="stat-label">愿接项目</text>
      </view>
    </view>

    <view class="paper section-card">
      <view class="section-head">
        <view class="head-left">
          <image class="head-icon tint-icon" src="/static/care/shield.png" aria-hidden="true" />
          <text class="section-title">技能与资质</text>
        </view>
        <text class="head-sub">{{ certs.length ? certs.length + ' 项记录' : '暂无记录' }}</text>
      </view>

      <view v-if="!certs.length" class="empty-box">
        <image class="empty-art" src="/static/care/order-blank.svg" aria-hidden="true" />
        <view class="empty-title">暂无技能或资质记录</view>
        <view class="empty-desc">能力登记、核验结果与有效期以平台核实为准。</view>
      </view>

      <view v-else class="cert-list">
        <view v-for="(c, idx) in certs" :key="c.id" class="cert-item" :class="{ first: idx === 0 }">
          <view class="cert-top">
            <view class="cert-main">
              <view class="cert-name-row">
                <text class="cert-name">{{ c.name }}</text>
                <text v-if="c.categoryLabel" class="cat-tag">{{ c.categoryLabel }}</text>
              </view>
              <view class="cert-meta">
                <text class="cert-badge" :class="c.statusTone">{{ c.statusLabel }}</text>
                <text class="cert-validity">{{ c.validityText }}</text>
              </view>
            </view>
            <view
              v-if="c.canRenew"
              class="renew-btn"
              :class="{ urgent: !c.effective || (c.renewal && c.renewal.status === '已驳回') }"
              hover-class="btn-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="emit('open-renew', c.id)"
            >{{ c.actionLabel }}</view>
          </view>

          <view v-if="c.renewal" class="renewal-box" :class="c.renewal.tone">
            <view class="renewal-top">
              <text class="renewal-label">{{ c.renewal.statusLabel }}</text>
              <text v-if="c.renewal.expiresText" class="renewal-date">{{ c.renewal.expiresText }}</text>
            </view>
            <view v-if="c.renewal.reason" class="renewal-reason">退回原因：{{ c.renewal.reason }}</view>
            <view v-if="c.renewal.note" class="renewal-note">{{ c.renewal.note }}</view>
          </view>
        </view>
      </view>

      <view class="section-foot">续审通过并生效前不替换原证，与整体资格分开计算。</view>
    </view>

    <view class="paper section-card">
      <view class="section-head">
        <view class="head-left">
          <image class="head-icon" src="/static/care/order-visit.svg" aria-hidden="true" />
          <text class="section-title">服务地区与偏好</text>
        </view>
      </view>

      <view class="info-row">
        <text class="info-key">主地区</text>
        <text class="info-val">{{ regionInfo.mainRegion }}</text>
      </view>
      <view class="info-row">
        <text class="info-key">审核范围</text>
        <view class="info-val-wrap">
          <text class="info-val" :class="{ unverified: regionInfo.auditScopeUnverified }">{{ regionInfo.auditScope }}</text>
          <text v-if="regionInfo.auditScopeNote" class="unverified-tip">{{ regionInfo.auditScopeNote }}</text>
        </view>
      </view>

      <view class="pref-block">
        <view class="pref-label">新单地区偏好</view>
        <view class="pref-grid">
          <view
            class="pref-option"
            :class="{ selected: regionInfo.preference === '按审核范围' }"
            hover-class="row-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="radio"
            :aria-checked="regionInfo.preference === '按审核范围'"
            @tap="emit('set-preference', '按审核范围')"
          >
            <view class="pref-head">
              <text class="pref-name">按审核范围</text>
              <view class="radio-ring" :class="{ on: regionInfo.preference === '按审核范围' }" aria-hidden="true" />
            </view>
            <text class="pref-desc">仅限已核准范围</text>
          </view>

          <view
            class="pref-option"
            :class="{ selected: regionInfo.preference === '仅主地区' }"
            hover-class="row-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="radio"
            :aria-checked="regionInfo.preference === '仅主地区'"
            @tap="emit('set-preference', '仅主地区')"
          >
            <view class="pref-head">
              <text class="pref-name">仅主地区</text>
              <view class="radio-ring" :class="{ on: regionInfo.preference === '仅主地区' }" aria-hidden="true" />
            </view>
            <text class="pref-desc">{{ regionInfo.onlyMainDesc }}</text>
          </view>
        </view>
      </view>
    </view>

    <view class="paper section-card">
      <view class="section-head">
        <view class="head-left">
          <image class="head-icon" src="/static/care/staff-case.svg" aria-hidden="true" />
          <text class="section-title">接单项目偏好</text>
        </view>
        <text class="head-sub">{{ projects.length ? summary.willingProjects + ' 项愿接' : '暂无项目' }}</text>
      </view>

      <view v-if="!projects.length" class="empty-box compact">
        <view class="empty-title">暂无可配置项目</view>
        <view class="empty-desc">服务项目需经平台核定范围后再设置接单偏好。</view>
      </view>

      <view v-else class="proj-list">
        <view v-for="(item, idx) in projects" :key="item.id" class="proj-row" :class="{ first: idx === 0 }">
          <view class="proj-info">
            <view class="proj-name">{{ item.name }}</view>
            <view v-if="item.blocked || item.qualifiers.length" class="proj-tags">
              <text v-if="item.blocked" class="proj-tag danger">平台已限制</text>
              <text v-for="q in item.qualifiers" :key="q" class="proj-tag warn">{{ q }}</text>
            </view>
            <view class="proj-sub" :class="{ danger: item.blocked }">{{ item.statusText }}</view>
          </view>
          <view class="switch-slot" @tap="onBlockedTap(item)">
            <switch
              class="proj-switch"
              color="#ed702e"
              :aria-label="item.name"
              :disabled="item.blocked"
              :checked="item.checked"
              @change="onSwitchChange(item)"
            />
          </view>
        </view>
      </view>

      <view class="section-foot">仅改新单意愿，不解除平台限制，不等于获派单资格。</view>
    </view>

    <view v-if="demoMode && (pendingReviewLabels.length || projects.length)" class="dev-zone">
      <view class="dev-title">开发预览 · 仅静态演示（非本人自批或解限）</view>
      <view class="dev-actions">
        <picker
          v-if="pendingReviewLabels.length"
          :range="pendingReviewLabels"
          @change="emit('preview-review', $event.detail.value)"
        >
          <view class="dev-link" hover-class="btn-press" aria-role="button">模拟平台审核续审 ›</view>
        </picker>
        <picker
          v-if="projects.length"
          :range="['平台限制第一项', '恢复平台权限']"
          @change="emit('preview-block', $event.detail.value)"
        >
          <view class="dev-link" hover-class="btn-press" aria-role="button">
            模拟平台项目权限{{ blockedCount ? '（已限 ' + blockedCount + ' 项）' : '' }} ›
          </view>
        </picker>
      </view>
    </view>
  </view>
</template>

<style scoped lang="scss">
.b-skills {
  --sk-ok: #1b6f4a;
  --sk-ok-bg: #edf8f2;
  --sk-warn: #9a4b0b;
  --sk-warn-bg: #fff6e8;
  --sk-danger: #b0301b;
  --sk-danger-bg: #fff2ef;
  --sk-danger-edge: #f3c4b9;
  --sk-surface: #faf8f5;
  --sk-edge: #eae4dc;
  background: var(--care-background);
  color: var(--care-text);
  font-size: max(14px, 27rpx);
  line-height: 1.45;
  padding-bottom: calc(40rpx + env(safe-area-inset-bottom, 0px));
  font-variant-numeric: tabular-nums;
}

.b-skills view {
  box-sizing: border-box;
}

.overview {
  background: linear-gradient(155deg, #ffe5c2, #fff3e1 62%, #fff8f0);
  padding: 24rpx 32rpx 56rpx;
  color: #6d3b1c;
}

.who-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  flex-wrap: wrap;
}

.who-main {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 8rpx 14rpx;
  min-width: 0;
  flex: 1;
}

.who-name {
  font-size: max(18px, 36rpx);
  font-weight: 650;
  color: #4f2811;
  line-height: 1.3;
  overflow-wrap: anywhere;
}

.who-title {
  font-size: max(12px, 24rpx);
  color: #755238;
}

.state-pill {
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  flex: none;
  padding: 6rpx 16rpx;
  border-radius: 999rpx;
  font-size: max(12px, 23rpx);
  font-weight: 600;
  line-height: 1.3;
  background: #fffaf3;
  color: var(--care-link);
}

.state-pill.ok {
  background: var(--sk-ok-bg);
  color: var(--sk-ok);
}

.state-pill.muted {
  background: #f2eee9;
  color: #5e554d;
}

.state-pill.danger {
  background: var(--sk-danger-bg);
  color: var(--sk-danger);
}

.state-dot {
  width: 11rpx;
  height: 11rpx;
  border-radius: 50%;
  background: currentColor;
}

.overview-note {
  margin-top: 14rpx;
  font-size: max(13px, 25rpx);
  color: #755238;
  line-height: 1.5;
}

.overall-alert {
  display: flex;
  align-items: flex-start;
  gap: 12rpx;
  margin-top: 18rpx;
  padding: 16rpx 18rpx;
  border-radius: 12rpx;
  background: var(--sk-danger-bg);
  border: 1px solid var(--sk-danger-edge);
  color: var(--sk-danger);
}

.alert-icon {
  width: 30rpx;
  height: 30rpx;
  flex: none;
  margin-top: 4rpx;
}

.alert-text {
  flex: 1;
  min-width: 0;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  line-height: 1.5;
  overflow-wrap: anywhere;
}

.paper {
  margin: 20rpx 24rpx 0;
  background: #ffffff;
  border-radius: 18rpx;
  overflow: hidden;
}

.stats-card {
  position: relative;
  display: flex;
  align-items: center;
  margin-top: -32rpx;
  padding: 24rpx 16rpx;
}

.stat-col {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 4rpx;
}

.stat-sep {
  width: 1px;
  height: 44rpx;
  background: var(--care-border);
  flex: none;
}

.stat-num {
  font-size: max(19px, 38rpx);
  font-weight: 700;
  color: var(--care-text);
  line-height: 1.25;
}

.stat-num.warn {
  color: var(--care-price);
}

.stat-den {
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-muted);
}

.stat-label {
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}

.section-card {
  padding: 24rpx 26rpx 22rpx;
}

.section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  padding-bottom: 16rpx;
  border-bottom: 1px solid var(--care-border);
}

.head-left {
  display: flex;
  align-items: center;
  gap: 12rpx;
  min-width: 0;
}

.head-icon {
  width: 34rpx;
  height: 34rpx;
  flex: none;
}

.tint-icon {
  filter: sepia(1) saturate(1.45);
}

.section-title {
  font-size: max(16px, 31rpx);
  font-weight: 650;
  color: var(--care-text);
  line-height: 1.3;
}

.head-sub {
  flex: none;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
}

.empty-box {
  padding: 36rpx 16rpx 28rpx;
  text-align: center;
}

.empty-box.compact {
  padding: 28rpx 12rpx 20rpx;
}

.empty-art {
  width: 112rpx;
  height: 118rpx;
  margin: 0 auto 12rpx;
  display: block;
}

.empty-title {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
}

.empty-desc {
  margin-top: 8rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  line-height: 1.5;
}

.cert-item {
  padding: 22rpx 0;
  border-top: 1px solid var(--care-border);
}

.cert-item.first {
  border-top: 0;
  padding-top: 18rpx;
}

.cert-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
}

.cert-main {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
}

.cert-name-row {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8rpx 10rpx;
}

.cert-name {
  font-size: max(15px, 30rpx);
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.4;
}

.cat-tag {
  flex: none;
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: var(--sk-surface);
  color: #635b53;
  font-size: max(11px, 21rpx);
  font-weight: 500;
  line-height: 1.35;
}

.cert-meta {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8rpx 12rpx;
  margin-top: 10rpx;
}

.cert-badge {
  flex: none;
  padding: 3rpx 12rpx;
  border-radius: 6rpx;
  font-size: max(11px, 22rpx);
  font-weight: 600;
  line-height: 1.35;
}

.cert-badge.ok {
  background: var(--sk-ok-bg);
  color: var(--sk-ok);
}

.cert-badge.warn {
  background: var(--sk-warn-bg);
  color: var(--sk-warn);
}

.cert-badge.danger {
  background: var(--sk-danger-bg);
  color: var(--sk-danger);
}

.cert-badge.muted {
  background: #f0eeeb;
  color: #5e554d;
}

.cert-validity {
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  line-height: 1.4;
}

.renew-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  min-height: 44px;
  padding: 0 22rpx;
  border: 1px solid #efb38c;
  border-radius: 9rpx;
  background: #ffffff;
  color: var(--care-link);
  font-size: max(13px, 25rpx);
  font-weight: 600;
  white-space: nowrap;
  user-select: none;
  transition: transform 120ms ease-out, background-color 120ms ease-out;
}

.renew-btn.urgent {
  border-color: var(--care-action);
  background: var(--care-action);
  color: #ffffff;
}

.action-muted {
  flex: none;
  min-width: 72rpx;
  text-align: right;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  font-weight: 500;
}

.renewal-box {
  margin-top: 14rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: var(--sk-surface);
}

.renewal-box.warn {
  background: var(--sk-warn-bg);
}

.renewal-box.danger {
  background: var(--sk-danger-bg);
}

.renewal-box.ok {
  background: var(--sk-ok-bg);
}

.renewal-box.muted {
  background: #f3f1ee;
}

.renewal-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 6rpx 12rpx;
}

.renewal-label {
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: var(--care-text);
}

.renewal-box.warn .renewal-label {
  color: var(--sk-warn);
}

.renewal-box.danger .renewal-label {
  color: var(--sk-danger);
}

.renewal-box.ok .renewal-label {
  color: var(--sk-ok);
}

.renewal-box.muted .renewal-label {
  color: #625a53;
}

.renewal-date {
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}

.renewal-reason {
  margin-top: 8rpx;
  font-size: max(12px, 24rpx);
  font-weight: 500;
  color: var(--sk-danger);
  line-height: 1.5;
  overflow-wrap: anywhere;
}

.renewal-note {
  margin-top: 6rpx;
  font-size: max(12px, 24rpx);
  color: #5c534b;
  line-height: 1.5;
  overflow-wrap: anywhere;
}

.section-foot {
  margin-top: 12rpx;
  padding-top: 14rpx;
  border-top: 1px solid var(--care-border);
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.55;
}

.info-row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 20rpx;
  min-height: 46px;
  padding: 20rpx 0;
  border-bottom: 1px solid var(--care-border);
}

.info-key {
  flex: none;
  font-size: max(14px, 28rpx);
  color: var(--care-muted);
  line-height: 1.45;
}

.info-val-wrap {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 6rpx;
}

.info-val {
  min-width: 0;
  text-align: right;
  font-size: max(14px, 28rpx);
  font-weight: 500;
  color: var(--care-text);
  line-height: 1.45;
  overflow-wrap: anywhere;
}

.info-row > .info-val {
  flex: 1;
}

.info-val.unverified {
  color: var(--sk-warn);
}

.unverified-tip {
  text-align: right;
  font-size: max(12px, 22rpx);
  color: var(--care-muted);
  line-height: 1.45;
}

.pref-block {
  padding-top: 20rpx;
}

.pref-label {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--care-text);
  margin-bottom: 14rpx;
}

.pref-grid {
  display: flex;
  gap: 14rpx;
}

.pref-option {
  flex: 1;
  min-width: 0;
  min-height: 48px;
  padding: 18rpx 18rpx;
  border: 1px solid var(--sk-edge);
  border-radius: 12rpx;
  background: var(--sk-surface);
  user-select: none;
  transition: background-color 140ms ease-out, border-color 140ms ease-out;
}

.pref-option.selected {
  background: var(--care-tint);
  border-color: #ef9c64;
}

.pref-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8rpx;
}

.pref-name {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.3;
}

.pref-option.selected .pref-name {
  color: var(--care-link);
}

.radio-ring {
  width: 30rpx;
  height: 30rpx;
  flex: none;
  border-radius: 50%;
  border: 2rpx solid #c8c0b6;
  background: #ffffff;
  position: relative;
}

.radio-ring.on {
  border-color: var(--care-action);
  background: var(--care-action);
}

.radio-ring.on::after {
  content: '';
  position: absolute;
  left: 50%;
  top: 50%;
  width: 12rpx;
  height: 12rpx;
  border-radius: 50%;
  background: #ffffff;
  transform: translate(-50%, -50%);
}

.pref-desc {
  display: block;
  margin-top: 8rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.4;
  overflow-wrap: anywhere;
}

.proj-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 54px;
  padding: 20rpx 0;
  border-top: 1px solid var(--care-border);
}

.proj-row.first {
  border-top: 0;
  padding-top: 18rpx;
}

.proj-info {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
}

.proj-name {
  font-size: max(15px, 29rpx);
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.4;
}

.proj-tags {
  display: flex;
  flex-wrap: wrap;
  gap: 8rpx;
  margin-top: 8rpx;
}

.proj-tag {
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  font-size: max(11px, 21rpx);
  font-weight: 500;
  line-height: 1.35;
}

.proj-tag.danger {
  background: var(--sk-danger-bg);
  color: var(--sk-danger);
}

.proj-tag.warn {
  background: var(--sk-warn-bg);
  color: var(--sk-warn);
}

.proj-sub {
  margin-top: 6rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.4;
}

.proj-sub.danger {
  color: var(--sk-danger);
}

.switch-slot {
  flex: none;
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  padding-left: 4rpx;
}

.dev-zone {
  margin: 26rpx 24rpx 0;
  padding: 18rpx 22rpx 8rpx;
  border-radius: 14rpx;
  background: #eeebe6;
  text-align: center;
}

.dev-title {
  font-size: max(11px, 22rpx);
  color: #675e56;
  line-height: 1.45;
}

.dev-actions {
  display: flex;
  flex-direction: column;
  margin-top: 6rpx;
}

.dev-link {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-link);
  user-select: none;
}

.btn-press {
  transform: scale(0.975);
  opacity: 0.88;
}

.row-press {
  background: #f5eee6;
}

@media (max-width: 340px) {
  .overview {
    padding: 20rpx 24rpx 50rpx;
  }
  .paper,
  .dev-zone {
    margin-left: 18rpx;
    margin-right: 18rpx;
  }
  .section-card {
    padding: 20rpx 20rpx 18rpx;
  }
  .pref-grid {
    flex-direction: column;
    gap: 12rpx;
  }
  .renew-btn {
    padding: 0 18rpx;
  }
}

@media (prefers-reduced-motion: reduce) {
  .renew-btn,
  .pref-option {
    transition: none;
  }
  .btn-press {
    transform: none;
  }
}
</style>
