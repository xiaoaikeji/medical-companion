<script setup>
import { computed } from 'vue'

const props = defineProps({
  second: Boolean,
  third: Boolean,
  kind: { type: String, default: '' },
  ready: Boolean,
  loading: Boolean,
  busy: Boolean,
  error: { type: String, default: '' },
  invalidQuery: Boolean,
  terminalError: { type: Object, default: null },
  canRetry: Boolean,
  detail: { type: Object, default: null },
  expired: Boolean,
  deadlineLabel: { type: String, default: '' },
  deadlineUrgent: Boolean,
  canRespond: Boolean,
  resting: Boolean,
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  confirming: { type: String, default: '' },
  declineReason: { type: String, default: '' },
  declineError: { type: String, default: '' },
  declineOptions: { type: Array, default: () => [] },
  submittedResult: { type: String, default: '' },
})

const emit = defineEmits([
  'task',
  'reload',
  'back',
  'accept',
  'decline',
  'pick-reason',
  'cancel-confirm',
  'submit-decision',
])

const pageTitle = computed(() => {
  if (props.kind === 'invitation') return '邀请详情'
  if (props.kind === 'appointment') return '服务单详情'
  return '服务详情'
})

const statusKind = computed(() => {
  if (props.terminalError?.kind) return props.terminalError.kind
  if (props.invalidQuery) return 'empty'
  return 'error'
})

const statusTitle = computed(() => {
  if (props.terminalError?.title) return props.terminalError.title
  if (props.invalidQuery) return '无法打开该详情'
  return '暂时无法显示详情'
})

const statusDescription = computed(() => props.error || '请返回工作台查看最新安排')

const heroTitle = computed(() => {
  const row = props.detail
  if (!row) return ''
  if (row.kind === 'invitation') return props.expired ? '邀请已截止' : '待处理邀请'
  return row.statusLabel
})

const heroSubtitle = computed(() => {
  const row = props.detail
  if (!row) return ''
  if (row.kind === 'invitation') {
    return props.expired
      ? '已过回复截止时间，请返回工作台查看最新安排'
      : '请在截止前确认是否接单'
  }
  return row.statusHint
})
</script>

<template>
  <view class="care-page bc live-staff-detail" :class="[{ 'care-second': second, 'care-third': third },
      (loading || submittedResult || !detail) ? 'care-empty-screen care-safe-end' : '']">
    <view class="care-header">
      <custom-page-header :inverse="!second && !third" back :title="pageTitle" />
    </view>

    <custom-page-status
      v-if="loading"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="loading"
      title="正在核对本轮服务信息…"
    />

    <custom-page-status
      v-else-if="submittedResult"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="page"
      :title="submittedResult === 'accepted' ? '已接受本轮邀请' : '已拒绝本轮邀请'"
      :description="submittedResult === 'accepted' ? '回复已提交，请返回工作台刷新查看最新服务安排。' : '拒接回复已提交，请返回工作台刷新查看最新列表。'"
      primary="返回工作台"
      @primary="emit('back')"
    />

    <custom-page-status
      v-else-if="!detail"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="statusKind"
      :title="statusTitle"
      :description="statusDescription"
      :primary="canRetry ? '重新加载' : '返回工作台'"
      :secondary="canRetry ? '返回工作台' : ''"
      @primary="canRetry ? emit('reload') : emit('back')"
      @secondary="emit('back')"
    />

    <template v-else>
      <view class="bc-hero detail-hero">
        <view class="bc-between hero-row">
          <view class="bc-head">{{ heroTitle }}</view>
          <text
            v-if="detail.kind === 'invitation'"
            class="hero-pill deadline-pill"
            :class="{ urgent: deadlineUrgent }"
          >{{ deadlineLabel }}</text>
          <text
            v-else
            class="hero-pill status-pill"
            :class="'tone-' + detail.statusTone"
          >{{ detail.statusLabel }}</text>
        </view>
        <view class="bc-sub">{{ heroSubtitle }}</view>
      </view>

      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="{ 'notice-warning': noticeTone === 'warning' }"
        role="alert"
      >{{ notice }}</view>

      <view v-if="resting" class="bc-alert bc-spaced notice-info" role="status">
        {{ detail.kind === 'invitation' ? '当前处于休息状态，请核对排班后再决定是否接受本次邀请。' : '当前处于休息状态，仍可查看并履约已分配订单。' }}
      </view>

      <view
        v-if="detail.kind === 'appointment' && detail.arrival && detail.arrival.blocked"
        class="bc-alert bc-spaced notice-warning"
        role="alert"
      >当前到场流程已受限，请联系客服核实后再继续办理。</view>

      <view class="bc-card">
        <view class="bc-between service-head">
          <view class="service-name">{{ detail.service }}</view>
          <text class="bc-tag">{{ detail.kind === 'invitation' ? '待答复' : detail.statusLabel }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">预约开始</text>
          <text class="bc-val tabular">{{ detail.startAtText }}</text>
        </view>
        <view v-if="detail.kind === 'invitation'" class="bc-row detail-row">
          <text class="field-label">回复截止</text>
          <text class="bc-val tabular" :class="{ 'bc-bad': deadlineUrgent }">{{ detail.deadlineText }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">服务区域</text>
          <text class="bc-val">{{ detail.area }}</text>
        </view>
        <view v-if="detail.hospital" class="bc-row detail-row">
          <text class="field-label">服务医院</text>
          <text class="bc-val">{{ detail.hospital }}</text>
        </view>
        <view v-if="detail.kind === 'appointment' && detail.address" class="bc-row detail-row">
          <text class="field-label">服务地址</text>
          <text class="bc-val">{{ detail.address }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">服务对象</text>
          <text class="bc-val">{{ detail.patient }}</text>
        </view>
        <view v-if="detail.kind === 'appointment' && detail.remark" class="bc-row detail-row">
          <text class="field-label">预约备注</text>
          <text class="bc-val">{{ detail.remark }}</text>
        </view>
        <view class="bc-rule" />
        <view class="bc-row detail-row compact-row">
          <text class="field-label">订单号</text>
          <text class="bc-val tabular">{{ detail.number }}</text>
        </view>
        <view class="bc-row detail-row compact-row">
          <text class="field-label">派单轮次</text>
          <text class="bc-val tabular">{{ detail.attemptNo }}</text>
        </view>
      </view>

      <template v-if="detail.kind === 'invitation'">
        <view class="bc-card">
          <view class="bc-title">预估佣金</view>
          <template v-if="detail.commission">
            <view class="bc-row commission-row">
              <text class="field-label">预估金额</text>
              <text class="bc-money tabular">¥{{ detail.commission.amountText }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">计佣方式</text>
              <text class="bc-val">{{ detail.commission.ruleText }}</text>
            </view>
            <view v-if="detail.commission.settleText" class="bc-row detail-row">
              <text class="field-label">结算说明</text>
              <text class="bc-val">{{ detail.commission.settleText }}</text>
            </view>
          </template>
          <view v-else class="bc-note">暂未提供预估佣金，最终以实际履约及结算规则为准。</view>
          <view class="bc-note privacy-note">接单后可查看联系人、电话和详细地址。</view>
        </view>

        <view class="bc-bar action-bar">
          <template v-if="canRespond">
            <view
              class="bc-line reject-btn"
              :class="{ 'bc-muted': busy }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('decline')"
            >拒绝邀请</view>
            <view
              class="bc-primary bc-grow accept-btn"
              :class="{ 'bc-muted': busy }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('accept')"
            >接受邀请</view>
          </template>
          <template v-else>
            <view
              class="bc-line bar-btn"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('back')"
            >返回工作台</view>
            <view
              class="bc-primary bc-grow bar-btn"
              :class="{ 'bc-muted': busy }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('reload')"
            >刷新状态</view>
          </template>
        </view>
      </template>

      <template v-else>
        <view class="bc-card">
          <view class="bc-title">本单联系人</view>
          <view class="bc-row detail-row">
            <text class="field-label">联系人</text>
            <text class="bc-val">{{ detail.contact.name }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">联系电话</text>
            <text class="bc-val tabular">{{ detail.contact.phone }}</text>
          </view>
          <view class="bc-note privacy-note">仅限当前已分配服务联系使用，离开页面后自动清理。</view>
        </view>

        <view class="bc-card">
          <view class="bc-title">履约与到场</view>
          <view class="bc-row detail-row">
            <text class="field-label">当前状态</text>
            <text class="state-badge" :class="'tone-' + detail.statusTone">{{ detail.statusLabel }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">到场状态</text>
            <text class="state-badge" :class="'tone-' + detail.arrivalTone">{{ detail.arrivalLabel }}</text>
          </view>
          <view v-if="detail.arrival && detail.arrival.arrivedAtText" class="bc-row detail-row">
            <text class="field-label">到场时间</text>
            <text class="bc-val tabular">{{ detail.arrival.arrivedAtText }}</text>
          </view>
          <view v-if="detail.arrival && detail.arrival.lateText" class="bc-row detail-row">
            <text class="field-label">准点核验</text>
            <text class="bc-val" :class="{ 'bc-bad': detail.arrival.lateMinutes > 0 }">{{ detail.arrival.lateText }}</text>
          </view>
          <view v-if="detail.arrival && detail.arrival.reportAtText" class="bc-row detail-row">
            <text class="field-label">最早上报</text>
            <text class="bc-val tabular">{{ detail.arrival.reportAtText }}</text>
          </view>
          <view v-if="detail.startedAtText" class="bc-row detail-row">
            <text class="field-label">开始时间</text>
            <text class="bc-val tabular">{{ detail.startedAtText }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">服务反馈</text>
            <text class="bc-val">{{ detail.feedbackRequired ? '本单必填' : '选填' }}</text>
          </view>
          <view v-if="detail.status !== 'in_service'" class="bc-row detail-row" aria-role="button"
            hover-class="bc-press" @tap="emit('task', 'leave')">
            <text class="field-label">无法按时服务</text>
            <text class="bc-val">退单申请与进度 ›</text>
          </view>
        </view>

        <view class="bc-bar action-bar">
          <view
            class="bc-line bar-btn"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('reload')"
          >刷新状态</view>
          <view v-if="detail.status === 'scheduled'" class="bc-primary bc-grow bar-btn" aria-role="button"
            hover-class="bc-press" @tap="emit('task', 'arrival')">到场与开工</view>
          <view v-else-if="detail.status === 'in_service'" class="bc-primary bc-grow bar-btn" aria-role="button"
            hover-class="bc-press" @tap="emit('task', 'service')">继续服务</view>
          <view
            v-else
            class="bc-primary bc-grow bar-btn"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('back')"
          >返回工作台</view>
        </view>
      </template>

      <custom-panel
        v-if="confirming && detail.kind === 'invitation'"
        sensitive
        :second="!!second"
        :title="confirming === 'accept' ? '确认接受邀请' : '确认拒绝邀请'"
        @close="emit('cancel-confirm')"
      >
        <view class="confirm-body">
          <template v-if="confirming === 'accept'">
            <view class="bc-note">请核对本轮邀请信息，确认后将提交接单回复并返回工作台刷新。</view>
            <view class="bc-row detail-row">
              <text class="field-label">服务项目</text>
              <text class="bc-val">{{ detail.service }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">预约开始</text>
              <text class="bc-val tabular">{{ detail.startAtText }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">区域医院</text>
              <text class="bc-val">{{ detail.hospital ? detail.area + ' · ' + detail.hospital : detail.area }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">服务对象</text>
              <text class="bc-val">{{ detail.patient }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">预估佣金</text>
              <text class="bc-val tabular commission-highlight">{{ detail.commission ? '¥' + detail.commission.amountText : '暂未提供' }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">回复截止</text>
              <text class="bc-val tabular">{{ detail.deadlineText }}</text>
            </view>
            <view class="confirm-actions">
              <view
                class="bc-line confirm-btn"
                aria-role="button"
                @tap="emit('cancel-confirm')"
              >取消</view>
              <view
                class="bc-primary confirm-btn"
                :class="{ 'bc-muted': busy }"
                aria-role="button"
                @tap="emit('submit-decision')"
              >{{ busy ? '正在提交…' : '确认接受' }}</view>
            </view>
          </template>

          <template v-else>
            <view class="bc-note">请选择拒接原因。确认后将释放本次预留时段并返回工作台刷新。</view>
            <view class="bc-options reason-options">
              <view
                v-for="item in declineOptions"
                :key="item.value"
                class="bc-chip reason-chip"
                :class="{ 'bc-on': declineReason === item.value }"
                aria-role="button"
                @tap="emit('pick-reason', item.value)"
              >{{ item.label }}</view>
            </view>
            <view v-if="declineError" class="bc-alert notice-warning" role="alert">{{ declineError }}</view>
            <view class="confirm-actions">
              <view
                class="bc-line confirm-btn"
                aria-role="button"
                @tap="emit('cancel-confirm')"
              >取消</view>
              <view
                class="bc-primary confirm-btn decline-confirm"
                :class="{ 'bc-muted': busy }"
                aria-role="button"
                @tap="emit('submit-decision')"
              >{{ busy ? '正在提交…' : '确认拒接' }}</view>
            </view>
          </template>
        </view>
      </custom-panel>
    </template>
  </view>
</template>

<style scoped lang="scss">
@import "../../orders/case.scss";

.live-staff-detail.bc {
  padding-bottom: calc(112px + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.live-staff-detail .tabular {
  font-variant-numeric: tabular-nums;
}
.live-staff-detail .detail-hero {
  background: var(--care-hero);
  border-radius: 0 0 20px 20px;
}
.live-staff-detail .hero-row {
  align-items: flex-start;
  flex-wrap: wrap;
  gap: 8px;
}
.live-staff-detail .hero-pill {
  flex: none;
  white-space: nowrap;
  font-size: 12px;
  font-weight: 600;
  padding: 4px 10px;
  border-radius: 10px;
  line-height: 1.4;
}
.live-staff-detail .deadline-pill {
  background: #fff5de;
  color: #77501b;
}
.live-staff-detail .deadline-pill.urgent {
  background: #ffebe3;
  color: #a33723;
}
.live-staff-detail .status-pill {
  background: rgba(255, 255, 255, 0.2);
  color: #ffffff;
}
.live-staff-detail .service-head {
  align-items: flex-start;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 10px;
}
.live-staff-detail .service-name {
  flex: 1;
  min-width: 0;
  font-size: 16px;
  font-weight: 650;
  color: var(--care-text);
  line-height: 1.45;
  overflow-wrap: anywhere;
}
.live-staff-detail .bc-tag {
  flex: none;
  white-space: nowrap;
  font-weight: 500;
}
.live-staff-detail .detail-row,
.live-staff-detail .commission-row {
  align-items: flex-start;
  gap: 10px;
}
.live-staff-detail .compact-row {
  min-height: 40px;
  padding: 6px 0;
}
.live-staff-detail .field-label {
  flex: none;
  white-space: nowrap;
  color: var(--care-muted);
  text-align: left;
  max-width: none;
}
.live-staff-detail .bc-val {
  color: var(--care-text);
  font-weight: 500;
  overflow-wrap: anywhere;
}
.live-staff-detail .commission-row .bc-money {
  margin-left: auto;
  white-space: nowrap;
}
.live-staff-detail .commission-highlight {
  color: var(--care-price);
  font-weight: 700;
}
.live-staff-detail .privacy-note {
  margin-top: 10px;
  color: var(--care-muted);
}
.live-staff-detail .notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.live-staff-detail .notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-detail .state-badge {
  display: inline-block;
  padding: 2px 9px;
  border-radius: 6px;
  font-size: 12px;
  font-weight: 600;
  line-height: 1.5;
  text-align: right;
}
.live-staff-detail .state-badge.tone-pending {
  background: #fff4e6;
  color: #85400d;
}
.live-staff-detail .state-badge.tone-scheduled {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-detail .state-badge.tone-active,
.live-staff-detail .state-badge.tone-success {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-detail .state-badge.tone-warning {
  background: #fff5de;
  color: #77501b;
}
.live-staff-detail .state-badge.tone-danger {
  background: #ffebe3;
  color: #a33723;
}
.live-staff-detail .state-badge.tone-muted {
  background: #f1f4f2;
  color: #52665c;
}
.live-staff-detail .action-bar {
  flex-wrap: wrap;
}
.live-staff-detail .action-bar .bc-line,
.live-staff-detail .action-bar .bc-primary {
  min-width: 0;
  min-height: 44px;
  text-align: center;
  padding: 9px 14px;
  transition: transform 0.12s cubic-bezier(0.23, 1, 0.32, 1), opacity 0.12s;
}
.live-staff-detail .action-bar .bc-line:active,
.live-staff-detail .action-bar .bc-primary:active {
  transform: scale(0.98);
}
.live-staff-detail .action-bar .bc-muted:active {
  transform: none;
}
.live-staff-detail .reject-btn {
  flex: 0 0 auto;
  border-color: #e3b8ab;
  color: #a63e28;
}
.live-staff-detail .bar-btn {
  flex: 1 1 112px;
}
.live-staff-detail .confirm-body {
  padding: 4px 2px 12px;
}
.live-staff-detail .reason-options {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-top: 12px;
}
.live-staff-detail .reason-chip {
  flex: 1 1 40%;
  min-width: 112px;
  min-height: 44px;
  text-align: center;
}
.live-staff-detail .confirm-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 16px;
}
.live-staff-detail .confirm-btn {
  flex: 1 1 112px;
  min-height: 44px;
  text-align: center;
}
.live-staff-detail .bc-primary.decline-confirm {
  background: #ac412b;
  color: #ffffff;
  box-shadow: none;
}

.care-second.live-staff-detail {
  .detail-hero {
    border-radius: 0;
    background: linear-gradient(white, #fff0df);
  }
  .status-pill {
    background: var(--care-tint);
    color: var(--care-link);
  }
  .bc-tag {
    background: var(--care-tint);
    color: var(--care-link);
  }
  .reject-btn {
    border-color: #f3bd9e;
    color: #a63e28;
    background: #fff;
  }
  .bc-primary.decline-confirm {
    background: #c33219;
  }
  .reason-chip.bc-on {
    background: var(--care-tint);
    color: var(--care-link);
    box-shadow: inset 0 0 0 1px var(--care-brand);
  }
}

.care-third.live-staff-detail {
  .detail-hero {
    margin: var(--care-gutter);
    padding: 32rpx;
    background: var(--care-hero);
    border-radius: var(--care-radius);
  }
  .status-pill {
    background: #e1fbf7;
    color: #09635f;
  }
  .reject-btn {
    border-color: #e3b8ab;
    color: #a63e28;
  }
  .bc-alert.notice-warning {
    background: #fff4e6;
    color: #85400d;
  }
  .bc-alert.notice-info {
    background: #eaf4fb;
    color: #1f5578;
  }
  .bc-rule {
    background: var(--care-border);
    margin: 16rpx 0;
  }
  .detail-row .field-label {
    text-align: left;
    max-width: none;
  }
}

@media (prefers-reduced-motion: reduce) {
  .live-staff-detail .action-bar .bc-line,
  .live-staff-detail .action-bar .bc-primary {
    transition: none;
  }
  .live-staff-detail .action-bar .bc-line:active,
  .live-staff-detail .action-bar .bc-primary:active {
    transform: none;
  }
}
</style>
