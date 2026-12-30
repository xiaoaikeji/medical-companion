import { computed, ref, shallowRef, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { secondAppearance } from '@/store/appearance.js'
import { asBuyer, currentBuyerRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { readServiceAreas } from '@/request/areas.js'
import { readMembership } from '@/request/membership.js'
import { readMembershipPurchases } from '@/request/membership-purchases.js'
import { readMembershipBenefits, readCouponScope } from '@/request/benefit-scopes.js'
import { readPoints } from '@/request/points.js'
import { readPointBatches } from '@/request/point-batches.js'
import { readPointOperations } from '@/request/point-operations.js'
import { readCoupons, claimCoupon } from '@/request/coupons.js'
import { readCouponOffers } from '@/request/coupon-offers.js'
import { membershipView, purchaseView, operationView, batchView, dueSoon, couponView } from './display.js'

const readers = {
  fees: readMembershipPurchases, operations: readPointOperations, batches: readPointBatches,
  owned: readCoupons, offers: readCouponOffers,
}
function claimKey() {
  const part = () => Math.random().toString(36).slice(2, 12).padEnd(10, '0')
  return 'coupon_' + Date.now().toString(36) + '_' + part() + part()
}
function sameCoupon(row, item) {
  return ['id', 'name', 'scope', 'minimum', 'discount', 'points', 'starts_at', 'expires_at'].every(k => row[k] === item[k])
}
const claimErrors = {
  coupon_offer_changed: '活动已更新，请核对最新条件',
  coupon_sold_out: '本次活动的券已领完',
  coupon_claim_limit: '已达到本账号领取上限',
  coupon_claim_closed: '本次领券已结束',
  invalid_coupon_claim: '请重新核对领券活动',
}
function blankPages() {
  const pages = {}
  for (const key of [...Object.keys(readers), 'services']) {
    pages[key] = { items: [], cursor: null, loading: false, loaded: false, error: false }
  }
  return pages
}

export function useBenefits({ tab, records }) {
  const pages = shallowRef(blankPages())
  const member = shallowRef(null)
  const area = shallowRef(null)
  const points = ref(null)
  const ready = ref(false)
  const blocked = ref('')
  const failed = ref(false)
  const choice = ref(0)
  const expandedId = ref(null)
  const scopeText = ref('')
  const claiming = ref(false)
  const claimNotice = ref('')
  const review = shallowRef(null)
  // 只在原页、原身份内记住活动版本与本次意图，迟到或断网后不能自动改用新键。
  const attempts = new Map()
  const now = ref(0)
  const valid = computed(() => ready.value && signedIn.value && configurationStatus.value === 'ready')
  const status = computed(() => blocked.value || (failed.value ? '暂时无法读取，请重试' : '正在读取…'))
  const account = computed(() => valid.value ? {
    name: profile.value?.display_name || profile.value?.nickname || '微信用户',
    avatar: profile.value?.avatar_url || '',
  } : null)
  let visible = false, opening = false
  let epoch = 0, scopeRequest = 0
  let owner = profile.value?.user_no
  let role = currentBuyerRole()
  let sections = []

  function collapse() {
    scopeRequest++
    expandedId.value = null
    scopeText.value = ''
  }
  function clear() {
    epoch++
    ready.value = failed.value = opening = false
    pages.value = blankPages()
    member.value = points.value = area.value = null
    claimNotice.value = ''
    review.value = null
    sections = []
    collapse()
  }
  function stop(reason) {
    blocked.value = reason
    owner = role = null
    attempts.clear()
    clear()
  }
  function allowed() {
    if (blocked.value) return false
    if (!isSessionAppCurrent()) stop('应用已切换，请重新打开小程序')
    else if (!signedIn.value) stop('请返回我的页面重新登录')
    else if (owner && owner !== profile.value?.user_no) stop('账号已变化，请重新进入')
    else if (configurationStatus.value === 'disabled') stop('当前入口不可用')
    else if (role && configurationStatus.value === 'ready' && currentBuyerRole() !== role) stop('身份已变化，请重新进入')
    return !blocked.value
  }
  function current(ticket) {
    return visible && ticket === epoch && allowed()
  }
  function usable() {
    return visible && !opening && allowed() && valid.value
  }
  watch([signedIn, () => profile.value?.user_no, configurationStatus], allowed, { flush: 'sync' })
  watch(unverifiedRenewals, () => stop('登录状态已变化，请重新进入'), { flush: 'sync' })
  onLoad((query = {}) => {
    const key = query.tab ?? 'member'
    if (!['member', 'points', 'coupons'].includes(key) ||
        Object.keys(query).some(name => name !== 'tab' && name !== 'records') ||
        (query.records !== undefined && (key !== 'member' || query.records !== '1'))) {
      return stop('当前入口不可用')
    }
    tab.value = key
    records.value = query.records === '1'
  })
  onShow(() => {
    visible = true
    return reload()
  })
  onHide(() => { visible = false; clear() })
  onUnload(() => { visible = false; stop('页面已关闭') })

  async function reload() {
    if (!visible || !allowed()) return
    clear()
    const ticket = epoch
    try {
      await checkAppAccess()
      if (!current(ticket)) return
      if (configurationStatus.value !== 'ready') throw Error()
      if (!profile.value?.user_no || (!owner && unverifiedRenewals.value)) await readProfile()
      if (!current(ticket)) return
      owner = profile.value?.user_no
      if (!owner) throw Error()
      const buyer = currentBuyerRole() || await readSessionRole()
      if (!current(ticket)) return
      if (buyer.role !== 'user' || buyer !== currentBuyerRole()) return stop('请以用户身份重新进入')
      role = buyer
      if (records.value) sections = ['fees']
      else if (tab.value === 'member') {
        const data = await asBuyer(role, readMembership)
        if (!current(ticket)) return
        member.value = membershipView(data)
        sections = secondAppearance.value ? ['services'] : ['fees', 'services']
      } else if (tab.value === 'points') {
        const data = await asBuyer(role, readPoints)
        if (!current(ticket)) return
        points.value = data.available
        sections = ['operations', 'batches']
      } else sections = ['offers', 'owned']
      now.value = Date.now()
      ready.value = true
      await Promise.all(sections.map(more))
    } catch {
      if (current(ticket)) failed.value = true
    }
  }

  function setPage(key, page) {
    pages.value = { ...pages.value, [key]: page }
  }
  async function servicePage(cursor, ticket) {
    if (!cursor) {
      const directory = await asBuyer(role, readServiceAreas, true)
      if (!current(ticket)) return
      area.value = directory.areas.find(item => item.id === directory.id) || null
      if (!area.value) return { items: [], next_before_id: null }
    }
    const data = await asBuyer(role, readMembershipBenefits, area.value.id, cursor)
    if (current(ticket) && data.level.name !== member.value.name) return stop('会员等级已变化，请重新进入')
    return data
  }
  async function more(key) {
    if (!usable() || !sections.includes(key)) return
    const old = pages.value[key]
    if (old.loading || (old.loaded && !old.cursor)) return
    const ticket = epoch
    setPage(key, { ...old, loading: true, error: false })
    try {
      const result = key === 'services' ? await servicePage(old.cursor, ticket) : await asBuyer(role, readers[key], old.cursor)
      if (!current(ticket)) return
      setPage(key, { items: [...old.items, ...result.items], cursor: result.next_before_id,
        loading: false, loaded: true, error: false })
    } catch {
      if (current(ticket)) setPage(key, { ...old, error: true })
    }
  }

  function navigate(url) {
    opening = true
    uni.navigateTo({ url, fail: () => {
      opening = false
      uni.showToast({ title: '暂时无法打开，请重试', icon: 'none' })
    } })
  }
  function openHistory() {
    if (!usable() || tab.value !== 'member' || records.value) return
    navigate('/pages/benefits/index?tab=member&records=1')
  }
  function openPurchase(id = null) {
    if (!usable() || tab.value !== 'member') return
    if (id === null ? !member.value?.offers.length : !fees.value.some(row => row.id === id && row.action)) return
    navigate('/pages/benefits/purchase?kind=member' + (id === null ? '' : '&id=' + id))
  }
  function selectFilter(index) {
    if (!usable() || !secondAppearance.value || ![0, 1, 2].includes(index)) return
    choice.value = index
    collapse()
  }
  const fees = computed(() => pages.value.fees.items.filter(row => !secondAppearance.value || !choice.value ||
    (choice.value === 1 ? row.state === 'created' : ['active', 'ended'].includes(row.state))).map(purchaseView))
  const movements = computed(() => pages.value.operations.items.map(operationView))
  const lots = computed(() => pages.value.batches.items.map(batchView)
    .map(row => ({ ...row, soon: dueSoon(row, now.value) }))
    .filter(row => !secondAppearance.value || choice.value !== 2 || row.soon))
  const frozen = computed(() => {
    const page = pages.value.batches
    if (!page.loaded || page.cursor) return null
    const sum = page.items.reduce((total, item) => total + item.held, 0)
    return Number.isSafeInteger(sum) ? sum : null
  })
  const countText = computed(() => {
    const page = pages.value.owned
    if (!page.loaded) return '我的优惠券'
    return (page.cursor ? '已加载的券中可用 ' : '可用 ') + page.items.filter(row => row.status === 'available').length + ' 张'
  })
  const couponBlocks = computed(() => {
    const keys = secondAppearance.value ? [choice.value ? 'owned' : 'offers'] : ['offers', 'owned']
    return keys.map(key => {
      const owned = key === 'owned'
      const items = pages.value[key].items.filter(row => !owned || !secondAppearance.value ||
        ['expired', 'used', 'replaced'].includes(row.status) === (choice.value === 2))
      return { key, owned, title: owned ? '我的优惠券' : '领券中心', tickets: items.map(row => {
        const ticket = couponView(row)
        if (owned) return ticket
        const previous = attempts.get(row.id)
        const retry = previous?.version === row.version
        const action = claiming.value || review.value ? '' : !retry ? '领取' : previous.verified ? '再次领取' : '重试领取'
        return { ...ticket, version: row.version, visit: epoch, action }
      }) }
    })
  })

  async function expand(key, id) {
    if (!usable() || !sections.includes(key)) return
    const row = pages.value[key].items.find(item => item.id === id)
    if (!row) return
    const closing = expandedId.value === id
    collapse()
    if (closing) return
    expandedId.value = id
    if (key !== 'owned') return
    const ticket = epoch, request = scopeRequest
    scopeText.value = '正在读取适用范围…'
    try {
      const item = await asBuyer(role, readCouponScope, id)
      if (!current(ticket) || request !== scopeRequest) return
      if (!sameCoupon(row, item)) throw Error()
      if (item.status !== row.status) {
        const old = pages.value.owned
        setPage('owned', { ...old, items: old.items.map(c => c.id === id ? { ...row, status: item.status } : c) })
      }
      scopeText.value = item.scope === 'plans' ? '指定套餐，共 ' + item.plan_ids.length + ' 款' : item.scope_names.join('、')
    } catch {
      if (current(ticket) && request === scopeRequest) scopeText.value = '暂时无法核对适用范围，收起后可重试'
    }
  }

  async function collect(id, version, visit) {
    if (!usable() || tab.value !== 'coupons' || visit !== epoch || claiming.value || review.value ||
        (secondAppearance.value && choice.value !== 0)) return
    const offer = pages.value.offers.items.find(item => item.id === id && item.version === version)
    if (!offer) return
    const previous = attempts.get(id)
    const attempt = previous?.version === version && !previous.verified ? previous : { version, key: claimKey() }
    attempts.set(id, attempt)
    claiming.value = true
    claimNotice.value = '正在领取…'
    collapse()
    try {
      try {
        const receipt = await asBuyer(role, claimCoupon, { ...offer, owner }, attempt.key)
        if (!current(visit)) return
        review.value = { id, receipt }
        claimNotice.value = '正在核对领取结果…'
      } catch (error) {
        if (!current(visit)) return
        const known = Object.prototype.hasOwnProperty.call(claimErrors, error.code) && claimErrors[error.code]
        if (known || error.statusCode === 404) {
          attempts.delete(id)
          claimNotice.value = known || '该活动已不可用'
        } else {
          claimNotice.value = '领取结果未确认，请先核对我的优惠券'
        }
      }
      await readResult()
    } finally {
      claiming.value = false
    }
  }

  async function readResult() {
    const ticket = ++epoch
    collapse()
    pages.value = blankPages()
    await Promise.all([more('offers'), more('owned')])
    if (!current(ticket) || !review.value) return
    const { id, receipt } = review.value
    try {
      // 回执编号是持有券号，与活动编号、名称无关。若不在首页，按原券单独核对。
      const found = pages.value.owned.items.find(item => item.id === receipt.id)
      const item = found || await asBuyer(role, readCouponScope, receipt.id)
      if (!current(ticket)) return
      if (!sameCoupon(receipt, item)) throw Error()
      const actual = couponView(item)
      claimNotice.value = '已领取「' + actual.name + '」 · ' + actual.status + ' · ' + actual.period
      attempts.get(id).verified = true
      review.value = null
    } catch {
      if (current(ticket)) claimNotice.value = '已收到领券回执，暂时无法核对持有记录'
    }
  }
  async function retryResult() {
    if (!usable() || !review.value || claiming.value) return
    claiming.value = true
    try { await readResult() } finally { claiming.value = false }
  }
  return { valid, status, failed, reload, account, member, area, pages, more, openHistory, openPurchase, fees, points, movements, lots,
    frozen, choice, selectFilter, expandedId, expand, countText, couponBlocks, scopeText,
    claiming, claimNotice, collect, retryResult, needsReview: computed(() => !!review.value) }
}
