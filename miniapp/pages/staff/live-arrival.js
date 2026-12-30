import { computed, ref, shallowRef } from 'vue'
import { onLoad, onUnload } from '@dcloudio/uni-app'
import { useStaffScope } from './live-scope.js'
import {
  readStaffAppointment,
  checkInStaffAppointment,
  recordStaffContact,
  reportStaffAbsence,
  startStaffAppointment,
} from '@/request/staff-orders.js'
import { localTime } from '@/utils/format.js'

const BUSINESS_NUMBER = /^[0-9]{12}$/
const START_CODE = /^[0-9]{6}$/
const PHOTO_PATH = /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/)/
const CONTROL_CHAR = /[\u0000-\u001F\u007F]/
const NOTE_CONTROL_CHAR = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/
const STAFF_DETAIL_ROUTE = 'pages/staff/detail'
const STAFF_HOME_URL = '/pages/staff/home'
const DENIED_MESSAGE = '身份或权限已变化，请返回工作台'
const ROLE_ERROR_CODES = new Set(['role_changed', 'role_unavailable', 'staff_unavailable'])

export const REASON_OPTIONS = Object.freeze(['现场禁拍', '定位失败', '现场禁拍且定位失败'])

export const CONTACT_OPTIONS = Object.freeze([
  Object.freeze({ value: 'unreachable', label: '未联系上', desc: '未接听、关机或暂时无法接通' }),
  Object.freeze({ value: 'reached', label: '已联系上', desc: '已与本单联系人取得联系' }),
])

const CONTACT_VALUE_SET = new Set(['unreachable', 'reached'])

const STATUS_META = Object.freeze({
  pending_confirmation: Object.freeze({ label: '待确认', tone: 'pending' }),
  scheduled: Object.freeze({ label: '待服务', tone: 'scheduled' }),
  in_service: Object.freeze({ label: '服务中', tone: 'active' }),
})

const ARRIVAL_META = Object.freeze({
  pending: Object.freeze({ label: '客服核实中', tone: 'warning' }),
  rejected: Object.freeze({ label: '核实未通过', tone: 'danger' }),
  confirmed: Object.freeze({ label: '已确认到场', tone: 'success' }),
  started: Object.freeze({ label: '已验证开始', tone: 'success' }),
})

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (obj, key) => isRecord(obj) && Object.prototype.hasOwnProperty.call(obj, key)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positiveInt = value => Number.isSafeInteger(value) && value > 0

function parseRouteQuery(query) {
  if (!isRecord(query)) return null
  const keys = Object.keys(query)
  if (keys.length !== 2 || !hasOwn(query, 'no') || !hasOwn(query, 'attempt')) return null
  const { no, attempt } = query
  if (typeof no !== 'string' || !BUSINESS_NUMBER.test(no)) return null
  if (typeof attempt !== 'string' || !BUSINESS_NUMBER.test(attempt)) return null
  return Object.freeze({ number: no, attempt_no: attempt })
}

function isValidPhotoPath(path) {
  return typeof path === 'string' &&
    path.trim() === path &&
    path.length > 0 &&
    !CONTROL_CHAR.test(path) &&
    PHOTO_PATH.test(path) &&
    !path.startsWith('//')
}

function isValidCoords(lat, lng) {
  return typeof lat === 'number' &&
    typeof lng === 'number' &&
    Number.isFinite(lat) &&
    Number.isFinite(lng) &&
    Math.abs(lat) <= 90 &&
    Math.abs(lng) <= 180
}

function formatIso(iso) {
  if (iso === null) return ''
  if (typeof iso !== 'string') return null
  const ms = Date.parse(iso)
  if (!Number.isFinite(ms) || ms <= 0) return null
  return localTime(ms)
}

function projectAppointment(raw, route) {
  if (!isRecord(raw) || !route) return null
  if (raw.number !== route.number || raw.attempt_no !== route.attempt_no) return null
  if (!nonNegativeInt(raw.version)) return null
  if (typeof raw.status !== 'string' || !hasOwn(STATUS_META, raw.status)) return null
  if (!isRecord(raw.contact) || typeof raw.contact.name !== 'string' || typeof raw.contact.phone !== 'string') {
    return null
  }
  const startAtText = formatIso(raw.start_at)
  if (!startAtText) return null
  const startedAtText = formatIso(raw.started_at)
  if (startedAtText === null) return null

  let arrival = null
  let arrivalLabel = '未签到'
  let arrivalTone = 'muted'
  if (raw.arrival !== null) {
    if (!isRecord(raw.arrival) || typeof raw.arrival.state !== 'string' || !hasOwn(ARRIVAL_META, raw.arrival.state)) {
      return null
    }
    if (typeof raw.arrival.blocked !== 'boolean') return null
    const arrivedAtText = formatIso(raw.arrival.arrived_at)
    const reportAtText = formatIso(raw.arrival.report_at)
    if (arrivedAtText === null || reportAtText === null) return null
    if (raw.arrival.late_minutes !== null && !nonNegativeInt(raw.arrival.late_minutes)) return null
    const lateText = raw.arrival.late_minutes === null
      ? ''
      : raw.arrival.late_minutes === 0
        ? '准时到场'
        : '较预约晚 ' + raw.arrival.late_minutes + ' 分钟'
    arrival = Object.freeze({
      state: raw.arrival.state,
      arrivedAtText,
      lateMinutes: raw.arrival.late_minutes,
      lateText,
      reportAtText,
      blocked: raw.arrival.blocked,
    })
    arrivalLabel = ARRIVAL_META[raw.arrival.state].label
    arrivalTone = ARRIVAL_META[raw.arrival.state].tone
  }

  const locationText = raw.hospital ? raw.area + ' · ' + raw.hospital : raw.area
  const remark = hasOwn(raw, 'remark') && typeof raw.remark === 'string' ? raw.remark : ''

  return {
    target: Object.freeze({
      number: raw.number,
      attempt_no: raw.attempt_no,
      version: raw.version,
    }),
    view: Object.freeze({
      number: raw.number,
      attemptNo: raw.attempt_no,
      status: raw.status,
      statusLabel: STATUS_META[raw.status].label,
      statusTone: STATUS_META[raw.status].tone,
      service: raw.service,
      startAtText,
      area: raw.area,
      hospital: raw.hospital,
      locationText,
      address: raw.address,
      patient: raw.patient,
      contact: Object.freeze({ name: raw.contact.name, phone: raw.contact.phone }),
      remark,
      arrival,
      arrivalLabel,
      arrivalTone,
      startedAtText,
      feedbackRequired: raw.feedback_required === true,
    }),
  }
}

function isVerifiedReceipt(receipt, target, expectedStatus, expectedState) {
  return isRecord(receipt) &&
    receipt.number === target.number &&
    receipt.attempt_no === target.attempt_no &&
    positiveInt(receipt.version) &&
    receipt.version > target.version &&
    receipt.status === expectedStatus &&
    receipt.state === expectedState
}

function isCheckInEligible(view) {
  return !!view &&
    view.status === 'scheduled' &&
    (!view.arrival || (view.arrival.state === 'rejected' && !view.arrival.blocked))
}

function isConfirmedEligible(view) {
  return !!view &&
    view.status === 'scheduled' &&
    !!view.arrival &&
    view.arrival.state === 'confirmed' &&
    !view.arrival.blocked
}

function isAuthOrRoleError(err) {
  return err?.statusCode === 401 ||
    err?.statusCode === 403 ||
    ROLE_ERROR_CODES.has(err?.code) ||
    err?.stage === 'session' ||
    err?.appDisabled === true
}

function sanitizeLoadError(err) {
  let message = '暂时无法读取本轮服务信息，请重新加载或返回详情核对'
  if (isAuthOrRoleError(err)) {
    message = '当前服务人员身份或登录状态已变化，请返回工作台重新进入'
  } else if (err?.statusCode === 404) {
    message = '本轮服务安排已变更、已改派或不存在，请返回服务单详情或工作台核对'
  } else if (err?.statusCode === 409) {
    message = '本轮服务状态已变化，请重新加载后再操作'
  }
  const wrapped = new Error(message)
  if (err?.statusCode !== undefined) wrapped.statusCode = err.statusCode
  if (err?.code !== undefined) wrapped.code = err.code
  if (err?.stage !== undefined) wrapped.stage = err.stage
  if (err?.appDisabled !== undefined) wrapped.appDisabled = err.appDisabled
  return wrapped
}

function fallbackHome() {
  if (typeof uni === 'undefined') return false
  if (typeof uni.redirectTo === 'function') {
    uni.redirectTo({
      url: STAFF_HOME_URL,
      fail() {
        if (typeof uni.switchTab === 'function') uni.switchTab({ url: '/pages/index/index' })
      },
    })
    return true
  }
  if (typeof uni.switchTab === 'function') {
    uni.switchTab({ url: '/pages/index/index' })
    return true
  }
  return false
}

function returnToCaller(route) {
  if (typeof uni === 'undefined') return false
  const fallbackDetail = () => {
    if (route && typeof uni.redirectTo === 'function') {
      uni.redirectTo({
        url: '/pages/staff/detail?kind=appointment&no=' + route.number + '&attempt=' + route.attempt_no,
        fail: fallbackHome,
      })
      return true
    }
    return fallbackHome()
  }
  const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
  if (Array.isArray(pages) && pages.length > 1) {
    let targetIndex = -1
    for (let i = pages.length - 2; i >= 0; i -= 1) {
      const page = pages[i]
      if (page?.route === STAFF_DETAIL_ROUTE) {
        const opts = page?.options
        const hasNo = hasOwn(opts, 'no')
        const hasAttempt = hasOwn(opts, 'attempt')
        if ((!hasNo && !hasAttempt) || (route && opts?.no === route.number && opts?.attempt === route.attempt_no)) {
          targetIndex = i
          break
        }
      }
    }
    const delta = targetIndex >= 0 ? pages.length - 1 - targetIndex : 1
    if (typeof uni.navigateBack === 'function') {
      uni.navigateBack({ delta, fail: fallbackDetail })
      return true
    }
  }
  return fallbackDetail()
}

function showToast(title) {
  if (typeof uni !== 'undefined' && typeof uni.showToast === 'function' && title) {
    uni.showToast({ title, icon: 'none' })
  }
}

function buildPostReloadFeedback(outcome, view, freshVersion) {
  const { action, kind, receiptVersion, expectedState, contactResult } = outcome
  if (kind === 'saved') {
    const versionMatches = positiveInt(receiptVersion) && freshVersion === receiptVersion
    if (action === 'checkin_normal' || action === 'checkin_exception') {
      const expected = expectedState || (action === 'checkin_exception' ? 'pending' : 'confirmed')
      if (versionMatches && view.status === 'scheduled' && view.arrival?.state === expected) {
        return {
          needsVerification: false,
          tone: 'success',
          notice: expected === 'pending'
            ? '异常签到已提交，待客服核实实际到场时间。核实期间不计服务时长。'
            : '已确认到场签到，请向用户获取 6 位验证码后开始服务。',
        }
      }
      return {
        needsVerification: true,
        tone: 'warning',
        notice: '签到回执已返回，但最新服务状态与回执不一致，请核对当前页面状态后再继续操作。',
      }
    }
    if (action === 'contact') {
      if (versionMatches && view.status === 'scheduled' && view.arrival?.state === 'confirmed') {
        const label = contactResult === 'reached' ? '已联系上' : '未联系上'
        return {
          needsVerification: false,
          tone: 'success',
          notice: '已登记联系结果：' + label + '。',
        }
      }
      return {
        needsVerification: true,
        tone: 'warning',
        notice: '联系登记回执已返回，但最新服务状态已变化，请核对当前页面状态。',
      }
    }
    if (action === 'absence') {
      if (versionMatches && view.status === 'scheduled' && view.arrival?.state === 'confirmed') {
        return {
          needsVerification: false,
          tone: view.arrival.blocked ? 'warning' : 'success',
          notice: view.arrival.blocked
            ? '已提交失联上报，当前到场流程已受限，请等待平台核实处理。'
            : '已提交失联上报，请留意平台核实进展。',
        }
      }
      return {
        needsVerification: true,
        tone: 'warning',
        notice: '失联上报回执已返回，但最新服务状态已变化，请核对当前页面状态。',
      }
    }
  }
  if (kind === 'conflict') {
    return {
      needsVerification: false,
      tone: 'warning',
      notice: '本轮服务状态或版本已变化，本次操作未生效，已刷新最新状态。',
    }
  }
  if (kind === 'session_refreshed') {
    return {
      needsVerification: false,
      tone: 'warning',
      notice: '登录状态已刷新，本次操作未自动重发，请核对最新状态后按需操作。',
    }
  }
  if (kind === 'rejected') {
    return {
      needsVerification: false,
      tone: 'warning',
      notice: '当前状态暂不支持该操作，已刷新最新状态，请核对后再试。',
    }
  }
  return {
    needsVerification: true,
    tone: 'warning',
    notice: '办理结果暂未确认，未自动重试。已重新读取最新状态，请仔细核对后再操作。',
  }
}

export function useLiveArrival() {
  const invalidQuery = ref(false)
  const detail = shallowRef(null)
  const terminalError = shallowRef(null)
  const resting = ref(false)
  const hasLoadedContext = ref(false)
  const hasTarget = ref(false)
  const reloading = ref(false)
  const submitting = ref(false)
  const writeLocked = ref(false)
  const startedSuccess = ref(false)
  const notice = ref('')
  const noticeTone = ref('')
  const needsVerification = ref(false)
  const rereadError = ref('')

  // Check-in draft (in-memory only, never persisted)
  const location = shallowRef(null)
  const photo = ref('')
  const note = ref('')
  const exceptionMode = ref(false)
  const reason = ref('')
  const place = ref('')
  const locationFailed = ref(false)
  const photoFailed = ref(false)
  const locating = ref(false)
  const capturing = ref(false)
  const formError = ref('')

  // Verification code (in-memory only, never stored or passed into confirmation summary)
  const code = ref('')
  const codeError = ref('')

  // Display-only confirmation panel snapshot (no version, target, code, coordinates, or ctx)
  const confirming = shallowRef(null)

  // Non-reactive closure references (never wrapped in Vue proxies)
  let routeTarget = null
  let loadedCtx = null
  let verifiedTarget = null
  let confirmDraft = null
  let pendingNative = null
  let loadSeq = 0
  let opSeq = 0
  let nativeSeq = 0
  let postWriteSeq = 0
  let inPostWriteReload = false
  let pendingPostWrite = null
  let unloaded = false
  let scope = null

  function discardNativeCapture() {
    nativeSeq += 1
    pendingNative = null
  }

  function clearCheckInDraft() {
    location.value = null
    photo.value = ''
    note.value = ''
    exceptionMode.value = false
    reason.value = ''
    place.value = ''
    locationFailed.value = false
    photoFailed.value = false
    locating.value = false
    capturing.value = false
    formError.value = ''
  }

  function clearCode() {
    code.value = ''
    codeError.value = ''
  }

  function clearConfirm() {
    confirmDraft = null
    confirming.value = null
  }

  function applyNativeOutcome(kind, outcome) {
    if (kind === 'location') {
      if (outcome.ok) {
        location.value = outcome.value
        locationFailed.value = false
      } else {
        location.value = null
        locationFailed.value = true
        exceptionMode.value = true
      }
      formError.value = ''
      return
    }
    if (outcome.ok) {
      photo.value = outcome.value
      photoFailed.value = false
    } else if (!outcome.cancelled && !photo.value) {
      photoFailed.value = true
      exceptionMode.value = true
    }
    formError.value = ''
  }

  function reset(cause) {
    loadSeq += 1
    opSeq += 1
    loadedCtx = null
    verifiedTarget = null
    hasLoadedContext.value = false
    hasTarget.value = false
    detail.value = null
    resting.value = false
    terminalError.value = null
    invalidQuery.value = false
    startedSuccess.value = false
    notice.value = ''
    noticeTone.value = ''
    needsVerification.value = false
    submitting.value = false
    writeLocked.value = false
    clearConfirm()
    clearCode()
    clearCheckInDraft()
    if (!inPostWriteReload && !(cause === 'read-failed' && reloading.value)) {
      postWriteSeq += 1
      reloading.value = false
      pendingPostWrite = null
      rereadError.value = ''
    }
    if (pendingNative) {
      if (unloaded || Boolean(scope?.error?.value) || inPostWriteReload || pendingNative.resetsLeft <= 0) {
        discardNativeCapture()
      } else {
        pendingNative.resetsLeft -= 1
      }
    }
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    const myLoad = ++loadSeq
    const route = routeTarget
    if (!route) {
      discardNativeCapture()
      if (myLoad !== loadSeq || !ctx.current()) return
      invalidQuery.value = true
      return
    }
    let raw
    try {
      raw = await ctx.request(readStaffAppointment, {
        number: route.number,
        attempt_no: route.attempt_no,
      })
    } catch (err) {
      if (myLoad !== loadSeq || !ctx.current()) return
      discardNativeCapture()
      if (err?.statusCode === 404) {
        markReassigned()
        return
      }
      throw sanitizeLoadError(err)
    }
    if (myLoad !== loadSeq || !ctx.current()) return
    const projected = projectAppointment(raw, route)
    if (!projected) {
      discardNativeCapture()
      throw sanitizeLoadError(new Error('mismatch'))
    }
    if (myLoad !== loadSeq || !ctx.current()) return
    loadedCtx = ctx
    verifiedTarget = projected.target
    hasLoadedContext.value = true
    hasTarget.value = true
    detail.value = projected.view
    resting.value = ctx.role?.status === 4
    if (ctx.interrupted) {
      needsVerification.value = true
      noticeTone.value = 'warning'
      notice.value = '上次提交时离开了页面，请核对最新的到场和开工状态。'
    }

    if (pendingNative) {
      const sameAssignment = projected.target.number === pendingNative.number &&
        projected.target.attempt_no === pendingNative.attempt_no
      const sameVersion = projected.target.version === pendingNative.version
      const sameOwner = ctx.owner === pendingNative.owner &&
        ctx.role.role_version === pendingNative.role.role_version &&
        ctx.role.status === pendingNative.role.status
      const stillEligible = ctx.current() && isCheckInEligible(projected.view)
      if (!sameAssignment || !sameVersion || !sameOwner || !stillEligible) {
        discardNativeCapture()
        return
      }
      const snap = pendingNative
      // 返回前台会重新读取身份。只在本次服务、版本和身份都一致时接收未结束的原生回调。
      snap.role = ctx.role
      note.value = snap.draft.note
      location.value = snap.draft.location
      photo.value = snap.draft.photo
      exceptionMode.value = snap.draft.exceptionMode
      reason.value = snap.draft.reason
      place.value = snap.draft.place
      locationFailed.value = snap.draft.locationFailed
      photoFailed.value = snap.draft.photoFailed
      if (snap.settled) {
        pendingNative = null
        applyNativeOutcome(snap.kind, snap.result)
      } else {
        snap.resetsLeft = 0
        locating.value = snap.kind === 'location'
        capturing.value = snap.kind === 'photo'
      }
    }
  }

  onLoad(query => {
    routeTarget = parseRouteQuery(query)
  })

  onUnload(() => {
    unloaded = true
    discardNativeCapture()
  })

  scope = useStaffScope(reset, load)

  const ready = computed(() =>
    scope.ready.value &&
    !reloading.value &&
    !invalidQuery.value &&
    !terminalError.value &&
    !startedSuccess.value &&
    !!detail.value &&
    hasLoadedContext.value,
  )
  const loading = computed(() => scope.loading.value || reloading.value)
  const busy = computed(() => loading.value || submitting.value)
  const error = computed(() =>
    rereadError.value ||
    scope.error.value ||
    (invalidQuery.value ? '链接参数无效，请返回服务单详情重新打开' : '') ||
    (terminalError.value ? terminalError.value.description : ''),
  )
  const canRetry = computed(() =>
    !invalidQuery.value &&
    !terminalError.value &&
    !startedSuccess.value &&
    (!!scope.error.value || !!rereadError.value) &&
    scope.error.value !== DENIED_MESSAGE,
  )
  const phase = computed(() => {
    const row = detail.value
    if (!row) return ''
    if (row.status === 'pending_confirmation') return 'pending_confirmation'
    if (row.status === 'in_service') return 'in_service'
    if (row.arrival?.blocked) return 'blocked'
    if (!row.arrival || row.arrival.state === 'rejected') return 'checkin'
    if (row.arrival.state === 'pending') return 'pending'
    if (row.arrival.state === 'confirmed') return 'confirmed'
    return 'started_drift'
  })
  const missingItems = computed(() =>
    Object.freeze([!location.value ? '定位' : '', !photo.value ? '现场照片' : ''].filter(Boolean)),
  )
  const canMutate = computed(() =>
    ready.value && !busy.value && !writeLocked.value && !needsVerification.value && hasTarget.value,
  )
  const canCheckIn = computed(() => canMutate.value && phase.value === 'checkin')
  const canVerify = computed(() => canMutate.value && phase.value === 'confirmed')
  const canRecordContact = computed(() => canVerify.value)
  const canReportAbsence = computed(() => canVerify.value)

  function currentActiveContext() {
    const ctx = scope.current()
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !verifiedTarget) return null
    return ctx
  }

  function clearDraftInputsForTerminal(nextTerminal) {
    loadedCtx = null
    verifiedTarget = null
    hasLoadedContext.value = false
    hasTarget.value = false
    detail.value = null
    resting.value = false
    discardNativeCapture()
    clearConfirm()
    clearCode()
    clearCheckInDraft()
    terminalError.value = nextTerminal
  }

  function markReassigned() {
    clearDraftInputsForTerminal(Object.freeze({
      kind: 'empty',
      title: '安排已变更或失效',
      description: '本轮服务安排已改派、已变更或不存在，请返回服务单详情或工作台核对。',
    }))
  }

  async function runPostWriteReload(outcome) {
    const myPostWrite = ++postWriteSeq
    pendingPostWrite = outcome
    reloading.value = true
    rereadError.value = ''
    discardNativeCapture()
    let reloadPromise
    let syncFailed = false
    inPostWriteReload = true
    try {
      reloadPromise = scope.reload()
    } catch {
      syncFailed = true
    } finally {
      inPostWriteReload = false
    }
    if (!syncFailed) {
      try {
        await reloadPromise
      } catch {
        // Scope captures safe read errors.
      }
    }
    if (myPostWrite !== postWriteSeq) return
    const currentOutcome = pendingPostWrite
    pendingPostWrite = null
    reloading.value = false

    if (ready.value && loadedCtx && scope.current() === loadedCtx && verifiedTarget && detail.value) {
      const feedback = buildPostReloadFeedback(currentOutcome, detail.value, verifiedTarget.version)
      needsVerification.value = feedback.needsVerification
      noticeTone.value = feedback.tone
      notice.value = feedback.notice
      return
    }
    if (!terminalError.value && scope.error.value !== DENIED_MESSAGE) {
      pendingPostWrite = currentOutcome
      rereadError.value = '操作后暂时无法核对最新状态，未自动重试，请重新加载确认。'
    }
  }

  async function runNativeCapture(kind, invoke) {
    const ctx = currentActiveContext()
    if (!ctx || !canCheckIn.value || busy.value || locating.value || capturing.value || confirming.value) {
      return false
    }
    if (pendingNative) return false
    const token = ++nativeSeq
    const snap = {
      token,
      kind,
      owner: ctx.owner,
      role: ctx.role,
      number: verifiedTarget.number,
      attempt_no: verifiedTarget.attempt_no,
      version: verifiedTarget.version,
      resetsLeft: 2,
      settled: false,
      result: null,
      draft: {
        note: note.value,
        location: location.value ? Object.freeze({ lat: location.value.lat, lng: location.value.lng }) : null,
        photo: photo.value,
        exceptionMode: exceptionMode.value,
        reason: reason.value,
        place: place.value,
        locationFailed: locationFailed.value,
        photoFailed: photoFailed.value,
      },
    }
    pendingNative = snap
    if (kind === 'location') locating.value = true
    else capturing.value = true
    formError.value = ''

    const outcome = await invoke()

    if (!pendingNative || pendingNative.token !== token || unloaded) {
      return false
    }
    const activeCtx = scope.current()
    if (!activeCtx) {
      if (scope.error.value) {
        pendingNative = null
        return false
      }
      snap.settled = true
      snap.result = outcome
      return false
    }
    const matches = activeCtx === loadedCtx &&
      activeCtx.current() &&
      activeCtx.owner === snap.owner &&
      activeCtx.role === snap.role &&
      verifiedTarget !== null &&
      verifiedTarget.number === snap.number &&
      verifiedTarget.attempt_no === snap.attempt_no &&
      verifiedTarget.version === snap.version &&
      isCheckInEligible(detail.value)
    pendingNative = null
    locating.value = false
    capturing.value = false
    if (!matches) return false
    applyNativeOutcome(kind, outcome)
    return outcome.ok
  }

  function locate() {
    return runNativeCapture('location', async () => {
      if (typeof uni === 'undefined' || typeof uni.getLocation !== 'function') {
        return { ok: false, cancelled: false }
      }
      try {
        const res = await uni.getLocation({ type: 'gcj02' })
        const lat = res?.latitude
        const lng = res?.longitude
        if (!isValidCoords(lat, lng)) return { ok: false, cancelled: false }
        return { ok: true, value: Object.freeze({ lat, lng }) }
      } catch {
        return { ok: false, cancelled: false }
      }
    })
  }

  function capturePhoto() {
    return runNativeCapture('photo', async () => {
      if (typeof uni === 'undefined' || typeof uni.chooseMedia !== 'function') {
        return { ok: false, cancelled: false }
      }
      try {
        const res = await uni.chooseMedia({
          count: 1,
          mediaType: ['image'],
          sourceType: ['camera'],
        })
        const path = res?.tempFiles?.[0]?.tempFilePath
        if (!isValidPhotoPath(path)) return { ok: false, cancelled: false }
        return { ok: true, value: path }
      } catch (err) {
        const cancelled = /cancel/i.test(String(err?.errMsg || ''))
        return { ok: false, cancelled }
      }
    })
  }

  function clearLocation() {
    if (!canCheckIn.value || locating.value || confirming.value) return false
    location.value = null
    locationFailed.value = false
    formError.value = ''
    return true
  }

  function clearPhoto() {
    if (!canCheckIn.value || capturing.value || confirming.value) return false
    photo.value = ''
    photoFailed.value = false
    formError.value = ''
    return true
  }

  function editNote(value) {
    if (!canCheckIn.value || confirming.value) return false
    note.value = String(value ?? '')
    formError.value = ''
    return true
  }

  function toggleException() {
    if (!canCheckIn.value || confirming.value) return false
    exceptionMode.value = !exceptionMode.value
    formError.value = ''
    return true
  }

  function selectReason(value) {
    if (!canCheckIn.value || confirming.value) return false
    if (typeof value !== 'string' || !REASON_OPTIONS.includes(value)) return false
    reason.value = value
    formError.value = ''
    return true
  }

  function editReason(value) {
    if (!canCheckIn.value || confirming.value) return false
    reason.value = String(value ?? '')
    formError.value = ''
    return true
  }

  function editPlace(value) {
    if (!canCheckIn.value || confirming.value) return false
    place.value = String(value ?? '')
    formError.value = ''
    return true
  }

  function editCode(value) {
    if (!canVerify.value || confirming.value) {
      clearCode()
      return false
    }
    code.value = String(value ?? '').trim()
    codeError.value = ''
    return true
  }

  function openCheckInConfirm() {
    const ctx = currentActiveContext()
    if (!ctx || !canCheckIn.value || confirming.value) return false
    if (!nonNegativeInt(verifiedTarget.version) || verifiedTarget.version >= Number.MAX_SAFE_INTEGER) return false
    if (locating.value) {
      formError.value = '请等待定位结果'
      return false
    }
    if (capturing.value) {
      formError.value = '请等待拍照结果'
      return false
    }
    const trimmedNote = note.value.trim()
    if (!trimmedNote || NOTE_CONTROL_CHAR.test(trimmedNote)) {
      formError.value = '请填写到场位置及现场情况'
      return false
    }
    const loc = location.value
    if (loc !== null && !isValidCoords(loc.lat, loc.lng)) {
      location.value = null
      formError.value = '定位信息无效，请重新定位或使用异常签到'
      return false
    }
    const currentPhoto = photo.value
    if (currentPhoto && !isValidPhotoPath(currentPhoto)) {
      photo.value = ''
      formError.value = '照片路径无效，请重新拍摄或使用异常签到'
      return false
    }
    const missing = []
    if (loc === null) missing.push('定位')
    if (!currentPhoto) missing.push('现场照片')
    const hasMissing = missing.length > 0
    let trimmedReason = null
    let trimmedPlace = null
    if (hasMissing) {
      if (!exceptionMode.value) {
        formError.value = '缺少' + missing.join('、') + '，请补齐或展开下方「禁拍或定位失败」异常签到'
        return false
      }
      trimmedReason = reason.value.trim()
      if (!trimmedReason || CONTROL_CHAR.test(trimmedReason)) {
        formError.value = '请选择或填写异常原因'
        return false
      }
      trimmedPlace = place.value.trim()
      if (!trimmedPlace || CONTROL_CHAR.test(trimmedPlace)) {
        formError.value = '请填写实际所在地点'
        return false
      }
    }

    formError.value = ''
    const payload = Object.freeze({
      note: trimmedNote,
      location: loc !== null ? Object.freeze({ lat: loc.lat, lng: loc.lng }) : null,
      photo: currentPhoto || null,
      reason: hasMissing ? trimmedReason : null,
      place: hasMissing ? trimmedPlace : null,
    })
    const actionKind = hasMissing ? 'checkin_exception' : 'checkin_normal'
    const items = [
      Object.freeze({ label: '到场凭证', value: hasMissing ? '缺失' + missing.join('、') : '已取得定位与现场照片' }),
      Object.freeze({ label: '到场说明', value: trimmedNote }),
    ]
    if (hasMissing) {
      items.push(Object.freeze({ label: '异常原因', value: trimmedReason }))
      items.push(Object.freeze({ label: '所在地点', value: trimmedPlace }))
    }
    confirmDraft = Object.freeze({
      kind: actionKind,
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      target: verifiedTarget,
      loadSeq,
      payload,
    })
    confirming.value = Object.freeze({
      kind: actionKind,
      title: hasMissing ? '确认提交异常签到' : '确认到场签到',
      confirmLabel: hasMissing ? '确认提交异常签到' : '确认签到',
      cancelLabel: '返回核对',
      warning: hasMissing
        ? '提交后由客服核实实际到场时间，核实通过后仍须输入 6 位验证码开始服务。'
        : '签到仅记录到场，不会立即开始服务计时。',
      items: Object.freeze(items),
    })
    return true
  }

  function openContactConfirm(result) {
    if (!CONTACT_VALUE_SET.has(result)) return false
    const ctx = currentActiveContext()
    if (!ctx || !canRecordContact.value || confirming.value) return false
    if (!nonNegativeInt(verifiedTarget.version) || verifiedTarget.version >= Number.MAX_SAFE_INTEGER) return false
    const label = result === 'reached' ? '已联系上' : '未联系上'
    confirmDraft = Object.freeze({
      kind: 'contact',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      target: verifiedTarget,
      loadSeq,
      contactResult: result,
    })
    confirming.value = Object.freeze({
      kind: 'contact',
      title: '确认登记联系结果',
      confirmLabel: '确认登记',
      cancelLabel: '取消',
      warning: '请确保本次登记如实反映与本单联系人的联系情况。',
      items: Object.freeze([
        Object.freeze({ label: '联系结果', value: label }),
        Object.freeze({ label: '服务对象', value: detail.value.patient }),
      ]),
    })
    return true
  }

  function openAbsenceConfirm() {
    const ctx = currentActiveContext()
    if (!ctx || !canReportAbsence.value || confirming.value) return false
    if (!nonNegativeInt(verifiedTarget.version) || verifiedTarget.version >= Number.MAX_SAFE_INTEGER) return false
    const items = [
      Object.freeze({ label: '上报事项', value: '联系不上用户' }),
      Object.freeze({ label: '服务对象', value: detail.value.patient }),
    ]
    if (detail.value.arrival?.reportAtText) {
      items.push(Object.freeze({ label: '平台参考时间', value: detail.value.arrival.reportAtText }))
    }
    confirmDraft = Object.freeze({
      kind: 'absence',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      target: verifiedTarget,
      loadSeq,
    })
    confirming.value = Object.freeze({
      kind: 'absence',
      title: '确认上报联系不上用户',
      confirmLabel: '确认上报',
      cancelLabel: '取消',
      warning: '请确认已尝试联系本单联系人并按需登记联系结果；提交后由平台核实处理，期间不开始服务计时。',
      items: Object.freeze(items),
    })
    return true
  }

  function openStartConfirm() {
    const ctx = currentActiveContext()
    if (!ctx || !canVerify.value || confirming.value) return false
    if (!nonNegativeInt(verifiedTarget.version) || verifiedTarget.version >= Number.MAX_SAFE_INTEGER) return false
    const trimmed = code.value.trim()
    if (!START_CODE.test(trimmed)) {
      codeError.value = '请输入完整的 6 位数字验证码'
      return false
    }
    codeError.value = ''
    confirmDraft = Object.freeze({
      kind: 'start',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      target: verifiedTarget,
      loadSeq,
      code: trimmed,
    })
    // Never place the verification code into the reactive confirmation view object.
    confirming.value = Object.freeze({
      kind: 'start',
      title: '确认验证并开始服务',
      confirmLabel: '确认开始服务',
      cancelLabel: '返回核对',
      warning: '请确认已与下单人核对本单 6 位验证码。验证通过后将正式开始服务计时，并返回服务单详情。',
      items: Object.freeze([
        Object.freeze({ label: '服务项目', value: detail.value.service }),
        Object.freeze({ label: '服务对象', value: detail.value.patient }),
      ]),
    })
    return true
  }

  function cancelConfirm() {
    if (submitting.value || !confirming.value) return false
    clearConfirm()
    return true
  }

  async function confirmAction() {
    const draft = confirmDraft
    const ctx = currentActiveContext()
    if (!draft || !ctx || ctx !== draft.ctx || ctx.owner !== draft.owner || ctx.role !== draft.role) {
      clearConfirm()
      return false
    }
    if (draft.loadSeq !== loadSeq || verifiedTarget !== draft.target || !routeTarget) {
      clearConfirm()
      return false
    }
    if (draft.target.number !== routeTarget.number || draft.target.attempt_no !== routeTarget.attempt_no) {
      clearConfirm()
      return false
    }
    if (!nonNegativeInt(draft.target.version) || draft.target.version >= Number.MAX_SAFE_INTEGER) {
      clearConfirm()
      return false
    }
    if (busy.value || writeLocked.value || needsVerification.value || locating.value || capturing.value) {
      clearConfirm()
      return false
    }

    const isCheckIn = draft.kind === 'checkin_normal' || draft.kind === 'checkin_exception'
    if (isCheckIn) {
      if (!isCheckInEligible(detail.value)) {
        clearConfirm()
        return false
      }
      const loc = location.value
      const sameLoc = (loc === null && draft.payload.location === null) ||
        (loc !== null && draft.payload.location !== null &&
          loc.lat === draft.payload.location.lat && loc.lng === draft.payload.location.lng)
      const samePhoto = (photo.value || null) === draft.payload.photo
      const sameNote = note.value.trim() === draft.payload.note
      const sameReason = draft.kind === 'checkin_exception'
        ? reason.value.trim() === draft.payload.reason && place.value.trim() === draft.payload.place && exceptionMode.value
        : true
      if (!sameLoc || !samePhoto || !sameNote || !sameReason) {
        clearConfirm()
        formError.value = '到场信息已修改，请重新确认后再提交'
        return false
      }
    } else if (draft.kind === 'contact' || draft.kind === 'absence') {
      if (!isConfirmedEligible(detail.value)) {
        clearConfirm()
        return false
      }
    } else if (draft.kind === 'start') {
      if (!isConfirmedEligible(detail.value) || code.value.trim() !== draft.code || !START_CODE.test(draft.code)) {
        clearConfirm()
        return false
      }
    } else {
      clearConfirm()
      return false
    }

    const target = draft.target
    const actionKind = draft.kind
    const submittedCode = draft.kind === 'start' ? draft.code : ''
    const expectedStatus = actionKind === 'start' ? 'in_service' : 'scheduled'
    const expectedState = actionKind === 'start'
      ? 'started'
      : actionKind === 'checkin_exception'
        ? 'pending'
        : 'confirmed'
    const myOp = ++opSeq
    const myLoad = loadSeq

    clearConfirm()
    notice.value = ''
    noticeTone.value = ''
    formError.value = ''
    if (actionKind === 'start') clearCode()
    submitting.value = true
    writeLocked.value = true
    verifiedTarget = null
    hasTarget.value = false

    const stillCurrent = () =>
      myOp === opSeq &&
      myLoad === loadSeq &&
      ctx === loadedCtx &&
      scope.current() === ctx &&
      ctx.current() &&
      ctx.owner === draft.owner &&
      ctx.role === draft.role

    try {
      let receipt
      if (isCheckIn) {
        receipt = await ctx.write(checkInStaffAppointment, target, draft.payload)
      } else if (actionKind === 'contact') {
        receipt = await ctx.write(recordStaffContact, target, draft.contactResult)
      } else if (actionKind === 'absence') {
        receipt = await ctx.write(reportStaffAbsence, target)
      } else {
        receipt = await ctx.write(startStaffAppointment, target, submittedCode)
      }
      if (!stillCurrent()) return false
      if (!isVerifiedReceipt(receipt, target, expectedStatus, expectedState)) {
        await runPostWriteReload({ action: actionKind, kind: 'ambiguous' })
        return false
      }
      if (actionKind === 'start') {
        discardNativeCapture()
        clearCheckInDraft()
        clearCode()
        detail.value = null
        resting.value = false
        hasLoadedContext.value = false
        loadedCtx = null
        startedSuccess.value = true
        showToast('已验证并开始服务')
        returnToCaller(routeTarget)
        return true
      }
      clearCheckInDraft()
      await runPostWriteReload({
        action: actionKind,
        kind: 'saved',
        receiptVersion: receipt.version,
        expectedState,
        contactResult: draft.contactResult,
      })
      return true
    } catch (err) {
      if (!stillCurrent()) return false
      if (actionKind === 'start' && err?.statusCode === 422 && err?.code === 'invalid_start_code') {
        verifiedTarget = target
        hasTarget.value = true
        writeLocked.value = false
        codeError.value = '验证码不正确或已失效，请与下单人核对后重新输入 6 位验证码'
        return false
      }
      if (isAuthOrRoleError(err)) {
        clearDraftInputsForTerminal(
          scope.error.value === DENIED_MESSAGE
            ? null
            : Object.freeze({
                kind: 'lock',
                title: '身份状态已变化',
                description: '当前服务人员身份或登录状态已变化，请返回工作台重新进入。',
              }),
        )
        return false
      }
      if (err?.statusCode === 404) {
        markReassigned()
        return false
      }
      const kind = err?.statusCode === 409
        ? 'conflict'
        : err?.code === 'confirmation_required'
          ? 'session_refreshed'
          : (err?.statusCode === 400 || err?.statusCode === 422)
            ? 'rejected'
            : 'ambiguous'
      await runPostWriteReload({ action: actionKind, kind })
      return false
    } finally {
      if (myOp === opSeq && myLoad === loadSeq) submitting.value = false
    }
  }

  function acknowledgeVerification() {
    if (!currentActiveContext() || !ready.value || busy.value || !needsVerification.value) return false
    loadedCtx.acknowledge()
    needsVerification.value = false
    notice.value = ''
    noticeTone.value = ''
    return true
  }

  function reload() {
    if (submitting.value || scope.loading.value || reloading.value || invalidQuery.value) {
      return Promise.resolve()
    }
    discardNativeCapture()
    rereadError.value = ''
    if (pendingPostWrite) return runPostWriteReload(pendingPostWrite)
    return scope.reload()
  }

  function goBack() {
    discardNativeCapture()
    return returnToCaller(routeTarget)
  }

  return {
    ready,
    loading,
    busy,
    error,
    invalidQuery,
    terminalError,
    canRetry,
    detail,
    phase,
    resting,
    notice,
    noticeTone,
    needsVerification,
    startedSuccess,
    location,
    photo,
    note,
    exceptionMode,
    reason,
    place,
    locationFailed,
    photoFailed,
    locating,
    capturing,
    missingItems,
    formError,
    code,
    codeError,
    submitting,
    confirming,
    canCheckIn,
    canVerify,
    canRecordContact,
    canReportAbsence,
    reasonOptions: REASON_OPTIONS,
    contactOptions: CONTACT_OPTIONS,
    locate,
    clearLocation,
    capturePhoto,
    clearPhoto,
    editNote,
    toggleException,
    selectReason,
    editReason,
    editPlace,
    editCode,
    clearCode,
    openCheckInConfirm,
    openContactConfirm,
    openAbsenceConfirm,
    openStartConfirm,
    cancelConfirm,
    confirmAction,
    acknowledgeVerification,
    reload,
    goBack,
  }
}
