import { computed, ref, shallowRef, watch } from 'vue'
import { onHide, onReachBottom, onShow, onUnload } from '@dcloudio/uni-app'
import { readAppointments } from '@/request/appointments.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { asBuyer, currentBuyerRole, demoMode, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { localTime } from '@/utils/format.js'
import { states, payments, refunds, amount } from './display.js'

const NUMBER_PATTERN = /^\d{12}$/
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0

function formatIso(value, fallback) {
  if (value === null || value === undefined) return fallback
  const ms = Date.parse(value)
  return Number.isFinite(ms) ? localTime(ms) : fallback
}

function orderRow(item) {
  const hasAmount = item.amount_due !== null && nonNegativeInt(item.amount_due)
  const amountLabel = hasAmount ? amount(item.amount_due) : '待确定'
  return {
    id: item.id,
    no: item.number,
    name: item.service_name,
    status: states[item.status],
    dueTone: item.status === 'pending_payment' || item.status === 'pending_settlement',
    doneTone: item.status === 'completed' || item.status === 'cancelled',
    paymentLabel: payments[item.payment_status],
    refundLabel: refunds[item.refund_status],
    hasAmount,
    amountLabel,
    timeTitle: item.status === 'coordinating' ? '期望时间' : '预约时间',
    scheduledLabel: formatIso(item.scheduled_at, '待确定'),
    createdLabel: formatIso(item.created_at, '时间待补'),
  }
}

function mergeRows(existing, incoming) {
  const seenIds = new Set()
  const seenNos = new Set()
  const merged = []
  for (const row of [...existing, ...incoming]) {
    if (seenIds.has(row.id) || seenNos.has(row.no)) continue
    seenIds.add(row.id)
    seenNos.add(row.no)
    merged.push(row)
  }
  return merged
}

function notify(title) {
  if (typeof uni !== 'undefined' && typeof uni.showToast === 'function' && title) {
    uni.showToast({ title, icon: 'none' })
  }
}

export function useLiveOrders() {
  const orderStatus = ref('')
  const filterTitle = computed(() => orderStatus.value ? states[orderStatus.value] : '')
  function selectStatus(value) {
    if (!visible && ['pending_payment', 'scheduled', 'in_service', 'completed'].includes(value)) {
      orderStatus.value = value
    }
  }
  const list = shallowRef(null)
  const phase = ref('idle')
  const statusTitle = ref('')
  const statusHint = ref('')
  const loadingMore = ref(false)
  const moreError = ref('')
  let visible = false
  let unloaded = false
  let opening = false
  let generation = 0
  let loadTicket = 0
  let owner = signedIn.value ? profile.value?.user_no : null
  let role = null
  let hadSession = false
  let verifiedRenewals = null

  function sessionMatches(requireReady = false) {
    if (unloaded || demoMode || phase.value === 'blocked') return false
    if (!signedIn.value || !isSessionAppCurrent()) return false
    if (configurationStatus.value === 'disabled') return false
    if (requireReady && configurationStatus.value !== 'ready') return false
    if (owner && profile.value?.user_no !== owner) return false
    if (role && configurationStatus.value === 'ready' && currentBuyerRole() !== role) return false
    if (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals) return false
    return true
  }

  function clearView() {
    generation++
    loadTicket++
    list.value = null
    loadingMore.value = false
    moreError.value = ''
    opening = false
  }

  function block(title = '账号或应用已变化，请返回后重新进入') {
    clearView()
    phase.value = 'blocked'
    statusTitle.value = title
    statusHint.value = ''
  }

  function isActive() {
    return visible && phase.value === 'ready' && !!owner && !!role && sessionMatches(true)
  }

  watch([signedIn, () => profile.value?.user_no, configurationStatus, () => isSessionAppCurrent(), () => currentBuyerRole()], () => {
    if (unloaded || phase.value === 'blocked') return
    if (demoMode || configurationStatus.value === 'disabled' || !isSessionAppCurrent()) {
      block()
      return
    }
    if (hadSession || owner || role) {
      if (!sessionMatches(false)) {
        block()
        return
      }
      if (configurationStatus.value !== 'ready' && (phase.value === 'ready' || loadingMore.value)) {
        loadTicket++
        loadingMore.value = false
      }
    }
  }, { flush: 'sync' })

  watch(unverifiedRenewals, () => {
    if (!unloaded && (hadSession || owner || role || phase.value === 'loading' || phase.value === 'ready')) {
      block()
    }
  }, { flush: 'sync' })

  async function fetchPage(append, gen) {
    if (gen !== generation || !visible || !sessionMatches(true) || !owner || !role) return
    if (append && (!list.value || !list.value.next || loadingMore.value)) return
    const beforeId = append ? list.value.next : null
    if (append && !positiveInt(beforeId)) return
    const ticket = ++loadTicket
    if (append) {
      loadingMore.value = true
      moreError.value = ''
    } else {
      phase.value = 'loading'
      statusTitle.value = ''
      statusHint.value = ''
      moreError.value = ''
    }
    try {
      const page = await asBuyer(role, readAppointments, beforeId, orderStatus.value)
      if (gen !== generation || ticket !== loadTicket || !visible || !sessionMatches(true)) return
      if (!page || !Array.isArray(page.items) || (page.next_before_id !== null && !positiveInt(page.next_before_id))) {
        throw new Error('invalid_page')
      }
      const incoming = page.items.map(orderRow)
      const items = append ? mergeRows(list.value?.items || [], incoming) : mergeRows([], incoming)
      const next = incoming.length > 0 && positiveInt(page.next_before_id) &&
        (beforeId === null || page.next_before_id < beforeId)
        ? page.next_before_id
        : null
      list.value = { items, next }
      phase.value = 'ready'
      statusTitle.value = ''
      statusHint.value = ''
      moreError.value = ''
    } catch {
      if (gen !== generation || ticket !== loadTicket || !visible) return
      if (!sessionMatches(false)) return block()
      if (append) {
        moreError.value = '更多订单加载失败'
      } else {
        list.value = null
        phase.value = 'error'
        statusTitle.value = '订单加载失败'
        statusHint.value = '请稍后重试'
      }
    } finally {
      if (ticket === loadTicket) loadingMore.value = false
    }
  }

  async function bootstrap() {
    if (unloaded || !visible || phase.value === 'blocked') return
    clearView()
    const gen = generation
    if (demoMode) {
      block('当前模式不支持读取正式订单')
      return
    }
    if (!isSessionAppCurrent() || configurationStatus.value === 'disabled') {
      block()
      return
    }
    if (!signedIn.value) {
      if (hadSession || owner || role) {
        block()
        return
      }
      phase.value = 'guest'
      statusTitle.value = '登录后查看订单'
      statusHint.value = '请先登录当前账号后再查看本人预约订单'
      return
    }
    hadSession = true
    phase.value = 'loading'
    statusTitle.value = ''
    statusHint.value = ''
    try {
      await checkAppAccess()
      if (gen !== generation || !visible) return
      if (!sessionMatches(false)) return block()
      if (configurationStatus.value !== 'ready') throw new Error('config_not_ready')

      const needsProfile = !owner || !nonEmptyText(profile.value?.user_no) ||
        (verifiedRenewals === null && unverifiedRenewals.value > 0)
      if (needsProfile) {
        const renewalsBefore = unverifiedRenewals.value
        await readProfile()
        if (gen !== generation || !visible) return
        if (unverifiedRenewals.value !== renewalsBefore || !sessionMatches(false)) return block()
      }
      const userNo = profile.value?.user_no
      if (!nonEmptyText(userNo)) throw new Error('profile_unverified')
      if (owner && userNo !== owner) return block()
      owner = userNo
      if (verifiedRenewals === null) verifiedRenewals = unverifiedRenewals.value

      let active = currentBuyerRole()
      if (!active) {
        await readSessionRole()
        if (gen !== generation || !visible) return
        if (!sessionMatches(false)) return block()
        active = currentBuyerRole()
      }
      if (!active) {
        if (role) return block()
        phase.value = 'role_denied'
        statusTitle.value = '当前不是用户身份'
        statusHint.value = '请切换为用户身份后查看本人预约订单'
        return
      }
      if (role && active !== role) return block()
      role = active

      await fetchPage(false, gen)
    } catch {
      if (gen !== generation || !visible) return
      if (!sessionMatches(false)) return block()
      list.value = null
      phase.value = 'error'
      statusTitle.value = '订单加载失败'
      statusHint.value = '暂时无法确认账号或订单信息，请稍后重试'
    }
  }

  const rows = computed(() => list.value?.items || [])
  const more = computed(() => !!list.value?.next)
  const canRetry = computed(() => phase.value === 'error')

  function nextPage() {
    if (isActive() && more.value && !loadingMore.value && !moreError.value) return fetchPage(true, generation)
  }

  function retryMore() {
    if (isActive() && more.value && !loadingMore.value) return fetchPage(true, generation)
  }

  function retry() {
    if (phase.value === 'error') return bootstrap()
  }

  function refresh() {
    if (!unloaded && visible && phase.value !== 'blocked') return bootstrap()
  }

  function visit(row) {
    if (opening || !isActive()) return
    const no = row?.no
    if (typeof no !== 'string' || !NUMBER_PATTERN.test(no)) return
    if (!rows.value.some(item => item.no === no)) return
    opening = true
    uni.navigateTo({
      url: '/pages/orders/detail?no=' + no,
      fail() {
        opening = false
        notify('暂时无法打开，请重试')
      },
    })
  }

  onShow(() => {
    if (unloaded || phase.value === 'blocked') return
    visible = true
    return bootstrap()
  })
  onHide(() => {
    visible = false
    clearView()
    if (phase.value !== 'blocked') phase.value = 'idle'
  })
  onUnload(() => {
    unloaded = true
    visible = false
    clearView()
    if (phase.value !== 'blocked') phase.value = 'idle'
  })
  onReachBottom(nextPage)

  return {
    rows,
    selectStatus,
    filterTitle,
    state: phase,
    statusTitle,
    statusHint,
    canRetry,
    more,
    loadingMore,
    moreError,
    refresh,
    retry,
    nextPage,
    retryMore,
    visit,
  }
}
