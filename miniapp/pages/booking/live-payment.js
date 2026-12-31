import { computed, ref, shallowRef } from 'vue'
import { payAppointment, queryAppointmentPayment, coverAppointment } from '@/request/appointment-payments.js'
import { localTime } from '@/utils/format.js'
import { useBuyerOrder } from '../orders/buyer-order.js'
import { states, payments, refunds, amount } from '../orders/display.js'

const ORDER_NUMBER = /^[0-9]{12}$/
const QUERY_PAYMENT_STATES = new Set(['unpaid', 'paying', 'paid', 'closed', 'review'])
const confirmIntents = new WeakMap()

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const isRoleError = error => ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code)
const isDeniedError = error => isRoleError(error) || error?.statusCode === 403 || error?.statusCode === 404
const formatMoney = cents => '¥' + amount(cents)

function currentAppId() {
  const appId = typeof uni !== 'undefined' ? uni.getAccountInfoSync?.()?.miniProgram?.appId : ''
  return typeof appId === 'string' && appId && appId !== 'touristappid' ? appId : ''
}

function sameScope(a, b) {
  return !!a && !!b && a.owner === b.owner && a.appId === b.appId && a.number === b.number
}

function formatTime(value) {
  if (typeof value !== 'string') return ''
  const ms = Date.parse(value)
  return Number.isFinite(ms) ? localTime(ms) : ''
}

function validateOrderContext(ctx) {
  if (!isRecord(ctx) || !isRecord(ctx.row) || !isRecord(ctx.target)) {
    throw new Error('invalid_order_context')
  }
  const { row, target } = ctx
  if (typeof target.owner !== 'string' || !target.owner.trim() ||
      typeof target.number !== 'string' || !ORDER_NUMBER.test(target.number) ||
      row.number !== target.number ||
      !nonNegativeInt(row.version) || !nonNegativeInt(target.version) ||
      row.version !== target.version ||
      typeof row.service_name !== 'string' || !row.service_name.trim() ||
      !hasOwn(states, row.status) || !hasOwn(payments, row.payment_status) || !hasOwn(refunds, row.refund_status) ||
      (row.amount_due !== null && !nonNegativeInt(row.amount_due)) ||
      (row.paid !== null && !nonNegativeInt(row.paid)) ||
      !nonNegativeInt(row.refunded) ||
      (row.paid !== null && row.refunded > row.paid) ||
      (row.payment_started !== undefined && typeof row.payment_started !== 'boolean')) {
    throw new Error('invalid_order_context')
  }
}

function formatOrder(row) {
  const paidConfirmed = row.payment_status === 'paid' && positiveInt(row.amount_due) && row.paid === row.amount_due
  const coveredConfirmed = row.payment_status === 'covered' && row.amount_due === 0 && !Object.is(row.amount_due, -0) &&
    row.paid === 0
  return {
    no: row.number,
    name: row.service_name,
    statusCode: row.status,
    paymentCode: row.payment_status,
    refundCode: row.refund_status,
    status: states[row.status],
    payment: payments[row.payment_status],
    refund: refunds[row.refund_status],
    hasAmount: row.amount_due !== null,
    isZeroAmount: row.amount_due === 0 && !Object.is(row.amount_due, -0),
    isPositiveAmount: positiveInt(row.amount_due),
    dueText: row.amount_due === null ? '待确定' : formatMoney(row.amount_due),
    paidText: row.paid === null ? '待核实' : formatMoney(row.paid),
    hasRefunded: row.refunded > 0,
    refundedText: row.refunded > 0 ? formatMoney(row.refunded) : '',
    showRefundRow: row.refund_status !== 'none' || row.refunded > 0,
    paidConfirmed,
    coveredConfirmed,
    time: formatTime(row.scheduled_at),
    created: formatTime(row.created_at),
    completed: formatTime(row.completed_at),
  }
}

function buildCashTarget(target, row) {
  if (!positiveInt(row.amount_due)) return null
  return Object.freeze({
    owner: target.owner,
    number: target.number,
    version: target.version,
    amount_due: row.amount_due,
  })
}

function buildCoverTarget(target, row) {
  if (row.status !== 'pending_settlement' || row.payment_status !== 'settling' ||
      row.amount_due !== 0 || Object.is(row.amount_due, -0)) return null
  return Object.freeze({
    owner: target.owner,
    number: target.number,
    version: target.version,
    status: row.status,
    payment_status: row.payment_status,
    amount_due: 0,
  })
}

function isValidPaymentReceipt(receipt, expectedTarget) {
  return isRecord(receipt) &&
    receipt.number === expectedTarget.number &&
    receipt.segment_number === null &&
    nonNegativeInt(receipt.version) && receipt.version >= expectedTarget.version &&
    receipt.amount_due === expectedTarget.amount_due &&
    hasOwn(states, receipt.status) &&
    QUERY_PAYMENT_STATES.has(receipt.payment_status) &&
    receipt.review === (receipt.payment_status === 'review') &&
    receipt.extension_review === false &&
    (receipt.retry_eligible === undefined ||
      (typeof receipt.retry_eligible === 'boolean' &&
        (!receipt.retry_eligible || (receipt.status === 'pending_payment' && receipt.payment_status === 'unpaid'))))
}

function canReceiptUnlockRetry(receipt, expectedTarget) {
  return isValidPaymentReceipt(receipt, expectedTarget) &&
    receipt.retry_eligible === true &&
    receipt.status === 'pending_payment' &&
    receipt.payment_status === 'unpaid' &&
    receipt.paid === 0 &&
    receipt.paid_at === null
}

function isValidCoverReceipt(receipt, expectedTarget) {
  return isRecord(receipt) &&
    receipt.number === expectedTarget.number &&
    receipt.segment_number === null &&
    nonNegativeInt(receipt.version) && receipt.version > expectedTarget.version &&
    receipt.status === 'pending_confirmation' &&
    receipt.payment_status === 'covered' &&
    nonNegativeInt(receipt.amount_due) && receipt.amount_due === 0 &&
    nonNegativeInt(receipt.paid) && receipt.paid === 0 &&
    receipt.paid_at === null && receipt.expires_at === null &&
    receipt.review === false && receipt.extension_review === false
}

function classifyPayMode(row) {
  const untouched = row.paid === 0 &&
    row.refund_status === 'none' &&
    row.refunded === 0 &&
    row.completed_at === null
  if (row.status === 'pending_payment' && row.payment_status === 'unpaid' &&
      positiveInt(row.amount_due) && untouched) {
    return 'pay'
  }
  if (row.status === 'pending_settlement' && row.payment_status === 'settling' &&
      row.amount_due === 0 && !Object.is(row.amount_due, -0) && untouched) {
    return 'cover'
  }
  if (row.payment_status === 'paying' || row.payment_status === 'review') {
    return 'query'
  }
  if (row.payment_status === 'paid' || row.payment_status === 'covered') {
    return 'settled'
  }
  if (row.payment_status === 'closed') {
    return 'closed'
  }
  return 'ineligible'
}

function normalizeRoute(route) {
  return typeof route === 'string' ? route.replace(/^\/+/, '').split('?')[0] : ''
}

function pageOrderNo(page) {
  const direct = page?.options?.no ?? page?.$page?.options?.no
  if (typeof direct === 'string' && ORDER_NUMBER.test(direct)) return direct
  const fullPath = page?.$page?.fullPath
  if (typeof fullPath === 'string') {
    const match = /[?&]no=(\d{12})(?:&|$)/.exec(fullPath)
    if (match) return match[1]
  }
  return ''
}

function navigateToResult(number, onFail) {
  if (!ORDER_NUMBER.test(number)) {
    onFail?.()
    return
  }
  uni.redirectTo({
    url: '/pages/booking/result?no=' + number,
    fail() { onFail?.() },
  })
}

function navigateToDetail(number, onFail) {
  if (!ORDER_NUMBER.test(number)) {
    onFail?.()
    return
  }
  const url = '/pages/orders/detail?no=' + number
  const pages = typeof getCurrentPages === 'function' ? getCurrentPages() : []
  let matchIndex = -1
  if (Array.isArray(pages)) {
    for (let i = pages.length - 2; i >= 0; i -= 1) {
      const page = pages[i]
      if (normalizeRoute(page?.route || page?.$page?.route) === 'pages/orders/detail' && pageOrderNo(page) === number) {
        matchIndex = i
        break
      }
    }
  }
  if (matchIndex >= 0) {
    uni.navigateBack({
      delta: pages.length - 1 - matchIndex,
      fail() {
        uni.redirectTo({ url, fail() { onFail?.() } })
      },
    })
    return
  }
  uni.redirectTo({ url, fail() { onFail?.() } })
}

function safeReloadCall(scope) {
  let promise
  try {
    promise = scope.reload()
  } catch {
    return Promise.resolve()
  }
  if (promise && typeof promise.catch === 'function') {
    return promise.catch(() => {})
  }
  return Promise.resolve()
}

export function useLivePay() {
  const order = shallowRef(null)
  const payMode = ref('')
  const supportsQuery = ref(false)
  const pendingConfirm = shallowRef(null)
  const submitting = ref(false)
  const querying = ref(false)
  const reloading = ref(false)
  const cashierPending = ref(false)
  const flightKind = ref('')
  const uncertain = ref(false)
  const notice = ref('')
  const noticeTone = ref('')
  const rereadStatus = ref('')
  // 剩余秒数；null 表示本单没有可展示的付款期限。
  const remaining = ref(null)

  let deadline = null
  let clockSkew = 0
  let timer = null
  let loadedCtx = null
  let payTarget = null
  let coverTarget = null
  let queryTarget = null
  let operationId = 0
  let loadId = 0
  let reloadSeq = 0
  let inPostActionReload = false
  let navigating = false
  let activeFlight = null
  let settledFlight = null
  let pendingGuard = null
  let retryUnlock = null

  function orderScope(target) {
    return { owner: target.owner, appId: currentAppId(), number: target.number }
  }

  function matchesRetryUnlock(target, row) {
    return !!retryUnlock &&
      sameScope(retryUnlock, orderScope(target)) &&
      retryUnlock.version === target.version &&
      retryUnlock.amount_due === row.amount_due
  }

  function clearFlight() {
    activeFlight = null
    cashierPending.value = false
    flightKind.value = ''
  }

  function stopCountdown() {
    if (timer !== null) clearInterval(timer)
    timer = null
  }

  // 只用原单的固定期限计算，页面重读和回到前台都不会顺延。
  function tick() {
    if (deadline === null) return
    remaining.value = Math.max(0, Math.ceil((deadline - Date.now() - clockSkew) / 1000))
    if (remaining.value > 0) return
    stopCountdown()
    retryUnlock = null
    payTarget = null
    if (pendingConfirm.value?.kind === 'pay') {
      confirmIntents.delete(pendingConfirm.value)
      pendingConfirm.value = null
    }
  }

  function startCountdown(row, mode) {
    stopCountdown()
    const end = mode === 'pay' ? Date.parse(row.payment_expires_at) : NaN
    const serverNow = Date.parse(row.server_time)
    deadline = Number.isFinite(end) ? end : null
    clockSkew = Number.isFinite(serverNow) ? serverNow - Date.now() : 0
    remaining.value = null
    tick()
    if (remaining.value > 0) timer = setInterval(tick, 1000)
  }

  function reset() {
    operationId += 1
    stopCountdown()
    deadline = null
    remaining.value = null
    loadedCtx = null
    payTarget = null
    coverTarget = null
    queryTarget = null
    order.value = null
    payMode.value = ''
    supportsQuery.value = false
    pendingConfirm.value = null
    submitting.value = false
    querying.value = false
    uncertain.value = false
    notice.value = ''
    noticeTone.value = ''
    rereadStatus.value = ''
    navigating = false
    retryUnlock = null
    if (!inPostActionReload) {
      reloadSeq += 1
      reloading.value = false
    }
  }

  function goToResult(ctx, number) {
    if (!ctx || !ctx.current() || navigating) return
    navigating = true
    navigateToResult(number, () => {
      if (!ctx.current()) return
      navigating = false
      retryUnlock = null
      payTarget = null
      if (payMode.value === 'pay') pendingGuard = orderScope(ctx.target)
      uncertain.value = true
      noticeTone.value = 'warning'
      notice.value = '暂时无法查看支付结果，请刷新订单状态'
    })
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    validateOrderContext(ctx)
    const { row, target } = ctx
    const currentScope = orderScope(target)
    if (activeFlight && (activeFlight.owner !== currentScope.owner || activeFlight.appId !== currentScope.appId || activeFlight.number !== currentScope.number)) {
      clearFlight()
      settledFlight = null
      pendingGuard = null
      retryUnlock = null
      ctx.deny()
      return
    }
    if (settledFlight && (settledFlight.owner !== currentScope.owner || settledFlight.appId !== currentScope.appId || settledFlight.number !== currentScope.number)) {
      settledFlight = null
    }
    if (pendingGuard && !sameScope(pendingGuard, currentScope)) pendingGuard = null
    if (retryUnlock && !sameScope(retryUnlock, currentScope)) retryUnlock = null
    const mode = classifyPayMode(row)
    if (row.payment_started === false || mode === 'settled' || mode === 'closed' || mode === 'cover') {
      if (sameScope(pendingGuard, currentScope)) pendingGuard = null
    }
    const guarded = mode === 'pay' && (
      row.payment_started === true ||
      (row.payment_started === undefined && sameScope(pendingGuard, currentScope))
    )
    loadedCtx = ctx
    payTarget = mode === 'pay' && !guarded ? buildCashTarget(target, row) : null
    coverTarget = mode === 'cover' ? buildCoverTarget(target, row) : null
    queryTarget = positiveInt(row.amount_due) ? buildCashTarget(target, row) : null
    loadId += 1
    order.value = formatOrder(row)
    payMode.value = mode
    supportsQuery.value = queryTarget !== null
    uncertain.value = guarded
    startCountdown(row, mode)
    if (expired.value) {
      payTarget = null
      retryUnlock = null
    }
    if (!activeFlight && settledFlight && settledFlight.owner === currentScope.owner &&
        settledFlight.appId === currentScope.appId && settledFlight.number === currentScope.number) {
      const number = settledFlight.number
      settledFlight = null
      goToResult(ctx, number)
    }
  }

  const scope = useBuyerOrder(reset, load)

  const hasOrder = computed(() => !!order.value && !!scope.context.value)
  const busy = computed(() => submitting.value || querying.value || cashierPending.value || reloading.value)
  const busyLabel = computed(() => {
    if (reloading.value) return '正在刷新订单…'
    if (querying.value) return '正在查询付款结果…'
    if (flightKind.value === 'cover') return '正在确认权益结清…'
    return '正在核对付款结果…'
  })
  const expired = computed(() => payMode.value === 'pay' && remaining.value === 0)
  const countdown = computed(() => {
    const left = remaining.value
    if (!left || uncertain.value || cashierPending.value) return ''
    return Math.floor(left / 60) + ':' + String(left % 60).padStart(2, '0')
  })
  const canPay = computed(() => hasOrder.value && payMode.value === 'pay' && !expired.value && !busy.value && !uncertain.value && !pendingConfirm.value)
  const canCover = computed(() => hasOrder.value && payMode.value === 'cover' && !busy.value && !uncertain.value && !pendingConfirm.value)
  const canQuery = computed(() => hasOrder.value && supportsQuery.value && (payMode.value === 'query' || expired.value || uncertain.value) && !busy.value && !pendingConfirm.value)
  const canRefresh = computed(() => hasOrder.value && !busy.value && !pendingConfirm.value)
  const canOpenResult = computed(() => hasOrder.value && !busy.value && !pendingConfirm.value &&
    (uncertain.value || expired.value || payMode.value === 'settled' || payMode.value === 'closed' || payMode.value === 'query'))
  const canOpenDetail = computed(() => hasOrder.value && !busy.value && !pendingConfirm.value)
  const pageTitle = computed(() => {
    if (expired.value || (payMode.value === 'pay' && uncertain.value)) return '核实付款结果'
    if (payMode.value === 'pay') return '确认支付'
    if (payMode.value === 'cover') return '确认权益结清'
    if (payMode.value === 'query') return '核实付款结果'
    return '订单支付'
  })
  const hero = computed(() => {
    const x = order.value
    if (!x) return { tone: 'waiting', label: '', amountText: '', note: '' }
    if (cashierPending.value) {
      return {
        tone: 'waiting',
        label: flightKind.value === 'cover' ? '权益结清确认中' : '付款结果核对中',
        amountText: x.dueText,
        note: flightKind.value === 'cover' ? '请勿重复提交。' : '请勿重复支付。',
      }
    }
    if (expired.value) {
      return {
        tone: 'waiting',
        label: '付款时间已到',
        amountText: x.dueText,
        note: '请先查询付款结果，勿重复支付。',
      }
    }
    if (uncertain.value) {
      return {
        tone: 'waiting',
        label: '结果待核实',
        amountText: x.dueText,
        note: supportsQuery.value ? '请先查询付款结果，勿重复支付。' : '请先刷新订单，勿重复提交。',
      }
    }
    if (payMode.value === 'pay') {
      return {
        tone: 'pay',
        label: '应付金额',
        amountText: x.dueText,
        note: '',
      }
    }
    if (payMode.value === 'cover') {
      return {
        tone: 'cover',
        label: '现金应付',
        amountText: x.dueText,
        note: '使用权益，无需微信支付。',
      }
    }
    if (payMode.value === 'query') {
      const heading = x.paymentCode === 'review' ? '款项待核账' : '付款结果核实中'
      return {
        tone: 'waiting',
        label: heading,
        amountText: x.dueText,
        note: supportsQuery.value ? '请先查询付款结果，勿重复支付。' : '金额待核实，请刷新订单，勿重复支付。',
      }
    }
    if (payMode.value === 'settled') {
      if (x.paidConfirmed) {
        return {
          tone: 'success',
          label: '原单已支付',
          amountText: x.paidText,
          note: x.showRefundRow ? x.refund + '，可在订单详情查看。' : '无需再次付款。',
        }
      }
      if (x.coveredConfirmed) {
        return {
          tone: 'success',
          label: '权益已结清',
          amountText: x.dueText,
          note: x.showRefundRow ? x.refund + '，可在订单详情查看。' : '无需现金支付。',
        }
      }
      return {
        tone: 'waiting',
        label: '金额待核实',
        amountText: x.dueText,
        note: '请刷新订单核对金额，勿重复支付。',
      }
    }
    if (payMode.value === 'closed') {
      return {
        tone: 'closed',
        label: '交易已关闭',
        amountText: x.dueText,
        note: '本单未付款，无法继续支付。',
      }
    }
    if (x.statusCode === 'coordinating') {
      return {
        tone: 'waiting',
        label: '待客服协调',
        amountText: x.dueText,
        note: '方案和金额确认前暂不收费。',
      }
    }
    if (!x.hasAmount) {
      return {
        tone: 'waiting',
        label: '应付金额',
        amountText: '待确定',
        note: '暂时无法付款或使用权益。',
      }
    }
    if (x.statusCode === 'pending_settlement') {
      return {
        tone: 'waiting',
        label: '暂时无法使用权益',
        amountText: x.dueText,
        note: '请返回订单核对金额和支付状态。',
      }
    }
    return {
      tone: 'waiting',
      label: x.status,
      amountText: x.dueText,
      note: '暂时无法付款或使用权益，请查看订单详情。',
    }
  })
  const statusText = computed(() => reloading.value ? '正在刷新订单状态…' : rereadStatus.value || scope.message.value)
  const failed = computed(() => !order.value && !reloading.value && !!scope.failed.value)

  function requestPay() {
    tick()
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canPay.value || !payTarget || navigating) return false
    const x = order.value
    const token = Object.freeze({
      kind: 'pay',
      title: '确认支付本单',
      confirmLabel: '微信支付',
      cancelLabel: '暂不支付',
      note: '请核对订单和金额，确认后将打开微信支付。',
      items: Object.freeze([
        Object.freeze({ label: '服务项目', value: x.name }),
        Object.freeze({ label: '订单号', value: x.no }),
        Object.freeze({ label: '应付金额', value: x.dueText, accent: true }),
      ]),
    })
    confirmIntents.set(token, { ctx, target: payTarget, kind: 'pay', owner: payTarget.owner, number: payTarget.number })
    pendingConfirm.value = token
    return true
  }

  function requestCover() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canCover.value || !coverTarget || navigating) return false
    const x = order.value
    const token = Object.freeze({
      kind: 'cover',
      title: '确认权益结清',
      confirmLabel: '确认使用权益',
      cancelLabel: '再核对一下',
      note: '本单使用权益结清，无需微信支付。',
      items: Object.freeze([
        Object.freeze({ label: '服务项目', value: x.name }),
        Object.freeze({ label: '订单号', value: x.no }),
        Object.freeze({ label: '现金应付', value: x.dueText, accent: true }),
      ]),
    })
    confirmIntents.set(token, { ctx, target: coverTarget, kind: 'cover', owner: coverTarget.owner, number: coverTarget.number })
    pendingConfirm.value = token
    return true
  }

  function cancelConfirm() {
    if (busy.value) return
    const token = pendingConfirm.value
    if (token) confirmIntents.delete(token)
    pendingConfirm.value = null
  }

  async function runPostActionReload(outcome) {
    const myReload = ++reloadSeq
    const prevLoadId = loadId
    reloading.value = true
    inPostActionReload = true
    try {
      await safeReloadCall(scope)
    } finally {
      inPostActionReload = false
    }
    if (myReload !== reloadSeq) return
    reloading.value = false

    const freshOk = loadId !== prevLoadId && loadedCtx && loadedCtx === scope.context.value && loadedCtx.current()
    if (freshOk) {
      let unlocked = false
      if (outcome.kind === 'queried' && outcome.unlockCandidate) {
        const cand = outcome.unlockCandidate
        const freshRow = loadedCtx.row
        const freshTarget = loadedCtx.target
        tick()
        const receiptEnd = typeof cand.expires_at === 'string' ? Date.parse(cand.expires_at) : NaN
        const receiptExpired = !Number.isFinite(receiptEnd) || receiptEnd <= Date.now() + clockSkew
        const missingDeadline = freshRow.payment_expires_at === null
        if (payMode.value === 'pay' &&
            !expired.value &&
            !receiptExpired &&
            !missingDeadline &&
            freshTarget.owner === cand.owner &&
            currentAppId() === cand.appId &&
            freshTarget.number === cand.number &&
            freshTarget.version === cand.version &&
            freshRow.amount_due === cand.amount_due) {
          retryUnlock = Object.freeze({
            owner: freshTarget.owner,
            appId: cand.appId,
            number: freshTarget.number,
            version: freshTarget.version,
            amount_due: freshRow.amount_due,
          })
          pendingGuard = null
          uncertain.value = false
          payTarget = buildCashTarget(freshTarget, freshRow)
          unlocked = true
        }
      }

      if (outcome.kind === 'queried') {
        noticeTone.value = payMode.value === 'settled' ? 'success' : 'warning'
        notice.value = payMode.value === 'settled'
          ? '订单已刷新，请核对支付结果。'
          : payMode.value === 'closed'
            ? '交易已关闭。'
            : unlocked
              ? '已核实尚未付款，可重新确认支付。'
              : '付款结果仍待核实，请勿重复支付。'
      } else if (outcome.kind === 'conflict') {
        noticeTone.value = 'warning'
        notice.value = expired.value
          ? '付款时间已到，订单已刷新。'
          : '订单有变动，已刷新。'
      } else {
        retryUnlock = null
        payTarget = null
        uncertain.value = true
        noticeTone.value = 'warning'
        notice.value = '付款结果待核实，请勿重复支付。'
      }

      if (outcome.kind === 'queried' && !unlocked && payMode.value === 'pay') {
        const freshRow = loadedCtx.row
        if (freshRow.payment_started === true ||
            (freshRow.payment_started === undefined && sameScope(pendingGuard, orderScope(loadedCtx.target)))) {
          retryUnlock = null
          payTarget = null
          uncertain.value = true
        }
      } else if (outcome.kind === 'queried' && payMode.value === 'query') {
        uncertain.value = false
      }
    } else if (scope.failed.value) {
      rereadStatus.value = outcome.kind === 'conflict'
        ? '订单有变动，请重新加载'
        : '暂时无法确认付款结果，请重新加载'
    }
  }

  async function confirmAction() {
    // 确认层打开期间可能已到期，发起前重新判断。
    tick()
    const token = pendingConfirm.value
    const intent = token ? confirmIntents.get(token) : null
    if (!intent) return
    const { ctx, target, kind, owner, number } = intent
    if (ctx !== loadedCtx || ctx !== scope.context.value || !ctx.current() ||
        busy.value || uncertain.value || navigating || payMode.value !== kind) {
      return
    }
    if (kind === 'pay' ? target !== payTarget : target !== coverTarget) return
    if (kind === 'pay' && (expired.value || (loadedCtx.row.payment_started === true && !matchesRetryUnlock(target, loadedCtx.row)))) {
      return
    }

    const flightAppId = currentAppId()
    retryUnlock = null
    confirmIntents.delete(token)
    pendingConfirm.value = null
    notice.value = ''
    noticeTone.value = ''
    submitting.value = true
    const op = ++operationId
    const myFlight = { op, kind, owner, appId: flightAppId, number }
    activeFlight = myFlight
    cashierPending.value = true
    flightKind.value = kind

    let result = null
    let caught = null
    try {
      result = await ctx.request(kind === 'pay' ? payAppointment : coverAppointment, target)
    } catch (error) {
      caught = error
    } finally {
      if (activeFlight === myFlight) {
        clearFlight()
      }
      if (op === operationId && ctx.current()) {
        submitting.value = false
      }
    }

    if (op === operationId && ctx.current()) {
      if (caught) {
        if (isDeniedError(caught)) {
          pendingGuard = null
          retryUnlock = null
          ctx.deny()
          return
        }
        if (kind === 'pay') {
          pendingGuard = { owner, appId: flightAppId, number }
          payTarget = null
        }
        uncertain.value = true
        noticeTone.value = 'warning'
        if (caught?.statusCode === 409) {
          notice.value = '订单有变动，未自动重试，请刷新核对'
        } else if (caught?.code === 'confirmation_required') {
          notice.value = '登录已恢复，未自动重发，请刷新核对订单'
        } else if (kind === 'cover') {
          notice.value = '权益结清结果待核实，未自动重试，请刷新订单'
        } else {
          notice.value = '付款结果待核实，未自动重试，请先查询'
        }
        return
      }

      const valid = kind === 'pay'
        ? isRecord(result) && isValidPaymentReceipt(result.payment, target)
        : isValidCoverReceipt(result, target)
      if (!valid) {
        if (kind === 'pay') {
          pendingGuard = { owner, appId: flightAppId, number }
          payTarget = null
        }
        uncertain.value = true
        noticeTone.value = 'warning'
        notice.value = kind === 'cover'
          ? '权益结清结果待核实，请刷新订单'
          : '付款结果待核实，请刷新或查询'
        return
      }
      goToResult(ctx, number)
      return
    }

    if (caught && isDeniedError(caught)) {
      pendingGuard = null
      retryUnlock = null
      settledFlight = null
      if (loadedCtx && loadedCtx === scope.context.value && loadedCtx.current()) {
        loadedCtx.deny()
      }
      return
    }
    if (kind === 'pay') {
      pendingGuard = { owner, appId: flightAppId, number }
    }
    if (loadedCtx && loadedCtx === scope.context.value && loadedCtx.current() &&
        loadedCtx.target.owner === owner && loadedCtx.target.number === number &&
        currentAppId() === flightAppId) {
      goToResult(loadedCtx, number)
    } else if (!loadedCtx && !scope.context.value) {
      settledFlight = { owner, appId: flightAppId, number }
    } else {
      settledFlight = null
    }
  }

  async function queryPayment() {
    const ctx = scope.context.value
    const target = queryTarget
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canQuery.value || !target || navigating) return

    const queryAppId = currentAppId()
    retryUnlock = null
    notice.value = ''
    noticeTone.value = ''
    querying.value = true
    const op = ++operationId
    let outcome = null
    let caught = null
    try {
      const receipt = await ctx.request(queryAppointmentPayment, target)
      if (op !== operationId || !ctx.current() || currentAppId() !== queryAppId) return
      const valid = isValidPaymentReceipt(receipt, target)
      const unlockCandidate = canReceiptUnlockRetry(receipt, target)
        ? {
          owner: target.owner,
          appId: queryAppId,
          number: receipt.number,
          version: receipt.version,
          amount_due: receipt.amount_due,
          expires_at: receipt.expires_at,
        }
        : null
      outcome = { kind: valid ? 'queried' : 'ambiguous', unlockCandidate }
    } catch (error) {
      caught = error
    } finally {
      if (op === operationId && ctx.current()) {
        querying.value = false
      }
    }

    if (op !== operationId || !ctx.current()) return
    if (caught) {
      if (isDeniedError(caught)) {
        pendingGuard = null
        retryUnlock = null
        ctx.deny()
        return
      }
      if (caught?.statusCode === 409) {
        await runPostActionReload({ kind: 'conflict', unlockCandidate: null })
        return
      }
      retryUnlock = null
      payTarget = null
      uncertain.value = true
      noticeTone.value = 'warning'
      notice.value = caught?.code === 'confirmation_required'
        ? '登录状态已刷新，未自动重发查询，请刷新后重试'
        : '暂时无法确认付款结果，请刷新状态或稍后再查'
      return
    }
    if (outcome) {
      await runPostActionReload(outcome)
    }
  }

  function reload() {
    if (busy.value || pendingConfirm.value || navigating) return
    return safeReloadCall(scope)
  }

  function openResult() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canOpenResult.value || navigating) return
    goToResult(ctx, ctx.target.number)
  }

  function openDetail() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canOpenDetail.value || navigating) return
    navigating = true
    navigateToDetail(ctx.target.number, () => {
      if (!ctx.current()) return
      navigating = false
      noticeTone.value = 'warning'
      notice.value = '暂时无法返回订单详情，请重试'
    })
  }

  return {
    order,
    payMode,
    supportsQuery,
    pendingConfirm,
    submitting,
    querying,
    reloading,
    cashierPending,
    uncertain,
    busy,
    busyLabel,
    notice,
    noticeTone,
    pageTitle,
    hero,
    expired,
    countdown,
    canPay,
    canCover,
    canQuery,
    canRefresh,
    canOpenResult,
    canOpenDetail,
    statusText,
    failed,
    requestPay,
    requestCover,
    cancelConfirm,
    confirmAction,
    queryPayment,
    reload,
    openResult,
    openDetail,
  }
}

export function useLiveResult() {
  const order = shallowRef(null)
  const querying = ref(false)
  const reloading = ref(false)
  const notice = ref('')
  const noticeTone = ref('')
  const rereadStatus = ref('')

  let loadedCtx = null
  let queryTarget = null
  let operationId = 0
  let loadId = 0
  let reloadSeq = 0
  let inPostActionReload = false
  let navigating = false

  function reset() {
    operationId += 1
    loadedCtx = null
    queryTarget = null
    order.value = null
    querying.value = false
    notice.value = ''
    noticeTone.value = ''
    rereadStatus.value = ''
    navigating = false
    if (!inPostActionReload) {
      reloadSeq += 1
      reloading.value = false
    }
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    validateOrderContext(ctx)
    loadedCtx = ctx
    queryTarget = positiveInt(ctx.row.amount_due) ? buildCashTarget(ctx.target, ctx.row) : null
    loadId += 1
    order.value = formatOrder(ctx.row)
  }

  const scope = useBuyerOrder(reset, load)

  const hasOrder = computed(() => !!order.value && !!scope.context.value)
  const busy = computed(() => querying.value || reloading.value)
  const outcome = computed(() => {
    const x = order.value
    if (!x) return { tone: 'waiting', heading: '', note: '', canQueryPayment: false }
    if (x.paymentCode === 'paid') {
      if (!x.paidConfirmed) {
        return {
          tone: 'waiting',
          heading: '支付金额待核实',
          note: '请刷新订单核对金额，勿重复支付。',
          canQueryPayment: false,
        }
      }
      const isCancelledOrRefunded = x.statusCode === 'cancelled' || x.showRefundRow
      const refundSuffix = x.showRefundRow
        ? x.refund + (x.hasRefunded ? '（已退 ' + x.refundedText + '）' : '') + '。'
        : ''
      return {
        tone: 'success',
        heading: isCancelledOrRefunded ? '原单已支付' : '支付成功',
        note: '订单' + x.status + '。' + refundSuffix,
        canQueryPayment: false,
      }
    }
    if (x.paymentCode === 'covered') {
      if (!x.coveredConfirmed) {
        return {
          tone: 'waiting',
          heading: '权益状态待核实',
          note: '请刷新订单核对金额，勿重复提交。',
          canQueryPayment: false,
        }
      }
      const isCancelledOrRefunded = x.statusCode === 'cancelled' || x.showRefundRow
      const refundSuffix = x.showRefundRow
        ? x.refund + (x.hasRefunded ? '（已退 ' + x.refundedText + '）' : '') + '。'
        : ''
      return {
        tone: 'success',
        heading: isCancelledOrRefunded ? '原单权益已结清' : '权益已结清',
        note: '非现金支付，订单' + x.status + '。' + refundSuffix,
        canQueryPayment: false,
      }
    }
    if (x.paymentCode === 'closed') {
      return {
        tone: 'closed',
        heading: '交易已关闭',
        note: '本单未付款，无法继续支付。',
        canQueryPayment: false,
      }
    }
    if (x.paymentCode === 'paying') {
      return {
        tone: 'waiting',
        heading: '付款结果核实中',
        note: x.isPositiveAmount ? '请先查询付款结果，勿重复支付。' : '金额待核实，请刷新订单，勿重复支付。',
        canQueryPayment: x.isPositiveAmount,
      }
    }
    if (x.paymentCode === 'review') {
      return {
        tone: 'waiting',
        heading: '款项待核账',
        note: x.isPositiveAmount ? '请先查询付款结果，勿重复支付。' : '请刷新订单核对，勿重复支付。',
        canQueryPayment: x.isPositiveAmount,
      }
    }
    if (x.paymentCode === 'settling') {
      return {
        tone: 'waiting',
        heading: '待权益结清',
        note: '请返回订单详情确认使用权益。',
        canQueryPayment: false,
      }
    }
    return {
      tone: 'waiting',
      heading: x.statusCode === 'pending_payment' ? '尚未支付' : '未支付',
      note: x.statusCode === 'pending_payment' && x.isPositiveAmount
        ? '若微信已扣款，请先查询结果，勿重复支付。'
        : '订单' + x.status + '，请返回订单详情核对。',
      canQueryPayment: x.statusCode === 'pending_payment' && x.isPositiveAmount,
    }
  })
  const canQuery = computed(() => hasOrder.value && !!queryTarget && outcome.value.canQueryPayment && !busy.value)
  const canRefresh = computed(() => hasOrder.value && !busy.value)
  const canOpenDetail = computed(() => hasOrder.value && !busy.value)
  const statusText = computed(() => reloading.value ? '正在刷新订单状态…' : rereadStatus.value || scope.message.value)
  const failed = computed(() => !order.value && !reloading.value && !!scope.failed.value)

  async function runPostActionReload(kind) {
    const myReload = ++reloadSeq
    const prevLoadId = loadId
    reloading.value = true
    inPostActionReload = true
    try {
      await safeReloadCall(scope)
    } finally {
      inPostActionReload = false
    }
    if (myReload !== reloadSeq) return
    reloading.value = false

    const freshOk = loadId !== prevLoadId && loadedCtx && loadedCtx === scope.context.value && loadedCtx.current()
    if (freshOk) {
      if (kind === 'queried') {
        const done = order.value?.paidConfirmed || order.value?.coveredConfirmed
        noticeTone.value = done ? 'success' : 'warning'
        notice.value = done
          ? '订单状态已刷新。'
          : order.value?.paymentCode === 'closed'
            ? '交易已关闭。'
            : '已查询，请核对订单状态。'
      } else if (kind === 'conflict') {
        noticeTone.value = 'warning'
        notice.value = '订单有变动，已刷新。'
      } else {
        noticeTone.value = 'warning'
        notice.value = '付款结果待核实，请勿重复支付。'
      }
    } else if (scope.failed.value) {
      rereadStatus.value = kind === 'conflict'
        ? '订单有变动，请重新加载'
        : '暂时无法确认付款结果，请重新加载'
    }
  }

  async function queryPayment() {
    const ctx = scope.context.value
    const target = queryTarget
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canQuery.value || !target || navigating) return

    notice.value = ''
    noticeTone.value = ''
    querying.value = true
    const op = ++operationId
    let resultKind = null
    let caught = null
    try {
      const receipt = await ctx.request(queryAppointmentPayment, target)
      if (op !== operationId || !ctx.current()) return
      resultKind = isValidPaymentReceipt(receipt, target) ? 'queried' : 'ambiguous'
    } catch (error) {
      caught = error
    } finally {
      if (op === operationId && ctx.current()) {
        querying.value = false
      }
    }

    if (op !== operationId || !ctx.current()) return
    if (caught) {
      if (isDeniedError(caught)) {
        ctx.deny()
        return
      }
      if (caught?.statusCode === 409) {
        await runPostActionReload('conflict')
        return
      }
      noticeTone.value = 'warning'
      notice.value = caught?.code === 'confirmation_required'
        ? '登录状态已刷新，未自动重发查询，请刷新后重试'
        : '暂时无法确认付款结果，请刷新状态或稍后再查'
      return
    }
    if (resultKind) {
      await runPostActionReload(resultKind)
    }
  }

  function reload() {
    if (busy.value || navigating) return
    return safeReloadCall(scope)
  }

  function openDetail() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canOpenDetail.value || navigating) return
    navigating = true
    navigateToDetail(ctx.target.number, () => {
      if (!ctx.current()) return
      navigating = false
      noticeTone.value = 'warning'
      notice.value = '暂时无法返回订单详情，请重试'
    })
  }

  return {
    order,
    outcome,
    querying,
    reloading,
    busy,
    notice,
    noticeTone,
    canQuery,
    canRefresh,
    canOpenDetail,
    statusText,
    failed,
    queryPayment,
    reload,
    openDetail,
  }
}
