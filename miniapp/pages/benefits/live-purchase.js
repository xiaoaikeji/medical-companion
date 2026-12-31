import { shallowRef, watch } from 'vue'
import { onHide, onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { readCouponScope } from '@/request/benefit-scopes.js'
import { readCoupons } from '@/request/coupons.js'
import { readMembership } from '@/request/membership.js'
import { confirmMembershipFee, quoteMembershipFee } from '@/request/membership-fees.js'
import { readMembershipPurchases } from '@/request/membership-purchases.js'
import { confirmPassCover, confirmPassPurchase, previewPassCover, previewPassPurchase, quotePassOffer, readPassOffers } from '@/request/pass-offers.js'
import { readPassPurchases } from '@/request/pass-purchases.js'
import { payMembershipPurchase, payPassPurchase } from '@/request/purchase-checkout.js'
import { queryMembershipPayment, queryPassPayment } from '@/request/purchase-payments.js'
import { readPoints } from '@/request/points.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { areaError, chooseServiceArea, refreshServiceAreas, serviceAreas } from '@/store/areas.js'
import { asBuyer, currentBuyerRole, demoMode, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { couponOption, memberCost, memberPlan, passCost, passPlan, purchaseCard, successState } from './live-purchase-view.js'
const HISTORY = {
  member: '/pages/benefits/index?tab=member&records=1',
  pass: '/pages/benefits/cards?tab=purchases',
}
const UNCONFIRMED = '付款结果尚未确认，请稍后点击查询，勿重复支付'
const blank = () => ({
  stage: 'loading', kind: '', title: '', hint: '', message: '', busy: false,
  plans: [], selected: null, hasMore: false, areas: [], areaId: null,
  points: null, usePoints: false, coupons: [], couponId: null, moreCoupons: false,
  cost: null, purchase: null,
})
// 4xx 表示后台已经拒绝；其他写入失败都可能已经成功，不能再次提交。
const rejected = error => error?.code === 'confirmation_required' ||
  (error?.statusCode >= 400 && error.statusCode < 500 && error.statusCode !== 408)
function failureText(error) {
  if (error?.code === 'confirmation_required') return '登录已恢复，请重新核对后操作'
  if (error?.statusCode === 409) return '价格、套餐或权益已变化，或已有待处理订单，请核对购买记录后重试'
  if (error?.statusCode === 400 || error?.statusCode === 422) return '当前选择暂不可办理，请调整后重新核对'
  if (error?.statusCode === 404) return '该内容暂不可用'
  if (error?.statusCode === 429) return '请求过于频繁，请稍后重试'
  return '暂时无法完成，请稍后重试'
}
export function useLivePurchase() {
  const view = shallowRef(blank())
  const set = patch => { view.value = { ...view.value, ...patch } }
  let kind = ''
  let visible = false
  let unloaded = false
  let blocked = false
  let epoch = 0
  let owner = signedIn.value ? profile.value?.user_no || null : null
  let role = null
  let renewals = null
  // 以下只留在内存。凭据对象必须原样交回请求层，不能放进响应式数据。
  let offers = []
  let cursor = null
  let selected = null
  let coupons = []
  let couponCursor = null
  let areaId = null
  let proof = null
  let target = null
  // 页面隐藏后仅保留原记录编号，用于返回时向后台核对。
  let resume = null
  let uncertain = false
  let mustQuery = false
  // 无需付款即已办结的结果；页面隐藏时返回后仍按成功处理。
  let finished = ''
  let writing = null
  let navigating = false
  function clear() {
    epoch++
    offers = []
    coupons = []
    cursor = couponCursor = areaId = selected = proof = target = null
    view.value = { ...blank(), kind }
  }
  function status(stage, title, hint = '') {
    set({ ...blank(), kind, stage, title, hint })
  }
  function block(title = '账号、身份或应用已变化，请返回后重新进入') {
    blocked = true
    clear()
    owner = role = resume = null
    status('blocked', title)
  }
  // 账号、应用、身份一旦不符即永久停用本页。配置短暂刷新不算。
  function guard() {
    if (blocked || unloaded) return false
    if (demoMode || !isSessionAppCurrent() || configurationStatus.value === 'disabled' ||
        (owner && (!signedIn.value || profile.value?.user_no !== owner)) ||
        (renewals !== null && unverifiedRenewals.value !== renewals) ||
        (role && configurationStatus.value === 'ready' && currentBuyerRole() !== role)) {
      block()
      return false
    }
    return true
  }
  function fresh(at) {
    if (at !== epoch || !visible || !guard()) return false
    if (configurationStatus.value === 'ready') return true
    proof = null
    status('error', '应用状态暂未确认', '请稍后重试')
    return false
  }
  const lost = error => error?.statusCode === 403 || error?.code === 'role_changed'
  const idle = () => visible && !view.value.busy && !writing && owner && role && fresh(epoch)
  // 一次只处理一个操作。过期的回应直接丢弃。
  async function step(action, onError) {
    const at = epoch
    set({ busy: true, message: '' })
    try {
      await action(at)
    } catch (error) {
      if (at !== epoch) return
      if (lost(error)) return block()
      if (!fresh(at)) return
      if (onError) onError(error)
      else set({ message: failureText(error) })
    } finally {
      if (at === epoch) set({ busy: false })
    }
  }
  function redirect(url) {
    if (navigating) return
    navigating = true
    uni.redirectTo({ url, fail: () => { navigating = false; set({ message: '页面打开失败，请重试' }) } })
  }
  function succeed(title) {
    proof = target = resume = null
    status('done', title, '正在前往购买记录…')
    redirect(HISTORY[kind])
  }
  function showPurchase(message = view.value.message) {
    set({ stage: 'purchase', cost: null, plans: [], selected: null, message,
      purchase: purchaseCard(kind, target, mustQuery) })
  }
  async function loadMember(at) {
    const data = await asBuyer(role, readMembership)
    if (!fresh(at)) return
    offers = data.offers
    set({ stage: 'choose', plans: offers.map(memberPlan) })
  }
  const eligibleCoupons = () => coupons.filter(row => row.planIds.includes(selected?.id))
  async function loadCoupons(at, before) {
    try {
      const page = await asBuyer(role, readCoupons, before)
      if (!fresh(at)) return
      const now = Date.now()
      // 购卡只能用指定套餐券；适用套餐以后台发券时冻结的编号为准。
      const usable = page.items.filter(row => row.status === 'available' && row.scope === 'plans' &&
        Date.parse(row.starts_at) <= now && Date.parse(row.expires_at) > now)
      const scoped = await Promise.all(usable.map(async row => {
        const scope = await asBuyer(role, readCouponScope, row.id)
        return { ...row, planIds: scope.scope === 'plans' ? scope.plan_ids : [] }
      }))
      if (!fresh(at)) return
      coupons = [...coupons, ...scoped]
      couponCursor = page.next_before_id
      set({ coupons: eligibleCoupons().map(couponOption), moreCoupons: couponCursor !== null })
    } catch (error) {
      if (lost(error)) throw error
      if (fresh(at)) set({ message: '优惠券暂时无法读取', moreCoupons: true })
    }
  }
  async function loadPoints(at) {
    try {
      const data = await asBuyer(role, readPoints)
      if (fresh(at)) set({ points: data.available })
    } catch (error) {
      if (lost(error)) throw error
    }
  }
  async function loadOffers(at, before = null) {
    const page = await asBuyer(role, readPassOffers, areaId, before)
    if (!fresh(at)) return
    offers = [...offers, ...page.items]
    cursor = page.next_before_id
    set({ stage: 'choose', plans: offers.map(passPlan), hasMore: cursor !== null })
  }
  async function loadPass(at) {
    await refreshServiceAreas()
    if (!fresh(at)) return
    const list = serviceAreas.value
    if (!list || areaError.value) return status('error', '暂时无法读取服务地区')
    set({ areas: list.canSwitch ? list.areas.map(({ id, path }) => ({ id, path })) : [], areaId: list.id })
    if (list.id === null) {
      return set({ stage: 'choose', hint: list.areas.length ? '请先选择服务地区' : '暂无开放的服务地区' })
    }
    areaId = list.id
    await loadOffers(at)
    if (!fresh(at) || !offers.length) return
    await loadPoints(at)
    if (fresh(at)) await loadCoupons(at, null)
  }
  async function queryPayment(at) {
    const query = kind === 'member' ? queryMembershipPayment : queryPassPayment
    const { id, number } = target
    const row = await asBuyer(role, query, { owner, id, number })
    if (!fresh(at)) return null
    if (row.id !== id || row.number !== number || row.due !== target.due) throw new Error('record_mismatch')
    target = { ...target, state: row.state }
    return row
  }
  // 支付后返回页面、支付异常的自动查询只更新状态，不解除重复支付保护。
  // 仅在本页没有发起过支付时（unlock），按后台明确的可支付结论解除。
  async function reconcile(at, unlock = false) {
    try {
      const row = await queryPayment(at)
      if (!row) return
      if (row.state === successState(kind)) return succeed('支付已确认')
      if (unlock && row.retry_allowed) {
        mustQuery = false
        return showPurchase('后台确认尚未扣款，可继续支付')
      }
      showPurchase(UNCONFIRMED)
    } catch (error) {
      if (lost(error)) throw error
      if (fresh(at)) showPurchase(UNCONFIRMED)
    }
  }
  async function restore(at) {
    const read = kind === 'member' ? readMembershipPurchases : readPassPurchases
    const { id, number } = resume
    // 游标取原编号加一，首条即原记录。
    const page = await asBuyer(role, read, id + 1)
    if (!fresh(at)) return
    const row = page.items[0]
    if (!row || row.id !== id || (number && row.number !== number)) {
      return status('missing', '未找到该购买记录', '请到购买记录中核对')
    }
    resume = { id, number: row.number }
    target = { id, number: row.number, due: row.due, state: row.state, name: row.title ?? row.name }
    if (mustQuery && row.state === successState(kind)) return succeed('支付已确认')
    const locked = mustQuery
    // created 表示从未发起支付。其他待付状态可能已有扣款请求，须经后台确认。
    if (row.state !== 'created' && purchaseCard(kind, target, false).canPay) mustQuery = true
    showPurchase()
    if (mustQuery && purchaseCard(kind, target, false).canQuery) await reconcile(at, !locked)
  }
  async function bootstrap() {
    if (!visible || unloaded || blocked) return
    clear()
    const at = epoch
    if (!kind) return status('blocked', '链接无效，请返回后重新进入')
    if (!guard()) return
    if (!signedIn.value) return status('guest', '请先登录', '返回“我的”页面登录后再购买')
    try {
      // 先等原写入结束，避免刷新配置打断收银台后的核对。
      if (writing) {
        status('loading', '正在核对上一步结果…')
        await writing
        if (at !== epoch || !visible || !guard()) return
      }
      await checkAppAccess()
      if (at !== epoch || !visible || !guard()) return
      if (configurationStatus.value !== 'ready') throw new Error('config_not_ready')
      if (!owner || !profile.value?.user_no || (renewals === null && unverifiedRenewals.value)) {
        await readProfile()
        if (at !== epoch || !visible || !guard()) return
      }
      if (!profile.value?.user_no) throw new Error('profile_unverified')
      owner = profile.value.user_no
      if (renewals === null) renewals = unverifiedRenewals.value
      let active = currentBuyerRole()
      if (!active) {
        await readSessionRole()
        if (at !== epoch || !visible || !guard()) return
        active = currentBuyerRole()
      }
      if (!active) return status('role_denied', '当前不是用户身份', '请切换为用户身份后重新进入')
      role = active
      if (finished) return succeed(finished)
      if (uncertain) return status('unknown', '办理结果未确认', '请先到购买记录核对，请勿重复下单')
      set({ busy: true })
      if (resume) await restore(at)
      else if (kind === 'member') await loadMember(at)
      else await loadPass(at)
      if (at === epoch) set({ busy: false })
    } catch (error) {
      if (at !== epoch || !visible) return
      if (lost(error)) return block()
      if (guard()) status('error', '暂时无法读取', failureText(error))
    }
  }
  // 改变任何选择都作废原报价。
  function reselect(patch) {
    proof = null
    set({ ...patch, stage: 'choose', cost: null, message: '' })
  }
  function selectPlan(key) {
    selected = offers.find(offer => (kind === 'member' ? offer.target : offer.id) === key) || null
    if (!selected) return
    const changed = view.value.selected?.key !== key
    reselect({
      selected: (kind === 'member' ? memberPlan : passPlan)(selected),
      // 换套餐后原券不再有效，须重新选择。
      ...(changed ? { couponId: null, coupons: eligibleCoupons().map(couponOption) } : {}),
    })
  }
  function togglePoints() {
    if (view.value.points > 0) reselect({ usePoints: !view.value.usePoints })
  }
  function selectCoupon(id) {
    if (id === null || eligibleCoupons().some(row => row.id === id)) reselect({ couponId: id })
  }
  async function selectArea(id) {
    const list = serviceAreas.value
    if (!list?.canSwitch || id === list.id || !list.areas.some(area => area.id === id)) return
    clear()
    await step(async at => {
      await chooseServiceArea(list, id)
      if (!fresh(at)) return
      await loadPass(at)
      if (fresh(at) && view.value.areaId !== id) set({ message: '地区切换未确认，请核对当前地区' })
    }, () => status('error', '地区切换未确认'))
  }
  async function quoteMember(at) {
    const listed = selected
    const offer = await asBuyer(role, quoteMembershipFee, owner, listed.target)
    if (!fresh(at)) return
    proof = { offer }
    set({ stage: 'review', cost: memberCost(offer),
      message: offer.due !== listed.due || offer.price !== listed.price ? '费用已更新，请按最新金额确认' : '' })
  }
  async function quotePass(at) {
    if (serviceAreas.value?.id !== areaId) return status('error', '服务地区已变化，请重新加载')
    const choice = { owner, area_id: areaId, offer: selected }
    const selection = { use_points: view.value.usePoints }
    if (view.value.couponId !== null) selection.coupon_id = view.value.couponId
    const estimate = await asBuyer(role, quotePassOffer, choice, selection)
    if (!fresh(at)) return
    const action = estimate.due_cents === 0 ? 'cover' : 'purchase'
    const key = action + '_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 10)
    const preview = action === 'cover' ? previewPassCover : previewPassPurchase
    const quote = await preview(role, choice, selection, key)
    if (!fresh(at)) return
    proof = { action, quote }
    set({ stage: 'review', cost: passCost(quote) })
  }
  async function quote() {
    if (view.value.stage !== 'choose' || !selected) return
    proof = null
    await step(kind === 'member' ? quoteMember : quotePass)
  }
  // 写入结果先记入内存，即使页面已经隐藏，返回时也能按原记录核对。
  async function write(operation) {
    const at = epoch
    set({ busy: true, message: '' })
    writing = operation().then(result => ({ result }), error => ({ error }))
    const outcome = await writing
    writing = null
    if (at === epoch) set({ busy: false })
    if (outcome.error && lost(outcome.error) && !blocked && !unloaded) block()
    return { at, ...outcome }
  }
  async function confirm() {
    if (view.value.stage !== 'review' || !proof) return
    if (kind === 'pass' && serviceAreas.value?.id !== areaId) return status('error', '服务地区已变化，请重新加载')
    const current = proof
    proof = null
    uncertain = true
    const name = current.offer?.title ?? current.quote.offer.name
    const { at, result, error } = await write(async () => {
      try {
        const row = kind === 'member'
          ? await asBuyer(role, confirmMembershipFee, current.offer)
          : await (current.action === 'cover' ? confirmPassCover : confirmPassPurchase)(role, current.quote, true)
        uncertain = false
        if (current.action === 'cover') finished = '权益已抵扣，套餐卡已发放'
        else if (row.state === 'active') finished = '会员已生效'
        else resume = { id: row.id, number: row.number }
        return row
      } catch (error) {
        if (rejected(error)) uncertain = false
        throw error
      }
    })
    if (!fresh(at)) return
    if (error) {
      if (uncertain) return status('unknown', '办理结果未确认', '请先到购买记录核对，请勿重复下单')
      return reselect({ message: failureText(error) })
    }
    if (finished) return succeed(finished)
    target = { id: result.id, number: result.number, due: result.due, state: result.state, name }
    showPurchase('订单已提交，确认金额后再点击支付')
  }
  async function pay() {
    if (view.value.stage !== 'purchase' || !target || !purchaseCard(kind, target, mustQuery).canPay) return
    const collect = kind === 'member' ? payMembershipPurchase : payPassPurchase
    const request = { owner, id: target.id, number: target.number, due: target.due }
    // 离开本次流程后，结果一律由后台查询决定。
    mustQuery = true
    showPurchase('')
    const { at, result, error } = await write(() => collect(role, request))
    if (!fresh(at)) return
    if (error) return step(reconcile)
    const { cashier, payment } = result
    target = { ...target, state: payment.state }
    if (payment.state === successState(kind)) return succeed('支付已确认')
    mustQuery = cashier === 'returned' || !payment.retry_allowed
    showPurchase(mustQuery ? '后台尚未确认到账，请稍后查询，勿重复支付' : '支付未完成，后台确认尚未扣款，可重新支付')
  }
  async function query() {
    if (view.value.stage !== 'purchase' || !target || !purchaseCard(kind, target, mustQuery).canQuery) return
    await step(async at => {
      const row = await queryPayment(at)
      if (!row) return
      if (row.state === successState(kind)) return succeed('支付已确认')
      mustQuery = !row.retry_allowed
      showPurchase(mustQuery ? '后台尚未确认到账，请稍后查询，勿重复支付' : '后台确认尚未扣款，可继续支付')
    }, () => {
      // 查询结果不明时收回此前的可支付结论。
      mustQuery = mustQuery || target.state !== 'created'
      showPurchase('查询未成功，请稍后再试')
    })
  }
  const actions = {
    selectPlan, togglePoints, selectCoupon, selectArea, quote, confirm, pay, query,
    revise: () => reselect({}),
    moreOffers: () => cursor !== null && step(at => loadOffers(at, cursor)),
    moreCoupons: () => step(at => loadCoupons(at, couponCursor)),
  }
  function act(name, value) {
    if (!Object.prototype.hasOwnProperty.call(actions, name) || !idle()) return
    return actions[name](value)
  }
  function retry() {
    if (view.value.busy) return
    return bootstrap()
  }
  function history() {
    if (kind && visible && guard() && signedIn.value) redirect(HISTORY[kind])
  }
  watch([signedIn, () => profile.value?.user_no, configurationStatus], () => {
    if (owner || configurationStatus.value === 'disabled') guard()
  }, { flush: 'sync' })
  watch(unverifiedRenewals, () => { if (!unloaded) block('登录状态已变化，请返回后重新进入') }, { flush: 'sync' })
  watch(serviceAreas, list => {
    if (areaId !== null && !writing && list?.id !== areaId) {
      clear()
      status('error', '服务地区已变化，请重新加载')
    }
  }, { flush: 'sync' })
  onLoad((options = {}) => {
    const { kind: requested, id, ...rest } = options
    const number = Number(id)
    if (!['member', 'pass'].includes(requested) || Object.keys(rest).length ||
        (id !== undefined && !(/^[1-9]\d*$/.test(id) && Number.isSafeInteger(number + 1)))) return
    kind = requested
    if (id !== undefined) resume = { id: number }
  })
  onShow(() => { visible = true; navigating = false; return bootstrap() })
  onHide(() => { visible = false; if (!blocked) clear() })
  onUnload(() => {
    unloaded = true
    visible = false
    clear()
    owner = role = resume = null
  })
  return { view, act, retry, history }
}
