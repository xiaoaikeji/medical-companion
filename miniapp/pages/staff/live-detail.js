import { computed, ref, shallowRef } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { useStaffScope } from './live-scope.js'
import { readStaffInvitation, readStaffAppointment, answerStaffInvitation } from '@/request/staff-orders.js'
import { localTime, money } from '@/utils/format.js'

const BUSINESS_NUMBER = /^[0-9]{12}$/
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const MASKED_PATIENT = /^\p{L}?\uFF0A\uFF0A$/u
const WORKBENCH_ROUTE = 'pages/staff/home'

export const DECLINE_REASONS = Object.freeze([
  Object.freeze({ value: 'time', label: '时间冲突' }),
  Object.freeze({ value: 'travel', label: '距离过远' }),
  Object.freeze({ value: 'personal', label: '临时有事' }),
  Object.freeze({ value: 'other', label: '其他原因' }),
])
const DECLINE_REASON_SET = new Set(['time', 'travel', 'personal', 'other'])

const STATUS_META = {
  pending_confirmation: { label: '待确认', tone: 'pending' },
  scheduled: { label: '待服务', tone: 'scheduled' },
  in_service: { label: '服务中', tone: 'active' },
}
const ARRIVAL_META = {
  pending: { label: '客服核实中', tone: 'warning' },
  rejected: { label: '核实未通过', tone: 'danger' },
  confirmed: { label: '已确认到场', tone: 'success' },
  started: { label: '已验证开始', tone: 'success' },
}
const ROLE_ERROR_CODES = new Set(['role_changed', 'role_unavailable', 'staff_unavailable'])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (obj, key) => Object.prototype.hasOwnProperty.call(obj, key)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const isText = value => typeof value === 'string' && value.trim().length > 0 && !CONTROL_CHAR.test(value)
// Booking place fields may be multiline: CRLF becomes LF, and LF is the only control character kept.
const PLACE_CONTROL_CHAR = /[\u0000-\u0009\u000B-\u001F\u007F-\u009F]/
const normalizePlace = value => typeof value === 'string' ? value.replace(/\r\n/g, '\n') : value
const isNullablePlace = value => value === null ||
  (typeof value === 'string' && value.trim().length > 0 && !PLACE_CONTROL_CHAR.test(value))

function parseIsoMs(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return null
  const ms = Date.parse(value)
  return Number.isFinite(ms) && ms > 0 && new Date(ms).toISOString() === value ? ms : null
}

function parseRouteQuery(query) {
  if (!isRecord(query)) return null
  const keys = Object.keys(query)
  if (keys.length !== 3 || !hasOwn(query, 'kind') || !hasOwn(query, 'no') || !hasOwn(query, 'attempt')) {
    return null
  }
  const { kind, no, attempt } = query
  if (kind !== 'invitation' && kind !== 'appointment') return null
  if (typeof no !== 'string' || !BUSINESS_NUMBER.test(no)) return null
  if (typeof attempt !== 'string' || !BUSINESS_NUMBER.test(attempt)) return null
  return Object.freeze({ kind, number: no, attempt_no: attempt })
}

function formatCommission(raw) {
  if (raw === null) return null
  if (!isRecord(raw) || !['cents', 'mode', 'rate_bps', 'settle_days'].every(k => hasOwn(raw, k))) {
    return undefined
  }
  if (!nonNegativeInt(raw.cents)) return undefined
  if (raw.settle_days !== null && !nonNegativeInt(raw.settle_days)) return undefined
  let ruleText = ''
  if (raw.mode === 'fixed') {
    if (raw.rate_bps !== null) return undefined
    ruleText = '按单固定计佣'
  } else if (raw.mode === 'rate') {
    if (!nonNegativeInt(raw.rate_bps) || raw.rate_bps > 10000) return undefined
    const pct = (raw.rate_bps / 100).toFixed(2).replace(/\.?0+$/, '')
    ruleText = '按比例计佣（' + pct + '%）'
  } else {
    return undefined
  }
  const settleText = raw.settle_days === null
    ? ''
    : raw.settle_days === 0
      ? '完单后按规则结算'
      : '预计完单后 ' + raw.settle_days + ' 天结算'
  return Object.freeze({
    amountText: money(raw.cents),
    ruleText,
    settleText,
  })
}

function projectInvitationView(raw, expected) {
  if (!isRecord(raw)) return null
  if (raw.number !== expected.number || raw.attempt_no !== expected.attempt_no || !nonNegativeInt(raw.version)) {
    return null
  }
  const startMs = parseIsoMs(raw.start_at)
  const deadlineMs = parseIsoMs(raw.deadline)
  const hospital = normalizePlace(raw.hospital)
  if (!isText(raw.service) || startMs === null || deadlineMs === null || !isText(raw.area) || !isNullablePlace(hospital)) {
    return null
  }
  if (typeof raw.patient !== 'string' || !MASKED_PATIENT.test(raw.patient)) return null
  const commission = formatCommission(raw.commission)
  if (commission === undefined) return null
  return {
    target: Object.freeze({ number: raw.number, attempt_no: raw.attempt_no, version: raw.version }),
    view: Object.freeze({
      kind: 'invitation',
      number: raw.number,
      attemptNo: raw.attempt_no,
      service: raw.service,
      startAtText: localTime(startMs),
      area: raw.area,
      hospital,
      patient: raw.patient,
      deadlineMs,
      deadlineText: localTime(deadlineMs),
      commission,
    }),
  }
}

function projectAppointmentView(raw, expected) {
  if (!isRecord(raw)) return null
  if (raw.number !== expected.number || raw.attempt_no !== expected.attempt_no || !nonNegativeInt(raw.version)) {
    return null
  }
  if (typeof raw.status !== 'string' || !hasOwn(STATUS_META, raw.status)) return null
  const startMs = parseIsoMs(raw.start_at)
  const hospital = normalizePlace(raw.hospital)
  if (!isText(raw.service) || startMs === null || !isText(raw.area) || !isNullablePlace(hospital)) {
    return null
  }
  if (!isText(raw.patient) || !isRecord(raw.contact) || !isText(raw.contact.name) || !isText(raw.contact.phone)) {
    return null
  }
  const address = normalizePlace(raw.address)
  if (!isNullablePlace(address)) return null
  const startedMs = raw.started_at === null ? null : parseIsoMs(raw.started_at)
  if (raw.started_at !== null && startedMs === null) return null
  if (typeof raw.feedback_required !== 'boolean') return null

  const hasRemark = hasOwn(raw, 'remark')
  if (hasRemark && (!isText(raw.remark) || Array.from(raw.remark).length > 300)) return null
  const remark = hasRemark ? raw.remark : ''

  let arrival = null
  let arrivalLabel = '未签到'
  let arrivalTone = 'muted'
  if (raw.arrival !== null) {
    if (!isRecord(raw.arrival) || typeof raw.arrival.state !== 'string' || !hasOwn(ARRIVAL_META, raw.arrival.state)) {
      return null
    }
    if (typeof raw.arrival.blocked !== 'boolean') return null
    const arrivedMs = raw.arrival.arrived_at === null ? null : parseIsoMs(raw.arrival.arrived_at)
    if (raw.arrival.arrived_at !== null && arrivedMs === null) return null
    const reportMs = raw.arrival.report_at === null ? null : parseIsoMs(raw.arrival.report_at)
    if (raw.arrival.report_at !== null && reportMs === null) return null
    if (raw.arrival.late_minutes !== null && !nonNegativeInt(raw.arrival.late_minutes)) return null
    const lateText = raw.arrival.late_minutes === null
      ? ''
      : raw.arrival.late_minutes === 0
        ? '准时到场'
        : '较预约晚 ' + raw.arrival.late_minutes + ' 分钟'
    arrival = Object.freeze({
      state: raw.arrival.state,
      arrivedAtText: arrivedMs !== null ? localTime(arrivedMs) : '',
      lateMinutes: raw.arrival.late_minutes,
      lateText,
      reportAtText: reportMs !== null ? localTime(reportMs) : '',
      blocked: raw.arrival.blocked,
    })
    arrivalLabel = ARRIVAL_META[raw.arrival.state].label
    arrivalTone = ARRIVAL_META[raw.arrival.state].tone
  }

  let statusHint = ''
  if (raw.status === 'pending_confirmation') {
    statusHint = '订单待确认，请留意平台确认与最新安排，暂未开始服务'
  } else if (raw.status === 'scheduled') {
    if (arrival?.blocked) statusHint = '当前到场流程受限，请联系客服核实后再处理'
    else if (!arrival) statusHint = '尚未到场签到，请按预约时间提前准备并到场'
    else if (arrival.state === 'pending') statusHint = '到场签到待客服核实，核实通过后再开始服务'
    else if (arrival.state === 'rejected') statusHint = '到场签到未通过核实，请核对现场情况或联系客服'
    else if (arrival.state === 'confirmed') statusHint = '已确认到场，请按流程核对后开始服务'
    else statusHint = '已记录开始核验，请以当前订单状态为准'
  } else {
    statusHint = (startedMs !== null ? '服务进行中，已于 ' + localTime(startedMs) + ' 开始' : '服务进行中') +
      (raw.feedback_required ? '，本单需提交服务反馈' : '')
  }

  return Object.freeze({
    kind: 'appointment',
    number: raw.number,
    attemptNo: raw.attempt_no,
    status: raw.status,
    statusLabel: STATUS_META[raw.status].label,
    statusTone: STATUS_META[raw.status].tone,
    statusHint,
    service: raw.service,
    startAtText: localTime(startMs),
    area: raw.area,
    hospital,
    patient: raw.patient,
    contact: Object.freeze({ name: raw.contact.name, phone: raw.contact.phone }),
    address,
    remark,
    arrival,
    arrivalLabel,
    arrivalTone,
    startedAtText: startedMs !== null ? localTime(startedMs) : '',
    feedbackRequired: raw.feedback_required,
  })
}

function formatRemaining(deadlineMs, nowMs) {
  const remainingMs = deadlineMs - nowMs
  if (!Number.isFinite(remainingMs) || remainingMs <= 0) {
    return { expired: true, label: '已截止', urgent: true }
  }
  const seconds = Math.ceil(remainingMs / 1000)
  const pad = n => String(n).padStart(2, '0')
  let label = ''
  if (seconds >= 3600) {
    const h = Math.floor(seconds / 3600)
    const m = Math.floor((seconds % 3600) / 60)
    const s = seconds % 60
    label = '剩余 ' + pad(h) + ':' + pad(m) + ':' + pad(s)
  } else {
    const m = Math.floor(seconds / 60)
    const s = seconds % 60
    label = '剩余 ' + pad(m) + ':' + pad(s)
  }
  return { expired: false, label, urgent: seconds <= 300 }
}

function sanitizeLoadError(err, kind) {
  let message = '暂时无法读取本轮服务信息，请重新加载或返回工作台'
  if (ROLE_ERROR_CODES.has(err?.code) || err?.stage === 'session' || err?.appDisabled) {
    message = '当前服务人员身份或登录状态已变化，请返回工作台重新进入'
  } else if (err?.statusCode === 403) {
    message = '当前身份无权查看本条安排，请返回工作台核对'
  } else if (err?.statusCode === 404) {
    message = kind === 'invitation'
      ? '该邀请已失效、已处理或不存在，请返回工作台查看最新列表'
      : '当前服务安排不存在或已变更，请返回工作台查看最新列表'
  } else if (err?.statusCode === 409) {
    message = '本轮服务状态已变化，请重新加载或返回工作台查看'
  }
  const wrapped = new Error(message)
  if (err?.statusCode !== undefined) wrapped.statusCode = err.statusCode
  if (err?.code !== undefined) wrapped.code = err.code
  if (err?.stage !== undefined) wrapped.stage = err.stage
  if (err?.appDisabled !== undefined) wrapped.appDisabled = err.appDisabled
  return wrapped
}

function isVerifiedAnswerReceipt(receipt, target, expectedResult) {
  return isRecord(receipt) &&
    receipt.number === target.number &&
    receipt.attempt_no === target.attempt_no &&
    positiveInt(receipt.version) &&
    receipt.version > target.version &&
    receipt.result === expectedResult
}

function redirectWorkbench() {
  if (typeof uni === 'undefined') return
  if (typeof uni.redirectTo === 'function') {
    uni.redirectTo({
      url: '/' + WORKBENCH_ROUTE,
      fail() {
        if (typeof uni.switchTab === 'function') uni.switchTab({ url: '/pages/index/index' })
      },
    })
  } else if (typeof uni.switchTab === 'function') {
    uni.switchTab({ url: '/pages/index/index' })
  }
}

function returnToWorkbench() {
  if (typeof uni === 'undefined') return false
  const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
  if (Array.isArray(pages) && pages.length > 1) {
    for (let i = pages.length - 2; i >= 0; i -= 1) {
      if (pages[i]?.route === WORKBENCH_ROUTE && typeof uni.navigateBack === 'function') {
        uni.navigateBack({ delta: pages.length - 1 - i, fail: redirectWorkbench })
        return true
      }
    }
  }
  redirectWorkbench()
  return true
}

export function useLiveStaffDetail() {
  const kind = ref('')
  const invalidQuery = ref(false)
  const detail = shallowRef(null)
  const resting = ref(false)
  const nowMs = ref(Date.now())
  const notice = ref('')
  const noticeTone = ref('')
  const terminalError = shallowRef(null)
  const submittedResult = ref('')
  const confirming = ref('')
  const declineReason = ref('')
  const declineError = ref('')
  const submitting = ref(false)
  const opening = ref(false)
  const writeLocked = ref(false)

  let routeTarget = null
  let loadedCtx = null
  let verifiedTarget = null
  let confirmDraft = null
  let loadSeq = 0
  let opSeq = 0
  let timer = null

  function stopTimer() {
    if (timer !== null) {
      clearInterval(timer)
      timer = null
    }
  }

  function clearConfirmState() {
    confirming.value = ''
    confirmDraft = null
    declineReason.value = ''
    declineError.value = ''
  }

  function startTimer() {
    stopTimer()
    nowMs.value = Date.now()
    if (detail.value?.kind !== 'invitation' || nowMs.value >= detail.value.deadlineMs) return
    timer = setInterval(() => {
      nowMs.value = Date.now()
      if (!detail.value || detail.value.kind !== 'invitation' || nowMs.value >= detail.value.deadlineMs) {
        stopTimer()
        if (confirming.value) {
          clearConfirmState()
          notice.value = '邀请已过截止时间，无法再提交回复，请返回工作台查看最新安排。'
          noticeTone.value = 'warning'
        }
      }
    }, 1000)
  }

  function reset() {
    opening.value = false
    loadSeq += 1
    opSeq += 1
    stopTimer()
    loadedCtx = null
    verifiedTarget = null
    confirmDraft = null
    invalidQuery.value = false
    detail.value = null
    resting.value = false
    notice.value = ''
    noticeTone.value = ''
    terminalError.value = null
    submittedResult.value = ''
    confirming.value = ''
    declineReason.value = ''
    declineError.value = ''
    submitting.value = false
    writeLocked.value = false
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    const myLoad = ++loadSeq
    const route = routeTarget
    if (!route) {
      if (myLoad !== loadSeq || !ctx.current()) return
      invalidQuery.value = true
      return
    }
    let raw
    try {
      raw = await ctx.request(
        route.kind === 'invitation' ? readStaffInvitation : readStaffAppointment,
        { number: route.number, attempt_no: route.attempt_no },
      )
    } catch (err) {
      throw sanitizeLoadError(err, route.kind)
    }
    if (myLoad !== loadSeq || !ctx.current()) return

    if (route.kind === 'invitation') {
      const projected = projectInvitationView(raw, route)
      if (!projected) throw sanitizeLoadError(new Error('mismatch'), 'invitation')
      if (myLoad !== loadSeq || !ctx.current()) return
      loadedCtx = ctx
      verifiedTarget = projected.target
      detail.value = projected.view
      resting.value = ctx.role?.status === 4
      nowMs.value = Date.now()
      startTimer()
      return
    }

    const projected = projectAppointmentView(raw, route)
    if (!projected) throw sanitizeLoadError(new Error('mismatch'), 'appointment')
    if (myLoad !== loadSeq || !ctx.current()) return
    loadedCtx = ctx
    verifiedTarget = null
    detail.value = projected
    resting.value = ctx.role?.status === 4
  }

  onLoad(query => {
    routeTarget = parseRouteQuery(query)
    kind.value = routeTarget ? routeTarget.kind : ''
  })

  const scope = useStaffScope(reset, load)

  const deadlineInfo = computed(() =>
    detail.value?.kind === 'invitation' ? formatRemaining(detail.value.deadlineMs, nowMs.value) : null,
  )
  const expired = computed(() => !!deadlineInfo.value?.expired)
  const deadlineLabel = computed(() => (deadlineInfo.value ? deadlineInfo.value.label : ''))
  const deadlineUrgent = computed(() => !!deadlineInfo.value?.urgent)
  const ready = computed(() =>
    scope.ready.value && !invalidQuery.value && !terminalError.value && !submittedResult.value && !!detail.value,
  )
  const loading = computed(() => scope.loading.value)
  const error = computed(() =>
    scope.error.value ||
    (invalidQuery.value ? '链接参数无效，请返回工作台重新打开' : '') ||
    (terminalError.value ? terminalError.value.description : ''),
  )
  const canRetry = computed(() =>
    !invalidQuery.value && !terminalError.value && !submittedResult.value && !!scope.error.value,
  )
  const busy = computed(() => scope.loading.value || submitting.value || opening.value)
  const canRespond = computed(() =>
    ready.value &&
    !loading.value &&
    !submitting.value &&
    !writeLocked.value &&
    !expired.value &&
    detail.value?.kind === 'invitation' &&
    !!verifiedTarget &&
    !!loadedCtx &&
    scope.current() === loadedCtx,
  )

  function openConfirm(decision) {
    nowMs.value = Date.now()
    if (decision !== 'accept' && decision !== 'decline') return false
    const ctx = scope.current()
    if (!ctx || ctx !== loadedCtx || !ctx.current()) return false
    if (submitting.value || writeLocked.value || confirming.value) return false
    if (detail.value?.kind !== 'invitation' || !verifiedTarget) return false
    if (!nonNegativeInt(verifiedTarget.version) || verifiedTarget.version >= Number.MAX_SAFE_INTEGER) return false
    if (nowMs.value >= detail.value.deadlineMs) {
      stopTimer()
      notice.value = '邀请已过截止时间，无法再提交回复，请返回工作台查看最新安排。'
      noticeTone.value = 'warning'
      return false
    }
    confirmDraft = Object.freeze({ decision, ctx, target: verifiedTarget, loadSeq })
    confirming.value = decision
    declineReason.value = ''
    declineError.value = ''
    return true
  }

  function openAccept() {
    return openConfirm('accept')
  }

  function openDecline() {
    return openConfirm('decline')
  }

  function pickDeclineReason(value) {
    if (submitting.value || confirming.value !== 'decline' || !DECLINE_REASON_SET.has(value)) return false
    declineReason.value = value
    declineError.value = ''
    return true
  }

  function cancelConfirm() {
    if (submitting.value || !confirming.value) return false
    clearConfirmState()
    return true
  }

  async function submitDecision() {
    nowMs.value = Date.now()
    const draft = confirmDraft
    const ctx = scope.current()
    if (!draft || !ctx || ctx !== loadedCtx || ctx !== draft.ctx || !ctx.current() || draft.loadSeq !== loadSeq) {
      clearConfirmState()
      return false
    }
    if (submitting.value || writeLocked.value || confirming.value !== draft.decision) return false
    if (detail.value?.kind !== 'invitation' || verifiedTarget !== draft.target || routeTarget?.kind !== 'invitation') {
      clearConfirmState()
      return false
    }
    if (draft.target.number !== routeTarget.number || draft.target.attempt_no !== routeTarget.attempt_no) {
      clearConfirmState()
      return false
    }
    if (!nonNegativeInt(draft.target.version) || draft.target.version >= Number.MAX_SAFE_INTEGER) {
      clearConfirmState()
      return false
    }
    if (nowMs.value >= detail.value.deadlineMs) {
      stopTimer()
      clearConfirmState()
      notice.value = '邀请已过截止时间，无法再提交回复，请返回工作台查看最新安排。'
      noticeTone.value = 'warning'
      return false
    }
    if (draft.decision === 'decline' && !DECLINE_REASON_SET.has(declineReason.value)) {
      declineError.value = '请选择拒接原因'
      return false
    }

    const decision = draft.decision
    const reason = decision === 'decline' ? declineReason.value : undefined
    const expectedResult = decision === 'accept' ? 'accepted' : 'declined'
    const target = draft.target
    const myOp = ++opSeq
    const myLoad = loadSeq
    clearConfirmState()
    notice.value = ''
    noticeTone.value = ''
    submitting.value = true
    writeLocked.value = true
    verifiedTarget = null

    try {
      const receipt = decision === 'accept'
        ? await ctx.request(answerStaffInvitation, target, 'accept')
        : await ctx.request(answerStaffInvitation, target, 'decline', reason)
      if (myOp !== opSeq || myLoad !== loadSeq || ctx !== loadedCtx || scope.current() !== ctx || !ctx.current()) {
        return false
      }
      if (!isVerifiedAnswerReceipt(receipt, target, expectedResult)) {
        notice.value = '回复结果未获确认，未自动重试。请先刷新核对最新状态或返回工作台查看。'
        noticeTone.value = 'warning'
        return false
      }
      stopTimer()
      detail.value = null
      resting.value = false
      submittedResult.value = expectedResult
      if (typeof uni !== 'undefined' && typeof uni.showToast === 'function') {
        uni.showToast({ title: expectedResult === 'accepted' ? '已接受邀请' : '已拒绝邀请', icon: 'none' })
      }
      returnToWorkbench()
      return true
    } catch (err) {
      if (myOp !== opSeq || myLoad !== loadSeq || ctx !== loadedCtx || scope.current() !== ctx || !ctx.current()) {
        return false
      }
      if (ROLE_ERROR_CODES.has(err?.code) || err?.stage === 'session' || err?.appDisabled) {
        stopTimer()
        detail.value = null
        resting.value = false
        terminalError.value = Object.freeze({
          kind: 'lock',
          title: '身份状态已变化',
          description: '当前服务人员身份或登录状态已变化，请返回工作台重新进入。',
        })
      } else if (err?.statusCode === 403) {
        stopTimer()
        detail.value = null
        resting.value = false
        terminalError.value = Object.freeze({
          kind: 'lock',
          title: '无权处理该邀请',
          description: '当前账号或身份无权处理本轮邀请，请返回工作台核对。',
        })
      } else if (err?.statusCode === 404) {
        stopTimer()
        detail.value = null
        resting.value = false
        terminalError.value = Object.freeze({
          kind: 'empty',
          title: '邀请已失效或已处理',
          description: '本轮邀请不存在、已撤回或已完成处理，请返回工作台查看最新列表。',
        })
      } else if (err?.statusCode === 409) {
        notice.value = '邀请状态或版本已变化，本次回复未生效，请刷新核对或返回工作台查看最新列表。'
        noticeTone.value = 'warning'
      } else if (err?.code === 'confirmation_required') {
        notice.value = '登录状态已刷新，本次操作未自动重发，请先刷新核对最新邀请状态。'
        noticeTone.value = 'warning'
      } else if (err?.statusCode === 400 || err?.statusCode === 422) {
        notice.value = '当前邀请暂不支持该回复操作，请刷新状态或返回工作台核对。'
        noticeTone.value = 'warning'
      } else {
        notice.value = '回复结果未获确认，未自动重试。请先刷新核对最新状态或返回工作台查看。'
        noticeTone.value = 'warning'
      }
      return false
    } finally {
      if (myOp === opSeq && myLoad === loadSeq && ctx === loadedCtx && ctx.current()) {
        submitting.value = false
      }
    }
  }

  function reload() {
    if (busy.value || invalidQuery.value) return Promise.resolve()
    return scope.reload()
  }

  function openTask(task) {
    const ctx = loadedCtx
    const row = detail.value
    if (busy.value || !ready.value || !ctx || scope.current() !== ctx || !ctx.current() ||
        row?.kind !== 'appointment') return false
    const allowed = task === 'leave' ? ['scheduled', 'pending_confirmation'].includes(row.status) :
      task === 'arrival' ? row.status === 'scheduled' : task === 'service' && row.status === 'in_service'
    if (!allowed) return false
    opening.value = true
    uni.navigateTo({
      url: '/pages/staff/' + task + '?no=' + row.number + '&attempt=' + row.attemptNo,
      fail() {
        if (ctx !== loadedCtx || !ctx.current()) return
        opening.value = false
        uni.showToast({ title: '页面未打开，请重试', icon: 'none' })
      },
    })
    return true
  }

  function goBack() {
    return returnToWorkbench()
  }

  return {
    kind,
    ready,
    loading,
    busy,
    error,
    invalidQuery,
    terminalError,
    canRetry,
    detail,
    expired,
    deadlineLabel,
    deadlineUrgent,
    canRespond,
    resting,
    notice,
    noticeTone,
    confirming,
    declineReason,
    declineError,
    declineOptions: DECLINE_REASONS,
    submittedResult,
    reload,
    openTask,
    goBack,
    openAccept,
    openDecline,
    pickDeclineReason,
    cancelConfirm,
    submitDecision,
  }
}
