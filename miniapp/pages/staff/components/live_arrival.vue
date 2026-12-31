<script setup>
import { computed, ref, watch } from 'vue'

const props = defineProps({
  second: Boolean,
  third: Boolean,
  ready: Boolean,
  loading: Boolean,
  busy: Boolean,
  error: { type: String, default: '' },
  invalidQuery: Boolean,
  terminalError: { type: Object, default: null },
  canRetry: Boolean,
  detail: { type: Object, default: null },
  phase: { type: String, default: '' },
  resting: Boolean,
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  needsVerification: Boolean,
  startedSuccess: Boolean,
  hasLocation: Boolean,
  photo: { type: String, default: '' },
  note: { type: String, default: '' },
  exceptionMode: Boolean,
  reason: { type: String, default: '' },
  place: { type: String, default: '' },
  locationFailed: Boolean,
  photoFailed: Boolean,
  locating: Boolean,
  capturing: Boolean,
  missingItems: { type: Array, default: () => [] },
  formError: { type: String, default: '' },
  code: { type: String, default: '' },
  codeError: { type: String, default: '' },
  submitting: Boolean,
  confirming: { type: Object, default: null },
  canCheckIn: Boolean,
  canVerify: Boolean,
  canRecordContact: Boolean,
  canReportAbsence: Boolean,
  reasonOptions: { type: Array, default: () => [] },
  contactOptions: { type: Array, default: () => [] },
})

const emit = defineEmits([
  'reload',
  'back',
  'acknowledge-verification',
  'locate',
  'clear-location',
  'capture-photo',
  'clear-photo',
  'input-note',
  'toggle-exception',
  'select-reason',
  'input-reason',
  'input-place',
  'open-checkin',
  'input-code',
  'clear-code',
  'open-start',
  'open-contact',
  'open-absence',
  'cancel-confirm',
  'confirm-action',
])

const photoBroken = ref(false)
watch(
  () => props.photo,
  () => {
    photoBroken.value = false
  },
)

const pageTitle = computed(() => {
  if (props.phase === 'confirmed') return '验证开始'
  if (props.phase === 'pending') return '签到核实进度'
  if (props.phase === 'in_service') return '服务进行中'
  return '到场签到'
})

const statusKind = computed(() => {
  if (props.terminalError?.kind) return props.terminalError.kind
  if (props.invalidQuery) return 'empty'
  return 'error'
})

const statusTitle = computed(() => {
  if (props.terminalError?.title) return props.terminalError.title
  if (props.invalidQuery) return '无法打开到场页面'
  return '暂时无法读取安排'
})

const statusDescription = computed(() => props.error || '请返回服务单详情查看最新进度')

const heroTitle = computed(() => {
  if (props.phase === 'checkin') {
    return props.detail?.arrival?.state === 'rejected' ? '需重新签到' : '待到场签到'
  }
  if (props.phase === 'pending') return '异常签到核实中'
  if (props.phase === 'confirmed') return '已确认到场'
  if (props.phase === 'blocked') return '到场流程受限'
  if (props.phase === 'pending_confirmation') return '订单待确认'
  if (props.phase === 'in_service') return '服务已开始'
  if (props.phase === 'started_drift') return '状态待核对'
  return props.detail?.statusLabel || '到场签到'
})

const heroSubtitle = computed(() => {
  if (props.phase === 'checkin') {
    return props.detail?.arrival?.state === 'rejected'
      ? '上次到场核实未通过，请重新提交现场凭证或异常签到'
      : '签到仅记录到场，验证 6 位验证码后才正式开始计时'
  }
  if (props.phase === 'pending') return '客服正在核实实际到场时间，核实通过后仍须验证开始'
  if (props.phase === 'confirmed') {
    return props.detail?.arrival?.lateText
      ? props.detail.arrival.lateText + '，请核对 6 位验证码开始服务'
      : '请向用户获取 6 位验证码后验证开始服务'
  }
  if (props.phase === 'blocked') return '当前到场流程已受限，暂不可继续办理签到或验码，请等待平台核实'
  if (props.phase === 'pending_confirmation') return '当前订单尚待确认，暂不可签到或开始服务'
  if (props.phase === 'in_service') return '本轮服务已正式开始，请返回服务单详情查看'
  return '当前服务状态暂不支持签到或验码操作，请刷新核对'
})

const showSteps = computed(() => props.detail?.status === 'scheduled')
const checkInDone = computed(() =>
  props.phase === 'confirmed' || props.phase === 'started_drift' || props.detail?.arrival?.state === 'confirmed' || props.detail?.arrival?.state === 'started',
)
const locateText = computed(() => {
  if (props.locating) return '正在定位…'
  if (props.hasLocation) return '已定位 · 重取'
  if (props.locationFailed) return '定位失败 · 重试'
  return '单次定位'
})
const hasMissing = computed(() => props.missingItems.length > 0)
const checkInButtonText = computed(() => {
  if (props.submitting) return '正在提交…'
  return props.exceptionMode && hasMissing.value ? '提交异常签到' : '确认到场签到'
})
</script>

<template>
  <view class="care-page bc care-work live-staff-arrival" :class="[{ 'care-second': second, 'care-third': third },
      (loading || startedSuccess || !detail) ? 'care-empty-screen care-safe-end' : '']">
    <view class="care-header">
      <custom-page-header :inverse="!second && !third" back :title="pageTitle" />
    </view>

    <custom-page-status
      v-if="loading"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="loading"
      title="正在核对本轮服务状态…"
    />

    <custom-page-status
      v-else-if="startedSuccess"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="page"
      title="已验证并开始服务"
      description="服务已正式开始，正在返回服务单详情刷新查看。"
      primary="返回服务单详情"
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
      :primary="canRetry ? '重新加载' : '返回详情'"
      :secondary="canRetry ? '返回详情' : ''"
      @primary="canRetry ? emit('reload') : emit('back')"
      @secondary="emit('back')"
    />

    <template v-else>
      <view class="bc-hero arrival-hero">
        <view class="bc-between hero-row">
          <view class="bc-head">{{ heroTitle }}</view>
          <text class="hero-pill" :class="'tone-' + detail.arrivalTone">{{ detail.arrivalLabel }}</text>
        </view>
        <view class="bc-sub">{{ heroSubtitle }}</view>
        <view v-if="showSteps" class="step-track">
          <view class="step-item" :class="{ done: checkInDone, active: !checkInDone }">
            <text class="step-dot" aria-hidden="true" />
            <text class="step-label">1. 到场签到</text>
          </view>
          <view class="step-bar" :class="{ done: checkInDone }" aria-hidden="true" />
          <view class="step-item" :class="{ active: phase === 'confirmed', done: detail.arrival && detail.arrival.state === 'started' }">
            <text class="step-dot" aria-hidden="true" />
            <text class="step-label">2. 验证开始</text>
          </view>
        </view>
      </view>

      <view
        v-if="notice && !needsVerification"
        class="bc-alert bc-spaced"
        :class="noticeTone === 'warning' ? 'notice-warning' : 'notice-success'"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <view v-if="needsVerification" class="bc-card verify-notice-card">
        <view class="bc-title">状态待核对</view>
        <view class="bc-alert notice-warning" role="alert">{{ notice || '办理结果暂未确认，已重新读取最新状态，请仔细核对后再操作。' }}</view>
        <view class="inline-actions">
          <view
            class="bc-line action-btn"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('reload')"
          >重新读取</view>
          <view
            class="bc-primary action-btn"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('acknowledge-verification')"
          >已核对最新状态</view>
        </view>
      </view>

      <view v-if="resting" class="bc-alert bc-spaced notice-info" role="status">
        当前处于休息状态，仍可办理已分配服务单的到场签到与开始验证。
      </view>

      <view v-if="phase === 'blocked'" class="bc-alert bc-spaced notice-warning" role="alert">
        当前到场流程已受限，已禁用签到、联系登记、失联上报与验码操作。
      </view>

      <view v-if="phase === 'checkin' && detail.arrival && detail.arrival.state === 'rejected'" class="bc-alert bc-spaced notice-warning" role="alert">
        上次到场核实未通过，请重新获取凭证或提交异常签到供客服核实。
      </view>

      <view class="bc-card summary-card">
        <view class="bc-between service-head">
          <view class="service-name">{{ detail.service }}</view>
          <text class="bc-tag">{{ detail.statusLabel }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">预约开始</text>
          <text class="bc-val tabular">{{ detail.startAtText }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">服务地点</text>
          <text class="bc-val">{{ detail.locationText }}</text>
        </view>
        <view v-if="detail.address" class="bc-row detail-row">
          <text class="field-label">详细地址</text>
          <text class="bc-val">{{ detail.address }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">服务对象</text>
          <text class="bc-val">{{ detail.patient }}</text>
        </view>
        <view class="bc-row detail-row">
          <text class="field-label">联系人</text>
          <text class="bc-val tabular">{{ detail.contact.name }} · {{ detail.contact.phone }}</text>
        </view>
        <view v-if="detail.remark" class="bc-row detail-row">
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

      <!-- 阶段：待到场签到 / 驳回重提 -->
      <template v-if="phase === 'checkin'">
        <view class="bc-card">
          <view class="bc-title">到场凭证</view>

          <view class="proof-item">
            <view
              class="proof-main"
              :class="{ disabled: !canCheckIn || locating }"
              hover-class="bc-press"
              aria-role="button"
              :aria-label="locateText"
              @tap="canCheckIn && !locating && emit('locate')"
            >
              <text class="proof-label"><text v-if="!exceptionMode || !hasMissing" class="req">*</text> 当前位置</text>
              <text class="proof-status" :class="{ ok: hasLocation, fail: locationFailed && !hasLocation }">
                {{ locateText }} ›
              </text>
            </view>
            <view
              v-if="hasLocation"
              class="proof-clear"
              aria-role="button"
              aria-label="清除定位"
              hover-class="bc-press"
              @tap="canCheckIn && !locating && emit('clear-location')"
            >清除</view>
          </view>

          <view class="proof-item photo-header">
            <text class="proof-label"><text v-if="!exceptionMode || !hasMissing" class="req">*</text> 现场标识照片</text>
            <view class="photo-head-right">
              <text class="status-chip" :class="{ ok: !!photo }">{{ photo ? '已拍摄' : '待拍摄' }}</text>
              <view
                v-if="photo"
                class="proof-clear"
                aria-role="button"
                aria-label="清除照片"
                hover-class="bc-press"
                @tap="canCheckIn && !capturing && emit('clear-photo')"
              >清除</view>
            </view>
          </view>

          <view
            class="photo-slot"
            :class="{ filled: !!photo, disabled: !canCheckIn || capturing }"
            hover-class="bc-press"
            aria-role="button"
            :aria-label="photo ? '重新拍摄现场标识照片' : '拍摄现场标识照片'"
            @tap="canCheckIn && !capturing && emit('capture-photo')"
          >
            <template v-if="photo">
              <image
                v-if="!photoBroken"
                class="photo-thumb"
                :src="photo"
                mode="aspectFill"
                @error="photoBroken = true"
              />
              <view v-else class="photo-thumb photo-fallback" aria-hidden="true">已选</view>
              <view class="photo-info">
                <text class="photo-title">{{ photoBroken ? '预览暂不可用，可重拍' : '已拍摄现场标识照片' }}</text>
                <text class="photo-meta">仅用于到场核实</text>
              </view>
              <text class="photo-action">重拍 ›</text>
            </template>
            <template v-else>
              <view class="photo-info">
                <text class="photo-title">{{ capturing ? '正在打开相机…' : '打开相机拍摄现场标识' }}</text>
                <text class="photo-meta">如医院标牌、导诊台外观，请避开人脸与证件</text>
              </view>
              <text class="photo-action">去拍摄 ›</text>
            </template>
          </view>

          <view class="bc-note">点击签到时仅获取一次位置和照片。禁拍或未授权时可用异常签到。</view>

          <view class="field-block">
            <view class="proof-label"><text class="req">*</text> 到场说明</view>
            <textarea
              class="arrival-textarea"
              :value="note"
              :disabled="!canCheckIn"
              maxlength="200"
              :cursor-spacing="120"
              placeholder="填写到场位置及现场情况（勿填隐私信息）"
              @input="emit('input-note', $event.detail?.value ?? $event.target?.value ?? '')"
            />
          </view>

          <view v-if="formError" class="bc-alert notice-warning" role="alert">{{ formError }}</view>
        </view>

        <view class="bc-card anomaly-card">
          <view
            class="anomaly-toggle"
            hover-class="bc-press"
            aria-role="button"
            :aria-expanded="exceptionMode"
            @tap="canCheckIn && emit('toggle-exception')"
          >
            <view class="anomaly-left">
              <text class="anomaly-title">禁拍或定位失败</text>
              <text v-if="!exceptionMode && (locationFailed || photoFailed) && hasMissing" class="anomaly-badge">建议展开</text>
            </view>
            <text class="bc-link">{{ exceptionMode ? '收起' : '异常签到' }} ›</text>
          </view>

          <view v-if="exceptionMode" class="anomaly-body">
            <template v-if="hasMissing">
              <view class="bc-alert notice-info">
                当前缺少{{ missingItems.join('、') }}。请如实填写异常原因与实际所在地点，提交后由客服核实实际到场时间。
              </view>

              <view class="bc-options reason-options">
                <view
                  v-for="item in reasonOptions"
                  :key="item"
                  class="bc-chip reason-chip"
                  :class="{ 'bc-on': reason === item }"
                  aria-role="button"
                  hover-class="bc-press"
                  @tap="canCheckIn && emit('select-reason', item)"
                >{{ item }}</view>
              </view>

              <view class="field-block">
                <view class="proof-label"><text class="req">*</text> 异常原因</view>
                <input
                  class="arrival-input"
                  :value="reason"
                  :disabled="!canCheckIn"
                  maxlength="80"
                  confirm-type="next"
                  :cursor-spacing="100"
                  placeholder="请选择或填写异常原因"
                  @input="emit('input-reason', $event.detail?.value ?? $event.target?.value ?? '')"
                />
              </view>

              <view class="field-block">
                <view class="proof-label"><text class="req">*</text> 实际所在地点</view>
                <input
                  class="arrival-input"
                  :value="place"
                  :disabled="!canCheckIn"
                  maxlength="100"
                  confirm-type="done"
                  :cursor-spacing="100"
                  placeholder="如：门诊一楼导诊台旁"
                  @input="emit('input-place', $event.detail?.value ?? $event.target?.value ?? '')"
                />
              </view>
            </template>
            <view v-else class="bc-alert notice-success">
              定位和照片已就绪，可确认签到。
            </view>
          </view>
        </view>

        <view class="bc-bar action-bar">
          <view
            class="bc-line bar-secondary"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            hover-class="bc-press"
            @tap="!busy && emit('reload')"
          >刷新状态</view>
          <view
            class="bc-primary bc-grow bar-primary"
            :class="{ 'bc-muted': !canCheckIn || locating || capturing }"
            aria-role="button"
            hover-class="bc-press"
            @tap="canCheckIn && emit('open-checkin')"
          >{{ checkInButtonText }}</view>
        </view>
      </template>

      <!-- 阶段：异常签到待客服核实 -->
      <template v-else-if="phase === 'pending'">
        <view class="bc-card">
          <view class="bc-title">核实进度</view>
          <view v-if="detail.arrival && detail.arrival.arrivedAtText" class="bc-row detail-row">
            <text class="field-label">记录到场时间</text>
            <text class="bc-val tabular">{{ detail.arrival.arrivedAtText }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">计时状态</text>
            <text class="bc-val">暂不计服务时长</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">后续步骤</text>
            <text class="bc-val">核实通过后仍须输入 6 位验证码</text>
          </view>
          <view class="bc-note">如核实退回，返回刷新后可重新提交凭证或异常签到。</view>
        </view>

        <view class="bc-bar action-bar">
          <view
            class="bc-line bar-secondary"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('back')"
          >返回详情</view>
          <view
            class="bc-primary bc-grow bar-primary"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            hover-class="bc-press"
            @tap="!busy && emit('reload')"
          >刷新状态</view>
        </view>
      </template>

      <!-- 阶段：已确认到场（验码开始 / 登记联系 / 上报失联） -->
      <template v-else-if="phase === 'confirmed'">
        <view class="bc-card">
          <view class="bc-between card-head">
            <view class="bc-title card-title-inline">服务验证码</view>
            <text class="code-count" :class="{ 'bc-bad': !!codeError }">{{ code.length }} / 6 位</text>
          </view>
          <view v-if="detail.arrival && detail.arrival.arrivedAtText" class="bc-note tabular">
            到场时间 {{ detail.arrival.arrivedAtText }}{{ detail.arrival.lateText ? ' · ' + detail.arrival.lateText : '' }}
          </view>

          <view class="code-wrap" :class="{ invalid: !!codeError, disabled: !canVerify }">
            <input
              class="code-input"
              :value="code"
              type="number"
              maxlength="6"
              confirm-type="done"
              :disabled="!canVerify"
              :cursor-spacing="125"
              aria-label="本单六位数字验证码"
              placeholder="输入 6 位数字验证码"
              placeholder-style="font-size:15px;letter-spacing:0;font-weight:400"
              @input="emit('input-code', $event.detail?.value ?? $event.target?.value ?? '')"
              @confirm="canVerify && emit('open-start')"
            />
            <view
              v-if="code.length && canVerify"
              class="code-clear"
              aria-role="button"
              aria-label="清空验证码"
              hover-class="bc-press"
              @tap.stop="emit('clear-code')"
            >清空</view>
          </view>

          <view class="bc-note" :class="{ 'bc-bad': !!codeError }" :role="codeError ? 'alert' : 'status'">
            {{ codeError || '请下单人确认到场后提供 6 位验证码。本页不保存验证码，切换页面后会自动清空。' }}
          </view>
        </view>

        <view class="bc-card">
          <view class="bc-title">联系记录与失联上报</view>
          <view class="bc-note">如暂无法联系本单联系人，请如实登记联系结果；需要平台协助时可提交失联上报。</view>
          <view v-if="detail.arrival && detail.arrival.reportAtText" class="bc-row detail-row compact-row">
            <text class="field-label">平台参考上报时间</text>
            <text class="bc-val tabular">{{ detail.arrival.reportAtText }}</text>
          </view>

          <view class="contact-actions">
            <view
              v-for="item in contactOptions"
              :key="item.value"
              class="bc-line contact-btn"
              :class="{ 'bc-muted': !canRecordContact }"
              aria-role="button"
              :aria-disabled="!canRecordContact"
              hover-class="bc-press"
              @tap="canRecordContact && emit('open-contact', item.value)"
            >
              <text class="contact-btn-label">登记：{{ item.label }}</text>
              <text class="contact-btn-desc">{{ item.desc }}</text>
            </view>
          </view>

          <view class="bc-rule" />

          <view
            class="bc-line absence-btn"
            :class="{ 'bc-muted': !canReportAbsence }"
            aria-role="button"
            :aria-disabled="!canReportAbsence"
            hover-class="bc-press"
            @tap="canReportAbsence && emit('open-absence')"
          >联系不上用户，上报平台</view>
          <view class="bc-note">等待受理期间不计服务时长。</view>
        </view>

        <view class="bc-bar action-bar">
          <view
            class="bc-line bar-secondary"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            hover-class="bc-press"
            @tap="!busy && emit('reload')"
          >刷新状态</view>
          <view
            class="bc-primary bc-grow bar-primary"
            :class="{ 'bc-muted': !canVerify }"
            aria-role="button"
            hover-class="bc-press"
            @tap="canVerify && emit('open-start')"
          >{{ submitting ? '正在验证…' : '验证并开始服务' }}</view>
        </view>
      </template>

      <!-- 只读状态：待确认 / 服务中 / 受限 / 其他 -->
      <template v-else>
        <view class="bc-card">
          <view class="bc-title">当前履约状态</view>
          <view class="bc-row detail-row">
            <text class="field-label">订单状态</text>
            <text class="bc-val">{{ detail.statusLabel }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">到场状态</text>
            <text class="bc-val">{{ detail.arrivalLabel }}</text>
          </view>
          <view v-if="detail.arrival && detail.arrival.arrivedAtText" class="bc-row detail-row">
            <text class="field-label">到场时间</text>
            <text class="bc-val tabular">{{ detail.arrival.arrivedAtText }}</text>
          </view>
          <view v-if="detail.startedAtText" class="bc-row detail-row">
            <text class="field-label">开始时间</text>
            <text class="bc-val tabular">{{ detail.startedAtText }}</text>
          </view>
          <view class="bc-row detail-row">
            <text class="field-label">服务反馈</text>
            <text class="bc-val">{{ detail.feedbackRequired ? '本单必填' : '选填' }}</text>
          </view>
        </view>

        <view class="bc-bar action-bar">
          <view
            class="bc-line bar-secondary"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            hover-class="bc-press"
            @tap="!busy && emit('reload')"
          >刷新状态</view>
          <view
            class="bc-primary bc-grow bar-primary"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('back')"
          >返回详情</view>
        </view>
      </template>

      <custom-panel
        v-if="confirming"
        sensitive
        :second="!!second"
        :title="confirming.title"
        @close="emit('cancel-confirm')"
      >
        <view class="confirm-body">
          <view
            v-for="item in confirming.items"
            :key="item.label"
            class="bc-row detail-row"
          >
            <text class="field-label">{{ item.label }}</text>
            <text class="bc-val">{{ item.value }}</text>
          </view>
          <view v-if="confirming.warning" class="bc-alert notice-info">{{ confirming.warning }}</view>
          <view class="confirm-actions">
            <view
              class="bc-line confirm-btn"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('cancel-confirm')"
            >{{ confirming.cancelLabel }}</view>
            <view
              class="bc-primary confirm-btn"
              :class="{ 'bc-muted': submitting }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('confirm-action')"
            >{{ submitting ? '正在提交…' : confirming.confirmLabel }}</view>
          </view>
        </view>
      </custom-panel>
    </template>
  </view>
</template>

<style scoped lang="scss">
@import "../../orders/case.scss";
@import "../work.scss";

.live-staff-arrival.bc {
  padding-bottom: calc(112px + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.live-staff-arrival .tabular {
  font-variant-numeric: tabular-nums;
}
.live-staff-arrival .arrival-hero {
  background: var(--care-hero);
  border-radius: 0 0 20px 20px;
}
.live-staff-arrival .hero-row {
  align-items: flex-start;
  flex-wrap: wrap;
  gap: 8px;
}
.live-staff-arrival .hero-pill {
  flex: none;
  white-space: nowrap;
  font-size: 12px;
  font-weight: 600;
  padding: 4px 10px;
  border-radius: 10px;
  line-height: 1.4;
  background: rgba(255, 255, 255, 0.2);
  color: #ffffff;
}
.live-staff-arrival .step-track {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-top: 14px;
}
.live-staff-arrival .step-item {
  display: flex;
  align-items: center;
  gap: 6px;
  flex: none;
  font-size: 12px;
  color: rgba(255, 255, 255, 0.72);
}
.live-staff-arrival .step-item.active,
.live-staff-arrival .step-item.done {
  color: #ffffff;
  font-weight: 600;
}
.live-staff-arrival .step-dot {
  width: 8px;
  height: 8px;
  border-radius: 50%;
  border: 2px solid currentColor;
  box-sizing: border-box;
}
.live-staff-arrival .step-item.done .step-dot {
  background: currentColor;
}
.live-staff-arrival .step-bar {
  flex: 1;
  min-width: 16px;
  height: 2px;
  background: rgba(255, 255, 255, 0.35);
}
.live-staff-arrival .step-bar.done {
  background: #ffffff;
}
.live-staff-arrival .service-head {
  align-items: flex-start;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 10px;
}
.live-staff-arrival .service-name {
  flex: 1;
  min-width: 0;
  font-size: 16px;
  font-weight: 650;
  color: var(--care-text);
  line-height: 1.45;
  overflow-wrap: anywhere;
}
.live-staff-arrival .detail-row {
  align-items: flex-start;
  gap: 10px;
}
.live-staff-arrival .compact-row {
  min-height: 40px;
  padding: 6px 0;
}
.live-staff-arrival .field-label {
  flex: none;
  white-space: nowrap;
  color: var(--care-muted);
  text-align: left;
}
.live-staff-arrival .bc-val {
  color: var(--care-text);
  font-weight: 500;
  overflow-wrap: anywhere;
}
.live-staff-arrival .notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.live-staff-arrival .notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-staff-arrival .notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-arrival .inline-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 12px;
}
.live-staff-arrival .action-btn {
  flex: 1 1 120px;
  min-height: 44px;
}
.live-staff-arrival .proof-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  min-height: 48px;
  border-bottom: 1px solid var(--care-border);
}
.live-staff-arrival .photo-header {
  border-bottom: 0;
  margin-top: 6px;
}
.live-staff-arrival .proof-main {
  flex: 1;
  min-width: 0;
  min-height: 48px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
}
.live-staff-arrival .proof-main.disabled,
.live-staff-arrival .photo-slot.disabled {
  opacity: 0.6;
}
.live-staff-arrival .proof-label {
  font-size: 14px;
  font-weight: 500;
  color: var(--care-text);
}
.live-staff-arrival .req {
  color: #b5412c;
  margin-right: 4px;
}
.live-staff-arrival .proof-status {
  flex: none;
  font-size: 13px;
  font-weight: 600;
  color: var(--care-link);
}
.live-staff-arrival .proof-status.ok {
  color: #19684d;
}
.live-staff-arrival .proof-status.fail {
  color: #b5412c;
}
.live-staff-arrival .photo-head-right {
  display: flex;
  align-items: center;
  gap: 8px;
  flex: none;
}
.live-staff-arrival .status-chip {
  font-size: 12px;
  padding: 2px 8px;
  border-radius: 6px;
  background: #f1f4f2;
  color: var(--care-muted);
}
.live-staff-arrival .status-chip.ok {
  background: #e7f6ed;
  color: #19684d;
}
.live-staff-arrival .proof-clear {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-width: 44px;
  min-height: 44px;
  padding: 0 10px;
  border-radius: 8px;
  font-size: 13px;
  color: var(--care-muted);
  background: #f4f6f5;
  flex: none;
}
.live-staff-arrival .photo-slot {
  display: flex;
  align-items: center;
  gap: 12px;
  min-height: 68px;
  padding: 12px;
  margin: 6px 0 10px;
  border: 1px dashed var(--care-border);
  border-radius: 12px;
  background: #f7faf8;
}
.live-staff-arrival .photo-slot.filled {
  border-style: solid;
}
.live-staff-arrival .photo-thumb {
  width: 48px;
  height: 48px;
  border-radius: 8px;
  flex: none;
  background: #e6ece8;
}
.live-staff-arrival .photo-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 12px;
  color: var(--care-muted);
}
.live-staff-arrival .photo-info {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.live-staff-arrival .photo-title {
  font-size: 14px;
  font-weight: 500;
  color: var(--care-text);
}
.live-staff-arrival .photo-meta {
  font-size: 12px;
  color: var(--care-muted);
  line-height: 1.4;
}
.live-staff-arrival .photo-action {
  flex: none;
  font-size: 13px;
  font-weight: 600;
  color: var(--care-link);
}
.live-staff-arrival .field-block {
  margin-top: 12px;
}
.live-staff-arrival .arrival-textarea {
  width: 100%;
  height: 96px;
  box-sizing: border-box;
  margin-top: 8px;
  padding: 12px;
  border: 1px solid var(--care-border);
  border-radius: 10px;
  background: #f8faf9;
  color: var(--care-text);
  font-size: 16px;
  line-height: 1.5;
}
.live-staff-arrival .arrival-input {
  width: 100%;
  min-height: 44px;
  box-sizing: border-box;
  margin-top: 8px;
  padding: 8px 12px;
  border: 1px solid var(--care-border);
  border-radius: 10px;
  background: #f8faf9;
  color: var(--care-text);
  font-size: 16px;
  text-align: left;
}
.live-staff-arrival .anomaly-card {
  padding-top: 8px;
  padding-bottom: 12px;
}
.live-staff-arrival .anomaly-toggle {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  min-height: 48px;
}
.live-staff-arrival .anomaly-left {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  min-width: 0;
}
.live-staff-arrival .anomaly-title {
  font-size: 15px;
  font-weight: 600;
  color: var(--care-text);
}
.live-staff-arrival .anomaly-badge {
  font-size: 11px;
  padding: 2px 8px;
  border-radius: 6px;
  background: #ffebe3;
  color: #a33723;
}
.live-staff-arrival .anomaly-body {
  padding-top: 8px;
  border-top: 1px solid var(--care-border);
}
.live-staff-arrival .reason-options {
  gap: 8px;
}
.live-staff-arrival .reason-chip {
  min-height: 44px;
  padding: 8px 14px;
  font-size: 13px;
}
.live-staff-arrival .card-head {
  align-items: center;
  margin-bottom: 4px;
}
.live-staff-arrival .card-title-inline {
  margin-bottom: 0;
}
.live-staff-arrival .code-count {
  font-size: 12px;
  color: var(--care-muted);
  flex: none;
}
.live-staff-arrival .code-wrap {
  position: relative;
  display: flex;
  align-items: center;
  margin: 12px 0 6px;
  border: 1px solid var(--care-border);
  border-radius: 12px;
  background: #f5f9f7;
}
.live-staff-arrival .code-wrap.invalid {
  border-color: #b5412c;
  background: #fff5f3;
}
.live-staff-arrival .code-wrap.disabled {
  opacity: 0.6;
}
.live-staff-arrival .code-input {
  flex: 1;
  min-width: 0;
  height: 56px;
  padding: 0 52px;
  box-sizing: border-box;
  font-size: 22px;
  font-weight: 650;
  letter-spacing: 6px;
  text-align: center;
  color: var(--care-text);
}
.live-staff-arrival .code-clear {
  position: absolute;
  right: 4px;
  top: 50%;
  transform: translateY(-50%);
  display: flex;
  align-items: center;
  justify-content: center;
  min-width: 44px;
  min-height: 44px;
  padding: 0 8px;
  font-size: 13px;
  color: var(--care-muted);
}
.live-staff-arrival .contact-actions {
  display: flex;
  flex-direction: column;
  gap: 10px;
  margin-top: 12px;
}
.live-staff-arrival .contact-btn {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  justify-content: center;
  min-height: 48px;
  padding: 10px 14px;
  border-radius: var(--care-radius);
  text-align: left;
  --care-press-scale: 1; /* 两行选项卡只变透明度，不缩放 */
}
.live-staff-arrival .contact-btn-label {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-link);
}
.live-staff-arrival .contact-btn-desc {
  font-size: 12px;
  font-weight: 400;
  color: var(--care-muted);
  margin-top: 2px;
}
.live-staff-arrival .absence-btn {
  min-height: 44px;
  border-color: #e3b8ab;
  color: #a63e28;
}
.live-staff-arrival .action-bar {
  flex-wrap: wrap;
}
.live-staff-arrival .bar-secondary {
  flex: 0 0 auto;
  min-height: 44px;
}
.live-staff-arrival .bar-primary {
  flex: 1 1 150px;
  min-height: 44px;
}
.live-staff-arrival .confirm-body {
  padding: 4px 2px 12px;
}
.live-staff-arrival .confirm-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 16px;
}
.live-staff-arrival .confirm-btn {
  flex: 1 1 112px;
  min-height: 44px;
}

.care-second.live-staff-arrival {
  .arrival-hero {
    border-radius: 0;
    background: linear-gradient(white, #fff0df);
  }
  .hero-pill {
    background: var(--care-tint);
    color: var(--care-link);
  }
  .step-item {
    color: var(--care-muted);
  }
  .step-item.active,
  .step-item.done {
    color: var(--care-link);
  }
  .step-bar {
    background: #e5d8cc;
  }
  .step-bar.done {
    background: var(--care-brand);
  }
  .bc-tag {
    background: var(--care-tint);
    color: var(--care-link);
  }
  .photo-slot,
  .arrival-textarea,
  .arrival-input,
  .code-wrap {
    background: #faf8f6;
  }
  .status-chip,
  .proof-clear {
    background: var(--care-background, #f8f6f3);
  }
  .status-chip.ok {
    background: #e7f6ed;
  }
  .code-wrap.invalid {
    background: #fff5f3;
  }
  .absence-btn {
    border-color: #f3bd9e;
    color: #a63e28;
    background: #ffffff;
  }
}

.care-third.live-staff-arrival {
  .arrival-hero {
    margin: var(--care-gutter);
    padding: 32rpx;
    border-radius: var(--care-radius);
    background: var(--care-hero);
  }
  .hero-pill {
    background: #e1fbf7;
    color: #09635f;
  }
  .photo-slot,
  .code-wrap {
    background: #f0faf9;
  }
  .code-wrap.invalid {
    background: #fff5f3;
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
}

@media (prefers-reduced-motion: reduce) {
  .live-staff-arrival .bc-primary,
  .live-staff-arrival .bc-line,
  .live-staff-arrival .bc-chip {
    transition: none;
  }
  .live-staff-arrival .bc-primary:active,
  .live-staff-arrival .bc-line:active,
  .live-staff-arrival .bc-chip:active {
    transform: none;
  }
}
</style>
