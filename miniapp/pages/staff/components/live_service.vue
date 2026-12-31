<script setup>
import { computed } from 'vue'

const props = defineProps({
  second: Boolean,
  third: Boolean,
  ready: Boolean,
  loading: Boolean,
  busy: Boolean,
  error: { type: String, default: '' },
  invalidQuery: Boolean,
  terminalError: { type: Object, default: null },
  ineligibleState: { type: Object, default: null },
  submittedOutcome: { type: Object, default: null },
  isAuthDenied: Boolean,
  canRetry: Boolean,
  appointment: { type: Object, default: null },
  overtime: { type: Object, default: null },
  overtimeUnavailable: Boolean,
  resting: Boolean,
  elapsedText: { type: String, default: '--:--:--' },
  activeSegment: { type: Object, default: null },
  activeSegmentElapsedText: { type: String, default: '' },
  nextEnterableSegmentNo: { type: String, default: '' },
  isPastExpectedEnd: Boolean,
  overtimePhase: { type: String, default: '' },
  quickMinutes: { type: Array, default: () => [] },
  interruptReasons: { type: Array, default: () => [] },
  minutesInput: { type: String, default: '' },
  preview: { type: Object, default: null },
  overtimeFormError: { type: String, default: '' },
  feedbackText: { type: String, default: '' },
  feedbackPhoto: { type: String, default: '' },
  feedbackError: { type: String, default: '' },
  pickingPhoto: Boolean,
  photoSupported: Boolean,
  canChoosePhoto: Boolean,
  canEditFeedback: Boolean,
  canComposeOvertime: Boolean,
  canProposeOvertime: Boolean,
  canAgreeOvertime: Boolean,
  canDeclineOvertime: Boolean,
  canControlSegment: Boolean,
  completeBlockReason: { type: String, default: '' },
  canComplete: Boolean,
  canInterrupt: Boolean,
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  needsVerification: Boolean,
  verificationMessage: { type: String, default: '' },
  pendingConfirm: { type: Object, default: null },
  interruptReason: { type: String, default: '' },
  panelError: { type: String, default: '' },
  previewing: Boolean,
  submitting: Boolean,
})

const emit = defineEmits([
  'reload',
  'back',
  'quick-minutes',
  'input-minutes',
  'preview-overtime',
  'open-propose',
  'open-agree',
  'open-decline',
  'segment-action',
  'open-interrupt',
  'open-complete',
  'pick-interrupt-reason',
  'input-interrupt-reason',
  'cancel-confirm',
  'confirm-action',
  'input-feedback',
  'choose-photo',
  'remove-photo',
  'preview-photo',
  'acknowledge-verification',
])

const statusKind = computed(() => {
  if (props.terminalError?.kind) return props.terminalError.kind
  if (props.invalidQuery) return 'empty'
  if (props.isAuthDenied) return 'lock'
  return 'error'
})

const statusTitle = computed(() => {
  if (props.terminalError?.title) return props.terminalError.title
  if (props.invalidQuery) return '无法打开服务页'
  if (props.isAuthDenied) return '身份或权限已变化'
  return props.error || '暂时无法读取服务'
})

const statusDescription = computed(() => props.error || '请返回上一页核对最新安排')

const heroPillText = computed(() => (props.activeSegment ? '本段加时进行中' : '服务中'))

const overtimeStateTitle = computed(() => {
  if (props.overtimePhase === 'buyer_proposal') return '下单人已发起加时，待你确认'
  if (props.overtimePhase === 'worker_waiting') return '已发起加时，待下单人确认'
  if (props.overtimePhase === 'approved') return '双方已同意，待下单人补款'
  return '加时服务'
})

const feedbackCharCount = computed(() => Array.from(props.feedbackText || '').length)
const interruptCharCount = computed(() => Array.from(props.interruptReason || '').length)

const showCompleteBar = computed(() => !props.needsVerification && !props.activeSegment)

function onPrimaryBarTap() {
  if (props.needsVerification) {
    emit('acknowledge-verification')
    return
  }
  if (props.activeSegment) {
    emit('segment-action', props.activeSegment.segmentNumber, 'finish')
    return
  }
  emit('open-complete')
}

const primaryBarLabel = computed(() => {
  if (props.needsVerification) return '已核对最新状态'
  if (props.activeSegment) return '结束本段加时'
  return props.submitting ? '正在提交…' : '提交服务完成'
})
</script>

<template>
  <view class="care-page bc live-staff-service" :class="[{ 'care-second': second, 'care-third': third },
      (!ready || submittedOutcome || ineligibleState) ? 'care-empty-screen care-safe-end' : '']">
    <view class="care-header">
      <custom-page-header :inverse="!second && !third" back title="服务进度" />
    </view>

    <custom-page-status
      v-if="loading && !ready"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="loading"
      title="正在核对服务状态…"
    />

    <custom-page-status
      v-else-if="submittedOutcome"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="page"
      :title="submittedOutcome.title"
      :description="submittedOutcome.description"
      primary="返回工作台"
      @primary="emit('back')"
    />

    <custom-page-status
      v-else-if="ineligibleState"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="empty"
      :title="ineligibleState.title"
      :description="ineligibleState.description"
      primary="返回上一页"
      secondary="刷新状态"
      @primary="emit('back')"
      @secondary="emit('reload')"
    />

    <custom-page-status
      v-else-if="!ready"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="statusKind"
      :title="statusTitle"
      :description="statusDescription === statusTitle ? '' : statusDescription"
      :primary="canRetry ? '重新加载' : '返回上一页'"
      :secondary="canRetry ? '返回上一页' : ''"
      @primary="canRetry ? emit('reload') : emit('back')"
      @secondary="emit('back')"
    />

    <template v-else>
      <view class="bc-hero service-hero">
        <view class="bc-between hero-row">
          <view class="hero-service-name">{{ appointment.service }}</view>
          <text class="hero-pill" :class="{ 'pill-active': !!activeSegment }">{{ heroPillText }}</text>
        </view>
        <view class="elapsed-label">已服务时长</view>
        <view class="elapsed-clock tabular">{{ elapsedText }}</view>
        <view class="time-strip">
          <view class="time-col">
            <text class="time-key">实际开始</text>
            <text class="time-val tabular">{{ appointment.startedAtText }}</text>
          </view>
          <view class="time-sep" aria-hidden="true" />
          <view class="time-col">
            <view class="time-key-row">
              <text class="time-key">当前预计结束</text>
              <text v-if="isPastExpectedEnd" class="due-pill">已到预计结束</text>
            </view>
            <text class="time-val tabular">{{ overtime ? overtime.expectedEndText : '暂不可查' }}</text>
          </view>
        </view>
      </view>

      <view
        v-if="notice && !needsVerification"
        class="bc-alert bc-spaced"
        :class="{
          'notice-success': noticeTone === 'success',
          'notice-info': noticeTone === 'info',
          'notice-warning': noticeTone === 'warning',
        }"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <view v-if="resting" class="bc-alert bc-spaced notice-info" role="status">
        休息期间仍可继续本单服务。
      </view>

      <view v-if="appointment.arrival && appointment.arrival.blocked" class="bc-alert bc-spaced notice-warning" role="alert">
        到场操作受限，请核实后再继续。
      </view>

      <template v-if="needsVerification">
        <view class="bc-alert bc-spaced notice-warning" role="alert">{{ verificationMessage }}</view>
        <view class="bc-card">
          <view class="bc-title">最新服务状态</view>
          <template v-if="overtime">
            <view class="bc-row detail-row">
              <text class="field-label">当前预计结束</text>
              <text class="bc-val tabular">{{ overtime.expectedEndText }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">加时状态</text>
              <text class="bc-val">{{ overtimePhase === 'idle' ? '无进行中申请' : overtimeStateTitle }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">已付款加时</text>
              <text class="bc-val tabular">{{ overtime.segments.length }} 段</text>
            </view>
          </template>
          <view v-else class="bc-note">加时与完工当前不可办理，请联系客服核实。</view>
          <view class="verify-actions">
            <view class="bc-line action-btn" aria-role="button" @tap="emit('reload')">重新读取</view>
            <view class="bc-primary action-btn" aria-role="button" @tap="emit('acknowledge-verification')">已核对最新状态</view>
          </view>
        </view>
      </template>

      <template v-else>
        <view class="bc-card">
          <view class="bc-title">本单信息</view>
          <view class="bc-row detail-row">
            <text class="field-label">预约开始</text>
            <text class="bc-val tabular">{{ appointment.startAtText }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">服务区域</text>
            <text class="bc-val">{{ appointment.area }}</text>
          </view>
          <view v-if="appointment.hospital" class="bc-row detail-row">
            <text class="field-label">服务医院</text>
            <text class="bc-val">{{ appointment.hospital }}</text>
          </view>
          <view v-if="appointment.address" class="bc-row detail-row">
            <text class="field-label">服务地址</text>
            <text class="bc-val">{{ appointment.address }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">服务对象</text>
            <text class="bc-val">{{ appointment.patient }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">联系人</text>
            <text class="bc-val">{{ appointment.contact.name }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">联系电话</text>
            <text class="bc-val tabular">{{ appointment.contact.phone }}</text>
          </view>
          <view v-if="appointment.remark" class="bc-row detail-row">
            <text class="field-label">预约备注</text>
            <text class="bc-val">{{ appointment.remark }}</text>
          </view>
          <view v-if="appointment.arrival" class="bc-row detail-row">
            <text class="field-label">到场核验</text>
            <text class="bc-val">
              {{ appointment.arrival.stateLabel }}
              <text v-if="appointment.arrival.lateText"> · {{ appointment.arrival.lateText }}</text>
            </text>
          </view>
          <view class="bc-rule" />
          <view class="bc-row detail-row compact-row">
            <text class="field-label">订单号</text>
            <text class="bc-val tabular">{{ appointment.number }}</text>
          </view>
          <view class="bc-row detail-row compact-row">
            <text class="field-label">派单编号</text>
            <text class="bc-val tabular">{{ appointment.attemptNo }}</text>
          </view>
          <view class="bc-note privacy-note">联系信息仅限当前服务使用，离开页面或提交完成/中断后自动收回。</view>
        </view>

        <view v-if="overtimeUnavailable" class="bc-card" role="status">
          <view class="bc-title">加时与完工暂不可办理</view>
          <view class="bc-note">请联系客服核实当前安排。如服务已中断，仍可在下方上报。</view>
        </view>

        <view v-else class="bc-card">
          <view class="bc-title">加时服务</view>

          <view v-if="overtime.segments.length" class="segments-section">
            <view class="sub-head">已付款的加时段（{{ overtime.segments.length }}）</view>
            <view v-for="(seg, idx) in overtime.segments" :key="seg.segmentNumber" class="segment-item">
              <view class="bc-between segment-top">
                <text class="segment-title">第 {{ idx + 1 }} 段 · {{ seg.minutes }} 分钟</text>
                <view class="segment-badges">
                  <text v-if="seg.partial" class="state-badge tone-warning">部分履约</text>
                  <text class="state-badge" :class="'tone-' + seg.statusTone">{{ seg.statusLabel }}</text>
                </view>
              </view>
              <view class="bc-note tabular">加时段编号 {{ seg.segmentNumber }}</view>
              <view class="bc-note tabular">计划时段 {{ seg.periodText }}</view>
              <view v-if="seg.startedAtText" class="bc-note tabular">实际开始 {{ seg.startedAtText }}</view>
              <view v-if="seg.endedAtText" class="bc-note tabular">实际结束 {{ seg.endedAtText }}</view>
              <view v-if="seg.status === 'in_service' && activeSegmentElapsedText" class="segment-elapsed tabular">
                本段已服务 {{ activeSegmentElapsedText }}
              </view>
              <view
                v-if="seg.status === 'scheduled' && seg.segmentNumber === nextEnterableSegmentNo"
                class="bc-primary segment-btn"
                :class="{ 'bc-muted': !canControlSegment }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canControlSegment && emit('segment-action', seg.segmentNumber, 'enter')"
              >开始本段加时</view>
              <view
                v-else-if="seg.status === 'in_service'"
                class="bc-line segment-btn"
                :class="{ 'bc-muted': !canControlSegment }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canControlSegment && emit('segment-action', seg.segmentNumber, 'finish')"
              >结束本段加时</view>
            </view>
          </view>

          <view v-if="overtimePhase === 'buyer_proposal' && overtime.plan" class="proposal-box">
            <view class="bc-between proposal-head">
              <text class="proposal-title">{{ overtimeStateTitle }}</text>
              <text class="state-badge tone-warning">待确认</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">延长时长</text>
              <text class="bc-val tabular">{{ overtime.plan.minutes }} 分钟</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">计费规则</text>
              <text class="bc-val tabular">每 {{ overtime.plan.unitMinutes }} 分钟 {{ overtime.plan.unitPriceText }} × {{ overtime.plan.units }} 份</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">拟延长时段</text>
              <text class="bc-val tabular">{{ overtime.plan.periodText }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">另需补款</text>
              <text class="bc-money tabular">{{ overtime.plan.payableText }}</text>
            </view>
            <view class="bc-note">请等下单人另行补款后再开始加时。补款生效前，原结束时间不变。</view>
            <view class="inline-actions">
              <view
                class="bc-line action-btn"
                :class="{ 'bc-muted': !canDeclineOvertime }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canDeclineOvertime && emit('open-decline')"
              >拒绝加时</view>
              <view
                class="bc-primary action-btn"
                :class="{ 'bc-muted': !canAgreeOvertime }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canAgreeOvertime && emit('open-agree')"
              >同意加时</view>
            </view>
          </view>

          <view v-else-if="overtimePhase === 'worker_waiting' && overtime.plan" class="proposal-box">
            <view class="bc-between proposal-head">
              <text class="proposal-title">{{ overtimeStateTitle }}</text>
              <text class="state-badge tone-info">等待回复</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">延长时长</text>
              <text class="bc-val tabular">{{ overtime.plan.minutes }} 分钟</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">拟延长时段</text>
              <text class="bc-val tabular">{{ overtime.plan.periodText }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">预计补款</text>
              <text class="bc-money tabular">{{ overtime.plan.payableText }}</text>
            </view>
            <view class="bc-note">下单人确认并完成补款前，原预计结束时间不变；如需结束服务请先撤回申请。</view>
            <view
              class="bc-line full-btn"
              :class="{ 'bc-muted': !canDeclineOvertime }"
              aria-role="button"
              hover-class="bc-press"
              @tap="canDeclineOvertime && emit('open-decline')"
            >撤回加时申请</view>
          </view>

          <view v-else-if="overtimePhase === 'approved' && overtime.plan" class="proposal-box">
            <view class="bc-between proposal-head">
              <text class="proposal-title">{{ overtimeStateTitle }}</text>
              <text class="state-badge tone-pending">待付款</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">延长时长</text>
              <text class="bc-val tabular">{{ overtime.plan.minutes }} 分钟</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">拟延长时段</text>
              <text class="bc-val tabular">{{ overtime.plan.periodText }}</text>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">应付补款</text>
              <text class="bc-money tabular">{{ overtime.plan.payableText }}</text>
            </view>
            <view class="bc-note">付款前不能开始加时，原预计结束时间不变。下单人付款后请刷新。</view>
            <view class="inline-actions">
              <view
                class="bc-line action-btn"
                :class="{ 'bc-muted': !canDeclineOvertime }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canDeclineOvertime && emit('open-decline')"
              >放弃本次加时</view>
              <view
                class="bc-primary action-btn"
                :class="{ 'bc-muted': busy }"
                aria-role="button"
                hover-class="bc-press"
                @tap="!busy && emit('reload')"
              >刷新状态</view>
            </view>
          </view>

          <view v-else class="compose-box">
            <view class="sub-head">申请加时（先试算再确认）</view>
            <view class="bc-options quick-options">
              <view
                v-for="m in quickMinutes"
                :key="m"
                class="bc-chip quick-chip"
                :class="{ 'bc-on': minutesInput === String(m), 'bc-muted': !canComposeOvertime }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canComposeOvertime && emit('quick-minutes', m)"
              >{{ m }} 分钟</view>
            </view>
            <view class="bc-row detail-row">
              <text class="field-label">加时时长（分钟）</text>
              <input
                class="minutes-input tabular"
                type="number"
                :value="minutesInput"
                :maxlength="-1"
                :disabled="!canComposeOvertime"
                :cursor-spacing="100"
                placeholder="输入正整数"
                aria-label="加时分钟数"
                @input="emit('input-minutes', $event)"
              />
            </view>
            <view v-if="overtimeFormError" class="bc-alert notice-warning" role="alert">{{ overtimeFormError }}</view>
            <view
              class="bc-line full-btn"
              :class="{ 'bc-muted': !canComposeOvertime }"
              aria-role="button"
              hover-class="bc-press"
              @tap="canComposeOvertime && emit('preview-overtime')"
            >{{ previewing ? '正在试算…' : preview ? '重新试算' : '试算加时费用' }}</view>

            <view v-if="preview" class="preview-card">
              <view class="sub-head">试算结果（未发起）</view>
              <view v-if="preview.rounded" class="bc-row detail-row">
                <text class="field-label">输入时长</text>
                <text class="bc-val tabular">{{ preview.requestedMinutes }} 分钟（按单位取整）</text>
              </view>
              <view class="bc-row detail-row">
                <text class="field-label">计费时长</text>
                <text class="bc-val tabular">{{ preview.plan.minutes }} 分钟</text>
              </view>
              <view class="bc-row detail-row">
                <text class="field-label">计费规则</text>
                <text class="bc-val tabular">每 {{ preview.plan.unitMinutes }} 分钟 {{ preview.plan.unitPriceText }} × {{ preview.plan.units }} 份</text>
              </view>
              <view class="bc-row detail-row">
                <text class="field-label">拟延长时段</text>
                <text class="bc-val tabular">{{ preview.plan.periodText }}</text>
              </view>
              <view class="bc-row detail-row amount-row">
                <text class="field-label">预计补款</text>
                <text class="bc-money tabular">{{ preview.plan.payableText }}</text>
              </view>
              <view class="bc-note">下单人同意并另行补款后才可加时。补款生效前，原结束时间不变。</view>
              <view
                class="bc-primary full-btn"
                :class="{ 'bc-muted': !canProposeOvertime }"
                aria-role="button"
                hover-class="bc-press"
                @tap="canProposeOvertime && emit('open-propose')"
              >发起加时申请</view>
            </view>
          </view>
        </view>

        <view v-if="!overtimeUnavailable" class="bc-card">
          <view class="bc-between feedback-head">
            <view class="feedback-title-row">
              <text class="bc-title feedback-title">服务反馈</text>
              <text class="state-badge" :class="appointment.feedbackRequired ? 'tone-danger' : 'tone-muted'">
                {{ appointment.feedbackRequired ? '必填' : '选填' }}
              </text>
            </view>
            <text class="bc-small tabular">{{ feedbackCharCount }} / 500</text>
          </view>
          <textarea
            class="feedback-input"
            :value="feedbackText"
            maxlength="500"
            :disabled="!canEditFeedback"
            :cursor-spacing="128"
            placeholder="记录完成事项、交接结果及注意事项（勿填证件或无关隐私）"
            aria-label="服务反馈内容"
            @input="emit('input-feedback', $event)"
          />
          <template v-if="photoSupported">
            <view v-if="feedbackPhoto" class="photo-preview-row">
              <image
                class="photo-thumb"
                :src="feedbackPhoto"
                mode="aspectFill"
                aria-label="预览反馈照片"
                @tap="emit('preview-photo')"
              />
              <view class="photo-meta">
                <text class="photo-name">已选 1 张反馈照片</text>
                <view class="photo-actions">
                  <view
                    class="bc-line photo-btn"
                    :class="{ 'bc-muted': !canChoosePhoto }"
                    aria-role="button"
                    hover-class="bc-press"
                    @tap="canChoosePhoto && emit('choose-photo')"
                  >重选</view>
                  <view
                    class="bc-line photo-btn danger-line"
                    :class="{ 'bc-muted': !canEditFeedback || pickingPhoto }"
                    aria-role="button"
                    hover-class="bc-press"
                    @tap="canEditFeedback && !pickingPhoto && emit('remove-photo')"
                  >移除</view>
                </view>
              </view>
            </view>
            <view
              v-else
              class="bc-line full-btn"
              :class="{ 'bc-muted': !canChoosePhoto }"
              aria-role="button"
              hover-class="bc-press"
              @tap="canChoosePhoto && emit('choose-photo')"
            >{{ pickingPhoto ? '正在选择照片…' : '选择 1 张照片（选填）' }}</view>
          </template>
          <view v-else class="bc-note">当前环境暂不支持选择照片，请填写文字反馈。</view>
          <view class="bc-note privacy-note">仅上传你选择的 1 张照片，请避开病历、证件和无关人员。</view>
          <view v-if="feedbackError" class="bc-alert notice-warning" role="alert">{{ feedbackError }}</view>
        </view>

        <view class="bc-card bc-list">
          <view
            class="bc-row utility-row"
            :class="{ 'bc-muted': !canInterrupt }"
            aria-role="button"
            hover-class="bc-press"
            @tap="canInterrupt && emit('open-interrupt')"
          >
            <text class="bc-bad">上报服务中断</text>
            <text class="bc-bad">›</text>
          </view>
          <view
            class="bc-row utility-row"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            hover-class="bc-press"
            @tap="!busy && emit('reload')"
          >
            <text>刷新最新状态</text>
            <text class="bc-link">›</text>
          </view>
        </view>

        <view v-if="showCompleteBar && completeBlockReason" class="block-hint bc-spaced" role="status">
          {{ completeBlockReason }}
        </view>
      </template>

      <view class="bc-bar action-bar">
        <view
          class="bc-line bar-refresh"
          :class="{ 'bc-muted': busy }"
          aria-role="button"
          hover-class="bc-press"
          @tap="!busy && emit('reload')"
        >刷新状态</view>
        <view
          class="bc-primary bc-grow bar-primary"
          :class="{ 'bc-muted': needsVerification ? busy : activeSegment ? !canControlSegment : !canComplete }"
          aria-role="button"
          hover-class="bc-press"
          @tap="(needsVerification ? !busy : activeSegment ? canControlSegment : canComplete) && onPrimaryBarTap()"
        >{{ primaryBarLabel }}</view>
      </view>

      <custom-panel
        v-if="pendingConfirm"
        sensitive
        :second="!!second"
        :title="pendingConfirm.title"
        @close="emit('cancel-confirm')"
      >
        <view class="confirm-body">
          <view v-for="item in pendingConfirm.items" :key="item.label" class="bc-row detail-row">
            <text class="field-label">{{ item.label }}</text>
            <text class="bc-val tabular" :class="{ 'confirm-highlight': item.highlight }">{{ item.value }}</text>
          </view>

          <view
            v-if="pendingConfirm.warning"
            class="bc-alert confirm-warning"
            :class="pendingConfirm.danger ? 'notice-danger' : 'notice-info'"
          >{{ pendingConfirm.warning }}</view>

          <template v-if="pendingConfirm.kind === 'interrupt'">
            <view class="bc-options reason-options">
              <view
                v-for="item in interruptReasons"
                :key="item"
                class="bc-chip reason-chip"
                :class="{ 'bc-on': interruptReason === item }"
                aria-role="button"
                hover-class="bc-press"
                @tap="emit('pick-interrupt-reason', item)"
              >{{ item }}</view>
            </view>
            <textarea
              class="interrupt-input"
              :value="interruptReason"
              :fixed="true"
              maxlength="300"
              :cursor-spacing="110"
              placeholder="请填写中断原因及现场实际情况（必填，最多 300 字）"
              aria-label="中断原因"
              @input="emit('input-interrupt-reason', $event)"
            />
            <view class="char-meta tabular">{{ interruptCharCount }} / 300</view>
          </template>

          <view v-if="panelError" class="bc-alert notice-danger" role="alert">{{ panelError }}</view>

          <view class="confirm-actions">
            <view
              class="bc-line action-btn"
              :class="{ 'bc-muted': submitting }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('cancel-confirm')"
            >{{ pendingConfirm.cancelLabel }}</view>
            <view
              class="bc-primary action-btn"
              :class="{ 'danger-btn': pendingConfirm.danger, 'bc-muted': submitting }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('confirm-action')"
            >{{ submitting ? '正在提交…' : pendingConfirm.confirmLabel }}</view>
          </view>
        </view>
      </custom-panel>
    </template>
  </view>
</template>

<style scoped lang="scss">
@import "../../orders/case.scss";

.live-staff-service.bc {
  padding-bottom: calc(116px + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.live-staff-service .tabular {
  font-variant-numeric: tabular-nums;
}
.live-staff-service .service-hero {
  background: var(--care-hero);
  border-radius: 0 0 20px 20px;
}
.live-staff-service .hero-row {
  align-items: flex-start;
  flex-wrap: wrap;
  gap: 8px;
}
.live-staff-service .hero-service-name {
  flex: 1;
  min-width: 0;
  font-size: 17px;
  font-weight: 650;
  line-height: 1.4;
  overflow-wrap: anywhere;
}
.live-staff-service .hero-pill {
  flex: none;
  white-space: nowrap;
  font-size: 12px;
  font-weight: 600;
  padding: 4px 10px;
  border-radius: 10px;
  background: rgba(255, 255, 255, 0.22);
  color: #ffffff;
}
.live-staff-service .hero-pill.pill-active {
  background: #fff5de;
  color: #77501b;
}
.live-staff-service .elapsed-label {
  margin-top: 12px;
  font-size: 12px;
  opacity: 0.88;
}
.live-staff-service .elapsed-clock {
  margin-top: 4px;
  font-size: clamp(30px, 9vw, 40px);
  font-weight: 700;
  line-height: 1.2;
}
.live-staff-service .time-strip {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-top: 14px;
  padding: 10px 12px;
  border-radius: 10px;
  background: rgba(255, 255, 255, 0.14);
}
.live-staff-service .time-col {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.live-staff-service .time-sep {
  width: 1px;
  height: 32px;
  background: rgba(255, 255, 255, 0.28);
  flex: none;
}
.live-staff-service .time-key-row {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
}
.live-staff-service .time-key {
  font-size: 11px;
  opacity: 0.86;
}
.live-staff-service .time-val {
  font-size: 13px;
  font-weight: 600;
  line-height: 1.35;
}
.live-staff-service .due-pill {
  padding: 1px 6px;
  border-radius: 4px;
  background: #fff5de;
  color: #77501b;
  font-size: 11px;
  font-weight: 600;
}
.live-staff-service .detail-row {
  align-items: flex-start;
  gap: 10px;
}
.live-staff-service .compact-row {
  min-height: 40px;
  padding: 6px 0;
}
.live-staff-service .field-label {
  flex: none;
  white-space: nowrap;
  color: var(--care-muted);
  text-align: left;
  max-width: none;
}
.live-staff-service .bc-val {
  color: var(--care-text);
  font-weight: 500;
  overflow-wrap: anywhere;
}
.live-staff-service .privacy-note {
  margin-top: 10px;
  color: var(--care-muted);
}
.live-staff-service .notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-service .notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-service .notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.live-staff-service .notice-danger {
  background: #ffebe3;
  color: #a33723;
}
.live-staff-service .sub-head {
  font-size: 13px;
  font-weight: 600;
  color: var(--care-text);
  margin-bottom: 8px;
}
.live-staff-service .segments-section {
  margin-bottom: 14px;
  padding-bottom: 12px;
  border-bottom: 1px dashed var(--care-border);
}
.live-staff-service .segment-item {
  padding: 10px 12px;
  margin-bottom: 10px;
  border-radius: 10px;
  background: #f6f9f7;
}
.live-staff-service .segment-item:last-child {
  margin-bottom: 0;
}
.live-staff-service .segment-top {
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
}
.live-staff-service .segment-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}
.live-staff-service .segment-badges {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
}
.live-staff-service .segment-elapsed {
  margin-top: 6px;
  font-size: 13px;
  font-weight: 600;
  color: var(--care-link);
}
.live-staff-service .segment-btn {
  margin-top: 10px;
  width: 100%;
  min-height: 44px;
}
.live-staff-service .state-badge {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 6px;
  font-size: 11px;
  font-weight: 600;
  line-height: 1.45;
  white-space: nowrap;
}
.live-staff-service .state-badge.tone-scheduled {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-service .state-badge.tone-active,
.live-staff-service .state-badge.tone-done {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-service .state-badge.tone-pending,
.live-staff-service .state-badge.tone-warning {
  background: #fff4e6;
  color: #85400d;
}
.live-staff-service .state-badge.tone-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-service .state-badge.tone-danger {
  background: #ffebe3;
  color: #a33723;
}
.live-staff-service .state-badge.tone-muted {
  background: #f1f4f2;
  color: #52665c;
}
.live-staff-service .proposal-head {
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 6px;
}
.live-staff-service .proposal-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}
.live-staff-service .quick-options {
  gap: 8px;
}
.live-staff-service .quick-chip {
  flex: 1 1 20%;
  min-width: 68px;
  min-height: 44px;
  padding: 6px 8px;
  text-align: center;
}
.live-staff-service .minutes-input {
  font-size: 15px;
  font-weight: 500;
  min-height: 44px;
}
.live-staff-service .full-btn {
  margin-top: 12px;
  width: 100%;
  min-height: 44px;
}
.live-staff-service .preview-card {
  border-top: 1px dashed var(--care-border);
  margin-top: 14px;
  padding-top: 12px;
}
.live-staff-service .amount-row {
  margin-top: 4px;
  padding-top: 12px;
  border-top: 1px dashed var(--care-border);
  border-bottom: none;
}
.live-staff-service .amount-row .bc-money {
  margin-left: auto;
  white-space: nowrap;
}
.live-staff-service .inline-actions,
.live-staff-service .verify-actions,
.live-staff-service .confirm-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 14px;
}
.live-staff-service .action-btn {
  flex: 1 1 112px;
  min-height: 44px;
  text-align: center;
}
.live-staff-service .feedback-head {
  align-items: center;
  margin-bottom: 10px;
}
.live-staff-service .feedback-title-row {
  display: flex;
  align-items: center;
  gap: 8px;
}
.live-staff-service .feedback-title {
  margin-bottom: 0;
}
.live-staff-service .feedback-input,
.live-staff-service .interrupt-input {
  width: 100%;
  box-sizing: border-box;
  min-height: 96px;
  padding: 10px 12px;
  border-radius: 10px;
  border: 1px solid var(--care-border);
  background: #fafcfb;
  color: var(--care-text);
  font-size: 14px;
  line-height: 1.55;
}
.live-staff-service .photo-preview-row {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-top: 12px;
}
.live-staff-service .photo-thumb {
  width: 72px;
  height: 72px;
  border-radius: 10px;
  flex: none;
  background: #f1f4f2;
}
.live-staff-service .photo-meta {
  flex: 1;
  min-width: 0;
}
.live-staff-service .photo-name {
  display: block;
  font-size: 13px;
  color: var(--care-text);
  margin-bottom: 8px;
}
.live-staff-service .photo-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}
.live-staff-service .photo-btn {
  flex: 1 1 76px;
  min-height: 44px;
  padding: 6px 12px;
}
.live-staff-service .danger-line {
  border-color: #e3b8ab;
  color: #a63e28;
}
.live-staff-service .utility-row {
  min-height: 48px;
}
.live-staff-service .block-hint {
  font-size: 12px;
  color: #85400d;
  background: #fff4e6;
  padding: 10px 12px;
  border-radius: 10px;
  line-height: 1.55;
}
.live-staff-service .action-bar {
  flex-wrap: wrap;
}
.live-staff-service .bar-refresh,
.live-staff-service .bar-primary {
  min-width: 0;
  min-height: 44px;
  text-align: center;
  padding: 9px 14px;
  transition: transform 0.12s cubic-bezier(0.23, 1, 0.32, 1), opacity 0.12s;
}
.live-staff-service .bar-refresh {
  flex: 0 0 auto;
}
.live-staff-service .bar-refresh:active,
.live-staff-service .bar-primary:active {
  transform: scale(0.98);
}
.live-staff-service .bar-refresh.bc-muted:active,
.live-staff-service .bar-primary.bc-muted:active {
  transform: none;
}
.live-staff-service .confirm-body {
  padding: 4px 2px 12px;
}
.live-staff-service .confirm-highlight {
  color: var(--care-price);
  font-weight: 700;
}
.live-staff-service .confirm-warning {
  margin-top: 12px;
}
.live-staff-service .reason-options {
  margin-top: 12px;
  gap: 8px;
}
.live-staff-service .reason-chip {
  flex: 1 1 40%;
  min-width: 112px;
  min-height: 44px;
  text-align: center;
}
.live-staff-service .char-meta {
  text-align: right;
  font-size: 12px;
  color: var(--care-muted);
  margin-top: 4px;
}
.live-staff-service .bc-primary.danger-btn {
  background: #ac412b;
  color: #ffffff;
  box-shadow: none;
}

.care-second.live-staff-service {
  .service-hero {
    border-radius: 0;
    background: linear-gradient(white, #fff0df);
    color: var(--care-text);
  }
  .hero-pill {
    background: var(--care-tint);
    color: var(--care-link);
  }
  .hero-pill.pill-active {
    background: #fff4e6;
    color: #94430f;
  }
  .time-strip {
    background: rgba(255, 255, 255, 0.8);
    border: 1px solid #f0dfd0;
  }
  .time-sep {
    background: #e9d6c5;
  }
  .segment-item {
    background: #faf8f6;
  }
  .feedback-input,
  .interrupt-input {
    background: #faf8f6;
  }
  .bc-primary.danger-btn {
    background: #c33219;
  }
  .reason-chip.bc-on,
  .quick-chip.bc-on {
    background: var(--care-tint);
    color: var(--care-link);
    box-shadow: inset 0 0 0 1px var(--care-brand);
  }
}

.care-third.live-staff-service {
  .service-hero {
    margin: var(--care-gutter);
    padding: 32rpx;
    background: var(--care-hero);
    border-radius: var(--care-radius);
  }
  .hero-pill {
    background: #e1fbf7;
    color: #09635f;
  }
  .hero-pill.pill-active {
    background: #fff5de;
    color: #77501b;
  }
  .segment-item {
    background: #f2f7f7;
  }
  .feedback-input,
  .interrupt-input {
    background: #f8fafb;
  }
  .bc-alert.notice-success {
    background: #e7f6ed;
    color: #19684d;
  }
  .bc-alert.notice-info {
    background: #eaf4fb;
    color: #1f5578;
  }
  .bc-alert.notice-warning {
    background: #fff4e6;
    color: #85400d;
  }
  .bc-alert.notice-danger {
    background: #ffebe3;
    color: #a33723;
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
  .live-staff-service .bar-refresh,
  .live-staff-service .bar-primary {
    transition: none;
  }
  .live-staff-service .bar-refresh:active,
  .live-staff-service .bar-primary:active {
    transform: none;
  }
}
</style>
