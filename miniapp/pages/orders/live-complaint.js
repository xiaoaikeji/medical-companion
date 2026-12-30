import { computed, ref, shallowRef } from 'vue'
import { localTime } from '@/utils/format.js'
import { readAppointmentComplaints } from '@/request/appointment-feedback.js'
import { requestAppointmentComplaint, withdrawAppointmentComplaint } from '@/request/appointment-complaints.js'
import { states } from './display.js'
import { useBuyerOrder } from './buyer-order.js'

export const COMPLAINT_TYPES = ['服务过程', '收费问题', '隐私安全', '其他']

const COMPLAINT_TYPE_SET = new Set(COMPLAINT_TYPES)
const STATUS_LABELS = { pending: '待回应', processing: '处理中', withdrawn: '已撤销', closed: '已结案' }
const STEP_LABELS = { reply: '平台回复', progress: '处理进度', close: '处理结案', withdrawn: '撤销记录' }
const SENSITIVE_DIGITS = /\d(?:[\s-]*\d){6}/
const BUSINESS_NO = /^\d{12}$/
const DENIED_CODES = new Set(['role_changed', 'role_unavailable', 'staff_unavailable', 'account_disabled', 'app_disabled'])

let intentCounter = 0

function createIntentKey() {
  intentCounter += 1
  let random
  if (typeof globalThis !== 'undefined' && globalThis.crypto && typeof globalThis.crypto.getRandomValues === 'function') {
    const bytes = new Uint8Array(6)
    globalThis.crypto.getRandomValues(bytes)
    random = Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')
  } else {
    random = (Math.random().toString(36) + '00000000').slice(2, 10)
  }
  return 'c' + Date.now().toString(36) + '_' + intentCounter.toString(36) + '_' + random
}

function formatTime(iso) {
  if (!iso) return ''
  const ms = Date.parse(iso)
  return Number.isFinite(ms) ? localTime(ms) : ''
}

function isPositiveInt(value) {
  return Number.isSafeInteger(value) && value > 0
}

function formatOrder(row) {
  return {
    no: row.number,
    name: row.service_name,
    status: states[row.status] || '',
    version: row.version,
  }
}

function formatUpdate(entry) {
  return {
    step: entry.step,
    label: STEP_LABELS[entry.step] || '处理更新',
    at: formatTime(entry.at),
    reply: typeof entry.reply === 'string' && entry.reply.trim() ? entry.reply : '',
    nextStep: typeof entry.next_step === 'string' && entry.next_step.trim() ? entry.next_step : '',
  }
}

function formatItem(row, orderVersion) {
  const open = (row.status === 'pending' || row.status === 'processing') &&
    row.withdrawn_at === null && row.closed_at === null
  const canWithdraw = open && typeof row.no === 'string' && BUSINESS_NO.test(row.no) &&
    row.order_version === orderVersion && isPositiveInt(row.version)
  return {
    no: row.no,
    type: row.type,
    version: row.version,
    orderVersion: row.order_version,
    status: row.status,
    statusLabel: STATUS_LABELS[row.status] || '',
    open,
    canWithdraw,
    staleVersion: open && !canWithdraw,
    description: row.description,
    submittedAt: formatTime(row.submitted_at),
    respondBy: formatTime(row.respond_by),
    resolveBy: formatTime(row.resolve_by),
    withdrawnAt: formatTime(row.withdrawn_at),
    closedAt: formatTime(row.closed_at),
    updates: row.updates.map(formatUpdate),
  }
}

function validateComplaintInput(selectedType, rawText) {
  if (typeof selectedType !== 'string' || !COMPLAINT_TYPE_SET.has(selectedType)) {
    return { error: '请选择投诉类型' }
  }
  const description = typeof rawText === 'string' ? rawText.trim() : ''
  if (!description) {
    return { error: '请填写投诉说明' }
  }
  if (Array.from(description).length > 300) {
    return { error: '投诉说明不能超过 300 字' }
  }
  if (SENSITIVE_DIGITS.test(description)) {
    return { error: '请勿填写手机号、证件号等连续数字' }
  }
  return { type: selectedType, description }
}

export function useLiveComplaint() {
  const order = shallowRef(null)
  const items = shallowRef([])
  const expanded = ref({})
  const formOpen = ref(false)
  const type = ref('')
  const text = ref('')
  const formError = ref('')
  const notice = ref('')
  const pendingAction = shallowRef(null)
  const busy = ref(false)
  const uncertain = ref(false)

  let writeToken = 0
  let resetCount = 0
  let loadCount = 0
  let loadedCtx = null

  function reset() {
    writeToken += 1
    resetCount += 1
    loadedCtx = null
    order.value = null
    items.value = []
    expanded.value = {}
    formOpen.value = false
    type.value = ''
    text.value = ''
    formError.value = ''
    notice.value = ''
    pendingAction.value = null
    busy.value = false
    uncertain.value = false
  }

  async function load(ctx) {
    let result
    try {
      result = await ctx.request(readAppointmentComplaints, ctx.target.number)
    } catch (error) {
      if (!ctx.current()) return
      throw error
    }
    if (!ctx.current()) return
    if (!result || result.number !== ctx.target.number || !Array.isArray(result.items)) {
      throw new Error('投诉进度未获确认')
    }
    order.value = formatOrder(ctx.row)
    items.value = result.items.map(item => formatItem(item, ctx.target.version))
    loadedCtx = ctx
    loadCount += 1
  }

  const scope = useBuyerOrder(reset, load)
  const showForm = computed(() => !!order.value && (!items.value.length || formOpen.value))
  const textLength = computed(() => Array.from(typeof text.value === 'string' ? text.value.trim() : '').length)

  function activeCtx() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !order.value || !ctx.current()) return null
    return ctx
  }

  function toggleCase(no) {
    if (!activeCtx() || !items.value.some(item => item.no === no)) return
    expanded.value = { ...expanded.value, [no]: !expanded.value[no] }
  }

  function openForm() {
    if (!activeCtx() || busy.value || uncertain.value || pendingAction.value) return
    formOpen.value = true
    formError.value = ''
  }

  function closeForm() {
    if (busy.value) return
    formOpen.value = false
    formError.value = ''
    if (pendingAction.value?.kind === 'create') pendingAction.value = null
  }

  function selectType(value) {
    if (!activeCtx() || busy.value || uncertain.value || pendingAction.value) return
    if (!COMPLAINT_TYPE_SET.has(value)) return
    type.value = value
    formError.value = ''
  }

  function requestSubmit() {
    if (!activeCtx() || busy.value || uncertain.value || pendingAction.value || !showForm.value) return
    const check = validateComplaintInput(type.value, text.value)
    if (check.error) {
      formError.value = check.error
      return
    }
    formError.value = ''
    pendingAction.value = {
      kind: 'create',
      key: createIntentKey(),
      type: check.type,
      description: check.description,
    }
  }

  function openWithdraw(no) {
    const ctx = activeCtx()
    if (!ctx || busy.value || uncertain.value || pendingAction.value) return
    const item = items.value.find(row => row.no === no)
    if (!item) return
    if (!item.canWithdraw || item.orderVersion !== ctx.target.version || !isPositiveInt(item.version)) {
      if (item.open) notice.value = '订单或投诉版本已变化，请先刷新核对后再撤销'
      return
    }
    notice.value = ''
    pendingAction.value = {
      kind: 'withdraw',
      no: item.no,
      type: item.type,
      complaintVersion: item.version,
      orderVersion: ctx.target.version,
    }
  }

  function cancelConfirm() {
    if (busy.value) return
    pendingAction.value = null
  }

  function handleWriteError(ctx, kind, error) {
    if (error?.statusCode === 401 || error?.statusCode === 403 || error?.statusCode === 404 ||
        error?.appDisabled || DENIED_CODES.has(error?.code)) {
      ctx.deny()
      return
    }
    if (error?.statusCode === 409) {
      uncertain.value = true
      notice.value = '订单或投诉状态已变化，请先刷新核对最新记录'
      return
    }
    if (error?.statusCode === 400 || error?.statusCode === 422) {
      if (kind === 'create') formError.value = '投诉暂未提交，请核对内容后重试'
      else notice.value = '当前记录暂无法撤销，请刷新核对最新状态'
      return
    }
    uncertain.value = true
    notice.value = kind === 'create'
      ? '提交结果未确认，请先刷新核对记录，切勿重复提交'
      : '撤销结果未确认，请先刷新核对最新状态'
  }

  async function confirmAction() {
    const ctx = activeCtx()
    const action = pendingAction.value
    if (!ctx || !action || busy.value || uncertain.value) return

    if (action.kind === 'create') {
      const check = validateComplaintInput(type.value, text.value)
      if (check.error) {
        pendingAction.value = null
        formError.value = check.error
        return
      }
      if (check.type !== action.type || check.description !== action.description) {
        pendingAction.value = null
        formError.value = '投诉内容已变化，请重新确认提交'
        return
      }
    } else if (action.kind === 'withdraw') {
      const item = items.value.find(row => row.no === action.no)
      if (!item || !item.canWithdraw || item.version !== action.complaintVersion ||
          item.orderVersion !== ctx.target.version || action.orderVersion !== ctx.target.version) {
        pendingAction.value = null
        notice.value = '投诉状态已变化，请先刷新核对'
        return
      }
    } else {
      pendingAction.value = null
      return
    }

    pendingAction.value = null
    formError.value = ''
    notice.value = ''
    busy.value = true
    const token = ++writeToken

    try {
      let receipt
      try {
        receipt = action.kind === 'create'
          ? await ctx.request(requestAppointmentComplaint, ctx.target, {
              key: action.key,
              type: action.type,
              description: action.description,
            })
          : await ctx.request(withdrawAppointmentComplaint, ctx.target, {
              no: action.no,
              complaint_version: action.complaintVersion,
            })
      } catch (error) {
        if (token !== writeToken || !ctx.current()) return
        handleWriteError(ctx, action.kind, error)
        return
      }
      if (token !== writeToken || !ctx.current()) return

      const verifiedReceipt = action.kind === 'create'
        ? receipt && typeof receipt.no === 'string' && BUSINESS_NO.test(receipt.no) &&
          receipt.number === ctx.target.number && isPositiveInt(receipt.complaint_version)
        : receipt && receipt.no === action.no && receipt.number === ctx.target.number &&
          receipt.status === 'withdrawn' && isPositiveInt(receipt.complaint_version) &&
          receipt.complaint_version >= action.complaintVersion
      if (!verifiedReceipt) {
        uncertain.value = true
        notice.value = action.kind === 'create'
          ? '提交结果未确认，请先刷新核对记录，切勿重复提交'
          : '撤销结果未确认，请先刷新核对最新状态'
        return
      }

      const beforeLoad = loadCount
      const beforeReset = resetCount
      try {
        await scope.reload()
      } catch {
        if (token === writeToken && loadedCtx === ctx && ctx.current()) {
          uncertain.value = true
          notice.value = '记录刷新失败，请先刷新核对最新状态后再操作'
        }
        return
      }
      if (token === writeToken && loadedCtx === ctx && ctx.current()) {
        uncertain.value = true
        notice.value = '记录暂未刷新，请先刷新核对最新状态后再操作'
        return
      }
      if (!loadedCtx || loadedCtx !== scope.context.value || !loadedCtx.current() ||
          loadCount !== beforeLoad + 1 || resetCount > beforeReset + 1) {
        return
      }

      if (action.kind === 'create') {
        const matched = items.value.find(item => item.no === receipt.no && item.type === action.type &&
          item.description === action.description && item.version >= receipt.complaint_version)
        if (!matched) uncertain.value = true
        notice.value = matched
          ? '投诉已记录（编号 ' + matched.no + '）'
          : '已刷新投诉记录，暂未查到刚提交的记录，请核对后再操作'
      } else {
        const matched = items.value.find(item => item.no === action.no)
        const withdrawn = matched?.status === 'withdrawn' && matched.version >= receipt.complaint_version
        if (!withdrawn) uncertain.value = true
        notice.value = withdrawn
          ? '已撤销投诉（编号 ' + matched.no + '）'
          : '已刷新投诉记录，当前状态以列表为准'
      }
    } finally {
      if (token === writeToken && ctx.current()) busy.value = false
    }
  }

  return {
    order,
    items,
    expanded,
    formOpen,
    showForm,
    type,
    text,
    textLength,
    formError,
    notice,
    pendingAction,
    busy,
    uncertain,
    message: scope.message,
    failed: scope.failed,
    reload: scope.reload,
    toggleCase,
    openForm,
    closeForm,
    selectType,
    requestSubmit,
    openWithdraw,
    cancelConfirm,
    confirmAction,
  }
}
