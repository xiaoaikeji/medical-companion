<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import { onHide, onUnload } from '@dcloudio/uni-app'
import { useStaffOrder } from '@/store/staff.js'
import { localTime } from '@/utils/format.js'
import { selectPhoto } from '@/utils/native.js'
import { back, toast } from '@/store/local.js'
import ArrivalSecond from './components/arrival_second.vue'

const CONTACT_RESULTS = ['未接听', '关机或无法接通', '已联系上']
const { row: r, shown, act, time, open, message, tick } = useStaffOrder()

const locating = ref(false),
  capturing = ref(false),
  submitting = ref(false),
  point = ref(null),
  photo = ref(''),
  note = ref(''),
  reason = ref(''),
  failed = ref(false),
  exception = ref(false),
  code = ref(''),
  codeError = ref(''),
  formError = ref(''),
  helpPanel = ref('')

let locateSeq = 0,
  cameraSeq = 0,
  panelOpenedFor = ''

const pending = computed(() => r.value?.checkin === '客服核实中')
const isCancelReview = computed(() => /取消待核实/.test(r.value?.warning || ''))
const missingList = computed(() =>
  [!point.value ? '定位' : '', !photo.value ? '现场照片' : ''].filter(Boolean),
)
const missing = computed(() => missingList.value.join('、'))

const headerTitle = computed(() => {
  if (!secondAppearance.value) return r.value && r.value.arrived ? '验证开始' : '到场签到'
  if (!r.value || r.value.stage !== 'active') return '到场签到'
  if (r.value.started) return r.value.restricted ? '服务受限' : '服务已开始'
  if (r.value.arrived) return '验证开始'
  if (pending.value) return '签到核实进度'
  return '到场签到'
})

const canCheckin = computed(
  () =>
    !!r.value &&
    r.value.stage === 'active' &&
    !r.value.arrived &&
    !pending.value &&
    !r.value.restricted &&
    !isCancelReview.value &&
    !r.value.missing?.length &&
    r.value.status === '待服务',
)

const canVerify = computed(
  () =>
    !!r.value &&
    r.value.stage === 'active' &&
    !!r.value.arrived &&
    !r.value.started &&
    !r.value.help &&
    !r.value.restricted &&
    !isCancelReview.value &&
    !r.value.missing?.length &&
    r.value.status === '待服务',
)

const contactDisabled = computed(
  () =>
    !r.value ||
    r.value.stage !== 'active' ||
    !r.value.arrived ||
    !!r.value.started ||
    !!r.value.restricted ||
    isCancelReview.value ||
    !!r.value.help,
)

const helpDisabled = computed(() => contactDisabled.value)

const lastContact = computed(() => {
  const list = r.value?.contacts || []
  return list.length ? list[list.length - 1] : ''
})

const absentReason = computed(() => {
  const order = r.value
  if (!order || order.stage !== 'active' || !order.arrived || order.started) return ''
  if (order.help) return '已提交客服处理，请等待核实结果'
  if (order.restricted || isCancelReview.value) return '当前安排受限或取消待核实，暂不可上报'
  if (!order.contacts?.length) return '请先登记至少一次联系结果'
  if (lastContact.value.endsWith('已联系上')) return '最近一次已联系上，请直接核对验证码'
  if (!order.reportAt || time.value < order.reportAt) {
    return '未到最早可上报时间（' + localTime(order.reportAt) + '）'
  }
  return ''
})

const canReportAbsent = computed(
  () => !contactDisabled.value && !absentReason.value && !!r.value?.reportAt && time.value >= r.value.reportAt,
)

const helpTitle = computed(() =>
  helpPanel.value === '联系不上用户' ? '上报联系不上用户' : helpPanel.value || '异常上报',
)

const helpExplain = computed(() => {
  if (helpPanel.value === '无法取得验证码') {
    return '适用于老人无手机或下单人无法给码。提交后由客服核实身份与到场情况，期间暂停验码，不得跳过验证。'
  }
  if (helpPanel.value === '缺少材料') {
    const names = r.value?.missing?.join('、')
    return (
      (names ? '当前待补：' + names + '。' : '') +
      '提交后由平台协调下单人补齐授权，材料未齐暂不可开始。'
    )
  }
  return (
    '已到最早上报时间（' +
    localTime(r.value?.reportAt) +
    '）并留有未接通记录。提交后由客服核实，期间不计时、不核销。'
  )
})

const identityKey = computed(() =>
  r.value && r.value.stage === 'active' ? r.value.no + '|' + r.value.version : '',
)

const panelGuard = computed(() => {
  const order = r.value
  if (!order || order.stage !== 'active') return ''
  return [
    order.no,
    order.version,
    order.stage,
    order.status,
    !!order.arrived,
    !!order.started,
    order.help || '',
    order.restricted || '',
    isCancelReview.value,
    order.contacts?.length || 0,
    lastContact.value,
  ].join('|')
})

function clearCheckinDraft() {
  locateSeq++
  cameraSeq++
  locating.value = false
  capturing.value = false
  point.value = null
  photo.value = ''
  note.value = ''
  reason.value = ''
  failed.value = false
  exception.value = false
  formError.value = ''
}

function dismissHelp() {
  helpPanel.value = ''
  panelOpenedFor = ''
}

function clearCode() {
  code.value = ''
  codeError.value = ''
}

function resetAll() {
  clearCheckinDraft()
  clearCode()
  dismissHelp()
  submitting.value = false
}

watch(
  identityKey,
  (next, prev) => {
    if (prev !== undefined && next !== prev) resetAll()
  },
  { flush: 'sync' },
)

watch(
  () => [!!r.value?.arrived, !!r.value?.started, r.value?.checkin || ''],
  ([arrived, started, checkin], [prevArrived, prevStarted, prevCheckin]) => {
    if (arrived !== prevArrived || (checkin === '客服核实中' && prevCheckin !== '客服核实中')) {
      clearCheckinDraft()
    }
    if (started && !prevStarted) {
      clearCode()
      dismissHelp()
    }
  },
  { flush: 'sync' },
)

watch(
  panelGuard,
  () => {
    if (secondAppearance.value && helpPanel.value && panelOpenedFor !== panelGuard.value) {
      dismissHelp()
    }
  },
  { flush: 'sync' },
)

watch(
  () => [secondAppearance.value, canVerify.value],
  ([second, ok]) => {
    if (second && !ok) clearCode()
  },
  { flush: 'sync' },
)

watch(
  () => [secondAppearance.value, canCheckin.value],
  ([second, ok]) => {
    if (second && !ok) clearCheckinDraft()
  },
  { flush: 'sync' },
)

onHide(() => {
  if (!secondAppearance.value) return
  // 原生定位/拍照会触发 onHide -> onShow，仅清理敏感验证码与弹层，不打断同单在途凭证采集。
  clearCode()
  dismissHelp()
  message.value = ''
})

onUnload(() => {
  resetAll()
})

async function locate() {
  if (locating.value) return
  if (secondAppearance.value) {
    tick()
    if (!canCheckin.value) return
  }
  const seq = ++locateSeq
  const snap = identityKey.value
  locating.value = true
  point.value = null
  failed.value = false
  formError.value = ''
  try {
    const res = await uni.getLocation({ type: 'gcj02' })
    const { latitude, longitude } = res || {}
    if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) throw new Error('invalid')
    if (
      seq === locateSeq &&
      shown.value &&
      identityKey.value === snap &&
      (secondAppearance.value ? canCheckin.value : !r.value?.arrived && !pending.value)
    ) {
      point.value = { latitude, longitude }
      if (!photo.value && exception.value) formError.value = ''
    }
  } catch {
    if (
      seq === locateSeq &&
      shown.value &&
      identityKey.value === snap &&
      (secondAppearance.value ? canCheckin.value : !r.value?.arrived && !pending.value)
    ) {
      failed.value = true
      exception.value = true
    }
  } finally {
    if (seq === locateSeq) locating.value = false
  }
}

async function camera() {
  if (capturing.value) return
  if (secondAppearance.value) {
    tick()
    if (!canCheckin.value) return
  }
  const seq = ++cameraSeq
  const snap = identityKey.value
  capturing.value = true
  formError.value = ''
  try {
    const path = await selectPhoto(true)
    if (
      path &&
      seq === cameraSeq &&
      shown.value &&
      identityKey.value === snap &&
      (secondAppearance.value ? canCheckin.value : !r.value?.arrived && !pending.value)
    ) {
      photo.value = path
    }
  } finally {
    if (seq === cameraSeq) capturing.value = false
  }
}

function clearPhoto() {
  if (secondAppearance.value && !canCheckin.value) return
  cameraSeq++
  capturing.value = false
  photo.value = ''
  formError.value = ''
}

function editNote(event) {
  if (secondAppearance.value && !canCheckin.value) return
  note.value = String(event?.detail?.value ?? event?.target?.value ?? '')
  formError.value = ''
}

function editReason(event) {
  if (secondAppearance.value && !canCheckin.value) return
  reason.value = String(event?.detail?.value ?? event?.target?.value ?? '')
  formError.value = ''
}

function selectReason(value) {
  if (secondAppearance.value && !canCheckin.value) return
  reason.value = value
  formError.value = ''
}

function toggleException() {
  if (secondAppearance.value && !canCheckin.value) return
  exception.value = !exception.value
  formError.value = ''
}

function check() {
  if (submitting.value) return
  if (locating.value) return toast('请等待定位结果')
  if (capturing.value) return toast('请等待拍照结果')
  if (secondAppearance.value) {
    tick()
    if (!canCheckin.value) return
    formError.value = ''
    const trimmedNote = note.value.trim()
    if (!trimmedNote) {
      formError.value = '请填写到场位置及现场情况'
      return
    }
    if (missingList.value.length) {
      if (!exception.value) {
        formError.value = '缺少' + missing.value + '，请补齐或展开下方「禁拍或定位失败」异常签到'
        return
      }
      if (!reason.value.trim()) {
        formError.value = '请选择或填写异常原因'
        return
      }
    }
    submitting.value = true
    try {
      const ok = act('签到', {
        point: point.value,
        photo: photo.value,
        note: trimmedNote,
        reason: exception.value && missingList.value.length ? reason.value.trim() : '',
      })
      if (!ok) {
        formError.value = message.value
        message.value = ''
        return
      }
      const arrived = !!r.value?.arrived
      clearCheckinDraft()
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
      toast(arrived ? '已签到，请验证开始' : '已提交客服核实')
    } finally {
      submitting.value = false
    }
    return
  }
  if (
    act('签到', {
      point: point.value,
      photo: photo.value,
      note: note.value,
      reason: exception.value ? reason.value : '',
    })
  ) {
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    toast(r.value.arrived ? '已签到，请验证开始' : '已提交客服核实')
  }
}

function start() {
  if (submitting.value) return
  if (secondAppearance.value) {
    tick()
    if (!canVerify.value) return
  }
  if (!/^\d{6}$/.test(code.value)) {
    codeError.value = '请输入完整的 6 位数字'
    return
  }
  submitting.value = true
  try {
    if (act('验证', { code: code.value })) {
      clearCode()
      open('service', true)
    } else {
      codeError.value = message.value
      message.value = ''
    }
  } finally {
    submitting.value = false
  }
}

function openService() {
  tick()
  if (r.value && r.value.stage === 'active' && r.value.started) open('service', true)
}

function editCode(event) {
  if (secondAppearance.value && !canVerify.value) {
    clearCode()
    return
  }
  // 保持字符串，输入由同一个原生控件处理，保留前导零、允许粘贴和改错。
  code.value = String(event?.detail?.value ?? event?.target?.value ?? '').trim()
  codeError.value = ''
}

function help(s) {
  if (act('求助', { reason: s })) toast('已提交客服处理')
}

function requestHelp(s) {
  tick()
  if (s === '联系不上用户') {
    if (!canReportAbsent.value) {
      if (absentReason.value) toast(absentReason.value)
      return
    }
  } else if (helpDisabled.value) {
    return
  }
  panelOpenedFor = panelGuard.value
  helpPanel.value = s
}

function confirmHelp() {
  if (submitting.value || !helpPanel.value) return
  const target = helpPanel.value
  tick()
  if (!panelOpenedFor || panelOpenedFor !== panelGuard.value) {
    dismissHelp()
    toast('安排已变化，请重新核对')
    return
  }
  if (target === '联系不上用户' ? !canReportAbsent.value : helpDisabled.value) {
    dismissHelp()
    return
  }
  submitting.value = true
  try {
    dismissHelp()
    if (act('求助', { reason: target })) {
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
      toast('已提交客服处理')
    }
  } finally {
    submitting.value = false
  }
}

function logContact(e) {
  const index = Number(e?.detail?.value)
  const result = CONTACT_RESULTS[index]
  if (!result) return
  if (secondAppearance.value) {
    tick()
    if (contactDisabled.value) return
  }
  if (act('联系', { reason: result }) && secondAppearance.value) {
    toast('已登记：' + result)
  }
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveArrival from './components/live_arrival.vue'
import { useLiveArrival } from './live-arrival.js'
const {
  ready: liveReady,
  loading: liveLoading,
  busy: liveBusy,
  error: liveError,
  invalidQuery: liveInvalidQuery,
  terminalError: liveTerminalError,
  canRetry: liveCanRetry,
  detail: liveDetail,
  phase: livePhase,
  resting: liveResting,
  notice: liveNotice,
  noticeTone: liveNoticeTone,
  needsVerification: liveNeedsVerification,
  startedSuccess: liveStartedSuccess,
  location: liveLocation,
  photo: livePhoto,
  note: liveNote,
  exceptionMode: liveExceptionMode,
  reason: liveReason,
  place: livePlace,
  locationFailed: liveLocationFailed,
  photoFailed: livePhotoFailed,
  locating: liveLocating,
  capturing: liveCapturing,
  missingItems: liveMissingItems,
  formError: liveFormError,
  code: liveCode,
  codeError: liveCodeError,
  submitting: liveSubmitting,
  confirming: liveConfirming,
  canCheckIn: liveCanCheckIn,
  canVerify: liveCanVerify,
  canRecordContact: liveCanRecordContact,
  canReportAbsence: liveCanReportAbsence,
  reasonOptions: liveReasonOptions,
  contactOptions: liveContactOptions,
  locate: liveLocate,
  clearLocation: liveClearLocation,
  capturePhoto: liveCapturePhoto,
  clearPhoto: liveClearPhoto,
  editNote: liveEditNote,
  toggleException: liveToggleException,
  selectReason: liveSelectReason,
  editReason: liveEditReason,
  editPlace: liveEditPlace,
  editCode: liveEditCode,
  clearCode: liveClearCode,
  openCheckInConfirm: liveOpenCheckInConfirm,
  openContactConfirm: liveOpenContactConfirm,
  openAbsenceConfirm: liveOpenAbsenceConfirm,
  openStartConfirm: liveOpenStartConfirm,
  cancelConfirm: liveCancelConfirm,
  confirmAction: liveConfirmAction,
  acknowledgeVerification: liveAcknowledgeVerification,
  reload: liveReload,
  goBack: liveGoBack,
} = typeof useLiveArrival === 'function' ? useLiveArrival() : {}
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="secondAppearance && helpPanel ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-work" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="headerTitle" />
    </view>

    <template v-if="secondAppearance">
      <template v-if="r && r.stage === 'active'">
        <ArrivalSecond
          :order="r"
          :time="time"
          :locating="locating"
          :capturing="capturing"
          :point="point"
          :photo="photo"
          :note="note"
          :reason="reason"
          :failed="failed"
          :exception="exception"
          :code="code"
          :code-error="codeError"
          :form-error="formError"
          :message="message"
          :can-checkin="canCheckin"
          :can-verify="canVerify"
          :submitting="submitting"
          :contact-disabled="contactDisabled"
          :can-report-absent="canReportAbsent"
          :absent-reason="absentReason"
          :help-disabled="helpDisabled"
          @locate="locate"
          @camera="camera"
          @clear-photo="clearPhoto"
          @input-note="editNote"
          @toggle-exception="toggleException"
          @select-reason="selectReason"
          @input-reason="editReason"
          @input-code="editCode"
          @clear-code="clearCode"
          @start="start"
          @contact="logContact"
          @request-help="requestHelp"
        >
          <template #lab>
            <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
          </template>
        </ArrivalSecond>

        <view class="bc-bar b-bar">
          <template v-if="r.started && r.restricted">
            <view
              class="bc-line b-enter-service"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="openService"
            >查看服务页</view>
            <view class="bc-grow">
              <custom-consultation><view class="bc-primary">联系客服</view></custom-consultation>
            </view>
          </template>
          <view
            v-else-if="r.started"
            class="bc-primary bc-grow b-enter-service"
            hover-class="b-cta-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="openService"
          >进入服务页</view>
          <template v-else-if="(!r.arrived && (pending || !canCheckin)) || (r.arrived && !canVerify)">
            <view
              class="bc-line b-back-detail"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="back"
            >返回详情</view>
            <view class="bc-grow">
              <custom-consultation><view class="bc-primary">联系客服</view></custom-consultation>
            </view>
          </template>
          <view
            v-else-if="!r.arrived"
            class="bc-primary bc-grow b-submit"
            :class="{ 'bc-muted': locating || capturing || submitting }"
            hover-class="b-cta-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="check"
          >{{ exception && missingList.length ? '提交异常签到' : '确认到场签到' }}</view>
          <view
            v-else
            class="bc-primary bc-grow b-start"
            :class="{ 'bc-muted': submitting }"
            hover-class="b-cta-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="start"
          >验证并开始服务</view>
        </view>

        <custom-panel v-if="helpPanel" second :title="helpTitle" @close="dismissHelp">
          <view class="help-explain">{{ helpExplain }}</view>
          <view class="help-actions">
            <view
              class="bc-line help-cancel"
              hover-class="b-line-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="dismissHelp"
            >取消</view>
            <view
              class="bc-primary bc-grow b-help-confirm"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="confirmHelp"
            >确认提交客服</view>
          </view>
        </custom-panel>
      </template>

      <view v-else class="unavailable">
        <image src="/static/care/order-blank.svg" aria-hidden="true" />
        <view class="unavailable-title">安排已变化</view>
        <view class="unavailable-desc">原安排已更新、已解除或当前身份无权操作，请返回查看最新进度。</view>
        <view class="unavailable-back" aria-role="button" hover-class="bc-press" @tap="back">返回 ›</view>
      </view>
    </template>

    <template v-else>
      <template v-if="r && r.stage === 'active'">
        <view class="bc-hero"
          ><view class="bc-head">{{ r.name }}</view
          ><view class="bc-sub">{{ r.time }} · {{ r.area }}</view></view
        >
        <view class="bc-alert bc-spaced" v-if="message || r.restricted || r.warning">{{
          message || r.restricted || r.warning
        }}</view>
        <view v-if="r.started" class="bc-card"
          ><view class="bc-primary" @tap="open('service', true)">进入服务</view></view
        >
        <template v-else-if="!r.arrived">
          <view class="bc-card" v-if="pending">
            <view class="bc-title">异常签到 · 客服核实中</view
            ><view class="bc-note">核实通过后再验证开始，等待期间不计服务时长。</view>
            <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
          </view>
          <template v-else>
            <view class="bc-card">
              <view class="bc-title">到场凭证</view>
              <view class="bc-alert" v-if="r.checkinResult">{{ r.checkinResult }}</view>
              <view class="bc-row locate" @tap="locate"
                ><text><text v-if="!exception" class="bc-bad">*</text> 当前位置</text><text class="status"
                  >{{
                    locating
                      ? '正在定位…'
                      : point
                        ? '已定位 · 重新获取'
                        : failed
                          ? '定位失败 · 重试'
                          : '单次定位'
                  }}
                  ›</text
                ></view
              >
              <view class="bc-row camera proof-slot" @tap="camera" hover-class="bc-press" aria-role="button">
                <image v-if="photo" class="proof-thumb" :src="photo" mode="aspectFill" />
                <view class="bc-grow"><text v-if="!exception" class="bc-bad">*</text> 现场标识照片</view>
                <text class="status">{{ photo ? '已拍摄 · 重拍' : '打开相机' }} ›</text>
              </view>
              <view class="bc-note"
                >仅在点击时获取一次位置。拍摄现场标识，请避开人脸、病历、证件和门牌。禁拍时请用异常签到。</view
              >
              <view class="bc-small"><text class="bc-bad">*</text> 到场说明</view>
              <textarea
                v-model="note"
                class="note"
                placeholder="填写到场位置和现场情况"
                :cursor-spacing="115"
              />
            </view>
            <view class="bc-card">
              <view class="bc-row anomaly" @tap="exception = !exception"
                >禁拍或定位失败<text class="status">{{ exception ? '收起' : '异常签到' }} ›</text></view
              >
              <template v-if="exception">
                <view class="bc-note"
                  >缺少{{ missing || '无' }}。请提交能取得的凭证，由客服核实实际到场时间。</view
                >
                <view class="bc-options"
                  ><view
                    v-for="v in ['现场禁拍', '定位失败', '现场禁拍且定位失败']"
                    :key="v"
                    class="bc-chip reason"
                    :class="{ 'bc-on': reason === v }"
                    @tap="reason = v"
                    >{{ v }}</view
                  ></view
                >
                <input v-model="reason" class="bc-input" placeholder="填写异常原因" :cursor-spacing="100" />
              </template>
            </view>
            <view class="bc-bar"
              ><view class="bc-primary bc-grow submit" @tap="check">{{
                exception && missing ? '提交异常签到' : '确认到场签到'
              }}</view></view
            >
          </template>
        </template>
        <template v-else>
          <view class="bc-card">
            <view class="bc-title">验证开始</view>
            <view class="bc-note"
              >{{ localTime(r.arrived) }} 到场签到
              {{ r.late ? ' · 迟到 ' + r.late + ' 分钟，已提醒客服' : '' }}</view
            >
            <view class="bc-alert" v-if="r.missing.length">材料待补，暂不能开始</view>
            <view class="bc-alert" v-if="r.help">{{ r.help }}</view>
            <input
              :value="code"
              class="digits"
              :class="{ invalid: codeError }"
              aria-label="本单六位数字验证码"
              @input="editCode"
              type="number"
              maxlength="6"
              placeholder="输入 6 位验证码"
              placeholder-style="font-size:16px;letter-spacing:0;font-weight:400"
              :cursor-spacing="125"
            />
            <view class="code-hint" :class="{ invalid: codeError }">{{ codeError || ('已输入 ' + code.length + ' / 6 位') }}</view>
            <view class="bc-note">请下单人确认到场后提供验证码。验证通过才开始计时，并核销适用的次卡。</view>
            <view class="bc-primary start" @tap="start">验证并开始服务</view>
          </view>
          <view class="bc-card">
            <view class="bc-title">异常上报</view>
            <view class="bc-row assist" @tap="help('无法取得验证码')"
              >无法取得验证码<text class="bc-link">请求协助 ›</text></view
            >
            <view class="bc-row" @tap="help('缺少材料')">缺少材料<text class="bc-link">联系平台 ›</text></view>
            <picker :range="['未接听', '关机或无法接通', '已联系上']" @change="logContact"
              ><view class="bc-row">联系不上用户<text class="bc-link">记录联系结果 ›</text></view></picker
            >
            <view v-for="(v, i) in r.contacts" :key="i" class="bc-note">{{ v }}</view>
            <view class="bc-note">从预约与实际到场较晚者起等待，最早 {{ localTime(r.reportAt) }} 上报。</view>
            <view class="bc-line lost" :class="{ 'bc-muted': time < r.reportAt }" @tap="help('联系不上用户')"
              >仍未联系上，提交客服</view
            >
          </view>
        </template>
        <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
      </template>
      <view v-else class="bc-card" @tap="back">安排已变化，返回查看最新进度 ›</view>
    </template>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="liveConfirming ? 'overflow:hidden' : ''" />
  <LiveArrival
    class="live-arrival-content"
    :second="!!secondAppearance"
    :third="!!thirdAppearance"
    :ready="liveReady"
    :loading="liveLoading"
    :busy="liveBusy"
    :error="liveError"
    :invalid-query="liveInvalidQuery"
    :terminal-error="liveTerminalError"
    :can-retry="liveCanRetry"
    :detail="liveDetail"
    :phase="livePhase"
    :resting="liveResting"
    :notice="liveNotice"
    :notice-tone="liveNoticeTone"
    :needs-verification="liveNeedsVerification"
    :started-success="liveStartedSuccess"
    :has-location="!!liveLocation"
    :photo="livePhoto"
    :note="liveNote"
    :exception-mode="liveExceptionMode"
    :reason="liveReason"
    :place="livePlace"
    :location-failed="liveLocationFailed"
    :photo-failed="livePhotoFailed"
    :locating="liveLocating"
    :capturing="liveCapturing"
    :missing-items="liveMissingItems"
    :form-error="liveFormError"
    :code="liveCode"
    :code-error="liveCodeError"
    :submitting="liveSubmitting"
    :confirming="liveConfirming"
    :can-check-in="liveCanCheckIn"
    :can-verify="liveCanVerify"
    :can-record-contact="liveCanRecordContact"
    :can-report-absence="liveCanReportAbsence"
    :reason-options="liveReasonOptions"
    :contact-options="liveContactOptions"
    @reload="liveReload"
    @back="liveGoBack"
    @acknowledge-verification="liveAcknowledgeVerification"
    @locate="liveLocate"
    @clear-location="liveClearLocation"
    @capture-photo="liveCapturePhoto"
    @clear-photo="liveClearPhoto"
    @input-note="liveEditNote"
    @toggle-exception="liveToggleException"
    @select-reason="liveSelectReason"
    @input-reason="liveEditReason"
    @input-place="liveEditPlace"
    @open-checkin="liveOpenCheckInConfirm"
    @input-code="liveEditCode"
    @clear-code="liveClearCode"
    @open-start="liveOpenStartConfirm"
    @open-contact="liveOpenContactConfirm"
    @open-absence="liveOpenAbsenceConfirm"
    @cancel-confirm="liveCancelConfirm"
    @confirm-action="liveConfirmAction"
  />
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.care-work .digits {
  width: 100%;
  box-sizing: border-box;
  color: #173e30;
  height: 58px;
  font-size: 22px;
  letter-spacing: 4px;
  font-weight: 600;
  border: 1px solid #bed9cc;
  text-align: center;
  background: #f1f7f3;
  border-radius: 12px;
  margin: 14px 0 5px;
}
.digits:focus { border-color: #197557; background: white; }
.code-hint { text-align: right; font-size: 12px; color: #526d60; }
.care-work .invalid { color: #ac402a; border-color: #ac402a; }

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
.care-second .b-cta-press {
  opacity: 0.9;
  transform: scale(0.985);
}
.care-second .b-line-press {
  background: #f7f4f0;
  transform: scale(0.985);
}
.help-explain {
  padding: 24rpx 26rpx;
  border: 1px solid #f2c496;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(14px, 27rpx);
  line-height: 1.65;
}
.help-actions {
  display: flex;
  align-items: center;
  gap: 20rpx;
  margin-top: 32rpx;
}
.help-actions .bc-line,
.help-actions .bc-primary {
  min-height: 46px;
  border-radius: 10rpx;
  font-size: max(15px, 30rpx);
  user-select: none;
}
.help-cancel {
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
.care-third .locate, .care-third .camera, .care-third .anomaly { min-height:52px; }
.care-third .code-hint { color:var(--care-muted); }
.care-third .digits:not(.invalid) { background:#f0faf9; color:var(--care-text); border-color:#96d8d3; }
.care-third .digits:focus:not(.invalid) { background:white; border-color:var(--care-action); }
/* #endif */
</style>
