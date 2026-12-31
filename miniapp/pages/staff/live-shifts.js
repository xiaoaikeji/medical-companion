import { computed, ref, shallowRef } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { useStaffScope } from './live-scope.js'
import { readStaffScheduleEdit, previewStaffScheduleEdit, confirmStaffScheduleEdit } from '@/request/staff-schedule-edit.js'
import { day as DAY_MS, localTime } from '@/utils/format.js'

export const WEEKDAY_NAMES = Object.freeze({
  1: '周一',
  2: '周二',
  3: '周三',
  4: '周四',
  5: '周五',
  6: '周六',
  7: '周日',
})

export const SOURCE_LABELS = Object.freeze({
  date: '单日排班',
  weekly: '每周排班',
  none: '未设置',
})

export const STATE_LABELS = Object.freeze({
  scheduled: '已排班',
  rest: '全天休息',
  unset: '暂未设置',
})

export const MODE_LABELS = Object.freeze({
  work: '安排工作时段',
  rest: '设为全天休息',
  restore: '恢复每周排班',
})

export const AFFECTED_KIND_LABELS = Object.freeze({
  held: '待付款占用',
  payment_unknown: '支付待确认',
  invited: '已发出邀请',
  accepted: '已接单预约',
  serving: '服务中预约',
})

const DATE_RE = /^[1-9]\d{3}-\d{2}-\d{2}$/
const WEEKDAY_RE = /^[1-7]$/
const START_TIME_RE = /^(?:[01]\d|2[0-3]):[0-5]\d$/
const positiveInt = (value) => Number.isSafeInteger(value) && value > 0
const isPlainObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value)

export function isValidDateKey(value) {
  if (typeof value !== 'string' || !DATE_RE.test(value)) return false
  const iso = value + 'T00:00:00.000Z'
  const ms = Date.parse(iso)
  return Number.isFinite(ms) && new Date(ms).toISOString() === iso
}

export function isValidWeekdayKey(value) {
  return typeof value === 'string' && WEEKDAY_RE.test(value)
}

export function isValidScheduleDay(value) {
  return isValidWeekdayKey(value) || isValidDateKey(value)
}

export function parseRouteDay(query) {
  if (!isPlainObject(query)) return ''
  const keys = Object.keys(query)
  if (keys.length !== 1 || keys[0] !== 'day' || !Object.prototype.hasOwnProperty.call(query, 'day')) return ''
  return isValidScheduleDay(query.day) ? query.day : ''
}

export function beijingDateKey(ms = Date.now()) {
  if (!Number.isFinite(ms) || ms <= 0) return ''
  const text = localTime(ms)
  const key = typeof text === 'string' ? text.slice(0, 10) : ''
  return isValidDateKey(key) ? key : ''
}

export function shiftDateKey(dateStr, deltaDays) {
  if (!isValidDateKey(dateStr) || !Number.isSafeInteger(deltaDays)) return ''
  const base = Date.parse(dateStr + 'T00:00:00.000Z')
  const target = base + deltaDays * DAY_MS
  if (!Number.isFinite(target)) return ''
  const next = new Date(target).toISOString().slice(0, 10)
  return isValidDateKey(next) ? next : ''
}

export function weekdayOfDate(dateStr) {
  if (!isValidDateKey(dateStr)) return ''
  const d = new Date(Date.parse(dateStr + 'T00:00:00.000Z')).getUTCDay()
  return String(d === 0 ? 7 : d)
}

export function formatDayTitle(day) {
  if (isValidWeekdayKey(day)) return '每' + WEEKDAY_NAMES[day]
  if (isValidDateKey(day)) return day + ' ' + WEEKDAY_NAMES[weekdayOfDate(day)]
  return ''
}

export function isValidStartTime(value) {
  return typeof value === 'string' && START_TIME_RE.test(value)
}

export function isValidEndTime(value) {
  return isValidStartTime(value) || value === '24:00'
}

function toMinutes(text) {
  if (text === '24:00') return 1440
  if (!isValidStartTime(text)) return null
  return Number(text.slice(0, 2)) * 60 + Number(text.slice(3))
}

function fromMinutes(total) {
  if (total === 1440) return '24:00'
  const clamped = Math.max(0, Math.min(1439, total))
  return String(Math.floor(clamped / 60)).padStart(2, '0') + ':' + String(clamped % 60).padStart(2, '0')
}

export function formatAffectedRange(fromIso, toIso) {
  const fromMs = typeof fromIso === 'string' ? Date.parse(fromIso) : NaN
  const toMs = typeof toIso === 'string' ? Date.parse(toIso) : NaN
  if (!Number.isFinite(fromMs) || !Number.isFinite(toMs) || fromMs <= 0 || toMs <= 0) return '时间待核对'
  const fromText = localTime(fromMs)
  const toText = localTime(toMs)
  if (fromText.slice(0, 10) === toText.slice(0, 10)) {
    return fromText + ' – ' + toText.slice(11)
  }
  return fromText + ' 至 ' + toText
}

export function formatSlotView(slot, serviceMap) {
  const start = slot?.start || ''
  const end = slot?.end || ''
  if (slot?.service_ids === null) {
    return {
      start,
      end,
      restricted: false,
      serviceIds: null,
      serviceText: '不限服务项目',
      unknownIds: Object.freeze([]),
      hasUnknown: false,
    }
  }
  const ids = Array.isArray(slot?.service_ids) ? slot.service_ids.slice() : []
  const unknownIds = ids.filter((id) => !serviceMap.has(id))
  const labels = ids.map((id) => (serviceMap.has(id) ? serviceMap.get(id) : '历史/已移除项目 #' + id))
  return {
    start,
    end,
    restricted: true,
    serviceIds: Object.freeze(ids),
    serviceText: labels.join('、'),
    unknownIds: Object.freeze(unknownIds),
    hasUnknown: unknownIds.length > 0,
  }
}

export function projectScheduleView(raw) {
  const services = Object.freeze((raw.services || []).map((s) => Object.freeze({ id: s.id, name: s.name })))
  const serviceMap = new Map(services.map((s) => [s.id, s.name]))
  const slots = Object.freeze((raw.slots || []).map((slot) => Object.freeze(formatSlotView(slot, serviceMap))))
  const isWeekly = isValidWeekdayKey(raw.day)
  const weekdayLabel = isWeekly ? WEEKDAY_NAMES[raw.day] : WEEKDAY_NAMES[weekdayOfDate(raw.day)] || ''
  return Object.freeze({
    day: raw.day,
    isWeekly,
    title: formatDayTitle(raw.day),
    weekdayLabel,
    source: raw.source,
    sourceLabel: SOURCE_LABELS[raw.source] || '未知来源',
    state: raw.state,
    stateLabel: STATE_LABELS[raw.state] || '未知状态',
    canRestore: raw.source === 'date',
    services,
    slots,
    hasUnknownServices: slots.some((slot) => slot.hasUnknown),
  })
}

export function projectPreviewView(preview, editor) {
  const services = editor.services || []
  const serviceMap = new Map(services.map((s) => [s.id, s.name]))
  const slots = Object.freeze((preview.slots || []).map((slot) => Object.freeze(formatSlotView(slot, serviceMap))))
  const affected = Object.freeze(
    (preview.affected || []).map((item) =>
      Object.freeze({
        kind: item.kind,
        kindLabel: AFFECTED_KIND_LABELS[item.kind] || '相关预约',
        from: item.from,
        to: item.to,
        rangeText: formatAffectedRange(item.from, item.to),
      }),
    ),
  )
  const beforeSummary =
    (SOURCE_LABELS[editor.source] || '未知来源') +
    ' · ' +
    (STATE_LABELS[editor.state] || '未知状态') +
    (editor.slots.length ? '（' + editor.slots.length + ' 个时段）' : '')
  return Object.freeze({
    day: preview.day,
    title: formatDayTitle(preview.day),
    mode: preview.mode,
    modeLabel: MODE_LABELS[preview.mode] || preview.mode,
    beforeSummary,
    source: preview.source,
    sourceLabel: SOURCE_LABELS[preview.source] || '未知来源',
    state: preview.state,
    stateLabel: STATE_LABELS[preview.state] || '未知状态',
    slots,
    hasUnknownServices: slots.some((slot) => slot.hasUnknown),
    affectedCount: affected.length,
    affected,
    contactRequired: preview.contact_required,
  })
}

export function sameSlots(left, right) {
  if (!Array.isArray(left) || !Array.isArray(right) || left.length !== right.length) return false
  for (let i = 0; i < left.length; i += 1) {
    const a = left[i]
    const b = right[i]
    if (!a || !b || a.start !== b.start || a.end !== b.end) return false
    if (a.service_ids === null || b.service_ids === null) {
      if (a.service_ids !== b.service_ids) return false
    } else {
      if (!Array.isArray(a.service_ids) || !Array.isArray(b.service_ids)) return false
      if (a.service_ids.length !== b.service_ids.length) return false
      for (let j = 0; j < a.service_ids.length; j += 1) {
        if (a.service_ids[j] !== b.service_ids[j]) return false
      }
    }
  }
  return true
}

export function sameAffected(left, right) {
  if (!Array.isArray(left) || !Array.isArray(right) || left.length !== right.length) return false
  for (let i = 0; i < left.length; i += 1) {
    const a = left[i]
    const b = right[i]
    if (!a || !b || a.kind !== b.kind || a.from !== b.from || a.to !== b.to) return false
  }
  return true
}

export function sameReceipt(preview, receipt) {
  return (
    !!preview &&
    !!receipt &&
    preview.day === receipt.day &&
    preview.source === receipt.source &&
    preview.state === receipt.state &&
    preview.mode === receipt.mode &&
    preview.contact_required === receipt.contact_required &&
    sameSlots(preview.slots, receipt.slots) &&
    sameAffected(preview.affected, receipt.affected)
  )
}

export function isScopeAuthError(error) {
  return (
    ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code) ||
    error?.statusCode === 401 ||
    error?.statusCode === 403
  )
}

export function draftSignature(mode, draftSlots) {
  const rows = Array.isArray(draftSlots)
    ? draftSlots.map((slot) => ({
        start: slot?.start ?? '',
        end: slot?.end ?? '',
        restricted: !!slot?.restricted,
        serviceIds: slot?.restricted
          ? (Array.isArray(slot.serviceIds) ? slot.serviceIds.slice().sort((a, b) => a - b) : [])
          : null,
      }))
    : []
  return JSON.stringify({ mode, rows })
}

export function buildValidatedForm(editor, mode, draftSlots) {
  if (!editor || !Array.isArray(editor.services)) {
    return { error: '请重新读取排班后再操作' }
  }
  if (!['work', 'rest', 'restore'].includes(mode)) {
    return { error: '请选择有效的排班方式' }
  }
  if (mode === 'restore') {
    if (editor.source !== 'date') return { error: '当前并非单日调整，无法恢复每周排班' }
    return { form: { mode: 'restore', slots: [] } }
  }
  if (mode === 'rest') {
    return { form: { mode: 'rest', slots: [] } }
  }
  if (!Array.isArray(draftSlots) || draftSlots.length === 0) {
    return { error: '请至少添加一个工作时段，或选择“设为全天休息”' }
  }
  const availableIds = new Set(editor.services.map((s) => s.id))
  const normalized = []
  for (let i = 0; i < draftSlots.length; i += 1) {
    const slot = draftSlots[i]
    const label = '第 ' + (i + 1) + ' 个时段'
    if (!slot || !isValidStartTime(slot.start)) {
      return { error: label + '开始时间无效（需为 00:00 至 23:59，24:00 仅可作为结束时间）' }
    }
    if (!isValidEndTime(slot.end)) {
      return { error: label + '结束时间无效（需为 00:00 至 24:00）' }
    }
    if (slot.start >= slot.end) {
      return { error: label + '结束时间必须晚于开始时间；跨日请分两天设置' }
    }
    let serviceIds = null
    if (slot.restricted) {
      if (!Array.isArray(slot.serviceIds) || slot.serviceIds.length === 0) {
        return { error: label + '已开启限定服务项目，请至少选择一项当前可接服务，或明确切换为“不限服务项目”' }
      }
      const unique = []
      const seen = new Set()
      const unknown = []
      for (const id of slot.serviceIds) {
        if (!positiveInt(id)) return { error: label + '包含无效的服务项目编号，请重新核对' }
        if (seen.has(id)) continue
        seen.add(id)
        if (!availableIds.has(id)) unknown.push(id)
        else unique.push(id)
      }
      if (unknown.length > 0) {
        return {
          error:
            label +
            '包含历史或已移除的服务项目（#' +
            unknown.join('、#') +
            '），请先明确移除或切换为“不限服务项目”，系统不会自动放宽为全部服务',
        }
      }
      unique.sort((a, b) => a - b)
      serviceIds = unique
    }
    normalized.push({ start: slot.start, end: slot.end, service_ids: serviceIds })
  }
  normalized.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0))
  for (let i = 1; i < normalized.length; i += 1) {
    const prev = normalized[i - 1]
    const cur = normalized[i]
    if (cur.start < prev.end) {
      return {
        error: '工作时段存在重叠（' + prev.start + '–' + prev.end + ' 与 ' + cur.start + '–' + cur.end + '），请手动调整后再预览',
      }
    }
  }
  return { form: { mode: 'work', slots: normalized } }
}

function outcomeMessage(outcome) {
  if (outcome.kind === 'conflict') {
    return '排班或预约占用已变化，本次操作未生效且未自动重试。已重新读取最新排班，请核对后再操作。'
  }
  if (outcome.kind === 'session_refreshed') {
    return '登录状态已刷新，本次操作未自动重发。已重新读取最新排班，请核对后再操作。'
  }
  if (outcome.kind === 'rejected') {
    return '本次排班调整未获通过且未自动重试。已重新读取最新排班，请核对内容。'
  }
  return '保存结果尚未确认，系统未自动重试。已重新读取最新排班，请核对当前时段。'
}

export function useLiveSchedule() {
  const selectedDay = ref(beijingDateKey())
  const schedule = shallowRef(null)
  const dateLoading = ref(false)
  const dateError = ref('')
  let readOp = 0

  function reset() {
    readOp += 1
    schedule.value = null
    dateLoading.value = false
    dateError.value = ''
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    if (!isValidDateKey(selectedDay.value)) selectedDay.value = beijingDateKey()
    const day = selectedDay.value
    const op = ++readOp
    const raw = await ctx.request(readStaffScheduleEdit, day)
    if (op !== readOp || !ctx.current()) return
    if (!raw || raw.day !== day) throw new Error('schedule_day_mismatch')
    schedule.value = projectScheduleView(raw)
    dateError.value = ''
    dateLoading.value = false
  }

  const { ready, loading, error, reload, current } = useStaffScope(reset, load)

  const todayDay = computed(() => beijingDateKey())
  const isToday = computed(() => selectedDay.value === todayDay.value)
  const weekdayLabel = computed(() => WEEKDAY_NAMES[weekdayOfDate(selectedDay.value)] || '')

  async function selectDate(nextDay) {
    if (!isValidDateKey(nextDay)) return false
    const ctx = current()
    if (!ctx || !ctx.current()) return false
    selectedDay.value = nextDay
    schedule.value = null
    dateError.value = ''
    dateLoading.value = true
    const op = ++readOp
    try {
      const raw = await ctx.request(readStaffScheduleEdit, nextDay)
      if (op !== readOp || !ctx.current() || current() !== ctx || selectedDay.value !== nextDay) return false
      if (!raw || raw.day !== nextDay) {
        dateError.value = '返回的排班日期不一致，请重试'
        return false
      }
      schedule.value = projectScheduleView(raw)
      return true
    } catch (err) {
      if (op !== readOp || !ctx.current() || current() !== ctx) return false
      if (isScopeAuthError(err)) {
        await reload()
      } else {
        dateError.value = '暂时无法读取该日排班，请稍后重试'
      }
      return false
    } finally {
      if (op === readOp && ctx.current() && current() === ctx) dateLoading.value = false
    }
  }

  function stepDate(delta) {
    if (delta !== -1 && delta !== 1) return Promise.resolve(false)
    const next = shiftDateKey(selectedDay.value, delta)
    return next ? selectDate(next) : Promise.resolve(false)
  }

  function selectToday() {
    return selectDate(beijingDateKey())
  }

  function retryDate() {
    return current() ? selectDate(selectedDay.value) : reload()
  }

  function openEdit(weekly = false) {
    const ctx = current()
    if (!ctx || !ctx.current() || dateLoading.value || !schedule.value) return false
    const targetDay = weekly ? weekdayOfDate(selectedDay.value) : selectedDay.value
    if (!isValidScheduleDay(targetDay)) return false
    uni.navigateTo({ url: '/pages/staff/edit?day=' + targetDay })
    return true
  }

  return {
    ready,
    loading,
    error,
    reload,
    selectedDay,
    todayDay,
    isToday,
    weekdayLabel,
    schedule,
    dateLoading,
    dateError,
    selectDate,
    stepDate,
    selectToday,
    retryDate,
    openEdit,
  }
}

export function useLiveShiftEditor() {
  const routeDay = ref('')
  const routeInvalid = ref(true)
  const editorView = shallowRef(null)
  const draftMode = ref('rest')
  const draftSlots = ref([])
  const previewView = shallowRef(null)
  const confirmOpen = ref(false)
  const formError = ref('')
  const notice = ref('')
  const noticeTone = ref('')
  const needsVerification = ref(false)
  const readbackWarning = ref('')
  const previewing = ref(false)
  const submitting = ref(false)
  const reloading = ref(false)

  // Keep server-frozen WeakMap identities outside Vue reactivity.
  let loadedCtx = null
  let rawEditor = null
  let rawPreview = null
  let previewSig = ''
  let opSeq = 0
  let previewSeq = 0
  let reloadSeq = 0
  let inPostWriteReload = false
  let loadId = 0
  let slotUid = 0

  function applyRoute(query) {
    routeDay.value = parseRouteDay(query)
    routeInvalid.value = !routeDay.value
  }

  onLoad(applyRoute)

  function invalidatePreview() {
    previewSeq += 1
    rawPreview = null
    previewView.value = null
    previewSig = ''
    confirmOpen.value = false
    formError.value = ''
  }

  function clearSuccessNotice() {
    if (!needsVerification.value && noticeTone.value === 'success') {
      notice.value = ''
      noticeTone.value = ''
    }
  }

  function reset() {
    opSeq += 1
    previewSeq += 1
    loadedCtx = null
    rawEditor = null
    rawPreview = null
    previewSig = ''
    editorView.value = null
    draftMode.value = 'rest'
    draftSlots.value = []
    previewView.value = null
    confirmOpen.value = false
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    needsVerification.value = false
    readbackWarning.value = ''
    previewing.value = false
    submitting.value = false
    if (!inPostWriteReload) {
      reloadSeq += 1
      reloading.value = false
    }
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    if (routeInvalid.value || !isValidScheduleDay(routeDay.value)) return
    const day = routeDay.value
    const op = ++opSeq
    const raw = await ctx.request(readStaffScheduleEdit, day)
    if (op !== opSeq || !ctx.current()) return
    if (!raw || raw.day !== day) throw new Error('schedule_day_mismatch')
    loadedCtx = ctx
    rawEditor = raw
    rawPreview = null
    previewSig = ''
    loadId += 1
    editorView.value = projectScheduleView(raw)
    draftMode.value = raw.state === 'scheduled' ? 'work' : 'rest'
    draftSlots.value = raw.slots.map((slot) => ({
      uid: ++slotUid,
      start: slot.start,
      end: slot.end,
      restricted: slot.service_ids !== null,
      serviceIds: slot.service_ids !== null ? slot.service_ids.slice() : [],
    }))
    previewView.value = null
    confirmOpen.value = false
    formError.value = ''
  }

  const { ready, loading, error, reload, current } = useStaffScope(reset, load)

  const busy = computed(() => previewing.value || submitting.value || reloading.value || loading.value)
  const canEdit = computed(
    () => ready.value && !routeInvalid.value && !!editorView.value && !needsVerification.value && !busy.value,
  )

  function guardDraftMutation() {
    const ctx = current()
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !rawEditor || !canEdit.value) return false
    invalidatePreview()
    clearSuccessNotice()
    return true
  }

  function setMode(mode) {
    if (!['work', 'rest', 'restore'].includes(mode)) return false
    if (!guardDraftMutation()) return false
    if (mode === 'restore' && rawEditor.source !== 'date') {
      formError.value = '当前并非单日调整，无法恢复每周排班'
      return false
    }
    draftMode.value = mode
    return true
  }

  function addSlot() {
    if (!guardDraftMutation()) return false
    if (draftMode.value !== 'work') draftMode.value = 'work'
    const validRanges = draftSlots.value
      .map((s) => ({ start: toMinutes(s.start), end: toMinutes(s.end) }))
      .filter((r) => r.start !== null && r.end !== null && r.start < r.end)
      .sort((a, b) => a.start - b.start)
    const merged = []
    for (const range of validRanges) {
      const previous = merged[merged.length - 1]
      if (previous && range.start <= previous.end) previous.end = Math.max(previous.end, range.end)
      else merged.push({ ...range })
    }
    let start = '09:00'
    let end = '12:00'
    if (merged.length > 0) {
      const lastEnd = merged[merged.length - 1].end
      const firstStart = merged[0].start
      if (lastEnd < 1440) {
        start = fromMinutes(lastEnd)
        end = fromMinutes(Math.min(1440, lastEnd + 120))
      } else if (firstStart > 0) {
        start = fromMinutes(Math.max(0, firstStart - 120))
        end = fromMinutes(firstStart)
      } else if (merged.length > 1) {
        start = fromMinutes(merged[0].end)
        end = fromMinutes(Math.min(merged[1].start, merged[0].end + 120))
      } else {
        formError.value = '当天 00:00 至 24:00 已排满，请先调整现有时段'
        return false
      }
    }
    draftSlots.value = draftSlots.value.concat([
      { uid: ++slotUid, start, end, restricted: false, serviceIds: [] },
    ])
    return true
  }

  function removeSlot(index) {
    if (!Number.isInteger(index) || index < 0 || index >= draftSlots.value.length) return false
    if (!guardDraftMutation()) return false
    const next = draftSlots.value.slice()
    next.splice(index, 1)
    draftSlots.value = next
    return true
  }

  function setSlotStart(index, value) {
    if (typeof value !== 'string' || !Number.isInteger(index) || index < 0 || index >= draftSlots.value.length) {
      return false
    }
    if (!guardDraftMutation()) return false
    const next = draftSlots.value.slice()
    next[index] = { ...next[index], start: value }
    draftSlots.value = next
    return true
  }

  function setSlotEnd(index, value) {
    if (typeof value !== 'string' || !Number.isInteger(index) || index < 0 || index >= draftSlots.value.length) {
      return false
    }
    if (!guardDraftMutation()) return false
    const next = draftSlots.value.slice()
    next[index] = { ...next[index], end: value }
    draftSlots.value = next
    return true
  }

  function setSlotRestriction(index, restricted) {
    if (typeof restricted !== 'boolean' || !Number.isInteger(index) || index < 0 || index >= draftSlots.value.length) {
      return false
    }
    if (!guardDraftMutation()) return false
    const next = draftSlots.value.slice()
    const slot = next[index]
    next[index] = {
      ...slot,
      restricted,
      serviceIds: restricted ? slot.serviceIds.slice() : [],
    }
    draftSlots.value = next
    return true
  }

  function toggleSlotService(index, serviceId) {
    if (!positiveInt(serviceId) || !Number.isInteger(index) || index < 0 || index >= draftSlots.value.length) {
      return false
    }
    if (!guardDraftMutation()) return false
    const slot = draftSlots.value[index]
    if (!slot.restricted) return false
    let ids = slot.serviceIds.slice()
    if (ids.includes(serviceId)) {
      ids = ids.filter((id) => id !== serviceId)
    } else if (rawEditor.services.some((s) => s.id === serviceId)) {
      ids.push(serviceId)
      ids.sort((a, b) => a - b)
    } else {
      return false
    }
    const next = draftSlots.value.slice()
    next[index] = { ...slot, serviceIds: ids }
    draftSlots.value = next
    return true
  }

  function removeUnknownService(index, serviceId) {
    if (!positiveInt(serviceId) || !Number.isInteger(index) || index < 0 || index >= draftSlots.value.length) {
      return false
    }
    if (!guardDraftMutation()) return false
    const slot = draftSlots.value[index]
    if (!slot.restricted || !slot.serviceIds.includes(serviceId)) return false
    const next = draftSlots.value.slice()
    next[index] = { ...slot, serviceIds: slot.serviceIds.filter((id) => id !== serviceId) }
    draftSlots.value = next
    return true
  }

  async function runPostWriteReload(outcome) {
    const loadsBefore = loadId
    const myReload = ++reloadSeq
    reloading.value = true
    let reloadPromise
    let syncFailed = false
    inPostWriteReload = true
    try {
      reloadPromise = reload()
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

    const freshCtx = current()
    if (
      freshCtx &&
      freshCtx === loadedCtx &&
      freshCtx.current() &&
      loadId > loadsBefore &&
      freshCtx.owner === outcome.expectedOwner &&
      rawEditor
    ) {
      if (outcome.kind === 'saved') {
        const matched =
          rawEditor.day === outcome.receipt.day &&
          rawEditor.source === outcome.receipt.source &&
          rawEditor.state === outcome.receipt.state &&
          sameSlots(rawEditor.slots, outcome.receipt.slots)
        if (matched) {
          needsVerification.value = false
          noticeTone.value = 'success'
          notice.value = outcome.receipt.contact_required
            ? '排班已保存并完成回读核对。共有 ' +
              outcome.receipt.affected.length +
              ' 段已有预约受影响，原预约未自动调整，请等待客服协调。'
            : '排班已保存并完成回读核对。'
        } else {
          needsVerification.value = true
          noticeTone.value = 'warning'
          notice.value = '保存回执已返回，但重新读取的最新排班与回执不一致，请核对当前时段。'
        }
      } else {
        needsVerification.value = true
        noticeTone.value = 'warning'
        notice.value = outcomeMessage(outcome)
      }
    } else if (!ready.value && !loading.value && error.value) {
      readbackWarning.value =
        outcome.kind === 'saved'
          ? '保存回执已返回，但暂时无法回读最新排班，请点击重新加载核对，勿重复提交。'
          : '本次操作结果待核实且暂时无法回读最新排班，请点击重新加载核对，勿重复提交。'
    }
  }

  async function requestPreview() {
    const ctx = current()
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !rawEditor || !canEdit.value || confirmOpen.value) return false
    const validated = buildValidatedForm(rawEditor, draftMode.value, draftSlots.value)
    if (validated.error) {
      invalidatePreview()
      formError.value = validated.error
      return false
    }
    const sig = draftSignature(draftMode.value, draftSlots.value)
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    rawPreview = null
    previewView.value = null
    previewSig = ''
    confirmOpen.value = false
    previewing.value = true
    const op = ++opSeq
    const myPreview = ++previewSeq
    const editorRef = rawEditor
    const expectedOwner = ctx.owner
    let outcome = null
    try {
      const res = await ctx.request(previewStaffScheduleEdit, editorRef, validated.form)
      if (
        op !== opSeq ||
        myPreview !== previewSeq ||
        ctx !== loadedCtx ||
        current() !== ctx ||
        !ctx.current() ||
        rawEditor !== editorRef
      ) {
        return false
      }
      if (draftSignature(draftMode.value, draftSlots.value) !== sig) {
        formError.value = '排班草稿已修改，请重新预览。'
        return false
      }
      rawPreview = res
      previewSig = sig
      previewView.value = projectPreviewView(res, editorRef)
      return true
    } catch (err) {
      if (op !== opSeq || ctx !== loadedCtx || current() !== ctx || !ctx.current()) return false
      if (isScopeAuthError(err)) {
        await reload()
        return false
      }
      if (err?.statusCode === 409 || err?.code === 'schedule_changed') {
        outcome = { kind: 'conflict', expectedOwner }
      } else if (err?.code === 'confirmation_required') {
        outcome = { kind: 'session_refreshed', expectedOwner }
      } else if (err?.statusCode === 400 || err?.statusCode === 422) {
        formError.value = '当前排班调整未通过校验，请核对时段和服务限制后再试'
      } else {
        formError.value = '预览暂时失败，请检查草稿或重新读取排班后再试'
      }
    } finally {
      if (op === opSeq && ctx === loadedCtx && ctx.current()) previewing.value = false
    }
    if (outcome && op === opSeq && ctx === loadedCtx && current() === ctx && ctx.current()) {
      await runPostWriteReload(outcome)
    }
    return false
  }

  function openConfirm() {
    const ctx = current()
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canEdit.value || !rawPreview || !previewView.value) return false
    if (draftSignature(draftMode.value, draftSlots.value) !== previewSig) {
      invalidatePreview()
      formError.value = '排班草稿已变化，请重新预览。'
      return false
    }
    confirmOpen.value = true
    return true
  }

  function cancelConfirm() {
    if (submitting.value) return false
    confirmOpen.value = false
    return true
  }

  async function confirmSave() {
    const ctx = current()
    if (
      !ctx ||
      ctx !== loadedCtx ||
      !ctx.current() ||
      !canEdit.value ||
      !confirmOpen.value ||
      !rawPreview ||
      !previewView.value ||
      !rawEditor
    ) {
      return false
    }
    if (draftSignature(draftMode.value, draftSlots.value) !== previewSig) {
      invalidatePreview()
      formError.value = '排班草稿已变化，请重新预览。'
      return false
    }
    // Synchronously consume the preview handle before issuing the single POST.
    const previewRef = rawPreview
    const expectedOwner = ctx.owner
    rawPreview = null
    previewSig = ''
    confirmOpen.value = false
    submitting.value = true
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    const op = ++opSeq
    let outcome = null
    try {
      const receipt = await ctx.request(confirmStaffScheduleEdit, previewRef)
      if (op !== opSeq || ctx !== loadedCtx || current() !== ctx || !ctx.current()) return false
      outcome = sameReceipt(previewRef, receipt)
        ? { kind: 'saved', expectedOwner, receipt }
        : { kind: 'ambiguous', expectedOwner }
    } catch (err) {
      if (op !== opSeq || ctx !== loadedCtx || current() !== ctx || !ctx.current()) return false
      if (isScopeAuthError(err)) {
        await reload()
        return false
      }
      if (err?.statusCode === 409 || err?.code === 'schedule_changed') {
        outcome = { kind: 'conflict', expectedOwner }
      } else if (err?.code === 'confirmation_required') {
        outcome = { kind: 'session_refreshed', expectedOwner }
      } else if (err?.statusCode === 400 || err?.statusCode === 422) {
        outcome = { kind: 'rejected', expectedOwner }
      } else {
        outcome = { kind: 'ambiguous', expectedOwner }
      }
    } finally {
      if (op === opSeq && ctx === loadedCtx && ctx.current()) submitting.value = false
    }
    if (outcome && op === opSeq && ctx === loadedCtx && current() === ctx && ctx.current()) {
      await runPostWriteReload(outcome)
      return true
    }
    return false
  }

  function acknowledgeVerification() {
    const ctx = current()
    if (!ctx || ctx !== loadedCtx || !ctx.current() || busy.value || !needsVerification.value) return false
    needsVerification.value = false
    notice.value = ''
    noticeTone.value = ''
    formError.value = ''
    return true
  }

  function reloadEditor() {
    if (previewing.value || submitting.value || reloading.value) return
    return reload()
  }

  function goBack() {
    const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
    if (Array.isArray(pages) && pages.length > 1) uni.navigateBack()
    else uni.redirectTo({ url: '/pages/staff/schedule' })
  }

  return {
    ready,
    loading,
    error,
    reload,
    routeDay,
    routeInvalid,
    editorView,
    draftMode,
    draftSlots,
    previewView,
    confirmOpen,
    formError,
    notice,
    noticeTone,
    needsVerification,
    readbackWarning,
    previewing,
    submitting,
    reloading,
    busy,
    canEdit,
    setMode,
    addSlot,
    removeSlot,
    setSlotStart,
    setSlotEnd,
    setSlotRestriction,
    toggleSlotService,
    removeUnknownService,
    requestPreview,
    openConfirm,
    cancelConfirm,
    confirmSave,
    acknowledgeVerification,
    reloadEditor,
    goBack,
  }
}
