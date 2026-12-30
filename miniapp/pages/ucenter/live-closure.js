import { computed, ref, shallowRef, watch } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { demoMode, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { localTime } from '@/utils/format.js'
import { readAccountCancellationCheck, previewAccountCancellation, confirmAccountCancellationBenefits } from '@/request/account-cancellation.js'

const GROUP_ORDER = Object.freeze(['review', 'pending', 'needs_waiver'])

const SCREEN_META = Object.freeze({
  review: Object.freeze({
    badge: '需人工核实',
    tone: 'danger',
    headline: '存在待人工核实事项',
    summary: '检测到需平台或客服复核的事项，请先联系客服核实后再重新检查。本页仅核对条件，不会提交注销。',
  }),
  pending: Object.freeze({
    badge: '待处理',
    tone: 'warning',
    headline: '尚有待处理事项',
    summary: '检测到未完结的订单、权益或资金事项，请处理完结后再刷新核对。本页仅核对条件，不会提交注销。',
  }),
  needs_waiver: Object.freeze({
    badge: '待核对免费权益',
    tone: 'accent',
    headline: '未见阻塞事项，尚有免费权益待核对',
    summary: '未发现未完结订单、待退付费权益或未结资金；如需查看剩余免费优惠券与可用积分，可手动展开核对。核对权益不会提交注销，也不会放弃任何权益。',
  }),
  none_seen: Object.freeze({
    badge: '未见阻塞项',
    tone: 'clear',
    headline: '暂未发现阻塞事项',
    summary: '本次检查未发现未完结订单、待核对权益或未结资金；本页仅用于注销前条件核对，不支持提交注销申请。',
  }),
})

const PROGRESS_META = Object.freeze({
  none: Object.freeze({
    label: '暂无注销申请',
    tone: 'normal',
    note: '当前账号正常使用中。本页仅提供注销前条件核对，不支持发起注销申请。',
  }),
  pending: Object.freeze({
    label: '已有处理中的注销申请',
    tone: 'warning',
    note: '原注销申请正在处理中，当前账号尚未注销，请勿重复操作；具体进度请联系客服核实。',
  }),
  review: Object.freeze({
    label: '原有注销申请待人工复核',
    tone: 'danger',
    note: '原注销申请需要人工复核，当前账号仍正常使用中，请联系客服协助确认。',
  }),
  rejected: Object.freeze({
    label: '历史注销申请未通过',
    tone: 'info',
    note: '上次注销申请未通过，原账号仍保留；本页仅可核对当前注销条件。',
  }),
  done: Object.freeze({
    label: '历史申请状态待核实',
    tone: 'danger',
    note: '历史注销申请记录与当前账号正常状态不一致，当前账号尚未注销，请联系客服人工核实。',
  }),
  unknown: Object.freeze({
    label: '注销申请状态待核实',
    tone: 'danger',
    note: '暂时无法确认历史注销申请记录，当前账号仍正常使用中，请联系客服核实。',
  }),
})

const GROUP_META = Object.freeze({
  review: Object.freeze({
    key: 'review',
    title: '需人工核实事项',
    badge: '需人工核实',
    tone: 'danger',
    subtitle: '以下事项需联系客服人工复核，核实后再重新检查',
  }),
  pending: Object.freeze({
    key: 'pending',
    title: '待处理事项',
    badge: '待处理',
    tone: 'warning',
    subtitle: '以下业务事项尚未完结，请先处理完成后再刷新核对',
  }),
  needs_waiver: Object.freeze({
    key: 'needs_waiver',
    title: '剩余免费权益',
    badge: '待核对权益',
    tone: 'accent',
    subtitle: '以下免费权益可手动展开核对，核对不会放弃或扣除权益',
  }),
})

const ISSUE_META = Object.freeze({
  request_review: Object.freeze({ title: '注销申请待人工复核', category: '注销申请', unit: '项', hint: '存在待平台人工复核的注销申请，请联系客服确认' }),
  request_unknown: Object.freeze({ title: '注销申请状态待核实', category: '注销申请', unit: '项', hint: '历史申请与当前账号状态不一致或待确认，请联系客服核实' }),
  order_review: Object.freeze({ title: '订单状态待核实', category: '订单与售后', unit: '笔', hint: '存在需人工核实的预约订单，请联系客服确认' }),
  payment_review: Object.freeze({ title: '支付记录待核账', category: '订单与售后', unit: '笔', hint: '存在待核账的支付记录，请联系客服确认入账结果' }),
  refund_review: Object.freeze({ title: '退款状态待人工核实', category: '订单与售后', unit: '笔', hint: '存在待人工复核的退款记录，请联系客服处理' }),
  purchase_review: Object.freeze({ title: '权益购买记录待核账', category: '会员与权益', unit: '笔', hint: '存在待核实的会员或套餐购买记录' }),
  paid_membership: Object.freeze({ title: '付费会员权益待核实', category: '会员与权益', unit: '项', hint: '存在付费会员记录或有效权益，请联系客服核实处理' }),
  remaining_pass: Object.freeze({ title: '套餐次卡尚有剩余', category: '会员与权益', unit: '张', hint: '存在仍有剩余次数的套餐次卡，需先处理或联系客服核实' }),
  negative_points: Object.freeze({ title: '积分余额为负（待补欠分）', category: '会员与权益', unit: '项', hint: '当前积分存在欠分，需客服核实补足情况' }),
  benefits_unknown: Object.freeze({ title: '权益明细暂无法确认', category: '会员与权益', unit: '项', hint: '部分优惠券、积分或次卡数据未能核实，暂不按 0 计算' }),
  commission_paused: Object.freeze({ title: '服务收入暂停结算', category: '收入与资金', unit: '项', hint: '存在暂停结算的服务收入，请联系客服复核' }),
  commission_review: Object.freeze({ title: '履约费用待人工核定', category: '收入与资金', unit: '笔', hint: '存在待核定的履约收入记录，请联系客服核实' }),
  low_balance: Object.freeze({ title: '可用余额不足提现门槛', category: '收入与资金', unit: '项', hint: '账户尚有低于最低提现门槛的余额，请联系客服核实处理' }),
  recovery_due: Object.freeze({ title: '存在待追回款项', category: '收入与资金', unit: '项', hint: '当前有待追回款项，请联系客服核实结清方式' }),
  funds_unknown: Object.freeze({ title: '资金明细暂无法确认', category: '收入与资金', unit: '项', hint: '部分收入、余额或结算数据未能核实，暂不按 0 计算' }),
  unknown: Object.freeze({ title: '其他待客服核实事项', category: '待客服核实', unit: '项', hint: '存在需平台人工核实的其他事项，请联系客服确认' }),
  request_pending: Object.freeze({ title: '注销申请处理中', category: '注销申请', unit: '项', hint: '已有处理中的注销申请，请等待处理结果' }),
  buyer_orders: Object.freeze({ title: '未完结的用户预约订单', category: '订单与售后', unit: '笔', hint: '存在尚未完结的预约订单，请先处理完结' }),
  staff_orders: Object.freeze({ title: '未完结的服务人员订单', category: '服务人员待办', unit: '笔', hint: '存在尚未完结的服务人员接单或排班安排' }),
  refund_pending: Object.freeze({ title: '退款处理中', category: '订单与售后', unit: '笔', hint: '存在处理中的退款记录，请等待退款完结' }),
  case_pending: Object.freeze({ title: '投诉或申诉处理中', category: '订单与售后', unit: '笔', hint: '存在尚未结案的投诉或评价申诉' }),
  compensation_pending: Object.freeze({ title: '服务补偿待处理', category: '服务人员待办', unit: '项', hint: '存在待处理的服务补偿事项' }),
  purchase_pending: Object.freeze({ title: '权益购买单待处理', category: '会员与权益', unit: '笔', hint: '存在未完结的会员或套餐购买订单' }),
  pass_held: Object.freeze({ title: '套餐次卡已占用', category: '会员与权益', unit: '项', hint: '存在被未完结订单占用的次卡次数' }),
  coupon_held: Object.freeze({ title: '优惠券已占用', category: '会员与权益', unit: '张', hint: '存在被未完结订单占用的优惠券' }),
  points_held: Object.freeze({ title: '积分冻结中', category: '会员与权益', unit: '项', hint: '存在冻结中的积分，请等待订单完结或释放' }),
  commission_pending: Object.freeze({ title: '服务收入待结算', category: '收入与资金', unit: '项', hint: '存在待结算的服务收入，请等待结算完成' }),
  balance: Object.freeze({ title: '尚有可提现余额', category: '收入与资金', unit: '项', hint: '账户尚有可提现余额，请先处理结清' }),
  frozen: Object.freeze({ title: '存在冻结资金', category: '收入与资金', unit: '项', hint: '存在冻结中的资金，请等待解冻或结算完成' }),
  withdrawal_pending: Object.freeze({ title: '提现处理中', category: '收入与资金', unit: '笔', hint: '存在处理中的提现申请，请等待打款结果' }),
  positive_points: Object.freeze({ title: '仍有可用积分', category: '剩余免费权益', unit: '项', hint: '属于注销前需核对的可用积分，当前仍保留' }),
  free_coupons: Object.freeze({ title: '仍有免费优惠券', category: '剩余免费权益', unit: '张', hint: '属于注销前需核对的免费优惠券，当前仍保留' }),
})

const COUPON_SCOPE = Object.freeze({
  all: '全部单次服务',
  category: '指定服务分类',
  items: '指定服务',
  plans: '指定套餐',
})

const COUPON_STATUS = Object.freeze({
  available: '可使用',
  future: '未生效',
})

const OPERATIONAL_FUND_FIELDS = Object.freeze([
  Object.freeze({ key: 'pending_cents', label: '待结算收入', kind: 'cents' }),
  Object.freeze({ key: 'paused_cents', label: '暂停结算金额', kind: 'cents' }),
  Object.freeze({ key: 'review_count', label: '待核定履约单', kind: 'count', unit: '笔' }),
  Object.freeze({ key: 'balance_cents', label: '账户总余额', kind: 'cents' }),
  Object.freeze({ key: 'available_cents', label: '可提现余额', kind: 'cents' }),
  Object.freeze({ key: 'frozen_cents', label: '冻结资金', kind: 'cents' }),
  Object.freeze({ key: 'withdrawal_cents', label: '提现在途金额', kind: 'cents' }),
  Object.freeze({ key: 'recovery_cents', label: '待追回款项', kind: 'cents', dangerWhenPositive: true }),
])

const OPTIONAL_BENEFIT_FIELDS = Object.freeze([
  Object.freeze({ key: 'held_coupons', label: '占用中优惠券', kind: 'count', unit: '张' }),
  Object.freeze({ key: 'held_points', label: '冻结积分', kind: 'points' }),
  Object.freeze({ key: 'cards', label: '套餐次卡', kind: 'count', unit: '张' }),
  Object.freeze({ key: 'remaining_units', label: '次卡剩余次数', kind: 'count', unit: '次' }),
  Object.freeze({ key: 'paid_memberships', label: '付费会员记录', kind: 'count', unit: '项' }),
])

const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
const hasOwn = (obj, key) => !!obj && typeof obj === 'object' && Object.prototype.hasOwnProperty.call(obj, key)
const isRoleOrAccessFatal = error =>
  ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code) || error?.statusCode === 403

function formatIsoTime(iso) {
  if (typeof iso !== 'string') return '时间待补'
  const ms = Date.parse(iso)
  if (!Number.isFinite(ms) || ms <= 0) return '时间待补'
  return localTime(ms)
}

function formatCents(cents) {
  if (cents === null || cents === undefined || !Number.isSafeInteger(cents)) return '待核实'
  const abs = Math.abs(cents)
  const digits = String(abs).padStart(3, '0')
  return (cents < 0 ? '-¥' : '¥') + digits.slice(0, -2) + '.' + digits.slice(-2)
}

function formatCouponCents(cents) {
  if (!Number.isSafeInteger(cents) || cents < 0) return '待核实'
  const digits = String(cents).padStart(3, '0')
  const whole = digits.slice(0, -2)
  const frac = digits.slice(-2)
  return frac === '00' ? '¥' + whole : '¥' + whole + '.' + frac
}

function formatCount(value, unit) {
  if (value === null || value === undefined || !Number.isSafeInteger(value) || value < 0) return '待核实'
  return value + ' ' + unit
}

function formatPoints(value) {
  if (value === null || value === undefined || !Number.isSafeInteger(value) || value < 0) return '待核实'
  return value + ' 分'
}

function formatPointsBalance(value) {
  if (value === null || value === undefined || !Number.isSafeInteger(value)) {
    return Object.freeze({ text: '待核实', tone: 'unknown', negative: false })
  }
  if (value < 0) {
    return Object.freeze({ text: '-' + Math.abs(value) + ' 分（待补欠分）', tone: 'danger', negative: true })
  }
  if (value > 0) {
    return Object.freeze({ text: value + ' 分', tone: 'accent', negative: false })
  }
  return Object.freeze({ text: '0 分', tone: 'normal', negative: false })
}

function maskUserNo(userNo) {
  if (!nonEmptyText(userNo)) return '****'
  const trimmed = userNo.trim()
  return trimmed.length > 4 ? '****' + trimmed.slice(-4) : '****'
}

function maskPhone(mobile) {
  if (typeof mobile !== 'string') return ''
  const digits = mobile.replace(/\D/g, '')
  if (digits.length >= 4) return '尾号 ' + digits.slice(-4)
  if (digits.length > 0) return '已绑定'
  return ''
}

function buildOwnerSummary(currentProfile, roleName) {
  const roleLabel = roleName === 'staff' ? '服务人员端' : '用户端'
  const displayName = nonEmptyText(currentProfile?.display_name)
    ? currentProfile.display_name.trim()
    : nonEmptyText(currentProfile?.nickname)
      ? currentProfile.nickname.trim()
      : '当前登录账号'
  const maskedPhone = maskPhone(currentProfile?.mobile)
  const maskedAccount = maskUserNo(currentProfile?.user_no)
  const summaryText = [displayName, maskedPhone ? '手机' + maskedPhone : '', '账号 ' + maskedAccount]
    .filter(Boolean)
    .join(' · ')
  return Object.freeze({ roleLabel, displayName, maskedPhone, maskedAccount, summaryText })
}

function projectIssueDetail(item, benefits, funds) {
  switch (item.code) {
    case 'negative_points':
      return benefits.points === null ? '当前积分待核实' : '当前积分余额 ' + formatPointsBalance(benefits.points).text
    case 'positive_points':
      return '当前可用积分 ' + formatPoints(benefits.available_points)
    case 'free_coupons':
      return '当前免费优惠券 ' + formatCount(benefits.coupons, '张')
    case 'coupon_held':
      return '占用中优惠券 ' + formatCount(benefits.held_coupons, '张')
    case 'points_held':
      return '冻结中积分 ' + formatPoints(benefits.held_points)
    case 'remaining_pass':
      return '次卡 ' + formatCount(benefits.cards, '张') + ' · 剩余 ' + formatCount(benefits.remaining_units, '次')
    case 'paid_membership':
      return '付费会员记录 ' + formatCount(benefits.paid_memberships, '项')
    case 'commission_pending':
      return '待结算收入 ' + formatCents(funds.pending_cents)
    case 'commission_paused':
      return '暂停结算金额 ' + formatCents(funds.paused_cents)
    case 'commission_review':
      return '待核定履约单 ' + formatCount(funds.review_count, '笔')
    case 'balance':
      return '可提现余额 ' + formatCents(funds.available_cents)
    case 'low_balance':
      return '可提现余额 ' + formatCents(funds.available_cents) + ' · 最低提现门槛 ' + formatCents(funds.minimum_cents)
    case 'frozen':
      return '冻结资金 ' + formatCents(funds.frozen_cents)
    case 'withdrawal_pending':
      return '提现在途金额 ' + formatCents(funds.withdrawal_cents)
    case 'recovery_due':
      return '待追回款项 ' + formatCents(funds.recovery_cents)
    default:
      return ''
  }
}

function projectCheck(raw) {
  const screenMeta = hasOwn(SCREEN_META, raw.screen) ? SCREEN_META[raw.screen] : SCREEN_META.review
  const progressMeta = hasOwn(PROGRESS_META, raw.progress.request_status)
    ? PROGRESS_META[raw.progress.request_status]
    : PROGRESS_META.unknown
  const benefits = raw.benefits
  const funds = raw.funds

  const buckets = { review: [], pending: [], needs_waiver: [] }
  const counts = { review: 0, pending: 0, needsWaiver: 0, total: 0 }

  for (let i = 0; i < raw.issues.length; i += 1) {
    const item = raw.issues[i]
    const groupKey = hasOwn(GROUP_META, item.level) ? item.level : 'review'
    const meta = hasOwn(ISSUE_META, item.code) ? ISSUE_META[item.code] : ISSUE_META.unknown
    const numbers = Array.isArray(item.numbers) ? item.numbers.slice() : []
    const truncatedNote = numbers.length > 0 && item.count > numbers.length
      ? '已展示前 ' + numbers.length + ' 笔，共 ' + item.count + ' 笔'
      : ''
    buckets[groupKey].push(Object.freeze({
      id: groupKey + '-' + buckets[groupKey].length,
      title: meta.title,
      category: meta.category,
      countText: item.count + ' ' + meta.unit,
      hint: meta.hint,
      detailText: projectIssueDetail(item, benefits, funds),
      numbers: Object.freeze(numbers),
      truncatedNote,
    }))
    if (groupKey === 'review') counts.review += 1
    else if (groupKey === 'pending') counts.pending += 1
    else if (groupKey === 'needs_waiver') counts.needsWaiver += 1
    counts.total += 1
  }

  const groups = GROUP_ORDER
    .filter(key => buckets[key].length > 0)
    .map(key => {
      const meta = GROUP_META[key]
      return Object.freeze({
        key: meta.key,
        title: meta.title,
        badge: meta.badge,
        tone: meta.tone,
        subtitle: meta.subtitle,
        items: Object.freeze(buckets[key]),
      })
    })

  const benefitsUnknown = raw.issues.some(item => item.code === 'benefits_unknown') ||
    Object.values(benefits).some(value => value === null)
  const balanceInfo = formatPointsBalance(benefits.points)
  const benefitsRows = [
    Object.freeze({
      key: 'coupons',
      label: '免费优惠券',
      value: formatCount(benefits.coupons, '张'),
      tone: benefits.coupons === null ? 'unknown' : benefits.coupons > 0 ? 'accent' : 'normal',
    }),
    Object.freeze({
      key: 'points',
      label: '积分余额',
      value: balanceInfo.text,
      tone: balanceInfo.tone,
    }),
    Object.freeze({
      key: 'available_points',
      label: '可用积分',
      value: formatPoints(benefits.available_points),
      tone: benefits.available_points === null ? 'unknown' : benefits.available_points > 0 ? 'accent' : 'normal',
    }),
  ]
  for (const field of OPTIONAL_BENEFIT_FIELDS) {
    const value = benefits[field.key]
    if (value === null || (Number.isSafeInteger(value) && value > 0)) {
      benefitsRows.push(Object.freeze({
        key: field.key,
        label: field.label,
        value: field.kind === 'points' ? formatPoints(value) : formatCount(value, field.unit),
        tone: value === null ? 'unknown' : 'warning',
      }))
    }
  }

  const fundsUnknown = raw.issues.some(item => item.code === 'funds_unknown') ||
    Object.values(funds).some(value => value === null)
  const fundsAllZero = !fundsUnknown && OPERATIONAL_FUND_FIELDS.every(field => funds[field.key] === 0)
  const fundsRows = []
  if (!fundsAllZero) {
    for (const field of OPERATIONAL_FUND_FIELDS) {
      const value = funds[field.key]
      if (value === null || (Number.isSafeInteger(value) && value !== 0)) {
        const text = field.kind === 'count' ? formatCount(value, field.unit) : formatCents(value)
        const tone = value === null ? 'unknown' : field.dangerWhenPositive && value > 0 ? 'danger' : 'warning'
        fundsRows.push(Object.freeze({ key: field.key, label: field.label, value: text, tone }))
      }
    }
    if (funds.minimum_cents === null || fundsRows.length > 0) {
      fundsRows.push(Object.freeze({
        key: 'minimum_cents',
        label: '最低提现门槛',
        value: formatCents(funds.minimum_cents),
        tone: funds.minimum_cents === null ? 'unknown' : 'normal',
      }))
    }
  }

  const freeParts = []
  if (Number.isSafeInteger(benefits.coupons) && benefits.coupons > 0) {
    freeParts.push(benefits.coupons + ' 张免费优惠券')
  }
  if (Number.isSafeInteger(benefits.available_points) && benefits.available_points > 0) {
    freeParts.push(benefits.available_points + ' 可用积分')
  }

  return Object.freeze({
    screen: raw.screen,
    badge: screenMeta.badge,
    tone: screenMeta.tone,
    headline: screenMeta.headline,
    summary: screenMeta.summary,
    progress: Object.freeze({
      statusLabel: progressMeta.label,
      tone: progressMeta.tone,
      note: progressMeta.note,
      accountLabel: '正常使用中（未注销）',
      number: raw.progress.number || '',
      requestedAtText: raw.progress.requested_at ? formatIsoTime(raw.progress.requested_at) : '',
    }),
    groups: Object.freeze(groups),
    counts: Object.freeze(counts),
    benefitsUnknown,
    benefitsRows: Object.freeze(benefitsRows),
    fundsUnknown,
    fundsAllZero,
    fundsRows: Object.freeze(fundsRows),
    minimumText: formatCents(funds.minimum_cents),
    freeSummaryText: freeParts.join('、'),
    canPreview: raw.screen === 'needs_waiver' && ['none', 'rejected'].includes(raw.progress.request_status),
  })
}

function projectCoupon(row, index) {
  return Object.freeze({
    id: row.id,
    order: index + 1,
    name: row.name,
    discountText: formatCouponCents(row.discount),
    thresholdText: row.minimum ? '满 ' + formatCouponCents(row.minimum) + ' 可用' : '无门槛',
    scopeText: hasOwn(COUPON_SCOPE, row.scope) ? COUPON_SCOPE[row.scope] : '指定适用范围',
    pointsText: row.points ? '可与积分同用' : '不可叠加积分',
    statusText: hasOwn(COUPON_STATUS, row.status) ? COUPON_STATUS[row.status] : '待核实',
    periodText: formatIsoTime(row.starts_at) + ' 至 ' + formatIsoTime(row.expires_at),
  })
}

function projectPreviewView(raw, selectionChecked) {
  const coupons = Array.isArray(raw.free_coupons)
    ? raw.free_coupons.map((row, index) => projectCoupon(row, index))
    : []
  const checked = Boolean(selectionChecked)
  return Object.freeze({
    coupons: Object.freeze(coupons),
    points: raw.check.benefits.available_points,
    canConfirm: !checked && raw.next_step === 'review_benefits',
    selectionChecked: checked,
    submitted: false,
    waived: false,
    canWithdraw: false,
  })
}

export function useLiveClosure() {
  const check = shallowRef(null)
  const ownerSummary = shallowRef(null)
  const previewView = shallowRef(null)
  const loading = ref(false)
  const failed = ref(false)
  const blockedReason = ref('')
  const previewing = ref(false)
  const confirming = ref(false)
  const selectedCouponIds = ref([])
  const pointsChecked = ref(false)
  const selectionHint = ref('')
  const notice = ref('')
  const noticeTone = ref('')

  // Keep role and original preview display object strictly outside Vue reactivity.
  const initialRenewal = unverifiedRenewals.value
  let pinnedOwner = nonEmptyText(profile.value?.user_no) ? profile.value.user_no : ''
  let pinnedRoleName = ''
  let activeRole = null
  let rawPreviewDisplay = null
  const visible = ref(false)
  let unloaded = false
  let epoch = 0
  let opSeq = 0
  let inFlightRole = null

  function clearPrivateState() {
    epoch += 1
    opSeq += 1
    activeRole = null
    rawPreviewDisplay = null
    check.value = null
    ownerSummary.value = null
    previewView.value = null
    selectedCouponIds.value = []
    pointsChecked.value = false
    selectionHint.value = ''
    notice.value = ''
    noticeTone.value = ''
    loading.value = false
    previewing.value = false
    confirming.value = false
  }

  function blockPage(reason) {
    blockedReason.value = reason
    failed.value = false
    pinnedOwner = ''
    pinnedRoleName = ''
    clearPrivateState()
  }

  function allowed() {
    if (unloaded || blockedReason.value) return false
    if (demoMode) {
      blockPage('当前模式不支持在线注销条件检查')
      return false
    }
    if (!isSessionAppCurrent()) {
      blockPage('应用已切换，请重新打开小程序')
      return false
    }
    if (!signedIn.value) {
      blockPage('请返回我的页面重新登录')
      return false
    }
    if (configurationStatus.value === 'disabled') {
      blockPage('当前小程序已暂停服务')
      return false
    }
    if (unverifiedRenewals.value !== initialRenewal) {
      blockPage('登录状态已变化，请返回后重新进入')
      return false
    }
    if (pinnedOwner && profile.value?.user_no !== pinnedOwner) {
      blockPage('账号已变化，请返回后重新进入')
      return false
    }
    return true
  }

  function isCurrent(ticket) {
    return visible.value && !unloaded && ticket === epoch && allowed() && configurationStatus.value === 'ready'
  }

  watch(
    [signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals],
    () => {
      if (!allowed()) return
      if ((check.value || previewView.value) && configurationStatus.value !== 'ready') {
        failed.value = true
        clearPrivateState()
      }
    },
    { flush: 'sync' }
  )

  const canView = computed(() =>
    visible.value &&
    !unloaded &&
    !blockedReason.value &&
    !demoMode &&
    isSessionAppCurrent() &&
    configurationStatus.value === 'ready' &&
    signedIn.value &&
    unverifiedRenewals.value === initialRenewal &&
    !!check.value &&
    !!pinnedOwner &&
    profile.value?.user_no === pinnedOwner &&
    !!ownerSummary.value
  )
  const busy = computed(() => loading.value || previewing.value || confirming.value)
  const canRetry = computed(() => !blockedReason.value && !unloaded && failed.value && !loading.value)
  const statusTitle = computed(() =>
    blockedReason.value
      ? '当前页面暂不可访问'
      : loading.value
        ? '正在核对注销条件…'
        : failed.value
          ? '注销条件暂时无法核实'
          : '正在核对注销条件…'
  )
  const statusDescription = computed(() =>
    blockedReason.value ||
    (failed.value
      ? '请确认网络与登录状态后点击重新检查，本页不会提交注销申请。'
      : '正在读取当前账号的注销申请进度、待办事项及权益资金状态…')
  )
  const canPreview = computed(() =>
    canView.value && !!activeRole && !!check.value?.canPreview && !previewView.value && !busy.value
  )
  const canConfirmNow = computed(() => {
    const view = previewView.value
    if (!canView.value || !activeRole || !rawPreviewDisplay || !view?.canConfirm || busy.value) return false
    const selectedSet = new Set(selectedCouponIds.value)
    const allCoupons = view.coupons.every(coupon => selectedSet.has(coupon.id)) &&
      selectedSet.size === view.coupons.length
    const pointsOk = view.points === 0 || pointsChecked.value === true
    return allCoupons && pointsOk
  })

  async function load(manual = false) {
    if (!visible.value || unloaded || !allowed()) return false
    if (manual && busy.value) return false
    if (!manual && loading.value) return false
    clearPrivateState()
    failed.value = false
    loading.value = true
    const ticket = epoch
    try {
      await checkAppAccess()
      if (!isCurrent(ticket)) return false
      if (!profile.value?.user_no || (!pinnedOwner && initialRenewal > 0)) {
        await readProfile()
        if (!isCurrent(ticket)) return false
      }
      const currentOwner = profile.value?.user_no
      if (!nonEmptyText(currentOwner)) throw new Error('missing_owner')
      if (pinnedOwner && currentOwner !== pinnedOwner) {
        blockPage('账号已变化，请返回后重新进入')
        return false
      }
      pinnedOwner = currentOwner
      if (inFlightRole) {
        await inFlightRole.catch(() => {})
        if (!isCurrent(ticket)) return false
      }
      const rolePromise = readSessionRole()
      inFlightRole = rolePromise
      let freshRole
      try {
        freshRole = await rolePromise
      } finally {
        if (inFlightRole === rolePromise) inFlightRole = null
      }
      if (!isCurrent(ticket)) return false
      if (!freshRole || !['user', 'staff'].includes(freshRole.role)) {
        blockPage('身份信息异常，请返回后重新进入')
        return false
      }
      if (pinnedRoleName && freshRole.role !== pinnedRoleName) {
        blockPage('当前身份已变化，请返回后重新进入')
        return false
      }
      pinnedRoleName = freshRole.role
      const rawCheck = await readAccountCancellationCheck(freshRole)
      if (!isCurrent(ticket)) return false
      if (profile.value?.user_no !== pinnedOwner || freshRole.role !== pinnedRoleName) {
        blockPage('账号或身份已变化，请返回后重新进入')
        return false
      }
      activeRole = freshRole
      ownerSummary.value = buildOwnerSummary(profile.value, freshRole.role)
      check.value = projectCheck(rawCheck)
      if (manual) {
        notice.value = '已重新核对最新注销条件。'
        noticeTone.value = 'info'
      }
      return true
    } catch (error) {
      if (ticket !== epoch || !visible.value || unloaded) return false
      if (!allowed()) return false
      if (isRoleOrAccessFatal(error)) {
        blockPage(error?.code === 'account_disabled' ? '当前账号已停用' : '身份或访问权限已变化，请返回后重新进入')
        return false
      }
      failed.value = true
      clearPrivateState()
      return false
    } finally {
      if (ticket === epoch) loading.value = false
    }
  }

  function refresh(manual = true) {
    if (busy.value) return false
    return load(manual)
  }

  async function startPreview() {
    if (!canView.value || !activeRole || !check.value?.canPreview || previewView.value || busy.value) return false
    const roleRef = activeRole
    const ticket = epoch
    const op = ++opSeq
    previewing.value = true
    selectionHint.value = ''
    notice.value = ''
    noticeTone.value = ''
    try {
      const raw = await previewAccountCancellation(roleRef)
      if (op !== opSeq || !isCurrent(ticket) || activeRole !== roleRef) return false
      if (!raw || raw.submitted !== false || raw.waived !== false ||
          raw.can_withdraw !== false || raw.selection_checked !== false) {
        throw new Error('preview_unverified')
      }
      check.value = projectCheck(raw.check)
      selectedCouponIds.value = []
      pointsChecked.value = false
      if (raw.next_step === 'review_benefits') {
        rawPreviewDisplay = raw
        previewView.value = projectPreviewView(raw, false)
        notice.value = '已展开待核对免费权益清单。请逐项勾选后点击「核对权益」，本操作不会提交注销或放弃权益。'
        noticeTone.value = 'info'
      } else {
        rawPreviewDisplay = null
        previewView.value = null
        if (raw.next_step === 'progress') {
          notice.value = '已更新最新状态：当前已有处理中或待复核的注销申请，暂不可核对免费权益。'
        } else if (raw.next_step === 'resolve') {
          notice.value = '已更新最新状态：当前尚有待处理事项，请处理完结后再核对免费权益。'
        } else if (raw.next_step === 'support') {
          notice.value = '已更新最新状态：存在需人工核实事项，暂不可核对免费权益，请联系客服。'
        } else {
          notice.value = '已更新最新状态：当前暂无待核对的免费优惠券或可用积分，本页不支持提交注销申请。'
        }
        noticeTone.value = 'warning'
      }
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded) return false
      if (!allowed()) return false
      rawPreviewDisplay = null
      previewView.value = null
      selectedCouponIds.value = []
      pointsChecked.value = false
      if (isRoleOrAccessFatal(error)) {
        blockPage('身份或访问权限已变化，请返回后重新进入')
        return false
      }
      notice.value = error?.code === 'confirmation_required'
        ? '登录状态已刷新，未自动重发本次请求，请点击「重新检查」后再试。'
        : '免费权益明细暂时无法核实，请点击「重新检查」后重试。'
      noticeTone.value = 'warning'
      return false
    } finally {
      if (op === opSeq) previewing.value = false
    }
  }

  function toggleCoupon(id) {
    if (!canView.value || !previewView.value?.canConfirm || busy.value) return false
    const coupons = previewView.value.coupons
    if (!coupons.some(coupon => coupon.id === id)) return false
    const nextSet = new Set(selectedCouponIds.value)
    if (nextSet.has(id)) nextSet.delete(id)
    else nextSet.add(id)
    selectedCouponIds.value = coupons.filter(coupon => nextSet.has(coupon.id)).map(coupon => coupon.id)
    selectionHint.value = ''
    return true
  }

  function togglePoints() {
    if (!canView.value || !previewView.value?.canConfirm || !(previewView.value.points > 0) || busy.value) return false
    pointsChecked.value = !pointsChecked.value
    selectionHint.value = ''
    return true
  }

  function toggleAllBenefits() {
    if (!canView.value || !previewView.value?.canConfirm || busy.value) return false
    const view = previewView.value
    if (canConfirmNow.value) {
      selectedCouponIds.value = []
      pointsChecked.value = false
    } else {
      selectedCouponIds.value = view.coupons.map(coupon => coupon.id)
      pointsChecked.value = view.points > 0
    }
    selectionHint.value = ''
    return true
  }

  async function confirmBenefits() {
    if (!canView.value || !activeRole || !rawPreviewDisplay || !previewView.value?.canConfirm || busy.value) return false
    const expectedIds = rawPreviewDisplay.free_coupons.map(coupon => coupon.id)
    const expectedPoints = rawPreviewDisplay.check.benefits.available_points
    const selectedSet = new Set(selectedCouponIds.value)
    const allCouponsSelected = expectedIds.length === selectedSet.size &&
      expectedIds.every(id => selectedSet.has(id))
    const pointsOk = expectedPoints === 0 || pointsChecked.value === true
    if (!allCouponsSelected || !pointsOk) {
      selectionHint.value = '请先逐项勾选全部免费优惠券与可用积分，再点击「核对权益」。'
      return false
    }
    const selection = { coupon_ids: expectedIds.slice(), points: expectedPoints }
    const roleRef = activeRole
    const displayRef = rawPreviewDisplay
    const ticket = epoch
    const op = ++opSeq
    rawPreviewDisplay = null
    confirming.value = true
    selectionHint.value = ''
    notice.value = ''
    noticeTone.value = ''
    try {
      const confirmed = await confirmAccountCancellationBenefits(roleRef, displayRef, selection)
      if (op !== opSeq || !isCurrent(ticket) || activeRole !== roleRef) return false
      if (!confirmed || confirmed.selection_checked !== true || confirmed.submitted !== false ||
          confirmed.waived !== false || confirmed.can_withdraw !== false ||
          confirmed.next_step !== 'unavailable' ||
          confirmed.check?.benefits?.available_points !== selection.points ||
          !Array.isArray(confirmed.free_coupons) ||
          confirmed.free_coupons.length !== selection.coupon_ids.length ||
          !confirmed.free_coupons.every((coupon, index) => coupon.id === selection.coupon_ids[index])) {
        throw new Error('confirm_unverified')
      }
      check.value = projectCheck(confirmed.check)
      previewView.value = projectPreviewView(confirmed, true)
      notice.value = '已完成免费权益清单核对。本次核对不会提交注销申请，也不会放弃或扣除任何优惠券或积分。'
      noticeTone.value = 'success'
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded) return false
      if (!allowed()) return false
      previewView.value = null
      selectedCouponIds.value = []
      pointsChecked.value = false
      if (isRoleOrAccessFatal(error)) {
        blockPage('身份或访问权限已变化，请返回后重新进入')
        return false
      }
      if (error?.code === 'cancellation_changed') {
        notice.value = '注销条件或免费权益已变化，原核对清单已失效，请点击「重新检查」获取最新状态。'
      } else if (error?.code === 'cancellation_unavailable') {
        notice.value = '当前暂不支持核对免费权益，请点击「重新检查」查看最新状态。'
      } else if (error?.code === 'confirmation_required') {
        notice.value = '登录状态已刷新，本次核对未自动重发，请点击「重新检查」后再核对。'
      } else {
        notice.value = '免费权益核对结果未获确认，原核对清单已失效，请点击「重新检查」确认最新状态。'
      }
      noticeTone.value = 'warning'
      return false
    } finally {
      if (op === opSeq) confirming.value = false
    }
  }

  onShow(() => {
    if (unloaded) return false
    visible.value = true
    return load(false)
  })
  onHide(() => {
    visible.value = false
    clearPrivateState()
  })
  onUnload(() => {
    visible.value = false
    unloaded = true
    blockPage('页面已关闭')
  })

  return {
    check,
    ownerSummary,
    previewView,
    loading,
    failed,
    blockedReason,
    previewing,
    confirming,
    selectedCouponIds,
    pointsChecked,
    selectionHint,
    notice,
    noticeTone,
    canView,
    busy,
    canRetry,
    statusTitle,
    statusDescription,
    canPreview,
    canConfirmNow,
    refresh,
    startPreview,
    toggleCoupon,
    togglePoints,
    toggleAllBenefits,
    confirmBenefits,
  }
}
