import { computed, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { currentStaffRole, isSessionAppCurrent, profile, signedIn } from '@/store/session.js'
import { useStaffScope } from './live-scope.js'
import { readStaffAppointment, submitStaffCompletion } from '@/request/staff-orders.js'
import {
  readStaffOvertime,
  previewStaffOvertime,
  proposeStaffOvertime,
  respondStaffOvertime,
  updateStaffSegment,
  interruptStaffService,
} from '@/request/staff-overtime.js'
import { nonNegativeInt, positiveInt, parseTimestamp } from '@/request/account-page.js'
import { quantity, planKeys } from '@/request/overtime-plan.js'
import { localTime } from '@/utils/format.js'
import { staffMoney } from '@/utils/staff-display.js'

const BUSINESS_NUMBER = /^[0-9]{12}$/
const MINUTES_TEXT = /^[1-9]\d*$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const QUICK_MINUTES = Object.freeze([30, 60, 90, 120])
export const INTERRUPT_REASONS = Object.freeze(['用户临时中止', '现场条件无法继续', '人员突发状况'])
const WORKBENCH_URL = '/pages/staff/home'
const AUTH_DENIED_MESSAGE = '身份或权限已变化，请返回工作台'
const ROLE_ERROR_CODES = new Set(['role_changed', 'role_unavailable', 'staff_unavailable'])
// 409 codes with which the server bars overtime (e.g. manual handover) for an
// otherwise valid assignment. Every other overtime read failure stays fail-closed.
const OVERTIME_BARRED_CODES = new Set(['staff_action_unavailable', 'overtime_review'])
const MAX_FEEDBACK_CHARS = 500
const MAX_INTERRUPT_CHARS = 300

const SEGMENT_META = {
  scheduled: { label: '已付款 · 待开始', tone: 'scheduled' },
  in_service: { label: '已付款 · 服务中', tone: 'active' },
  pending_completion: { label: '已结束 · 待确认', tone: 'pending' },
  completed: { label: '已完成', tone: 'done' },
}

const APPOINTMENT_STATUS_LABELS = {
  pending_confirmation: '待确认',
  scheduled: '待服务',
  in_service: '服务中',
}

const ARRIVAL_STATE_LABELS = {
  pending: '客服核实中',
  rejected: '核实未通过',
  confirmed: '已确认到场',
  started: '已验证开始',
}

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (obj, key) => Object.prototype.hasOwnProperty.call(obj, key)

function parseRouteQuery(query) {
  if (!isRecord(query)) return null
  const keys = Object.keys(query)
  if (keys.length !== 2 || !hasOwn(query, 'no') || !hasOwn(query, 'attempt')) return null
  const { no, attempt } = query
  if (typeof no !== 'string' || !BUSINESS_NUMBER.test(no)) return null
  if (typeof attempt !== 'string' || !BUSINESS_NUMBER.test(attempt)) return null
  return Object.freeze({ number: no, attempt_no: attempt })
}

function parseMinutes(raw) {
  if (typeof raw === 'number') return quantity(raw) ? raw : null
  if (typeof raw !== 'string' || CONTROL_CHAR.test(raw)) return null
  const trimmed = raw.trim()
  if (!MINUTES_TEXT.test(trimmed)) return null
  const value = Number(trimmed)
  return quantity(value) ? value : null
}

function isValidPhotoPath(path) {
  return (
    typeof path === 'string' &&
    path.length > 0 &&
    path.trim() === path &&
    !/[\u0000-\u001f\u007f]/.test(path) &&
    /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/)/.test(path) &&
    !path.startsWith('//')
  )
}

function formatElapsed(ms) {
  const totalSeconds = Math.max(0, Math.floor(ms / 1000))
  const pad = n => String(n).padStart(2, '0')
  const hours = Math.floor(totalSeconds / 3600)
  const minutes = Math.floor((totalSeconds % 3600) / 60)
  const seconds = totalSeconds % 60
  return pad(hours) + ':' + pad(minutes) + ':' + pad(seconds)
}

function formatPeriod(startIso, endIso) {
  const startMs = parseTimestamp(startIso)
  const endMs = parseTimestamp(endIso)
  if (startMs === null || endMs === null) return ''
  const startText = localTime(startMs)
  const endText = localTime(endMs)
  return startText.slice(0, 10) === endText.slice(0, 10)
    ? startText + '–' + endText.slice(11)
    : startText + ' 至 ' + endText
}

function projectPlanView(rawPlan) {
  if (!isRecord(rawPlan) || !planKeys.every(k => hasOwn(rawPlan, k))) return null
  const startMs = parseTimestamp(rawPlan.start_at)
  const endMs = parseTimestamp(rawPlan.end_at)
  if (startMs === null || endMs === null) return null
  const periodText = formatPeriod(rawPlan.start_at, rawPlan.end_at)
  if (!periodText) return null
  return Object.freeze({
    minutes: rawPlan.minutes,
    unitMinutes: rawPlan.unit_minutes,
    unitCents: rawPlan.unit_cents,
    units: rawPlan.units,
    payable: rawPlan.payable,
    startAt: rawPlan.start_at,
    endAt: rawPlan.end_at,
    periodText,
    unitPriceText: staffMoney(rawPlan.unit_cents),
    payableText: staffMoney(rawPlan.payable),
  })
}

function samePlanView(a, b) {
  return (
    !!a &&
    !!b &&
    a.minutes === b.minutes &&
    a.unitMinutes === b.unitMinutes &&
    a.unitCents === b.unitCents &&
    a.units === b.units &&
    a.payable === b.payable &&
    a.startAt === b.startAt &&
    a.endAt === b.endAt
  )
}

function projectAppointmentView(raw, expected) {
  if (!isRecord(raw)) return null
  if (raw.number !== expected.number || raw.attempt_no !== expected.attempt_no || !nonNegativeInt(raw.version)) {
    return null
  }
  if (raw.status !== 'in_service') return null
  const startMs = parseTimestamp(raw.start_at)
  if (startMs === null) return null
  const startedMs = raw.started_at === null ? null : parseTimestamp(raw.started_at)
  if (raw.started_at !== null && startedMs === null) return null
  if (typeof raw.feedback_required !== 'boolean') return null

  let arrival = null
  if (raw.arrival !== null) {
    if (!isRecord(raw.arrival) || typeof raw.arrival.state !== 'string' || !hasOwn(ARRIVAL_STATE_LABELS, raw.arrival.state)) {
      return null
    }
    const arrivedMs = raw.arrival.arrived_at === null ? null : parseTimestamp(raw.arrival.arrived_at)
    if (raw.arrival.arrived_at !== null && arrivedMs === null) return null
    const lateText =
      raw.arrival.late_minutes === null
        ? ''
        : raw.arrival.late_minutes === 0
          ? '准时到场'
          : '较预约晚 ' + raw.arrival.late_minutes + ' 分钟'
    arrival = Object.freeze({
      state: raw.arrival.state,
      stateLabel: ARRIVAL_STATE_LABELS[raw.arrival.state],
      arrivedAtText: arrivedMs !== null ? localTime(arrivedMs) : '',
      lateText,
      blocked: !!raw.arrival.blocked,
    })
  }

  return Object.freeze({
    number: raw.number,
    attemptNo: raw.attempt_no,
    status: raw.status,
    service: raw.service,
    startAtText: localTime(startMs),
    startedMs,
    startedAtText: startedMs !== null ? localTime(startedMs) : '待核实',
    area: raw.area,
    hospital: raw.hospital,
    address: raw.address,
    patient: raw.patient,
    contact: Object.freeze({ name: raw.contact.name, phone: raw.contact.phone }),
    remark: hasOwn(raw, 'remark') ? raw.remark : '',
    arrival,
    feedbackRequired: raw.feedback_required,
  })
}

function projectOvertimeView(raw, expectedTarget, { expectVersionGreater = false } = {}) {
  if (!isRecord(raw)) return null
  if (raw.number !== expectedTarget.number || raw.attempt_no !== expectedTarget.attempt_no || !nonNegativeInt(raw.version)) {
    return null
  }
  if (expectVersionGreater ? raw.version <= expectedTarget.version : raw.version !== expectedTarget.version) {
    return null
  }
  const expectedEndMs = parseTimestamp(raw.expected_end)
  if (expectedEndMs === null || typeof raw.approved !== 'boolean') return null

  let plan = null
  if (raw.from === null) {
    if (raw.approved !== false || raw.plan !== null) return null
  } else if (raw.from === 'buyer' || raw.from === 'worker') {
    plan = projectPlanView(raw.plan)
    if (!plan || plan.startAt !== raw.expected_end) return null
  } else {
    return null
  }

  if (!Array.isArray(raw.segments)) return null
  const segments = []
  for (let i = 0; i < raw.segments.length; i += 1) {
    const row = raw.segments[i]
    if (!isRecord(row) || typeof row.status !== 'string' || !hasOwn(SEGMENT_META, row.status)) return null
    const startMs = parseTimestamp(row.start_at)
    const endMs = parseTimestamp(row.end_at)
    if (startMs === null || endMs === null) return null
    const startedMs = row.started_at === null ? null : parseTimestamp(row.started_at)
    const endedMs = row.ended_at === null ? null : parseTimestamp(row.ended_at)
    if (row.started_at !== null && startedMs === null) return null
    if (row.ended_at !== null && endedMs === null) return null
    const meta = SEGMENT_META[row.status]
    segments.push(
      Object.freeze({
        segmentNumber: row.segment_number,
        segmentVersion: row.segment_version,
        status: row.status,
        statusLabel: meta.label,
        statusTone: meta.tone,
        minutes: row.minutes,
        startAt: row.start_at,
        endAt: row.end_at,
        startMs,
        endMs,
        periodText: formatPeriod(row.start_at, row.end_at),
        startedAt: row.started_at,
        startedMs,
        startedAtText: startedMs !== null ? localTime(startedMs) : '',
        endedAt: row.ended_at,
        endedAtText: endedMs !== null ? localTime(endedMs) : '',
        partial: !!row.partial,
      }),
    )
  }

  return Object.freeze({
    number: raw.number,
    attemptNo: raw.attempt_no,
    version: raw.version,
    expectedEndIso: raw.expected_end,
    expectedEndMs,
    expectedEndText: localTime(expectedEndMs),
    from: raw.from,
    fromLabel: raw.from === 'buyer' ? '下单人' : raw.from === 'worker' ? '我' : '',
    approved: raw.approved,
    plan,
    segments: Object.freeze(segments),
  })
}

function projectPreviewView(raw, expectedTarget, requestedMinutes, expectedEndIso) {
  if (!isRecord(raw)) return null
  if (raw.number !== expectedTarget.number || raw.attempt_no !== expectedTarget.attempt_no) return null
  if (!nonNegativeInt(raw.version) || raw.version !== expectedTarget.version) return null
  const plan = projectPlanView(raw.plan)
  if (!plan || plan.startAt !== expectedEndIso) return null
  if (Math.ceil(requestedMinutes / plan.unitMinutes) !== plan.units) return null
  return Object.freeze({
    requestedMinutes,
    rounded: plan.minutes !== requestedMinutes,
    number: raw.number,
    attemptNo: raw.attempt_no,
    version: raw.version,
    plan,
  })
}

function isVerifiedCompletionReceipt(receipt, target, expectedState) {
  return (
    isRecord(receipt) &&
    receipt.number === target.number &&
    receipt.attempt_no === target.attempt_no &&
    positiveInt(receipt.version) &&
    receipt.version > target.version &&
    receipt.status === 'pending_completion' &&
    receipt.state === expectedState
  )
}

function verificationText(outcome) {
  const { kind, action } = outcome || {}
  if (kind === 'saved') {
    return '操作回执已返回，但最新服务或加时状态又有变化，请先核对当前状态。'
  }
  if (kind === 'conflict') {
    return action === 'preview'
      ? '服务状态或版本已变化，本次试算未生效，请先核对最新安排。'
      : '服务状态或版本已变化，本次操作未生效，请先核对最新安排。'
  }
  if (kind === 'session_refreshed') {
    return '登录状态已刷新，本次操作未自动重发，请先核对最新状态。'
  }
  if (kind === 'rejected') {
    return '当前状态暂不支持该操作，未自动重试，请核对最新安排。'
  }
  if (action === 'complete') {
    return '提交完成结果未获确认，未自动重试。请先核对最新状态，确认是否仍处于服务中。'
  }
  if (action === 'interrupt') {
    return '中断上报结果未获确认，未自动重试。请先核对最新状态，确认是否仍处于服务中。'
  }
  return '操作结果未获确认，未自动重试。请先核对最新状态后再决定是否继续。'
}

function rereadFailureText(outcome) {
  const { kind, action } = outcome || {}
  if (action === 'complete') {
    return '提交完成结果未获确认，且暂时无法读取最新状态。请勿重复提交，稍后重新加载核实。'
  }
  if (action === 'interrupt') {
    return '中断上报结果未获确认，且暂时无法读取最新状态。请勿重复提交，稍后重新加载核实。'
  }
  if (kind === 'saved') {
    return '操作回执已返回，但暂时无法读取最新状态，请稍后重新加载核对。'
  }
  if (kind === 'conflict') {
    return '服务状态或版本已变化，且暂时无法读取最新状态，请稍后重新加载核对。'
  }
  return '操作结果未获确认，且暂时无法读取最新状态。请勿重复操作，稍后重新加载核对。'
}

function redirectFallback() {
  if (typeof uni === 'undefined') return
  if (typeof uni.redirectTo === 'function') {
    uni.redirectTo({
      url: WORKBENCH_URL,
      fail() {
        if (typeof uni.switchTab === 'function') uni.switchTab({ url: '/pages/index/index' })
      },
    })
  } else if (typeof uni.switchTab === 'function') {
    uni.switchTab({ url: '/pages/index/index' })
  }
}

// A submitted assignment leaves the worker's readable list. Skip its now-private detail.
function returnAfterSubmission(title) {
  if (typeof uni === 'undefined') return false
  const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
  const success = () => uni.showToast?.({ title, icon: 'none' })
  const home = () => {
    if (typeof uni.reLaunch === 'function') {
      uni.reLaunch({ url: WORKBENCH_URL, success, fail: redirectFallback })
    } else redirectFallback()
  }
  if (Array.isArray(pages) && typeof uni.navigateBack === 'function') {
    for (let i = pages.length - 2; i >= 0; i--) {
      if (pages[i]?.route === WORKBENCH_URL.slice(1)) {
        uni.navigateBack({ delta: pages.length - 1 - i, success, fail: home })
        return true
      }
    }
  }
  home()
  return true
}

function returnToCaller() {
  if (typeof uni === 'undefined') return false
  const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
  if (Array.isArray(pages) && pages.length > 1 && typeof uni.navigateBack === 'function') {
    uni.navigateBack({ delta: 1, fail: redirectFallback })
    return true
  }
  redirectFallback()
  return true
}

function feedbackSummary(text, photo) {
  const hasText = text.length > 0
  const hasPhoto = !!photo
  if (hasText && hasPhoto) return '文字反馈 + 1 张照片'
  if (hasPhoto) return '仅 1 张反馈照片'
  if (hasText) return '文字反馈（无照片）'
  return '未填写（选填）'
}

export function useLiveStaffService() {
  // Wrapper-issued proof and version-bearing objects live strictly in shallowRefs so Vue never proxies them.
  const loadedCtx = shallowRef(null)
  const verifiedTarget = shallowRef(null)
  const currentProof = shallowRef(null)
  const previewProof = shallowRef(null)
  const pendingActionDraft = shallowRef(null)

  const invalidQuery = ref(false)
  const terminalError = shallowRef(null)
  const ineligibleState = shallowRef(null)
  const submittedOutcome = shallowRef(null)
  const appointment = shallowRef(null)
  const overtime = shallowRef(null)
  const overtimeUnavailable = ref(false)
  const resting = ref(false)
  const nowMs = ref(Date.now())

  const minutesInput = ref('')
  const preview = shallowRef(null)
  const overtimeFormError = ref('')

  const feedbackText = ref('')
  const feedbackPhoto = ref('')
  const feedbackError = ref('')
  const pickingPhoto = ref(false)

  const notice = ref('')
  const noticeTone = ref('')
  const needsVerification = ref(false)
  const verificationMessage = ref('')
  const rereadStatus = ref('')

  const pendingConfirm = shallowRef(null)
  const interruptReason = ref('')
  const panelError = ref('')

  const previewing = ref(false)
  const submitting = ref(false)
  const reloading = ref(false)

  let routeTarget = null
  let loadSeq = 0
  let loadId = 0
  let opSeq = 0
  // In memory only: the feedback draft carried across a native picker or preview round trip.
  let nativeHold = null
  let reloadSeq = 0
  let clockTimer = null
  let inPostWriteReload = false
  let pendingPostWriteVerify = null

  function stopClock() {
    if (clockTimer !== null) {
      clearInterval(clockTimer)
      clockTimer = null
    }
  }

  function startClock() {
    stopClock()
    nowMs.value = Date.now()
    if (!appointment.value || !loadedCtx.value) return
    clockTimer = setInterval(() => {
      if (!appointment.value || !loadedCtx.value || scope.current() !== loadedCtx.value) {
        stopClock()
        return
      }
      nowMs.value = Date.now()
    }, 1000)
  }

  function clearConfirmState() {
    pendingConfirm.value = null
    pendingActionDraft.value = null
    interruptReason.value = ''
    panelError.value = ''
  }

  function clearPrivateData() {
    stopClock()
    loadedCtx.value = null
    verifiedTarget.value = null
    currentProof.value = null
    previewProof.value = null
    appointment.value = null
    overtime.value = null
    overtimeUnavailable.value = false
    resting.value = false
    minutesInput.value = ''
    preview.value = null
    overtimeFormError.value = ''
    feedbackText.value = ''
    feedbackPhoto.value = ''
    feedbackError.value = ''
    pickingPhoto.value = false
    clearConfirmState()
  }

  function discardNativeHold() {
    if (!nativeHold) return
    nativeHold = null
    pickingPhoto.value = false
  }

  // Once the page accepts input again, the preview has closed.
  function endPreviewHold() {
    if (nativeHold?.kind === 'preview') nativeHold = null
  }

  // Everything that must still match before a held draft or picker result is used.
  function feedbackAuthority(ctx) {
    const target = verifiedTarget.value
    const segment = activeSegment.value
    return [
      ctx.owner,
      ctx.role.role_version,
      ctx.role.status,
      target.number,
      target.attempt_no,
      target.version,
      segment ? segment.segmentNumber + ':' + segment.segmentVersion : '',
    ].join('|')
  }

  function holdFeedback(kind, ctx) {
    nativeHold = {
      kind,
      authority: feedbackAuthority(ctx),
      text: '',
      photo: '',
      resetsLeft: 2,
      restored: false,
      outcome: null,
    }
    return nativeHold
  }

  // A native round trip resets twice: when the page hides, then when it rereads on return.
  // Any further reset, or one caused by a failure or a write, discards the draft.
  function carryNativeHold(cause) {
    const hold = nativeHold
    if (!hold) return
    if (cause === 'read-failed' || inPostWriteReload || scope.error.value || hold.resetsLeft === 0) {
      discardNativeHold()
      return
    }
    if (hold.resetsLeft === 2) {
      hold.text = feedbackText.value
      hold.photo = feedbackPhoto.value
    }
    hold.resetsLeft -= 1
  }

  function applyPickedPhoto(outcome) {
    if (outcome.failed) {
      if (!outcome.cancelled) feedbackError.value = '未能读取照片，请重新选择'
      return false
    }
    if (!isValidPhotoPath(outcome.path)) {
      feedbackError.value = '所选照片路径无效，请重新选择'
      return false
    }
    feedbackPhoto.value = outcome.path
    return true
  }

  // Called by load() only after the reread has verified an in-service assignment.
  function restoreNativeHold(ctx) {
    const hold = nativeHold
    if (!hold) return
    if (overtimeUnavailable.value || feedbackAuthority(ctx) !== hold.authority) {
      discardNativeHold()
      return
    }
    feedbackText.value = hold.text
    feedbackPhoto.value = hold.photo
    hold.restored = true
    hold.resetsLeft = 0
    if (hold.kind === 'picker' && !hold.outcome) {
      pickingPhoto.value = true
      return
    }
    nativeHold = null
    if (hold.outcome) applyPickedPhoto(hold.outcome)
  }

  if (typeof onBeforeUnmount === 'function') onBeforeUnmount(discardNativeHold)

  function reset(cause) {
    loadSeq += 1
    opSeq += 1
    carryNativeHold(cause)
    clearPrivateData()
    invalidQuery.value = false
    terminalError.value = null
    ineligibleState.value = null
    submittedOutcome.value = null
    notice.value = ''
    noticeTone.value = ''
    needsVerification.value = false
    verificationMessage.value = ''
    rereadStatus.value = ''
    previewing.value = false
    submitting.value = false
    if (!inPostWriteReload && !(cause === 'read-failed' && reloading.value)) {
      reloadSeq += 1
      reloading.value = false
      pendingPostWriteVerify = null
    }
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    const myLoad = ++loadSeq
    const route = routeTarget
    if (!route) {
      if (myLoad !== loadSeq || !ctx.current()) return
      discardNativeHold()
      invalidQuery.value = true
      return
    }

    let rawAppt
    try {
      rawAppt = await ctx.request(readStaffAppointment, {
        number: route.number,
        attempt_no: route.attempt_no,
      })
    } catch (err) {
      if (myLoad !== loadSeq || !ctx.current()) return
      if (err?.statusCode === 404) {
        discardNativeHold()
        terminalError.value = Object.freeze({
          kind: 'empty',
          title: '服务安排不存在或已变更',
          description: '本轮服务可能已改派、已结束或链接已失效，请返回核对最新安排。',
        })
        loadId += 1
        return
      }
      throw new Error('load_failed')
    }
    if (myLoad !== loadSeq || !ctx.current()) return
    if (
      !isRecord(rawAppt) ||
      rawAppt.number !== route.number ||
      rawAppt.attempt_no !== route.attempt_no ||
      !nonNegativeInt(rawAppt.version)
    ) {
      throw new Error('mismatch')
    }

    if (rawAppt.status !== 'in_service') {
      if (rawAppt.status === 'pending_confirmation' || rawAppt.status === 'scheduled') {
        const statusLabel = APPOINTMENT_STATUS_LABELS[rawAppt.status]
        discardNativeHold()
        ineligibleState.value = Object.freeze({
          status: rawAppt.status,
          statusLabel,
          title: '当前服务尚未进入服务中',
          description: '本单当前状态为「' + statusLabel + '」，仅进行中的已分配服务可在此办理加时与完工，请返回上一页核对。',
        })
        loadId += 1
        return
      }
      throw new Error('invalid_status')
    }

    const projectedAppt = projectAppointmentView(rawAppt, route)
    if (!projectedAppt) throw new Error('invalid_appointment')
    const target = Object.freeze({
      number: rawAppt.number,
      attempt_no: rawAppt.attempt_no,
      version: rawAppt.version,
    })

    let rawOvertime = null
    let barred = false
    try {
      rawOvertime = await ctx.request(readStaffOvertime, target)
    } catch (err) {
      if (myLoad !== loadSeq || !ctx.current()) return
      if (err?.statusCode === 404) {
        discardNativeHold()
        terminalError.value = Object.freeze({
          kind: 'empty',
          title: '服务安排不存在或已变更',
          description: '本轮服务可能已改派、已结束或链接已失效，请返回核对最新安排。',
        })
        loadId += 1
        return
      }
      if (err?.statusCode !== 409 || !OVERTIME_BARRED_CODES.has(err?.code)) throw new Error('overtime_load_failed')
      // The appointment read and the scope already confirmed order, round, version and role.
      barred = true
    }
    if (myLoad !== loadSeq || !ctx.current()) return

    const projectedOvertime = barred ? null : projectOvertimeView(rawOvertime, target)
    if (!barred && !projectedOvertime) throw new Error('invalid_overtime')
    if (myLoad !== loadSeq || !ctx.current()) return

    loadedCtx.value = ctx
    verifiedTarget.value = target
    currentProof.value = rawOvertime
    appointment.value = projectedAppt
    overtime.value = projectedOvertime
    overtimeUnavailable.value = barred
    resting.value = ctx.role?.status === 4
    if (ctx.interrupted) {
      needsVerification.value = true
      verificationMessage.value = '上次提交时离开了页面，请核对最新的服务状态和加时记录。'
    }
    restoreNativeHold(ctx)
    loadId += 1
    startClock()
  }

  onLoad(query => {
    routeTarget = parseRouteQuery(query)
  })

  const scope = useStaffScope(reset, load)

  function isSameLiveContext(ctx, expected = null) {
    if (!ctx || ctx !== loadedCtx.value || scope.current() !== ctx || !ctx.current()) return false
    if (!isSessionAppCurrent() || !signedIn.value || configurationStatus.value !== 'ready') return false
    if (!ctx.owner || profile.value?.user_no !== ctx.owner) return false
    const role = currentStaffRole()
    if (!ctx.role || role !== ctx.role || role.role !== 'staff' || !role.can_enter || ![1, 4].includes(role.status)) {
      return false
    }
    if (expected) {
      if (expected.ctx !== ctx || expected.role !== ctx.role || expected.owner !== ctx.owner) return false
      if (expected.loadSeq !== undefined && expected.loadSeq !== loadSeq) return false
      if (expected.opSeq !== undefined && expected.opSeq !== opSeq) return false
    }
    return true
  }

  const isAuthDenied = computed(() => scope.error.value === AUTH_DENIED_MESSAGE)
  const ready = computed(
    () =>
      scope.ready.value &&
      !invalidQuery.value &&
      !terminalError.value &&
      !ineligibleState.value &&
      !submittedOutcome.value &&
      !!appointment.value &&
      (!!overtime.value || overtimeUnavailable.value) &&
      !!loadedCtx.value &&
      !!verifiedTarget.value,
  )
  const loading = computed(() => scope.loading.value || reloading.value)
  const busy = computed(() => loading.value || previewing.value || submitting.value || pickingPhoto.value)
  const canMutate = computed(
    () =>
      ready.value &&
      !busy.value &&
      !needsVerification.value &&
      !pendingConfirm.value &&
      !!verifiedTarget.value &&
      verifiedTarget.value.version < Number.MAX_SAFE_INTEGER,
  )
  const overtimePhase = computed(() => {
    const current = overtime.value
    if (!current) return ''
    if (current.from === null) return 'idle'
    if (current.approved) return 'approved'
    if (current.from === 'buyer') return 'buyer_proposal'
    if (current.from === 'worker') return 'worker_waiting'
    return ''
  })
  const canComposeOvertime = computed(() => canMutate.value && overtimePhase.value === 'idle')
  const canProposeOvertime = computed(
    () =>
      canComposeOvertime.value &&
      !!preview.value &&
      !!previewProof.value &&
      !!overtime.value &&
      preview.value.version === verifiedTarget.value.version &&
      preview.value.plan.startAt === overtime.value.expectedEndIso &&
      parseMinutes(minutesInput.value) === preview.value.requestedMinutes,
  )
  const canAgreeOvertime = computed(
    () => canMutate.value && overtimePhase.value === 'buyer_proposal' && !!currentProof.value && !!overtime.value?.plan,
  )
  const canDeclineOvertime = computed(
    () =>
      canMutate.value &&
      (overtimePhase.value === 'buyer_proposal' ||
        overtimePhase.value === 'worker_waiting' ||
        overtimePhase.value === 'approved') &&
      !!currentProof.value &&
      !!overtime.value?.plan,
  )
  const activeSegment = computed(() => overtime.value?.segments.find(s => s.status === 'in_service') || null)
  const hasActiveSegment = computed(() => !!activeSegment.value)
  const hasScheduledSegment = computed(() => !!overtime.value?.segments.some(s => s.status === 'scheduled'))
  const nextEnterableSegmentNo = computed(() => {
    const segs = overtime.value?.segments
    if (!segs || activeSegment.value) return ''
    const first = segs.find(s => s.status === 'scheduled')
    return first ? first.segmentNumber : ''
  })
  const canControlSegment = computed(() => canMutate.value && !!currentProof.value && !!overtime.value?.segments.length)
  const completeBlockReason = computed(() => {
    if (!ready.value) return ''
    if (overtimeUnavailable.value) return '当前不可提交服务完成，请联系客服核实'
    if (hasActiveSegment.value) return '请先结束进行中的加时分段，再提交服务完成'
    if (overtimePhase.value && overtimePhase.value !== 'idle') return '请先处理或放弃进行中的加时申请，再提交服务完成'
    return ''
  })
  const canComplete = computed(() => canMutate.value && !completeBlockReason.value)
  const canInterrupt = computed(() => canMutate.value)
  const canEditFeedback = computed(
    () =>
      ready.value &&
      !overtimeUnavailable.value &&
      !submitting.value &&
      !reloading.value &&
      !needsVerification.value &&
      !pendingConfirm.value,
  )
  const photoSupported = computed(() => typeof uni !== 'undefined' && typeof uni.chooseMedia === 'function')
  const canChoosePhoto = computed(() => canEditFeedback.value && !busy.value && photoSupported.value)
  const elapsedText = computed(() =>
    appointment.value?.startedMs != null ? formatElapsed(nowMs.value - appointment.value.startedMs) : '--:--:--',
  )
  const activeSegmentElapsedText = computed(() =>
    activeSegment.value?.startedMs != null ? formatElapsed(nowMs.value - activeSegment.value.startedMs) : '',
  )
  const isPastExpectedEnd = computed(() => (overtime.value ? nowMs.value >= overtime.value.expectedEndMs : false))
  const isEarlyComplete = computed(() => (overtime.value ? nowMs.value < overtime.value.expectedEndMs : false))
  const error = computed(
    () =>
      rereadStatus.value ||
      scope.error.value ||
      (invalidQuery.value ? '链接参数无效，请返回上一页重新打开' : '') ||
      (terminalError.value ? terminalError.value.description : '') ||
      (ineligibleState.value ? ineligibleState.value.description : ''),
  )
  const canRetry = computed(
    () =>
      !invalidQuery.value &&
      !terminalError.value &&
      !submittedOutcome.value &&
      !isAuthDenied.value &&
      (!!scope.error.value || !!rereadStatus.value || !!ineligibleState.value),
  )

  watch(
    minutesInput,
    () => {
      previewProof.value = null
      preview.value = null
      if (pendingConfirm.value?.kind === 'overtime_propose') clearConfirmState()
      if (overtimeFormError.value) overtimeFormError.value = ''
    },
    { flush: 'sync' },
  )

  function matchesOvertimeReload(fresh, outcome) {
    const receipt = outcome.receipt
    if (!fresh || !receipt) return false
    if (fresh.version !== receipt.version || fresh.expectedEndIso !== receipt.expectedEndIso) return false
    if (outcome.action === 'overtime_propose') {
      return fresh.from === 'worker' && fresh.approved === false && samePlanView(fresh.plan, receipt.plan)
    }
    if (outcome.action === 'overtime_agree') {
      return fresh.from === 'buyer' && fresh.approved === true && samePlanView(fresh.plan, receipt.plan)
    }
    if (outcome.action === 'overtime_decline') {
      return fresh.from === null && fresh.approved === false
    }
    if (outcome.action === 'segment_enter' || outcome.action === 'segment_finish') {
      if (
        fresh.from !== receipt.from ||
        fresh.approved !== receipt.approved ||
        (fresh.plan === null) !== (receipt.plan === null) ||
        (fresh.plan && !samePlanView(fresh.plan, receipt.plan))
      ) {
        return false
      }
      const freshSeg = fresh.segments.find(s => s.segmentNumber === outcome.segmentNumber)
      const receiptSeg = receipt.segments.find(s => s.segmentNumber === outcome.segmentNumber)
      return (
        !!freshSeg &&
        !!receiptSeg &&
        freshSeg.segmentVersion === receiptSeg.segmentVersion &&
        freshSeg.status === receiptSeg.status &&
        freshSeg.startAt === receiptSeg.startAt &&
        freshSeg.endAt === receiptSeg.endAt &&
        (outcome.action === 'segment_enter' || freshSeg.startedAt === receiptSeg.startedAt)
      )
    }
    return false
  }

  function successNoticeFor(action) {
    if (action === 'overtime_propose') return '加时申请已发起，等待下单人确认；补款生效前原结束时间不变。'
    if (action === 'overtime_agree') return '已同意加时方案，等待下单人补款；补款生效前原结束时间不变。'
    if (action === 'overtime_decline') return '已结束本次加时申请，原结束时间不变。'
    if (action === 'segment_enter') return '已开始本段已付款加时服务。'
    if (action === 'segment_finish') return '已结束本段加时服务，当前待下单人确认。'
    return '已更新最新状态。'
  }

  async function runPostWriteReload(outcome) {
    const myReload = ++reloadSeq
    const prevLoadId = loadId
    reloading.value = true
    let reloadPromise
    let syncError = false
    inPostWriteReload = true
    try {
      reloadPromise = scope.reload()
    } catch {
      syncError = true
    } finally {
      inPostWriteReload = false
    }
    if (!syncError) {
      try {
        await reloadPromise
      } catch {
        // Scope captures load failures in scope.error.
      }
    }
    if (myReload !== reloadSeq) return
    reloading.value = false

    if (isAuthDenied.value) {
      pendingPostWriteVerify = null
      return
    }
    if (scope.error.value) {
      pendingPostWriteVerify = {
        kind: outcome.kind === 'saved' ? 'saved' : outcome.kind,
        action: outcome.action,
      }
      rereadStatus.value = rereadFailureText(outcome)
      return
    }
    if (loadId !== prevLoadId && isSameLiveContext(loadedCtx.value)) {
      pendingPostWriteVerify = null
      if (outcome.kind === 'saved' && matchesOvertimeReload(overtime.value, outcome)) {
        needsVerification.value = false
        verificationMessage.value = ''
        notice.value = successNoticeFor(outcome.action)
        noticeTone.value = 'success'
      } else {
        const message = verificationText(outcome)
        needsVerification.value = true
        verificationMessage.value = message
        notice.value = message
        noticeTone.value = 'warning'
      }
      return
    }
    if (loadId !== prevLoadId && ineligibleState.value) {
      pendingPostWriteVerify = null
      notice.value = '已重新读取最新状态，本单当前已不在服务中，请返回上一页核实。'
      noticeTone.value = 'warning'
      return
    }
    if (loadId !== prevLoadId && terminalError.value) {
      pendingPostWriteVerify = null
      if (outcome.action === 'complete' || outcome.action === 'interrupt') {
        terminalError.value = Object.freeze({
          kind: 'empty',
          title: outcome.action === 'complete' ? '完成提交结果待核实' : '中断上报结果待核实',
          description: '未能直接确认本次提交结果，重新读取时本单已不在服务中，请返回上一页核实最新订单状态。',
        })
      }
      return
    }
    pendingPostWriteVerify = null
  }

  function handleTerminal404(action) {
    discardNativeHold()
    clearPrivateData()
    if (action === 'complete' || action === 'interrupt') {
      terminalError.value = Object.freeze({
        kind: 'empty',
        title: action === 'complete' ? '完成提交结果待核实' : '中断上报结果待核实',
        description: '本次请求返回异常，当前未能在服务中读取到本轮安排，请返回上一页核实最新订单状态。',
      })
    } else {
      terminalError.value = Object.freeze({
        kind: 'empty',
        title: '服务安排不存在或已变更',
        description: '本轮服务可能已改派、已结束或链接已失效，请返回核对最新安排。',
      })
    }
  }

  function setQuickMinutes(value) {
    if (!isSameLiveContext(loadedCtx.value) || !canComposeOvertime.value || !quantity(value)) return false
    minutesInput.value = String(value)
    previewProof.value = null
    preview.value = null
    overtimeFormError.value = ''
    return true
  }

  function editMinutes(event) {
    if (!isSameLiveContext(loadedCtx.value) || !canComposeOvertime.value) return false
    const raw = String(event?.detail?.value ?? event?.target?.value ?? event ?? '')
    minutesInput.value = raw
    previewProof.value = null
    preview.value = null
    overtimeFormError.value = ''
    return true
  }

  async function requestOvertimePreview() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canComposeOvertime.value) return false
    const minutes = parseMinutes(minutesInput.value)
    if (!minutes) {
      previewProof.value = null
      preview.value = null
      overtimeFormError.value = '请输入有效的正整数加时分钟数'
      return false
    }
    const target = verifiedTarget.value
    const currentOvertime = overtime.value
    if (!target || !currentOvertime?.expectedEndIso) {
      overtimeFormError.value = '当前预计结束时间待核实，请先重新读取'
      return false
    }
    const expected = { ctx, role: ctx.role, owner: ctx.owner, loadSeq, opSeq: ++opSeq }
    const expectedEndIso = currentOvertime.expectedEndIso
    overtimeFormError.value = ''
    notice.value = ''
    noticeTone.value = ''
    previewProof.value = null
    preview.value = null
    previewing.value = true
    let outcome = null
    try {
      const raw = await ctx.request(previewStaffOvertime, target, minutes)
      if (!isSameLiveContext(ctx, expected)) return false
      if (parseMinutes(minutesInput.value) !== minutes) {
        overtimeFormError.value = '加时分钟数已修改，请重新试算'
        return false
      }
      const verified = projectPreviewView(raw, target, minutes, expectedEndIso)
      if (!verified) {
        outcome = { kind: 'ambiguous', action: 'preview' }
      } else {
        previewProof.value = raw
        preview.value = verified
        return true
      }
    } catch (err) {
      if (!isSameLiveContext(ctx, expected)) return false
      if (err?.statusCode === 404) {
        handleTerminal404('preview')
        return false
      }
      if (ROLE_ERROR_CODES.has(err?.code) || err?.statusCode === 401 || err?.statusCode === 403) return false
      if (err?.statusCode === 409) outcome = { kind: 'conflict', action: 'preview' }
      else if (err?.code === 'confirmation_required') outcome = { kind: 'session_refreshed', action: 'preview' }
      else if (err?.statusCode === 400 || err?.statusCode === 422) {
        overtimeFormError.value = '当前加时时长暂不可试算，请调整分钟数或刷新后重试'
      } else {
        overtimeFormError.value = '试算结果暂未获确认，请重新试算或刷新状态'
      }
    } finally {
      if (isSameLiveContext(ctx, expected)) previewing.value = false
    }
    if (outcome && isSameLiveContext(ctx, expected)) {
      await runPostWriteReload(outcome)
    }
    return false
  }

  function openProposeOvertime() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canProposeOvertime.value) return false
    const currentPreview = preview.value
    const proof = previewProof.value
    const target = verifiedTarget.value
    if (!currentPreview || !proof || !target) return false
    const items = []
    if (currentPreview.rounded) {
      items.push({ label: '输入时长', value: currentPreview.requestedMinutes + ' 分钟（按计费单位取整）' })
    }
    items.push(
      { label: '计费时长', value: currentPreview.plan.minutes + ' 分钟' },
      { label: '计费规则', value: '每 ' + currentPreview.plan.unitMinutes + ' 分钟 ' + currentPreview.plan.unitPriceText + ' × ' + currentPreview.plan.units + ' 份' },
      { label: '拟延长时段', value: currentPreview.plan.periodText },
      { label: '预计补款', value: currentPreview.plan.payableText, highlight: true },
    )
    overtimeFormError.value = ''
    panelError.value = ''
    pendingActionDraft.value = Object.freeze({
      kind: 'overtime_propose',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target,
      proof,
      plan: currentPreview.plan,
      requestedMinutes: currentPreview.requestedMinutes,
    })
    pendingConfirm.value = Object.freeze({
      kind: 'overtime_propose',
      title: '确认发起加时申请',
      confirmLabel: '确认发起',
      cancelLabel: '返回修改',
      warning: '提交后需下单人确认并完成独立补款；补款生效前原结束时间不变，不会自动发起扣款。',
      danger: false,
      items: Object.freeze(items),
    })
    return true
  }

  function openAgreeOvertime() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canAgreeOvertime.value) return false
    const currentOvertime = overtime.value
    const proof = currentProof.value
    const target = verifiedTarget.value
    if (!currentOvertime?.plan || !proof || !target) return false
    panelError.value = ''
    pendingActionDraft.value = Object.freeze({
      kind: 'overtime_agree',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target,
      proof,
      plan: currentOvertime.plan,
    })
    pendingConfirm.value = Object.freeze({
      kind: 'overtime_agree',
      title: '确认同意加时方案',
      confirmLabel: '确认同意',
      cancelLabel: '再想想',
      warning: '同意后仍需下单人完成独立补款；补款生效前原结束时间不变，且暂不可开始加时分段。',
      danger: false,
      items: Object.freeze([
        { label: '发起方', value: '下单人' },
        { label: '计费时长', value: currentOvertime.plan.minutes + ' 分钟' },
        { label: '计费规则', value: '每 ' + currentOvertime.plan.unitMinutes + ' 分钟 ' + currentOvertime.plan.unitPriceText + ' × ' + currentOvertime.plan.units + ' 份' },
        { label: '拟延长时段', value: currentOvertime.plan.periodText },
        { label: '对应补款', value: currentOvertime.plan.payableText, highlight: true },
      ]),
    })
    return true
  }

  function openDeclineOvertime() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canDeclineOvertime.value) return false
    const currentOvertime = overtime.value
    const proof = currentProof.value
    const target = verifiedTarget.value
    if (!currentOvertime?.plan || !proof || !target) return false
    const phase = overtimePhase.value
    const title = phase === 'worker_waiting' ? '确认撤回加时申请' : phase === 'approved' ? '确认放弃本次加时' : '确认拒绝加时方案'
    const confirmLabel = phase === 'worker_waiting' ? '确认撤回' : phase === 'approved' ? '确认放弃' : '确认拒绝'
    panelError.value = ''
    pendingActionDraft.value = Object.freeze({
      kind: 'overtime_decline',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target,
      proof,
      plan: currentOvertime.plan,
      phase,
    })
    pendingConfirm.value = Object.freeze({
      kind: 'overtime_decline',
      title,
      confirmLabel,
      cancelLabel: '保留当前方案',
      warning: '确认后将取消本次加时方案，原预计结束时间不变。',
      danger: true,
      items: Object.freeze([
        { label: '发起方', value: currentOvertime.fromLabel },
        { label: '涉及时长', value: currentOvertime.plan.minutes + ' 分钟' },
        { label: '对应金额', value: currentOvertime.plan.payableText },
      ]),
    })
    return true
  }

  function openSegmentAction(segmentNumber, step) {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canControlSegment.value) return false
    if (step !== 'enter' && step !== 'finish') return false
    const currentOvertime = overtime.value
    const proof = currentProof.value
    const target = verifiedTarget.value
    if (!currentOvertime || !proof || !target) return false
    const seg = currentOvertime.segments.find(s => s.segmentNumber === segmentNumber)
    if (!seg || !nonNegativeInt(seg.segmentVersion) || seg.segmentVersion >= Number.MAX_SAFE_INTEGER) return false
    if (step === 'enter') {
      if (seg.status !== 'scheduled' || nextEnterableSegmentNo.value !== segmentNumber) return false
    } else if (seg.status !== 'in_service') {
      return false
    }
    const isEnter = step === 'enter'
    panelError.value = ''
    pendingActionDraft.value = Object.freeze({
      kind: isEnter ? 'segment_enter' : 'segment_finish',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target,
      proof,
      segmentNumber: seg.segmentNumber,
      segmentVersion: seg.segmentVersion,
      startAt: seg.startAt,
      endAt: seg.endAt,
      startedAt: seg.startedAt,
    })
    pendingConfirm.value = Object.freeze({
      kind: isEnter ? 'segment_enter' : 'segment_finish',
      title: isEnter ? '确认开始加时分段' : '确认结束加时分段',
      confirmLabel: isEnter ? '确认开始' : '确认结束',
      cancelLabel: '取消',
      warning: isEnter
        ? '本分段已确认付款，开始后将记录本段实际开始时间，结束前不可提交整单完成。'
        : '结束后将记录本段实际结束时间并进入待确认状态。',
      danger: false,
      items: Object.freeze([
        { label: '分段单号', value: seg.segmentNumber },
        { label: '购买时长', value: seg.minutes + ' 分钟' },
        { label: '当前状态', value: seg.statusLabel },
        { label: '计划时段', value: seg.periodText },
      ]),
    })
    return true
  }

  function openInterrupt() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canInterrupt.value) return false
    const target = verifiedTarget.value
    const currentOvertime = overtime.value
    if (!target) return false
    endPreviewHold()
    interruptReason.value = ''
    panelError.value = ''
    pendingActionDraft.value = Object.freeze({
      kind: 'interrupt',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target,
    })
    pendingConfirm.value = Object.freeze({
      kind: 'interrupt',
      title: '报告服务中断',
      confirmLabel: '确认上报中断',
      cancelLabel: '取消',
      warning: '上报后将立即停止本轮服务，尚未正式完单；本单联系信息与地址将收回，等待客服核实与下单人确认。',
      danger: true,
      items: Object.freeze([
        { label: '订单号', value: target.number },
        ...(currentOvertime ? [{ label: '当前预计结束', value: currentOvertime.expectedEndText }] : []),
      ]),
    })
    return true
  }

  function openComplete() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canComplete.value) return false
    const target = verifiedTarget.value
    const currentAppt = appointment.value
    const currentOvertime = overtime.value
    if (!target || !currentAppt || !currentOvertime) return false
    endPreviewHold()
    const rawText = feedbackText.value
    if (rawText.includes('\0')) {
      feedbackError.value = '服务反馈包含无效字符，请修改后再提交'
      return false
    }
    const trimmed = rawText.trim()
    if (Array.from(trimmed).length > MAX_FEEDBACK_CHARS) {
      feedbackError.value = '服务反馈请控制在 ' + MAX_FEEDBACK_CHARS + ' 字以内'
      return false
    }
    const photo = feedbackPhoto.value || null
    if (photo !== null && !isValidPhotoPath(photo)) {
      feedbackError.value = '反馈照片路径无效，请重新选择或移除后再提交'
      return false
    }
    if (currentAppt.feedbackRequired && !trimmed && !photo) {
      feedbackError.value = '本项目须先填写文字反馈或添加 1 张反馈照片'
      return false
    }
    feedbackError.value = ''
    panelError.value = ''
    const warnings = []
    if (isEarlyComplete.value) {
      warnings.push('尚未到预计结束时间（' + currentOvertime.expectedEndText + '），请确认约定事项已完成且下单人同意提前结束。')
    }
    if (hasScheduledSegment.value) {
      warnings.push('存在尚未开始的已付款加时分段，提交后未履行的时段将交由客服核实。')
    }
    warnings.push('提交后尚未正式完单，需等待下单人确认；本单联系信息与地址等敏感资料将收回。')
    pendingActionDraft.value = Object.freeze({
      kind: 'complete',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target,
      feedback: trimmed || null,
      photo,
    })
    pendingConfirm.value = Object.freeze({
      kind: 'complete',
      title: isEarlyComplete.value ? '确认提前提交完成' : '确认提交服务完成',
      confirmLabel: isEarlyComplete.value ? '确认提前提交' : '确认提交完成',
      cancelLabel: '返回核对',
      warning: warnings.join(' '),
      danger: false,
      items: Object.freeze([
        { label: '订单号', value: target.number },
        { label: '预计结束', value: currentOvertime.expectedEndText },
        { label: '反馈内容', value: feedbackSummary(trimmed, photo) },
      ]),
    })
    return true
  }

  function pickInterruptReason(reason) {
    if (pendingConfirm.value?.kind !== 'interrupt' || submitting.value) return false
    if (!INTERRUPT_REASONS.includes(reason)) return false
    interruptReason.value = reason
    panelError.value = ''
    return true
  }

  function editInterruptReason(event) {
    if (pendingConfirm.value?.kind !== 'interrupt' || submitting.value) return false
    interruptReason.value = String(event?.detail?.value ?? event?.target?.value ?? event ?? '')
    panelError.value = ''
    return true
  }

  function cancelConfirm() {
    if (submitting.value || !pendingConfirm.value) return false
    clearConfirmState()
    return true
  }

  async function confirmPendingAction() {
    const draft = pendingActionDraft.value
    const pending = pendingConfirm.value
    const ctx = loadedCtx.value
    if (!draft || !pending || pending.kind !== draft.kind) {
      clearConfirmState()
      return false
    }
    if (!isSameLiveContext(ctx, draft) || busy.value || needsVerification.value) {
      clearConfirmState()
      return false
    }
    if (verifiedTarget.value !== draft.target || !nonNegativeInt(draft.target.version) || draft.target.version >= Number.MAX_SAFE_INTEGER) {
      clearConfirmState()
      return false
    }

    let interruptTrimmed = ''
    if (draft.kind === 'overtime_propose') {
      if (
        overtimePhase.value !== 'idle' ||
        previewProof.value !== draft.proof ||
        parseMinutes(minutesInput.value) !== draft.requestedMinutes ||
        preview.value?.plan.startAt !== overtime.value?.expectedEndIso ||
        !samePlanView(preview.value?.plan, draft.plan)
      ) {
        clearConfirmState()
        previewProof.value = null
        preview.value = null
        overtimeFormError.value = '输入或试算已变化，请重新试算'
        return false
      }
    } else if (draft.kind === 'overtime_agree') {
      if (
        overtimePhase.value !== 'buyer_proposal' ||
        currentProof.value !== draft.proof ||
        !samePlanView(overtime.value?.plan, draft.plan)
      ) {
        clearConfirmState()
        overtimeFormError.value = '加时方案已变化，请重新核对'
        return false
      }
    } else if (draft.kind === 'overtime_decline') {
      if (
        (overtimePhase.value !== 'buyer_proposal' &&
          overtimePhase.value !== 'worker_waiting' &&
          overtimePhase.value !== 'approved') ||
        currentProof.value !== draft.proof ||
        !samePlanView(overtime.value?.plan, draft.plan)
      ) {
        clearConfirmState()
        overtimeFormError.value = '加时方案已变化，请重新核对'
        return false
      }
    } else if (draft.kind === 'segment_enter' || draft.kind === 'segment_finish') {
      const seg = overtime.value?.segments.find(s => s.segmentNumber === draft.segmentNumber)
      const enter = draft.kind === 'segment_enter'
      if (
        currentProof.value !== draft.proof ||
        !seg ||
        seg.segmentVersion !== draft.segmentVersion ||
        seg.status !== (enter ? 'scheduled' : 'in_service') ||
        (enter && nextEnterableSegmentNo.value !== draft.segmentNumber)
      ) {
        clearConfirmState()
        overtimeFormError.value = '分段状态已变化，请重新核对'
        return false
      }
    } else if (draft.kind === 'interrupt') {
      const rawReason = interruptReason.value
      if (rawReason.includes('\0')) {
        panelError.value = '中断原因包含无效字符，请修改后重试'
        return false
      }
      interruptTrimmed = rawReason.trim()
      if (!interruptTrimmed) {
        panelError.value = '请填写中断原因及现场实际情况'
        return false
      }
      if (Array.from(interruptTrimmed).length > MAX_INTERRUPT_CHARS) {
        panelError.value = '中断原因请控制在 ' + MAX_INTERRUPT_CHARS + ' 字以内'
        return false
      }
    } else if (draft.kind === 'complete') {
      const rawText = feedbackText.value
      const currentFeedback = rawText.trim() || null
      const currentPhoto = feedbackPhoto.value || null
      if (
        completeBlockReason.value !== '' ||
        rawText.includes('\0') ||
        currentFeedback !== draft.feedback ||
        currentPhoto !== draft.photo ||
        (appointment.value?.feedbackRequired && !currentFeedback && !currentPhoto) ||
        (currentPhoto !== null && !isValidPhotoPath(currentPhoto))
      ) {
        clearConfirmState()
        feedbackError.value = '服务状态或反馈已变化，请重新核对后再提交'
        return false
      }
    } else {
      clearConfirmState()
      return false
    }

    // Consume the confirmation and exact proof references synchronously before dispatching the write.
    discardNativeHold()
    clearConfirmState()
    notice.value = ''
    noticeTone.value = ''
    overtimeFormError.value = ''
    feedbackError.value = ''
    if (draft.kind === 'overtime_propose') {
      previewProof.value = null
      preview.value = null
    } else if (draft.kind === 'interrupt' || draft.kind === 'complete') {
      currentProof.value = null
      previewProof.value = null
      preview.value = null
      verifiedTarget.value = null
    } else {
      currentProof.value = null
    }

    submitting.value = true
    const expected = { ctx, role: ctx.role, owner: ctx.owner, loadSeq: draft.loadSeq, opSeq: ++opSeq }
    let outcome = null

    try {
      if (draft.kind === 'overtime_propose') {
        const raw = await ctx.write(proposeStaffOvertime, draft.proof)
        if (!isSameLiveContext(ctx, expected)) return false
        const receipt = projectOvertimeView(raw, draft.target, { expectVersionGreater: true })
        outcome =
          receipt &&
          receipt.from === 'worker' &&
          receipt.approved === false &&
          receipt.expectedEndIso === draft.plan.startAt &&
          samePlanView(receipt.plan, draft.plan)
            ? { kind: 'saved', action: 'overtime_propose', receipt }
            : { kind: 'ambiguous', action: 'overtime_propose' }
      } else if (draft.kind === 'overtime_agree') {
        const raw = await ctx.write(respondStaffOvertime, draft.proof, 'agree')
        if (!isSameLiveContext(ctx, expected)) return false
        const receipt = projectOvertimeView(raw, draft.target, { expectVersionGreater: true })
        outcome =
          receipt &&
          receipt.from === 'buyer' &&
          receipt.approved === true &&
          receipt.expectedEndIso === draft.plan.startAt &&
          samePlanView(receipt.plan, draft.plan)
            ? { kind: 'saved', action: 'overtime_agree', receipt }
            : { kind: 'ambiguous', action: 'overtime_agree' }
      } else if (draft.kind === 'overtime_decline') {
        const raw = await ctx.write(respondStaffOvertime, draft.proof, 'decline')
        if (!isSameLiveContext(ctx, expected)) return false
        const receipt = projectOvertimeView(raw, draft.target, { expectVersionGreater: true })
        outcome =
          receipt &&
          receipt.from === null &&
          receipt.approved === false &&
          receipt.expectedEndIso === draft.plan.startAt
            ? { kind: 'saved', action: 'overtime_decline', receipt }
            : { kind: 'ambiguous', action: 'overtime_decline' }
      } else if (draft.kind === 'segment_enter' || draft.kind === 'segment_finish') {
        const enter = draft.kind === 'segment_enter'
        const raw = await ctx.write(updateStaffSegment, draft.proof, draft.segmentNumber, enter ? 'enter' : 'finish')
        if (!isSameLiveContext(ctx, expected)) return false
        const receipt = projectOvertimeView(raw, draft.target, { expectVersionGreater: true })
        const updated = receipt?.segments.find(s => s.segmentNumber === draft.segmentNumber)
        outcome =
          receipt &&
          updated &&
          updated.segmentVersion > draft.segmentVersion &&
          updated.startAt === draft.startAt &&
          updated.endAt === draft.endAt &&
          updated.status === (enter ? 'in_service' : 'pending_completion') &&
          (enter || updated.startedAt === draft.startedAt)
            ? { kind: 'saved', action: draft.kind, segmentNumber: draft.segmentNumber, receipt }
            : { kind: 'ambiguous', action: draft.kind }
      } else if (draft.kind === 'interrupt') {
        const receipt = await ctx.write(interruptStaffService, draft.target, interruptTrimmed)
        if (!isSameLiveContext(ctx, expected)) return false
        if (isVerifiedCompletionReceipt(receipt, draft.target, 'interrupted')) {
          clearPrivateData()
          submittedOutcome.value = Object.freeze({
            kind: 'interrupted',
            title: '已上报服务中断，待核实与确认',
            description: '服务已记录异常中断，尚未正式完单。后续将由客服核实并等待下单人确认，本单敏感资料已收回。',
          })
          returnAfterSubmission('已上报中断，等待核实确认')
          return true
        }
        outcome = { kind: 'ambiguous', action: 'interrupt' }
      } else if (draft.kind === 'complete') {
        const receipt = await ctx.write(submitStaffCompletion, draft.target, draft.feedback, draft.photo)
        if (!isSameLiveContext(ctx, expected)) return false
        if (isVerifiedCompletionReceipt(receipt, draft.target, 'submitted')) {
          clearPrivateData()
          submittedOutcome.value = Object.freeze({
            kind: 'completed',
            title: '已提交完成，待下单人确认',
            description: '本轮服务已提交完成，尚未正式完单，等待下单人确认；本单联系信息与地址等敏感资料已收回。',
          })
          returnAfterSubmission('已提交完成，待下单人确认')
          return true
        }
        outcome = { kind: 'ambiguous', action: 'complete' }
      }
    } catch (err) {
      if (!isSameLiveContext(ctx, expected)) return false
      if (err?.statusCode === 404) {
        handleTerminal404(draft.kind)
        return false
      }
      if (ROLE_ERROR_CODES.has(err?.code) || err?.statusCode === 401 || err?.statusCode === 403) return false
      if (err?.statusCode === 409) outcome = { kind: 'conflict', action: draft.kind }
      else if (err?.code === 'confirmation_required') outcome = { kind: 'session_refreshed', action: draft.kind }
      else if (err?.statusCode === 400 || err?.statusCode === 422) outcome = { kind: 'rejected', action: draft.kind }
      else outcome = { kind: 'ambiguous', action: draft.kind }
    } finally {
      if (isSameLiveContext(ctx, expected)) submitting.value = false
    }

    if (outcome && isSameLiveContext(ctx, expected)) {
      await runPostWriteReload(outcome)
      return true
    }
    return false
  }

  function editFeedbackText(event) {
    if (!isSameLiveContext(loadedCtx.value) || !canEditFeedback.value) return false
    endPreviewHold()
    feedbackText.value = String(event?.detail?.value ?? event?.target?.value ?? event ?? '')
    feedbackError.value = ''
    return true
  }

  async function chooseFeedbackPhoto() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !canChoosePhoto.value) return false
    const hold = holdFeedback('picker', ctx)
    pickingPhoto.value = true
    feedbackError.value = ''
    let outcome
    try {
      const result = await uni.chooseMedia({
        count: 1,
        mediaType: ['image'],
        sourceType: ['album', 'camera'],
      })
      outcome = { path: result?.tempFiles?.[0]?.tempFilePath }
    } catch (err) {
      outcome = { failed: true, cancelled: /cancel/i.test(err?.errMsg || '') }
    }
    if (nativeHold !== hold) return false
    hold.outcome = outcome
    // Still hidden or rereading: load() applies the result after checking authority.
    if (hold.resetsLeft < 2 && !hold.restored) return false
    nativeHold = null
    pickingPhoto.value = false
    const current = loadedCtx.value
    if (!isSameLiveContext(current) || !canEditFeedback.value || feedbackAuthority(current) !== hold.authority) {
      return false
    }
    return applyPickedPhoto(outcome)
  }

  function removeFeedbackPhoto() {
    if (!isSameLiveContext(loadedCtx.value) || !canEditFeedback.value || pickingPhoto.value) return false
    endPreviewHold()
    feedbackPhoto.value = ''
    feedbackError.value = ''
    return true
  }

  function previewFeedbackPhoto() {
    if (
      !isSameLiveContext(loadedCtx.value) ||
      !feedbackPhoto.value ||
      pickingPhoto.value ||
      typeof uni === 'undefined' ||
      typeof uni.previewImage !== 'function'
    ) {
      return false
    }
    const hold = canEditFeedback.value ? holdFeedback('preview', loadedCtx.value) : null
    uni.previewImage({
      current: feedbackPhoto.value,
      urls: [feedbackPhoto.value],
      fail() {
        if (hold && nativeHold === hold) nativeHold = null
      },
    })
    return true
  }

  function acknowledgeVerification() {
    const ctx = loadedCtx.value
    if (!isSameLiveContext(ctx) || !ready.value || busy.value || !needsVerification.value) return false
    ctx.acknowledge()
    needsVerification.value = false
    verificationMessage.value = ''
    notice.value = ''
    noticeTone.value = ''
    overtimeFormError.value = ''
    feedbackError.value = ''
    previewProof.value = null
    preview.value = null
    clearConfirmState()
    return true
  }

  function reload() {
    if (busy.value || invalidQuery.value || isAuthDenied.value || !!submittedOutcome.value) {
      return Promise.resolve()
    }
    discardNativeHold()
    if (pendingPostWriteVerify) return runPostWriteReload(pendingPostWriteVerify)
    return scope.reload()
  }

  function goBack() {
    discardNativeHold()
    if (submittedOutcome.value) return returnAfterSubmission(submittedOutcome.value.title)
    return returnToCaller()
  }

  return {
    quickMinutes: QUICK_MINUTES,
    interruptReasons: INTERRUPT_REASONS,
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
  }
}
