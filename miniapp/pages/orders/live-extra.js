import { computed, ref, shallowRef, watch } from 'vue'
import { readAppointmentOvertime, previewOvertime, proposeOvertime, respondToOvertime, createOvertimeSupplement } from '@/request/appointment-overtime.js'
import { quantity, validTime, readPlan } from '@/request/overtime-plan.js'
import { readAppointmentSupplements, readAppointmentSupplement } from '@/request/appointment-supplements.js'
import { payAppointmentSupplement, queryAppointmentSupplementPayment } from '@/request/appointment-payments.js'
import { localTime } from '@/utils/format.js'
import { useBuyerOrder } from './buyer-order.js'
import { states, payments, refunds, amount } from './display.js'
import { projectSupplementItem, selectPayableSupplement, selectQueryableSupplement, projectVerifiedSupplementDetail, buildSupplementPayConfirmation, projectSupplementPaymentReceipt, projectCashierPaymentResult, evaluateSupplementPostReload } from './live-supplement.js'
import { needsPaymentCheck, requirePaymentCheck, clearPaymentCheck, beginSupplementPayment, isSupplementPaymentActive } from './supplement-checks.js'

const ORDER_NUMBER = /^[0-9]{12}$/
const MINUTES_TEXT = /^[1-9]\d*$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const MAX_SUPPLEMENT_PAGES = 5
const QUICK_MINUTES = Object.freeze([30, 60, 90, 120])

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const isRoleError = error => ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code)
const isDeniedWriteError = error => isRoleError(error) || error?.statusCode === 403 || error?.statusCode === 404

function formatTime(iso) {
  if (!validTime(iso)) return ''
  const ms = Date.parse(iso)
  if (!Number.isFinite(ms) || ms <= 0) return ''
  return localTime(ms)
}

function formatOrder(row) {
  return {
    no: row.number,
    name: row.service_name,
    status: states[row.status] || '当前状态',
    payment: payments[row.payment_status] || '',
    refund: refunds[row.refund_status] || '',
    time: validTime(row.scheduled_at) ? formatTime(row.scheduled_at) : '',
  }
}

function isEligibleOrder(row) {
  return isRecord(row) &&
    (row.parent_number === undefined || row.parent_number === null) &&
    row.status === 'in_service' &&
    (row.payment_status === 'paid' || row.payment_status === 'covered') &&
    row.refund_status === 'none' &&
    row.refunded === 0 &&
    row.completed_at === null
}

function parseMinutes(raw) {
  if (typeof raw === 'number') return quantity(raw) ? raw : null
  if (typeof raw !== 'string' || CONTROL_CHAR.test(raw)) return null
  const trimmed = raw.trim()
  if (!MINUTES_TEXT.test(trimmed)) return null
  const value = Number(trimmed)
  return quantity(value) ? value : null
}

function projectPlan(rawPlan) {
  let plan
  try {
    plan = readPlan(rawPlan)
  } catch {
    return null
  }
  const startText = formatTime(plan.start_at)
  const endText = formatTime(plan.end_at)
  if (!startText || !endText) return null
  return Object.freeze({
    minutes: plan.minutes,
    unitMinutes: plan.unit_minutes,
    unitCents: plan.unit_cents,
    units: plan.units,
    payable: plan.payable,
    startAt: plan.start_at,
    endAt: plan.end_at,
    period: startText.slice(0, 10) === endText.slice(0, 10)
      ? startText + '–' + endText.slice(11)
      : startText + ' 至 ' + endText,
    unitPriceText: amount(plan.unit_cents),
    payableText: amount(plan.payable),
  })
}

function samePlanData(a, b) {
  return !!a && !!b &&
    a.minutes === b.minutes &&
    a.unitMinutes === b.unitMinutes &&
    a.unitCents === b.unitCents &&
    a.units === b.units &&
    a.payable === b.payable &&
    a.startAt === b.startAt &&
    a.endAt === b.endAt
}

function projectVerifiedOvertime(raw, expectedTarget, { expectVersionGreater = false } = {}) {
  if (!isRecord(raw) || raw.number !== expectedTarget.number || !nonNegativeInt(raw.version)) return null
  if (expectVersionGreater ? raw.version <= expectedTarget.version : raw.version !== expectedTarget.version) return null
  if (!validTime(raw.expected_end) || typeof raw.approved !== 'boolean') return null
  const expectedEndText = formatTime(raw.expected_end)
  if (!expectedEndText) return null
  if (raw.from === null) {
    if (raw.approved !== false || raw.plan !== null) return null
    return Object.freeze({
      number: raw.number,
      version: raw.version,
      expectedEndIso: raw.expected_end,
      expectedEndText,
      from: null,
      fromLabel: '',
      approved: false,
      plan: null,
    })
  }
  if (raw.from !== 'buyer' && raw.from !== 'worker') return null
  const plan = projectPlan(raw.plan)
  if (!plan || plan.startAt !== raw.expected_end) return null
  return Object.freeze({
    number: raw.number,
    version: raw.version,
    expectedEndIso: raw.expected_end,
    expectedEndText,
    from: raw.from,
    fromLabel: raw.from === 'buyer' ? '我' : '服务人员',
    approved: raw.approved,
    plan,
  })
}

function projectVerifiedPreview(raw, expectedTarget, requestedMinutes, expectedEndIso) {
  if (!isRecord(raw) || raw.number !== expectedTarget.number) return null
  if (!nonNegativeInt(raw.version) || raw.version !== expectedTarget.version) return null
  const plan = projectPlan(raw.plan)
  if (!plan || plan.startAt !== expectedEndIso) return null
  if (Math.ceil(requestedMinutes / plan.unitMinutes) !== plan.units) return null
  return Object.freeze({
    requestedMinutes,
    number: raw.number,
    version: raw.version,
    rounded: plan.minutes !== requestedMinutes,
    plan,
  })
}

function projectSupplementReceipt(raw, expectedTarget, submittedPlan) {
  if (!isRecord(raw) || raw.number !== expectedTarget.number) return null
  if (!nonNegativeInt(raw.version) || raw.version <= expectedTarget.version) return null
  if (typeof raw.segment_number !== 'string' || !ORDER_NUMBER.test(raw.segment_number) ||
      raw.segment_number === expectedTarget.number) return null
  if (!nonNegativeInt(raw.segment_version)) return null
  if (raw.minutes !== submittedPlan.minutes || raw.amount_due !== submittedPlan.payable) return null
  const expiresText = formatTime(raw.expires_at)
  if (!expiresText) return null
  return Object.freeze({
    number: raw.number,
    version: raw.version,
    segmentNumber: raw.segment_number,
    segmentVersion: raw.segment_version,
    minutes: raw.minutes,
    amountDue: raw.amount_due,
    expiresAt: raw.expires_at,
    expiresText,
  })
}

function matchesOvertimeReceipt(fresh, receipt, expectedFrom, expectedApproved) {
  return !!fresh && !!receipt &&
    fresh.number === receipt.number &&
    fresh.version === receipt.version &&
    fresh.expectedEndIso === receipt.expectedEndIso &&
    fresh.from === expectedFrom &&
    fresh.approved === expectedApproved &&
    samePlanData(fresh.plan, receipt.plan)
}

function matchesDeclineReceipt(fresh, receipt) {
  return !!fresh && !!receipt &&
    fresh.number === receipt.number &&
    fresh.version === receipt.version &&
    fresh.expectedEndIso === receipt.expectedEndIso &&
    fresh.from === null &&
    fresh.approved === false
}

function verificationText(outcome) {
  const { kind, action } = outcome || {}
  if (kind === 'saved') {
    return action === 'purchase'
      ? '补款单回执已返回，但最新订单或补款记录与回执不完全一致，请核对最新状态。'
      : '提交后订单或加时状态又有变化，请核对最新安排。'
  }
  if (kind === 'conflict') {
    return action === 'preview'
      ? '订单或加时状态已变化，本次试算未生效，请核对最新安排。'
      : '订单或加时状态已变化，本次操作未生效，请核对最新安排。'
  }
  if (kind === 'session_refreshed') {
    return '登录状态已刷新，本次操作未自动重发，请先核对最新状态。'
  }
  if (kind === 'rejected') {
    return '本次操作未获通过，请核对最新加时安排后再试。'
  }
  return action === 'purchase'
    ? '生成补款单结果待确认，未自动重试。请先核对最新加时与补款记录。'
    : '本次操作结果待确认，未自动重试。请先核对最新加时安排。'
}

function buildConfirmation(kind, target, plan, { fromLabel = '', requestedMinutes = null, rounded = false, phase = '' } = {}) {
  const items = []
  let title = '确认操作'
  let warning = ''
  let confirmLabel = '确认'
  let cancelLabel = '取消'
  let danger = false

  if (kind === 'propose') {
    title = '确认发出加时申请'
    confirmLabel = '确认申请'
    cancelLabel = '返回修改'
    if (requestedMinutes !== null && rounded) {
      items.push({ label: '输入时长', value: requestedMinutes + ' 分钟（按计费单位取整）' })
    }
    items.push({ label: '计费时长', value: plan.minutes + ' 分钟' })
    items.push({ label: '计费规则', value: '每 ' + plan.unitMinutes + ' 分钟 ¥' + plan.unitPriceText + ' × ' + plan.units + ' 份' })
    items.push({ label: '拟延长时段', value: plan.period })
    items.push({ label: '预计补款', value: '¥' + plan.payableText, highlight: true })
    warning = '确认后仅向服务人员发出申请，不会立即扣款，也暂不延长服务时间。'
  } else if (kind === 'agree') {
    title = '确认同意加时方案'
    confirmLabel = '确认同意'
    cancelLabel = '再想想'
    items.push({ label: '发起方', value: fromLabel || '服务人员' })
    items.push({ label: '计费时长', value: plan.minutes + ' 分钟' })
    items.push({ label: '计费规则', value: '每 ' + plan.unitMinutes + ' 分钟 ¥' + plan.unitPriceText + ' × ' + plan.units + ' 份' })
    items.push({ label: '拟延长时段', value: plan.period })
    items.push({ label: '应付补款', value: '¥' + plan.payableText, highlight: true })
    warning = '同意后还需生成补款单，付款后服务才会延长。'
  } else if (kind === 'decline') {
    title = phase === 'buyer_waiting' ? '确认撤回加时申请' : phase === 'approved' ? '确认放弃本次加时' : '确认拒绝加时方案'
    confirmLabel = phase === 'buyer_waiting' ? '确认撤回' : phase === 'approved' ? '确认放弃' : '确认拒绝'
    cancelLabel = '保留当前方案'
    danger = true
    items.push({ label: '发起方', value: fromLabel })
    items.push({ label: '涉及时长', value: plan.minutes + ' 分钟' })
    items.push({ label: '对应金额', value: '¥' + plan.payableText })
    warning = '确认后将结束本次加时方案，不会生成补款单，原预计结束时间不变。'
  } else if (kind === 'purchase') {
    title = '确认生成加时补款单'
    confirmLabel = '确认生成补款单'
    cancelLabel = '暂不生成'
    items.push({ label: '发起方', value: fromLabel })
    items.push({ label: '计费时长', value: plan.minutes + ' 分钟' })
    items.push({ label: '计费规则', value: '每 ' + plan.unitMinutes + ' 分钟 ¥' + plan.unitPriceText + ' × ' + plan.units + ' 份' })
    items.push({ label: '拟延长时段', value: plan.period })
    items.push({ label: '补款单金额', value: '¥' + plan.payableText, highlight: true })
    warning = '生成后将产生独立的未支付补款单，不会自动发起支付，也不会立即延长服务时间。'
  }

  return Object.freeze({
    kind,
    title,
    confirmLabel,
    cancelLabel,
    warning,
    danger,
    number: target.number,
    version: target.version,
    requestedMinutes,
    plan,
    items: Object.freeze(items),
  })
}

function pendingCheckSegment(target, items) {
  return items.find(item => !item.resolved && item.paymentStatus === 'unpaid' &&
    needsPaymentCheck(target, item.number))?.number || ''
}

export function useLiveExtra() {
  const order = shallowRef(null)
  const overtime = shallowRef(null)
  const supplements = shallowRef([])
  const supplementsVerified = ref(false)
  const supplementsError = ref('')
  const highlightedSupplementNo = ref('')
  const uncertainPaymentSegment = ref('')
  const ineligible = ref(false)
  const minutesInput = ref('')
  const preview = shallowRef(null)
  const pendingConfirm = shallowRef(null)
  const formError = ref('')
  const notice = ref('')
  const noticeTone = ref('')
  const needsVerification = ref(false)
  const verificationMessage = ref('')
  const rereadStatus = ref('')
  const previewing = ref(false)
  const submitting = ref(false)
  const preparingSupplementPay = ref(false)
  const payingSupplement = ref(false)
  const queryingSupplement = ref(false)
  const reloading = ref(false)

  // WeakMap-bound objects and confirmation proofs stay outside Vue reactivity.
  let loadedCtx = null
  let currentProof = null
  let previewProof = null
  let pendingConfirmProof = null
  let pendingSupplementPay = null
  let operationId = 0
  let loadId = 0
  let reloadSeq = 0
  let inPostWriteReload = false
  let pendingPostWriteVerify = null
  let pendingCreatedSegment = null
  let fallbackCreatedSupplement = null

  function clearDrafts() {
    previewProof = null
    pendingConfirmProof = null
    pendingSupplementPay = null
    preview.value = null
    pendingConfirm.value = null
  }

  function reset() {
    operationId += 1
    loadedCtx = null
    currentProof = null
    previewProof = null
    pendingConfirmProof = null
    pendingSupplementPay = null
    fallbackCreatedSupplement = null
    order.value = null
    overtime.value = null
    supplements.value = []
    supplementsVerified.value = false
    supplementsError.value = ''
    highlightedSupplementNo.value = ''
    uncertainPaymentSegment.value = ''
    ineligible.value = false
    minutesInput.value = ''
    preview.value = null
    pendingConfirm.value = null
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    needsVerification.value = false
    verificationMessage.value = ''
    rereadStatus.value = ''
    previewing.value = false
    submitting.value = false
    preparingSupplementPay.value = false
    payingSupplement.value = false
    queryingSupplement.value = false
    if (!inPostWriteReload) {
      reloadSeq += 1
      reloading.value = false
      pendingPostWriteVerify = null
      pendingCreatedSegment = null
    }
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    const { row, target } = ctx
    if (!isRecord(row) || !isRecord(target) ||
        typeof target.owner !== 'string' || !target.owner.trim() ||
        typeof target.number !== 'string' || !ORDER_NUMBER.test(target.number) ||
        row.number !== target.number ||
        !nonNegativeInt(row.version) || !nonNegativeInt(target.version) ||
        row.version !== target.version) {
      throw new Error('invalid_order_context')
    }
    if (!isEligibleOrder(row)) {
      if (!ctx.current()) return
      loadedCtx = ctx
      loadId += 1
      currentProof = null
      clearDrafts()
      order.value = formatOrder(row)
      overtime.value = null
      supplements.value = []
      supplementsVerified.value = false
      supplementsError.value = ''
      ineligible.value = true
      return
    }

    let rawOvertime
    try {
      rawOvertime = await ctx.request(readAppointmentOvertime, target.number)
    } catch (error) {
      if (!ctx.current()) return
      if (isRoleError(error)) {
        ctx.deny()
        return
      }
      if (error?.statusCode === 403 || error?.statusCode === 404) throw error
      throw new Error('overtime_read_failed')
    }
    if (!ctx.current()) return
    const verifiedOvertime = projectVerifiedOvertime(rawOvertime, target)
    if (!verifiedOvertime) throw new Error('overtime_unverified')

    const items = []
    const seenNumbers = new Set()
    let beforeId = null
    let verifiedList = true
    let listError = ''
    try {
      for (let pageIndex = 0; pageIndex < MAX_SUPPLEMENT_PAGES; pageIndex += 1) {
        const page = beforeId === null
          ? await ctx.request(readAppointmentSupplements, target.number)
          : await ctx.request(readAppointmentSupplements, target.number, beforeId)
        if (!ctx.current()) return
        if (!isRecord(page) || !Array.isArray(page.items)) {
          verifiedList = false
          listError = '加时补款记录状态异常，请重新读取或返回原订单核实'
          break
        }
        let pageValid = true
        for (let i = 0; i < page.items.length; i += 1) {
          const projected = projectSupplementItem(page.items[i], target.number)
          if (!projected || seenNumbers.has(projected.number)) {
            pageValid = false
            break
          }
          seenNumbers.add(projected.number)
          items.push(projected)
        }
        if (!pageValid) {
          verifiedList = false
          listError = '加时补款记录状态异常，请重新读取或返回原订单核实'
          break
        }
        if (page.next_before_id === null) break
        if (!positiveInt(page.next_before_id)) {
          verifiedList = false
          listError = '加时补款记录状态异常，请重新读取或返回原订单核实'
          break
        }
        if (pageIndex === MAX_SUPPLEMENT_PAGES - 1) {
          verifiedList = false
          listError = '加时补款记录较多，请前往原订单核对全部记录'
          break
        }
        beforeId = page.next_before_id
      }
    } catch (error) {
      if (!ctx.current()) return
      if (isRoleError(error) || error?.statusCode === 403) {
        ctx.deny()
        return
      }
      verifiedList = false
      listError = '加时补款记录暂时无法核实，请重新读取后再操作'
    }

    let createdFallback = null
    if (pendingCreatedSegment && ORDER_NUMBER.test(pendingCreatedSegment) &&
        !items.some(item => item.number === pendingCreatedSegment)) {
      try {
        const rawDetail = await ctx.request(readAppointmentSupplement, target.number, pendingCreatedSegment)
        if (!ctx.current()) return
        const projected = projectSupplementItem(rawDetail, target.number)
        if (projected && projected.number === pendingCreatedSegment) {
          createdFallback = projected
        }
      } catch (error) {
        if (!ctx.current()) return
        if (isRoleError(error) || error?.statusCode === 403) {
          ctx.deny()
          return
        }
      }
    }

    if (!ctx.current()) return
    loadedCtx = ctx
    loadId += 1
    currentProof = verifiedOvertime.from !== null ? rawOvertime : null
    clearDrafts()
    fallbackCreatedSupplement = createdFallback
    order.value = formatOrder(row)
    overtime.value = verifiedOvertime
    supplements.value = verifiedList ? Object.freeze(items) : []
    supplementsVerified.value = verifiedList
    supplementsError.value = verifiedList ? '' : listError
    ineligible.value = false
    if (verifiedList) {
      for (const item of items) {
        if (item.resolved || item.paymentStatus === 'paid') clearPaymentCheck(target, item.number)
        else if (item.paymentStatus === 'paying' || item.paymentStatus === 'review') requirePaymentCheck(target, item.number)
      }
      uncertainPaymentSegment.value = pendingCheckSegment(target, items)
    }
  }

  const scope = useBuyerOrder(reset, load)

  const canView = computed(() => !!overtime.value && !ineligible.value && !!scope.context.value)
  const unresolvedSupplements = computed(() =>
    supplementsVerified.value ? supplements.value.filter(item => !item.resolved) : []
  )
  const blockedReason = computed(() => {
    if (!canView.value) return ''
    if (!supplementsVerified.value) return supplementsError.value || '加时补款记录暂时无法核实，当前暂不可操作'
    if (unresolvedSupplements.value.length > 1) return '存在多笔未完结补款，请返回原订单核实，暂不可在此支付或申请加时。'
    if (unresolvedSupplements.value.length > 0) return '请先处理以下补款，再申请新的加时。'
    return ''
  })
  const phase = computed(() => {
    const current = overtime.value
    if (!current) return ''
    if (current.from === null) return 'idle'
    if (current.approved) return 'approved'
    if (current.from === 'buyer') return 'buyer_waiting'
    if (current.from === 'worker') return 'worker_proposal'
    return 'unknown'
  })
  const phaseTitle = computed(() => {
    if (needsVerification.value || !supplementsVerified.value) return '加时状态待核实'
    if (unresolvedSupplements.value.length) return '待处理补款'
    if (phase.value === 'idle') return '可申请加时'
    if (phase.value === 'buyer_waiting') return '等待服务人员确认'
    if (phase.value === 'worker_proposal') return '待您确认服务人员方案'
    if (phase.value === 'approved') return '双方已同意，待生成补款单'
    return '状态待核实'
  })
  const operating = computed(() =>
    previewing.value || submitting.value || reloading.value ||
    preparingSupplementPay.value || payingSupplement.value || queryingSupplement.value
  )
  const busy = computed(() => operating.value || !!pendingConfirm.value)
  const payableSupplement = computed(() => {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx) return null
    return selectPayableSupplement({
      canView: canView.value,
      supplementsVerified: supplementsVerified.value,
      unresolvedSupplements: unresolvedSupplements.value,
      phase: phase.value,
      needsVerification: needsVerification.value,
      parentNumber: ctx.target.number,
      uncertainPaymentSegment: uncertainPaymentSegment.value,
    })
  })
  const queryableSupplement = computed(() => {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx) return null
    return selectQueryableSupplement({
      canView: canView.value,
      supplementsVerified: supplementsVerified.value,
      unresolvedSupplements: unresolvedSupplements.value,
      phase: phase.value,
      needsVerification: needsVerification.value,
      parentNumber: ctx.target.number,
      uncertainPaymentSegment: uncertainPaymentSegment.value,
    })
  })
  const canInteract = computed(() =>
    canView.value && !blockedReason.value && !needsVerification.value && phase.value !== 'unknown'
  )
  const canCompose = computed(() => canInteract.value && phase.value === 'idle')
  const canAct = computed(() =>
    canInteract.value && (phase.value === 'buyer_waiting' || phase.value === 'worker_proposal' || phase.value === 'approved')
  )
  const statusText = computed(() =>
    ineligible.value
      ? '当前订单暂不支持加时'
      : reloading.value
        ? '正在核对最新加时状态…'
        : rereadStatus.value || scope.message.value
  )
  const failed = computed(() => !overtime.value && !ineligible.value && !reloading.value && !!scope.failed.value)

  watch(minutesInput, () => {
    previewProof = null
    preview.value = null
    if (pendingConfirm.value?.kind === 'propose') {
      pendingConfirm.value = null
      pendingConfirmProof = null
    }
    if (formError.value) formError.value = ''
    if (notice.value && !needsVerification.value && noticeTone.value === 'success') {
      notice.value = ''
      noticeTone.value = ''
    }
  }, { flush: 'sync' })

  function setQuickMinutes(value) {
    if (!canCompose.value || busy.value || !quantity(value)) return false
    minutesInput.value = String(value)
    previewProof = null
    preview.value = null
    if (pendingConfirm.value?.kind === 'propose') {
      pendingConfirm.value = null
      pendingConfirmProof = null
    }
    formError.value = ''
    return true
  }

  async function runPostWriteReload(outcome) {
    // Retain just the segment terms across reload. The same display number
    // cannot prove that the returned row is the one the buyer confirmed.
    const isSupplementAction = outcome.action === 'pay_supplement' ||
      outcome.action === 'query_supplement' ||
      outcome.action === 'supplement_prepare'
    const before = isSupplementAction && (outcome.terms ||
      supplements.value.find(item => item.number === outcome.segmentNumber))
    const terms = before && { id: before.id, minutes: before.minutes, amountDue: before.amountDue }
    const myReload = ++reloadSeq
    const prevLoadId = loadId
    reloading.value = true
    pendingCreatedSegment = (outcome.kind === 'saved' && outcome.action === 'purchase')
      ? outcome.receipt.segmentNumber
      : null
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
        // Scope handles load failure state via scope.failed.
      }
    }
    if (myReload !== reloadSeq) return
    reloading.value = false
    pendingCreatedSegment = null

    const freshOk = loadId !== prevLoadId && loadedCtx && loadedCtx === scope.context.value && loadedCtx.current()
    if (freshOk) {
      pendingPostWriteVerify = null
      const fallback = fallbackCreatedSupplement
      fallbackCreatedSupplement = null
      if (isSupplementAction) {
        if (ineligible.value) {
          uncertainPaymentSegment.value = ''
          notice.value = outcome.action === 'pay_supplement'
            ? '已重新读取最新订单状态，当前订单已不可继续办理加时。请返回原订单核对补款与支付记录。'
            : outcome.action === 'query_supplement'
              ? '已重新读取最新订单状态，当前订单已不可继续办理加时。请返回原订单核对支付结果。'
              : '已重新读取最新订单状态，未发起支付，当前订单已不可继续办理加时。'
          noticeTone.value = 'warning'
          return
        }
        const matched = supplementsVerified.value && terms
          ? supplements.value.find(item => item.number === outcome.segmentNumber &&
            item.id === terms.id && item.minutes === terms.minutes && item.amountDue === terms.amountDue)
          : null
        const evaluated = evaluateSupplementPostReload(outcome, matched, {
          overtime: overtime.value,
          supplementsVerified: supplementsVerified.value,
        })
        highlightedSupplementNo.value = evaluated.highlightSegment
        const checkTarget = loadedCtx.target
        if (evaluated.uncertainSegment) requirePaymentCheck(checkTarget, evaluated.uncertainSegment)
        if (evaluated.retryConfirmed) clearPaymentCheck(checkTarget, matched.number)
        uncertainPaymentSegment.value = supplementsVerified.value
          ? pendingCheckSegment(checkTarget, supplements.value)
          : ''
        needsVerification.value = evaluated.needsVerification
        verificationMessage.value = evaluated.needsVerification ? evaluated.notice : ''
        notice.value = evaluated.notice
        noticeTone.value = evaluated.noticeTone
        return
      }
      if (ineligible.value) {
        notice.value = outcome.kind === 'saved'
          ? '已重新读取最新订单状态，当前订单已不可继续办理加时。请返回原订单核对记录。'
          : outcome.kind === 'conflict'
            ? '订单状态已变化，本次操作未生效，当前订单已不可办理加时。'
            : '本次操作结果未获确认，已读取最新订单状态，当前订单已不可办理加时。'
        noticeTone.value = 'warning'
        return
      }
      if (outcome.kind === 'saved' && outcome.action === 'propose') {
        if (supplementsVerified.value && unresolvedSupplements.value.length === 0 &&
            matchesOvertimeReceipt(overtime.value, outcome.receipt, 'buyer', false)) {
          notice.value = '加时申请已发出。'
          noticeTone.value = 'success'
          needsVerification.value = false
          verificationMessage.value = ''
        } else {
          const message = verificationText(outcome)
          needsVerification.value = true
          verificationMessage.value = message
          notice.value = message
          noticeTone.value = 'warning'
        }
      } else if (outcome.kind === 'saved' && outcome.action === 'agree') {
        if (supplementsVerified.value && unresolvedSupplements.value.length === 0 &&
            matchesOvertimeReceipt(overtime.value, outcome.receipt, 'worker', true)) {
          notice.value = '已同意加时方案。服务时间尚未延长，如需继续请手动生成加时补款单。'
          noticeTone.value = 'success'
          needsVerification.value = false
          verificationMessage.value = ''
        } else {
          const message = verificationText(outcome)
          needsVerification.value = true
          verificationMessage.value = message
          notice.value = message
          noticeTone.value = 'warning'
        }
      } else if (outcome.kind === 'saved' && outcome.action === 'decline') {
        if (supplementsVerified.value && unresolvedSupplements.value.length === 0 &&
            matchesDeclineReceipt(overtime.value, outcome.receipt)) {
          notice.value = '已取消本次加时方案，原预计结束时间不变。'
          noticeTone.value = 'success'
          needsVerification.value = false
          verificationMessage.value = ''
        } else {
          const message = verificationText(outcome)
          needsVerification.value = true
          verificationMessage.value = message
          notice.value = message
          noticeTone.value = 'warning'
        }
      } else if (outcome.kind === 'saved' && outcome.action === 'purchase') {
        const matched = supplementsVerified.value
          ? supplements.value.find(item => item.number === outcome.receipt.segmentNumber)
          : null
        const headerMatched = !!overtime.value &&
          overtime.value.number === outcome.receipt.number &&
          overtime.value.version === outcome.receipt.version &&
          overtime.value.from === null &&
          overtime.value.approved === false
        if (headerMatched && matched &&
            matched.minutes === outcome.receipt.minutes &&
            matched.amountDue === outcome.receipt.amountDue) {
          highlightedSupplementNo.value = matched.number
          if (matched.paymentStatus === 'unpaid' && !matched.counted && !matched.extensionReview) {
            notice.value = '加时补款单已生成，尚未付款。服务时间暂未延长。'
            noticeTone.value = 'info'
            needsVerification.value = false
            verificationMessage.value = ''
          } else {
            const message = '已核对补款单 ' + matched.number + '（当前状态：' + matched.statusText + ' · ' + matched.paymentText + '，' + matched.effectText + '），请返回原订单核对最新记录。'
            needsVerification.value = true
            verificationMessage.value = message
            notice.value = message
            noticeTone.value = 'warning'
          }
        } else if (fallback && fallback.number === outcome.receipt.segmentNumber) {
          highlightedSupplementNo.value = fallback.number
          const message = '已查到补款单 ' + fallback.number + '（' + fallback.statusText + ' · ' + fallback.paymentText + '），但最新列表或原单版本仍需核对，请前往原订单确认。'
          needsVerification.value = true
          verificationMessage.value = message
          notice.value = message
          noticeTone.value = 'warning'
        } else {
          const message = verificationText(outcome)
          needsVerification.value = true
          verificationMessage.value = message
          notice.value = message
          noticeTone.value = 'warning'
        }
      } else {
        const message = verificationText(outcome)
        needsVerification.value = true
        verificationMessage.value = message
        notice.value = message
        noticeTone.value = 'warning'
      }
    } else if (scope.failed.value) {
      if (isSupplementAction) {
        pendingPostWriteVerify = {
          kind: outcome.action === 'pay_supplement'
            ? 'ambiguous'
            : outcome.kind === 'conflict'
              ? 'conflict'
              : outcome.kind === 'session_refreshed'
                ? 'session_refreshed'
                : outcome.kind === 'rejected'
                  ? 'rejected'
                  : 'ambiguous',
          action: outcome.action,
          segmentNumber: outcome.segmentNumber,
          terms,
        }
        rereadStatus.value = outcome.action === 'pay_supplement'
          ? '支付结果尚未核实，暂时无法读取最新状态。请勿重复支付，稍后重新加载确认'
          : outcome.action === 'query_supplement'
            ? '暂时无法读取最新补款状态，请勿重复支付，稍后重新加载确认'
            : '补款详情核对中断，未发起支付，请重新加载确认'
        return
      }
      pendingPostWriteVerify = {
        kind: outcome.kind === 'conflict'
          ? 'conflict'
          : outcome.kind === 'session_refreshed'
            ? 'session_refreshed'
            : outcome.kind === 'rejected'
              ? 'rejected'
              : 'ambiguous',
        action: outcome.action,
      }
      rereadStatus.value = outcome.kind === 'saved'
        ? '操作回执已返回，但暂时无法核对最新加时状态，请重新加载确认'
        : outcome.kind === 'conflict'
          ? '订单版本或状态已变化，暂时无法核对最新加时状态，请重新加载确认'
          : '本次操作结果未获确认，暂时无法核对最新加时状态，请重新加载确认'
    } else {
      pendingPostWriteVerify = null
    }
  }

  async function requestPreview() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canCompose.value || busy.value) return false
    const minutes = parseMinutes(minutesInput.value)
    if (!minutes) {
      previewProof = null
      preview.value = null
      formError.value = '请输入有效的正整数加时分钟数'
      return false
    }
    if (!overtime.value?.expectedEndIso) {
      formError.value = '当前预计结束时间待核实，请先重新读取'
      return false
    }
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    previewProof = null
    preview.value = null
    previewing.value = true
    const op = ++operationId
    const expectedTarget = { owner: ctx.target.owner, number: ctx.target.number, version: ctx.target.version }
    const expectedEndIso = overtime.value.expectedEndIso
    let outcome = null
    try {
      const raw = await ctx.request(previewOvertime, ctx.target, minutes)
      if (op !== operationId || !ctx.current()) return false
      if (parseMinutes(minutesInput.value) !== minutes) {
        formError.value = '加时分钟数已修改，请重新试算'
        return false
      }
      const verified = projectVerifiedPreview(raw, expectedTarget, minutes, expectedEndIso)
      if (!verified) {
        outcome = { kind: 'ambiguous', action: 'preview' }
      } else {
        previewProof = raw
        preview.value = verified
        return true
      }
    } catch (error) {
      if (op !== operationId || !ctx.current()) return false
      if (isDeniedWriteError(error)) {
        ctx.deny()
        return false
      }
      if (error?.statusCode === 409) outcome = { kind: 'conflict', action: 'preview' }
      else if (error?.code === 'confirmation_required') outcome = { kind: 'session_refreshed', action: 'preview' }
      else if (error?.statusCode === 400 || error?.statusCode === 422) {
        formError.value = '当前加时时长暂不可试算，请调整分钟数或刷新状态后重试'
      } else {
        formError.value = '试算结果暂未获确认，请重新获取试算或刷新状态'
      }
    } finally {
      if (op === operationId && ctx.current()) previewing.value = false
    }
    if (outcome && op === operationId && ctx.current()) {
      await runPostWriteReload(outcome)
    }
    return false
  }

  function requestPropose() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canCompose.value || busy.value) return false
    const currentPreview = preview.value
    if (!currentPreview || !previewProof ||
        currentPreview.number !== ctx.target.number ||
        currentPreview.version !== ctx.target.version ||
        !overtime.value ||
        currentPreview.plan.startAt !== overtime.value.expectedEndIso) {
      previewProof = null
      preview.value = null
      formError.value = '请先试算费用'
      return false
    }
    if (parseMinutes(minutesInput.value) !== currentPreview.requestedMinutes) {
      previewProof = null
      preview.value = null
      formError.value = '加时分钟数已修改，请重新试算'
      return false
    }
    formError.value = ''
    pendingConfirmProof = previewProof
    pendingConfirm.value = buildConfirmation('propose', ctx.target, currentPreview.plan, {
      requestedMinutes: currentPreview.requestedMinutes,
      rounded: currentPreview.rounded,
    })
    return true
  }

  function requestAgree() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canAct.value || busy.value) return false
    if (phase.value !== 'worker_proposal' || !currentProof || !overtime.value?.plan) return false
    if (overtime.value.number !== ctx.target.number || overtime.value.version !== ctx.target.version) return false
    formError.value = ''
    pendingConfirmProof = currentProof
    pendingConfirm.value = buildConfirmation('agree', ctx.target, overtime.value.plan, {
      fromLabel: overtime.value.fromLabel,
      phase: phase.value,
    })
    return true
  }

  function requestDecline() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canAct.value || busy.value) return false
    if (!currentProof || !overtime.value?.plan) return false
    if (overtime.value.number !== ctx.target.number || overtime.value.version !== ctx.target.version) return false
    formError.value = ''
    pendingConfirmProof = currentProof
    pendingConfirm.value = buildConfirmation('decline', ctx.target, overtime.value.plan, {
      fromLabel: overtime.value.fromLabel,
      phase: phase.value,
    })
    return true
  }

  function requestCreateSupplement() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canAct.value || busy.value) return false
    if (phase.value !== 'approved' || !currentProof || !overtime.value?.plan) return false
    if (overtime.value.number !== ctx.target.number || overtime.value.version !== ctx.target.version) return false
    formError.value = ''
    pendingConfirmProof = currentProof
    pendingConfirm.value = buildConfirmation('purchase', ctx.target, overtime.value.plan, {
      fromLabel: overtime.value.fromLabel,
      phase: phase.value,
    })
    return true
  }

  function cancelConfirm() {
    if (operating.value) return false
    pendingConfirm.value = null
    pendingConfirmProof = null
    pendingSupplementPay = null
    return true
  }

  async function requestPaySupplement(expectedSegment) {
    if (arguments.length > 1) return false
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || busy.value) return false
    const item = payableSupplement.value
    if (!item) return false
    if (arguments.length === 1 && (typeof expectedSegment !== 'string' || expectedSegment !== item.number)) {
      return false
    }
    // 另一页面实例可能刚发起过支付。
    if (needsPaymentCheck(ctx.target, item.number)) {
      uncertainPaymentSegment.value = item.number
      return false
    }
    const expectedOwner = ctx.target.owner
    const expectedParent = ctx.target.number
    const expectedParentVersion = ctx.target.version
    const expectedSegmentNo = item.number
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    pendingConfirm.value = null
    pendingConfirmProof = null
    pendingSupplementPay = null
    preparingSupplementPay.value = true
    const op = ++operationId
    let reloadOutcome = null
    try {
      const rawDetail = await ctx.request(readAppointmentSupplement, expectedParent, expectedSegmentNo)
      if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
          !ctx.current() || ctx.target.owner !== expectedOwner || ctx.target.number !== expectedParent) {
        return false
      }
      const detail = projectVerifiedSupplementDetail(rawDetail, item, expectedParent, 'pay')
      if (!detail || payableSupplement.value !== item) {
        reloadOutcome = { kind: 'detail_mismatch', action: 'supplement_prepare', segmentNumber: expectedSegmentNo }
      } else {
        pendingSupplementPay = Object.freeze({
          owner: expectedOwner,
          parentNumber: expectedParent,
          parentVersion: expectedParentVersion,
          segmentNumber: detail.number,
          segmentVersion: detail.version,
          amountDue: detail.amountDue,
          minutes: detail.minutes,
          id: detail.id,
        })
        pendingConfirmProof = null
        pendingConfirm.value = buildSupplementPayConfirmation(expectedParent, detail)
        return true
      }
    } catch (error) {
      if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
          !ctx.current() || ctx.target.owner !== expectedOwner || ctx.target.number !== expectedParent) {
        return false
      }
      if (isDeniedWriteError(error)) {
        ctx.deny()
        return false
      }
      // The detail reader also rejects malformed fields before returning a row.
      // Refresh the list without opening or reissuing a payment.
      reloadOutcome = {
        kind: error?.code === 'confirmation_required' ? 'session_refreshed' : 'detail_mismatch',
        action: 'supplement_prepare',
        segmentNumber: expectedSegmentNo,
      }
    } finally {
      if (op === operationId && ctx === loadedCtx && ctx.current()) preparingSupplementPay.value = false
    }
    if (reloadOutcome && op === operationId && ctx === loadedCtx && ctx.current()) {
      await runPostWriteReload(reloadOutcome)
    }
    return false
  }

  async function querySupplementPayment(expectedSegment) {
    if (arguments.length > 1) return false
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || busy.value) return false
    const item = queryableSupplement.value
    if (!item) return false
    if (arguments.length === 1 && (typeof expectedSegment !== 'string' || expectedSegment !== item.number)) {
      return false
    }
    const expectedOwner = ctx.target.owner
    const expectedParent = ctx.target.number
    const expectedSegmentNo = item.number
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    if (isSupplementPaymentActive(ctx.target, expectedSegmentNo)) {
      notice.value = '上一次支付仍在处理中，请稍后查询，勿重复支付。'
      noticeTone.value = 'warning'
      return false
    }
    queryingSupplement.value = true
    const op = ++operationId
    let outcome = null
    try {
      const rawDetail = await ctx.request(readAppointmentSupplement, expectedParent, expectedSegmentNo)
      if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
          !ctx.current() || ctx.target.owner !== expectedOwner || ctx.target.number !== expectedParent) {
        return false
      }
      const detail = projectVerifiedSupplementDetail(rawDetail, item, expectedParent, 'query')
      if (!detail) {
        outcome = { kind: 'detail_mismatch', action: 'query_supplement', segmentNumber: expectedSegmentNo }
      } else if (detail.paymentStatus === 'unpaid' && detail.paymentStarted === false) {
        // 尚未分配付款编号，没有可查的渠道记录。
        outcome = { kind: 'not_started', action: 'query_supplement', segmentNumber: detail.number }
      } else {
        const queryTarget = Object.freeze({
          owner: expectedOwner,
          number: expectedParent,
          version: detail.version,
          amount_due: detail.amountDue,
        })
        const rawReceipt = await ctx.request(queryAppointmentSupplementPayment, queryTarget, detail.number)
        if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
            !ctx.current() || ctx.target.owner !== expectedOwner || ctx.target.number !== expectedParent) {
          return false
        }
        const receipt = projectSupplementPaymentReceipt(
          rawReceipt,
          expectedParent,
          detail.number,
          detail.version,
          detail.amountDue
        )
        outcome = receipt
          ? { kind: 'queried', action: 'query_supplement', segmentNumber: detail.number, receipt }
          : { kind: 'ambiguous', action: 'query_supplement', segmentNumber: detail.number }
      }
    } catch (error) {
      if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
          !ctx.current() || ctx.target.owner !== expectedOwner || ctx.target.number !== expectedParent) {
        return false
      }
      if (isDeniedWriteError(error)) {
        ctx.deny()
        return false
      }
      if (error?.statusCode === 409) outcome = { kind: 'conflict', action: 'query_supplement', segmentNumber: expectedSegmentNo }
      else if (error?.code === 'confirmation_required') outcome = { kind: 'session_refreshed', action: 'query_supplement', segmentNumber: expectedSegmentNo }
      else if (error?.statusCode === 400 || error?.statusCode === 422) outcome = { kind: 'rejected', action: 'query_supplement', segmentNumber: expectedSegmentNo }
      else outcome = { kind: 'ambiguous', action: 'query_supplement', segmentNumber: expectedSegmentNo }
    } finally {
      if (op === operationId && ctx === loadedCtx && ctx.current()) queryingSupplement.value = false
    }
    if (outcome && op === operationId && ctx === loadedCtx && ctx.current()) {
      await runPostWriteReload(outcome)
      return true
    }
    return false
  }

  async function confirmAction() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || operating.value) return false
    const pending = pendingConfirm.value
    if (!pending) {
      pendingConfirmProof = null
      pendingSupplementPay = null
      return false
    }

    if (pending.kind === 'pay_supplement') {
      const payDraft = pendingSupplementPay
      const currentPayable = payableSupplement.value
      if (!payDraft || !currentPayable ||
          payDraft.owner !== ctx.target.owner ||
          payDraft.parentNumber !== ctx.target.number ||
          payDraft.parentVersion !== ctx.target.version ||
          pending.number !== payDraft.parentNumber ||
          pending.segmentNumber !== payDraft.segmentNumber ||
          pending.minutes !== payDraft.minutes ||
          pending.amountDue !== payDraft.amountDue ||
          currentPayable.id !== payDraft.id ||
          currentPayable.number !== payDraft.segmentNumber ||
          currentPayable.minutes !== payDraft.minutes ||
          currentPayable.amountDue !== payDraft.amountDue ||
          !nonNegativeInt(payDraft.segmentVersion) ||
          !positiveInt(payDraft.amountDue) ||
          needsPaymentCheck(ctx.target, payDraft.segmentNumber)) {
        pendingConfirm.value = null
        pendingConfirmProof = null
        pendingSupplementPay = null
        return false
      }
      // Consume the draft synchronously before entering checkout/cashier.
      pendingConfirm.value = null
      pendingConfirmProof = null
      pendingSupplementPay = null
      formError.value = ''
      notice.value = ''
      noticeTone.value = ''
      payingSupplement.value = true
      submitting.value = true
      const op = ++operationId
      const payTarget = Object.freeze({
        owner: payDraft.owner,
        number: payDraft.parentNumber,
        version: payDraft.segmentVersion,
        amount_due: payDraft.amountDue,
      })
      let outcome = null
      const endPayment = beginSupplementPayment(ctx.target, payDraft.segmentNumber)
      try {
        const raw = await ctx.request(payAppointmentSupplement, payTarget, payDraft.segmentNumber)
        if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
            !ctx.current() || ctx.target.owner !== payDraft.owner || ctx.target.number !== payDraft.parentNumber) {
          return false
        }
        const checked = projectCashierPaymentResult(
          raw,
          payDraft.parentNumber,
          payDraft.segmentNumber,
          payDraft.segmentVersion,
          payDraft.amountDue
        )
        outcome = checked
          ? {
              kind: 'returned',
              action: 'pay_supplement',
              segmentNumber: payDraft.segmentNumber,
              cashier: checked.cashier,
              receipt: checked.receipt,
            }
          : { kind: 'ambiguous', action: 'pay_supplement', segmentNumber: payDraft.segmentNumber }
      } catch (error) {
        if (op !== operationId || ctx !== loadedCtx || ctx !== scope.context.value ||
            !ctx.current() || ctx.target.owner !== payDraft.owner || ctx.target.number !== payDraft.parentNumber) {
          return false
        }
        if (isDeniedWriteError(error)) {
          ctx.deny()
          return false
        }
        if (error?.statusCode === 409) outcome = { kind: 'conflict', action: 'pay_supplement', segmentNumber: payDraft.segmentNumber }
        else if (error?.code === 'confirmation_required') outcome = { kind: 'session_refreshed', action: 'pay_supplement', segmentNumber: payDraft.segmentNumber }
        else if (error?.statusCode === 400 || error?.statusCode === 422) outcome = { kind: 'rejected', action: 'pay_supplement', segmentNumber: payDraft.segmentNumber }
        else outcome = { kind: 'ambiguous', action: 'pay_supplement', segmentNumber: payDraft.segmentNumber }
      } finally {
        endPayment()
        if (op === operationId && ctx === loadedCtx && ctx.current()) {
          payingSupplement.value = false
          submitting.value = false
        }
      }
      if (outcome && op === operationId && ctx === loadedCtx && ctx.current()) {
        await runPostWriteReload(outcome)
        return true
      }
      return false
    }

    if (!canInteract.value) return false
    const proof = pendingConfirmProof
    if (!proof || pending.number !== ctx.target.number || pending.version !== ctx.target.version) {
      pendingConfirm.value = null
      pendingConfirmProof = null
      return false
    }
    if (!nonNegativeInt(ctx.target.version) || ctx.target.version >= Number.MAX_SAFE_INTEGER) {
      pendingConfirm.value = null
      pendingConfirmProof = null
      formError.value = '当前订单版本暂不可操作，请重新加载'
      return false
    }

    if (pending.kind === 'propose') {
      const currentPreview = preview.value
      if (phase.value !== 'idle' || previewProof !== proof || !currentPreview ||
          parseMinutes(minutesInput.value) !== pending.requestedMinutes ||
          currentPreview.version !== ctx.target.version ||
          currentPreview.plan.startAt !== overtime.value?.expectedEndIso ||
          !samePlanData(currentPreview.plan, pending.plan)) {
        clearDrafts()
        formError.value = '输入或试算已变化，请重新试算'
        return false
      }
    } else if (pending.kind === 'agree') {
      if (phase.value !== 'worker_proposal' || currentProof !== proof ||
          !samePlanData(overtime.value?.plan, pending.plan)) {
        pendingConfirm.value = null
        pendingConfirmProof = null
        formError.value = '当前方案已变化，请重新核对后再操作'
        return false
      }
    } else if (pending.kind === 'decline') {
      if ((phase.value !== 'buyer_waiting' && phase.value !== 'worker_proposal' && phase.value !== 'approved') ||
          currentProof !== proof || !samePlanData(overtime.value?.plan, pending.plan)) {
        pendingConfirm.value = null
        pendingConfirmProof = null
        formError.value = '当前方案已变化，请重新核对后再操作'
        return false
      }
    } else if (pending.kind === 'purchase') {
      if (phase.value !== 'approved' || currentProof !== proof ||
          !samePlanData(overtime.value?.plan, pending.plan)) {
        pendingConfirm.value = null
        pendingConfirmProof = null
        formError.value = '当前方案已变化，请重新核对后再操作'
        return false
      }
    } else {
      pendingConfirm.value = null
      pendingConfirmProof = null
      return false
    }

    // Consume the proof reference synchronously before issuing the write.
    pendingConfirm.value = null
    pendingConfirmProof = null
    if (pending.kind === 'propose') {
      previewProof = null
      preview.value = null
    } else {
      currentProof = null
    }

    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    submitting.value = true
    const op = ++operationId
    const expectedTarget = { owner: ctx.target.owner, number: ctx.target.number, version: ctx.target.version }
    const submittedPlan = pending.plan
    let outcome = null

    try {
      if (pending.kind === 'propose') {
        const raw = await ctx.request(proposeOvertime, ctx.target, proof)
        if (op !== operationId || !ctx.current()) return false
        const receipt = projectVerifiedOvertime(raw, expectedTarget, { expectVersionGreater: true })
        outcome = receipt && receipt.from === 'buyer' && !receipt.approved &&
          receipt.expectedEndIso === submittedPlan.startAt &&
          samePlanData(receipt.plan, submittedPlan)
          ? { kind: 'saved', action: 'propose', receipt }
          : { kind: 'ambiguous', action: 'propose' }
      } else if (pending.kind === 'agree') {
        const raw = await ctx.request(respondToOvertime, ctx.target, proof, 'agree')
        if (op !== operationId || !ctx.current()) return false
        const receipt = projectVerifiedOvertime(raw, expectedTarget, { expectVersionGreater: true })
        outcome = receipt && receipt.from === 'worker' && receipt.approved === true &&
          receipt.expectedEndIso === submittedPlan.startAt &&
          samePlanData(receipt.plan, submittedPlan)
          ? { kind: 'saved', action: 'agree', receipt }
          : { kind: 'ambiguous', action: 'agree' }
      } else if (pending.kind === 'decline') {
        const raw = await ctx.request(respondToOvertime, ctx.target, proof, 'decline')
        if (op !== operationId || !ctx.current()) return false
        const receipt = projectVerifiedOvertime(raw, expectedTarget, { expectVersionGreater: true })
        outcome = receipt && receipt.from === null && !receipt.approved &&
          receipt.expectedEndIso === submittedPlan.startAt
          ? { kind: 'saved', action: 'decline', receipt }
          : { kind: 'ambiguous', action: 'decline' }
      } else if (pending.kind === 'purchase') {
        const raw = await ctx.request(createOvertimeSupplement, ctx.target, proof)
        if (op !== operationId || !ctx.current()) return false
        const receipt = projectSupplementReceipt(raw, expectedTarget, submittedPlan)
        outcome = receipt
          ? { kind: 'saved', action: 'purchase', receipt }
          : { kind: 'ambiguous', action: 'purchase' }
      }
    } catch (error) {
      if (op !== operationId || !ctx.current()) return false
      if (isDeniedWriteError(error)) {
        ctx.deny()
        return false
      }
      if (error?.statusCode === 409) outcome = { kind: 'conflict', action: pending.kind }
      else if (error?.code === 'confirmation_required') outcome = { kind: 'session_refreshed', action: pending.kind }
      else if (error?.statusCode === 400 || error?.statusCode === 422) outcome = { kind: 'rejected', action: pending.kind }
      else outcome = { kind: 'ambiguous', action: pending.kind }
    } finally {
      if (op === operationId && ctx.current()) submitting.value = false
    }

    if (outcome && op === operationId && ctx.current()) {
      await runPostWriteReload(outcome)
      return true
    }
    return false
  }

  function acknowledgeVerification() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current()) return false
    if (!canView.value || busy.value || !needsVerification.value) return false
    needsVerification.value = false
    verificationMessage.value = ''
    notice.value = ''
    noticeTone.value = ''
    formError.value = ''
    clearDrafts()
    return true
  }

  function reload() {
    if (busy.value) return
    if (pendingPostWriteVerify) return runPostWriteReload(pendingPostWriteVerify)
    return scope.reload()
  }

  function openOriginalOrder() {
    const no = order.value?.no
    if (!no || !ORDER_NUMBER.test(no) || typeof uni === 'undefined') return false
    const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
    const index = Array.isArray(pages)
      ? pages.findIndex(page => page?.route === 'pages/orders/detail' && page?.options?.no === no)
      : -1
    if (index >= 0 && index < pages.length - 1) {
      uni.navigateBack({ delta: pages.length - 1 - index })
    } else {
      uni.redirectTo({ url: '/pages/orders/detail?no=' + no })
    }
    return true
  }

  return {
    quickMinutes: QUICK_MINUTES,
    order,
    overtime,
    supplements,
    supplementsVerified,
    supplementsError,
    highlightedSupplementNo,
    uncertainPaymentSegment,
    unresolvedSupplements,
    payableSupplement,
    queryableSupplement,
    blockedReason,
    ineligible,
    canView,
    phase,
    phaseTitle,
    minutesInput,
    preview,
    pendingConfirm,
    formError,
    notice,
    noticeTone,
    needsVerification,
    verificationMessage,
    previewing,
    submitting,
    preparingSupplementPay,
    payingSupplement,
    queryingSupplement,
    reloading,
    busy,
    canInteract,
    canCompose,
    canAct,
    statusText,
    failed,
    setQuickMinutes,
    requestPreview,
    requestPropose,
    requestAgree,
    requestDecline,
    requestCreateSupplement,
    requestPaySupplement,
    querySupplementPayment,
    cancelConfirm,
    confirmAction,
    acknowledgeVerification,
    reload,
    openOriginalOrder,
  }
}
