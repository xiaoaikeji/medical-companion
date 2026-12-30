import { computed, ref, shallowRef } from 'vue'
import { cancelAppointment } from '@/request/appointment-cancellation.js'
import { confirmAppointmentCompletion } from '@/request/appointment-completion.js'

const reasons = { time: '时间有变', price: '价格原因', staff: '人员原因', unneeded: '不需要了', other: '其他' }
const reasonOptions = Object.keys(reasons).map(value => ({ value, label: reasons[value] }))

function cancellable(row) {
  if (row.refund_status !== 'none' || row.refunded !== 0 || row.completed_at !== null) return false
  const { status, payment_status: payment, amount_due: due, paid } = row
  if (status === 'coordinating') return payment === 'unpaid' && paid === 0
  if (status === 'pending_payment') return ['unpaid', 'paying'].includes(payment) && due !== null && paid === 0
  if (status === 'pending_settlement') return payment === 'settling' && due !== null && paid === 0
  if (status !== 'pending_confirmation' && status !== 'scheduled') return false
  if (due === null) return false
  return (payment === 'paid' && paid !== null && paid > 0) || (payment === 'covered' && due === 0 && paid === 0)
}

// 与请求层规则一致，先在弹层内提示，避免把本地校验当成结果未知。
function invalidNote(note) {
  const text = note.trim()
  return Array.from(text).length > 300 || /\d(?:[\s-]*\d){6}/.test(text)
}

// host 只提供原订单页的身份核对与读取。target 不进入视图。
export function useBuyerActions(host) {
  // 仅保留写入结果标记，页面隐藏或配置复核后仍须防止重复提交。
  const outcome = ref(null) // inflight | uncertain | requested
  const available = shallowRef({ cancel: false, confirm: false })
  const status = ref('')
  const panel = ref(null)
  const reason = ref('')
  const note = ref('')
  const error = ref('')
  let target = null
  let draft = null

  function dismiss() {
    draft = panel.value = null
    reason.value = note.value = error.value = ''
  }
  function reset() {
    target = null
    status.value = ''
    available.value = { cancel: false, confirm: false }
    dismiss()
  }
  function read(row, verified) {
    target = Object.freeze({ ...verified })
    status.value = row.status
    available.value = { cancel: cancellable(row), confirm: false }
  }
  // 调用方已核对单号、版本和状态。
  function completion(result) {
    if (result.state !== 'pending_completion' || result.paused !== false || result.due_at === null) return
    available.value = { cancel: false, confirm: true }
  }
  function enabled(kind) {
    if (!target || !available.value[kind]) return false
    if (outcome.value === 'inflight' || outcome.value === 'uncertain') return false
    return kind !== 'cancel' || outcome.value !== 'requested'
  }

  const view = computed(() => {
    let notice = ''
    if (outcome.value === 'inflight') notice = '正在提交，请勿重复操作'
    else if (outcome.value === 'uncertain') notice = '办理结果未确认，当前内容可能不是最新状态，请先核对原订单'
    else if (outcome.value === 'requested' && status.value !== 'cancelled') {
      notice = '取消申请已提交，结果待核实。请以原订单状态为准，取消不代表已退款'
    }
    return {
      canCancel: enabled('cancel'), canConfirm: enabled('confirm'), notice,
      canCheck: !!notice && outcome.value !== 'inflight',
      panel: panel.value, reasons: reasonOptions, reason: reason.value, note: note.value, error: error.value,
    }
  })

  function begin(kind) {
    if (draft || !['cancel', 'confirm'].includes(kind) || !enabled(kind)) return
    const ticket = host.ticket()
    if (!host.current(ticket)) return
    draft = { kind, ticket, target }
    panel.value = kind
  }
  function pick(value) {
    if (panel.value === 'cancel' && Object.prototype.hasOwnProperty.call(reasons, value)) {
      reason.value = value
      error.value = ''
    }
  }
  function write(value) {
    if (panel.value === 'cancel' && typeof value === 'string') {
      note.value = value
      error.value = ''
    }
  }

  async function submit() {
    const entry = draft
    if (!entry || !host.current(entry.ticket) || entry.target !== target || !enabled(entry.kind)) return
    const cancel = entry.kind === 'cancel'
    if (cancel && !reason.value) { error.value = '请选择取消原因'; return }
    if (cancel && invalidNote(note.value)) {
      error.value = '说明限 300 字，请勿填写电话、证件号等长串数字'
      return
    }
    const details = { reason: reason.value, note: note.value }
    outcome.value = 'inflight'
    dismiss()
    try {
      await (cancel
        ? host.asBuyer(cancelAppointment, entry.target, details)
        : host.asBuyer(confirmAppointmentCompletion, entry.target))
    } catch (failure) {
      outcome.value = 'uncertain'
      if (!host.current(entry.ticket)) return
      if (failure?.statusCode === 403 || failure?.statusCode === 404) return host.stop('当前订单不可访问')
      target = null
      return
    }
    // 回执只说明请求被受理；页面内容一律以重新读取的原订单为准。
    outcome.value = cancel ? 'requested' : 'uncertain'
    if (!host.current(entry.ticket)) return
    await host.reload()
    if (!cancel && status.value === 'completed') outcome.value = null
  }

  async function check() {
    if (outcome.value === 'inflight') return
    await host.reload()
    if (status.value && outcome.value === 'uncertain') outcome.value = null
  }

  return { view, read, completion, reset, begin, dismiss, pick, write, submit, check }
}
