<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import { onLoad, onHide, onUnload } from '@dcloudio/uni-app'
import { demoMode } from '@/store/session.js'
import { useStaff, nameFor } from '@/store/staff.js'
import { dateKey, toMs, impacts, applyLeave, onLeave, workEnd } from '@/utils/schedule.js'
import { decideLeave } from '@/utils/staff.js'
import { localTime } from '@/utils/format.js'
import { records, back, toast } from '@/store/local.js'
import LeaveSecond from './components/leave_second.vue'

const { member: p, time, shown, tick } = useStaff()

// 原外观 A/C 状态与逻辑完整保留
const dates = ref(['', '']),
  times = ref(['', '']),
  reason = ref(''),
  message = ref('')
const initialDateMs = ref(0)

// 外观 B 状态与守卫（独立于 A/C，避免切肤或失权串草稿）
const MAX_REASON_LENGTH = 200
const bStartDate = ref(''),
  bStartTime = ref(''),
  bEndDate = ref(''),
  bEndTime = ref(''),
  bReason = ref(''),
  bFormError = ref(''),
  bErrorField = ref(''),
  submitting = ref(false),
  revoking = ref(false),
  confirmModal = ref(null),
  revokeModal = ref(null)
let modalSeq = 0

function resetModals() {
  confirmModal.value = null
  revokeModal.value = null
}

function resetBDraft(dateStr) {
  bStartDate.value = dateStr
  bEndDate.value = dateStr
  bStartTime.value = ''
  bEndTime.value = ''
  bReason.value = ''
  bFormError.value = ''
  bErrorField.value = ''
}

onLoad((q) => {
  const parsed = Number(q?.date)
  const base = Number.isFinite(parsed) && parsed > 0 ? parsed : time.value
  const d = dateKey(base)
  initialDateMs.value = base
  dates.value = [d, d]
  bStartDate.value = d
  bEndDate.value = d
})

const start = computed(() => toMs(dates.value[0], times.value[0]))
const end = computed(() => toMs(dates.value[1], times.value[1]))
const overlap = computed(() =>
  p.value && start.value < end.value
    ? impacts(
        p.value,
        records().map((r) => r.order),
        start.value,
        end.value,
      ).map(
        (o) =>
          o.time +
          ' · ' +
          (o.started ? '协调交接' : o.assigned ? '申请退出' : o.invitation ? '撤回邀请' : '付款暂留'),
      )
    : [],
)
function send() {
  if (!p.value) return
  if (end.value <= time.value) return toast('请假结束时间已过')
  message.value =
    applyLeave(
      p.value,
      records().map((r) => r.order),
      start.value,
      end.value,
      reason.value,
    ) || ''
  if (message.value) return toast(message.value)
  reason.value = ''
  times.value = ['', '']
  toast('已提交，请假时段暂停新单')
}
function revoke(leave) {
  if (!p.value || !p.value.leaves.includes(leave)) return
  leave.status = '已撤销'
  p.value.revision++
}
function decide(l, c, e) {
  const approved = +e.detail.value === 0
  if (c) {
    const error = decideLeave(
      p.value,
      l,
      c,
      records().find((r) => r.order.no === c.no)?.order,
      approved,
    )
    if (error) toast(error)
  } else l.status = approved ? '已批准' : '已驳回'
  tick()
}
const choices = ['客服核实通过', '客服驳回']

// === 外观 B 守卫、分类投影与确认流 ===
const staffKey = computed(() => {
  const w = p.value
  if (!w) return ''
  return [
    w.id,
    w.user,
    w.status || '',
    Boolean(w.bound),
    Boolean(w.disabled),
    Boolean(w.deleted),
    Boolean(w.accountDisabled),
  ].join('|')
})

watch(
  staffKey,
  (next, prev) => {
    if (prev !== undefined && next !== prev) {
      resetModals()
      resetBDraft(next ? dateKey(initialDateMs.value || time.value) : '')
    }
  },
  { flush: 'sync' },
)

watch(
  secondAppearance,
  () => {
    resetModals()
  },
  { flush: 'sync' },
)

onHide(() => {
  resetModals()
})

onUnload(() => {
  resetModals()
})

const liveOrders = computed(() => records().map((r) => r.order))

const bStart = computed(() => (bStartDate.value && bStartTime.value ? toMs(bStartDate.value, bStartTime.value) : NaN))
const bEnd = computed(() => (bEndDate.value && bEndTime.value ? toMs(bEndDate.value, bEndTime.value) : NaN))
const hasFullRange = computed(() => Number.isFinite(bStart.value) && Number.isFinite(bEnd.value))
const bCrossDay = computed(() => Boolean(bStartDate.value && bEndDate.value && bEndDate.value > bStartDate.value))

function daySpan(startDate, endDate) {
  if (!startDate || !endDate || endDate <= startDate) return 0
  const a = toMs(startDate, '00:00')
  const b = toMs(endDate, '00:00')
  return Math.max(0, Math.round((b - a) / 86_400_000))
}

function formatDuration(ms) {
  const totalMin = Math.round(ms / 60_000)
  if (totalMin <= 0) return ''
  const h = Math.floor(totalMin / 60)
  const m = totalMin % 60
  if (h && m) return h + ' 小时 ' + m + ' 分钟'
  if (h) return h + ' 小时'
  return m + ' 分钟'
}

function formatSpanText(sMs, eMs) {
  if (!Number.isFinite(sMs) || !Number.isFinite(eMs)) return ''
  const s = localTime(sMs)
  const e = localTime(eMs)
  const sameDay = s.slice(0, 10) === e.slice(0, 10)
  return s.slice(5) + ' 至 ' + (sameDay ? e.slice(11) : e.slice(5))
}

function safeServiceName(o) {
  if (o.name) return o.name
  if (o.item?.name) return o.item.name
  if (o.item?.id) return nameFor(o.item.id)
  return ''
}

// 白名单投影：绝不读取或透传患者、联系人、电话、地址、证件、授权、验证码。
// 付款待核实占位连单号和服务名也不展示。
function classifyImpact(o, workerId) {
  const sMs = o.started || o.start
  const eMs = workEnd(o)
  const timeText = o.time || formatSpanText(sMs, eMs)
  if (o.started) {
    return {
      category: 'in_service',
      categoryLabel: '服务中交接',
      kindLabel: '协调交接',
      tone: 'danger',
      timeText,
      serviceName: safeServiceName(o),
      no: o.no || '',
      note: '服务已开始，由客服核实并协调交接',
    }
  }
  if (o.assigned === workerId) {
    return {
      category: 'assigned',
      categoryLabel: '已接待服务',
      kindLabel: '退出审核',
      tone: 'orange',
      timeText,
      serviceName: safeServiceName(o),
      no: o.no || '',
      note: '提交后仍保留原安排，待客服核实退出',
    }
  }
  if (!o.assigned && o.invitation?.staff === workerId) {
    return {
      category: 'invite',
      categoryLabel: '待接邀请',
      kindLabel: '撤回邀请',
      tone: 'warn',
      timeText,
      serviceName: safeServiceName(o),
      no: o.no || '',
      note: '等待客服撤回本轮邀请或重新安排',
    }
  }
  return {
    category: 'payment_hold',
    categoryLabel: '付款待核实',
    kindLabel: '付款占位复核',
    tone: 'hold',
    timeText: formatSpanText(sMs, eMs),
    serviceName: '',
    no: '',
    note: '付款结果未明，不展示订单详情，由客服复核',
  }
}

function classifyCase(c) {
  if (c.kind === '协调交接') {
    return { category: 'in_service', categoryLabel: '服务中交接', kindLabel: '协调交接', tone: 'danger' }
  }
  if (c.kind === '退出审核') {
    return { category: 'assigned', categoryLabel: '已接待服务', kindLabel: '退出审核', tone: 'orange' }
  }
  if (c.kind === '撤回邀请') {
    return { category: 'invite', categoryLabel: '待接邀请', kindLabel: '撤回邀请', tone: 'warn' }
  }
  return { category: 'payment_hold', categoryLabel: '付款待核实', kindLabel: c.kind || '付款占位复核', tone: 'hold' }
}

const bRangeError = computed(() => {
  if (!p.value || !hasFullRange.value) return ''
  if (bStart.value >= bEnd.value) return '结束时间须晚于开始时间'
  if (bEnd.value <= time.value) return '请假结束时间已过，请重新选择'
  if (onLeave(p.value, bStart.value, bEnd.value)) return '该时段已有请假记录，请调整起止时间'
  return ''
})

const CATEGORY_ORDER = [
  ['invite', '待接邀请', 'warn'],
  ['assigned', '已接待服务', 'orange'],
  ['in_service', '服务中交接', 'danger'],
  ['payment_hold', '付款待核实', 'hold'],
]

function buildPreview(orders, worker, sMs, eMs) {
  const hits = impacts(worker, orders, sMs, eMs)
  const items = hits.map((o, idx) => {
    const info = classifyImpact(o, worker.id)
    return {
      key: info.category === 'payment_hold' ? 'hold-' + idx + '-' + (o.started || o.start) : info.category + '-' + o.no,
      ...info,
    }
  })
  const counts = CATEGORY_ORDER.map(([key, label, tone]) => ({
    key,
    label,
    tone,
    count: items.filter((x) => x.category === key).length,
  })).filter((x) => x.count > 0)
  return {
    hits,
    total: items.length,
    counts,
    items,
  }
}

function buildImpactSignature(worker, orders, sMs, eMs, reasonText) {
  const hits = impacts(worker, orders, sMs, eMs)
  return JSON.stringify([
    staffKey.value,
    worker.revision,
    sMs,
    eMs,
    reasonText,
    hits.map((o) => [
      o.no,
      o.version,
      o.status,
      o.hold,
      o.assigned,
      Boolean(o.started),
      o.invitation?.id || 0,
      o.invitation?.until || 0,
      o.start,
      o.started || 0,
      workEnd(o),
    ]),
  ])
}

const bPreview = computed(() => {
  if (!p.value || !hasFullRange.value || bRangeError.value) {
    return { visible: false, total: 0, counts: [], items: [] }
  }
  const res = buildPreview(liveOrders.value, p.value, bStart.value, bEnd.value)
  return { visible: true, total: res.total, counts: res.counts, items: res.items }
})

const bOverview = computed(() => {
  const w = p.value
  if (!w) return { name: '', title: '', stateLabel: '', stateTone: 'muted', zone: '北京时间' }
  const expired = Boolean(w.until) && w.until <= time.value
  let stateLabel = w.rest ? '休息中' : '接单中'
  let stateTone = w.rest ? 'muted' : 'ok'
  if (expired) {
    stateLabel = '资格到期'
    stateTone = 'danger'
  }
  return {
    name: w.name || '服务人员',
    title: w.title && w.title !== '服务人员' ? w.title : '',
    stateLabel,
    stateTone,
    zone: '北京时间',
  }
})

const bForm = computed(() => {
  const days = daySpan(bStartDate.value, bEndDate.value)
  const crossDayBadge = days >= 1 ? (days === 1 ? '次日' : '跨 ' + days + ' 天') : ''
  const validSpan = hasFullRange.value && bStart.value < bEnd.value && !bRangeError.value
  const durationText = validSpan
    ? (days >= 1 ? (days === 1 ? '跨至次日 · ' : '跨 ' + days + ' 天 · ') : '当日 · ') +
      '共 ' +
      formatDuration(bEnd.value - bStart.value)
    : ''
  return {
    startDate: bStartDate.value,
    startTime: bStartTime.value,
    endDate: bEndDate.value,
    endTime: bEndTime.value,
    reason: bReason.value,
    reasonLength: bReason.value.length,
    maxReasonLength: MAX_REASON_LENGTH,
    crossDay: bCrossDay.value,
    crossDayBadge,
    durationText,
    rangeError: bRangeError.value,
    formError: bFormError.value,
    errorField: bErrorField.value,
    ready: validSpan && Boolean(bReason.value.trim()),
    submitting: submitting.value,
  }
})

function leaveStatusOf(l) {
  if (l.status === '已撤销') return { label: '已撤销', tone: 'muted' }
  if (l.status === '已驳回') return { label: '已驳回', tone: 'danger' }
  if (l.end <= time.value) return { label: '已结束', tone: 'muted' }
  if (l.status === '已批准') return { label: '已批准', tone: 'ok' }
  return { label: '待处理', tone: 'warn' }
}

function caseResultTone(result) {
  if (!result || result === '待协调') return 'warn'
  if (result.startsWith('驳回')) return 'danger'
  if (result.includes('交接处理中')) return 'warn'
  if (result.includes('已批准') || result.includes('已撤回') || result.includes('已交接')) return 'ok'
  return 'muted'
}

function canRevokeLeave(l) {
  return Boolean(l && ['待处理', '已批准'].includes(l.status) && l.end > time.value)
}

function caseSignatureOf(l) {
  return JSON.stringify([l.status, (l.cases || []).map((c) => [c.no, c.version, c.kind, c.result])])
}

const bLeaves = computed(() => {
  const w = p.value
  if (!w || !Array.isArray(w.leaves)) return []
  return w.leaves.map((l) => {
    const st = leaveStatusOf(l)
    const crossDay = dateKey(l.end) > dateKey(l.start)
    return {
      no: l.no,
      timeText: formatSpanText(l.start, l.end),
      crossDay,
      statusLabel: st.label,
      statusTone: st.tone,
      reason: l.reason || '',
      canRevoke: canRevokeLeave(l),
      revoking: revoking.value && revokeModal.value?.leaveNo === l.no,
      cases: (l.cases || []).map((c, idx) => {
        const cls = classifyCase(c)
        return {
          key: l.no + '-' + idx,
          ...cls,
          timeText: c.time || '',
          no: cls.category === 'payment_hold' ? '' : c.no || '',
          resultLabel: c.result || '待协调',
          resultTone: caseResultTone(c.result),
        }
      }),
    }
  })
})

const previewActions = computed(() => {
  if (!demoMode || !p.value || !Array.isArray(p.value.leaves)) return []
  const out = []
  for (const l of p.value.leaves) {
    if (l.status !== '待处理') continue
    if (!l.cases?.length) {
      out.push({ label: l.no + ' · 客服整单批准', leaveNo: l.no, caseNo: '', approved: true, staffKey: staffKey.value })
      out.push({ label: l.no + ' · 客服整单驳回', leaveNo: l.no, caseNo: '', approved: false, staffKey: staffKey.value })
      continue
    }
    for (const c of l.cases) {
      if (c.result !== '待协调') continue
      const cls = classifyCase(c)
      const tag = cls.category === 'payment_hold' ? cls.categoryLabel : c.no
      out.push({ label: l.no + ' · ' + tag + ' 核实通过', leaveNo: l.no, caseNo: c.no, approved: true, staffKey: staffKey.value })
      out.push({ label: l.no + ' · ' + tag + ' 驳回', leaveNo: l.no, caseNo: c.no, approved: false, staffKey: staffKey.value })
    }
  }
  return out
})

const previewActionLabels = computed(() => previewActions.value.map((x) => x.label))

function onChangeDate({ index, value }) {
  if (!value) return
  if (index === 0) {
    bStartDate.value = value
    if (!bEndDate.value || bEndDate.value < value) bEndDate.value = value
  } else {
    bEndDate.value = value
  }
  bFormError.value = ''
  bErrorField.value = ''
}

function onChangeTime({ index, value }) {
  if (!value) return
  if (index === 0) bStartTime.value = value
  else bEndTime.value = value
  bFormError.value = ''
  bErrorField.value = ''
}

function onInputReason(value) {
  bReason.value = String(value ?? '').slice(0, MAX_REASON_LENGTH)
  if (bErrorField.value === 'reason') {
    bFormError.value = ''
    bErrorField.value = ''
  }
}

function validateBeforeSubmit() {
  if (!bStartDate.value || !bStartTime.value || !bEndDate.value || !bEndTime.value) {
    return { field: 'time', message: '请选择完整的开始和结束时间' }
  }
  if (!hasFullRange.value || bStart.value >= bEnd.value) {
    return { field: 'time', message: '结束时间须晚于开始时间' }
  }
  if (bEnd.value <= time.value) {
    return { field: 'time', message: '请假结束时间已过，请重新选择' }
  }
  if (onLeave(p.value, bStart.value, bEnd.value)) {
    return { field: 'time', message: '该时段已有请假记录，请调整起止时间' }
  }
  if (!bReason.value.trim()) {
    return { field: 'reason', message: '请填写请假原因' }
  }
  return null
}

function openSubmit() {
  if (!shown.value || !p.value || submitting.value) return
  tick()
  if (!shown.value || !p.value) return
  const invalid = validateBeforeSubmit()
  if (invalid) {
    bFormError.value = invalid.message
    bErrorField.value = invalid.field
    toast(invalid.message)
    return
  }
  bFormError.value = ''
  bErrorField.value = ''
  const orders = records().map((r) => r.order)
  const reasonText = bReason.value.trim()
  const preview = buildPreview(orders, p.value, bStart.value, bEnd.value)
  confirmModal.value = {
    id: ++modalSeq,
    staffKey: staffKey.value,
    start: bStart.value,
    end: bEnd.value,
    crossDay: bCrossDay.value,
    spanText: formatSpanText(bStart.value, bEnd.value),
    durationText: formatDuration(bEnd.value - bStart.value),
    reason: reasonText,
    total: preview.total,
    counts: preview.counts,
    items: preview.items,
    signature: buildImpactSignature(p.value, orders, bStart.value, bEnd.value, reasonText),
    changed: false,
  }
}

function closeConfirm() {
  if (submitting.value) return
  confirmModal.value = null
}

function confirmSubmit(token) {
  const modal = confirmModal.value
  if (submitting.value || !shown.value || !p.value || !modal || modal.id !== token) return
  if (modal.staffKey !== staffKey.value) {
    resetModals()
    return
  }
  submitting.value = true
  try {
    tick()
    if (!shown.value || !p.value || staffKey.value !== modal.staffKey || confirmModal.value?.id !== token) {
      resetModals()
      return
    }
    if (modal.end <= time.value) {
      confirmModal.value = null
      bFormError.value = '请假结束时间已过，请重新选择'
      bErrorField.value = 'time'
      toast(bFormError.value)
      return
    }
    if (onLeave(p.value, modal.start, modal.end)) {
      confirmModal.value = null
      bFormError.value = '该时段已有请假记录，请调整起止时间'
      bErrorField.value = 'time'
      toast(bFormError.value)
      return
    }
    const orders = records().map((r) => r.order)
    const liveSig = buildImpactSignature(p.value, orders, modal.start, modal.end, modal.reason)
    if (liveSig !== modal.signature) {
      const preview = buildPreview(orders, p.value, modal.start, modal.end)
      confirmModal.value = {
        ...modal,
        id: ++modalSeq,
        total: preview.total,
        counts: preview.counts,
        items: preview.items,
        signature: liveSig,
        changed: true,
      }
      toast('受影响预约已变化，请重新核对')
      return
    }
    const err = applyLeave(p.value, orders, modal.start, modal.end, modal.reason)
    if (err) {
      confirmModal.value = null
      bFormError.value = err
      toast(err)
      return
    }
    confirmModal.value = null
    bStartTime.value = ''
    bEndTime.value = ''
    bReason.value = ''
    bFormError.value = ''
    bErrorField.value = ''
    tick()
    toast('已提交，请假时段暂停新单')
  } finally {
    submitting.value = false
  }
}

function openRevoke(leaveNo) {
  if (!shown.value || !p.value || revoking.value) return
  tick()
  if (!shown.value || !p.value) return
  const live = p.value.leaves?.find((l) => l.no === leaveNo)
  if (!canRevokeLeave(live)) return toast('该请假记录已不能撤销')
  const cases = live.cases || []
  const handledCount = cases.filter((c) => c.result && c.result !== '待协调').length
  const pendingCount = cases.length - handledCount
  revokeModal.value = {
    id: ++modalSeq,
    staffKey: staffKey.value,
    leaveNo: live.no,
    spanText: formatSpanText(live.start, live.end),
    handledCount,
    pendingCount,
    signature: caseSignatureOf(live),
    changed: false,
  }
}

function closeRevoke() {
  if (revoking.value) return
  revokeModal.value = null
}

function confirmRevoke(token) {
  const modal = revokeModal.value
  if (revoking.value || !shown.value || !p.value || !modal || modal.id !== token) return
  if (modal.staffKey !== staffKey.value) {
    resetModals()
    return
  }
  revoking.value = true
  try {
    tick()
    if (!shown.value || !p.value || staffKey.value !== modal.staffKey || revokeModal.value?.id !== token) {
      resetModals()
      return
    }
    const live = p.value.leaves?.find((l) => l.no === modal.leaveNo)
    if (!canRevokeLeave(live)) {
      revokeModal.value = null
      toast('请假状态已更新，当前不可撤销')
      return
    }
    const liveSig = caseSignatureOf(live)
    if (liveSig !== modal.signature) {
      const cases = live.cases || []
      const handledCount = cases.filter((c) => c.result && c.result !== '待协调').length
      revokeModal.value = {
        ...modal,
        id: ++modalSeq,
        handledCount,
        pendingCount: cases.length - handledCount,
        signature: liveSig,
        changed: true,
      }
      toast('逐单处理进度已更新，请重新核对')
      return
    }
    live.status = '已撤销'
    p.value.revision++
    revokeModal.value = null
    tick()
    toast('已撤销请假，已处理结果不变')
  } finally {
    revoking.value = false
  }
}

function previewDecide(index) {
  if (!demoMode || !shown.value || !p.value) return
  const item = previewActions.value[index]
  if (!item || item.staffKey !== staffKey.value) return
  tick()
  if (!shown.value || !p.value || staffKey.value !== item.staffKey) return
  const liveLeave = p.value.leaves?.find((l) => l.no === item.leaveNo)
  if (!liveLeave || liveLeave.status !== '待处理') return toast('请假记录已更新')
  if (item.caseNo) {
    const liveCase = (liveLeave.cases || []).find((c) => c.no === item.caseNo)
    if (!liveCase || liveCase.result !== '待协调') return toast('该笔处理结果已更新')
    const liveOrder = records().find((r) => r.order.no === item.caseNo)?.order
    const err = decideLeave(p.value, liveLeave, liveCase, liveOrder, item.approved)
    if (err) toast(err)
    else toast(item.approved ? '已模拟客服核实通过' : '已模拟客服驳回')
  } else {
    liveLeave.status = item.approved ? '已批准' : '已驳回'
    toast(item.approved ? '已模拟客服批准请假' : '已模拟客服驳回请假')
  }
  tick()
}

function onConfirmTap(event) {
  if (confirmModal.value) confirmSubmit(Number(event?.currentTarget?.dataset?.id ?? confirmModal.value.id))
}

function onRevokeConfirmTap(event) {
  if (revokeModal.value) confirmRevoke(Number(event?.currentTarget?.dataset?.id ?? revokeModal.value.id))
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveLeave from './components/live_leave.vue'
import { useLiveStaffLeave } from './live-leave.js'
const {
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
  maxReasonLength,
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
} = useLiveStaffLeave()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="secondAppearance && (confirmModal || revokeModal) ? 'overflow:hidden' : ''" />
  <view v-if="secondAppearance" class="care-page bc care-second">
    <view class="care-header"><custom-page-header back title="请假与处理进度" /></view>
    <leave-second
      v-if="p"
      :overview="bOverview"
      :form="bForm"
      :preview="bPreview"
      :leaves="bLeaves"
      :demo-mode="demoMode"
      :preview-action-labels="previewActionLabels"
      @change-date="onChangeDate"
      @change-time="onChangeTime"
      @input-reason="onInputReason"
      @open-submit="openSubmit"
      @open-revoke="openRevoke"
      @preview-decide="previewDecide"
    />
    <view v-else class="b-unavailable">
      <image class="b-unavailable-art" src="/static/care/order-blank.svg" aria-hidden="true" />
      <view class="b-unavailable-title">当前无法查看请假与进度</view>
      <view class="b-unavailable-desc">请返回核对服务人员身份后再试。</view>
      <view class="bc-line b-unavailable-btn" hover-class="bc-press" aria-role="button" @tap="back">返回上一页</view>
    </view>

    <custom-panel
      v-if="p && confirmModal"
      :key="'submit-' + confirmModal.id"
      title="确认请假申请"
      second
      sensitive
      @close="closeConfirm"
    >
      <view class="b-modal">
        <view v-if="confirmModal.changed" class="b-modal-alert">
          受影响预约或排班状态已变化，请重新核对后再提交。
        </view>
        <view class="b-modal-row">
          <text class="b-modal-key">请假时段</text>
          <text class="b-modal-val">
            <text v-if="confirmModal.crossDay" class="b-modal-tag">跨天</text>{{ confirmModal.spanText }}
          </text>
        </view>
        <view class="b-modal-row">
          <text class="b-modal-key">时长</text>
          <text class="b-modal-val">{{ confirmModal.durationText }}</text>
        </view>
        <view class="b-modal-row reason">
          <text class="b-modal-key">请假原因</text>
          <text class="b-modal-val b-modal-reason">{{ confirmModal.reason }}</text>
        </view>
        <view class="b-modal-section">
          <view class="b-modal-head">
            <text>受影响预约</text>
            <text class="b-modal-count" :class="{ busy: confirmModal.total > 0 }">{{ confirmModal.total }} 笔</text>
          </view>
          <view v-if="!confirmModal.total" class="b-modal-note">
            当前无重叠预约，提交后仅暂停该时段新单。
          </view>
          <view v-else class="b-modal-list">
            <view v-for="item in confirmModal.items" :key="item.key" class="b-modal-item">
              <view class="b-modal-item-top">
                <text class="b-modal-item-cat">{{ item.categoryLabel }}</text>
                <text class="b-modal-item-kind">{{ item.kindLabel }}</text>
              </view>
              <view class="b-modal-item-time">{{ item.timeText }}</view>
              <view v-if="item.serviceName || item.no" class="b-modal-item-sub">
                <text v-if="item.serviceName">{{ item.serviceName }}</text>
                <text v-if="item.serviceName && item.no"> · </text>
                <text v-if="item.no">{{ item.no }}</text>
              </view>
              <view v-else-if="item.note" class="b-modal-item-sub">{{ item.note }}</view>
            </view>
          </view>
        </view>
        <view class="b-modal-foot-note">仅暂停冲突新单，已接服务仍须履约。</view>
        <view class="b-modal-actions">
          <view class="bc-line b-modal-cancel" hover-class="bc-press" aria-role="button" @tap="closeConfirm">返回修改</view>
          <view
            class="bc-primary b-modal-confirm"
            :class="{ disabled: submitting }"
            hover-class="bc-press"
            aria-role="button"
            :data-id="confirmModal.id"
            @tap="onConfirmTap"
          >{{ submitting ? '提交中...' : '确认提交' }}</view>
        </view>
      </view>
    </custom-panel>

    <custom-panel
      v-if="p && revokeModal"
      :key="'revoke-' + revokeModal.id"
      title="确认撤销请假"
      second
      sensitive
      @close="closeRevoke"
    >
      <view class="b-modal">
        <view v-if="revokeModal.changed" class="b-modal-alert">
          逐单处理进度已更新，请重新核对后再撤销。
        </view>
        <view class="b-modal-row">
          <text class="b-modal-key">请假时段</text>
          <text class="b-modal-val">{{ revokeModal.spanText }}</text>
        </view>
        <view class="b-modal-row">
          <text class="b-modal-key">处理情况</text>
          <text class="b-modal-val">已处理 {{ revokeModal.handledCount }} 笔 · 待协调 {{ revokeModal.pendingCount }} 笔</text>
        </view>
        <view class="b-modal-alert warn">
          撤销后该时段按当前排班与实际占用重新开放接单；已完成的改派、撤回或退出结果不会因撤销被恢复。
        </view>
        <view class="b-modal-actions">
          <view class="bc-line b-modal-cancel" hover-class="bc-press" aria-role="button" @tap="closeRevoke">暂不撤销</view>
          <view
            class="b-modal-danger"
            :class="{ disabled: revoking }"
            hover-class="bc-press"
            aria-role="button"
            :data-id="revokeModal.id"
            @tap="onRevokeConfirmTap"
          >{{ revoking ? '撤销中...' : '确认撤销' }}</view>
        </view>
      </view>
    </custom-panel>
  </view>
  <view v-else-if="p" class="care-page bc care-work" :class="{ 'care-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!thirdAppearance" back title="请假与处理进度" /></view>
    <view class="bc-card">
      <view class="bc-title">申请请假</view>
      <view v-for="(label, i) in ['开始', '结束']" :key="i" class="bc-row">
        {{ label
        }}<picker class="day" mode="date" :value="dates[i]" @change="dates[i] = $event.detail.value"
          ><view class="backlink">{{ dates[i] }} ›</view></picker
        >
        <picker class="time" mode="time" @change="times[i] = $event.detail.value"
          ><view class="backlink">{{ times[i] || '选择时间' }} ›</view></picker
        >
      </view>
      <textarea
        class="reason"
        v-model="reason"
        placeholder="填写请假原因，仅本人和有权限的工作人员可见"
        :cursor-spacing="100"
      />
      <view v-if="start < end" class="bc-alert"
        >重叠预约 {{ overlap.length }} 笔<view v-for="(s, i) in overlap" :key="i">{{ s }}</view></view
      >
      <view class="bc-note">提交后暂停该时段新单，已接服务仍须履约，等待客服逐笔处理。</view>
      <view class="bc-bad" v-if="message">{{ message }}</view>
      <view class="bc-primary submit" @tap="send">提交申请</view>
    </view>
    <view class="bc-card">
      <view class="bc-title">处理进度</view>
      <view class="bc-note" v-if="!p.leaves.length">暂无请假记录</view>
      <view v-for="l in p.leaves" :key="l.no">
        <view class="bc-row"
          ><view
            >{{ localTime(l.start) }}<view>至 {{ localTime(l.end) }}</view></view
          >
          <text class="bc-tag">{{ l.end <= time ? '已结束' : l.status }}</text></view
        >
        <view class="bc-note">{{ l.reason }}</view>
        <view v-for="c in l.cases" :key="c.no" class="bc-row">
          <view
            >{{ c.kind }} · {{ c.result }}<view class="bc-note">{{ c.time }}</view></view
          >
          <picker
            v-if="c.result === '待协调' && l.status === '待处理'"
            :range="choices"
            @change="decide(l, c, $event)"
            ><view class="bc-chip">模拟客服</view></picker
          >
        </view>
        <view v-if="l.status === '待处理' && !l.cases.length"
          ><picker :range="choices" @change="decide(l, null, $event)"
            ><view class="bc-note">开发预览 · 模拟客服处理 ›</view></picker
          ></view
        >
        <view
          v-if="['待处理', '已批准'].includes(l.status) && l.end > time"
          class="backlink revoke bc-bad"
          @tap="revoke(l)"
        >撤销请假<text class="revoke-note">已处理的改派不变</text></view>
      </view>
    </view>
  </view>
  <view v-else-if="thirdAppearance" class="care-page care-third">
    <view class="care-header"><custom-page-header back title="请假与处理进度" /></view>
    <custom-page-status compact theme-class="care-state" kind="empty" title="当前无法查看，请返回核对服务人员身份。" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="confirmModal ? 'overflow:hidden' : ''" />
  <LiveLeave class="live-leave-content"
    :second="!!secondAppearance"
    :third="!!thirdAppearance"
    :mode="mode"
    :page-title="pageTitle"
    :ready="ready"
    :loading="loading"
    :busy="busy"
    :error="error"
    :readback-warning="readbackWarning"
    :invalid-query="invalidQuery"
    :scope-denied="scopeDenied"
    :terminal-error="terminalError"
    :can-retry="canRetry"
    :notice="notice"
    :notice-tone="noticeTone"
    :availability="availability"
    :can-toggle-availability="canToggleAvailability"
    :changing-availability="changingAvailability"
    :leaves="leaves"
    :withdrawing-leave-no="withdrawingLeaveNo"
    :start-date="startDate"
    :start-time="startTime"
    :end-date="endDate"
    :end-time="endTime"
    :parsed-span="parsedSpan"
    :leave-reason="leaveReason"
    :max-reason-length="maxReasonLength"
    :leave-form-error="leaveFormError"
    :leave-error-field="leaveErrorField"
    :preview="preview"
    :previewing="previewing"
    :submitting-leave="submittingLeave"
    :can-preview-leave="canPreviewLeave"
    :can-submit-leave="canSubmitLeave"
    :exit-order="exitOrder"
    :exit-result="exitResult"
    :exit-result-state="exitResultState"
    :exit-order-missing="exitOrderMissing"
    :exit-reason="exitReason"
    :exit-form-error="exitFormError"
    :submitting-exit="submittingExit"
    :can-submit-exit="canSubmitExit"
    :confirm-modal="confirmModal"
    @reload="reload"
    @back="goBack"
    @toggle-availability="openAvailabilityConfirm"
    @change-start-date="setStartDate"
    @change-start-time="setStartTime"
    @change-end-date="setEndDate"
    @change-end-time="setEndTime"
    @input-leave-reason="setLeaveReason"
    @preview-leave="requestPreview"
    @open-submit-leave="openSubmitLeaveConfirm"
    @open-withdraw="openWithdrawConfirm"
    @input-exit-reason="setExitReason"
    @open-submit-exit="openExitConfirm"
    @cancel-confirm="cancelConfirm"
    @confirm-action="confirmAction"
  />
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.revoke-note { color:#566d60; font-weight:400; font-size:12px; margin-left:10px; }
.b-unavailable {
  padding: 96rpx 40rpx;
  text-align: center;
  color: var(--care-text);
}
.b-unavailable-art {
  width: 128rpx;
  height: 136rpx;
  margin: 0 auto 20rpx;
  display: block;
}
.b-unavailable-title {
  font-size: max(16px, 32rpx);
  font-weight: 650;
}
.b-unavailable-desc {
  margin-top: 10rpx;
  font-size: max(13px, 26rpx);
  color: var(--care-muted);
}
.b-unavailable-btn {
  display: inline-flex;
  margin-top: 32rpx;
  min-height: 44px;
  padding: 0 36rpx;
}
.b-modal {
  padding-top: 8rpx;
  font-size: max(14px, 27rpx);
  line-height: 1.5;
  color: var(--care-text);
  font-variant-numeric: tabular-nums;
  overflow-wrap: anywhere;
}
.b-modal-alert {
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: #fff2ef;
  border: 1px solid #f3c4b9;
  color: #b0301b;
  font-size: max(12px, 24rpx);
  margin-bottom: 18rpx;
}
.b-modal-alert.warn {
  background: #fff6e8;
  border-color: #f3d2a8;
  color: #9a4b0b;
  margin-top: 18rpx;
  margin-bottom: 0;
}
.b-modal-row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 18rpx;
  padding: 14rpx 0;
  border-bottom: 1px solid var(--care-border);
}
.b-modal-row.reason {
  flex-direction: column;
  gap: 6rpx;
}
.b-modal-key {
  flex: none;
  color: var(--care-muted);
  font-size: max(13px, 25rpx);
}
.b-modal-val {
  flex: 1;
  min-width: 0;
  text-align: right;
  font-weight: 600;
}
.b-modal-reason {
  text-align: left;
  font-weight: 400;
  color: var(--care-text);
}
.b-modal-tag {
  display: inline-block;
  margin-right: 10rpx;
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(11px, 22rpx);
  font-weight: 600;
}
.b-modal-section {
  margin-top: 18rpx;
}
.b-modal-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-weight: 600;
}
.b-modal-count {
  font-size: max(12px, 24rpx);
  color: #1b6f4a;
}
.b-modal-count.busy {
  color: #b64b16;
}
.b-modal-note {
  margin-top: 10rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: #edf8f2;
  color: #1b6f4a;
  font-size: max(12px, 24rpx);
}
.b-modal-list {
  display: flex;
  flex-direction: column;
  gap: 10rpx;
  margin-top: 12rpx;
}
.b-modal-item {
  padding: 14rpx 16rpx;
  border-radius: 10rpx;
  background: #faf8f5;
  border: 1px solid #eae4dc;
}
.b-modal-item-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
}
.b-modal-item-cat {
  font-size: max(12px, 23rpx);
  font-weight: 600;
  color: #b64b16;
}
.b-modal-item-kind {
  font-size: max(12px, 23rpx);
  color: var(--care-text);
}
.b-modal-item-time {
  margin-top: 6rpx;
  font-size: max(13px, 25rpx);
  font-weight: 600;
}
.b-modal-item-sub {
  margin-top: 4rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}
.b-modal-foot-note {
  margin-top: 16rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.45;
}
.b-modal-actions {
  display: flex;
  gap: 16rpx;
  margin-top: 24rpx;
}
.b-modal-cancel {
  flex: 0.9;
  min-height: 46px;
  border-radius: 10rpx;
}
.b-modal-confirm {
  flex: 1.25;
  min-height: 46px;
  border-radius: 10rpx;
}
.b-modal-danger {
  flex: 1.25;
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 46px;
  border-radius: 10rpx;
  background: #c83b24;
  color: #ffffff;
  font-size: max(14px, 28rpx);
  font-weight: 650;
  user-select: none;
}
.b-modal-confirm.disabled,
.b-modal-danger.disabled {
  opacity: 0.6;
}
.care-third .day { margin-left:auto; }
.care-third .day .backlink, .care-third .time .backlink {
  justify-content:center; background:var(--care-tint); padding:0 14rpx; border-radius:14rpx;
}
.care-third .time { min-width:140rpx; }
.care-third .reason { min-height:210rpx; }
.care-third .submit { margin-top:24rpx; }
/* #endif */
</style>
