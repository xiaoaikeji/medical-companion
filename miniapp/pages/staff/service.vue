<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import OrderFields from './components/order_fields.vue'
import ServiceSecond from './components/service_second.vue'
import { computed, ref, watch } from 'vue'
import { onHide, onUnload } from '@dcloudio/uni-app'
import { useStaffOrder, timerLabel } from '@/store/staff.js'
import { staffMoney } from '@/utils/staff-display.js'
import { localTime, minute } from '@/utils/format.js'
import { back, go, toast } from '@/store/local.js'
import { selectPhoto } from '@/utils/native.js'

const MAX_PHOTOS = 6
const BASE_HANDOVER_REASONS = ['身体不适', '突发事务', '交通或现场受阻']
const INTERRUPT_REASONS = ['用户临时中止', '现场条件无法继续', '人员突发状况']

const { row: r, shown, act, time, fields, reveal, closeFields, message, tick, open } = useStaffOrder()
const text = ref(''),
  images = ref([]),
  panel = ref(''),
  units = ref(1),
  unitsInput = ref('1'),
  reason = ref(''),
  picking = ref(false),
  submitting = ref(false),
  formError = ref(''),
  panelError = ref('')

let photoSeq = 0,
  panelOpenedFor = ''

const isActiveStarted = computed(() => !!r.value && r.value.stage === 'active' && !!r.value.started)
const isHistory = computed(() => !!r.value && r.value.stage === 'history')
const isPreStart = computed(() => !!r.value && r.value.stage === 'active' && !r.value.started)

const headerTitle = computed(() => {
  if (!secondAppearance.value) return '服务进度'
  if (isHistory.value) return '服务记录'
  if (isActiveStarted.value && r.value.restricted) return '服务受限'
  return '服务进度'
})

const elapsed = computed(() =>
  isActiveStarted.value ? timerLabel(Math.max(0, time.value - r.value.started), true) : '00:00:00',
)

const canEditFeedback = computed(() => isActiveStarted.value && !r.value.restricted)
const canViewAuth = computed(() => isActiveStarted.value && !r.value.restricted)
const canApplyExtra = computed(
  () => isActiveStarted.value && !r.value.restricted && !r.value.handover && !!r.value.rate && !r.value.extra,
)
const canRespondExtra = computed(
  () =>
    isActiveStarted.value &&
    !r.value.restricted &&
    !r.value.handover &&
    r.value.extra?.status === '待双方确认' &&
    r.value.extra?.by === '下单人',
)
const canAbandonExtra = computed(
  () => isActiveStarted.value && !r.value.restricted && r.value.extra?.status === '待双方确认',
)
const canHandover = computed(() => isActiveStarted.value && !r.value.handover)
const canInterrupt = computed(() => isActiveStarted.value)

const completeBlockReason = computed(() => {
  if (!isActiveStarted.value) return ''
  if (r.value.restricted) return '资格受限，请先联系客服协调交接或报告中断'
  if (r.value.handover) return '交接申请待客服核实，暂不可提交完成'
  if (r.value.extra) return '请先核实或处理进行中的加时申请'
  return ''
})

const canComplete = computed(() => isActiveStarted.value && !completeBlockReason.value)
const isEarlyComplete = computed(() => isActiveStarted.value && time.value < r.value.end)

const quickUnitOptions = computed(() => ((r.value?.unit || 60) <= 5 ? [10, 20, 30] : [1, 2, 3]))

const parsedUnits = computed(() => {
  const raw = String(unitsInput.value ?? '').trim()
  if (!/^[1-9]\d*$/.test(raw)) return 0
  const n = Number(raw)
  const unit = r.value?.unit || 60
  if (!Number.isSafeInteger(n) || n <= 0 || !Number.isSafeInteger(unit) || unit < 1) return 0
  const minutes = n * unit
  if (!Number.isSafeInteger(minutes)) return 0
  if (r.value?.end && minutes > (Number.MAX_SAFE_INTEGER - r.value.end) / minute) return 0
  const unitCents = Math.round((r.value?.rate || 0) * 100)
  if (!Number.isSafeInteger(n * unitCents)) return 0
  return n
})

const extraPreview = computed(() => {
  const order = r.value
  if (!order) return { valid: false, minutes: 0, amount: 0, projectedEnd: 0 }
  if (order.extra) {
    return {
      valid: true,
      minutes: order.extra.minutes,
      amount: order.extra.amount,
      projectedEnd: order.end + order.extra.minutes * minute,
    }
  }
  const n = parsedUnits.value
  if (!n || !order.rate) return { valid: false, minutes: 0, amount: 0, projectedEnd: 0 }
  const minutes = n * (order.unit || 60)
  return {
    valid: true,
    minutes,
    amount: n * Math.round(order.rate * 100),
    projectedEnd: order.end + minutes * minute,
  }
})

const handoverReasons = computed(() =>
  r.value?.restricted ? ['资格受限需交接', ...BASE_HANDOVER_REASONS] : BASE_HANDOVER_REASONS,
)

const panelTitle = computed(() => {
  if (panel.value === '完成') return isEarlyComplete.value ? '确认提前结束' : '确认提交完成'
  if (panel.value === '中断') return '报告服务中断'
  return panel.value
})

const feedbackSummary = computed(() => {
  const hasText = !!text.value.trim()
  const count = images.value.length
  if (hasText && count) return '已填文字 · ' + count + ' 张照片'
  if (count) return '仅 ' + count + ' 张照片'
  if (hasText) return '仅文字'
  return '未填写（选填）'
})

const panelConfirmLabel = computed(() => {
  if (panel.value === '完成') return isEarlyComplete.value ? '用户已同意，确认结束' : '确认提交完成'
  if (panel.value === '中断') return '确认报告中断'
  if (panel.value === '申请交接') return '确认提交交接'
  if (panel.value === '申请加时') return '确认申请加时'
  if (panel.value === '同意加时') return '确认同意加时'
  if (panel.value === '放弃加时') return '确认放弃加时'
  return '确认' + panel.value
})

const identityKey = computed(() =>
  isActiveStarted.value ? r.value.no + '|' + r.value.version : '',
)

const panelGuard = computed(() => {
  const order = r.value
  if (!isActiveStarted.value) return ''
  return [
    order.no,
    order.version,
    order.stage,
    order.status,
    order.started,
    order.end,
    order.restricted || '',
    order.handover || '',
    order.rate || 0,
    order.unit || 0,
    order.extra
      ? [order.extra.by, order.extra.minutes, order.extra.amount, order.extra.status].join('|')
      : '',
    (order.missing || []).join(','),
  ].join('|')
})

function clearFeedbackDraft() {
  photoSeq++
  picking.value = false
  text.value = ''
  images.value = []
  formError.value = ''
}

function dismissPanel() {
  panel.value = ''
  reason.value = ''
  panelError.value = ''
  panelOpenedFor = ''
}

function resetAll() {
  clearFeedbackDraft()
  dismissPanel()
  units.value = 1
  unitsInput.value = '1'
  submitting.value = false
  closeFields()
}

watch(
  identityKey,
  (next, prev) => {
    if (secondAppearance.value && prev !== undefined && next !== prev) resetAll()
  },
  { flush: 'sync' },
)

watch(
  () => [secondAppearance.value, canEditFeedback.value],
  ([second, ok]) => {
    if (second && !ok) {
      clearFeedbackDraft()
      closeFields()
    }
  },
  { flush: 'sync' },
)

watch(
  panelGuard,
  () => {
    if (secondAppearance.value && panel.value && panelOpenedFor !== panelGuard.value) {
      dismissPanel()
    }
  },
  { flush: 'sync' },
)

onHide(() => {
  if (!secondAppearance.value) return
  // 正常选图切换前后台时保留合法反馈草稿与在途选图，仅收起弹层并清掉临时提示。
  dismissPanel()
  message.value = ''
})

onUnload(() => {
  if (secondAppearance.value) resetAll()
})

function openReveal() {
  if (!secondAppearance.value) return reveal()
  tick()
  if (!canViewAuth.value || panel.value || submitting.value) return
  reveal()
}

function editFeedback(event) {
  if (!canEditFeedback.value) return
  text.value = String(event?.detail?.value ?? event?.target?.value ?? '')
  formError.value = ''
}

async function photo() {
  if (!secondAppearance.value) {
    const path = await selectPhoto()
    if (path && r.value?.stage === 'active') images.value.push(path)
    return
  }
  if (picking.value || submitting.value) return
  tick()
  if (!canEditFeedback.value) return
  if (images.value.length >= MAX_PHOTOS) return toast('最多添加 ' + MAX_PHOTOS + ' 张反馈照片')
  const seq = ++photoSeq
  const snap = identityKey.value
  picking.value = true
  formError.value = ''
  try {
    const path = await selectPhoto()
    if (
      path &&
      seq === photoSeq &&
      shown.value &&
      identityKey.value === snap &&
      canEditFeedback.value &&
      images.value.length < MAX_PHOTOS
    ) {
      images.value.push(path)
    }
  } finally {
    if (seq === photoSeq) picking.value = false
  }
}

function removePhoto(idx) {
  if (!canEditFeedback.value) return
  if (idx >= 0 && idx < images.value.length) {
    images.value.splice(idx, 1)
    formError.value = ''
  }
}

function previewPhoto(idx) {
  if (!canEditFeedback.value || !images.value[idx]) return
  uni.previewImage({ current: images.value[idx], urls: images.value })
}

function selectUnits(n) {
  units.value = n
  unitsInput.value = String(n)
  panelError.value = ''
}

function editUnits(event) {
  const raw = String(event?.detail?.value ?? event?.target?.value ?? '')
  unitsInput.value = raw
  units.value = Number(raw)
  panelError.value = ''
}

function selectReason(val) {
  reason.value = val
  panelError.value = ''
}

function editReason(event) {
  reason.value = String(event?.detail?.value ?? event?.target?.value ?? '')
  panelError.value = ''
}

function ask(title) {
  if (!secondAppearance.value) {
    panel.value = title
    reason.value = ''
    return
  }
  if (submitting.value) return
  tick()
  if (title === '申请加时') {
    if (!canApplyExtra.value) return
    const first = quickUnitOptions.value[0]
    units.value = first
    unitsInput.value = String(first)
  } else if (title === '同意加时') {
    if (!canRespondExtra.value) return
  } else if (title === '放弃加时') {
    if (!canAbandonExtra.value) return
  } else if (title === '申请交接') {
    if (!canHandover.value) return
  } else if (title === '中断') {
    if (!canInterrupt.value) return
  } else if (title === '完成') {
    if (picking.value) return toast('请等待照片选择结果')
    if (!canComplete.value) {
      if (completeBlockReason.value) toast(completeBlockReason.value)
      return
    }
    if (r.value.required && !text.value.trim() && !images.value.length) {
      formError.value = '本项目须先填写文字反馈或添加至少 1 张反馈照片'
      toast(formError.value)
      return
    }
  } else {
    return
  }
  closeFields()
  reason.value = ''
  panelError.value = ''
  panelOpenedFor = panelGuard.value
  panel.value = title
}

function confirm() {
  if (!secondAppearance.value) {
    const name = panel.value
    if (
      !act(name, {
        units: Number(units.value),
        text: text.value,
        images: [...images.value],
        reason: reason.value,
        confirmed: true,
      })
    )
      return
    panel.value = ''
    if (['完成', '中断'].includes(name)) {
      text.value = ''
      images.value = []
      closeFields()
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    } else toast(name === '申请交接' ? '已提交客服，等待协调' : '加时进度已更新')
    return
  }
  if (submitting.value || !panel.value) return
  const name = panel.value
  tick()
  if (!panelOpenedFor || panelOpenedFor !== panelGuard.value) {
    dismissPanel()
    toast('安排已变化，请重新核对')
    return
  }
  if (name === '申请加时') {
    if (!canApplyExtra.value) return dismissPanel()
    if (!extraPreview.value.valid) {
      panelError.value = '请输入大于 0 的整数份数'
      return
    }
  } else if (name === '同意加时') {
    if (!canRespondExtra.value) return dismissPanel()
  } else if (name === '放弃加时') {
    if (!canAbandonExtra.value) return dismissPanel()
  } else if (name === '申请交接') {
    if (!canHandover.value) return dismissPanel()
    if (!reason.value.trim()) {
      panelError.value = '请填写交接原因及现场情况'
      return
    }
  } else if (name === '中断') {
    if (!canInterrupt.value) return dismissPanel()
    if (!reason.value.trim()) {
      panelError.value = '请填写中断原因及实际情况'
      return
    }
  } else if (name === '完成') {
    if (!canComplete.value) return dismissPanel()
    if (r.value.required && !text.value.trim() && !images.value.length) {
      dismissPanel()
      formError.value = '本项目须先填写文字反馈或添加至少 1 张反馈照片'
      return
    }
  } else {
    return dismissPanel()
  }

  submitting.value = true
  try {
    const ok = act(name, {
      units: parsedUnits.value,
      text: text.value,
      images: [...images.value],
      reason: reason.value.trim(),
      confirmed: true,
    })
    if (!ok) {
      if (panel.value === name) {
        panelError.value = message.value
        message.value = ''
      }
      return
    }
    dismissPanel()
    if (['完成', '中断'].includes(name)) {
      clearFeedbackDraft()
      closeFields()
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
      toast(name === '中断' ? '已上报中断，等待客服核实' : '已提交完成，等待下单人确认')
    } else if (name === '申请交接') {
      toast('交接申请已提交，原安排保留')
    } else if (name === '申请加时') {
      toast('已发起加时，等待下单人确认')
    } else if (name === '同意加时') {
      toast('已同意加时，等待下单人补款')
    } else if (name === '放弃加时') {
      toast('已放弃本次加时')
    }
  } finally {
    submitting.value = false
  }
}

function goIncome() {
  go('staff/income')
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveService from './components/live_service.vue'
import { useLiveStaffService } from './live-service.js'
const {
  quickMinutes,
  interruptReasons,
  ready,
  loading,
  busy,
  error,
  invalidQuery,
  terminalError,
  ineligibleState,
  submittedOutcome,
  isAuthDenied,
  canRetry,
  appointment,
  overtime,
  overtimeUnavailable,
  resting,
  elapsedText,
  activeSegment,
  activeSegmentElapsedText,
  hasActiveSegment,
  hasScheduledSegment,
  nextEnterableSegmentNo,
  isPastExpectedEnd,
  isEarlyComplete,
  overtimePhase,
  minutesInput,
  preview,
  overtimeFormError,
  feedbackText,
  feedbackPhoto,
  feedbackError,
  pickingPhoto,
  photoSupported,
  canChoosePhoto,
  canEditFeedback,
  canComposeOvertime,
  canProposeOvertime,
  canAgreeOvertime,
  canDeclineOvertime,
  canControlSegment,
  completeBlockReason,
  canComplete,
  canInterrupt,
  notice,
  noticeTone,
  needsVerification,
  verificationMessage,
  pendingConfirm,
  interruptReason,
  panelError,
  previewing,
  submitting,
  reloading,
  setQuickMinutes,
  editMinutes,
  requestOvertimePreview,
  openProposeOvertime,
  openAgreeOvertime,
  openDeclineOvertime,
  openSegmentAction,
  openInterrupt,
  openComplete,
  pickInterruptReason,
  editInterruptReason,
  cancelConfirm,
  confirmPendingAction,
  editFeedbackText,
  chooseFeedbackPhoto,
  removeFeedbackPhoto,
  previewFeedbackPhoto,
  acknowledgeVerification,
  reload,
  goBack,
} = useLiveStaffService()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel || fields.length ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-work" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="headerTitle" />
    </view>

    <!-- 外观 B -->
    <template v-if="secondAppearance">
      <template v-if="r && (isActiveStarted || isHistory || isPreStart)">
        <ServiceSecond
          :order="r"
          :time="time"
          :elapsed="elapsed"
          :text="text"
          :images="images"
          :max-photos="MAX_PHOTOS"
          :picking="picking"
          :form-error="formError"
          :message="message"
          :can-edit-feedback="canEditFeedback"
          :can-view-auth="canViewAuth"
          :can-apply-extra="canApplyExtra"
          :can-respond-extra="canRespondExtra"
          :can-abandon-extra="canAbandonExtra"
          :can-handover="canHandover"
          :can-interrupt="canInterrupt"
          :complete-block-reason="completeBlockReason"
          @reveal="openReveal"
          @ask-extra="ask('申请加时')"
          @approve-extra="ask('同意加时')"
          @abandon-extra="ask('放弃加时')"
          @input-text="editFeedback"
          @pick-photo="photo"
          @remove-photo="removePhoto"
          @preview-photo="previewPhoto"
          @ask-handover="ask('申请交接')"
          @ask-interrupt="ask('中断')"
          @open-income="goIncome"
        >
          <template #lab>
            <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
          </template>
        </ServiceSecond>

        <!-- B 固定底栏：每个状态突出一个主操作 -->
        <view class="bc-bar b-bar">
          <template v-if="isActiveStarted && r.restricted">
            <view
              class="bc-line b-bar-handover"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="ask(r.handover ? '中断' : '申请交接')"
            >{{ r.handover ? '报告中断' : '申请交接' }}</view>
            <view class="bc-grow">
              <custom-consultation><view class="bc-primary">联系客服</view></custom-consultation>
            </view>
          </template>
          <template v-else-if="isActiveStarted && r.handover">
            <view
              class="bc-line b-bar-interrupt"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="ask('中断')"
            >报告中断</view>
            <view class="bc-grow">
              <custom-consultation><view class="bc-primary">联系客服</view></custom-consultation>
            </view>
          </template>
          <template v-else-if="isActiveStarted && canRespondExtra">
            <view class="b-bar-consult">
              <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
            </view>
            <view
              class="bc-primary bc-grow b-bar-approve"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="ask('同意加时')"
            >处理加时申请</view>
          </template>
          <template v-else-if="isActiveStarted">
            <view class="b-bar-consult">
              <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
            </view>
            <view
              class="bc-primary bc-grow b-complete"
              :class="{ 'bc-muted': !canComplete || submitting || picking }"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="ask('完成')"
            >提交完成</view>
          </template>
          <template v-else-if="isHistory">
            <view class="b-bar-consult">
              <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
            </view>
            <view
              class="bc-primary bc-grow b-bar-back"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="back"
            >返回</view>
          </template>
          <template v-else>
            <view
              class="bc-line b-bar-back"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="back"
            >返回</view>
            <view
              v-if="!r.restricted && !r.missing?.length"
              class="bc-primary bc-grow b-go-arrival"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="open('arrival', true)"
            >去签到与验证</view>
            <view v-else class="bc-grow">
              <custom-consultation><view class="bc-primary">联系客服</view></custom-consultation>
            </view>
          </template>
        </view>

        <order-fields
          :second="true"
          :fields="fields"
          :urgent="r.urgent"
          @close="closeFields"
          @urgent="reveal(true)"
        />

        <custom-panel v-if="panel" second :title="panelTitle" @close="dismissPanel">
          <template v-if="panel === '申请加时' || panel === '同意加时'">
            <template v-if="panel === '申请加时'">
              <view class="panel-chips">
                <view
                  v-for="n in quickUnitOptions"
                  :key="n"
                  class="panel-chip"
                  :class="{ on: parsedUnits === n }"
                  hover-class="b-chip-press"
                  :hover-start-time="0"
                  :hover-stay-time="80"
                  aria-role="button"
                  @tap="selectUnits(n)"
                >{{ n * r.unit }} 分钟</view>
              </view>
              <view class="panel-input-row">
                <text class="panel-input-label">加时份数（每份 {{ r.unit }} 分钟）</text>
                <input
                  class="panel-units-input"
                  type="number"
                  confirm-type="done"
                  :value="unitsInput"
                  :cursor-spacing="100"
                  aria-label="加时份数"
                  @input="editUnits"
                />
              </view>
            </template>
            <view class="panel-facts">
              <view class="panel-fact-row">
                <text class="panel-fact-key">延长时长</text>
                <text class="panel-fact-val">{{ extraPreview.valid ? extraPreview.minutes + ' 分钟' : '—' }}</text>
              </view>
              <view class="panel-fact-row">
                <text class="panel-fact-key">独立补款</text>
                <text class="panel-money">{{ extraPreview.valid ? staffMoney(extraPreview.amount) : '—' }}</text>
              </view>
              <view class="panel-fact-row">
                <text class="panel-fact-key">核实补款后预计结束</text>
                <text class="panel-fact-val">{{ extraPreview.valid ? localTime(extraPreview.projectedEnd) : '—' }}</text>
              </view>
            </view>
            <view class="panel-explain">
              {{
                panel === '申请加时'
                  ? '提交后须下单人确认并完成独立补款；不使用会员优惠、积分或次卡，核实成功前原结束时间不变。'
                  : '同意后将由下单人完成独立补款；不使用会员优惠、积分或次卡，核实成功前原结束时间不变。'
              }}
            </view>
          </template>

          <template v-else-if="panel === '放弃加时'">
            <view class="panel-facts">
              <view class="panel-fact-row">
                <text class="panel-fact-key">延长时长</text>
                <text class="panel-fact-val">{{ extraPreview.minutes }} 分钟</text>
              </view>
              <view class="panel-fact-row">
                <text class="panel-fact-key">独立补款</text>
                <text class="panel-money">{{ staffMoney(extraPreview.amount) }}</text>
              </view>
            </view>
            <view class="panel-explain">放弃后将取消本次加时申请，原结束时间不变。</view>
          </template>

          <template v-else-if="panel === '完成'">
            <view v-if="isEarlyComplete" class="panel-explain warn">
              尚未到预计结束时间（{{ localTime(r.end).slice(5) }}）。请确认约定事项已完成且下单人同意无需继续；固定时长按约提前结束不退差价，未履行的加时段将交客服核实。
            </view>
            <view class="panel-facts">
              <view class="panel-fact-row">
                <text class="panel-fact-key">反馈内容</text>
                <text class="panel-fact-val">{{ feedbackSummary }}</text>
              </view>
            </view>
            <view class="panel-explain">
              提交后将立即停止计时并收回本单授权资料，转由下单人确认完成；正式完单与佣金结算将在确认或到期后处理。
            </view>
          </template>

          <template v-else>
            <view class="panel-explain" :class="{ danger: panel === '中断' }">
              {{
                panel === '中断'
                  ? '将立即停止计时并收回授权资料，暂停自动完成与相关结算，转由客服核实实际履约时段。'
                  : '客服核实并确认交接生效前，仍保留原安排并由你负责本单。'
              }}
            </view>
            <view class="panel-chips">
              <view
                v-for="item in panel === '中断' ? INTERRUPT_REASONS : handoverReasons"
                :key="item"
                class="panel-chip"
                :class="{ on: reason === item }"
                hover-class="b-chip-press"
                :hover-start-time="0"
                :hover-stay-time="80"
                aria-role="button"
                @tap="selectReason(item)"
              >{{ item }}</view>
            </view>
            <textarea
              class="panel-reason"
              :value="reason"
              :fixed="true"
              maxlength="200"
              :cursor-spacing="110"
              placeholder="请填写原因及现场实际情况"
              placeholder-style="color:#726f6b"
              @input="editReason"
            />
          </template>

          <view v-if="panelError" class="panel-error" role="alert">{{ panelError }}</view>

          <view class="panel-actions">
            <view
              class="bc-line panel-cancel"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="dismissPanel"
            >取消</view>
            <view
              class="bc-primary bc-grow b-panel-confirm"
              :class="{ danger: panel === '中断', 'bc-muted': submitting }"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="confirm"
            >{{ panelConfirmLabel }}</view>
          </view>
        </custom-panel>
      </template>

      <view v-else class="unavailable">
        <image src="/static/care/order-blank.svg" aria-hidden="true" />
        <view class="unavailable-title">暂无查看权限</view>
        <view class="unavailable-desc">原安排已变更、已解除或当前身份无权查看，本单敏感资料已隐藏。</view>
        <view
          class="unavailable-back"
          aria-role="button"
          hover-class="bc-press"
          @tap="back"
        >返回 ›</view>
      </view>
    </template>

    <!-- 原外观 A/C 分支逐字保留 -->
    <template v-else>
      <template v-if="r && r.stage === 'active' && r.started">
        <view class="bc-hero">
          <view class="bc-between"
            ><view class="bc-head">{{ r.name }}</view
            ><view class="bc-tag">{{ r.restricted ? '等待交接' : '服务中' }}</view></view
          >
          <view class="elapsed">{{ timerLabel(time - r.started, true) }}</view>
          <view class="bc-sub"
            >实际开始 {{ localTime(r.started) }}<view>预计结束 {{ localTime(r.end) }}</view></view
          >
        </view>
        <view class="bc-alert bc-spaced" v-if="message || r.restricted">{{ message || r.restricted }}</view>
        <view class="bc-card">
          <view v-if="!r.restricted" class="bc-row reveal" @tap="reveal()"
            >本单授权资料<text class="status">按需查看 ›</text></view
          >
          <view class="bc-row" v-if="r.rate"
            >加时与补款<text class="bc-link"
              >{{ r.rate }} 元 / {{ r.unit === 60 ? '小时' : r.unit + ' 分钟' }}</text
            ></view
          >
          <view class="bc-note" v-else>本项目不支持付费加时。</view>
          <view v-for="x in r.segments" :key="x.no" class="bc-row"
            ><view
              >加时 {{ x.minutes }} 分钟 · {{ staffMoney(x.amount) }}<view class="bc-note">{{ x.no }}</view></view
            >{{ x.status }}</view
          >
          <view v-if="r.rate" class="bc-note">实际履行的加时按补款金额 × {{ r.extraPercent }}% 单独计佣</view>
          <template v-if="r.extra">
            <view class="bc-alert"
              >{{ r.extra.by }}发起 · 加时 {{ r.extra.minutes }} 分钟 · {{ staffMoney(r.extra.amount) }}
              <view>{{ r.extra.status }}，到账复核前原结束时间不变。</view></view
            >
            <view class="bc-between" v-if="r.extra.status === '待双方确认'">
              <view class="bc-line" @tap="act('放弃加时')">放弃加时</view>
              <view v-if="r.extra.by === '下单人'" class="bc-primary approve" @tap="ask('同意加时')"
                >同意加时</view
              >
              <text v-else class="bc-small">待下单人确认</text>
            </view>
          </template>
          <view v-else-if="r.rate && !r.restricted" class="bc-line extra" @tap="ask('申请加时')">申请加时</view>
        </view>
        <view class="bc-card">
          <view class="bc-title">服务反馈 · {{ r.required ? '必填' : '选填' }}</view>
          <textarea
            v-model="text"
            class="feedback"
            placeholder="记录完成事项、交接结果及注意事项"
            :cursor-spacing="128"
          />
          <view class="bc-options">
            <image
              v-for="(src, i) in images"
              :key="src"
              class="preview"
              :src="src"
              mode="aspectFill"
              @tap="images.splice(i, 1)"
            />
          </view>
          <view class="bc-line photo" @tap="photo">添加反馈照片</view>
          <view class="bc-note">请避开病历、证件和无关人员。点击已选照片移除，签到照片不会用于反馈。</view>
        </view>
        <view class="bc-card">
          <view v-if="r.handover" class="bc-alert">{{ r.handover }} · 等待客服核实各方实际服务时段</view>
          <view v-else class="bc-row handover" @tap="ask('申请交接')">申请交接<text>›</text></view>
          <view class="bc-row bc-bad interrupt" @tap="ask('中断')">服务已中断，报告客服<text>›</text></view>
        </view>
        <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
        <view class="bc-bar">
          <view
            ><custom-consultation><view class="bc-line">联系客服</view></custom-consultation></view
          >
          <view class="bc-primary bc-grow complete" @tap="ask('完成')">提交完成</view>
        </view>
        <order-fields :fields="fields" :urgent="r.urgent" @close="closeFields" @urgent="reveal(true)" />
        <custom-panel v-if="panel" :title="panel === '完成' ? '确认提交完成' : panel" @close="panel = ''">
          <template v-if="panel === '申请加时' || panel === '同意加时'">
            <view class="bc-options" v-if="!r.extra">
              <view
                v-for="n in [1, 2, 3]"
                :key="n"
                class="bc-chip"
                :class="{ 'bc-on': n === units }"
                @tap="units = n"
                >{{ n * r.unit }} 分钟</view
              >
            </view>
            <view v-if="!r.extra" class="bc-row"
              >加时份数<input
                type="number"
                v-model.number="units"
                placeholder="填写计费单位数"
                :cursor-spacing="100"
            /></view>
            <view class="bc-note"
              >每份 {{ r.unit }} 分钟，延长 {{ r.extra ? r.extra.minutes : (units || 0) * r.unit }} 分钟</view
            >
            <view class="bc-row"
              >独立补款<text class="bc-money"
                >{{
                  r.extra ? staffMoney(r.extra.amount) : staffMoney((Number(units) || 0) * Math.round(r.rate * 100))
                }}</text
              ></view
            >
            <view class="bc-row"
              >补款后预计结束<text>{{
                localTime(r.end + (r.extra ? r.extra.minutes : (Number(units) || 0) * r.unit) * minute)
              }}</text></view
            >
            <view class="bc-note">双方同意后由下单人补款，不使用会员优惠或权益。</view>
          </template>
          <template v-else-if="panel === '完成'">
            <view v-if="time < r.end" class="bc-alert"
              >尚未到预计结束时间，请确认约定事项已完成，用户同意无需继续。未履行的加时段将交客服核实。</view
            >
            <view class="bc-note">本次服务将停止计时并收回授权资料，等待下单人确认完成。</view>
          </template>
          <template v-else>
            <view class="bc-note">{{
              panel === '中断' ? '停止计时，暂停自动完成与相关结算，转客服核实。' : '交接生效前，原安排保留。'
            }}</view>
            <textarea
              class="reason"
              v-model="reason"
              placeholder="请填写原因及实际情况"
              :cursor-spacing="110"
            />
          </template>
          <view class="bc-primary confirm" @tap="confirm">{{
            panel === '完成' && time < r.end ? '用户已同意，确认结束' : '确认' + panel
          }}</view>
        </custom-panel>
      </template>
      <view class="bc-card" v-else>
        <view class="bc-title">{{ r ? r.title : '暂无查看权限' }}</view>
        <view class="bc-note">{{
          r && r.early ? '服务中断，已暂停自动完成，等待客服核实。' : '本单联系人、地址和证件资料已隐藏。'
        }}</view>
        <view class="bc-line" @tap="back">返回</view>
        <custom-staff-lab class="dev-staff" v-if="r" :no="r.no" @updated="tick" />
      </view>
    </template>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="pendingConfirm ? 'overflow:hidden' : ''" />
  <LiveService
    class="live-service-content"
    :second="!!secondAppearance"
    :third="!!thirdAppearance"
    :ready="ready"
    :loading="loading"
    :busy="busy"
    :error="error"
    :invalid-query="invalidQuery"
    :terminal-error="terminalError"
    :ineligible-state="ineligibleState"
    :submitted-outcome="submittedOutcome"
    :is-auth-denied="isAuthDenied"
    :can-retry="canRetry"
    :appointment="appointment"
    :overtime="overtime"
    :overtime-unavailable="overtimeUnavailable"
    :resting="resting"
    :elapsed-text="elapsedText"
    :active-segment="activeSegment"
    :active-segment-elapsed-text="activeSegmentElapsedText"
    :next-enterable-segment-no="nextEnterableSegmentNo"
    :is-past-expected-end="isPastExpectedEnd"
    :overtime-phase="overtimePhase"
    :quick-minutes="quickMinutes"
    :interrupt-reasons="interruptReasons"
    :minutes-input="minutesInput"
    :preview="preview"
    :overtime-form-error="overtimeFormError"
    :feedback-text="feedbackText"
    :feedback-photo="feedbackPhoto"
    :feedback-error="feedbackError"
    :picking-photo="pickingPhoto"
    :photo-supported="photoSupported"
    :can-choose-photo="canChoosePhoto"
    :can-edit-feedback="canEditFeedback"
    :can-compose-overtime="canComposeOvertime"
    :can-propose-overtime="canProposeOvertime"
    :can-agree-overtime="canAgreeOvertime"
    :can-decline-overtime="canDeclineOvertime"
    :can-control-segment="canControlSegment"
    :complete-block-reason="completeBlockReason"
    :can-complete="canComplete"
    :can-interrupt="canInterrupt"
    :notice="notice"
    :notice-tone="noticeTone"
    :needs-verification="needsVerification"
    :verification-message="verificationMessage"
    :pending-confirm="pendingConfirm"
    :interrupt-reason="interruptReason"
    :panel-error="panelError"
    :previewing="previewing"
    :submitting="submitting"
    @reload="reload"
    @back="goBack"
    @quick-minutes="setQuickMinutes"
    @input-minutes="editMinutes"
    @preview-overtime="requestOvertimePreview"
    @open-propose="openProposeOvertime"
    @open-agree="openAgreeOvertime"
    @open-decline="openDeclineOvertime"
    @segment-action="openSegmentAction"
    @open-interrupt="openInterrupt"
    @open-complete="openComplete"
    @pick-interrupt-reason="pickInterruptReason"
    @input-interrupt-reason="editInterruptReason"
    @cancel-confirm="cancelConfirm"
    @confirm-action="confirmPendingAction"
    @input-feedback="editFeedbackText"
    @choose-photo="chooseFeedbackPhoto"
    @remove-photo="removeFeedbackPhoto"
    @preview-photo="previewFeedbackPhoto"
    @acknowledge-verification="acknowledgeVerification"
  />
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.care-work .preview { display:block; width:86px; height:86px; margin:10px 0; border-radius:10px; }
.elapsed {
  font-weight: 600;
  font-size: 36px;
  line-height: 1.5;
  margin: 10px 0;
}

.care-second.bc { padding-bottom: 0; }
.care-second .b-bar {
  flex-wrap: nowrap;
  gap: 20rpx;
  padding: 18rpx 24rpx calc(18rpx + env(safe-area-inset-bottom, 0px));
  box-shadow: none;
  border-top: 1px solid var(--care-border);
}
.care-second .b-bar .bc-primary,
.care-second .b-bar .bc-line {
  min-height: 46px;
  padding: 0 28rpx;
  border-radius: 10rpx;
  font-size: max(15px, 30rpx);
  white-space: nowrap;
  user-select: none;
}
.care-second .b-bar .bc-line {
  flex: none;
  border-color: #e6ded6;
  color: var(--care-text);
}
.care-second .b-bar-consult {
  flex: none;
}
.care-second .b-cta-press {
  opacity: 0.9;
  transform: scale(0.985);
}
.care-second .b-line-press {
  background: #f7f4f0;
  transform: scale(0.985);
}
.care-second .b-chip-press {
  opacity: 0.8;
}
.panel-chips {
  display: flex;
  flex-wrap: wrap;
  gap: 12rpx;
  margin-bottom: 18rpx;
}
.panel-chip {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 40px;
  padding: 0 22rpx;
  border: 1px solid #e6ded6;
  border-radius: 9rpx;
  background: #ffffff;
  color: var(--care-text);
  font-size: max(13px, 26rpx);
  user-select: none;
}
.panel-chip.on {
  border-color: var(--care-brand);
  background: var(--care-tint);
  color: var(--care-link);
  font-weight: 600;
}
.panel-input-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 48px;
  padding: 8rpx 0 14rpx;
}
.panel-input-label {
  font-size: max(14px, 27rpx);
  color: var(--care-text);
  flex: 1;
  min-width: 0;
}
.panel-units-input {
  width: 96px;
  height: 44px;
  padding: 0 16rpx;
  box-sizing: border-box;
  border: 1px solid #e6ded6;
  border-radius: 9rpx;
  background: #faf8f6;
  color: var(--care-text);
  font-size: 16px;
  font-weight: 600;
  text-align: center;
  font-variant-numeric: tabular-nums;
}
.panel-facts {
  margin-bottom: 18rpx;
  padding: 8rpx 20rpx;
  border-radius: 10rpx;
  background: #faf8f6;
}
.panel-fact-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 42px;
  padding: 6rpx 0;
  border-bottom: 1px solid #efe9e3;
}
.panel-fact-row:last-child {
  border-bottom: 0;
}
.panel-fact-key {
  font-size: max(13px, 26rpx);
  color: var(--care-muted);
  flex: none;
}
.panel-fact-val {
  font-size: max(14px, 27rpx);
  font-weight: 500;
  color: var(--care-text);
  text-align: right;
  font-variant-numeric: tabular-nums;
}
.panel-money {
  font-size: max(18px, 36rpx);
  font-weight: 700;
  color: var(--care-price);
  font-variant-numeric: tabular-nums;
}
.panel-explain {
  padding: 20rpx 24rpx;
  border: 1px solid #f2c496;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 26rpx);
  line-height: 1.6;
}
.panel-explain.warn {
  margin-bottom: 18rpx;
  border-color: #f0cba4;
  background: #fff4e5;
  color: #94430f;
}
.panel-explain.danger {
  margin-bottom: 18rpx;
  border-color: #f1beb3;
  background: #fff5f3;
  color: #c33219;
}
.panel-reason {
  width: 100%;
  height: 100px;
  margin-top: 4rpx;
  padding: 20rpx 22rpx;
  box-sizing: border-box;
  border: 1px solid #e6ded6;
  border-radius: 10rpx;
  background: #faf8f6;
  color: var(--care-text);
  font-size: 16px;
  line-height: 1.55;
  caret-color: var(--care-action);
}
.panel-error {
  margin-top: 14rpx;
  padding: 12rpx 18rpx;
  border: 1px solid #f1beb3;
  border-radius: 10rpx;
  background: #fff5f3;
  color: #c33219;
  font-size: max(13px, 25rpx);
  line-height: 1.5;
}
.panel-actions {
  display: flex;
  align-items: center;
  gap: 20rpx;
  margin-top: 28rpx;
}
.panel-actions .bc-line,
.panel-actions .bc-primary {
  min-height: 46px;
  border-radius: 10rpx;
  font-size: max(15px, 30rpx);
  user-select: none;
}
.panel-actions .bc-primary.danger {
  background: #c33219;
}
.panel-cancel {
  flex: none;
  padding: 0 32rpx;
  border-color: #e6ded6;
  color: var(--care-text);
}
.unavailable {
  padding: 64rpx 36rpx;
  text-align: center;
  color: var(--care-muted);
  font-size: max(13px, 26rpx);
  line-height: 1.6;
}
.unavailable image {
  width: 176rpx;
  height: 184rpx;
  margin-bottom: 24rpx;
}
.unavailable-title {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: var(--care-text);
  margin-bottom: 10rpx;
}
.unavailable-desc {
  max-width: 500rpx;
  margin: 0 auto 24rpx;
}
.unavailable-back {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  padding: 0 32rpx;
  color: var(--care-link);
  font-size: 15px;
  font-weight: 500;
  user-select: none;
}
@media (prefers-reduced-motion: reduce) {
  .care-second .b-cta-press,
  .care-second .b-line-press {
    transform: none;
  }
}
.care-third .elapsed { font-size:clamp(30px,9vw,40px); line-height:1.25; margin:30rpx 0 20rpx; }
.care-third .bc-hero .bc-sub { border-top:1px solid #ffffff38; padding-top:16rpx; }
.care-third .extra, .care-third .photo { color:var(--care-link); border:0; background:var(--care-tint); }
.care-third .handover, .care-third .interrupt { min-height:52px; }
/* #endif */
</style>
