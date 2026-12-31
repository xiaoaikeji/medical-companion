<script setup>
import { computed } from 'vue'

const props = defineProps({
  second: Boolean,
  third: Boolean,
  mode: { type: String, default: 'personal' },
  pageTitle: { type: String, default: '请假与接单状态' },
  ready: Boolean,
  loading: Boolean,
  busy: Boolean,
  error: { type: String, default: '' },
  readbackWarning: { type: String, default: '' },
  invalidQuery: Boolean,
  scopeDenied: Boolean,
  terminalError: { type: Object, default: null },
  canRetry: Boolean,
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  availability: { type: Object, default: null },
  canToggleAvailability: Boolean,
  changingAvailability: Boolean,
  leaves: { type: Array, default: () => [] },
  withdrawingLeaveNo: { type: String, default: '' },
  startDate: { type: String, default: '' },
  startTime: { type: String, default: '' },
  endDate: { type: String, default: '' },
  endTime: { type: String, default: '' },
  parsedSpan: { type: Object, default: () => ({}) },
  leaveReason: { type: String, default: '' },
  maxReasonLength: { type: Number, default: 300 },
  leaveFormError: { type: String, default: '' },
  leaveErrorField: { type: String, default: '' },
  preview: { type: Object, default: null },
  previewing: Boolean,
  submittingLeave: Boolean,
  canPreviewLeave: Boolean,
  canSubmitLeave: Boolean,
  exitOrder: { type: Object, default: null },
  exitResult: { type: Object, default: null },
  exitResultState: { type: String, default: 'idle' },
  exitOrderMissing: Boolean,
  exitReason: { type: String, default: '' },
  exitFormError: { type: String, default: '' },
  submittingExit: Boolean,
  canSubmitExit: Boolean,
  confirmModal: { type: Object, default: null },
})

const emit = defineEmits([
  'reload',
  'back',
  'toggle-availability',
  'change-start-date',
  'change-start-time',
  'change-end-date',
  'change-end-time',
  'input-leave-reason',
  'preview-leave',
  'open-submit-leave',
  'open-withdraw',
  'input-exit-reason',
  'open-submit-exit',
  'cancel-confirm',
  'confirm-action',
])

const statusKind = computed(() => {
  if (props.scopeDenied) return 'lock'
  if (props.terminalError?.kind) return props.terminalError.kind
  if (props.invalidQuery) return 'empty'
  return 'error'
})

const statusTitle = computed(() => {
  if (props.scopeDenied) return '身份或权限已变化'
  if (props.terminalError?.title) return props.terminalError.title
  if (props.invalidQuery) return '无法打开该页面'
  return props.error || '暂时无法读取信息'
})

const statusDescription = computed(() => props.readbackWarning || props.error || '请返回工作台查看最新安排')

const leaveReasonCount = computed(() => Array.from(props.leaveReason || '').length)
const exitReasonCount = computed(() => Array.from(props.exitReason || '').length)

const showFormSpanError = computed(() =>
  Boolean(props.parsedSpan?.complete && !props.parsedSpan?.valid && props.parsedSpan?.error),
)

function onStartDateChange(event) {
  emit('change-start-date', event?.detail?.value || '')
}
function onStartTimeChange(event) {
  emit('change-start-time', event?.detail?.value || '')
}
function onEndDateChange(event) {
  emit('change-end-date', event?.detail?.value || '')
}
function onEndTimeChange(event) {
  emit('change-end-time', event?.detail?.value || '')
}
function onLeaveReasonInput(event) {
  emit('input-leave-reason', event?.detail?.value ?? '')
}
function onExitReasonInput(event) {
  emit('input-exit-reason', event?.detail?.value ?? '')
}
function onToggleAvailability() {
  if (!props.canToggleAvailability || !props.availability) return
  emit('toggle-availability', props.availability.targetStatus)
}
</script>

<template>
  <view class="care-page bc live-staff-leave" :class="[{ 'care-second': second, 'care-third': third },
      (loading || !ready) ? 'care-empty-screen care-safe-end' : '']">
    <view class="care-header">
      <custom-page-header :inverse="!second && !third" back :title="pageTitle" />
    </view>

    <custom-page-status
      v-if="loading"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="loading"
      title="正在核对当前信息…"
    />

    <custom-page-status
      v-else-if="!ready"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="statusKind"
      :title="statusTitle"
      :description="statusDescription === statusTitle ? '' : statusDescription"
      :primary="canRetry ? '重新加载' : '返回工作台'"
      :secondary="canRetry ? '返回工作台' : ''"
      @primary="canRetry ? emit('reload') : emit('back')"
      @secondary="emit('back')"
    />

    <template v-else>
      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="noticeTone === 'success' ? 'notice-success' : 'notice-warning'"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <!-- 个人接单状态与请假入口（仅无参数时显示） -->
      <template v-if="mode === 'personal'">
        <view v-if="availability" class="bc-hero leave-hero">
          <view class="bc-between hero-row">
            <view class="hero-main">
              <view class="bc-head">当前接单状态</view>
              <text class="state-pill" :class="'tone-' + availability.tone">{{ availability.label }}</text>
            </view>
            <view
              class="hero-toggle-btn"
              :class="{ 'bc-muted': !canToggleAvailability }"
              aria-role="button"
              :aria-disabled="!canToggleAvailability"
              hover-class="bc-press"
              @tap="onToggleAvailability"
            >{{ changingAvailability ? '调整中…' : availability.actionLabel }}</view>
          </view>
          <view class="bc-sub">{{ availability.note }}</view>
          <view class="bc-sub hero-hint">如需退出某一单，请在该服务单详情中申请。</view>
        </view>

        <view class="bc-card">
          <view class="bc-between section-head">
            <view class="bc-title section-title">申请请假（北京时间）</view>
            <text v-if="parsedSpan && parsedSpan.crossDay" class="bc-tag">跨天</text>
          </view>

          <view class="field-block">
            <view class="field-title">开始时间</view>
            <view class="picker-pair">
              <picker
                class="picker-cell date-cell"
                mode="date"
                :value="startDate"
                :disabled="busy"
                @change="onStartDateChange"
              >
                <view class="picker-box" aria-role="button" hover-class="bc-press">
                  <text class="picker-val" :class="{ placeholder: !startDate }">{{ startDate || '选择日期' }}</text>
                  <view class="chevron" aria-hidden="true" />
                </view>
              </picker>
              <picker
                class="picker-cell time-cell"
                mode="time"
                :value="startTime || '09:00'"
                :disabled="busy"
                @change="onStartTimeChange"
              >
                <view class="picker-box" aria-role="button" hover-class="bc-press">
                  <text class="picker-val" :class="{ placeholder: !startTime }">{{ startTime || '选择时刻' }}</text>
                  <view class="chevron" aria-hidden="true" />
                </view>
              </picker>
            </view>
          </view>

          <view class="field-block">
            <view class="field-title">结束时间</view>
            <view class="picker-pair">
              <picker
                class="picker-cell date-cell"
                mode="date"
                :value="endDate"
                :start="startDate || undefined"
                :disabled="busy"
                @change="onEndDateChange"
              >
                <view class="picker-box" aria-role="button" hover-class="bc-press">
                  <text class="picker-val" :class="{ placeholder: !endDate }">{{ endDate || '选择日期' }}</text>
                  <view class="chevron" aria-hidden="true" />
                </view>
              </picker>
              <picker
                class="picker-cell time-cell"
                mode="time"
                :value="endTime || '18:00'"
                :disabled="busy"
                @change="onEndTimeChange"
              >
                <view class="picker-box" aria-role="button" hover-class="bc-press">
                  <text class="picker-val" :class="{ placeholder: !endTime }">{{ endTime || '选择时刻' }}</text>
                  <view class="chevron" aria-hidden="true" />
                </view>
              </picker>
            </view>
          </view>

          <view v-if="showFormSpanError" class="bc-alert notice-warning" role="alert">{{ parsedSpan.error }}</view>
          <view v-else-if="parsedSpan && parsedSpan.valid" class="span-summary">
            <text class="tabular">{{ parsedSpan.text }}</text>
            <text v-if="parsedSpan.durationText" class="span-duration"> · 共 {{ parsedSpan.durationText }}</text>
          </view>

          <view
            class="bc-line action-btn preview-btn"
            :class="{ 'bc-muted': !canPreviewLeave }"
            aria-role="button"
            :aria-disabled="!canPreviewLeave"
            hover-class="bc-press"
            @tap="canPreviewLeave && emit('preview-leave')"
          >{{ previewing ? '正在预览…' : preview ? '重新预览受影响预约' : '预览受影响预约' }}</view>

          <view v-if="preview" class="preview-box">
            <view class="bc-between preview-head">
              <text class="preview-title">受影响的预约</text>
              <text class="state-pill" :class="preview.total > 0 ? 'tone-warn' : 'tone-ok'">{{ preview.total }} 笔</text>
            </view>
            <view v-if="!preview.total" class="preview-empty">
              该时段暂无重叠预约，提交后仅暂停该时段新派单。
            </view>
            <template v-else>
              <view class="chip-wrap">
                <text
                  v-for="item in preview.counts"
                  :key="item.key"
                  class="state-pill"
                  :class="'tone-' + item.tone"
                >{{ item.label }} {{ item.count }}</text>
              </view>
              <view class="impact-list">
                <view v-for="item in preview.items" :key="item.key" class="impact-item" :class="'tone-' + item.tone">
                  <view class="bc-between impact-top">
                    <text class="state-pill" :class="'tone-' + item.tone">{{ item.kindLabel }}</text>
                    <text class="impact-time tabular">{{ item.atText }}</text>
                  </view>
                  <view class="impact-note">{{ item.note }}</view>
                </view>
              </view>
            </template>
          </view>

          <view class="reason-block">
            <view class="bc-between field-title-row">
              <text class="field-title">请假原因</text>
              <text class="char-count tabular">{{ leaveReasonCount }}/{{ maxReasonLength }}</text>
            </view>
            <textarea
              class="reason-input"
              :class="{ 'input-error': leaveErrorField === 'reason' }"
              :value="leaveReason"
              :maxlength="maxReasonLength"
              :disabled="busy"
              :cursor-spacing="100"
              placeholder="请简述请假原因，勿填写电话号码等敏感信息"
              @input="onLeaveReasonInput"
            />
            <view class="bc-note">提交前请核对受影响的预约。仅你和获授权的工作人员可见。</view>
          </view>

          <view v-if="leaveFormError" class="bc-alert notice-warning" role="alert">{{ leaveFormError }}</view>

          <view
            class="bc-primary action-btn submit-btn"
            :class="{ 'bc-muted': !canSubmitLeave }"
            aria-role="button"
            :aria-disabled="!canSubmitLeave"
            hover-class="bc-press"
            @tap="canSubmitLeave && emit('open-submit-leave')"
          >{{ submittingLeave ? '正在提交…' : '提交请假申请' }}</view>
        </view>

        <view class="bc-card">
          <view class="bc-between section-head">
            <view class="bc-title section-title">请假记录</view>
            <text v-if="leaves.length" class="bc-note section-meta">{{ leaves.length }} 条</text>
          </view>

          <view v-if="!leaves.length" class="empty-note">暂无请假记录</view>
          <view v-else class="leave-list">
            <view v-for="item in leaves" :key="item.no" class="leave-item">
              <view class="bc-between leave-head">
                <view class="leave-span-wrap">
                  <text class="leave-span tabular">{{ item.spanText }}</text>
                  <text v-if="item.crossDay" class="bc-tag">跨天</text>
                </view>
                <text class="state-pill" :class="'tone-' + item.statusTone">{{ item.statusLabel }}</text>
              </view>
              <view class="bc-note tabular">申请编号 {{ item.no }} · {{ item.pendingOrdersText }}</view>
              <view class="leave-text">原因：{{ item.reason }}</view>
              <view v-if="item.opinion" class="leave-opinion">处理意见：{{ item.opinion }}</view>
              <view v-if="item.canWithdraw" class="leave-foot">
                <view
                  class="bc-line withdraw-btn"
                  :class="{ 'bc-muted': busy }"
                  aria-role="button"
                  :aria-disabled="busy"
                  hover-class="bc-press"
                  @tap="!busy && emit('open-withdraw', item.no)"
                >{{ withdrawingLeaveNo === item.no ? '撤销中…' : '撤销请假' }}</view>
              </view>
            </view>
          </view>
        </view>
      </template>

      <!-- 单笔订单退出申请与处理结果（仅携带 {no, attempt} 时显示） -->
      <template v-else-if="mode === 'exit'">
        <view class="bc-hero leave-hero">
          <view class="bc-head">申请退出本轮服务</view>
          <view class="bc-sub">退出本单须经客服确认，暂停接单不会取消已接订单。</view>
        </view>

        <view v-if="exitOrderMissing" class="bc-alert bc-spaced notice-info" role="status">
          本单已不在你的服务列表中。
        </view>

        <view v-if="exitOrder" class="bc-card">
          <view class="bc-between section-head">
            <view class="service-name">{{ exitOrder.service }}</view>
            <text class="state-pill" :class="'tone-' + exitOrder.statusTone">{{ exitOrder.statusLabel }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">预约开始（北京）</text>
            <text class="bc-val tabular">{{ exitOrder.startAtText }}</text>
          </view>
          <view v-if="exitOrder.startedAtText" class="bc-row detail-row">
            <text class="field-label">实际开始（北京）</text>
            <text class="bc-val tabular">{{ exitOrder.startedAtText }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">服务区域</text>
            <text class="bc-val">{{ exitOrder.locationText }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">订单号</text>
            <text class="bc-val tabular">{{ exitOrder.number }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">派单编号</text>
            <text class="bc-val tabular">{{ exitOrder.attemptNo }}</text>
          </view>
        </view>

        <view class="bc-card">
          <view class="bc-between section-head">
            <view class="bc-title section-title">退出处理结果</view>
            <text v-if="exitResult" class="state-pill" :class="'tone-' + exitResult.statusTone">{{ exitResult.statusLabel }}</text>
          </view>
          <template v-if="exitResult">
            <view class="exit-summary">{{ exitResult.summary }}</view>
            <view v-if="exitResult.opinion" class="leave-opinion">处理意见：{{ exitResult.opinion }}</view>
          </template>
          <view v-else class="empty-note">本轮服务暂未提交退出申请。</view>
        </view>

        <view v-if="canSubmitExit" class="bc-card">
          <view class="bc-between field-title-row">
            <text class="bc-title section-title">填写退出原因</text>
            <text class="char-count tabular">{{ exitReasonCount }}/{{ maxReasonLength }}</text>
          </view>
          <view v-if="exitResult && exitResult.status === 'rejected'" class="bc-note">
            上次申请已被驳回，如确需申请退出，请补充说明原因后重新提交。
          </view>
          <textarea
            class="reason-input"
            :class="{ 'input-error': !!exitFormError }"
            :value="exitReason"
            :maxlength="maxReasonLength"
            :disabled="busy"
            :cursor-spacing="100"
            placeholder="请说明无法继续服务的原因，勿填写电话号码等敏感信息"
            @input="onExitReasonInput"
          />
          <view class="bc-note">客服核实通过前，原服务安排仍保留并由你负责。</view>
          <view v-if="exitFormError" class="bc-alert notice-warning" role="alert">{{ exitFormError }}</view>
          <view
            class="bc-primary action-btn submit-btn exit-submit-btn"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            :aria-disabled="busy"
            hover-class="bc-press"
            @tap="!busy && emit('open-submit-exit')"
          >{{ submittingExit ? '正在提交…' : '提交退出申请' }}</view>
        </view>

        <view class="bc-bar action-bar">
          <view
            class="bc-line bar-btn"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            :aria-disabled="busy"
            hover-class="bc-press"
            @tap="!busy && emit('reload')"
          >刷新状态</view>
          <view
            class="bc-primary bc-grow bar-btn"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('back')"
          >返回</view>
        </view>
      </template>

      <custom-panel
        v-if="confirmModal"
        sensitive
        :second="!!second"
        :title="confirmModal.title"
        @close="emit('cancel-confirm')"
      >
        <view class="confirm-body">
          <view v-for="row in confirmModal.rows" :key="row.label" class="bc-row detail-row">
            <text class="field-label">{{ row.label }}</text>
            <text class="bc-val confirm-val">{{ row.value }}</text>
          </view>
          <view v-if="confirmModal.note" class="bc-alert notice-info">{{ confirmModal.note }}</view>
          <view class="confirm-actions">
            <view
              class="bc-line confirm-btn"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('cancel-confirm')"
            >{{ confirmModal.cancelLabel }}</view>
            <view
              class="bc-primary confirm-btn"
              :class="{ 'danger-btn': confirmModal.danger, 'bc-muted': busy }"
              aria-role="button"
              :aria-disabled="busy"
              hover-class="bc-press"
              @tap="!busy && emit('confirm-action')"
            >{{ busy ? '正在处理…' : confirmModal.confirmLabel }}</view>
          </view>
        </view>
      </custom-panel>
    </template>
  </view>
</template>

<style scoped lang="scss">
@import "../../orders/case.scss";

.live-staff-leave.bc {
  padding-bottom: calc(96px + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.live-staff-leave .tabular {
  font-variant-numeric: tabular-nums;
}
.live-staff-leave .leave-hero {
  background: var(--care-hero);
  border-radius: 0 0 20px 20px;
}
.live-staff-leave .hero-row {
  align-items: center;
  flex-wrap: wrap;
  gap: 10px;
}
.live-staff-leave .hero-main {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  min-width: 0;
  flex: 1;
}
.live-staff-leave .hero-hint {
  opacity: 0.92;
}
.live-staff-leave .hero-toggle-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  min-height: 44px;
  padding: 0 16px;
  border-radius: var(--care-button-radius, 999px);
  background: rgba(255, 255, 255, 0.18);
  border: 1px solid rgba(255, 255, 255, 0.55);
  color: #ffffff;
  font-size: 14px;
  font-weight: 600;
  white-space: nowrap;
}
.live-staff-leave .section-head {
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 10px;
}
.live-staff-leave .section-title {
  margin-bottom: 0;
}
.live-staff-leave .section-meta {
  margin: 0;
}
.live-staff-leave .service-name {
  flex: 1;
  min-width: 0;
  font-size: 16px;
  font-weight: 650;
  color: var(--care-text);
  line-height: 1.45;
  overflow-wrap: anywhere;
}
.live-staff-leave .state-pill {
  display: inline-flex;
  align-items: center;
  flex: none;
  padding: 3px 9px;
  border-radius: 6px;
  font-size: 12px;
  font-weight: 600;
  line-height: 1.4;
  white-space: nowrap;
}
.live-staff-leave .state-pill.tone-ok {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-leave .state-pill.tone-warn {
  background: #fff5de;
  color: #77501b;
}
.live-staff-leave .state-pill.tone-orange {
  background: #fff2e8;
  color: #b64b16;
}
.live-staff-leave .state-pill.tone-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-leave .state-pill.tone-danger {
  background: #ffebe3;
  color: #a33723;
}
.live-staff-leave .state-pill.tone-hold {
  background: #f6f2fb;
  color: #5c4678;
}
.live-staff-leave .state-pill.tone-muted {
  background: #f1f4f2;
  color: #52665c;
}
.live-staff-leave .notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-leave .notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.live-staff-leave .notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-leave .field-block + .field-block {
  margin-top: 12px;
}
.live-staff-leave .field-title-row {
  align-items: center;
  gap: 8px;
  margin-bottom: 8px;
}
.live-staff-leave .field-title {
  font-size: 13px;
  font-weight: 600;
  color: var(--care-text);
  margin-bottom: 6px;
}
.live-staff-leave .field-title-row .field-title {
  margin-bottom: 0;
}
.live-staff-leave .char-count {
  font-size: 12px;
  color: var(--care-muted);
  flex: none;
}
.live-staff-leave .picker-pair {
  display: flex;
  gap: 8px;
  flex-wrap: wrap;
}
.live-staff-leave .date-cell {
  flex: 1.3 1 136px;
  min-width: 0;
}
.live-staff-leave .time-cell {
  flex: 0.9 1 100px;
  min-width: 0;
}
.live-staff-leave .picker-box {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 6px;
  min-height: 44px;
  padding: 0 12px;
  border-radius: 10px;
  background: #faf8f5;
  border: 1px solid var(--care-border);
}
.live-staff-leave .picker-val {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.live-staff-leave .picker-val.placeholder {
  color: var(--care-muted);
  font-weight: 400;
}
.live-staff-leave .chevron {
  flex: none;
  width: 6px;
  height: 6px;
  border-right: 1.5px solid var(--care-muted);
  border-bottom: 1.5px solid var(--care-muted);
  transform: rotate(45deg) translateY(-2px);
}
.live-staff-leave .span-summary {
  margin-top: 10px;
  padding: 8px 12px;
  border-radius: 10px;
  background: #f4f8f6;
  color: var(--care-text);
  font-size: 13px;
  line-height: 1.45;
}
.live-staff-leave .span-duration {
  color: var(--care-muted);
}
.live-staff-leave .action-btn {
  min-height: 44px;
  margin-top: 12px;
  text-align: center;
  transition: transform 0.12s cubic-bezier(0.23, 1, 0.32, 1), opacity 0.12s;
}
.live-staff-leave .action-btn:active {
  transform: scale(0.98);
}
.live-staff-leave .action-btn.bc-muted:active {
  transform: none;
}
.live-staff-leave .bc-primary.exit-submit-btn {
  background: #ac412b;
  color: #ffffff;
  box-shadow: none;
}
.live-staff-leave .preview-box {
  margin-top: 14px;
  padding-top: 12px;
  border-top: 1px solid var(--care-border);
}
.live-staff-leave .preview-head {
  gap: 8px;
  margin-bottom: 8px;
}
.live-staff-leave .preview-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}
.live-staff-leave .preview-empty {
  padding: 10px 12px;
  border-radius: 10px;
  background: #e7f6ed;
  color: #19684d;
  font-size: 13px;
  line-height: 1.5;
}
.live-staff-leave .chip-wrap {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-bottom: 10px;
}
.live-staff-leave .impact-list {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.live-staff-leave .impact-item {
  padding: 10px 12px;
  border-radius: 10px;
  background: #faf8f5;
  border: 1px solid var(--care-border);
}
.live-staff-leave .impact-item.tone-danger {
  border-color: #f3c4b9;
  background: #fff9f7;
}
.live-staff-leave .impact-item.tone-hold {
  border-color: #e4dbee;
  background: #fbf9fd;
}
.live-staff-leave .impact-top {
  gap: 8px;
  flex-wrap: wrap;
}
.live-staff-leave .impact-time {
  font-size: 13px;
  font-weight: 600;
  color: var(--care-text);
}
.live-staff-leave .impact-note {
  margin-top: 4px;
  font-size: 12px;
  color: var(--care-muted);
  line-height: 1.45;
}
.live-staff-leave .reason-block {
  margin-top: 14px;
  padding-top: 12px;
  border-top: 1px solid var(--care-border);
}
.live-staff-leave .reason-input {
  width: 100%;
  box-sizing: border-box;
  min-height: 92px;
  height: 104px;
  padding: 10px 12px;
  border-radius: 10px;
  background: #faf8f5;
  border: 1px solid var(--care-border);
  color: var(--care-text);
  font-size: 16px;
  line-height: 1.5;
}
.live-staff-leave .reason-input.input-error {
  border-color: #e3b8ab;
  background: #fff7f5;
}
.live-staff-leave .empty-note {
  padding: 16px 0;
  text-align: center;
  color: var(--care-muted);
  font-size: 13px;
}
.live-staff-leave .leave-list {
  display: flex;
  flex-direction: column;
}
.live-staff-leave .leave-item {
  padding: 12px 0;
  border-top: 1px solid var(--care-border);
}
.live-staff-leave .leave-item:first-child {
  border-top: 0;
  padding-top: 2px;
}
.live-staff-leave .leave-head {
  align-items: flex-start;
  flex-wrap: wrap;
  gap: 8px;
}
.live-staff-leave .leave-span-wrap {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
  flex: 1;
  min-width: 0;
}
.live-staff-leave .leave-span {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}
.live-staff-leave .leave-text,
.live-staff-leave .exit-summary {
  margin-top: 6px;
  font-size: 13px;
  color: var(--care-text);
  line-height: 1.55;
  overflow-wrap: anywhere;
}
.live-staff-leave .leave-opinion {
  margin-top: 6px;
  padding: 8px 10px;
  border-radius: 8px;
  background: #f4f8f6;
  color: var(--care-text);
  font-size: 13px;
  line-height: 1.5;
}
.live-staff-leave .leave-foot {
  display: flex;
  justify-content: flex-end;
  margin-top: 10px;
}
.live-staff-leave .withdraw-btn {
  min-height: 44px;
  padding: 0 16px;
  border-color: #e3b8ab;
  color: #a63e28;
}
.live-staff-leave .detail-row {
  align-items: flex-start;
  gap: 10px;
}
.live-staff-leave .field-label {
  flex: none;
  white-space: nowrap;
  color: var(--care-muted);
  text-align: left;
}
.live-staff-leave .bc-val {
  color: var(--care-text);
  font-weight: 500;
  overflow-wrap: anywhere;
}
.live-staff-leave .confirm-val {
  text-align: right;
}
.live-staff-leave .action-bar {
  flex-wrap: wrap;
}
.live-staff-leave .bar-btn {
  flex: 1 1 112px;
  min-height: 44px;
  text-align: center;
}
.live-staff-leave .confirm-body {
  padding: 4px 2px 12px;
}
.live-staff-leave .confirm-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 16px;
}
.live-staff-leave .confirm-btn {
  flex: 1 1 112px;
  min-height: 44px;
  text-align: center;
}
.live-staff-leave .bc-primary.danger-btn {
  background: #ac412b;
  color: #ffffff;
  box-shadow: none;
}

.care-second.live-staff-leave {
  .leave-hero {
    border-radius: 0;
    background: linear-gradient(white, #fff0df);
    color: var(--care-text);
  }
  .hero-toggle-btn {
    background: #ffffff;
    border-color: var(--care-brand);
    color: var(--care-link);
  }
  .bc-tag {
    background: var(--care-tint);
    color: var(--care-link);
  }
  .span-summary,
  .leave-opinion {
    background: var(--care-tint);
  }
  .bc-primary.exit-submit-btn,
  .bc-primary.danger-btn {
    background: #c33219;
  }
}

.care-third.live-staff-leave {
  .leave-hero {
    margin: var(--care-gutter);
    padding: 32rpx;
    background: var(--care-hero);
    border-radius: var(--care-radius);
  }
  .bc-alert.notice-warning {
    background: #fff4e6;
    color: #85400d;
  }
  .bc-alert.notice-info {
    background: #eaf4fb;
    color: #1f5578;
  }
  .bc-alert.notice-success {
    background: #e7f6ed;
    color: #19684d;
  }
  .picker-box,
  .reason-input,
  .impact-item {
    background: var(--care-background, #f6f9fa);
  }
  .reason-input.input-error {
    background: #fff7f5;
  }
  .impact-item.tone-danger {
    background: #fff9f7;
  }
  .impact-item.tone-hold {
    background: #fbf9fd;
  }
  .span-summary,
  .leave-opinion {
    background: var(--care-tint, #e3f5f2);
  }
  .detail-row .field-label {
    text-align: left;
    max-width: none;
  }
}

@media (prefers-reduced-motion: reduce) {
  .live-staff-leave .action-btn {
    transition: none;
  }
  .live-staff-leave .action-btn:active {
    transform: none;
  }
}
</style>
