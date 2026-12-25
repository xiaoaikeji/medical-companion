<script setup>
defineProps({
  overview: { type: Object, required: true },
  form: { type: Object, required: true },
  preview: { type: Object, required: true },
  leaves: { type: Array, default: () => [] },
  demoMode: Boolean,
  previewActionLabels: { type: Array, default: () => [] },
})

const emit = defineEmits([
  'change-date',
  'change-time',
  'input-reason',
  'open-submit',
  'open-revoke',
  'preview-decide',
])

function onDateChange(index, event) {
  emit('change-date', { index, value: event?.detail?.value || '' })
}
function onTimeChange(index, event) {
  emit('change-time', { index, value: event?.detail?.value || '' })
}
function onReasonInput(event) {
  emit('input-reason', event?.detail?.value ?? '')
}
function onSubmitTap() {
  emit('open-submit')
}
function onRevokeTap(leaveNo) {
  emit('open-revoke', leaveNo)
}
function onPreviewChange(event) {
  emit('preview-decide', Number(event?.detail?.value))
}
</script>

<template>
  <view class="b-leave">
    <view class="overview">
      <view class="who-row">
        <view class="who-main">
          <text class="who-name">{{ overview.name }}</text>
          <text v-if="overview.title" class="who-title">{{ overview.title }}</text>
        </view>
        <view class="state-pill" :class="overview.stateTone">
          <text class="state-dot" aria-hidden="true" />
          <text>{{ overview.stateLabel }}</text>
        </view>
      </view>
      <view class="overview-note">{{ overview.zone }} · 暂停冲突新单，已接单仍须履约，客服逐笔处理</view>
    </view>

    <view class="paper form-card">
      <view class="section-head">
        <view class="head-left">
          <image class="head-icon" src="/static/care/order-watch.svg" aria-hidden="true" />
          <text class="section-title">申请请假</text>
        </view>
        <text v-if="form.crossDay" class="cross-pill">跨天</text>
      </view>

      <view class="time-group">
        <view class="field-block">
          <view class="field-label">开始时间</view>
          <view class="picker-pair">
            <picker
              class="picker-cell date-cell"
              mode="date"
              :value="form.startDate"
              @change="onDateChange(0, $event)"
            >
              <view
                class="picker-box"
                hover-class="lv-press"
                :hover-start-time="0"
                :hover-stay-time="90"
              >
                <text class="picker-val" :class="{ placeholder: !form.startDate }">{{ form.startDate || '选择日期' }}</text>
                <view class="chevron" aria-hidden="true" />
              </view>
            </picker>
            <picker
              class="picker-cell time-cell"
              mode="time"
              :value="form.startTime || '09:00'"
              @change="onTimeChange(0, $event)"
            >
              <view
                class="picker-box"
                hover-class="lv-press"
                :hover-start-time="0"
                :hover-stay-time="90"
              >
                <text class="picker-val" :class="{ placeholder: !form.startTime }">{{ form.startTime || '选择时间' }}</text>
                <view class="chevron" aria-hidden="true" />
              </view>
            </picker>
          </view>
        </view>

        <view class="field-block">
          <view class="field-label-row">
            <text class="field-label">结束时间</text>
          </view>
          <view class="picker-pair">
            <picker
              class="picker-cell date-cell"
              mode="date"
              :value="form.endDate"
              :start="form.startDate || undefined"
              @change="onDateChange(1, $event)"
            >
              <view
                class="picker-box"
                hover-class="lv-press"
                :hover-start-time="0"
                :hover-stay-time="90"
              >
                <text class="picker-val" :class="{ placeholder: !form.endDate }">{{ form.endDate || '选择日期' }}</text>
                <view class="chevron" aria-hidden="true" />
              </view>
            </picker>
            <picker
              class="picker-cell time-cell"
              mode="time"
              :value="form.endTime || '18:00'"
              @change="onTimeChange(1, $event)"
            >
              <view
                class="picker-box"
                hover-class="lv-press"
                :hover-start-time="0"
                :hover-stay-time="90"
              >
                <text class="picker-val" :class="{ placeholder: !form.endTime }">{{ form.endTime || '选择时间' }}</text>
                <view class="chevron" aria-hidden="true" />
              </view>
            </picker>
          </view>
        </view>

        <view v-if="form.rangeError" class="inline-alert danger" role="alert">{{ form.rangeError }}</view>
        <view v-else-if="form.durationText" class="duration-bar" :class="{ cross: form.crossDay }">
          <text>{{ form.durationText }}</text>
        </view>
      </view>

      <view class="reason-block">
        <view class="field-label-row">
          <text class="field-label">请假原因<text class="req-star">*</text></text>
          <text class="char-count">{{ form.reasonLength }}/{{ form.maxReasonLength }}</text>
        </view>
        <textarea
          class="reason-input"
          :class="{ 'input-error': form.errorField === 'reason' }"
          :value="form.reason"
          :maxlength="form.maxReasonLength"
          :cursor-spacing="100"
          placeholder="请简述请假原因，如家中有事或临时就医"
          placeholder-class="reason-placeholder"
          @input="onReasonInput"
        />
        <view class="privacy-note">仅本人和有权后台人员可见，不向用户展示</view>
      </view>

      <view v-if="preview.visible" class="preview-block">
        <view class="preview-head">
          <text class="preview-title">影响预约预览</text>
          <text class="preview-count" :class="{ busy: preview.total > 0 }">{{ preview.total }} 笔</text>
        </view>

        <view v-if="!preview.total" class="preview-empty">该时段暂无重叠预约，提交后仅暂停该时段新单。</view>

        <template v-else>
          <view class="cat-chips">
            <view
              v-for="c in preview.counts"
              :key="c.key"
              class="cat-chip"
              :class="c.tone"
            >
              <text>{{ c.label }} {{ c.count }}</text>
            </view>
          </view>

          <view class="impact-list">
            <view v-for="item in preview.items" :key="item.key" class="impact-item" :class="item.tone">
              <view class="impact-top">
                <text class="impact-badge" :class="item.tone">{{ item.categoryLabel }}</text>
                <text class="impact-kind">{{ item.kindLabel }}</text>
              </view>
              <view class="impact-time">{{ item.timeText }}</view>
              <view v-if="item.serviceName || item.no" class="impact-sub">
                <text v-if="item.serviceName">{{ item.serviceName }}</text>
                <text v-if="item.serviceName && item.no"> · </text>
                <text v-if="item.no">{{ item.no }}</text>
              </view>
              <view v-if="item.note" class="impact-note">{{ item.note }}</view>
            </view>
          </view>
        </template>
      </view>

      <view
        v-if="form.formError && form.formError !== form.rangeError"
        class="inline-alert danger form-err"
        role="alert"
      >{{ form.formError }}</view>

      <view
        class="submit-btn"
        :class="{ disabled: form.submitting }"
        hover-class="lv-press"
        :hover-start-time="0"
        :hover-stay-time="90"
        aria-role="button"
        :aria-disabled="form.submitting"
        @tap="onSubmitTap"
      >{{ form.submitting ? '提交中...' : '提交申请' }}</view>
    </view>

    <view class="paper list-card">
      <view class="section-head">
        <view class="head-left">
          <image class="head-icon" src="/static/care/staff-case.svg" aria-hidden="true" />
          <text class="section-title">处理进度</text>
        </view>
        <text class="head-sub">{{ leaves.length ? leaves.length + ' 条记录' : '暂无记录' }}</text>
      </view>

      <view v-if="!leaves.length" class="empty-box">
        <image class="empty-art" src="/static/care/order-blank.svg" aria-hidden="true" />
        <view class="empty-title">暂无请假记录</view>
        <view class="empty-desc">提交请假后，可在此查看状态与逐单处理进度。</view>
      </view>

      <view v-else class="leave-list">
        <view v-for="(l, idx) in leaves" :key="l.no" class="leave-item" :class="{ first: idx === 0 }">
          <view class="leave-head">
            <view class="leave-span">
              <text class="leave-time">{{ l.timeText }}</text>
              <text v-if="l.crossDay" class="cross-mini">跨天</text>
            </view>
            <text class="status-badge" :class="l.statusTone">{{ l.statusLabel }}</text>
          </view>

          <view class="leave-reason">原因：{{ l.reason }}</view>

          <view v-if="!l.cases.length" class="cases-empty">无重叠预约，无需逐单协调</view>
          <view v-else class="cases-list">
            <view v-for="c in l.cases" :key="c.key" class="case-row">
              <view class="case-main">
                <view class="case-tags">
                  <text class="case-cat" :class="c.tone">{{ c.categoryLabel }}</text>
                  <text class="case-kind">{{ c.kindLabel }}</text>
                </view>
                <view class="case-meta">
                  <text>{{ c.timeText }}</text>
                  <text v-if="c.no"> · {{ c.no }}</text>
                </view>
              </view>
              <text class="case-result" :class="c.resultTone">{{ c.resultLabel }}</text>
            </view>
          </view>

          <view v-if="l.canRevoke" class="leave-foot">
            <text class="revoke-tip">已处理改派不因撤销恢复</text>
            <view
              class="revoke-btn"
              :class="{ disabled: l.revoking }"
              hover-class="lv-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="onRevokeTap(l.no)"
            >撤销请假</view>
          </view>
        </view>
      </view>
    </view>

    <view v-if="demoMode && previewActionLabels.length" class="dev-zone">
      <view class="dev-title">开发预览 · 仅静态演示（非本人自批）</view>
      <picker :range="previewActionLabels" @change="onPreviewChange">
        <view
          class="dev-link"
          hover-class="lv-press"
          :hover-start-time="0"
          :hover-stay-time="90"
          aria-role="button"
        >模拟客服处理待协调项 ›</view>
      </picker>
    </view>
  </view>
</template>

<style scoped lang="scss">
.b-leave {
  --lv-ok: #1b6f4a;
  --lv-ok-bg: #edf8f2;
  --lv-warn: #9a4b0b;
  --lv-warn-bg: #fff6e8;
  --lv-orange: #b64b16;
  --lv-orange-bg: #fff2e8;
  --lv-danger: #b0301b;
  --lv-danger-bg: #fff2ef;
  --lv-danger-edge: #f3c4b9;
  --lv-hold: #5c4678;
  --lv-hold-bg: #f6f2fb;
  --lv-surface: #faf8f5;
  --lv-edge: #eae4dc;
  background: var(--care-background);
  color: var(--care-text);
  font-size: max(14px, 27rpx);
  line-height: 1.45;
  padding-bottom: calc(40rpx + env(safe-area-inset-bottom, 0px));
  font-variant-numeric: tabular-nums;
}

.b-leave view {
  box-sizing: border-box;
}

.overview {
  background: linear-gradient(155deg, #ffe5c2, #fff3e1 62%, #fff8f0);
  padding: 22rpx 32rpx 52rpx;
  color: #6d3b1c;
}

.who-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  flex-wrap: wrap;
}

.who-main {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 6rpx 12rpx;
  min-width: 0;
  flex: 1;
}

.who-name {
  font-size: max(18px, 35rpx);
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
  background: var(--lv-ok-bg);
  color: var(--lv-ok);
}

.state-pill.muted {
  background: #f2eee9;
  color: #5e554d;
}

.state-pill.danger {
  background: var(--lv-danger-bg);
  color: var(--lv-danger);
}

.state-dot {
  width: 10rpx;
  height: 10rpx;
  border-radius: 50%;
  background: currentColor;
}

.overview-note {
  margin-top: 12rpx;
  font-size: max(12px, 24rpx);
  color: #755238;
  line-height: 1.5;
}

.paper {
  margin: 20rpx 24rpx 0;
  background: #ffffff;
  border-radius: 18rpx;
  padding: 24rpx 26rpx;
  overflow: hidden;
}

.form-card {
  position: relative;
  margin-top: -28rpx;
}

.section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  padding-bottom: 16rpx;
  border-bottom: 1px solid var(--care-border);
}

.head-left {
  display: flex;
  align-items: center;
  gap: 10rpx;
  min-width: 0;
}

.head-icon {
  width: 34rpx;
  height: 34rpx;
  flex: none;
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

.cross-pill,
.inline-cross,
.cross-mini {
  flex: none;
  border-radius: 6rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-weight: 600;
  line-height: 1.3;
}

.cross-pill {
  padding: 4rpx 14rpx;
  font-size: max(11px, 22rpx);
}

.inline-cross,
.cross-mini {
  padding: 2rpx 10rpx;
  font-size: max(11px, 21rpx);
}

.time-group {
  margin-top: 18rpx;
}

.field-block + .field-block {
  margin-top: 18rpx;
}

.field-label-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  margin-bottom: 10rpx;
}

.field-label {
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: var(--care-text);
  margin-bottom: 10rpx;
}

.field-label-row .field-label {
  margin-bottom: 0;
}

.req-star {
  color: var(--lv-danger);
  margin-left: 4rpx;
}

.char-count {
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}

.picker-pair {
  display: flex;
  gap: 14rpx;
}

.date-cell {
  flex: 1.28;
  min-width: 0;
}

.time-cell {
  flex: 0.92;
  min-width: 0;
}

.picker-box {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8rpx;
  min-height: 44px;
  padding: 0 20rpx;
  border-radius: 12rpx;
  background: var(--lv-surface);
  border: 1px solid var(--lv-edge);
  user-select: none;
  transition: transform 110ms ease-out, background-color 110ms ease-out;
}

.picker-val {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.picker-val.placeholder {
  color: #8f8a83;
  font-weight: 400;
}

.chevron {
  flex: none;
  width: 6px;
  height: 6px;
  border-right: 1.5px solid #968f87;
  border-bottom: 1.5px solid #968f87;
  transform: rotate(45deg) translateY(-2px);
}

.duration-bar {
  margin-top: 14rpx;
  padding: 12rpx 16rpx;
  border-radius: 10rpx;
  background: var(--lv-surface);
  color: #5c544b;
  font-size: max(12px, 24rpx);
  line-height: 1.45;
}

.duration-bar.cross {
  background: var(--care-tint);
  color: var(--care-link);
}

.inline-alert {
  margin-top: 14rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.45;
  overflow-wrap: anywhere;
}

.inline-alert.danger {
  background: var(--lv-danger-bg);
  border: 1px solid var(--lv-danger-edge);
  color: var(--lv-danger);
}

.reason-block {
  margin-top: 24rpx;
  padding-top: 20rpx;
  border-top: 1px solid var(--care-border);
}

.reason-input {
  width: 100%;
  height: 176rpx;
  min-height: 88px;
  padding: 18rpx 20rpx;
  border-radius: 12rpx;
  background: var(--lv-surface);
  border: 1px solid var(--lv-edge);
  color: var(--care-text);
  font-size: 16px;
  line-height: 1.5;
  margin: 0;
  box-sizing: border-box;
}

.reason-input.input-error {
  border-color: var(--lv-danger-edge);
  background: var(--lv-danger-bg);
}

.reason-placeholder {
  color: #8f8a83;
  font-size: 15px;
}

.privacy-note {
  margin-top: 10rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.4;
}

.preview-block {
  margin-top: 24rpx;
  padding-top: 20rpx;
  border-top: 1px solid var(--care-border);
}

.preview-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
}

.preview-title {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--care-text);
}

.preview-count {
  flex: none;
  padding: 4rpx 14rpx;
  border-radius: 999rpx;
  background: var(--lv-ok-bg);
  color: var(--lv-ok);
  font-size: max(12px, 23rpx);
  font-weight: 600;
}

.preview-count.busy {
  background: var(--lv-orange-bg);
  color: var(--lv-orange);
}

.preview-empty {
  margin-top: 12rpx;
  padding: 16rpx 18rpx;
  border-radius: 10rpx;
  background: var(--lv-ok-bg);
  color: var(--lv-ok);
  font-size: max(12px, 24rpx);
  line-height: 1.45;
}

.cat-chips {
  display: flex;
  flex-wrap: wrap;
  gap: 10rpx;
  margin-top: 14rpx;
}

.cat-chip {
  padding: 5rpx 14rpx;
  border-radius: 8rpx;
  font-size: max(11px, 22rpx);
  font-weight: 600;
  line-height: 1.35;
}

.cat-chip.warn,
.impact-badge.warn,
.case-cat.warn {
  background: var(--lv-warn-bg);
  color: var(--lv-warn);
}

.cat-chip.orange,
.impact-badge.orange,
.case-cat.orange {
  background: var(--lv-orange-bg);
  color: var(--lv-orange);
}

.cat-chip.danger,
.impact-badge.danger,
.case-cat.danger {
  background: var(--lv-danger-bg);
  color: var(--lv-danger);
}

.cat-chip.hold,
.impact-badge.hold,
.case-cat.hold {
  background: var(--lv-hold-bg);
  color: var(--lv-hold);
}

.impact-list {
  display: flex;
  flex-direction: column;
  gap: 12rpx;
  margin-top: 14rpx;
}

.impact-item {
  padding: 16rpx 18rpx;
  border-radius: 12rpx;
  background: var(--lv-surface);
  border: 1px solid var(--lv-edge);
  overflow-wrap: anywhere;
}

.impact-item.danger {
  background: #fff9f7;
  border-color: var(--lv-danger-edge);
}

.impact-item.hold {
  background: #fbf9fd;
  border-color: #e4dbee;
}

.impact-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
}

.impact-badge,
.case-cat {
  flex: none;
  padding: 3rpx 12rpx;
  border-radius: 6rpx;
  font-size: max(11px, 22rpx);
  font-weight: 600;
  line-height: 1.35;
}

.impact-kind,
.case-kind {
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: var(--care-text);
}

.impact-time {
  margin-top: 8rpx;
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: var(--care-text);
}

.impact-sub,
.impact-note {
  margin-top: 4rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.45;
}

.form-err {
  margin-top: 18rpx;
}

.submit-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  margin-top: 24rpx;
  min-height: 46px;
  border-radius: 12rpx;
  background: var(--care-action);
  color: #ffffff;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  user-select: none;
  transition: transform 110ms ease-out, opacity 110ms ease-out;
}

.submit-btn.disabled {
  opacity: 0.65;
}

.empty-box {
  padding: 36rpx 16rpx 24rpx;
  text-align: center;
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

.leave-item {
  padding: 22rpx 0;
  border-top: 1px solid var(--care-border);
}

.leave-item.first {
  border-top: 0;
  padding-top: 18rpx;
}

.leave-head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 12rpx;
}

.leave-span {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8rpx;
  min-width: 0;
  flex: 1;
}

.leave-time {
  font-size: max(14px, 28rpx);
  font-weight: 650;
  color: var(--care-text);
  line-height: 1.4;
  overflow-wrap: anywhere;
}

.status-badge {
  flex: none;
  padding: 4rpx 14rpx;
  border-radius: 999rpx;
  font-size: max(11px, 22rpx);
  font-weight: 600;
  line-height: 1.35;
}

.status-badge.ok {
  background: var(--lv-ok-bg);
  color: var(--lv-ok);
}

.status-badge.warn {
  background: var(--lv-warn-bg);
  color: var(--lv-warn);
}

.status-badge.danger {
  background: var(--lv-danger-bg);
  color: var(--lv-danger);
}

.status-badge.muted {
  background: #f0eeeb;
  color: #5e554d;
}

.leave-reason {
  margin-top: 10rpx;
  font-size: max(13px, 25rpx);
  color: #564f48;
  line-height: 1.5;
  overflow-wrap: anywhere;
}

.cases-empty {
  margin-top: 12rpx;
  padding: 12rpx 16rpx;
  border-radius: 10rpx;
  background: var(--lv-surface);
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
}

.cases-list {
  margin-top: 12rpx;
  border-radius: 12rpx;
  background: var(--lv-surface);
  padding: 6rpx 16rpx;
}

.case-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  padding: 14rpx 0;
  border-top: 1px solid var(--care-border);
}

.case-row:first-child {
  border-top: 0;
}

.case-main {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
}

.case-tags {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8rpx;
}

.case-meta {
  margin-top: 6rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.4;
}

.case-result {
  flex: none;
  max-width: 44%;
  text-align: right;
  font-size: max(12px, 23rpx);
  font-weight: 600;
  line-height: 1.35;
  overflow-wrap: anywhere;
}

.case-result.ok {
  color: var(--lv-ok);
}

.case-result.warn {
  color: var(--lv-warn);
}

.case-result.danger {
  color: var(--lv-danger);
}

.case-result.muted {
  color: var(--care-muted);
}

.leave-foot {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  margin-top: 16rpx;
  padding-top: 14rpx;
  border-top: 1px dashed var(--lv-edge);
}

.revoke-tip {
  flex: 1;
  min-width: 0;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.4;
}

.revoke-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  min-height: 44px;
  padding: 0 24rpx;
  border-radius: 9rpx;
  border: 1px solid var(--lv-danger-edge);
  background: #ffffff;
  color: var(--lv-danger);
  font-size: max(13px, 25rpx);
  font-weight: 600;
  white-space: nowrap;
  user-select: none;
  transition: transform 110ms ease-out, background-color 110ms ease-out;
}

.revoke-btn.disabled {
  opacity: 0.55;
}

.dev-zone {
  margin: 24rpx 24rpx 0;
  padding: 18rpx 22rpx;
  border-radius: 14rpx;
  border: 1px dashed #d8cfc4;
  background: #faf9f7;
}

.dev-title {
  font-size: max(11px, 22rpx);
  color: var(--care-muted);
  text-align: center;
}

.dev-link {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  margin-top: 6rpx;
  color: var(--care-link);
  font-size: max(13px, 25rpx);
  font-weight: 600;
  user-select: none;
}

.lv-press {
  opacity: 0.78;
  transform: scale(0.985);
}

@media (max-width: 340px) {
  .paper {
    margin: 18rpx 18rpx 0;
    padding: 20rpx 20rpx;
  }
  .form-card {
    margin-top: -26rpx;
  }
  .picker-box {
    padding: 0 14rpx;
  }
  .picker-val {
    font-size: 13px;
  }
  .leave-foot {
    flex-wrap: wrap;
  }
  .revoke-btn {
    margin-left: auto;
  }
}

@media (prefers-reduced-motion: reduce) {
  .picker-box,
  .submit-btn,
  .revoke-btn {
    transition: none;
  }
  .lv-press {
    transform: none;
  }
}
</style>
