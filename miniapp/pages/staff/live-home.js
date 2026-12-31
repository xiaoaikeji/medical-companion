import { computed, ref, shallowRef, watch } from 'vue'
import { onHide, onReachBottom, onShow, onUnload } from '@dcloudio/uni-app'
import { readStaffAppointments, readStaffInvitations } from '@/request/staff-orders.js'
import { configurationStatus, organizationProfile, pageLinks } from '@/store/app-configuration.js'
import { locationPoint } from '@/utils/location.js'
import { demoMode, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, switchSessionRole, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { localTime } from '@/utils/format.js'
import { staffMoney } from '@/utils/staff-display.js'

const BUSINESS_NUMBER = /^[0-9]{12}$/
const ROLE_VERSION = /^[a-f0-9]{64}$/
const ISO_UTC_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const MASKED_PATIENT = /^\p{L}?\uFF0A\uFF0A$/u
const PAGE_SIZE = 20
const EMPTY_LIST = Object.freeze([])
const BUYER_HOME_URL = '/pages/ucenter/index'

const STAFF_TABS = Object.freeze([
  Object.freeze({ key: 'work', label: '工作台' }),
  Object.freeze({ key: 'invitations', label: '接单' }),
  Object.freeze({ key: 'appointments', label: '服务订单' }),
  Object.freeze({ key: 'mine', label: '我的' }),
])

const MINE_LINKS = Object.freeze([
  Object.freeze({ key: 'schedule', label: '我的排班', url: '/pages/staff/schedule' }),
  Object.freeze({ key: 'leave', label: '请假与接单状态', url: '/pages/staff/leave' }),
  Object.freeze({ key: 'skills', label: '技能与偏好', url: '/pages/staff/skills' }),
  Object.freeze({ key: 'income', label: '我的收入', url: '/pages/staff/income' }),
])

// 后台配置的服务者端菜单只接受不进入用户端页面的公开目标。
function isStaffMenuLink(link, organization) {
  if (!link?.id || typeof link.name !== 'string' || !link.name.trim()) return false
  switch (link.link_type) {
    case 'none':
    case 'contact': return true
    case 'location': return !!locationPoint(organization)
    case 'webview': return typeof link.url === 'string' && /^https:\/\//i.test(link.url)
    case 'miniprogram': return !!link.params?.target_appid
    default: return false
  }
}

const ASSIGNMENT_STATUS_LABELS = Object.freeze({
  pending_confirmation: '待确认',
  scheduled: '待服务',
  in_service: '服务中',
})

const ASSIGNMENT_STATUS_TONES = Object.freeze({
  pending_confirmation: 'pending',
  scheduled: 'scheduled',
  in_service: 'active',
})

const TAB_TITLES = Object.freeze({
  work: '工作台',
  invitations: '接单',
  appointments: '服务订单',
  mine: '我的',
})

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => isRecord(record) && Object.prototype.hasOwnProperty.call(record, key)
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
const isCleanText = value => nonEmptyText(value) && !CONTROL_CHAR.test(value)
// Booking place fields may be multiline: CRLF becomes LF, and LF is the only control character kept.
const PLACE_CONTROL_CHAR = /[\u0000-\u0009\u000B-\u001F\u007F-\u009F]/
const normalizePlace = value => typeof value === 'string' ? value.replace(/\r\n/g, '\n') : value
const isBusinessNumber = value => typeof value === 'string' && BUSINESS_NUMBER.test(value)

function isTimestamp(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS.test(value)) return false
  const ms = Date.parse(value)
  return Number.isFinite(ms) && new Date(ms).toISOString() === value
}

function beijingDateKey(ms) {
  return localTime(ms).slice(0, 10)
}

function formatDateBadge(dateKey) {
  if (typeof dateKey !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(dateKey)) return ''
  return dateKey.slice(5, 7) + '月' + dateKey.slice(8, 10) + '日'
}

function formatRateBps(bps) {
  const whole = Math.floor(bps / 100)
  const frac = String(bps % 100).padStart(2, '0').replace(/0+$/, '')
  return frac ? whole + '.' + frac + '%' : whole + '%'
}

function formatCommissionNote(commission) {
  if (commission === null) return '佣金以平台核定为准'
  const parts = [
    commission.mode === 'fixed'
      ? '固定佣金'
      : '按比例 ' + formatRateBps(commission.rate_bps),
  ]
  if (commission.settle_days !== null) {
    parts.push(commission.settle_days === 0 ? '完单当日结算' : '完单后 ' + commission.settle_days + ' 天结算')
  }
  return parts.join(' · ')
}

function validateCommission(value) {
  if (value === null) return null
  if (!isRecord(value)) return undefined
  if (!hasOwn(value, 'cents') || !hasOwn(value, 'mode') || !hasOwn(value, 'rate_bps') || !hasOwn(value, 'settle_days')) {
    return undefined
  }
  if (!nonNegativeInt(value.cents)) return undefined
  if (value.settle_days !== null && !nonNegativeInt(value.settle_days)) return undefined
  if (value.mode === 'fixed') {
    if (value.rate_bps !== null) return undefined
  } else if (value.mode === 'rate') {
    if (!nonNegativeInt(value.rate_bps) || value.rate_bps > 10000) return undefined
  } else {
    return undefined
  }
  return {
    cents: value.cents,
    mode: value.mode,
    rate_bps: value.rate_bps,
    settle_days: value.settle_days,
  }
}

function isValidStaffRole(role) {
  return isRecord(role) &&
    role.role === 'staff' &&
    role.can_enter === true &&
    (role.status === 1 || role.status === 4) &&
    typeof role.role_version === 'string' &&
    ROLE_VERSION.test(role.role_version)
}

function isValidUserRole(role) {
  return isRecord(role) &&
    role.role === 'user' &&
    typeof role.role_version === 'string' &&
    ROLE_VERSION.test(role.role_version) &&
    typeof role.can_enter === 'boolean' &&
    (role.status === null || (Number.isInteger(role.status) && !Object.is(role.status, -0) && role.status >= 0 && role.status <= 4))
}

function projectBase(raw) {
  if (!isRecord(raw)) return null
  const keys = ['number', 'attempt_no', 'version', 'service', 'start_at', 'area', 'hospital']
  for (let i = 0; i < keys.length; i += 1) {
    if (!hasOwn(raw, keys[i])) return null
  }
  if (!isBusinessNumber(raw.number) || !isBusinessNumber(raw.attempt_no) || !nonNegativeInt(raw.version)) return null
  if (!isCleanText(raw.service) || !isTimestamp(raw.start_at) || !isCleanText(raw.area)) return null
  const hospital = normalizePlace(raw.hospital)
  if (hospital !== null && (!nonEmptyText(hospital) || PLACE_CONTROL_CHAR.test(hospital))) return null
  const startMs = Date.parse(raw.start_at)
  if (!Number.isFinite(startMs)) return null
  const startText = localTime(startMs)
  return {
    key: raw.number + ':' + raw.attempt_no,
    number: raw.number,
    attemptNo: raw.attempt_no,
    version: raw.version,
    service: raw.service,
    startMs,
    startDateKey: startText.slice(0, 10),
    startClock: startText.slice(11, 16),
    startText,
    area: raw.area,
    hospital,
    locationText: hospital ? raw.area + ' · ' + hospital : raw.area,
  }
}

function projectInvitationRow(raw, nowMs) {
  const base = projectBase(raw)
  if (!base) return null
  if (!hasOwn(raw, 'deadline') || !hasOwn(raw, 'patient') || !hasOwn(raw, 'commission')) return null
  if (!isTimestamp(raw.deadline) || typeof raw.patient !== 'string' || !MASKED_PATIENT.test(raw.patient)) return null
  const commission = validateCommission(raw.commission)
  if (commission === undefined) return null
  const deadlineMs = Date.parse(raw.deadline)
  if (!Number.isFinite(deadlineMs)) return null
  const deadlineText = localTime(deadlineMs)
  const expired = deadlineMs <= nowMs
  const deadlineShort = expired ? '已过截止' : '截止 ' + deadlineText.slice(5)
  const hasCommission = commission !== null
  const commissionAmountText = hasCommission ? staffMoney(commission.cents) : '待核定'
  const commissionNote = formatCommissionNote(commission)
  return Object.freeze({
    kind: 'invitation',
    ...base,
    deadlineMs,
    deadlineText,
    deadlineShort,
    expired,
    patient: raw.patient,
    hasCommission,
    commissionAmountText,
    commissionNote,
  })
}

function projectAppointmentRow(raw) {
  const base = projectBase(raw)
  if (!base) return null
  if (!hasOwn(raw, 'status') || typeof raw.status !== 'string' || !hasOwn(ASSIGNMENT_STATUS_LABELS, raw.status)) {
    return null
  }
  return Object.freeze({
    kind: 'appointment',
    ...base,
    status: raw.status,
    statusLabel: ASSIGNMENT_STATUS_LABELS[raw.status],
    statusTone: ASSIGNMENT_STATUS_TONES[raw.status],
  })
}

function projectChannelPage(kind, raw, beforeId, existingRows, nowMs) {
  if (!isRecord(raw) || !hasOwn(raw, 'items') || !hasOwn(raw, 'next_before_id')) return null
  if (!Array.isArray(raw.items) || raw.items.length > PAGE_SIZE) return null
  const nextBeforeId = raw.next_before_id
  if (nextBeforeId !== null) {
    if (!positiveInt(nextBeforeId) || raw.items.length === 0) return null
    if (beforeId !== null && nextBeforeId >= beforeId) return null
  }
  const seenNumbers = new Set()
  const seenPairs = new Set()
  for (let i = 0; i < existingRows.length; i += 1) {
    seenNumbers.add(existingRows[i].number)
    seenPairs.add(existingRows[i].key)
  }
  const items = []
  for (let i = 0; i < raw.items.length; i += 1) {
    if (!Object.prototype.hasOwnProperty.call(raw.items, i)) return null
    const row = kind === 'invitation'
      ? projectInvitationRow(raw.items[i], nowMs)
      : projectAppointmentRow(raw.items[i])
    if (!row) return null
    if (seenNumbers.has(row.number) || seenPairs.has(row.key)) return null
    seenNumbers.add(row.number)
    seenPairs.add(row.key)
    items.push(row)
  }
  return { items, nextBeforeId }
}

function isFatalAccessError(error) {
  const code = error?.code
  return error?.appDisabled === true ||
    error?.statusCode === 403 ||
    code === 'role_changed' ||
    code === 'role_unavailable' ||
    code === 'staff_unavailable' ||
    code === 'account_disabled'
}

function notify(title) {
  if (typeof uni !== 'undefined' && typeof uni.showToast === 'function' && title) {
    uni.showToast({ title, icon: 'none' })
  }
}

function scrollTopZero() {
  if (typeof uni !== 'undefined' && typeof uni.pageScrollTo === 'function') {
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
  }
}

export function useLiveStaffHome() {
  const phase = ref('idle')
  const activeTab = ref('work')
  const staffStatus = ref(null)
  const statusTitle = ref('')
  const statusHint = ref('')
  const notice = ref('')
  const noticeTone = ref('')
  const switchConfirmOpen = ref(false)
  const switchingRole = ref(false)
  const clockMs = ref(Date.now())
  const todayKey = ref(beijingDateKey(clockMs.value))

  const invitationState = ref('idle')
  const invitations = shallowRef(EMPTY_LIST)
  const invitationNextBeforeId = ref(null)
  const invitationLoadingMore = ref(false)
  const invitationError = ref('')
  const invitationMoreError = ref('')

  const appointmentState = ref('idle')
  const appointments = shallowRef(EMPTY_LIST)
  const appointmentNextBeforeId = ref(null)
  const appointmentLoadingMore = ref(false)
  const appointmentError = ref('')
  const appointmentMoreError = ref('')

  // Keep the frozen role identity token strictly outside Vue reactive proxies.
  let activeRole = null
  let boundOwner = signedIn.value && nonEmptyText(profile.value?.user_no) ? profile.value.user_no : null
  let hadSession = false
  let verifiedRenewals = null
  let visible = false
  let unloaded = false
  let permanentlyBlocked = false
  let generation = 0
  let accessPending = false
  let openingNav = false
  let pendingRoleOp = null
  let invTicket = 0
  let appTicket = 0

  function clearChannels() {
    invTicket += 1
    appTicket += 1
    invitationState.value = 'idle'
    invitations.value = EMPTY_LIST
    invitationNextBeforeId.value = null
    invitationLoadingMore.value = false
    invitationError.value = ''
    invitationMoreError.value = ''
    appointmentState.value = 'idle'
    appointments.value = EMPTY_LIST
    appointmentNextBeforeId.value = null
    appointmentLoadingMore.value = false
    appointmentError.value = ''
    appointmentMoreError.value = ''
  }

  function clearPrivateData() {
    activeRole = null
    staffStatus.value = null
    switchConfirmOpen.value = false
    openingNav = false
    notice.value = ''
    noticeTone.value = ''
    clearChannels()
  }

  function loseAccess(nextPhase, title, hint = '', { permanent = false } = {}) {
    generation += 1
    accessPending = false
    switchingRole.value = false
    if (permanent) permanentlyBlocked = true
    clearPrivateData()
    phase.value = nextPhase
    statusTitle.value = title
    statusHint.value = hint
  }

  function sessionMatches(requireReady = false) {
    if (unloaded || permanentlyBlocked || demoMode) return false
    if (!isSessionAppCurrent()) return false
    if (configurationStatus.value === 'disabled') return false
    if (!signedIn.value) return false
    if (requireReady && configurationStatus.value !== 'ready') return false
    if (boundOwner && profile.value?.user_no !== boundOwner) return false
    if (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals) return false
    return true
  }

  function isActiveStaff(expectedGen = generation, expectedRole = activeRole, expectedVersion = activeRole?.role_version) {
    return visible &&
      expectedGen === generation &&
      phase.value === 'ready' &&
      !!expectedRole &&
      expectedRole === activeRole &&
      isValidStaffRole(activeRole) &&
      activeRole.role_version === expectedVersion &&
      !!boundOwner &&
      sessionMatches(true)
  }

  function handleAccessLossError(error) {
    if (error?.appDisabled === true || configurationStatus.value === 'disabled') {
      return loseAccess('disabled', '当前小程序已暂停服务', '暂时无法进入服务人员工作台。', { permanent: true })
    }
    if (!isSessionAppCurrent()) {
      return loseAccess('blocked', '应用已切换', '请重新打开当前小程序后再进入工作台。', { permanent: true })
    }
    if (!signedIn.value || error?.code === 'account_disabled') {
      return loseAccess('blocked', '登录状态已失效', '请返回“我的”页面重新登录。', { permanent: true })
    }
    if (boundOwner && profile.value?.user_no !== boundOwner) {
      return loseAccess('blocked', '登录账号已变化', '请返回“我的”页面确认当前账号。', { permanent: true })
    }
    if (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals) {
      return loseAccess('blocked', '登录状态已更新', '请返回“我的”页面重新进入工作台。', { permanent: true })
    }
    if (error?.code === 'role_changed') {
      return loseAccess('role_changed', '当前身份已变化', '请重新核对当前身份或返回“我的”页面。')
    }
    return loseAccess('denied', '当前暂无服务人员工作台权限', '请返回“我的”页面确认身份状态。')
  }

  function relaunchToBuyer() {
    if (typeof uni === 'undefined' || typeof uni.reLaunch !== 'function') {
      notify('请手动返回“我的”页面')
      return false
    }
    uni.reLaunch({
      url: BUYER_HOME_URL,
      fail() {
        notify('页面跳转失败，请重试')
      },
    })
    return true
  }

  watch(
    [signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals, () => isSessionAppCurrent()],
    () => {
      if (unloaded || permanentlyBlocked) return
      if (demoMode) {
        if (phase.value !== 'blocked') {
          loseAccess('blocked', '当前模式不支持工作台', '请在正式接口环境中打开服务人员工作台。', { permanent: true })
        }
        return
      }
      if (!isSessionAppCurrent()) {
        loseAccess('blocked', '应用已切换', '请重新打开当前小程序后再进入工作台。', { permanent: true })
        return
      }
      if (configurationStatus.value === 'disabled') {
        loseAccess('disabled', '当前小程序已暂停服务', '暂时无法进入服务人员工作台。', { permanent: true })
        return
      }
      if (hadSession || boundOwner || activeRole) {
        if (!signedIn.value) {
          loseAccess('blocked', '登录状态已失效', '请返回“我的”页面重新登录。', { permanent: true })
          return
        }
        if (boundOwner && profile.value?.user_no !== boundOwner) {
          loseAccess('blocked', '登录账号已变化', '请返回“我的”页面确认当前账号。', { permanent: true })
          return
        }
        if (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals) {
          loseAccess('blocked', '登录状态已更新', '请返回“我的”页面重新进入工作台。', { permanent: true })
          return
        }
        if (!accessPending && configurationStatus.value !== 'ready' && (phase.value === 'ready' || switchingRole.value)) {
          loseAccess('error', '暂时无法确认应用状态', '请重新加载后再查看工作台。')
        }
      }
    },
    { flush: 'sync' },
  )

  async function runRoleOp(factory) {
    const op = Promise.resolve().then(factory)
    pendingRoleOp = op
    try {
      return await op
    } finally {
      if (pendingRoleOp === op) pendingRoleOp = null
    }
  }

  async function waitForPriorRoleOp(gen) {
    if (!pendingRoleOp) return true
    await pendingRoleOp.catch(() => {})
    if (gen !== generation || !visible || !sessionMatches(true)) return false
    return true
  }

  async function fetchChannel(kind, append, gen, roleSnapshot) {
    const isInvite = kind === 'invitation'
    const roleVersion = roleSnapshot.role_version
    if (!isActiveStaff(gen, roleSnapshot, roleVersion) || switchingRole.value) return
    const nextRef = isInvite ? invitationNextBeforeId : appointmentNextBeforeId
    const loadingMoreRef = isInvite ? invitationLoadingMore : appointmentLoadingMore
    const stateRef = isInvite ? invitationState : appointmentState
    const rowsRef = isInvite ? invitations : appointments
    const errorRef = isInvite ? invitationError : appointmentError
    const moreErrorRef = isInvite ? invitationMoreError : appointmentMoreError

    if (append) {
      if (stateRef.value !== 'ready' || loadingMoreRef.value || !positiveInt(nextRef.value)) return
    }
    const beforeId = append ? nextRef.value : null
    if (append && !positiveInt(beforeId)) return

    const ticket = isInvite ? ++invTicket : ++appTicket
    const isTicketCurrent = () => (isInvite ? ticket === invTicket : ticket === appTicket)

    if (append) {
      loadingMoreRef.value = true
      moreErrorRef.value = ''
    } else {
      stateRef.value = 'loading'
      rowsRef.value = EMPTY_LIST
      nextRef.value = null
      loadingMoreRef.value = false
      errorRef.value = ''
      moreErrorRef.value = ''
    }

    try {
      const reader = isInvite ? readStaffInvitations : readStaffAppointments
      const raw = await reader(roleSnapshot, beforeId)
      if (!isTicketCurrent() || !isActiveStaff(gen, roleSnapshot, roleVersion)) return
      const nowMs = Date.now()
      const existing = append ? rowsRef.value : EMPTY_LIST
      const projected = projectChannelPage(kind, raw, beforeId, existing, nowMs)
      if (!projected) throw new Error('invalid_page')
      clockMs.value = nowMs
      todayKey.value = beijingDateKey(nowMs)
      rowsRef.value = Object.freeze(append ? existing.concat(projected.items) : projected.items)
      nextRef.value = projected.nextBeforeId
      stateRef.value = 'ready'
      errorRef.value = ''
      moreErrorRef.value = ''
    } catch (error) {
      if (!isTicketCurrent() || gen !== generation || !visible) return
      if (!sessionMatches(true) || isFatalAccessError(error)) {
        handleAccessLossError(error)
        return
      }
      if (!isActiveStaff(gen, roleSnapshot, roleVersion)) return
      if (append) {
        moreErrorRef.value = isInvite ? '更多邀请加载失败，点此重试' : '更多服务订单加载失败，点此重试'
      } else {
        rowsRef.value = EMPTY_LIST
        nextRef.value = null
        stateRef.value = 'error'
        errorRef.value = isInvite ? '邀请列表加载失败，请重试' : '服务订单加载失败，请重试'
      }
    } finally {
      if (isTicketCurrent()) loadingMoreRef.value = false
    }
  }

  async function bootstrap({ fromUncertainty = false } = {}) {
    if (unloaded || permanentlyBlocked || !visible) return
    generation += 1
    const gen = generation
    accessPending = false
    switchingRole.value = false
    clearPrivateData()

    if (demoMode) {
      loseAccess('blocked', '当前模式不支持工作台', '请在正式接口环境中打开服务人员工作台。', { permanent: true })
      return
    }
    if (!isSessionAppCurrent()) {
      loseAccess('blocked', '应用已切换', '请重新打开当前小程序后再进入工作台。', { permanent: true })
      return
    }
    if (configurationStatus.value === 'disabled') {
      loseAccess('disabled', '当前小程序已暂停服务', '暂时无法进入服务人员工作台。', { permanent: true })
      return
    }
    if (!signedIn.value) {
      if (hadSession || boundOwner) {
        loseAccess('blocked', '登录状态已失效', '请返回“我的”页面重新登录。', { permanent: true })
      } else {
        phase.value = 'guest'
        statusTitle.value = '请先登录'
        statusHint.value = '登录后请从“我的”页面进入服务人员工作台。'
      }
      return
    }

    hadSession = true
    phase.value = 'loading'
    statusTitle.value = ''
    statusHint.value = ''
    accessPending = true
    const renewalsAtStart = unverifiedRenewals.value

    try {
      await checkAppAccess()
      if (gen !== generation || !visible) return
      accessPending = false

      if (!isSessionAppCurrent()) {
        return loseAccess('blocked', '应用已切换', '请重新打开当前小程序后再进入工作台。', { permanent: true })
      }
      if (configurationStatus.value === 'disabled') {
        return loseAccess('disabled', '当前小程序已暂停服务', '暂时无法进入服务人员工作台。', { permanent: true })
      }
      if (!signedIn.value) {
        return loseAccess('blocked', '登录状态已失效', '请返回“我的”页面重新登录。', { permanent: true })
      }
      if (configurationStatus.value !== 'ready') {
        throw new Error('config_not_ready')
      }
      if (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals) {
        return loseAccess('blocked', '登录状态已更新', '请返回“我的”页面重新进入工作台。', { permanent: true })
      }
      if (unverifiedRenewals.value !== renewalsAtStart) {
        return loseAccess('blocked', '登录状态已更新', '请返回“我的”页面重新进入工作台。', { permanent: true })
      }

      const needsProfile = !nonEmptyText(profile.value?.user_no) ||
        (verifiedRenewals === null && unverifiedRenewals.value > 0)
      if (needsProfile) {
        const beforeProfileRenewals = unverifiedRenewals.value
        await readProfile()
        if (gen !== generation || !visible) return
        if (unverifiedRenewals.value !== beforeProfileRenewals || !sessionMatches(true)) {
          return handleAccessLossError(null)
        }
      }

      const userNo = profile.value?.user_no
      if (!nonEmptyText(userNo)) throw new Error('profile_missing')
      if (boundOwner && userNo !== boundOwner) {
        return loseAccess('blocked', '登录账号已变化', '请返回“我的”页面确认当前账号。', { permanent: true })
      }
      boundOwner = userNo
      if (verifiedRenewals === null) verifiedRenewals = unverifiedRenewals.value

      const readyForRole = await waitForPriorRoleOp(gen)
      if (!readyForRole) return

      const roleSnapshot = await runRoleOp(() => readSessionRole())
      if (gen !== generation || !visible) return
      if (!sessionMatches(true)) return handleAccessLossError(null)

      if (isValidUserRole(roleSnapshot)) {
        loseAccess(
          'user_role',
          '当前为用户身份',
          '如需进入服务人员工作台，请返回“我的”页面手动切换身份。',
        )
        if (fromUncertainty) relaunchToBuyer()
        return
      }
      if (!isValidStaffRole(roleSnapshot)) {
        loseAccess(
          'denied',
          '当前暂无服务人员工作台权限',
          '仅可接单或休息中的服务人员可进入工作台，请返回“我的”页面核对。',
        )
        return
      }

      activeRole = roleSnapshot
      staffStatus.value = roleSnapshot.status
      const nowMs = Date.now()
      clockMs.value = nowMs
      todayKey.value = beijingDateKey(nowMs)
      phase.value = 'ready'
      statusTitle.value = ''
      statusHint.value = ''

      await Promise.all([
        fetchChannel('invitation', false, gen, roleSnapshot),
        fetchChannel('appointment', false, gen, roleSnapshot),
      ])
    } catch (error) {
      if (gen !== generation || !visible) return
      accessPending = false
      if (isFatalAccessError(error) || !sessionMatches(false)) {
        handleAccessLossError(error)
        return
      }
      clearPrivateData()
      if (fromUncertainty) {
        phase.value = 'switch_uncertain'
        statusTitle.value = '切换结果待核实'
        statusHint.value = '暂时无法确认当前身份，未自动重试切换。请稍后重新核对或返回“我的”页面。'
      } else {
        phase.value = 'error'
        statusTitle.value = '工作台加载失败'
        statusHint.value = '暂时无法确认账号或身份状态，请稍后重试。'
      }
    } finally {
      if (gen === generation) accessPending = false
    }
  }

  function loadMoreInvitations() {
    if (!isActiveStaff() || switchingRole.value || invitationState.value !== 'ready') return
    if (invitationLoadingMore.value || invitationMoreError.value || !positiveInt(invitationNextBeforeId.value)) return
    return fetchChannel('invitation', true, generation, activeRole)
  }

  function retryMoreInvitations() {
    if (!isActiveStaff() || switchingRole.value || invitationState.value !== 'ready') return
    if (invitationLoadingMore.value || !positiveInt(invitationNextBeforeId.value)) return
    return fetchChannel('invitation', true, generation, activeRole)
  }

  function retryInvitations() {
    if (!isActiveStaff() || switchingRole.value) return
    return fetchChannel('invitation', false, generation, activeRole)
  }

  function loadMoreAppointments() {
    if (!isActiveStaff() || switchingRole.value || appointmentState.value !== 'ready') return
    if (appointmentLoadingMore.value || appointmentMoreError.value || !positiveInt(appointmentNextBeforeId.value)) return
    return fetchChannel('appointment', true, generation, activeRole)
  }

  function retryMoreAppointments() {
    if (!isActiveStaff() || switchingRole.value || appointmentState.value !== 'ready') return
    if (appointmentLoadingMore.value || !positiveInt(appointmentNextBeforeId.value)) return
    return fetchChannel('appointment', true, generation, activeRole)
  }

  function retryAppointments() {
    if (!isActiveStaff() || switchingRole.value) return
    return fetchChannel('appointment', false, generation, activeRole)
  }

  function selectTab(key) {
    if (!isActiveStaff() || !STAFF_TABS.some(tab => tab.key === key)) return
    if (activeTab.value === key) return
    activeTab.value = key
    scrollTopZero()
  }

  function openListedRow(kind, row) {
    if (!isActiveStaff() || openingNav || switchConfirmOpen.value || switchingRole.value) return false
    if (!isRecord(row) || !isBusinessNumber(row.number) || !isBusinessNumber(row.attemptNo)) return false
    if (!nonNegativeInt(row.version)) return false
    const list = kind === 'invitation' ? invitations.value : appointments.value
    const matched = list.find(item =>
      item.kind === kind &&
      item.number === row.number &&
      item.attemptNo === row.attemptNo &&
      item.version === row.version,
    )
    if (!matched) return false
    const gen = generation
    openingNav = true
    const url = '/pages/staff/detail?kind=' + kind + '&no=' + matched.number + '&attempt=' + matched.attemptNo
    uni.navigateTo({
      url,
      fail() {
        if (gen !== generation) return
        openingNav = false
        notify('暂时无法打开详情，请重试')
      },
    })
    return true
  }

  function openInvitation(row) {
    return openListedRow('invitation', row)
  }

  function openAppointment(row) {
    return openListedRow('appointment', row)
  }

  function openMineLink(url) {
    if (!isActiveStaff() || openingNav || switchConfirmOpen.value || switchingRole.value) return false
    if (!MINE_LINKS.some(link => link.url === url)) return false
    const gen = generation
    openingNav = true
    uni.navigateTo({
      url,
      fail() {
        if (gen !== generation) return
        openingNav = false
        notify('暂时无法打开，请重试')
      },
    })
    return true
  }

  function requestSwitchBack() {
    if (!isActiveStaff() || switchingRole.value || switchConfirmOpen.value) return false
    switchConfirmOpen.value = true
    return true
  }

  function cancelSwitchBack() {
    if (switchingRole.value) return false
    switchConfirmOpen.value = false
    return true
  }

  async function confirmSwitchBack() {
    if (!switchConfirmOpen.value || switchingRole.value || !isActiveStaff()) return false
    const gen = generation
    const roleSnapshot = activeRole
    const roleVersion = roleSnapshot.role_version
    switchConfirmOpen.value = false
    switchingRole.value = true
    // Stop in-flight list reads before changing identity.
    invTicket += 1
    appTicket += 1

    try {
      const nextRole = await runRoleOp(() => switchSessionRole(roleSnapshot, 'user'))
      if (gen !== generation || !visible) return false
      if (!isValidUserRole(nextRole) || nextRole.role_version === roleVersion) {
        throw new Error('switch_unconfirmed')
      }
      loseAccess(
        'user_role',
        '已切回用户端',
        '正在返回“我的”页面。',
      )
      relaunchToBuyer()
      return true
    } catch (error) {
      if (gen !== generation || !visible) return false
      if (error?.appDisabled === true || configurationStatus.value === 'disabled' ||
          !isSessionAppCurrent() || !signedIn.value || error?.code === 'account_disabled' ||
          (boundOwner && profile.value?.user_no !== boundOwner) ||
          (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals)) {
        handleAccessLossError(error)
        return false
      }
      // Ambiguous or failed write: clear private rows immediately and verify via read-only query.
      // Never auto-retry switchSessionRole.
      clearPrivateData()
      try {
        const queried = await runRoleOp(() => readSessionRole())
        if (gen !== generation || !visible) return false
        if (!sessionMatches(true)) {
          handleAccessLossError(null)
          return false
        }
        if (isValidUserRole(queried)) {
          loseAccess(
            'user_role',
            '已切回用户端',
            '已核对当前为用户身份，正在返回“我的”页面。',
          )
          relaunchToBuyer()
          return true
        }
        if (isValidStaffRole(queried)) {
          activeRole = queried
          staffStatus.value = queried.status
          const nowMs = Date.now()
          clockMs.value = nowMs
          todayKey.value = beijingDateKey(nowMs)
          phase.value = 'ready'
          switchingRole.value = false
          notice.value = '未完成切换，已核对当前仍为服务人员身份。如需切回用户端，请再次手动确认。'
          noticeTone.value = 'warning'
          await Promise.all([
            fetchChannel('invitation', false, gen, queried),
            fetchChannel('appointment', false, gen, queried),
          ])
          return false
        }
        loseAccess('denied', '当前暂无服务人员工作台权限', '请返回“我的”页面核对身份状态。')
        return false
      } catch (queryError) {
        if (gen !== generation || !visible) return false
        if (isFatalAccessError(queryError) || !sessionMatches(false)) {
          handleAccessLossError(queryError)
          return false
        }
        loseAccess(
          'switch_uncertain',
          '切换结果待核实',
          '暂时无法确认当前身份，未自动重试切换。请稍后重新核对或返回“我的”页面。',
        )
        return false
      }
    } finally {
      if (gen === generation) switchingRole.value = false
    }
  }

  function recoverToBuyer() {
    clearPrivateData()
    return relaunchToBuyer()
  }

  function retry() {
    if (unloaded || permanentlyBlocked || !visible) return
    if (phase.value === 'switch_uncertain') return bootstrap({ fromUncertainty: true })
    if (phase.value === 'error' || phase.value === 'role_changed') return bootstrap()
  }

  function refresh() {
    if (unloaded || permanentlyBlocked || !visible || switchingRole.value) return
    return bootstrap()
  }

  const canView = computed(() => phase.value === 'ready' && [1, 4].includes(staffStatus.value))
  const isResting = computed(() => staffStatus.value === 4)
  const staffLinks = computed(() => {
    if (!canView.value || !sessionMatches(true)) return EMPTY_LIST
    const menu = pageLinks.value?.staff_menu
    return Array.isArray(menu) ? menu.filter(link => isStaffMenuLink(link, organizationProfile.value)) : EMPTY_LIST
  })
  const statusLabel = computed(() => staffStatus.value === 4 ? '休息中' : staffStatus.value === 1 ? '接单中' : '')
  const statusSubtext = computed(() =>
    staffStatus.value === 4
      ? '暂停接新单 · 可查看当前邀请与服务单'
      : '',
  )
  const displayName = computed(() => {
    const raw = profile.value?.display_name || profile.value?.nickname
    return isCleanText(raw) ? raw : '服务人员'
  })
  const avatarUrl = computed(() => {
    const raw = profile.value?.avatar_url
    return typeof raw === 'string' && /^https:\/\//i.test(raw) ? raw : ''
  })
  const headerTitle = computed(() => canView.value ? (TAB_TITLES[activeTab.value] || '工作台') : '工作台')
  const hasMoreInvitations = computed(() => positiveInt(invitationNextBeforeId.value))
  const hasMoreAppointments = computed(() => positiveInt(appointmentNextBeforeId.value))

  const todayAppointments = computed(() => {
    if (appointmentState.value !== 'ready') return EMPTY_LIST
    return appointments.value.filter(row => row.startDateKey === todayKey.value)
  })
  const upcomingAppointments = computed(() => {
    if (appointmentState.value !== 'ready') return EMPTY_LIST
    return appointments.value.slice(0, 3)
  })
  const invitationPreview = computed(() => {
    if (invitationState.value !== 'ready') return EMPTY_LIST
    return invitations.value.slice(0, 3)
  })
  const inServiceCount = computed(() => {
    if (appointmentState.value !== 'ready') return 0
    return appointments.value.filter(row => row.status === 'in_service').length
  })

  const summary = computed(() => {
    const invReady = invitationState.value === 'ready'
    const appReady = appointmentState.value === 'ready'
    const invCountText = invReady ? String(invitations.value.length) + (hasMoreInvitations.value ? '+' : '') : '—'
    const todayCountText = appReady ? String(todayAppointments.value.length) + (hasMoreAppointments.value ? '+' : '') : '—'
    const appCountText = appReady ? String(appointments.value.length) + (hasMoreAppointments.value ? '+' : '') : '—'
    const partial = (invReady && hasMoreInvitations.value) || (appReady && hasMoreAppointments.value)
    const invFailed = invitationState.value === 'error'
    const appFailed = appointmentState.value === 'error'
    let footnote = ''
    if (invFailed || appFailed) {
      footnote = '部分列表加载失败，仅统计已成功读取的数据。'
    } else if (partial) {
      footnote = '以上仅统计当前已加载数据，非全部总数。'
    }
    return {
      todayDateLabel: formatDateBadge(todayKey.value),
      invCountText,
      todayCountText,
      appCountText,
      inServiceCount: inServiceCount.value,
      inServiceText: appReady && inServiceCount.value > 0
        ? String(inServiceCount.value) + (hasMoreAppointments.value ? '+' : '')
        : '',
      footnote,
    }
  })

  const invitationBadge = computed(() => {
    if (invitationState.value !== 'ready' || invitations.value.length === 0) return ''
    return String(invitations.value.length) + (hasMoreInvitations.value ? '+' : '')
  })

  const statusAction = computed(() => {
    switch (phase.value) {
      case 'loading':
      case 'idle':
        return { kind: 'loading', primary: '', secondary: '' }
      case 'guest':
      case 'user_role':
        return { kind: 'lock', primary: '返回我的', secondary: '' }
      case 'denied':
        return { kind: 'lock', primary: '返回我的', secondary: '' }
      case 'role_changed':
        return { kind: 'error', primary: '重新核对', secondary: '返回我的' }
      case 'switch_uncertain':
        return { kind: 'error', primary: '重新核对身份', secondary: '返回我的' }
      case 'disabled':
        return { kind: 'pause', primary: '', secondary: '' }
      case 'blocked':
        return { kind: 'lock', primary: '返回我的', secondary: '' }
      case 'error':
      default:
        return { kind: 'error', primary: '重新加载', secondary: '返回我的' }
    }
  })

  function handleStatusPrimary() {
    if (phase.value === 'error' || phase.value === 'role_changed' || phase.value === 'switch_uncertain') {
      return retry()
    }
    if (phase.value === 'guest' || phase.value === 'user_role' || phase.value === 'denied' || phase.value === 'blocked') {
      return recoverToBuyer()
    }
  }

  function handleStatusSecondary() {
    return recoverToBuyer()
  }

  onShow(() => {
    if (unloaded || permanentlyBlocked) return
    visible = true
    return bootstrap()
  })

  onHide(() => {
    visible = false
    generation += 1
    accessPending = false
    switchingRole.value = false
    clearPrivateData()
    if (!permanentlyBlocked) phase.value = 'idle'
  })

  onUnload(() => {
    unloaded = true
    visible = false
    generation += 1
    accessPending = false
    switchingRole.value = false
    clearPrivateData()
    if (!permanentlyBlocked) phase.value = 'idle'
  })

  onReachBottom(() => {
    if (activeTab.value === 'invitations') return loadMoreInvitations()
    if (activeTab.value === 'appointments') return loadMoreAppointments()
  })

  return {
    tabs: STAFF_TABS,
    mineLinks: MINE_LINKS,
    staffLinks,
    phase,
    activeTab,
    staffStatus,
    canView,
    isResting,
    statusLabel,
    statusSubtext,
    statusTitle,
    statusHint,
    statusAction,
    displayName,
    avatarUrl,
    headerTitle,
    notice,
    noticeTone,
    switchConfirmOpen,
    switchingRole,
    summary,
    invitationBadge,
    invitationState,
    invitations,
    invitationPreview,
    invitationError,
    invitationMoreError,
    invitationLoadingMore,
    hasMoreInvitations,
    appointmentState,
    appointments,
    todayAppointments,
    upcomingAppointments,
    appointmentError,
    appointmentMoreError,
    appointmentLoadingMore,
    hasMoreAppointments,
    selectTab,
    openInvitation,
    openAppointment,
    openMineLink,
    loadMoreInvitations,
    retryMoreInvitations,
    retryInvitations,
    loadMoreAppointments,
    retryMoreAppointments,
    retryAppointments,
    requestSwitchBack,
    cancelSwitchBack,
    confirmSwitchBack,
    recoverToBuyer,
    handleStatusPrimary,
    handleStatusSecondary,
    retry,
    refresh,
  }
}
