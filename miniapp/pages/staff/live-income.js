import { computed, ref, shallowRef } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { useIncomeScope } from './live-scope.js'
import { readIncome, readIncomeEntries } from '@/request/income.js'
import { readWithdrawals, readWithdrawal, readWithdrawalRules, previewWithdrawal, confirmWithdrawal, cancelWithdrawal } from '@/request/withdrawals.js'
import { readIntent, intentSending, submitIntent, releaseIntent, resolveIntent, reconcileIntent } from '@/request/withdrawal-intent.js'
import { localTime, money } from '@/utils/format.js'

const PAGE_SIZE = 20
const ORDER_NUMBER = /^[0-9]{12}$/
const WITHDRAWAL_NUMBER = /^[0-9]{20}$/
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const YUAN_INPUT = /^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/
const ATTEMPT_KEY = /^[a-zA-Z0-9_-]{1,128}$/

const TABS = Object.freeze({
  summary: '我的收入',
  ledger: '收支明细',
  cash: '申请提现',
  records: '提现记录',
})

const INCOME_KEYS = ['balance', 'frozen', 'available', 'pending', 'paused', 'review_count', 'recovery_due', 'can_apply']
const ENTRY_KEYS = ['id', 'kind', 'amount', 'frozen_change', 'balance', 'frozen_balance', 'order_number', 'withdrawal_number', 'created_at']
const WITHDRAWAL_KEYS = [
  'id', 'version', 'number', 'status', 'amount', 'fee', 'net',
  'channel', 'account', 'created_at', 'paid_at', 'withdrawn_at', 'reason',
]
const RULE_KEYS = ['available', 'applied', 'min_cents', 'fee_cents', 'daily_limit', 'channels']
const PREVIEW_KEYS = ['amount', 'fee', 'net', 'channel', 'account', 'available']

const FUND_KINDS = Object.freeze({
  1: Object.freeze({ label: '服务佣金', note: '佣金入账' }),
  2: Object.freeze({ label: '提现冻结', note: '可用转冻结，待审核打款' }),
  3: Object.freeze({ label: '提现解冻', note: '冻结退回可用余额' }),
  4: Object.freeze({ label: '提现打款', note: '从冻结款打款，可用余额不变' }),
  5: Object.freeze({ label: '核准追回', note: '核准追回扣减' }),
  6: Object.freeze({ label: '出发补偿', note: '补偿入账' }),
  7: Object.freeze({ label: '错账冲正', note: '冲正退回' }),
})

const WITHDRAWAL_STATUSES = Object.freeze({
  0: Object.freeze({ label: '待审核', tone: 'pending', note: '申请已提交并冻结全额，等待审核，尚未打款。' }),
  1: Object.freeze({ label: '待打款', tone: 'processing', note: '审核已通过，申请金额仍在冻结中，尚未到账。' }),
  5: Object.freeze({ label: '打款中', tone: 'processing', note: '正在打款中，申请金额仍在冻结，请以实际到账为准，切勿重复申请。' }),
  2: Object.freeze({ label: '已打款', tone: 'paid', note: '已完成打款，冻结金额已扣除。' }),
  3: Object.freeze({ label: '已驳回', tone: 'rejected', note: '申请已驳回，已全额解冻，不收手续费。' }),
  4: Object.freeze({ label: '打款失败', tone: 'failed', note: '打款失败，已全额解冻，不收手续费。' }),
  6: Object.freeze({ label: '已撤回', tone: 'cancelled', note: '申请已撤回，已全额解冻，不收手续费。' }),
})

const CHANNEL_LABELS = Object.freeze({
  wechat: '微信',
  bank: '银行卡',
})

const CHANNEL_ALLOWED_FIELDS = Object.freeze({
  wechat: Object.freeze(['account', 'name']),
  bank: Object.freeze(['account', 'name', 'bank']),
})

const CHANNEL_FIELD_META = Object.freeze({
  wechat: Object.freeze({
    account: Object.freeze({ label: '微信收款账号', placeholder: '请输入本人微信收款账号' }),
    name: Object.freeze({ label: '收款人姓名', placeholder: '请输入本人收款姓名' }),
  }),
  bank: Object.freeze({
    account: Object.freeze({ label: '银行卡号', placeholder: '请输入本人银行卡号' }),
    name: Object.freeze({ label: '持卡人姓名', placeholder: '请输入本人持卡人姓名' }),
    bank: Object.freeze({ label: '开户银行', placeholder: '请输入开户银行名称' }),
  }),
})

const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const safeInt = value => Number.isSafeInteger(value) && !Object.is(value, -0)
const nonNegativeInt = value => safeInt(value) && value >= 0
const positiveInt = value => safeInt(value) && value > 0
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
const isRoleError = error => ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code)
const isAuthError = error => isRoleError(error) || error?.statusCode === 401 || error?.statusCode === 403

function isValidMaskedAccount(value) {
  if (typeof value !== 'string') return false
  if (value === '••••') return true
  if (!value.startsWith('•••• ')) return false
  const tail = value.slice(5)
  if (CONTROL_CHAR.test(tail)) return false
  const chars = Array.from(tail)
  if (chars.length !== 4) return false
  for (let i = 0; i < chars.length; i += 1) {
    const cp = chars[i].codePointAt(0)
    if (cp >= 0xD800 && cp <= 0xDFFF) return false
  }
  return true
}

function maskAccountInput(raw) {
  const chars = Array.from(raw)
  return chars.length > 4 ? '•••• ' + chars.slice(-4).join('') : '••••'
}

function parseIsoMs(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return null
  const ms = Date.parse(value)
  if (!Number.isFinite(ms) || new Date(ms).toISOString() !== value) return null
  return ms
}

export function formatBeijingTime(iso) {
  const ms = parseIsoMs(iso)
  return ms === null ? '' : localTime(ms)
}

export function formatYuan(cents) {
  return nonNegativeInt(cents) ? '¥' + money(cents) : '—'
}

function formatPlainYuan(cents) {
  return nonNegativeInt(cents) ? money(cents) : '—'
}

export function formatSignedYuan(cents) {
  if (!safeInt(cents)) return '—'
  if (cents > 0) return '+¥' + money(cents)
  if (cents < 0) return '-¥' + money(-cents)
  return '¥0'
}

export function parseYuanToCents(raw) {
  if (typeof raw !== 'string' || CONTROL_CHAR.test(raw)) return null
  const text = raw.trim()
  if (!YUAN_INPUT.test(text)) return null
  const [yuan, fraction = ''] = text.split('.')
  const combined = (yuan + fraction.padEnd(2, '0')).replace(/^0+(?=\d)/, '')
  if (combined.length > 16) return null
  const cents = Number(combined)
  if (!Number.isSafeInteger(cents) || cents <= 0 || String(cents) !== combined) return null
  return cents
}

export function centsToInputYuan(cents) {
  if (!positiveInt(cents)) return ''
  const digits = String(cents).padStart(3, '0')
  const yuan = digits.slice(0, -2)
  const fraction = digits.slice(-2)
  return fraction === '00' ? yuan : yuan + '.' + fraction.replace(/0$/, '')
}

function projectSummary(row) {
  if (!isRecord(row)) return null
  for (let i = 0; i < INCOME_KEYS.length; i += 1) {
    if (!hasOwn(row, INCOME_KEYS[i])) return null
  }
  if (!nonNegativeInt(row.balance) || !nonNegativeInt(row.frozen) || !nonNegativeInt(row.available)) return null
  if (!nonNegativeInt(row.pending) || !nonNegativeInt(row.paused) || !nonNegativeInt(row.review_count)) return null
  if (!nonNegativeInt(row.recovery_due) || typeof row.can_apply !== 'boolean') return null
  const expectedAvailable = row.balance > row.recovery_due ? row.balance - row.recovery_due : 0
  if (row.available !== expectedAvailable) return null
  const shortfall = row.recovery_due > row.balance ? row.recovery_due - row.balance : 0
  return Object.freeze({
    balance: row.balance,
    frozen: row.frozen,
    available: row.available,
    pending: row.pending,
    paused: row.paused,
    reviewCount: row.review_count,
    recoveryDue: row.recovery_due,
    shortfall,
    canApply: row.can_apply,
    balanceText: formatYuan(row.balance),
    frozenText: formatPlainYuan(row.frozen),
    frozenYuanText: formatYuan(row.frozen),
    availableText: formatPlainYuan(row.available),
    availableYuanText: formatYuan(row.available),
    pendingText: formatPlainYuan(row.pending),
    pausedText: formatPlainYuan(row.paused),
    recoveryDueText: formatYuan(row.recovery_due),
    shortfallText: formatYuan(shortfall),
  })
}

function projectEntryItem(row) {
  if (!isRecord(row)) return null
  for (let i = 0; i < ENTRY_KEYS.length; i += 1) {
    if (!hasOwn(row, ENTRY_KEYS[i])) return null
  }
  if (!positiveInt(row.id) || !positiveInt(row.kind) || row.kind > 7) return null
  if (!safeInt(row.amount) || !safeInt(row.frozen_change)) return null
  if (!nonNegativeInt(row.balance) || !nonNegativeInt(row.frozen_balance)) return null
  const createdAtText = formatBeijingTime(row.created_at)
  if (!createdAtText) return null

  const { kind, amount, frozen_change: frozenChange } = row
  if (kind === 1 || kind === 6 || kind === 7) {
    if (amount <= 0 || frozenChange !== 0) return null
    if (typeof row.order_number !== 'string' || !ORDER_NUMBER.test(row.order_number) || row.withdrawal_number !== null) return null
  } else if (kind === 5) {
    if (amount >= 0 || frozenChange !== 0) return null
    if (typeof row.order_number !== 'string' || !ORDER_NUMBER.test(row.order_number) || row.withdrawal_number !== null) return null
  } else {
    if (row.order_number !== null || typeof row.withdrawal_number !== 'string' || !WITHDRAWAL_NUMBER.test(row.withdrawal_number)) return null
    if (kind === 2 && (amount >= 0 || frozenChange !== -amount)) return null
    if (kind === 3 && (amount <= 0 || frozenChange !== -amount)) return null
    if (kind === 4 && (amount !== 0 || frozenChange >= 0)) return null
  }

  const meta = FUND_KINDS[kind]
  const isTransfer = kind === 4
  const displayAmount = isTransfer ? formatSignedYuan(frozenChange) : formatSignedYuan(amount)
  const bucketLabel = isTransfer ? '冻结' : frozenChange !== 0 ? '可用' : ''
  const isCredit = !isTransfer && amount > 0
  const referenceLabel = row.order_number !== null ? '关联服务单' : '关联提现单'
  const referenceNumber = row.order_number !== null ? row.order_number : row.withdrawal_number

  const details = [
    Object.freeze(['流水编号', String(row.id)]),
    Object.freeze(['可用变动', formatSignedYuan(amount)]),
  ]
  if (frozenChange !== 0) details.push(Object.freeze(['冻结变动', formatSignedYuan(frozenChange)]))
  details.push(
    Object.freeze(['变动后余额', formatYuan(row.balance)]),
    Object.freeze(['变动后冻结', formatYuan(row.frozen_balance)]),
    Object.freeze([referenceLabel, referenceNumber]),
    Object.freeze(['发生时间', createdAtText])
  )

  return Object.freeze({
    id: row.id,
    kind,
    kindLabel: meta.label,
    note: meta.note,
    amount,
    frozenChange,
    displayAmount,
    bucketLabel,
    isCredit,
    balance: row.balance,
    frozenBalance: row.frozen_balance,
    orderNumber: row.order_number,
    withdrawalNumber: row.withdrawal_number,
    referenceNumber,
    createdAtText,
    details: Object.freeze(details),
  })
}

function projectPage(data, cursor, projectItem) {
  if (!isRecord(data) || !Array.isArray(data.items) || data.items.length > PAGE_SIZE) return null
  let previous = cursor
  const items = []
  for (let i = 0; i < data.items.length; i += 1) {
    const raw = data.items[i]
    if (!isRecord(raw) || !positiveInt(raw.id) || (previous !== null && raw.id >= previous)) return null
    previous = raw.id
    const projected = projectItem(raw)
    if (!projected) return null
    items.push(projected)
  }
  if (data.next_before_id !== null && (items.length !== PAGE_SIZE || data.next_before_id !== previous)) return null
  return { items: Object.freeze(items), nextBeforeId: data.next_before_id }
}

function projectWithdrawalItem(row, expectedNumber = null) {
  if (!isRecord(row)) return null
  for (let i = 0; i < WITHDRAWAL_KEYS.length; i += 1) {
    if (!hasOwn(row, WITHDRAWAL_KEYS[i])) return null
  }
  if (!positiveInt(row.id) || !nonNegativeInt(row.version)) return null
  if (typeof row.number !== 'string' || !WITHDRAWAL_NUMBER.test(row.number)) return null
  if (expectedNumber !== null && row.number !== expectedNumber) return null
  if (!nonNegativeInt(row.status) || row.status > 6) return null
  if (!positiveInt(row.amount) || !nonNegativeInt(row.fee) || row.fee >= row.amount) return null

  const { status } = row
  if (status === 3 || status === 4 || status === 6) {
    if (row.fee !== 0 || row.net !== null) return null
  } else if (!positiveInt(row.net) || row.net !== row.amount - row.fee) {
    return null
  }

  if (row.channel !== 'wechat' && row.channel !== 'bank') return null
  if (!isValidMaskedAccount(row.account)) return null
  const createdAtText = formatBeijingTime(row.created_at)
  if (!createdAtText) return null

  let paidAtText = ''
  if (status === 2) {
    paidAtText = formatBeijingTime(row.paid_at)
    if (!paidAtText) return null
  } else if (row.paid_at !== null) {
    return null
  }

  let withdrawnAtText = ''
  if (status === 6) {
    withdrawnAtText = formatBeijingTime(row.withdrawn_at)
    if (!withdrawnAtText) return null
  } else if (row.withdrawn_at !== null) {
    return null
  }

  if (status === 3 || status === 4) {
    if (!nonEmptyText(row.reason)) return null
  } else if (row.reason !== null) {
    return null
  }

  const statusMeta = WITHDRAWAL_STATUSES[status]
  return Object.freeze({
    id: row.id,
    version: row.version,
    number: row.number,
    status,
    statusLabel: statusMeta.label,
    statusTone: statusMeta.tone,
    progressNote: statusMeta.note,
    canCancel: status === 0,
    amount: row.amount,
    fee: row.fee,
    net: row.net,
    amountText: formatYuan(row.amount),
    feeText: formatYuan(row.fee),
    netText: row.net === null ? '' : formatYuan(row.net),
    netLabel: status === 2 ? '实际打款' : '预计到账',
    channel: row.channel,
    channelLabel: CHANNEL_LABELS[row.channel],
    account: row.account,
    createdAtText,
    paidAtText,
    withdrawnAtText,
    reason: row.reason,
  })
}

function projectRulesData(row) {
  if (!isRecord(row)) return null
  for (let i = 0; i < RULE_KEYS.length; i += 1) {
    if (!hasOwn(row, RULE_KEYS[i])) return null
  }
  if (!nonNegativeInt(row.available) || !nonNegativeInt(row.applied) || !nonNegativeInt(row.min_cents) ||
      !nonNegativeInt(row.fee_cents) || !nonNegativeInt(row.daily_limit) || !isRecord(row.channels)) {
    return null
  }
  const channels = {}
  const channelOptions = []
  for (const [channel, required] of Object.entries(row.channels)) {
    const allowed = hasOwn(CHANNEL_ALLOWED_FIELDS, channel) ? CHANNEL_ALLOWED_FIELDS[channel] : null
    if (!allowed || !Array.isArray(required) || !required.includes('account')) return null
    if (new Set(required).size !== required.length) return null
    const fields = []
    for (let i = 0; i < required.length; i += 1) {
      const name = required[i]
      if (typeof name !== 'string' || !allowed.includes(name)) return null
      fields.push(name)
    }
    channels[channel] = Object.freeze(fields)
    channelOptions.push(Object.freeze({
      key: channel,
      label: CHANNEL_LABELS[channel],
      fields: channels[channel],
    }))
  }
  return Object.freeze({
    available: row.available,
    applied: row.applied,
    minCents: row.min_cents,
    feeCents: row.fee_cents,
    dailyLimit: row.daily_limit,
    remainingToday: row.daily_limit > row.applied ? row.daily_limit - row.applied : 0,
    availableText: formatYuan(row.available),
    minText: formatYuan(row.min_cents),
    feeText: formatYuan(row.fee_cents),
    channels: Object.freeze(channels),
    channelOptions: Object.freeze(channelOptions),
  })
}

function projectPreviewDisplay(row, expectedAmount, expectedChannel, expectedMasked) {
  if (!isRecord(row)) return null
  for (let i = 0; i < PREVIEW_KEYS.length; i += 1) {
    if (!hasOwn(row, PREVIEW_KEYS[i])) return null
  }
  if (row.amount !== expectedAmount || row.channel !== expectedChannel) return null
  if (!nonNegativeInt(row.fee) || !positiveInt(row.net) || row.amount - row.fee !== row.net) return null
  if (!nonNegativeInt(row.available) || row.amount > row.available) return null
  if (!isValidMaskedAccount(row.account) || row.account !== expectedMasked) return null
  return Object.freeze({
    amount: row.amount,
    fee: row.fee,
    net: row.net,
    available: row.available,
    amountText: formatYuan(row.amount),
    feeText: formatYuan(row.fee),
    netText: formatYuan(row.net),
    availableText: formatYuan(row.available),
    channel: row.channel,
    channelLabel: CHANNEL_LABELS[row.channel],
    account: row.account,
  })
}

function mergeWithdrawalRow(list, fresh) {
  const next = list.filter(item => item.number !== fresh.number && item.id !== fresh.id)
  next.push(fresh)
  next.sort((a, b) => b.id - a.id)
  return Object.freeze(next)
}

function submissionNotice(row) {
  if (row.status === 0) {
    return { tone: 'info', text: '提现申请已提交并冻结全额，等待审核，尚未打款。待审核状态下可撤回。' }
  }
  if (row.status === 1) {
    return { tone: 'info', text: '提现申请已审核待打款，款项仍在冻结中，尚未到账。' }
  }
  if (row.status === 5) {
    return { tone: 'info', text: '提现正在打款中，款项仍在冻结中，请以实际到账为准。' }
  }
  if (row.status === 2) {
    return { tone: 'success', text: '提现已完成打款，冻结金额已扣除。' }
  }
  return null
}

function isSameWithdrawalReceipt(row, meta) {
  return row.amount === meta.amount &&
    row.channel === meta.channel &&
    row.account === meta.account &&
    (row.net === null || row.fee === meta.fee)
}

export function useLiveIncome() {
  const tab = ref('summary')
  const summary = shallowRef(null)
  const entries = shallowRef([])
  const entriesLoaded = ref(false)
  const entriesNextBeforeId = ref(null)
  const entriesLoading = ref(false)
  const entriesLoadingMore = ref(false)
  const entriesError = ref('')
  const expandedEntryId = ref(0)

  const withdrawals = shallowRef([])
  const withdrawalsLoaded = ref(false)
  const withdrawalsNextBeforeId = ref(null)
  const withdrawalsLoading = ref(false)
  const withdrawalsLoadingMore = ref(false)
  const withdrawalsError = ref('')
  const expandedWithdrawal = ref('')
  const highlightedWithdrawal = ref('')
  const inspectingWithdrawal = ref(false)
  const inspectError = ref('')

  const rules = shallowRef(null)
  const rulesLoading = ref(false)
  const rulesError = ref('')

  const amountInput = ref('')
  const selectedChannel = ref('')
  const channelInputs = ref({})
  const agreed = ref(false)
  const formError = ref('')

  const previewDisplay = shallowRef(null)
  const pendingCancel = shallowRef(null)

  const previewing = ref(false)
  const submitting = ref(false)
  const preparingCancel = ref(false)
  const cancelling = ref(false)
  const verifying = ref(false)

  const needsReview = ref(false)
  const reviewVerifiedRead = ref(false)
  const reviewMessage = ref('')
  const notice = ref('')
  const noticeTone = ref('')

  // Non-reactive state keeps WeakMap-bound previews and cancellation targets outside Vue reactivity.
  let scopeEpoch = 0
  let actionOp = 0
  let entriesOp = 0
  let withdrawalsOp = 0
  let inspectOp = 0
  let rulesOp = 0
  let attemptSeq = 0
  let loadedCtx = null
  let activePreview = null
  let activeAttempt = null
  let cancelTarget = null
  let uncertainNumber = ''

  function createAttemptKey() {
    attemptSeq += 1
    let suffix
    if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
      suffix = crypto.randomUUID()
    } else {
      suffix = Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 12)
    }
    const key = 'wd_' + attemptSeq + '_' + suffix
    return ATTEMPT_KEY.test(key) ? key : 'wd_' + attemptSeq + '_' + Date.now().toString(36)
  }

  function clearDrafts() {
    activePreview = null
    activeAttempt = null
    cancelTarget = null
    previewDisplay.value = null
    pendingCancel.value = null
    amountInput.value = ''
    channelInputs.value = {}
    agreed.value = false
    formError.value = ''
  }

  function reset() {
    scopeEpoch += 1
    actionOp += 1
    entriesOp += 1
    withdrawalsOp += 1
    inspectOp += 1
    rulesOp += 1
    loadedCtx = null
    activePreview = null
    activeAttempt = null
    cancelTarget = null
    uncertainNumber = ''

    summary.value = null
    entries.value = []
    entriesLoaded.value = false
    entriesNextBeforeId.value = null
    entriesLoading.value = false
    entriesLoadingMore.value = false
    entriesError.value = ''
    expandedEntryId.value = 0

    withdrawals.value = []
    withdrawalsLoaded.value = false
    withdrawalsNextBeforeId.value = null
    withdrawalsLoading.value = false
    withdrawalsLoadingMore.value = false
    withdrawalsError.value = ''
    expandedWithdrawal.value = ''
    highlightedWithdrawal.value = ''
    inspectingWithdrawal.value = false
    inspectError.value = ''

    rules.value = null
    rulesLoading.value = false
    rulesError.value = ''

    amountInput.value = ''
    selectedChannel.value = ''
    channelInputs.value = {}
    agreed.value = false
    formError.value = ''

    previewDisplay.value = null
    pendingCancel.value = null

    previewing.value = false
    submitting.value = false
    preparingCancel.value = false
    cancelling.value = false
    verifying.value = false

    needsReview.value = false
    reviewVerifiedRead.value = false
    reviewMessage.value = ''
    notice.value = ''
    noticeTone.value = ''
  }

  function applyLoadedRules(nextRules) {
    rules.value = nextRules
    const enabled = nextRules.channelOptions.map(item => item.key)
    if (!enabled.includes(selectedChannel.value)) {
      selectedChannel.value = enabled[0] || ''
      channelInputs.value = {}
      agreed.value = false
    } else if (selectedChannel.value) {
      const allowed = nextRules.channels[selectedChannel.value]
      const kept = {}
      for (const name of allowed) {
        if (hasOwn(channelInputs.value, name)) kept[name] = channelInputs.value[name]
      }
      channelInputs.value = kept
    }
  }

  // 上次提交尚未核对时，只能先看记录，不能直接发起新申请。
  function holdForReview(intent) {
    clearDrafts()
    rules.value = null
    tab.value = 'records'
    uncertainNumber = intent.number
    needsReview.value = true
    reviewVerifiedRead.value = false
    reviewMessage.value = '上次提现提交结果尚未核对，请点击「重新核对」查看最新记录后再继续。'
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    const epoch = scopeEpoch
    const isCurrent = () => epoch === scopeEpoch && ctx.current()
    if (readIntent(ctx.owner)?.open) tab.value = 'records'

    const rawSummary = await ctx.request(() => readIncome())
    if (!isCurrent()) return
    const nextSummary = projectSummary(rawSummary)
    if (!nextSummary) throw new Error('income_unverified')

    let nextEntriesPage = null
    let nextWithdrawalsPage = null
    let nextRules = null

    if (tab.value === 'ledger') {
      const rawEntries = await ctx.request(() => readIncomeEntries())
      if (!isCurrent()) return
      nextEntriesPage = projectPage(rawEntries, null, projectEntryItem)
      if (!nextEntriesPage) throw new Error('entries_unverified')
    } else if (tab.value === 'records') {
      const rawWithdrawals = await ctx.request(() => readWithdrawals())
      if (!isCurrent()) return
      nextWithdrawalsPage = projectPage(rawWithdrawals, null, row => projectWithdrawalItem(row, null))
      if (!nextWithdrawalsPage) throw new Error('withdrawals_unverified')
    } else if (tab.value === 'cash') {
      const rawRules = await ctx.request(() => readWithdrawalRules())
      if (!isCurrent()) return
      nextRules = projectRulesData(rawRules)
      if (!nextRules) throw new Error('rules_unverified')
    }

    if (!isCurrent()) return
    loadedCtx = ctx
    summary.value = nextSummary
    if (nextEntriesPage) {
      entries.value = nextEntriesPage.items
      entriesNextBeforeId.value = nextEntriesPage.nextBeforeId
      entriesLoaded.value = true
      entriesError.value = ''
    }
    if (nextWithdrawalsPage) {
      withdrawals.value = nextWithdrawalsPage.items
      withdrawalsNextBeforeId.value = nextWithdrawalsPage.nextBeforeId
      withdrawalsLoaded.value = true
      withdrawalsError.value = ''
    }
    if (nextRules) {
      applyLoadedRules(nextRules)
      rulesError.value = ''
    }
    // 读取期间原请求可能已被明确拒绝，以当前记录为准。
    const held = readIntent(ctx.owner)
    if (held?.open) holdForReview(held)
  }

  const { ready, loading, error, reload: scopeReload, current } = useIncomeScope(reset, load)

  onLoad((query) => {
    const requested = query && typeof query === 'object' ? query.tab : ''
    tab.value = typeof requested === 'string' && hasOwn(TABS, requested) ? requested : 'summary'
  })

  function activeContext() {
    const ctx = current()
    return ctx && ctx === loadedCtx && ctx.current() ? ctx : null
  }

  const pageTitle = computed(() => TABS[tab.value] || TABS.summary)

  const effectiveAvailable = computed(() => {
    if (!summary.value) return 0
    if (rules.value) return Math.min(summary.value.available, rules.value.available)
    return summary.value.available
  })

  const effectiveAvailableText = computed(() => formatYuan(effectiveAvailable.value))

  const activeChannelFields = computed(() => {
    const channel = selectedChannel.value
    const currentRules = rules.value
    if (!currentRules || !channel || !hasOwn(currentRules.channels, channel)) return []
    const fieldMeta = CHANNEL_FIELD_META[channel]
    return currentRules.channels[channel].map(name => ({
      name,
      label: fieldMeta[name].label,
      placeholder: fieldMeta[name].placeholder,
    }))
  })

  const estimatedQuote = computed(() => {
    const currentRules = rules.value
    if (!currentRules) return null
    const cents = parseYuanToCents(amountInput.value)
    if (cents === null) return null
    const fee = currentRules.feeCents
    const net = cents > fee ? cents - fee : null
    return {
      amount: cents,
      fee,
      net,
      amountText: formatYuan(cents),
      feeText: formatYuan(fee),
      netText: net === null ? '—' : formatYuan(net),
    }
  })

  const operating = computed(() =>
    previewing.value || submitting.value || preparingCancel.value || cancelling.value || verifying.value
  )
  const hasPanel = computed(() => !!previewDisplay.value || !!pendingCancel.value)
  const busy = computed(() => operating.value || hasPanel.value)

  const canStartPreview = computed(() =>
    !!summary.value &&
    summary.value.canApply &&
    !!rules.value &&
    rules.value.channelOptions.length > 0 &&
    rules.value.dailyLimit > 0 &&
    rules.value.applied < rules.value.dailyLimit &&
    effectiveAvailable.value > 0 &&
    !needsReview.value &&
    !busy.value
  )

  async function refreshSummary() {
    const ctx = activeContext()
    if (!ctx || operating.value) return false
    const epoch = scopeEpoch
    try {
      const raw = await ctx.request(() => readIncome())
      if (epoch !== scopeEpoch || !ctx.current()) return false
      const next = projectSummary(raw)
      if (!next) {
        notice.value = '收入汇总状态异常，请稍后刷新核对'
        noticeTone.value = 'warning'
        return false
      }
      summary.value = next
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      notice.value = '暂时无法刷新收入汇总，请稍后重试'
      noticeTone.value = 'warning'
      return false
    }
  }

  async function refreshEntries() {
    const ctx = activeContext()
    if (!ctx || entriesLoading.value || entriesLoadingMore.value) return false
    const epoch = scopeEpoch
    const op = ++entriesOp
    entriesLoading.value = true
    entriesError.value = ''
    try {
      const raw = await ctx.request(() => readIncomeEntries())
      if (epoch !== scopeEpoch || op !== entriesOp || !ctx.current()) return false
      const page = projectPage(raw, null, projectEntryItem)
      if (!page) {
        entriesError.value = '收支明细返回异常，请重新加载'
        return false
      }
      entries.value = page.items
      entriesNextBeforeId.value = page.nextBeforeId
      entriesLoaded.value = true
      expandedEntryId.value = 0
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== entriesOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      entriesError.value = '暂时无法读取收支明细，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === entriesOp) entriesLoading.value = false
    }
  }

  async function loadMoreEntries() {
    const ctx = activeContext()
    const cursor = entriesNextBeforeId.value
    if (!ctx || !entriesLoaded.value || !positiveInt(cursor) || entriesLoading.value || entriesLoadingMore.value) return false
    const epoch = scopeEpoch
    const op = ++entriesOp
    entriesLoadingMore.value = true
    entriesError.value = ''
    try {
      const raw = await ctx.request(() => readIncomeEntries(cursor))
      if (epoch !== scopeEpoch || op !== entriesOp || !ctx.current()) return false
      const page = projectPage(raw, cursor, projectEntryItem)
      if (!page) {
        entriesError.value = '更多收支明细返回异常，请刷新列表核对'
        return false
      }
      const existing = entries.value
      const lastId = existing.length ? existing[existing.length - 1].id : null
      if (page.items.length && lastId !== null && page.items[0].id >= lastId) {
        entriesError.value = '收支明细列表已变化，请刷新后重试'
        return false
      }
      entries.value = Object.freeze(existing.concat(page.items))
      entriesNextBeforeId.value = page.nextBeforeId
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== entriesOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      entriesError.value = '暂时无法加载更多明细，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === entriesOp) entriesLoadingMore.value = false
    }
  }

  function toggleEntry(id) {
    if (!activeContext() || !positiveInt(id)) return
    expandedEntryId.value = expandedEntryId.value === id ? 0 : id
  }

  async function refreshWithdrawals() {
    const ctx = activeContext()
    if (!ctx || withdrawalsLoading.value || withdrawalsLoadingMore.value) return false
    const epoch = scopeEpoch
    const op = ++withdrawalsOp
    withdrawalsLoading.value = true
    withdrawalsError.value = ''
    try {
      const raw = await ctx.request(() => readWithdrawals())
      if (epoch !== scopeEpoch || op !== withdrawalsOp || !ctx.current()) return false
      const page = projectPage(raw, null, row => projectWithdrawalItem(row, null))
      if (!page) {
        withdrawalsError.value = '提现记录返回异常，请重新加载'
        return false
      }
      withdrawals.value = page.items
      withdrawalsNextBeforeId.value = page.nextBeforeId
      withdrawalsLoaded.value = true
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== withdrawalsOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      withdrawalsError.value = '暂时无法读取提现记录，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === withdrawalsOp) withdrawalsLoading.value = false
    }
  }

  async function loadMoreWithdrawals() {
    const ctx = activeContext()
    const cursor = withdrawalsNextBeforeId.value
    if (!ctx || !withdrawalsLoaded.value || !positiveInt(cursor) || withdrawalsLoading.value || withdrawalsLoadingMore.value) return false
    const epoch = scopeEpoch
    const op = ++withdrawalsOp
    withdrawalsLoadingMore.value = true
    withdrawalsError.value = ''
    try {
      const raw = await ctx.request(() => readWithdrawals(cursor))
      if (epoch !== scopeEpoch || op !== withdrawalsOp || !ctx.current()) return false
      const page = projectPage(raw, cursor, row => projectWithdrawalItem(row, null))
      if (!page) {
        withdrawalsError.value = '更多提现记录返回异常，请刷新列表核对'
        return false
      }
      const existing = withdrawals.value
      const lastId = existing.length ? existing[existing.length - 1].id : null
      if (page.items.length && lastId !== null && page.items[0].id >= lastId) {
        withdrawalsError.value = '提现记录已变化，请刷新后重试'
        return false
      }
      withdrawals.value = Object.freeze(existing.concat(page.items))
      withdrawalsNextBeforeId.value = page.nextBeforeId
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== withdrawalsOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      withdrawalsError.value = '暂时无法加载更多提现记录，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === withdrawalsOp) withdrawalsLoadingMore.value = false
    }
  }

  async function inspectWithdrawal(number) {
    const ctx = activeContext()
    if (!ctx || typeof number !== 'string' || !WITHDRAWAL_NUMBER.test(number) || inspectingWithdrawal.value) return false
    const epoch = scopeEpoch
    const op = ++inspectOp
    inspectingWithdrawal.value = true
    inspectError.value = ''
    try {
      const raw = await ctx.request(() => readWithdrawal(number))
      if (epoch !== scopeEpoch || op !== inspectOp || !ctx.current()) return false
      const fresh = projectWithdrawalItem(raw, number)
      if (!fresh) {
        inspectError.value = '该笔提现详情异常，请稍后刷新核对'
        return false
      }
      withdrawals.value = mergeWithdrawalRow(withdrawals.value, fresh)
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== inspectOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      inspectError.value = '暂时无法获取最新详情，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === inspectOp) inspectingWithdrawal.value = false
    }
  }

  function toggleWithdrawal(number) {
    if (!activeContext() || typeof number !== 'string' || !WITHDRAWAL_NUMBER.test(number)) return
    if (expandedWithdrawal.value === number) {
      expandedWithdrawal.value = ''
      inspectError.value = ''
      return
    }
    if (inspectingWithdrawal.value) return
    expandedWithdrawal.value = number
    inspectError.value = ''
    return inspectWithdrawal(number)
  }

  async function refreshRules() {
    const ctx = activeContext()
    if (!ctx || rulesLoading.value || operating.value) return false
    const epoch = scopeEpoch
    const op = ++rulesOp
    rulesLoading.value = true
    rulesError.value = ''
    try {
      const rawSummary = await ctx.request(() => readIncome())
      if (epoch !== scopeEpoch || op !== rulesOp || !ctx.current()) return false
      const nextSummary = projectSummary(rawSummary)
      if (!nextSummary) {
        rulesError.value = '收入汇总状态异常，请重新加载'
        return false
      }
      const rawRules = await ctx.request(() => readWithdrawalRules())
      if (epoch !== scopeEpoch || op !== rulesOp || !ctx.current()) return false
      const nextRules = projectRulesData(rawRules)
      if (!nextRules) {
        rulesError.value = '提现规则返回异常，请重新加载'
        return false
      }
      summary.value = nextSummary
      applyLoadedRules(nextRules)
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== rulesOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      rulesError.value = '暂时无法获取提现规则，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === rulesOp) rulesLoading.value = false
    }
  }

  function switchTab(nextTab) {
    if (!activeContext() || busy.value || typeof nextTab !== 'string' || !hasOwn(TABS, nextTab)) return
    if (tab.value === nextTab) return
    if (tab.value === 'cash') clearDrafts()
    tab.value = nextTab
    inspectError.value = ''
    if (!needsReview.value) {
      notice.value = ''
      noticeTone.value = ''
    }
    if (nextTab === 'summary') return refreshSummary()
    if (nextTab === 'ledger') {
      if (!entriesLoaded.value) return refreshEntries()
      return
    }
    if (nextTab === 'records') return refreshWithdrawals()
    if (nextTab === 'cash') return refreshRules()
  }

  function setAmount(value) {
    if (!activeContext() || busy.value || needsReview.value) return
    amountInput.value = typeof value === 'string' ? value : ''
    formError.value = ''
  }

  function fillAllAvailable() {
    if (!activeContext() || busy.value || needsReview.value || !summary.value || !summary.value.canApply) return
    const free = effectiveAvailable.value
    if (free <= 0) {
      formError.value = '当前暂无可提现余额'
      return
    }
    amountInput.value = centsToInputYuan(free)
    formError.value = ''
  }

  function setChannel(channel) {
    if (!activeContext() || busy.value || needsReview.value || !rules.value) return
    if (typeof channel !== 'string' || !hasOwn(rules.value.channels, channel)) return
    if (selectedChannel.value === channel) return
    selectedChannel.value = channel
    channelInputs.value = {}
    agreed.value = false
    formError.value = ''
  }

  function setChannelField(name, value) {
    if (!activeContext() || busy.value || needsReview.value || !rules.value) return
    const channel = selectedChannel.value
    if (!channel || !hasOwn(rules.value.channels, channel)) return
    if (!rules.value.channels[channel].includes(name)) return
    const next = { ...channelInputs.value, [name]: typeof value === 'string' ? value : '' }
    channelInputs.value = next
    formError.value = ''
  }

  function toggleAgreed() {
    if (!activeContext() || busy.value || needsReview.value) return
    agreed.value = !agreed.value
    formError.value = ''
  }

  async function requestPreview() {
    const ctx = activeContext()
    if (!ctx || busy.value || needsReview.value) return false
    const currentSummary = summary.value
    const currentRules = rules.value
    if (!currentSummary || !currentRules) {
      formError.value = '请先获取最新提现规则后再试'
      return false
    }
    if (!currentSummary.canApply) {
      formError.value = '当前暂不可申请提现，请先核对可用余额与待追回金额'
      return false
    }
    if (currentRules.dailyLimit <= 0 || currentRules.applied >= currentRules.dailyLimit) {
      formError.value = '今日提现申请次数已达上限'
      return false
    }
    const held = readIntent(ctx.owner)
    if (held?.open) {
      holdForReview(held)
      return false
    }
    const channel = selectedChannel.value
    if (!channel || !hasOwn(currentRules.channels, channel)) {
      formError.value = '暂无开放的收款方式'
      return false
    }
    const cents = parseYuanToCents(amountInput.value)
    if (cents === null) {
      formError.value = '请输入有效的提现金额（最多两位小数）'
      return false
    }
    const available = Math.min(currentSummary.available, currentRules.available)
    if (cents > available) {
      formError.value = '提现金额不能超过可提现余额（待结算与冻结金额不可提现）'
      return false
    }
    if (cents < currentRules.minCents) {
      formError.value = '提现金额低于最低限额 ' + currentRules.minText
      return false
    }
    if (cents <= currentRules.feeCents) {
      formError.value = '提现金额需大于手续费 ' + currentRules.feeText
      return false
    }

    const requiredFields = currentRules.channels[channel]
    const accountPayload = {}
    const meta = CHANNEL_FIELD_META[channel]
    for (let i = 0; i < requiredFields.length; i += 1) {
      const name = requiredFields[i]
      const rawValue = hasOwn(channelInputs.value, name) ? channelInputs.value[name] : ''
      const trimmed = typeof rawValue === 'string' ? rawValue.trim() : ''
      if (!trimmed) {
        formError.value = '请填写' + meta[name].label
        return false
      }
      if (trimmed.length > 1024 || CONTROL_CHAR.test(trimmed)) {
        formError.value = meta[name].label + '格式无效，请重新填写'
        return false
      }
      accountPayload[name] = trimmed
    }
    if (!agreed.value) {
      formError.value = '请确认收款账户为本人所有'
      return false
    }

    const expectedMasked = maskAccountInput(accountPayload.account)
    // 未确认对应单号的同额同渠道申请沿用原键，由服务端去重。
    const reused = !!held && held.amount === cents && held.channel === channel
    const key = reused ? held.key : createAttemptKey()
    const attempt = Object.freeze({ key, amount: cents, channel, reused, seen: reused ? held.seen : [] })
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    activeAttempt = null
    activePreview = null
    previewDisplay.value = null
    previewing.value = true
    const epoch = scopeEpoch
    const op = ++actionOp

    try {
      const rawPreview = await ctx.request(() => previewWithdrawal({
        owner: ctx.owner,
        key,
        amount: cents,
        channel,
        account: accountPayload,
      }))
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      const display = projectPreviewDisplay(rawPreview, cents, channel, expectedMasked)
      if (!display) {
        formError.value = '提现核算结果异常，未冻结资金，请刷新规则后重试'
        return false
      }
      activePreview = rawPreview
      activeAttempt = attempt
      previewDisplay.value = display
      // Discard raw sensitive inputs immediately once the masked preview is ready.
      channelInputs.value = {}
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      if (reused && [400, 409, 422].includes(err?.statusCode)) {
        releaseIntent(ctx.owner, key)
        await enterUncertainty(ctx, epoch, op, '原提现申请可能已生成，请核对最新记录后再重新申请。')
        return false
      }
      if (err?.code === 'confirmation_required' || err?.statusCode === 409) {
        channelInputs.value = {}
        agreed.value = false
        formError.value = '提现信息或登录状态已更新，未冻结资金，请重新填写并核对'
        refreshRules()
        return false
      }
      if (err?.statusCode === 400 || err?.statusCode === 422) {
        formError.value = '提现信息未通过校验，请检查金额与收款资料后重试'
        return false
      }
      formError.value = '暂时无法核对提现信息，未冻结资金，请稍后重试'
      return false
    } finally {
      if (epoch === scopeEpoch && op === actionOp) previewing.value = false
    }
  }

  function cancelPreview() {
    if (operating.value) return false
    activeAttempt = null
    activePreview = null
    previewDisplay.value = null
    agreed.value = false
    return true
  }

  async function performVerificationRead(ctx, epoch, op) {
    // 原请求未结束时，列表里没有记录不代表没有生成。
    if (intentSending(ctx.owner)) {
      reviewVerifiedRead.value = false
      reviewMessage.value = '原提现请求仍在处理，请稍后点击「重新核对」。'
      return false
    }
    const held = readIntent(ctx.owner)
    if (!uncertainNumber && held?.open) uncertainNumber = held.number
    verifying.value = true
    try {
      const rawSummary = await ctx.request(() => readIncome())
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      const nextSummary = projectSummary(rawSummary)
      if (!nextSummary) throw new Error('summary_invalid')

      const rawWithdrawals = await ctx.request(() => readWithdrawals())
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      const nextPage = projectPage(rawWithdrawals, null, row => projectWithdrawalItem(row, null))
      if (!nextPage) throw new Error('withdrawals_invalid')

      let mergedItems = nextPage.items
      if (uncertainNumber) {
        const rawDetail = await ctx.request(() => readWithdrawal(uncertainNumber))
        if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
        const freshDetail = projectWithdrawalItem(rawDetail, uncertainNumber)
        if (!freshDetail) throw new Error('detail_invalid')
        mergedItems = mergeWithdrawalRow(mergedItems, freshDetail)
      }

      summary.value = nextSummary
      withdrawals.value = mergedItems
      withdrawalsNextBeforeId.value = nextPage.nextBeforeId
      withdrawalsLoaded.value = true
      withdrawalsError.value = ''
      rules.value = null
      tab.value = 'records'
      if (uncertainNumber) {
        highlightedWithdrawal.value = uncertainNumber
        expandedWithdrawal.value = uncertainNumber
      }
      reviewVerifiedRead.value = true
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      reviewVerifiedRead.value = false
      reviewMessage.value = '暂时无法核对最新提现记录，请勿重复申请，点击「重新核对」确认后再继续。'
      return false
    } finally {
      if (epoch === scopeEpoch && op === actionOp) verifying.value = false
    }
  }

  async function enterUncertainty(ctx, epoch, op, message, targetNumber = '') {
    clearDrafts()
    notice.value = ''
    noticeTone.value = ''
    rules.value = null
    uncertainNumber = typeof targetNumber === 'string' && WITHDRAWAL_NUMBER.test(targetNumber) ? targetNumber : ''
    needsReview.value = true
    reviewVerifiedRead.value = false
    reviewMessage.value = message
    tab.value = 'records'
    return performVerificationRead(ctx, epoch, op)
  }

  async function confirmWithdrawalAction() {
    const ctx = activeContext()
    if (!ctx || operating.value || needsReview.value) return false
    const previewObj = activePreview
    const attempt = activeAttempt
    const meta = previewDisplay.value
    if (!previewObj || !attempt || !meta) {
      activePreview = null
      previewDisplay.value = null
      return false
    }
    const held = readIntent(ctx.owner)
    if (held?.open) {
      holdForReview(held)
      return false
    }

    // Consume the original preview instance synchronously before sending so it can never be reused.
    activeAttempt = null
    activePreview = null
    previewDisplay.value = null
    channelInputs.value = {}
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    submitting.value = true
    const epoch = scopeEpoch
    const op = ++actionOp
    let uncertainty = null
    let rejected = ''

    try {
      const rawReceipt = await ctx.request(() =>
        submitIntent(ctx.owner, attempt, () => confirmWithdrawal(previewObj)))
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      const receipt = projectWithdrawalItem(rawReceipt, null)
      if (!receipt || !isSameWithdrawalReceipt(receipt, meta)) {
        uncertainty = {
          message: '提现提交结果未获确认，未自动重试。请先核对最新提现记录后再继续。',
          number: '',
          shouldRead: true,
        }
      } else {
        let fresh = null
        try {
          const rawDetail = await ctx.request(() => readWithdrawal(receipt.number))
          if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
          fresh = projectWithdrawalItem(rawDetail, receipt.number)
        } catch (readErr) {
          if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
          if (isAuthError(readErr)) {
            scopeReload()
            return false
          }
          fresh = null
        }

        if (!fresh || !isSameWithdrawalReceipt(fresh, meta)) {
          uncertainty = {
            message: fresh
              ? '提现回执与最新记录不一致，请点击「重新核对」确认后再继续。'
              : '提现申请已发送，但暂时无法核对最新状态。请勿重复提交，点击「重新核对」确认后再继续。',
            number: receipt.number,
            shouldRead: false,
          }
        } else {
          let nextSummary = null
          let nextPage = null
          try {
            const rawSummary = await ctx.request(() => readIncome())
            if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
            nextSummary = projectSummary(rawSummary)
            const rawWithdrawals = await ctx.request(() => readWithdrawals())
            if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
            nextPage = projectPage(rawWithdrawals, null, row => projectWithdrawalItem(row, null))
          } catch (refreshErr) {
            if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
            if (isAuthError(refreshErr)) {
              scopeReload()
              return false
            }
          }

          if (!nextSummary || !nextPage) {
            withdrawals.value = mergeWithdrawalRow(withdrawals.value, fresh)
            highlightedWithdrawal.value = fresh.number
            expandedWithdrawal.value = fresh.number
            uncertainty = {
              message: '提现记录已查到，但暂时无法刷新余额与列表。请点击「重新核对」确认后再继续。',
              number: fresh.number,
              shouldRead: false,
            }
          } else {
            summary.value = nextSummary
            withdrawals.value = mergeWithdrawalRow(nextPage.items, fresh)
            withdrawalsNextBeforeId.value = nextPage.nextBeforeId
            withdrawalsLoaded.value = true
            withdrawalsError.value = ''
            rules.value = null
            amountInput.value = ''
            agreed.value = false
            tab.value = 'records'
            highlightedWithdrawal.value = fresh.number
            expandedWithdrawal.value = fresh.number

            if (attempt.reused && attempt.seen.includes(fresh.number)) {
              resolveIntent(ctx.owner, attempt.key)
              noticeTone.value = 'warning'
              notice.value = '原提现申请此前已生成，本次未重复冻结。如需再次提现，请重新核对后提交。'
              return true
            }
            const banner = submissionNotice(fresh)
            if (banner) {
              resolveIntent(ctx.owner, attempt.key)
              noticeTone.value = banner.tone
              notice.value = banner.text
              return true
            }
            uncertainNumber = fresh.number
            needsReview.value = true
            reviewVerifiedRead.value = true
            reviewMessage.value = '提现申请状态已变为「' + fresh.statusLabel + '」，请先核对最新提现记录。'
            return true
          }
        }
      }
    } catch (err) {
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      if (err?.code === 'intent_unsaved') {
        rejected = '本机暂时无法记录提现状态，本次未提交，请清理存储后重试。'
      } else if (!attempt.reused && [400, 422].includes(err?.statusCode)) {
        rejected = '提现申请未通过校验，资金未冻结，请核对金额与收款资料后重试。'
      } else {
        uncertainty = {
          message: err?.code === 'confirmation_required'
            ? '登录状态已刷新，未自动重发提现申请。请先核对最新提现记录后再继续。'
            : '提现提交结果待确认，未自动重试。请先核对最新提现记录后再继续。',
          number: '',
          shouldRead: true,
        }
      }
    } finally {
      if (epoch === scopeEpoch && op === actionOp) submitting.value = false
    }

    if (rejected && epoch === scopeEpoch && ctx.current()) {
      agreed.value = false
      await refreshRules()
      if (epoch === scopeEpoch && ctx.current()) formError.value = rejected
      return false
    }

    if (uncertainty && epoch === scopeEpoch && ctx.current()) {
      clearDrafts()
      rules.value = null
      tab.value = 'records'
      uncertainNumber = uncertainty.number
      needsReview.value = true
      reviewVerifiedRead.value = false
      reviewMessage.value = uncertainty.message
      if (uncertainty.shouldRead) {
        await performVerificationRead(ctx, epoch, op)
      }
    }
    return false
  }

  async function requestCancelWithdrawal(number) {
    const ctx = activeContext()
    if (!ctx || busy.value || needsReview.value) return false
    if (typeof number !== 'string' || !WITHDRAWAL_NUMBER.test(number)) return false
    const existing = withdrawals.value.find(item => item.number === number)
    if (existing && existing.status !== 0) {
      noticeTone.value = 'warning'
      notice.value = '当前状态为「' + existing.statusLabel + '」，不可撤回。'
      return false
    }

    cancelTarget = null
    pendingCancel.value = null
    inspectError.value = ''
    preparingCancel.value = true
    const epoch = scopeEpoch
    const op = ++actionOp

    try {
      const raw = await ctx.request(() => readWithdrawal(number))
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      const fresh = projectWithdrawalItem(raw, number)
      if (!fresh) {
        inspectError.value = '暂时无法核对提现最新状态，请稍后再试'
        return false
      }
      withdrawals.value = mergeWithdrawalRow(withdrawals.value, fresh)
      if (fresh.status !== 0 || !nonNegativeInt(fresh.version)) {
        noticeTone.value = 'warning'
        notice.value = '申请状态已变化为「' + fresh.statusLabel + '」，不可撤回。'
        return false
      }
      cancelTarget = Object.freeze({
        owner: ctx.owner,
        number: fresh.number,
        version: fresh.version,
        amount: fresh.amount,
        channel: fresh.channel,
        account: fresh.account,
      })
      pendingCancel.value = Object.freeze({
        number: fresh.number,
        version: fresh.version,
        channelLabel: fresh.channelLabel,
        account: fresh.account,
        amountText: fresh.amountText,
      })
      return true
    } catch (err) {
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      inspectError.value = '暂时无法读取该笔提现最新状态，未执行撤回'
      return false
    } finally {
      if (epoch === scopeEpoch && op === actionOp) preparingCancel.value = false
    }
  }

  function dismissCancel() {
    if (operating.value) return false
    cancelTarget = null
    pendingCancel.value = null
    return true
  }

  async function confirmCancelWithdrawal() {
    const ctx = activeContext()
    if (!ctx || operating.value || needsReview.value) return false
    const target = cancelTarget
    if (!target || target.owner !== ctx.owner || !WITHDRAWAL_NUMBER.test(target.number) || !nonNegativeInt(target.version)) {
      cancelTarget = null
      pendingCancel.value = null
      return false
    }

    // Consume the cancellation target synchronously before sending.
    cancelTarget = null
    pendingCancel.value = null
    notice.value = ''
    noticeTone.value = ''
    cancelling.value = true
    const epoch = scopeEpoch
    const op = ++actionOp
    let uncertainty = null

    try {
      const rawReceipt = await ctx.request(() => cancelWithdrawal({
        owner: target.owner,
        number: target.number,
        version: target.version,
      }))
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      const receipt = projectWithdrawalItem(rawReceipt, target.number)
      if (!receipt || receipt.status !== 6 || receipt.version < target.version) {
        uncertainty = {
          message: '撤回结果未获确认，未自动重试。请先核对最新提现记录后再继续。',
          number: target.number,
          shouldRead: true,
        }
      } else {
        let fresh = null
        try {
          const rawDetail = await ctx.request(() => readWithdrawal(target.number))
          if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
          fresh = projectWithdrawalItem(rawDetail, target.number)
        } catch (readErr) {
          if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
          if (isAuthError(readErr)) {
            scopeReload()
            return false
          }
        }

        if (!fresh || fresh.status !== 6 || fresh.version < target.version) {
          uncertainty = {
            message: '撤回回执已返回，但暂时无法核对最新状态。请点击「重新核对」确认后再继续。',
            number: target.number,
            shouldRead: false,
          }
        } else {
          let nextSummary = null
          let nextPage = null
          try {
            const rawSummary = await ctx.request(() => readIncome())
            if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
            nextSummary = projectSummary(rawSummary)
            const rawWithdrawals = await ctx.request(() => readWithdrawals())
            if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
            nextPage = projectPage(rawWithdrawals, null, row => projectWithdrawalItem(row, null))
          } catch (refreshErr) {
            if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
            if (isAuthError(refreshErr)) {
              scopeReload()
              return false
            }
          }

          if (!nextSummary || !nextPage) {
            withdrawals.value = mergeWithdrawalRow(withdrawals.value, fresh)
            highlightedWithdrawal.value = fresh.number
            expandedWithdrawal.value = fresh.number
            uncertainty = {
              message: '已确认撤回，但暂时无法刷新余额与列表。请点击「重新核对」确认后再继续。',
              number: target.number,
              shouldRead: false,
            }
          } else {
            summary.value = nextSummary
            withdrawals.value = mergeWithdrawalRow(nextPage.items, fresh)
            withdrawalsNextBeforeId.value = nextPage.nextBeforeId
            withdrawalsLoaded.value = true
            withdrawalsError.value = ''
            rules.value = null
            highlightedWithdrawal.value = fresh.number
            expandedWithdrawal.value = fresh.number
            noticeTone.value = 'success'
            notice.value = '已撤回提现申请，冻结款已全额解冻，不收手续费。'
            return true
          }
        }
      }
    } catch (err) {
      if (epoch !== scopeEpoch || op !== actionOp || !ctx.current()) return false
      if (isAuthError(err)) {
        scopeReload()
        return false
      }
      uncertainty = {
        message: err?.code === 'confirmation_required'
          ? '登录状态已刷新，未自动重发撤回请求。请先核对最新提现记录后再继续。'
          : err?.statusCode === 409
            ? '提现状态已变化，本次撤回未生效。请先核对最新提现记录后再继续。'
            : '撤回结果待确认，未自动重试。请先核对最新提现记录后再继续。',
        number: target.number,
        shouldRead: true,
      }
    } finally {
      if (epoch === scopeEpoch && op === actionOp) cancelling.value = false
    }

    if (uncertainty && epoch === scopeEpoch && ctx.current()) {
      clearDrafts()
      rules.value = null
      tab.value = 'records'
      uncertainNumber = uncertainty.number
      needsReview.value = true
      reviewVerifiedRead.value = false
      reviewMessage.value = uncertainty.message
      if (uncertainty.shouldRead) {
        await performVerificationRead(ctx, epoch, op)
      }
    }
    return false
  }

  async function verifyLatest() {
    if (operating.value) return false
    const ctx = activeContext()
    if (!ctx) return scopeReload()
    if (!needsReview.value) return false
    const epoch = scopeEpoch
    const op = ++actionOp
    return performVerificationRead(ctx, epoch, op)
  }

  function acknowledgeReview() {
    const ctx = activeContext()
    if (!ctx || operating.value || !needsReview.value || !reviewVerifiedRead.value || intentSending(ctx.owner)) return false
    try {
      reconcileIntent(ctx.owner, withdrawals.value.map(item => item.number))
    } catch {
      reviewMessage.value = '本机暂时无法更新核对状态，请稍后重试。'
      return false
    }
    needsReview.value = false
    reviewVerifiedRead.value = false
    reviewMessage.value = ''
    uncertainNumber = ''
    notice.value = ''
    noticeTone.value = ''
    clearDrafts()
    return true
  }

  function reload() {
    if (operating.value) return
    if (needsReview.value && activeContext()) return verifyLatest()
    return scopeReload()
  }

  return {
    ready,
    loading,
    error,
    tab,
    pageTitle,
    summary,
    entries,
    entriesLoaded,
    entriesNextBeforeId,
    entriesLoading,
    entriesLoadingMore,
    entriesError,
    expandedEntryId,
    withdrawals,
    withdrawalsLoaded,
    withdrawalsNextBeforeId,
    withdrawalsLoading,
    withdrawalsLoadingMore,
    withdrawalsError,
    expandedWithdrawal,
    highlightedWithdrawal,
    inspectingWithdrawal,
    inspectError,
    rules,
    rulesLoading,
    rulesError,
    amountInput,
    selectedChannel,
    channelInputs,
    agreed,
    formError,
    effectiveAvailableText,
    activeChannelFields,
    estimatedQuote,
    previewDisplay,
    pendingCancel,
    previewing,
    submitting,
    preparingCancel,
    cancelling,
    verifying,
    needsReview,
    reviewVerifiedRead,
    reviewMessage,
    notice,
    noticeTone,
    busy,
    hasPanel,
    canStartPreview,
    switchTab,
    reload,
    refreshSummary,
    refreshEntries,
    loadMoreEntries,
    toggleEntry,
    refreshWithdrawals,
    loadMoreWithdrawals,
    toggleWithdrawal,
    inspectWithdrawal,
    refreshRules,
    setAmount,
    fillAllAvailable,
    setChannel,
    setChannelField,
    toggleAgreed,
    requestPreview,
    cancelPreview,
    confirmWithdrawalAction,
    requestCancelWithdrawal,
    dismissCancel,
    confirmCancelWithdrawal,
    verifyLatest,
    acknowledgeReview,
  }
}
