import { computed, ref, shallowRef } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { useStaffScope } from './live-scope.js'
import {
  readStaffLeaves,
  previewStaffLeave,
  submitStaffLeave,
  withdrawStaffLeave,
  readStaffAvailability,
  changeStaffAvailability,
  requestStaffExit,
  readStaffExitResult,
} from '@/request/staff-leaves.js'
import { readStaffAppointment } from '@/request/staff-orders.js'
import { chinaOffset, day as DAY_MS, localTime, minute as MINUTE_MS } from '@/utils/format.js'

const BUSINESS_NUMBER = /^[0-9]{12}$/
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/
const TIME_RE = /^([01]\d|2[0-3]):([0-5]\d)$/
const UNSAFE_NOTE_RE = /(?:\d[\s-]*){7}|\u0000/
const CONTROL_CHAR_RE = /[\u0000-\u001F\u007F-\u009F]/
const MAX_REASON_LENGTH = 300
const ROLE_ERROR_CODES = new Set(['role_changed', 'role_unavailable', 'staff_unavailable'])
const SCOPE_DENIED_MESSAGE = '身份或权限已变化，请返回工作台'
const WORKBENCH_URL = '/pages/staff/home'
const EMPTY_LIST = Object.freeze([])

const AVAILABILITY_META = Object.freeze({
  1: Object.freeze({
    status: 1,
    label: '接单中',
    tone: 'ok',
    actionLabel: '暂停接单',
    targetStatus: 4,
    targetLabel: '休息中',
    note: '当前正常接收新派单。切换为休息中不会退出登录，也不会取消或放弃已接服务订单。',
  }),
  4: Object.freeze({
    status: 4,
    label: '休息中',
    tone: 'muted',
    actionLabel: '恢复接单',
    targetStatus: 1,
    targetLabel: '接单中',
    note: '当前暂停接收新派单，已接服务订单仍可正常查看与履约。',
  }),
})

const PREVIEW_KIND_META = Object.freeze({
  invited: Object.freeze({
    label: '待接邀请',
    tone: 'warn',
    note: '已发给你的派单邀请，提交请假后待平台跟进处理',
  }),
  accepted: Object.freeze({
    label: '已接服务',
    tone: 'orange',
    note: '已分配服务，提交后仍保留原安排，待客服核实',
  }),
  serving: Object.freeze({
    label: '服务中',
    tone: 'danger',
    note: '服务已开始，需由客服核实并协调交接',
  }),
  held: Object.freeze({
    label: '付款暂留',
    tone: 'hold',
    note: '待完成支付占位时段，不展示订单详情',
  }),
  payment_unknown: Object.freeze({
    label: '付款待核实',
    tone: 'hold',
    note: '付款结果待核实，不展示订单详情，由客服复核',
  }),
})

const PREVIEW_KIND_ORDER = Object.freeze(['invited', 'accepted', 'serving', 'held', 'payment_unknown'])

const LEAVE_STATUS_META = Object.freeze({
  pending: Object.freeze({ label: '待处理', tone: 'warn' }),
  approved: Object.freeze({ label: '已批准', tone: 'ok' }),
  rejected: Object.freeze({ label: '已驳回', tone: 'danger' }),
  withdrawn: Object.freeze({ label: '已撤销', tone: 'muted' }),
  ended: Object.freeze({ label: '已结束', tone: 'muted' }),
})

const ORDER_STATUS_META = Object.freeze({
  pending_confirmation: Object.freeze({ label: '待确认', tone: 'warn' }),
  scheduled: Object.freeze({ label: '待服务', tone: 'info' }),
  in_service: Object.freeze({ label: '服务中', tone: 'ok' }),
})

const EXIT_STATUS_META = Object.freeze({
  pending: Object.freeze({
    label: '审核中',
    tone: 'warn',
    summary: '退出申请已提交，客服核实通过前原服务安排仍保留。',
  }),
  approved: Object.freeze({
    label: '已通过',
    tone: 'ok',
    summary: '客服已核实通过本轮退出申请。',
  }),
  rejected: Object.freeze({
    label: '已驳回',
    tone: 'danger',
    summary: '本轮退出申请未通过，请查看处理意见并按当前订单安排执行。',
  }),
})

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (obj, key) => Object.prototype.hasOwnProperty.call(obj, key)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const isCleanText = value => typeof value === 'string' && value.trim().length > 0 && !CONTROL_CHAR_RE.test(value)
// Booking place fields may be multiline: CRLF becomes LF, and LF is the only control character kept.
const PLACE_CONTROL_CHAR_RE = /[\u0000-\u0009\u000B-\u001F\u007F-\u009F]/
const normalizePlace = value => typeof value === 'string' ? value.replace(/\r\n/g, '\n') : value
const isValidStaffRole = role =>
  isRecord(role) &&
  role.role === 'staff' &&
  role.can_enter === true &&
  (role.status === 1 || role.status === 4)

let keySeq = 0

function makeIdempotencyKey() {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return 'lv-' + crypto.randomUUID()
  }
  keySeq += 1
  return 'lv-' + Date.now().toString(36) + '-' + keySeq.toString(36) + '-' + Math.random().toString(36).slice(2, 10)
}

function isAuthError(error) {
  return error?.statusCode === 401 || error?.statusCode === 403 || ROLE_ERROR_CODES.has(error?.code)
}

function classifyWriteError(error) {
  if (error?.code === 'confirmation_required') return 'session_refreshed'
  if (error?.statusCode === 409) return 'conflict'
  if (error?.statusCode === 404) return 'missing'
  if (error?.statusCode === 400 || error?.statusCode === 422) return 'rejected'
  return 'uncertain'
}

export function parseIsoMs(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return null
  const ms = Date.parse(value)
  return Number.isFinite(ms) && ms > 0 && new Date(ms).toISOString() === value ? ms : null
}

export function beijingDateKey(ms = Date.now()) {
  if (!Number.isFinite(ms) || ms <= 0) return ''
  return localTime(ms).slice(0, 10)
}

export function beijingDateTimeToIso(dateStr, timeStr) {
  if (typeof dateStr !== 'string' || typeof timeStr !== 'string') return null
  const dMatch = DATE_RE.exec(dateStr)
  const tMatch = TIME_RE.exec(timeStr)
  if (!dMatch || !tMatch) return null
  const year = Number(dMatch[1])
  const month = Number(dMatch[2])
  const dayNum = Number(dMatch[3])
  const hour = Number(tMatch[1])
  const min = Number(tMatch[2])
  const dateCheck = new Date(Date.UTC(year, month - 1, dayNum))
  if (
    dateCheck.getUTCFullYear() !== year ||
    dateCheck.getUTCMonth() !== month - 1 ||
    dateCheck.getUTCDate() !== dayNum
  ) {
    return null
  }
  const ms = Date.UTC(year, month - 1, dayNum, hour, min, 0, 0) - chinaOffset
  if (!Number.isFinite(ms) || ms <= 0) return null
  const iso = new Date(ms).toISOString()
  if (parseIsoMs(iso) !== ms) return null
  if (localTime(ms) !== dateStr + ' ' + timeStr) return null
  return { ms, iso }
}

export function formatBeijingTime(iso) {
  const ms = parseIsoMs(iso)
  return ms !== null ? localTime(ms) : '时间待补'
}

function formatDuration(ms) {
  const totalMin = Math.round(ms / MINUTE_MS)
  if (!Number.isFinite(totalMin) || totalMin <= 0) return ''
  const h = Math.floor(totalMin / 60)
  const m = totalMin % 60
  if (h && m) return h + ' 小时 ' + m + ' 分钟'
  if (h) return h + ' 小时'
  return m + ' 分钟'
}

export function formatBeijingSpan(startIso, endIso) {
  const startMs = parseIsoMs(startIso)
  const endMs = parseIsoMs(endIso)
  if (startMs === null || endMs === null || endMs <= startMs) {
    return { text: '时间待补', crossDay: false, durationText: '' }
  }
  const startText = localTime(startMs)
  const endText = localTime(endMs)
  const sameDay = startText.slice(0, 10) === endText.slice(0, 10)
  const text = sameDay ? startText + ' – ' + endText.slice(11) : startText + ' 至 ' + endText
  const daySpan = Math.max(0, Math.round((endMs - startMs) / DAY_MS))
  return {
    text,
    crossDay: !sameDay,
    durationText: formatDuration(endMs - startMs),
    daySpan,
  }
}

export function parseRouteQuery(query) {
  if (query === undefined) return Object.freeze({ mode: 'personal' })
  if (!isRecord(query)) return Object.freeze({ mode: 'invalid' })
  const keys = Object.keys(query)
  if (keys.length === 0) return Object.freeze({ mode: 'personal' })
  if (
    keys.length === 2 &&
    hasOwn(query, 'no') &&
    hasOwn(query, 'attempt') &&
    typeof query.no === 'string' &&
    BUSINESS_NUMBER.test(query.no) &&
    typeof query.attempt === 'string' &&
    BUSINESS_NUMBER.test(query.attempt)
  ) {
    return Object.freeze({ mode: 'exit', number: query.no, attempt_no: query.attempt })
  }
  return Object.freeze({ mode: 'invalid' })
}

export function validateReasonText(raw, label = '原因') {
  if (typeof raw !== 'string') return { ok: false, error: '请填写' + label }
  const trimmed = raw.trim()
  if (!trimmed) return { ok: false, error: '请填写' + label }
  if (Array.from(trimmed).length > MAX_REASON_LENGTH) {
    return { ok: false, error: label + '不能超过 ' + MAX_REASON_LENGTH + ' 字' }
  }
  if (UNSAFE_NOTE_RE.test(trimmed)) {
    return { ok: false, error: label + '不能包含 7 位及以上连续数字或异常字符' }
  }
  return { ok: true, value: trimmed }
}

function projectAvailability(raw) {
  if (!isRecord(raw) || (raw.status !== 1 && raw.status !== 4)) return null
  return Object.freeze({ ...AVAILABILITY_META[raw.status] })
}

function projectLeaveRow(raw, withdrawable) {
  if (!isRecord(raw) || !BUSINESS_NUMBER.test(raw.no) || !hasOwn(LEAVE_STATUS_META, raw.status)) return null
  if (!nonNegativeInt(raw.pending_orders) || typeof raw.reason !== 'string') return null
  if (raw.opinion !== null && typeof raw.opinion !== 'string') return null
  const span = formatBeijingSpan(raw.start_at, raw.end_at)
  const meta = LEAVE_STATUS_META[raw.status]
  return Object.freeze({
    no: raw.no,
    status: raw.status,
    statusLabel: meta.label,
    statusTone: meta.tone,
    startAt: raw.start_at,
    endAt: raw.end_at,
    spanText: span.text,
    durationText: span.durationText,
    crossDay: span.crossDay,
    reason: raw.reason,
    pendingOrders: raw.pending_orders,
    pendingOrdersText: raw.pending_orders > 0 ? '涉及 ' + raw.pending_orders + ' 笔待协调安排' : '提交时无重叠安排',
    opinion: raw.opinion,
    canWithdraw: !!withdrawable && (raw.status === 'pending' || raw.status === 'approved'),
  })
}

function projectPreview(raw) {
  if (!isRecord(raw) || !Array.isArray(raw.items)) return null
  const span = formatBeijingSpan(raw.start_at, raw.end_at)
  const countsMap = new Map()
  const items = []
  for (let i = 0; i < raw.items.length; i += 1) {
    const entry = raw.items[i]
    if (!isRecord(entry) || !hasOwn(PREVIEW_KIND_META, entry.kind) || parseIsoMs(entry.at) === null) return null
    const meta = PREVIEW_KIND_META[entry.kind]
    countsMap.set(entry.kind, (countsMap.get(entry.kind) || 0) + 1)
    items.push(Object.freeze({
      key: i + '-' + entry.kind + '-' + entry.at,
      kind: entry.kind,
      kindLabel: meta.label,
      tone: meta.tone,
      note: meta.note,
      atText: formatBeijingTime(entry.at),
    }))
  }
  const counts = []
  for (let i = 0; i < PREVIEW_KIND_ORDER.length; i += 1) {
    const kind = PREVIEW_KIND_ORDER[i]
    const count = countsMap.get(kind) || 0
    if (count > 0) {
      counts.push(Object.freeze({
        key: kind,
        label: PREVIEW_KIND_META[kind].label,
        tone: PREVIEW_KIND_META[kind].tone,
        count,
      }))
    }
  }
  return Object.freeze({
    startAt: raw.start_at,
    endAt: raw.end_at,
    spanText: span.text,
    durationText: span.durationText,
    crossDay: span.crossDay,
    total: items.length,
    counts: Object.freeze(counts),
    items: Object.freeze(items),
  })
}

function projectExitOrder(raw, expected) {
  if (!isRecord(raw)) return null
  if (raw.number !== expected.number || raw.attempt_no !== expected.attempt_no) return null
  if (!nonNegativeInt(raw.version)) return null
  if (typeof raw.status !== 'string' || !hasOwn(ORDER_STATUS_META, raw.status)) return null
  if (!isCleanText(raw.service) || !isCleanText(raw.area)) return null
  const hospital = normalizePlace(raw.hospital)
  if (hospital !== null && (typeof hospital !== 'string' || !hospital.trim() || PLACE_CONTROL_CHAR_RE.test(hospital))) {
    return null
  }
  const startMs = parseIsoMs(raw.start_at)
  if (startMs === null) return null
  const startedMs = raw.started_at === null ? null : parseIsoMs(raw.started_at)
  if (raw.started_at !== null && startedMs === null) return null
  const meta = ORDER_STATUS_META[raw.status]
  return {
    target: Object.freeze({ number: raw.number, attempt_no: raw.attempt_no, version: raw.version }),
    view: Object.freeze({
      number: raw.number,
      attemptNo: raw.attempt_no,
      status: raw.status,
      statusLabel: meta.label,
      statusTone: meta.tone,
      service: raw.service,
      startAtText: localTime(startMs),
      area: raw.area,
      hospital,
      locationText: hospital ? raw.area + ' · ' + hospital : raw.area,
      startedAtText: startedMs !== null ? localTime(startedMs) : '',
      inService: raw.status === 'in_service',
    }),
  }
}

function projectExitResult(raw, expected) {
  if (!isRecord(raw)) return null
  if (raw.number !== expected.number || raw.attempt_no !== expected.attempt_no) return null
  if (typeof raw.status !== 'string' || !hasOwn(EXIT_STATUS_META, raw.status)) return null
  if (raw.status === 'pending') {
    if (raw.opinion !== null) return null
  } else if (typeof raw.opinion !== 'string' || !raw.opinion.trim()) {
    return null
  }
  const meta = EXIT_STATUS_META[raw.status]
  return Object.freeze({
    number: raw.number,
    attemptNo: raw.attempt_no,
    status: raw.status,
    statusLabel: meta.label,
    statusTone: meta.tone,
    summary: meta.summary,
    opinion: raw.opinion,
  })
}

function redirectWorkbench() {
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

function returnToPreviousPage() {
  if (typeof uni === 'undefined') return false
  const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
  if (Array.isArray(pages) && pages.length > 1 && typeof uni.navigateBack === 'function') {
    uni.navigateBack({ delta: 1, fail: redirectWorkbench })
    return true
  }
  redirectWorkbench()
  return true
}

function buildWriteErrorNotice(kind, actionLabel) {
  if (kind === 'conflict') {
    return actionLabel + '未生效：状态或版本已变化，系统未自动重试。已重新读取最新信息，请核对后再操作。'
  }
  if (kind === 'session_refreshed') {
    return '登录状态已刷新，' + actionLabel + '未自动重发。已重新读取最新信息，请核对后再操作。'
  }
  if (kind === 'missing') {
    return '未找到对应记录，' + actionLabel + '未生效。已重新读取最新信息，请核对。'
  }
  if (kind === 'rejected') {
    return actionLabel + '未获通过，系统未自动重试。已重新读取最新信息，请核对内容。'
  }
  return actionLabel + '结果未获确认，系统未自动重试。已重新读取最新信息，请先核对后再决定是否继续操作。'
}

export function useLiveStaffLeave(options = {}) {
  const now = typeof options?.now === 'function' ? options.now : () => Date.now()

  // Route identity is determined once in onLoad and preserved across hide/reload resets.
  let route = Object.freeze({ mode: 'personal' })
  const mode = ref('personal')
  const invalidQuery = computed(() => mode.value === 'invalid')

  const contextBound = ref(false)
  const availability = shallowRef(null)
  const hasAvailabilityToken = ref(false)
  const leaves = shallowRef(EMPTY_LIST)

  const startDate = ref('')
  const startTime = ref('')
  const endDate = ref('')
  const endTime = ref('')
  const leaveReason = ref('')
  const leaveFormError = ref('')
  const leaveErrorField = ref('')
  const preview = shallowRef(null)
  const hasPreviewToken = ref(false)

  const exitOrder = shallowRef(null)
  const hasExitTarget = ref(false)
  const exitResult = shallowRef(null)
  const exitResultState = ref('idle')
  const exitOrderMissing = ref(false)
  const exitReason = ref('')
  const exitFormError = ref('')

  const terminalError = shallowRef(null)
  const confirmModal = shallowRef(null)
  const notice = ref('')
  const noticeTone = ref('')
  const readbackWarning = ref('')

  const previewing = ref(false)
  const submittingLeave = ref(false)
  const withdrawingLeaveNo = ref('')
  const changingAvailability = ref(false)
  const submittingExit = ref(false)
  const reloading = ref(false)

  // Wrapper-issued tokens, role snapshots, and version-bearing targets stay outside Vue reactive proxies.
  let loadedCtx = null
  let loadedRole = null
  let loadedRoleVersion = ''
  let loadedOwner = ''
  let rawAvailability = null
  const rawLeavesByNo = new Map()
  let rawPreview = null
  let previewSpanKey = ''
  let rawExitTarget = null
  let confirmDraft = null

  let loadSeq = 0
  let opSeq = 0
  let previewSeq = 0
  let reloadSeq = 0
  let loadCompletedCount = 0
  let inPostWriteReload = false

  function clearPreviewState() {
    previewSeq += 1
    rawPreview = null
    previewSpanKey = ''
    preview.value = null
    hasPreviewToken.value = false
    previewing.value = false
    if (confirmDraft?.kind === 'submit_leave') {
      confirmDraft = null
      confirmModal.value = null
    }
  }

  function clearConfirm() {
    confirmDraft = null
    confirmModal.value = null
  }

  function reset(cause) {
    loadSeq += 1
    opSeq += 1
    previewSeq += 1

    loadedCtx = null
    loadedRole = null
    loadedRoleVersion = ''
    loadedOwner = ''
    rawAvailability = null
    rawLeavesByNo.clear()
    rawPreview = null
    previewSpanKey = ''
    rawExitTarget = null
    confirmDraft = null

    contextBound.value = false
    availability.value = null
    hasAvailabilityToken.value = false
    leaves.value = EMPTY_LIST

    startDate.value = ''
    startTime.value = ''
    endDate.value = ''
    endTime.value = ''
    leaveReason.value = ''
    leaveFormError.value = ''
    leaveErrorField.value = ''
    preview.value = null
    hasPreviewToken.value = false

    exitOrder.value = null
    hasExitTarget.value = false
    exitResult.value = null
    exitResultState.value = 'idle'
    exitOrderMissing.value = false
    exitReason.value = ''
    exitFormError.value = ''

    terminalError.value = null
    confirmModal.value = null
    notice.value = ''
    noticeTone.value = ''
    readbackWarning.value = ''

    previewing.value = false
    submittingLeave.value = false
    withdrawingLeaveNo.value = ''
    changingAvailability.value = false
    submittingExit.value = false
    if (!inPostWriteReload && !(cause === 'read-failed' && reloading.value)) {
      reloadSeq += 1
      reloading.value = false
    }
  }

  function activeContext(expectedCtx = loadedCtx) {
    const ctx = scope.current()
    if (!ctx || !expectedCtx || ctx !== expectedCtx || ctx !== loadedCtx || !ctx.current()) return null
    if (!isValidStaffRole(ctx.role) || ctx.role !== loadedRole || ctx.role.role_version !== loadedRoleVersion) {
      return null
    }
    if (!loadedOwner || ctx.owner !== loadedOwner) return null
    return ctx
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    if (route.mode === 'invalid') return
    if (!isValidStaffRole(ctx.role) || typeof ctx.owner !== 'string' || !ctx.owner) {
      throw new Error('role_invalid')
    }

    const myLoad = ++loadSeq
    const expectedRole = ctx.role
    const expectedRoleVersion = ctx.role.role_version
    const expectedOwner = ctx.owner
    const stillCurrent = () =>
      myLoad === loadSeq &&
      ctx.current() &&
      ctx.role === expectedRole &&
      ctx.role.role_version === expectedRoleVersion &&
      ctx.owner === expectedOwner

    if (route.mode === 'personal') {
      const rawAvail = await ctx.request(readStaffAvailability)
      if (!stillCurrent()) return
      if (!isRecord(rawAvail) || rawAvail.status !== expectedRole.status) {
        throw new Error('availability_drift')
      }
      const availView = projectAvailability(rawAvail)
      if (!availView) throw new Error('availability_invalid')

      const rawList = await ctx.request(readStaffLeaves)
      if (!stillCurrent()) return
      if (!isRecord(rawList) || !Array.isArray(rawList.items)) {
        throw new Error('leaves_invalid')
      }

      const nextMap = new Map()
      const nextViews = []
      for (let i = 0; i < rawList.items.length; i += 1) {
        const row = rawList.items[i]
        const canWithdraw = row.status === 'pending' || row.status === 'approved'
        const view = projectLeaveRow(row, canWithdraw)
        if (!view || nextMap.has(view.no)) throw new Error('leave_row_invalid')
        if (canWithdraw) nextMap.set(view.no, row)
        nextViews.push(view)
      }
      if (!stillCurrent()) return

      const today = beijingDateKey(now())
      loadedCtx = ctx
      loadedRole = expectedRole
      loadedRoleVersion = expectedRoleVersion
      loadedOwner = expectedOwner
      rawAvailability = rawAvail
      hasAvailabilityToken.value = true
      availability.value = availView
      rawLeavesByNo.clear()
      for (const [leaveNo, tokenObj] of nextMap.entries()) {
        rawLeavesByNo.set(leaveNo, tokenObj)
      }
      leaves.value = Object.freeze(nextViews)
      startDate.value = today
      endDate.value = today
      contextBound.value = true
      loadCompletedCount += 1
      return
    }

    // Exit mode: strictly paired { number, attempt_no }, fresh order + exit result.
    const pair = { number: route.number, attempt_no: route.attempt_no }
    let projectedOrder = null
    let orderMissing = false

    try {
      const rawOrder = await ctx.request(readStaffAppointment, pair)
      if (!stillCurrent()) return
      projectedOrder = projectExitOrder(rawOrder, route)
      if (!projectedOrder) throw new Error('order_mismatch')
    } catch (err) {
      if (!stillCurrent()) return
      if (err?.statusCode === 404) {
        orderMissing = true
      } else {
        throw err
      }
    }

    let projectedResult = null
    let resultState = 'none'
    try {
      const rawResult = await ctx.request(readStaffExitResult, pair)
      if (!stillCurrent()) return
      projectedResult = projectExitResult(rawResult, route)
      if (!projectedResult) throw new Error('exit_result_mismatch')
      resultState = 'loaded'
    } catch (err) {
      if (!stillCurrent()) return
      if (err?.statusCode === 404) {
        projectedResult = null
        resultState = 'none'
      } else {
        throw err
      }
    }

    if (!stillCurrent()) return

    if (orderMissing && resultState === 'none') {
      loadedCtx = ctx
      loadedRole = expectedRole
      loadedRoleVersion = expectedRoleVersion
      loadedOwner = expectedOwner
      exitOrder.value = null
      rawExitTarget = null
      hasExitTarget.value = false
      exitResult.value = null
      exitResultState.value = 'none'
      exitOrderMissing.value = true
      terminalError.value = Object.freeze({
        kind: 'empty',
        code: 'missing',
        retryable: true,
        title: '未找到本轮服务安排',
        description: '当前服务安排不存在、已改派、已结束或派单轮次已失效，请返回工作台查看最新列表。',
      })
      loadCompletedCount += 1
      return
    }

    const canApply = !orderMissing && (resultState === 'none' || projectedResult.status === 'rejected')
    loadedCtx = ctx
    loadedRole = expectedRole
    loadedRoleVersion = expectedRoleVersion
    loadedOwner = expectedOwner
    exitOrder.value = orderMissing ? null : projectedOrder.view
    rawExitTarget = canApply ? projectedOrder.target : null
    hasExitTarget.value = canApply
    exitResult.value = projectedResult
    exitResultState.value = resultState
    exitOrderMissing.value = orderMissing
    contextBound.value = true
    loadCompletedCount += 1
  }

  onLoad(query => {
    route = parseRouteQuery(query)
    mode.value = route.mode
  })

  const scope = useStaffScope(reset, load)

  const pageTitle = computed(() => {
    if (mode.value === 'exit') return '申请退出本轮服务'
    if (mode.value === 'invalid') return '无法打开页面'
    return '请假与接单状态'
  })

  const scopeDenied = computed(() => scope.error.value === SCOPE_DENIED_MESSAGE)
  const loading = computed(() => scope.loading.value)
  const busy = computed(() =>
    scope.loading.value ||
    reloading.value ||
    previewing.value ||
    submittingLeave.value ||
    !!withdrawingLeaveNo.value ||
    changingAvailability.value ||
    submittingExit.value,
  )
  const ready = computed(() =>
    scope.ready.value &&
    !invalidQuery.value &&
    !scopeDenied.value &&
    !terminalError.value &&
    contextBound.value,
  )
  const error = computed(() =>
    scope.error.value ||
    (invalidQuery.value ? '页面参数无效，仅支持无参数进入请假页，或携带完整的 12 位订单号与派单轮次进入退出申请页。' : '') ||
    (terminalError.value ? terminalError.value.description : ''),
  )
  const canRetry = computed(() => {
    if (invalidQuery.value || scopeDenied.value) return false
    if (terminalError.value) return !!terminalError.value.retryable
    return !!scope.error.value
  })

  const parsedSpan = computed(() => {
    if (!startDate.value || !startTime.value || !endDate.value || !endTime.value) {
      return { complete: false, valid: false, error: '', startAt: '', endAt: '', text: '', durationText: '', crossDay: false, key: '' }
    }
    const start = beijingDateTimeToIso(startDate.value, startTime.value)
    const end = beijingDateTimeToIso(endDate.value, endTime.value)
    if (!start || !end) {
      return { complete: true, valid: false, error: '请选择有效的北京时间日期与时刻', startAt: '', endAt: '', text: '', durationText: '', crossDay: false, key: '' }
    }
    if (start.ms >= end.ms) {
      return { complete: true, valid: false, error: '结束时间须晚于开始时间', startAt: '', endAt: '', text: '', durationText: '', crossDay: false, key: '' }
    }
    if (end.ms <= now()) {
      return { complete: true, valid: false, error: '请假结束时间已过，请重新选择', startAt: '', endAt: '', text: '', durationText: '', crossDay: false, key: '' }
    }
    const span = formatBeijingSpan(start.iso, end.iso)
    return {
      complete: true,
      valid: true,
      error: '',
      startAt: start.iso,
      endAt: end.iso,
      text: span.text,
      durationText: span.durationText,
      crossDay: span.crossDay,
      key: start.iso + '|' + end.iso,
    }
  })

  const canToggleAvailability = computed(() =>
    ready.value &&
    mode.value === 'personal' &&
    contextBound.value &&
    hasAvailabilityToken.value &&
    !!availability.value &&
    !busy.value,
  )

  const canPreviewLeave = computed(() =>
    ready.value &&
    mode.value === 'personal' &&
    contextBound.value &&
    parsedSpan.value.valid &&
    !busy.value,
  )

  const canSubmitLeave = computed(() =>
    ready.value &&
    mode.value === 'personal' &&
    contextBound.value &&
    parsedSpan.value.valid &&
    hasPreviewToken.value &&
    !!preview.value &&
    preview.value.startAt === parsedSpan.value.startAt &&
    preview.value.endAt === parsedSpan.value.endAt &&
    !busy.value,
  )

  const canSubmitExit = computed(() =>
    ready.value &&
    mode.value === 'exit' &&
    contextBound.value &&
    !exitOrderMissing.value &&
    !!exitOrder.value &&
    hasExitTarget.value &&
    (exitResultState.value === 'none' || exitResult.value?.status === 'rejected') &&
    !busy.value,
  )

  async function runPostWriteReload(outcome) {
    const beforeLoads = loadCompletedCount
    const myReload = ++reloadSeq
    reloading.value = true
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
        // Scope exposes the user-facing error state.
      }
    }
    if (myReload !== reloadSeq) return
    reloading.value = false

    const freshCtx = activeContext()
    if (freshCtx && loadCompletedCount > beforeLoads && loadedOwner === outcome.expectedOwner) {
      if (outcome.kind === 'availability_ok') {
        if (availability.value?.status === outcome.expectedStatus && freshCtx.role.status === outcome.expectedStatus) {
          noticeTone.value = 'success'
          notice.value = outcome.expectedStatus === 4
            ? '已切换为休息中，当前暂停接收新派单；已接订单与登录状态不受影响。'
            : '已恢复为接单中，当前身份状态已刷新。'
        } else {
          noticeTone.value = 'warning'
          notice.value = '接单状态回执已返回，但最新身份状态与回执不一致，请重新核对当前状态。'
        }
        return
      }
      if (outcome.kind === 'submit_leave_ok') {
        const matched = leaves.value.find(item =>
          item.no === outcome.receipt.no &&
          item.status === 'pending' &&
          item.startAt === outcome.receipt.start_at &&
          item.endAt === outcome.receipt.end_at,
        )
        if (matched) {
          noticeTone.value = 'success'
          notice.value = '请假申请已提交并完成回读核对，当前状态为待处理。'
        } else {
          noticeTone.value = 'warning'
          notice.value = '请假申请回执已返回，但最新记录与回执不一致，请核对下方列表。'
        }
        return
      }
      if (outcome.kind === 'withdraw_leave_ok') {
        const matched = leaves.value.find(item => item.no === outcome.receipt.no && item.status === 'withdrawn')
        if (matched) {
          noticeTone.value = 'success'
          notice.value = '请假申请已撤销并完成回读核对。'
        } else {
          noticeTone.value = 'warning'
          notice.value = '撤销回执已返回，但最新记录状态与回执不一致，请核对下方列表。'
        }
        return
      }
      if (outcome.kind === 'request_exit_ok') {
        if (exitResultState.value === 'loaded' && exitResult.value?.status === 'pending') {
          noticeTone.value = 'success'
          notice.value = '退出申请已提交并完成回读核对，客服核实通过前原服务安排仍保留。'
        } else {
          noticeTone.value = 'warning'
          notice.value = '退出申请回执已返回，但最新处理结果与回执不一致，请重新核对本页状态。'
        }
        return
      }
      noticeTone.value = 'warning'
      notice.value = buildWriteErrorNotice(outcome.errorKind, outcome.actionLabel)
      return
    }

    if (!ready.value && !loading.value && scope.error.value && !scopeDenied.value) {
      readbackWarning.value = outcome.isSuccess
        ? outcome.actionLabel + '回执已返回，但暂时无法回读最新信息，请点击重新加载核对，勿重复提交。'
        : outcome.actionLabel + '结果待核实，且暂时无法回读最新信息，请点击重新加载核对，勿重复提交。'
    }
  }

  function clearLeaveFormNotice() {
    if (leaveErrorField.value === 'time') {
      leaveFormError.value = ''
      leaveErrorField.value = ''
    }
  }

  function setStartDate(value) {
    if (!activeContext() || mode.value !== 'personal' || busy.value) return false
    if (typeof value !== 'string' || !DATE_RE.test(value)) return false
    startDate.value = value
    if (!endDate.value || endDate.value < value) endDate.value = value
    clearPreviewState()
    clearLeaveFormNotice()
    return true
  }

  function setStartTime(value) {
    if (!activeContext() || mode.value !== 'personal' || busy.value) return false
    if (typeof value !== 'string' || !TIME_RE.test(value)) return false
    startTime.value = value
    clearPreviewState()
    clearLeaveFormNotice()
    return true
  }

  function setEndDate(value) {
    if (!activeContext() || mode.value !== 'personal' || busy.value) return false
    if (typeof value !== 'string' || !DATE_RE.test(value)) return false
    endDate.value = value
    clearPreviewState()
    clearLeaveFormNotice()
    return true
  }

  function setEndTime(value) {
    if (!activeContext() || mode.value !== 'personal' || busy.value) return false
    if (typeof value !== 'string' || !TIME_RE.test(value)) return false
    endTime.value = value
    clearPreviewState()
    clearLeaveFormNotice()
    return true
  }

  function setLeaveReason(value) {
    if (!activeContext() || mode.value !== 'personal' || busy.value) return false
    const chars = Array.from(String(value ?? ''))
    leaveReason.value = chars.slice(0, MAX_REASON_LENGTH).join('')
    if (leaveErrorField.value === 'reason') {
      leaveFormError.value = ''
      leaveErrorField.value = ''
    }
    return true
  }

  function setExitReason(value) {
    if (!activeContext() || mode.value !== 'exit' || busy.value) return false
    const chars = Array.from(String(value ?? ''))
    exitReason.value = chars.slice(0, MAX_REASON_LENGTH).join('')
    exitFormError.value = ''
    return true
  }

  async function requestPreview() {
    const ctx = activeContext()
    if (!ctx || mode.value !== 'personal' || busy.value || confirmModal.value) return false
    const span = parsedSpan.value
    if (!span.complete) {
      leaveErrorField.value = 'time'
      leaveFormError.value = '请选择完整的开始和结束时间'
      return false
    }
    if (!span.valid) {
      leaveErrorField.value = 'time'
      leaveFormError.value = span.error
      return false
    }

    clearPreviewState()
    leaveFormError.value = ''
    leaveErrorField.value = ''
    notice.value = ''
    noticeTone.value = ''
    const myPreview = ++previewSeq
    const myLoad = loadSeq
    const startAt = span.startAt
    const endAt = span.endAt
    const spanKey = span.key
    previewing.value = true

    try {
      const result = await ctx.request(previewStaffLeave, { start_at: startAt, end_at: endAt })
      if (myPreview !== previewSeq || myLoad !== loadSeq || activeContext(ctx) !== ctx) return false
      if (!isRecord(result) || result.start_at !== startAt || result.end_at !== endAt) {
        leaveFormError.value = '预览返回时段与所选不一致，请重新预览'
        return false
      }
      const projected = projectPreview(result)
      if (!projected) {
        leaveFormError.value = '暂时无法核对受影响预约，请重新预览'
        return false
      }
      if (parsedSpan.value.key !== spanKey) return false
      rawPreview = result
      previewSpanKey = spanKey
      preview.value = projected
      hasPreviewToken.value = true
      return true
    } catch (err) {
      if (myPreview !== previewSeq || myLoad !== loadSeq || activeContext(ctx) !== ctx) return false
      if (!isAuthError(err)) {
        leaveFormError.value = '预览受影响预约失败，请核对时间后重试'
      }
      return false
    } finally {
      if (myPreview === previewSeq && myLoad === loadSeq) {
        previewing.value = false
      }
    }
  }

  function openAvailabilityConfirm(targetStatus) {
    const ctx = activeContext()
    if (!ctx || mode.value !== 'personal' || busy.value || confirmModal.value) return false
    if (!rawAvailability || (targetStatus !== 1 && targetStatus !== 4) || targetStatus === rawAvailability.status) {
      return false
    }
    const currentMeta = AVAILABILITY_META[rawAvailability.status]
    const targetMeta = AVAILABILITY_META[targetStatus]
    confirmDraft = Object.freeze({
      kind: 'change_availability',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      token: rawAvailability,
      targetStatus,
    })
    confirmModal.value = Object.freeze({
      kind: 'change_availability',
      title: targetStatus === 4 ? '确认暂停接单' : '确认恢复接单',
      confirmLabel: targetStatus === 4 ? '确认设为休息中' : '确认恢复接单',
      cancelLabel: '取消',
      danger: false,
      rows: Object.freeze([
        Object.freeze({ label: '当前状态', value: currentMeta.label }),
        Object.freeze({ label: '调整为', value: targetMeta.label }),
      ]),
      note: targetStatus === 4
        ? '仅暂停接收新派单，不会退出登录，也不会取消或退出已接订单。'
        : '恢复后将重新进入可接新派单状态，系统会同步刷新当前身份。',
    })
    return true
  }

  function openSubmitLeaveConfirm() {
    const ctx = activeContext()
    if (!ctx || mode.value !== 'personal' || busy.value || confirmModal.value) return false
    const span = parsedSpan.value
    if (!span.complete || !span.valid) {
      leaveErrorField.value = 'time'
      leaveFormError.value = span.error || '请选择完整的开始和结束时间'
      return false
    }
    if (!rawPreview || !preview.value || previewSpanKey !== span.key || rawPreview.start_at !== span.startAt || rawPreview.end_at !== span.endAt) {
      leaveErrorField.value = 'preview'
      leaveFormError.value = '请先预览当前时段的受影响预约'
      return false
    }
    const validated = validateReasonText(leaveReason.value, '请假原因')
    if (!validated.ok) {
      leaveErrorField.value = 'reason'
      leaveFormError.value = validated.error
      return false
    }
    leaveFormError.value = ''
    leaveErrorField.value = ''
    confirmDraft = Object.freeze({
      kind: 'submit_leave',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      token: rawPreview,
      spanKey: span.key,
      reason: validated.value,
    })
    confirmModal.value = Object.freeze({
      kind: 'submit_leave',
      title: '确认提交请假申请',
      confirmLabel: '确认提交',
      cancelLabel: '返回修改',
      danger: false,
      rows: Object.freeze([
        Object.freeze({ label: '请假时段（北京）', value: preview.value.spanText }),
        Object.freeze({ label: '时长', value: preview.value.durationText }),
        Object.freeze({ label: '受影响预约', value: preview.value.total + ' 笔' }),
        Object.freeze({ label: '请假原因', value: validated.value }),
      ]),
      note: '提交后仅暂停冲突新单，已接服务仍须履约或由客服协调核实。',
    })
    return true
  }

  function openWithdrawConfirm(leaveNo) {
    const ctx = activeContext()
    if (!ctx || mode.value !== 'personal' || busy.value || confirmModal.value) return false
    if (typeof leaveNo !== 'string' || !BUSINESS_NUMBER.test(leaveNo)) return false
    const token = rawLeavesByNo.get(leaveNo)
    const view = leaves.value.find(item => item.no === leaveNo && item.canWithdraw)
    if (!token || !view || (token.status !== 'pending' && token.status !== 'approved')) return false
    confirmDraft = Object.freeze({
      kind: 'withdraw_leave',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      token,
      leaveNo,
    })
    confirmModal.value = Object.freeze({
      kind: 'withdraw_leave',
      title: '确认撤销请假申请',
      confirmLabel: '确认撤销',
      cancelLabel: '暂不撤销',
      danger: true,
      rows: Object.freeze([
        Object.freeze({ label: '申请编号', value: view.no }),
        Object.freeze({ label: '请假时段（北京）', value: view.spanText }),
        Object.freeze({ label: '当前状态', value: view.statusLabel }),
      ]),
      note: '撤销后将按当前排班与实际占用重新开放接单；已完成的协调或改派结果不会自动恢复。',
    })
    return true
  }

  function openExitConfirm() {
    const ctx = activeContext()
    if (!ctx || mode.value !== 'exit' || !canSubmitExit.value || confirmModal.value) return false
    if (
      !rawExitTarget ||
      rawExitTarget.number !== route.number ||
      rawExitTarget.attempt_no !== route.attempt_no ||
      !nonNegativeInt(rawExitTarget.version)
    ) {
      return false
    }
    const validated = validateReasonText(exitReason.value, '退出原因')
    if (!validated.ok) {
      exitFormError.value = validated.error
      return false
    }
    exitFormError.value = ''
    confirmDraft = Object.freeze({
      kind: 'request_exit',
      ctx,
      role: ctx.role,
      owner: ctx.owner,
      loadSeq,
      target: rawExitTarget,
      reason: validated.value,
    })
    confirmModal.value = Object.freeze({
      kind: 'request_exit',
      title: '确认提交退出申请',
      confirmLabel: '确认申请退出',
      cancelLabel: '返回修改',
      danger: true,
      rows: Object.freeze([
        Object.freeze({ label: '订单号', value: route.number }),
        Object.freeze({ label: '派单轮次', value: route.attempt_no }),
        Object.freeze({ label: '当前状态', value: exitOrder.value?.statusLabel || '' }),
        Object.freeze({ label: '退出原因', value: validated.value }),
      ]),
      note: '提交申请不等于立即退出或取消订单；在客服核实通过前，原服务安排仍由你负责。',
    })
    return true
  }

  function cancelConfirm() {
    if (submittingLeave.value || !!withdrawingLeaveNo.value || changingAvailability.value || submittingExit.value) {
      return false
    }
    if (!confirmModal.value) return false
    clearConfirm()
    return true
  }

  async function confirmAction() {
    const draft = confirmDraft
    const ctx = draft ? activeContext(draft.ctx) : null
    if (
      !draft ||
      !ctx ||
      draft.role !== ctx.role ||
      draft.owner !== ctx.owner ||
      draft.loadSeq !== loadSeq ||
      busy.value
    ) {
      clearConfirm()
      return false
    }

    const myOp = ++opSeq
    const myLoad = loadSeq
    const expectedOwner = ctx.owner
    clearConfirm()
    notice.value = ''
    noticeTone.value = ''
    readbackWarning.value = ''

    const stillOpCurrent = () =>
      myOp === opSeq && myLoad === loadSeq && activeContext(ctx) === ctx

    if (draft.kind === 'change_availability') {
      if (mode.value !== 'personal' || draft.token !== rawAvailability) return false
      const targetStatus = draft.targetStatus
      rawAvailability = null
      hasAvailabilityToken.value = false
      changingAvailability.value = true
      try {
        const receipt = await ctx.request(changeStaffAvailability, draft.token, targetStatus)
        if (!stillOpCurrent()) return false
        if (!isRecord(receipt) || receipt.status !== targetStatus) {
          changingAvailability.value = false
          await runPostWriteReload({ kind: 'error', errorKind: 'uncertain', actionLabel: '接单状态调整', expectedOwner, isSuccess: false })
          return false
        }
        changingAvailability.value = false
        await runPostWriteReload({ kind: 'availability_ok', expectedStatus: targetStatus, actionLabel: '接单状态调整', expectedOwner, isSuccess: true })
        return true
      } catch (err) {
        if (!stillOpCurrent()) return false
        changingAvailability.value = false
        if (!isAuthError(err)) {
          await runPostWriteReload({ kind: 'error', errorKind: classifyWriteError(err), actionLabel: '接单状态调整', expectedOwner, isSuccess: false })
        }
        return false
      } finally {
        if (myOp === opSeq) changingAvailability.value = false
      }
    }

    if (draft.kind === 'submit_leave') {
      if (
        mode.value !== 'personal' ||
        draft.token !== rawPreview ||
        draft.spanKey !== previewSpanKey ||
        draft.spanKey !== parsedSpan.value.key
      ) {
        return false
      }
      const key = makeIdempotencyKey()
      const token = draft.token
      const reasonText = draft.reason
      clearPreviewState()
      submittingLeave.value = true
      try {
        const receipt = await ctx.request(submitStaffLeave, token, { key, reason: reasonText })
        if (!stillOpCurrent()) return false
        if (!isRecord(receipt) || !BUSINESS_NUMBER.test(receipt.no) || receipt.status !== 'pending') {
          submittingLeave.value = false
          await runPostWriteReload({ kind: 'error', errorKind: 'uncertain', actionLabel: '请假申请', expectedOwner, isSuccess: false })
          return false
        }
        submittingLeave.value = false
        await runPostWriteReload({ kind: 'submit_leave_ok', receipt, actionLabel: '请假申请', expectedOwner, isSuccess: true })
        return true
      } catch (err) {
        if (!stillOpCurrent()) return false
        submittingLeave.value = false
        if (!isAuthError(err)) {
          await runPostWriteReload({ kind: 'error', errorKind: classifyWriteError(err), actionLabel: '请假申请', expectedOwner, isSuccess: false })
        }
        return false
      } finally {
        if (myOp === opSeq) submittingLeave.value = false
      }
    }

    if (draft.kind === 'withdraw_leave') {
      if (mode.value !== 'personal' || rawLeavesByNo.get(draft.leaveNo) !== draft.token) return false
      const leaveNo = draft.leaveNo
      rawLeavesByNo.delete(leaveNo)
      withdrawingLeaveNo.value = leaveNo
      try {
        const receipt = await ctx.request(withdrawStaffLeave, draft.token)
        if (!stillOpCurrent()) return false
        if (!isRecord(receipt) || receipt.no !== leaveNo || receipt.status !== 'withdrawn') {
          withdrawingLeaveNo.value = ''
          await runPostWriteReload({ kind: 'error', errorKind: 'uncertain', actionLabel: '撤销请假', expectedOwner, isSuccess: false })
          return false
        }
        withdrawingLeaveNo.value = ''
        await runPostWriteReload({ kind: 'withdraw_leave_ok', receipt, actionLabel: '撤销请假', expectedOwner, isSuccess: true })
        return true
      } catch (err) {
        if (!stillOpCurrent()) return false
        withdrawingLeaveNo.value = ''
        if (!isAuthError(err)) {
          await runPostWriteReload({ kind: 'error', errorKind: classifyWriteError(err), actionLabel: '撤销请假', expectedOwner, isSuccess: false })
        }
        return false
      } finally {
        if (myOp === opSeq) withdrawingLeaveNo.value = ''
      }
    }

    if (draft.kind === 'request_exit') {
      if (
        mode.value !== 'exit' ||
        draft.target !== rawExitTarget ||
        draft.target.number !== route.number ||
        draft.target.attempt_no !== route.attempt_no ||
        !nonNegativeInt(draft.target.version)
      ) {
        return false
      }
      const target = draft.target
      const reasonText = draft.reason
      rawExitTarget = null
      hasExitTarget.value = false
      submittingExit.value = true
      try {
        const receipt = await ctx.request(requestStaffExit, target, reasonText)
        if (!stillOpCurrent()) return false
        if (
          !isRecord(receipt) ||
          receipt.number !== target.number ||
          receipt.attempt_no !== target.attempt_no ||
          receipt.status !== 'pending' ||
          !nonNegativeInt(receipt.version) ||
          receipt.version !== target.version + 1
        ) {
          submittingExit.value = false
          await runPostWriteReload({ kind: 'error', errorKind: 'uncertain', actionLabel: '退出申请', expectedOwner, isSuccess: false })
          return false
        }
        submittingExit.value = false
        await runPostWriteReload({ kind: 'request_exit_ok', receipt, actionLabel: '退出申请', expectedOwner, isSuccess: true })
        return true
      } catch (err) {
        if (!stillOpCurrent()) return false
        submittingExit.value = false
        if (!isAuthError(err)) {
          await runPostWriteReload({ kind: 'error', errorKind: classifyWriteError(err), actionLabel: '退出申请', expectedOwner, isSuccess: false })
        }
        return false
      } finally {
        if (myOp === opSeq) submittingExit.value = false
      }
    }

    return false
  }

  function reload() {
    if (invalidQuery.value || scopeDenied.value || busy.value) return Promise.resolve()
    readbackWarning.value = ''
    return scope.reload()
  }

  function goBack() {
    return returnToPreviousPage()
  }

  return {
    mode,
    pageTitle,
    ready,
    loading,
    busy,
    error,
    readbackWarning,
    invalidQuery,
    scopeDenied,
    terminalError,
    canRetry,
    notice,
    noticeTone,
    availability,
    canToggleAvailability,
    changingAvailability,
    leaves,
    withdrawingLeaveNo,
    startDate,
    startTime,
    endDate,
    endTime,
    parsedSpan,
    leaveReason,
    maxReasonLength: MAX_REASON_LENGTH,
    leaveFormError,
    leaveErrorField,
    preview,
    previewing,
    submittingLeave,
    canPreviewLeave,
    canSubmitLeave,
    exitOrder,
    exitResult,
    exitResultState,
    exitOrderMissing,
    exitReason,
    exitFormError,
    submittingExit,
    canSubmitExit,
    confirmModal,
    reload,
    goBack,
    setStartDate,
    setStartTime,
    setEndDate,
    setEndTime,
    setLeaveReason,
    requestPreview,
    openAvailabilityConfirm,
    openSubmitLeaveConfirm,
    openWithdrawConfirm,
    setExitReason,
    openExitConfirm,
    cancelConfirm,
    confirmAction,
  }
}
