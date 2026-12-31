import { computed, ref, shallowRef, watch } from 'vue'
import { onHide, onLoad, onReachBottom, onShow, onUnload } from '@dcloudio/uni-app'
import { readPassCardScope } from '@/request/benefit-scopes.js'
import { readPassCards } from '@/request/pass-cards.js'
import { readPassPurchases } from '@/request/pass-purchases.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { asBuyer, currentBuyerRole, demoMode, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { localTime } from '@/utils/format.js'

const CARD_STATUSES = {
  inactive: '未激活',
  active: '生效中',
  held: '已冻结',
  gifting: '赠送中',
  expired: '已过期',
  exhausted: '已用完',
  refunded: '已退卡',
}
const ENDED_CARD_STATUSES = new Set(['expired', 'exhausted', 'refunded'])

const PURCHASE_STATES = {
  reserved: '待付款',
  closed: '已关闭',
  paid: '已支付',
  retired: '已结束',
  refunded: '已退款',
  reconcile: '待核账',
}
const REFUND_STATUSES = {
  none: '无退款',
  processing: '退款处理中',
  partial: '部分退款',
  full: '全额退款',
}

const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0

function formatCents(cents) {
  const digits = String(cents).padStart(3, '0')
  return digits.slice(0, -2) + (digits.endsWith('00') ? '' : '.' + digits.slice(-2))
}

function formatIso(value) {
  if (value === null || value === undefined) return ''
  const ms = Date.parse(value)
  return Number.isFinite(ms) ? localTime(ms) : ''
}

function cardRow(item) {
  return {
    id: item.id,
    name: item.name,
    status: item.status,
    statusLabel: CARD_STATUSES[item.status],
    ended: ENDED_CARD_STATUSES.has(item.status),
    activateByLabel: formatIso(item.activate_by),
    activatedAtLabel: formatIso(item.activated_at),
    expiresAtLabel: formatIso(item.expires_at),
    periodFallback: item.status === 'inactive' ? '暂未激活' : '暂未设置期限',
    groups: item.groups.map(group => ({
      title: group.title,
      units: group.units,
      remaining: group.remaining,
    })),
  }
}

function purchaseRow(item) {
  const dueText = '¥' + formatCents(item.due)
  const paidKnown = item.paid !== null
  const paidAmount = paidKnown ? '¥' + formatCents(item.paid) : null
  const paidText = paidKnown
    ? '实付 ' + paidAmount
    : (item.state === 'reconcile' ? '实付待核实' : '暂无实付记录')
  const refundStatusLabel = REFUND_STATUSES[item.refund_status]
  const refundedAmount = '¥' + formatCents(item.refunded)
  return {
    id: item.id,
    number: item.number,
    suffix: item.number.slice(-6),
    name: item.name,
    state: item.state,
    stateLabel: PURCHASE_STATES[item.state],
    pendingTone: item.state === 'reserved' || item.state === 'reconcile',
    endedTone: item.state === 'closed' || item.state === 'retired' || item.state === 'refunded',
    createdLabel: formatIso(item.created_at) || '时间待补',
    dueAmount: dueText,
    dueText: '应付 ' + dueText,
    paidKnown,
    paidAmount,
    paidText,
    refundStatus: item.refund_status,
    refundStatusLabel,
    refundedAmount,
    refundText: item.refund_status === 'none'
      ? '无退款'
      : refundStatusLabel + ' · 已退 ' + refundedAmount,
    reconcileNote: item.state === 'reconcile' ? '付款结果待核对，请以最终核账为准' : '',
  }
}

function mergeCards(existing, incoming) {
  const seen = new Set()
  const merged = []
  for (const row of [...existing, ...incoming]) {
    if (seen.has(row.id)) continue
    seen.add(row.id)
    merged.push(row)
  }
  return merged
}

function mergePurchases(existing, incoming) {
  const seenIds = new Set()
  const seenNumbers = new Set()
  const merged = []
  for (const row of [...existing, ...incoming]) {
    if (seenIds.has(row.id) || seenNumbers.has(row.number)) continue
    seenIds.add(row.id)
    seenNumbers.add(row.number)
    merged.push(row)
  }
  return merged
}

const readers = { cards: readPassCards, purchases: readPassPurchases }
const projectors = { cards: cardRow, purchases: purchaseRow }
const mergers = { cards: mergeCards, purchases: mergePurchases }

function blankPage() {
  return { items: [], cursor: null, loading: false, loaded: false, error: '' }
}

function pageSummary(page) {
  return {
    loaded: page.loaded,
    loading: page.loading,
    hasMore: positiveInt(page.cursor),
    cursor: page.cursor,
    error: page.error,
  }
}

function mapLoadError(key, append, error) {
  if (error?.code === 'pass_card_unavailable') return '套餐卡服务暂不可用'
  if (error?.code === 'pass_purchase_unavailable') return '购卡记录暂不可用'
  if (append) return key === 'cards' ? '更多套餐卡加载失败，点击重试' : '更多记录加载失败，点击重试'
  return key === 'cards' ? '套餐卡加载失败，请重试' : '购卡记录加载失败，请重试'
}

export function useLiveCards() {
  const phase = ref('idle')
  const statusTitle = ref('')
  const statusHint = ref('')
  const tab = ref('cards')
  const expandedId = ref(null)
  const scope = shallowRef(null)
  let detailTicket = 0

  function collapse() {
    detailTicket++
    expandedId.value = scope.value = null
  }
  const pages = shallowRef({ cards: blankPage(), purchases: blankPage() })

  let visible = false
  let unloaded = false
  let generation = 0
  const tabTickets = { cards: 0, purchases: 0 }
  let owner = signedIn.value ? (profile.value?.user_no || null) : null
  let role = null
  let hadSession = false
  let verifiedRenewals = null

  function setPage(key, next) {
    pages.value = { ...pages.value, [key]: next }
  }

  function clearView() {
    generation++
    tabTickets.cards++
    tabTickets.purchases++
    pages.value = { cards: blankPage(), purchases: blankPage() }
    collapse()
  }

  function block(title = '账号或应用已变化，请返回后重新进入') {
    clearView()
    owner = null
    role = null
    phase.value = 'blocked'
    statusTitle.value = title
    statusHint.value = ''
  }

  function ensureSession(requireReady = false) {
    if (unloaded || phase.value === 'blocked') return false
    if (demoMode) {
      block('当前模式不支持读取正式套餐')
      return false
    }
    if (!isSessionAppCurrent()) {
      block('应用已切换，请返回后重新进入')
      return false
    }
    if (configurationStatus.value === 'disabled') {
      block('当前入口不可用')
      return false
    }
    if (!signedIn.value) {
      if (hadSession || owner || role) block('请返回我的页面重新登录')
      return false
    }
    if (owner && profile.value?.user_no !== owner) {
      block('账号已变化，请返回后重新进入')
      return false
    }
    if (verifiedRenewals !== null && unverifiedRenewals.value !== verifiedRenewals) {
      block('登录状态已变化，请返回后重新进入')
      return false
    }
    if (role && configurationStatus.value === 'ready' && currentBuyerRole() !== role) {
      block('身份已变化，请返回后重新进入')
      return false
    }
    if (requireReady && configurationStatus.value !== 'ready') {
      if (phase.value === 'ready') {
        clearView()
        phase.value = 'error'
        statusTitle.value = '应用状态暂未确认'
        statusHint.value = '请稍后重试'
      }
      return false
    }
    return true
  }

  function usable() {
    return visible && phase.value === 'ready' && !!owner && !!role && ensureSession(true)
  }

  watch(
    [signedIn, () => profile.value?.user_no, configurationStatus, () => isSessionAppCurrent(), () => currentBuyerRole()],
    () => {
      if (unloaded || phase.value === 'blocked') return
      if (demoMode) {
        block('当前模式不支持读取正式套餐')
        return
      }
      if (configurationStatus.value === 'disabled') {
        block('当前入口不可用')
        return
      }
      if (!isSessionAppCurrent()) {
        block('应用已切换，请返回后重新进入')
        return
      }
      if (hadSession || owner || role) {
        ensureSession(phase.value === 'ready')
      }
    },
    { flush: 'sync' },
  )

  watch(unverifiedRenewals, () => {
    if (!unloaded) block('登录状态已变化，请返回后重新进入')
  }, { flush: 'sync' })

  async function fetchTabPage(key, append, gen) {
    if (gen !== generation || !visible || tab.value !== key || phase.value !== 'ready' || !owner || !role || !ensureSession(true)) {
      return
    }
    const old = pages.value[key]
    if (old.loading) return
    if (append && (!old.loaded || !positiveInt(old.cursor))) return
    const beforeId = append ? old.cursor : null
    const ticket = ++tabTickets[key]
    setPage(key, { ...old, loading: true, error: '' })
    try {
      const page = await asBuyer(role, readers[key], beforeId)
      if (gen !== generation || ticket !== tabTickets[key] || !visible || tab.value !== key || !ensureSession(true)) {
        return
      }
      if (!page || !Array.isArray(page.items) || (page.next_before_id !== null && !positiveInt(page.next_before_id))) {
        throw new Error('invalid_page')
      }
      const incoming = page.items.map(projectors[key])
      const items = append ? mergers[key](old.items, incoming) : mergers[key]([], incoming)
      const cursor = incoming.length > 0 && positiveInt(page.next_before_id) &&
        (beforeId === null || page.next_before_id < beforeId)
        ? page.next_before_id
        : null
      setPage(key, { items, cursor, loading: false, loaded: true, error: '' })
    } catch (error) {
      if (gen !== generation || ticket !== tabTickets[key] || !visible) return
      if (error?.statusCode === 403 || error?.code === 'role_changed') return block()
      if (!ensureSession(false)) return
      if (configurationStatus.value !== 'ready') {
        ensureSession(true)
        return
      }
      const message = mapLoadError(key, append, error)
      if (append) {
        setPage(key, { ...old, loading: false, error: message })
      } else {
        setPage(key, { items: [], cursor: null, loading: false, loaded: false, error: message })
      }
    } finally {
      if (gen === generation && ticket === tabTickets[key] && pages.value[key].loading) {
        setPage(key, { ...pages.value[key], loading: false })
      }
    }
  }

  async function bootstrap() {
    if (unloaded || !visible || phase.value === 'blocked') return
    clearView()
    const gen = generation
    if (demoMode) {
      block('当前模式不支持读取正式套餐')
      return
    }
    if (!isSessionAppCurrent()) {
      block('应用已切换，请返回后重新进入')
      return
    }
    if (configurationStatus.value === 'disabled') {
      block('当前入口不可用')
      return
    }
    if (!signedIn.value) {
      if (hadSession || owner || role) {
        block('请返回我的页面重新登录')
        return
      }
      phase.value = 'guest'
      statusTitle.value = '登录后查看我的套餐'
      statusHint.value = '请返回我的页面登录后查看本人的套餐卡与购卡记录'
      return
    }
    hadSession = true
    phase.value = 'loading'
    statusTitle.value = ''
    statusHint.value = ''
    try {
      await checkAppAccess()
      if (gen !== generation || !visible) return
      if (!ensureSession(false)) return
      if (configurationStatus.value !== 'ready') throw new Error('config_not_ready')

      const needsProfile = !owner || !nonEmptyText(profile.value?.user_no) ||
        (verifiedRenewals === null && unverifiedRenewals.value > 0)
      if (needsProfile) {
        const renewalsBefore = unverifiedRenewals.value
        await readProfile()
        if (gen !== generation || !visible) return
        if (unverifiedRenewals.value !== renewalsBefore || !ensureSession(false)) {
          if (phase.value !== 'blocked') block('登录状态已变化，请返回后重新进入')
          return
        }
      }
      const userNo = profile.value?.user_no
      if (!nonEmptyText(userNo)) throw new Error('profile_unverified')
      if (owner && userNo !== owner) {
        block('账号已变化，请返回后重新进入')
        return
      }
      owner = userNo
      if (verifiedRenewals === null) verifiedRenewals = unverifiedRenewals.value

      let active = currentBuyerRole()
      if (!active) {
        const resolved = await readSessionRole()
        if (gen !== generation || !visible) return
        if (!ensureSession(false)) return
        active = currentBuyerRole()
        if (active && resolved && active !== resolved) {
          block('身份已变化，请返回后重新进入')
          return
        }
        if (active && active.role && active.role !== 'user') active = null
      }
      if (active?.role !== 'user') {
        if (role) {
          block('身份已变化，请返回后重新进入')
          return
        }
        phase.value = 'role_denied'
        statusTitle.value = '当前不是用户身份'
        statusHint.value = '请切换为用户身份后查看本人套餐卡与购卡记录'
        return
      }
      if (role && active !== role) {
        block('身份已变化，请返回后重新进入')
        return
      }
      role = active

      phase.value = 'ready'
      statusTitle.value = ''
      statusHint.value = ''
      await fetchTabPage(tab.value, false, gen)
    } catch {
      if (gen !== generation || !visible) return
      if (!ensureSession(false)) return
      phase.value = 'error'
      statusTitle.value = configurationStatus.value !== 'ready' ? '应用状态暂未确认' : '暂时无法读取'
      statusHint.value = '请稍后重试'
    }
  }

  function liveSelectTab(nextTab) {
    if (!usable() || (nextTab !== 'cards' && nextTab !== 'purchases')) return
    if (nextTab === tab.value) return
    const prev = tab.value
    tabTickets[prev]++
    if (pages.value[prev].loading) {
      setPage(prev, { ...pages.value[prev], loading: false })
    }
    collapse()
    tab.value = nextTab
    if (!pages.value[nextTab].loaded && !pages.value[nextTab].loading) {
      return fetchTabPage(nextTab, false, generation)
    }
  }

  async function liveToggleExpand(key, id) {
    if (!usable() || key !== tab.value || !positiveInt(id)) return
    if (!pages.value[key].items.some(row => row.id === id)) return
    if (expandedId.value === id) return collapse()
    collapse()
    expandedId.value = id
    if (key !== 'cards') return
    // 订单退次会恢复余额。refunded 只计购卡退款扣掉的次数。
    const ticket = detailTicket
    const current = () => ticket === detailTicket && usable()
    try {
      const detail = await asBuyer(role, readPassCardScope, id)
      if (!current()) return
      const page = pages.value.cards
      const items = page.items.map(row => row.id === id ? cardRow(detail) : row)
      setPage('cards', { ...page, items })
      scope.value = {
        term: (detail.activation === 'first' ? '首次使用激活' : '购卡时激活') + ' · 有效期 ' + detail.days + ' 天',
        groups: detail.groups.map(group => ({
          title: group.title,
          counts: '已用 ' + group.used + ' 次 · 占用 ' + group.held + ' 次 · 退款扣减 ' + group.refunded + ' 次',
          services: group.services.map(s => s.name + ' ' + s.duration_minutes + ' 分钟').join('、'),
        })),
      }
    } catch (error) {
      if (!current()) return
      if (error?.statusCode === 403 || error?.code === 'role_changed') return block()
      if (error?.statusCode === 404) return bootstrap()
      scope.value = { error: '暂时无法查看明细，请收起后重试' }
    }
  }

  function liveNextPage() {
    if (!usable()) return
    const key = tab.value
    const cur = pages.value[key]
    if (!cur.loaded || cur.loading || cur.error || !positiveInt(cur.cursor)) return
    return fetchTabPage(key, true, generation)
  }

  let opening = false
  function livePurchase(id = null) {
    if (opening || !usable()) return
    if (id !== null && (tab.value !== 'purchases' || !pages.value.purchases.items.some(row => row.id === id && row.pendingTone))) return
    opening = true
    uni.navigateTo({ url: '/pages/benefits/purchase?kind=pass' + (id === null ? '' : '&id=' + id), fail: () => {
      opening = false
      uni.showToast({ title: '暂时无法打开，请重试', icon: 'none' })
    } })
  }

  function liveLoadMore(key = tab.value) {
    if (!usable() || key !== tab.value) return
    const cur = pages.value[key]
    if (cur.loading) return
    if (!cur.loaded) return fetchTabPage(key, false, generation)
    if (!positiveInt(cur.cursor)) return
    return fetchTabPage(key, true, generation)
  }

  function liveReload() {
    if (unloaded || !visible || phase.value === 'blocked') return
    if (phase.value === 'error') return bootstrap()
  }

  // 只接受无参数，或购买页“查看购买记录”带来的 tab=purchases。
  onLoad((query = {}) => {
    const keys = query && typeof query === 'object' && !Array.isArray(query) ? Object.keys(query) : null
    if (keys?.length === 0) return
    if (keys?.length === 1 && keys[0] === 'tab' && query.tab === 'purchases') {
      tab.value = 'purchases'
      return
    }
    block('当前入口不可用')
  })
  onShow(() => {
    if (unloaded || phase.value === 'blocked') return
    opening = false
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
    owner = null
    role = null
    phase.value = 'blocked'
    statusTitle.value = '页面已关闭'
    statusHint.value = ''
  })
  onReachBottom(liveNextPage)

  return {
    liveState: phase,
    liveStatusTitle: statusTitle,
    liveStatusHint: statusHint,
    liveCanRetry: computed(() => phase.value === 'error'),
    liveTab: tab,
    liveCards: computed(() => pages.value.cards.items),
    livePurchases: computed(() => pages.value.purchases.items),
    liveExpandedId: expandedId,
    liveScope: scope,
    liveCardsPage: computed(() => pageSummary(pages.value.cards)),
    livePurchasesPage: computed(() => pageSummary(pages.value.purchases)),
    liveReload,
    liveSelectTab,
    liveToggleExpand,
    liveLoadMore,
    livePurchase,
    liveNextPage,
  }
}
