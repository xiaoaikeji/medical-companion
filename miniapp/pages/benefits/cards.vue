<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, nextTick, ref } from 'vue'
import { onLoad, onShow, onHide, onUnload, onPageScroll, onShareAppMessage } from '@dcloudio/uni-app'
import {
  businessTime,
  lab,
  owner,
  user as a,
  refreshBenefits,
  market as m,
  go,
  requireUser,
  localAccountById,
  accountSlot,
  toast,
  back,
} from '@/store/local.js'
import { catalog, error as catalogError } from '@/store/catalog.js'
import PassThird from './components/pass_third.vue'
import {
  cardLabel,
  isPlanOnSale,
  isValidCents,
  passCardDetail,
  passCardSummary,
  planActivationText,
  planCardTheme,
  planGroupSummary,
  planListQuotaTag,
  planSavings,
  planStockText,
  saleRecordAmountText,
} from '@/utils/benefit-display.js'
import { demoMode } from '@/store/session.js'
import { money, localTime } from '@/utils/format.js'
import { services } from '@/mock/services.js'
import { careIcons } from '@/config/care-icons.js'
import {
  availability,
  mine,
  gift,
  giftReason,
  giftDeadline,
  giftCard,
  transfer,
  validity,
  groups,
  left,
  passState,
  remaining,
} from '@/utils/benefits.js'
const epoch = ref(lab.epoch)
const valid = computed(() => epoch.value === lab.epoch && lab.role === '用户')
const giftNo = ref('')
const panelNo = ref('')
const history = ref(false)
const latestRound = id => myRounds.value.find(r => r.card === id)?.no
let lastRound, giftTimer, resumeLogin
const q = ref({}),
  panel = ref(''),
  at = ref(businessTime()),
  result = ref(''),
  selectedId = ref(''),
  showBottomDock = ref(false),
  mineTab = ref('cards'),
  mineFilter = ref('all')
const navBottomPx = (() => {
  try {
    const info = typeof uni !== 'undefined' && uni.getWindowInfo ? uni.getWindowInfo() : {}
    const capsule =
      typeof uni !== 'undefined' && uni.getMenuButtonBoundingClientRect
        ? uni.getMenuButtonBoundingClientRect()
        : {}
    if (capsule?.height && capsule?.top != null) {
      return capsule.height + 2 * (capsule.top - (info?.statusBarHeight || 0)) + (info?.statusBarHeight || 0)
    }
    return (info?.statusBarHeight || 20) + 44
  } catch {
    return 64
  }
})()
let lastScrollTop = 0
function syncBottomDock(scrollTop = 0) {
  lastScrollTop = scrollTop
  if (!secondCatalog.value || view.value !== 'plan' || !activePlan.value || scrollTop <= 16) {
    showBottomDock.value = false
    return
  }
  if (typeof uni !== 'undefined' && typeof uni.createSelectorQuery === 'function') {
    uni
      .createSelectorQuery()
      .select('.care-header')
      .boundingClientRect()
      .select('#b-buy-top')
      .boundingClientRect()
      .exec((res) => {
        const headerBottom = res?.[0]?.bottom ?? navBottomPx
        const btn = res?.[1]
        if (!btn) {
          showBottomDock.value = false
          return
        }
        showBottomDock.value = showBottomDock.value
          ? btn.top < headerBottom + 2
          : btn.top < headerBottom
      })
    return
  }
  showBottomDock.value = scrollTop > 180
}
onLoad((args) => {
  q.value = args || {}
  if (view.value === 'gift') {
    giftNo.value = q.value.round || ''
    lastRound = q.value.send && latestRound(q.value.send)
  }
  selectedId.value = q.value.plan || ''
  lastScrollTop = 0
  showBottomDock.value = false
  mineTab.value = 'cards'
  mineFilter.value = 'all'
})
onPageScroll((e) => {
  syncBottomDock(e?.scrollTop ?? 0)
})
onShow(() => {
  if (resumeLogin && owner.value && lab.role === '用户' && (receiving.value || giftList.value))
    epoch.value = lab.epoch
  resumeLogin = false
  if (!valid.value) return
  syncGifts()
  if (!showMineFilters.value) mineFilter.value = 'all'
})
const view = computed(() =>
  'key' in q.value ? 'receive' : q.value.card ? 'card' : q.value.plan ? 'plan' : q.value.tab || 'list',
)
const secondCatalog = computed(
  () => secondAppearance.value && (view.value === 'list' || view.value === 'plan'),
)
const secondMine = computed(() => secondAppearance.value && view.value === 'mine')
const secondCardDetail = computed(() => secondAppearance.value && view.value === 'card')
const secondGift = computed(() => secondAppearance.value && (view.value === 'gift' || view.value === 'receive'))
const secondPage = computed(() => secondCatalog.value || secondMine.value || secondCardDetail.value || secondGift.value)
const title = {
  list: '优惠套餐',
  plan: '套餐详情',
  mine: '我的套餐',
  card: '持卡详情',
  gift: '可赠套餐',
  receive: '领取赠卡',
}
const plan = computed(() => view.value === 'plan' && m.plans.find((p) => p.id === q.value.plan))
const owned = computed(() => (valid.value && owner.value ? a.value.passes : []))
const cards = computed(() =>
  owned.value.filter((c) => view.value !== 'gift' || (c.gift
    ? c.owner === owner.value && c.buyer === owner.value
    : !giftReason(a.value, c, null, at.value))),
)
const card = computed(() => owned.value.find((c) => c.id === q.value.card))
// E10 只按持卡号发起，进度绑定赠送编号。E11 只接受原分享入口的凭据。
const sending = computed(() => view.value === 'gift' && !!q.value.send)
const receiving = computed(() => view.value === 'receive')
const giftList = computed(() => view.value === 'gift' && !sending.value && !giftNo.value)
const myRounds = computed(() =>
  valid.value && owner.value ? m.gifts.filter(r => r.owner === owner.value).reverse() : [],
)
const round = computed(() => {
  if (!valid.value) return
  if (receiving.value) return q.value.key && m.gifts.find(r => r.key === q.value.key)
  const no = view.value === 'gift' ? giftNo.value : card.value?.gift
  return no && myRounds.value.find(r => r.no === no)
})
const sender = computed(() => round.value && localAccountById(round.value.owner))
const incoming = computed(() => giftCard(sender.value, round.value))
const selfLink = computed(() => receiving.value && owner.value && round.value?.owner === owner.value)
const claimedHere = computed(() =>
  receiving.value && owner.value && round.value?.status === '已领取' && round.value.to === owner.value,
)
const giftSource = computed(() => {
  if (round.value?.status === '待领取') return incoming.value
  if (claimedHere.value) return owned.value.find(c => c.id === round.value.card && c.owner === owner.value)
  if (sending.value && !giftNo.value) return owned.value.find(c => c.id === q.value.send && c.owner === owner.value)
})
const giftError = computed(() => {
  if (!valid.value) return '当前页面已失效'
  if (giftList.value) return ''
  if (sending.value && !giftNo.value) {
    if (lastRound !== latestRound(q.value.send)) return '赠送记录已变化，请重新选择这张卡'
    return giftReason(a.value, giftSource.value, null, at.value) || ''
  }
  if (!round.value) return '赠卡入口已失效'
  if (round.value.status !== '待领取') return ''
  if (!incoming.value) return '本轮赠送已失效'
  return giftReason(sender.value, incoming.value, round.value) || ''
})
const giftStatus = computed(() => {
  if (giftError.value) return '暂不可办理'
  if (claimedHere.value) return '领取成功'
  if (selfLink.value && round.value?.status === '待领取') return '不能自领'
  return round.value?.status || '待确认'
})
const hasOriginalCard = computed(() => round.value && owned.value.some(c => c.id === round.value.card && c.owner === owner.value))
const giftTitle = computed(() => {
  if (giftList.value) return '赠送套餐'
  if (receiving.value) return '领取赠卡'
  return giftNo.value ? '赠送进度' : '确认赠送'
})
const giftFace = computed(() => {
  const c = giftSource.value
  if (!c || giftError.value) return null
  return passCardSummary(c, at.value, c.owner, [], service)
})
const giftEnd = computed(() => round.value?.end || (giftSource.value && giftDeadline(a.value, giftSource.value, at.value)))
const giftHint = computed(() => {
  if (giftError.value) return giftError.value
  if (claimedHere.value) return '已存入我的套餐，可为自己或家人预约，不可再赠送。'
  if (round.value?.status === '已领取') {
    if (!owner.value) return '请登录原领取账号查看。'
    return receiving.value && !selfLink.value
      ? '已被其他账号领取，不能重复领取。' : '好友已领取，本卡已转出，不能再使用或取回。'
  }
  if (round.value?.status === '已撤回') return receiving.value ? '赠送人已撤回，本次入口已失效。' : '本轮已撤回，原分享入口已失效。'
  if (round.value?.status === '已超时') return '已过领取截止时间，本轮入口已失效。'
  if (selfLink.value) return '这是您送出的卡，请由好友使用自己的账号确认领取。'
  if (receiving.value) return '确认后整卡转入当前账号。领卡不激活，不可再次赠送。'
  if (round.value) return '本卡已冻结，双方暂不可用。再次分享不延长领取时间。'
  return '确认后整卡冻结。好友领取后，您将不能再使用或取回。'
})
const giftChoices = computed(() =>
  cards.value.map(c => passCardSummary(c, at.value, owner.value, m.gifts, service)),
)
function selectGift(id) {
  if (!valid.value || !owner.value) return
  refreshBenefits()
  const c = owned.value.find(c => c.id === id)
  if (!c || c.owner !== owner.value || c.buyer !== owner.value) return toast('请重新核对持卡记录')
  open(c.gift ? { tab: 'gift', round: c.gift } : { tab: 'gift', send: c.id })
}
function viewRound(no) {
  if (myRounds.value.some(r => r.no === no)) open({ tab: 'gift', round: no })
}
function requestLogin() {
  if (!valid.value || owner.value) return
  resumeLogin = true
  requireUser()
}
function syncGifts() {
  if (!valid.value) return
  refreshBenefits()
  at.value = businessTime()
  if (panelNo.value && round.value?.status !== '待领取') closePanel()
  stopGiftTimer()
  if (!secondGift.value && !secondCardDetail.value && !secondMine.value && !receiving.value) return
  const ends = m.gifts.filter(r => r.status === '待领取' &&
    (r.owner === owner.value || r.key === q.value.key)).map(r => r.end)
  if (secondGift.value || secondCardDetail.value)
    for (const c of owned.value) if (c.activateBy > at.value && !c.activated) ends.push(c.activateBy)
  const end = Math.min(...ends)
  if (end > at.value && Number.isFinite(end))
    giftTimer = setTimeout(syncGifts, Math.min(2147483647, end - at.value + 10))
}
function stopGiftTimer() {
  if (giftTimer) clearTimeout(giftTimer)
  giftTimer = null
}
onHide(stopGiftTimer)
onUnload(stopGiftTimer)
function closePanel() {
  panelNo.value = ''
  panel.value = ''
}
function showGiftPanel(title) {
  if (!valid.value || !owner.value) return
  syncGifts()
  const r = round.value
  if (!r || !r.key || r.owner !== owner.value || r.status !== '待领取' || !incoming.value)
    return toast('赠送状态已变化，请查看最新进度')
  panelNo.value = r.no
  panel.value = title
}
const product = computed(() => (view.value === 'receive' ? incoming.value : plan.value))
const sales = computed(() =>
  valid.value && owner.value ? mine(a.value).filter((x) => x.kind === 'card') : [],
)
const ownedSummaries = computed(() =>
  owned.value.map((c) => passCardSummary(c, at.value, owner.value, m.gifts, service)),
)
const activeCount = computed(() => ownedSummaries.value.filter((c) => c.active).length)
const endedCount = computed(() => ownedSummaries.value.filter((c) => !c.active).length)
const showMineFilters = computed(() => activeCount.value > 0 && endedCount.value > 0)
const effectiveMineFilter = computed(() => (showMineFilters.value ? mineFilter.value : 'all'))
const filteredOwned = computed(() => {
  if (effectiveMineFilter.value === 'active') return ownedSummaries.value.filter((c) => c.active)
  if (effectiveMineFilter.value === 'ended') return ownedSummaries.value.filter((c) => !c.active)
  return ownedSummaries.value
})
const saleRows = computed(() =>
  sales.value.map((o) => {
    const giftedOut = Boolean(o.card && !owned.value.some((x) => x.id === o.card))
    const amountInvalid = !isValidCents(o.amount)
    let statusText = o.status
    if (o.busy || o.payment === '核实中') statusText = '支付核实中'
    else if (amountInvalid && o.status === '待付款') statusText = '金额待核对'
    else if (o.status === '已完成' && o.payment === '权益结清') statusText = '权益结清'
    return {
      no: o.no,
      name: o.name,
      created: o.created || '',
      status: o.status,
      payment: o.payment,
      amount: o.amount,
      amountInvalid,
      statusText,
      amountText: saleRecordAmountText(o),
      giftedOut,
      pending: o.status === '待付款',
      verifying: Boolean(o.busy || o.payment === '核实中'),
    }
  }),
)
const service = (id) => services.find((x) => x.id === id)
const catalogStatus = computed(() => {
  if (typeof catalogError !== 'undefined' && catalogError?.value) return 'error'
  if (typeof catalog === 'undefined') return 'unprovided'
  if (catalog?.value == null) return 'loading'
  return Array.isArray(catalog.value.items) ? 'ready' : 'error'
})
const liveService = (id) => {
  if (catalogStatus.value !== 'ready') return null
  return catalog.value.items.find((x) => x.id === id) || null
}
const cardDetail = computed(() =>
  valid.value && owner.value && card.value
    ? passCardDetail(
        card.value,
        at.value,
        owner.value,
        m.gifts,
        service,
        catalogStatus.value === 'unprovided' ? null : liveService,
        catalogStatus.value === 'unprovided' ? null : catalogStatus.value,
      )
    : null,
)
const activeGiftRound = computed(() =>
  card.value?.gift &&
  round.value &&
  round.value.no === card.value.gift &&
  round.value.owner === owner.value &&
  round.value.status === '待领取'
    ? round.value
    : null,
)
const isOriginalBuyer = computed(() =>
  Boolean(
    valid.value &&
      owner.value &&
      card.value &&
      card.value.buyer &&
      card.value.buyer === owner.value &&
      card.value.order,
  ),
)
const cardSale = computed(() =>
  isOriginalBuyer.value ? sales.value.find((x) => x.no === card.value.order) || null : null,
)
const canGiftCard = computed(() =>
  Boolean(valid.value && owner.value && card.value && !giftReason(a.value, card.value, null, at.value)),
)
const cardSalePendingRefund = computed(() =>
  Boolean(cardSale.value?.refunds?.some((r) => !r.closed)),
)
const names = (g) => g.ids.map((id) => service(id)?.name || g.name || '体验陪诊').join(' / ')
const supply = (p) => {
  const current = at.value
  return availability(a.value || { id: null, market: m, time: () => current }, p)
}
const sellablePlans = computed(() => m.plans.filter((p) => isPlanOnSale(p, at.value)))
const directPlan = computed(() => {
  const id = selectedId.value || q.value.plan
  return id ? m.plans.find((p) => p.id === id) || null : null
})
const carouselPlans = computed(() => {
  if (view.value !== 'plan') return []
  const cur = directPlan.value
  if (!cur) return []
  return sellablePlans.value.some((p) => p.id === cur.id) ? sellablePlans.value : [cur]
})
const activeIndex = computed(() => {
  const id = selectedId.value || q.value.plan
  const i = carouselPlans.value.findIndex((p) => p.id === id)
  return i >= 0 ? i : 0
})
const activePlan = computed(() => carouselPlans.value[activeIndex.value] || null)
const activeSupply = computed(() => (activePlan.value ? supply(activePlan.value) : { stock: 0, reason: '' }))
const activeGroups = computed(() =>
  activePlan.value
    ? planGroupSummary(activePlan.value, service)
    : { isCombo: false, totalCount: 0, summaryTag: '', groups: [] },
)
const activeSavings = computed(() => (activePlan.value ? planSavings(activePlan.value, service) : null))
const activeActivation = computed(() => (activePlan.value ? planActivationText(activePlan.value) : null))
const activeStock = computed(() =>
  activePlan.value ? planStockText(activeSupply.value, activePlan.value.limit) : null,
)
const planBadge = (p, st) =>
  st?.reason || p?.tag || (p?.groups?.length > 1 ? '组合卡' : '')
const steps = [
  '在线购卡，到账后查看余次',
  '为本人或家人选择项目和时间',
  '提交预约，占用对应组一次',
  '验证开始时核销，按约定生效',
]
const open = (p) => go('benefits/cards', p)
function onSwiperChange(e) {
  if (!valid.value) return
  const idx = e?.detail?.current
  const target = carouselPlans.value[idx]
  if (target) {
    selectedId.value = target.id
    nextTick(() => syncBottomDock(lastScrollTop))
  }
}
function selectPlan(id) {
  if (!valid.value) return
  if (carouselPlans.value.some((p) => p.id === id)) {
    selectedId.value = id
    nextTick(() => syncBottomDock(lastScrollTop))
  }
}
function buyPlan(target) {
  if (!valid.value || !target) return
  refreshBenefits()
  at.value = businessTime()
  const state = supply(target)
  if (state.reason) return toast(state.reason)
  if (!requireUser()) return
  go('benefits/purchase', { plan: target.id })
}
function openAllPlans() {
  if (!valid.value) return
  const pages = getCurrentPages()
  const prev = pages[pages.length - 2]
  const prevOpts = prev?.options || {}
  if (
    prev?.route === 'pages/benefits/cards' &&
    !prevOpts.plan &&
    !prevOpts.tab &&
    !prevOpts.card &&
    !prevOpts.key
  ) {
    return uni.navigateBack()
  }
  open({})
}
function openMine() {
  if (!valid.value) return
  if (requireUser()) open({ tab: 'mine' })
}
function openOwnedCard(id) {
  if (!valid.value || !owner.value || !owned.value.some((x) => x.id === id)) return
  open({ card: id })
}
function openPurchaseRecord(no) {
  if (!valid.value || !owner.value || !sales.value.some((x) => x.no === no)) return
  go('benefits/purchase', { no })
}
function goHomeFresh() {
  uni.reLaunch({ url: '/pages/index/index' })
}
function start() {
  if (!valid.value || !owner.value || a.value?.id !== owner.value || giftNo.value) return
  const c = sending.value ? giftSource.value : card.value
  if (!c) return
  syncGifts()
  if (sending.value && (c !== giftSource.value || lastRound !== latestRound(c.id))) {
    closePanel()
    return toast('赠送记录已变化，请重新选择这张卡')
  }
  const r = gift(a.value, c)
  closePanel()
  if (r.error) return toast(r.error)
  if (sending.value) giftNo.value = r.no
  else toast('已冻结本卡，等待领取')
  syncGifts()
}
function respond(action) {
  if (!valid.value || !round.value) return
  if (!owner.value) return requestLogin()
  if (owner.value !== a.value?.id) return
  const r = round.value
  const expected = panelNo.value
  syncGifts()
  closePanel()
  if (expected && r.no !== expected) return toast('本轮赠送已结束')
  if (r.status !== '待领取' || round.value !== r) return
  if (action === '领取' && (!receiving.value || selfLink.value)) return toast('不能领取自己赠送的卡')
  if (action === '撤回' && (receiving.value || r.owner !== owner.value)) return
  result.value = transfer(sender.value, a.value, r.key, action) || r.status
  syncGifts()
  if (!secondGift.value || r.status === '待领取') toast(result.value)
}
function openCardReceipt() {
  if (!isOriginalBuyer.value || !cardSale.value) return
  go('benefits/purchase', { no: cardSale.value.no })
}
function openCardAfterSale() {
  if (!isOriginalBuyer.value || !cardSale.value || cardSale.value.status !== '已完成') return
  go('orders/after', { no: cardSale.value.no })
}
function book(g, id) {
  if (!valid.value || !owner.value || !card.value) return
  if (!owned.value.some((c) => c.id === card.value.id)) return
  if (card.value.owner && card.value.owner !== owner.value) return
  refreshBenefits()
  const nowAt = businessTime()
  at.value = nowAt
  if (
    card.value.void ||
    card.value.frozen ||
    card.value.gift ||
    !['待激活', '可使用'].includes(passState(card.value, nowAt))
  )
    return
  const allGroups = groups(card.value)
  const targetKey = g?.key || ''
  const liveGroup = allGroups.find((x) => (x.key || '') === targetKey) || null
  if (!liveGroup || left(liveGroup) <= 0) return
  if (!Array.isArray(liveGroup.ids) || !liveGroup.ids.includes(id)) return
  if (catalogStatus.value === 'error') return toast('服务目录加载失败，请稍后重试')
  if (catalogStatus.value === 'loading') return toast('服务目录加载中，请稍候再试')
  const svc = catalogStatus.value === 'unprovided' ? service(id) : liveService(id)
  if (!svc) return toast('当前服务目录暂未开放此项目')
  if (svc.stopped) return toast('该项目已停止履约，请联系客服处理')
  const params = { id, pass: card.value.id }
  if (liveGroup.key) params.group = liveGroup.key
  go('booking/index', params)
}
function shareKey() {
  if (!valid.value || !owner.value || owner.value !== a.value?.id || receiving.value) return
  const r = round.value
  if (r?.owner !== owner.value || r.status !== '待领取' || r.end <= businessTime() ||
      (panelNo.value && panelNo.value !== r.no) || !incoming.value ||
      giftReason(a.value, incoming.value, r)) return
  return r.key
}
function localReceive(asSelf = false) {
  if (!demoMode) return
  const key = shareKey()
  closePanel()
  if (!key) {
    syncGifts()
    return toast('本次分享已失效')
  }
  if (asSelf === true) return open({ key })
  accountSlot(owner.value === 'demo' ? 'other' : 'demo', false, '', key)
}
onShareAppMessage(() => {
  const key = shareKey()
  return {
    title: '送你一张陪诊服务卡',
    path: key ? '/pages/benefits/cards?key=' + encodeURIComponent(key) : '/pages/index/index',
  }
})
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveCards from './components/live_cards.vue'
import { useLiveCards } from './live-cards.js'
const {
  liveState, liveStatusTitle, liveStatusHint, liveCanRetry,
  liveTab, liveCards, livePurchases, liveExpandedId, liveScope,
  liveCardsPage, livePurchasesPage,
  liveReload, liveSelectTab, liveToggleExpand, liveLoadMore, livePurchase,
} = useLiveCards()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view
    v-if="valid"
    class="care-page bc care-equity"
    :class="{ 'care-third': thirdAppearance, 'care-second': secondPage, 'cards-b-page': secondPage }"
  >
    <view class="care-header"
      ><custom-page-header :inverse="!secondPage && !thirdAppearance" back :title="secondGift ? giftTitle : title[view]"
    /></view>
    <template v-if="secondGift">
      <template v-if="giftList">
        <view class="cg-head">
          <view class="cd-card-title">我的赠卡</view>
          <view class="cm-shop-link" hover-class="cb-tap" @tap="openMine">我的套餐 ›</view>
        </view>
        <view class="cm-tabs">
          <view id="gift-select" class="cm-tab" :class="{ 'is-active': !history }" @tap="history = false">选择整卡</view>
          <view id="gift-history" class="cm-tab" :class="{ 'is-active': history }" @tap="history = true">赠送记录</view>
        </view>
        <view v-if="!owner || !(history ? myRounds : giftChoices).length" class="cm-empty-stage">
          <image class="cm-empty-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
          <view class="cm-empty-title">{{ !owner ? '登录后查看赠卡' : history ? '暂无赠送记录' : '暂无可赠送的卡' }}</view>
          <view v-if="!history" class="cm-empty-desc">仅限本人购买、支持赠送的未激活整卡。已使用、有占用或售后中的卡暂不可赠送。</view>
          <view v-if="!owner" class="cm-cta-solid" @tap="requestLogin">立即登录</view>
          <view v-else-if="!history" id="gift-buy" class="cm-cta-solid" hover-class="cb-tap" @tap="openAllPlans">选购套餐</view>
        </view>
        <view v-else class="cd-shell">
          <template v-if="history">
            <view v-for="r in myRounds" :id="'sent-' + r.no" :key="r.no" class="cd-card cg-sent"
              hover-class="cb-tap" aria-role="button" @tap="viewRound(r.no)">
              <view class="cd-card-head">
                <text class="cd-card-title">{{ r.name || '赠送套餐' }}</text>
                <text class="cg-accent">{{ r.status }} ›</text>
              </view>
              <view class="cg-note">卡号 {{ r.card }}　赠送编号 {{ r.no }}</view>
              <view v-if="r.status === '待领取'" class="cg-note">领取截止 {{ localTime(r.end) }}</view>
            </view>
          </template>
          <template v-else>
            <view class="cg-intro">核对卡号，选择送给亲友的整张卡</view>
            <view v-for="item in giftChoices" :id="'gift-' + item.id" :key="item.id"
              class="cm-pass-card cg-choice" hover-class="cb-tap" aria-role="button" @tap="selectGift(item.id)">
              <view class="cm-pass-head" :class="item.theme">
                <view class="cm-pass-sheen" />
                <view class="cm-pass-head-main">
                  <view class="cm-pass-name">{{ item.name }}</view>
                  <view class="cm-pass-sub"><text class="cm-pass-label">{{ item.label }}</text></view>
                </view>
                <view class="cm-pass-side">
                  <text class="cm-state-pill">{{ item.giftRound ? '赠送中' : '待激活' }}</text>
                  <image class="cm-pass-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
                </view>
              </view>
              <view class="cg-choice-foot">
                <view class="bc-grow">
                  <view class="cg-name">{{ item.totalAvailable }} 次 · {{ item.multi ? '分组独立计次' : item.groups[0].name }}</view>
                  <view class="cg-note">{{ item.giftRound ? '领取截止 ' + localTime(item.giftRound.end) : item.periodText }}</view>
                </view>
                <view class="cg-accent">{{ item.giftRound ? '查看进度' : '去赠送' }} ›</view>
              </view>
            </view>
          </template>
        </view>
      </template>
      <view v-else class="cd-shell cg-detail">
        <view v-if="giftFace" class="cd-hero-card cg-face" :class="giftFace.theme">
          <view class="cd-hero-sheen" />
          <view class="cd-hero-top">
            <view class="cd-hero-main">
              <view class="cd-hero-name">{{ giftFace.name }}</view>
              <view class="cd-hero-tags"><text class="cd-card-no">{{ giftFace.label }}</text></view>
            </view>
            <text class="cd-state-pill cg-state">{{ giftStatus }}</text>
          </view>
          <view class="cd-hero-bottom">
            <view class="cd-hero-foot">
              <view class="cg-direction">{{ claimedHere ? '好友赠送' : receiving ? (selfLink ? '您送出的卡' : '好友赠给您') : '送给亲友' }}</view>
              <view class="cg-quota">{{ giftSource.unit || giftFace.totalAvailable + ' 次' }}<text>{{ giftFace.multi ? '分组使用' : giftFace.groups[0].name }}</text></view>
            </view>
            <image class="cd-hero-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
          </view>
        </view>
        <view v-else class="cg-ending">
          <image src="/static/care/gift.png" mode="aspectFit" />
          <view class="cm-empty-title">{{ giftStatus }}</view>
          <view v-if="!receiving && round" class="cg-note">{{ round.name }} · 卡号 {{ round.card }}</view>
        </view>
        <view v-if="giftFace && !claimedHere" class="cg-end">
          {{ round ? '领取截止' : '预计领取截止' }} <text>{{ localTime(giftEnd) }}</text>
        </view>
        <view class="cg-actions">
          <view v-if="!owner && !giftError && (!round || round.status === '待领取' || round.status === '已领取')"
            id="gift-login" class="cd-btn-primary" @tap="requestLogin">登录后核对</view>
          <view v-else-if="claimedHere && giftFace" id="gift-use" class="cd-btn-primary" @tap="openOwnedCard(round.card)">查看并使用本卡</view>
          <view v-else-if="selfLink && round.status === '待领取'" class="cd-btn-primary" @tap="viewRound(round.no)">查看赠送进度</view>
          <view v-else-if="receiving && giftFace" id="gift-claim" class="cd-btn-primary receive" hover-class="cb-tap" @tap="respond('领取')">确认领取</view>
          <view v-else-if="sending && !giftNo && giftFace" id="b-card-panel-confirm" class="cd-btn-primary" hover-class="cb-tap" @tap="start">确认赠送</view>
          <template v-else-if="!receiving && round && round.status === '待领取' && incoming">
            <view v-if="!giftError" id="gift-share" class="cd-btn-primary" hover-class="cb-tap" @tap="showGiftPanel('分享赠卡')">分享给好友</view>
            <view id="gift-withdraw" class="cd-btn-outline" hover-class="cb-tap" @tap="showGiftPanel('撤回赠送')">撤回赠送</view>
          </template>
          <view v-else-if="!receiving && round && hasOriginalCard" class="cd-btn-primary" @tap="openOwnedCard(round.card)">查看原卡</view>
          <view v-else class="cd-btn-outline" @tap="openMine">我的套餐</view>
        </view>
        <view class="cg-hint">{{ giftHint }}</view>
        <view v-if="giftFace && !claimedHere" class="cd-card">
          <view class="cd-card-title">适用服务</view>
          <view v-for="g in giftSource.groups" :key="g.key" class="cg-line">
            <view class="bc-grow">
              <view class="cg-name">{{ names(g) }}</view>
              <view v-if="g.minutes" class="cg-note">每次 {{ g.minutes }} 分钟</view>
            </view>
            <text class="cg-accent">{{ g.ids.length > 1 ? '共用 ' : '' }}{{ g.total }} 次</text>
          </view>
          <view class="cg-line">使用有效期<text>首次核销后 {{ validity(giftSource) }}</text></view>
          <view class="cg-line">最晚激活<text>{{ giftSource.activateBy ? localTime(giftSource.activateBy) : '不限激活时间' }}</text></view>
        </view>
        <view v-if="!receiving && round" class="cg-note cg-no">赠送编号 {{ round.no }}</view>
      </view>
    </template>
    <template v-else-if="view === 'list'">
      <template v-if="secondCatalog">
        <view class="cb-list-shell">
          <view class="cb-list-head">
            <view class="cb-list-title-wrap">
              <text class="cb-list-title">在售套餐</text>
              <text class="cb-list-count">共 {{ sellablePlans.length }} 款</text>
            </view>
            <view id="b-list-mine" class="cb-mine-link" hover-class="cb-tap" @tap="openMine"
              >我的套餐 ›</view
            >
          </view>
          <view v-if="!sellablePlans.length" class="cb-empty">
            <view class="cb-empty-title">暂无在售套餐</view>
            <view class="cb-empty-desc">当前没有开放购买的套餐方案，您可查看已有套餐或稍后再来看看。</view>
            <view class="cb-empty-actions">
              <view class="cb-cta-soft cb-empty-btn" hover-class="cb-tap" @tap="openMine">我的套餐</view>
              <view class="cb-outline-btn cb-empty-btn" hover-class="cb-tap" @tap="back">返回上一页</view>
            </view>
          </view>
          <view v-else class="cb-plan-list">
            <view
              v-for="p in sellablePlans"
              :key="p.id"
              class="cb-plan-card"
              hover-class="cb-tap"
              @tap="open({ plan: p.id })"
            >
              <image lazy-load class="cb-plan-photo" mode="aspectFill" :src="p.photo" />
              <view class="cb-plan-body">
                <view class="cb-plan-top">
                  <text class="cb-plan-name">{{ p.name }}</text>
                  <text
                    v-if="planBadge(p, supply(p))"
                    class="cb-pill-tag"
                    :class="{ 'is-muted': !!supply(p).reason }"
                    >{{ planBadge(p, supply(p)) }}</text
                  >
                </view>
                <view class="cb-plan-desc">{{ p.desc }}</view>
                <view class="cb-plan-meta">
                  <text class="cb-meta-part">{{
                    planListQuotaTag(p, planGroupSummary(p, service))
                  }}</text>
                  <text class="cb-meta-part">有效期 {{ validity(p) }}</text>
                  <text class="cb-meta-part">{{ planActivationText(p).short }}</text>
                  <text v-if="planActivationText(p).giftable" class="cb-meta-gift">可赠亲友</text>
                </view>
                <view class="cb-plan-foot">
                  <view class="cb-plan-price-wrap">
                    <text class="cb-yen">¥</text>
                    <text class="cb-plan-price">{{ money(p.price) }}</text>
                    <text class="cb-plan-unit">/{{ p.unit }}</text>
                  </view>
                  <text class="cb-plan-stock">{{ planStockText(supply(p), p.limit).stockText }}</text>
                  <text class="cb-plan-go" :class="{ 'is-muted': !!supply(p).reason }">{{
                    supply(p).reason ? '查看说明' : '去看看 ›'
                  }}</text>
                </view>
              </view>
            </view>
          </view>
        </view>
      </template>
      <template v-else>
        <view class="bc-card"
          ><view class="bc-title">在售方案</view>
          <view
            v-for="p in m.plans.filter((x) => x.enabled)"
            :key="p.id"
            class="bc-row product"
            @tap="open({ plan: p.id })"
          >
            <image lazy-load class="bc-icon" mode="aspectFill" :src="p.photo" /><view class="bc-grow"
              ><view class="strong">{{ p.name }}</view>
              <view class="bc-note"
                >{{ p.desc
                }}<view
                  >{{ supply(p).reason || '剩余 ' + supply(p).stock + ' 份'
                  }}{{ p.limit ? ' · 限购 ' + p.limit + ' 份' : '' }}</view
                ></view
              ></view
            ><text class="bc-money">¥{{ money(p.price) }}</text></view
          ></view
        >
        <view class="bc-bar"
          ><view class="bc-line bc-grow" @tap="requireUser() && open({ tab: 'mine' })">我的套餐</view></view
        >
      </template>
    </template>
    <template v-else-if="view === 'plan' || view === 'receive'">
      <template v-if="secondCatalog">
        <view v-if="activePlan" class="cb-detail">
          <view class="cb-detail-scroll" :class="{ 'has-dock': showBottomDock }">
            <view class="cb-hero-area">
              <swiper
                v-if="carouselPlans.length > 1"
                id="b-plan-swiper"
                class="cb-swiper"
                :current="activeIndex"
                :duration="260"
                previous-margin="62rpx"
                next-margin="62rpx"
                @change="onSwiperChange"
              >
                <swiper-item
                  v-for="(item, idx) in carouselPlans"
                  :key="item.id"
                  class="cb-slide"
                >
                  <view
                    class="cb-pass-card"
                    :class="[planCardTheme(item, idx), { 'is-active': idx === activeIndex }]"
                    @tap="selectPlan(item.id)"
                  >
                    <view class="cb-sheen" />
                    <view class="cb-card-top">
                      <text class="cb-valid-badge">有效期：{{ validity(item) }}</text>
                      <text
                        v-if="planBadge(item, supply(item))"
                        class="cb-card-tag"
                        :class="{ 'is-muted': !!supply(item).reason }"
                        >{{ planBadge(item, supply(item)) }}</text
                      >
                    </view>
                    <view class="cb-card-name">{{ item.name }}</view>
                    <view class="cb-card-desc">{{ item.desc }}</view>
                    <view class="cb-card-bottom">
                      <view class="cb-price-block">
                        <view class="cb-price-label"><text class="cb-diamond" />套餐售价：</view>
                        <view class="cb-price-row">
                          <text class="cb-price-yen">¥</text>
                          <text class="cb-price-num">{{ money(item.price) }}</text>
                          <text class="cb-price-unit">/{{ item.unit }}</text>
                        </view>
                      </view>
                    </view>
                    <image class="cb-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
                  </view>
                </swiper-item>
              </swiper>
              <view v-else class="cb-single-wrap">
                <view class="cb-pass-card is-active" :class="planCardTheme(activePlan, 0)">
                  <view class="cb-sheen" />
                  <view class="cb-card-top">
                    <text class="cb-valid-badge">有效期：{{ validity(activePlan) }}</text>
                    <text
                      v-if="planBadge(activePlan, activeSupply)"
                      class="cb-card-tag"
                      :class="{ 'is-muted': !!activeSupply.reason }"
                      >{{ planBadge(activePlan, activeSupply) }}</text
                    >
                  </view>
                  <view class="cb-card-name">{{ activePlan.name }}</view>
                  <view class="cb-card-desc">{{ activePlan.desc }}</view>
                  <view class="cb-card-bottom">
                    <view class="cb-price-block">
                      <view class="cb-price-label"><text class="cb-diamond" />套餐售价：</view>
                      <view class="cb-price-row">
                        <text class="cb-price-yen">¥</text>
                        <text class="cb-price-num">{{ money(activePlan.price) }}</text>
                        <text class="cb-price-unit">/{{ activePlan.unit }}</text>
                      </view>
                    </view>
                  </view>
                  <image class="cb-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
                </view>
              </view>
              <view v-if="carouselPlans.length > 1" class="cb-dots">
                <view
                  v-for="(item, idx) in carouselPlans"
                  :key="item.id"
                  class="cb-dot"
                  :class="{ 'is-active': idx === activeIndex }"
                  @tap="selectPlan(item.id)"
                />
              </view>
            </view>

            <view class="cb-action-area">
              <view
                id="b-buy-top"
                class="cb-cta-main"
                :class="{ 'is-disabled': !!activeSupply.reason, 'is-handed-off': showBottomDock }"
                hover-class="cb-tap"
                @tap="buyPlan(activePlan)"
                >{{ activeSupply.reason || '立即购卡' }}</view
              >
              <view class="cb-action-meta">
                {{
                  activeSupply.reason
                    ? activeSupply.reason + ' · ' + activeStock.stockText
                    : activeStock.summary + ' · ' + activeActivation.mode
                }}
              </view>
              <view class="cb-quick-links">
                <view id="b-open-all" class="cb-quick-link" hover-class="cb-tap" @tap="openAllPlans"
                  >全部套餐</view
                >
                <view id="b-open-mine" class="cb-quick-link" hover-class="cb-tap" @tap="openMine"
                  >我的套餐</view
                >
                <view class="cb-quick-link">
                  <custom-consultation label="联系客服">联系客服</custom-consultation>
                </view>
              </view>
            </view>

            <view class="cb-scope-card">
              <view class="cb-scope-head">
                <text class="cb-scope-title">{{
                  activeGroups.isCombo
                    ? '适用服务（分组计次）'
                    : activeGroups.groups[0]?.shared
                      ? '适用服务（共用' + activeGroups.groups[0].total + '次）'
                      : '适用服务'
                }}</text>
                <text class="cb-scope-meta">{{
                  activeGroups.isCombo
                    ? '共 ' + activeGroups.totalCount + ' 次'
                    : activeGroups.groups[0]
                      ? '每次 ' + activeGroups.groups[0].minutes + ' 分钟'
                      : ''
                }}</text>
              </view>

              <template v-if="activeGroups.isCombo">
                <view v-for="(g, gIdx) in activeGroups.groups" :key="g.key" class="cb-group-block">
                  <view class="cb-group-strip">
                    <text class="cb-group-name">第 {{ gIdx + 1 }} 组 · {{ g.name }}</text>
                    <text class="cb-group-quota">{{
                      g.shared ? '合计共用 ' + g.total + ' 次' : '独立 ' + g.total + ' 次'
                    }}</text>
                  </view>
                  <view v-if="g.shared" class="cb-group-hint"
                    >{{ g.scopeHint }} · 每次 {{ g.minutes }} 分钟</view
                  >
                  <view v-for="item in g.items" :key="item.id" class="cb-svc-row">
                    <view class="cb-svc-main">
                      <text class="cb-svc-name">{{ item.name }}</text>
                      <text v-if="item.comparablePrice" class="cb-svc-sub"
                        >单买参考 ¥{{ money(item.comparablePrice) }}/次</text
                      >
                    </view>
                    <text v-if="g.shared" class="cb-svc-quota">{{ g.quotaLabel }}</text>
                    <text v-else class="cb-svc-duration">每次 {{ g.minutes }} 分钟</text>
                  </view>
                </view>
              </template>
              <template v-else-if="activeGroups.groups[0]">
                <view v-if="activeGroups.groups[0].shared" class="cb-group-hint is-single">{{
                  activeGroups.groups[0].scopeHint
                }}</view>
                <view
                  v-for="item in activeGroups.groups[0].items"
                  :key="item.id"
                  class="cb-svc-row"
                >
                  <view class="cb-svc-main">
                    <text class="cb-svc-name">{{ item.name }}</text>
                    <text v-if="item.comparablePrice" class="cb-svc-sub"
                      >单买参考 ¥{{ money(item.comparablePrice) }}/次</text
                    >
                    <text
                      v-else-if="
                        !activeGroups.groups[0].shared && activeGroups.groups[0].name !== item.name
                      "
                      class="cb-svc-sub"
                      >{{ activeGroups.groups[0].name }}</text
                    >
                  </view>
                  <text class="cb-svc-quota">{{ activeGroups.groups[0].quotaLabel }}</text>
                </view>
              </template>
            </view>

            <view v-if="activeSavings" class="cb-savings-strip">
              <view class="cb-savings-top">
                <text class="cb-savings-badge">预计节省 ¥{{ money(activeSavings.saved) }}</text>
                <text class="cb-savings-avg">均次 ¥{{ money(activeSavings.average) }}</text>
              </view>
              <view class="cb-savings-note">{{ activeSavings.note }}</view>
            </view>

            <view class="cb-usage-section">
              <view class="cb-usage-title">使用说明</view>
              <view class="cb-usage-block">
                <view class="cb-usage-label">生效与期限</view>
                <view class="cb-usage-text">
                  {{ activeActivation.mode }}，有效期 {{ validity(activePlan) }}。{{
                    activeActivation.deadline ? activeActivation.deadline + '。' : ''
                  }}{{ activeActivation.gift }}。
                </view>
              </view>
              <view class="cb-usage-block">
                <view class="cb-usage-label">使用流程</view>
                <view v-for="(s, i) in steps" :key="s" class="cb-step-row">
                  <text class="cb-step-num">{{ i + 1 }}</text>
                  <text class="cb-step-text">{{ s }}</text>
                </view>
              </view>
              <view class="cb-usage-block">
                <view class="cb-usage-label">费用与规则</view>
                <view class="cb-usage-text"
                  >请按约定的服务项目使用，不能补差换购其他项目。加时单独补款。购卡优惠以购卡确认页为准。</view
                >
              </view>
            </view>
          </view>

          <view v-if="showBottomDock" class="cb-bottom-dock">
            <view
              v-if="!activeSupply.reason"
              id="b-buy-bottom"
              class="cb-cta-soft"
              hover-class="cb-tap"
              @tap="buyPlan(activePlan)"
              >前往购卡确认 · ¥{{ money(activePlan.price) }}</view
            >
            <view
              v-else-if="sellablePlans.length"
              class="cb-cta-soft"
              hover-class="cb-tap"
              @tap="openAllPlans"
              >查看其他在售套餐</view
            >
            <view v-else class="cb-cta-soft" hover-class="cb-tap" @tap="openMine">查看我的套餐</view>
          </view>
        </view>
        <view v-else class="cb-list-shell">
          <view class="cb-empty">
            <view class="cb-empty-title">套餐不存在或已下架</view>
            <view class="cb-empty-desc">未能找到对应的套餐方案，您可以浏览当前在售套餐或查看本人持卡。</view>
            <view class="cb-empty-actions">
              <view
                v-if="sellablePlans.length"
                class="cb-cta-soft cb-empty-btn"
                hover-class="cb-tap"
                @tap="openAllPlans"
                >查看在售套餐</view
              >
              <view class="cb-outline-btn cb-empty-btn" hover-class="cb-tap" @tap="openMine">我的套餐</view>
            </view>
          </view>
        </view>
      </template>
      <template v-else-if="product">
        <pass-third v-if="thirdAppearance" :photo="product.photo" :title="product.name"
          :subtitle="product.desc" :detail="product.unit" />
        <view v-else class="bc-hero cover"
          ><image class="mark" src="/static/care/watermark.png" /><image
            class="bc-icon"
            :src="product.photo"
            mode="aspectFill"
          /><view class="bc-head">{{ product.name }}</view>
          <view class="bc-sub">{{ product.desc }} · {{ product.unit }}</view></view
        >
        <view class="bc-card"
          ><view class="bc-title">服务包含</view>
          <view v-for="g in product.groups" :key="g.key" class="include"
            ><image class="include-check" :src="careIcons.check" /><view
              >{{ names(g) }} · {{ g.total }} 次{{ g.ids.length > 1 ? '共享' : ''
              }}<view class="bc-note"
                >每次 {{ g.minutes }} 分钟{{ product.groups.length > 1 ? ' · 本组独立计次' : '' }}</view
              ></view
            ></view
          >
          <view class="include"
            ><image class="include-check" :src="careIcons.check" />{{ product.giftable ? '首次核销激活' : '购卡到账生效' }} · 有效期
            {{ validity(product) }}</view
          >
          <view class="include" v-if="product.activateDays"
            ><image class="include-check" :src="careIcons.check" />{{
              incoming
                ? '最晚激活 ' + localTime(product.activateBy)
                : '发卡后 ' + product.activateDays + ' 天内激活'
            }}</view
          >
        </view>
        <template v-if="plan"
          ><view class="bc-card"
            ><view class="bc-title">服务流程</view>
            <view class="include" v-for="(s, i) in steps" :key="s"
              ><text class="num">{{ i + 1 }}</text
              >{{ s }}</view
            ></view
          >
          <view class="bc-card"
            ><view class="bc-title">温馨提示</view>
            <view v-if="plan.id === 'six'" class="bc-note"
              >按半天陪诊单买合计 ¥{{ service('halfday').price * 6 }}，全用完预计节省 ¥{{
                money(service('halfday').price * 600 - plan.price)
              }}。会员、券和积分可能改变实际差额。</view
            >
            <view class="bc-note">请按约定的服务项目使用，不能补差换购其他项目。加时单独补款。</view>
            <custom-consultation
              ><view class="bc-row">联系客服<text>›</text></view></custom-consultation
            ></view
          >
          <view class="bc-bar"
            ><view class="bc-grow"
              ><text class="bc-money">¥{{ money(plan.price) }}</text> /{{ plan.unit
              }}<view class="bc-small"
                >剩余 {{ supply(plan).stock }} 份{{ plan.limit ? ' · 限购 ' + plan.limit + ' 份' : '' }}</view
              ></view
            >
            <view
              class="bc-primary buy"
              @tap="!supply(plan).reason && requireUser() && go('benefits/purchase', { plan: plan.id })"
              >{{ supply(plan).reason || '立即购卡' }}</view
            ></view
          ></template
        >
        <template v-else
          ><view class="bc-card"
            >领取后归当前账号，可为自己的家人预约。不能再次赠送。<view class="bc-note"
              >请于 {{ localTime(round.end) }} 前领取，领取不会激活本卡。</view
            ></view
          >
          <view class="bc-bar"
            ><view class="bc-primary bc-grow receive" @tap="respond('领取')">{{
              owner ? '确认领取' : '登录后领取'
            }}</view></view
          ></template
        >
      </template>
      <view v-else class="bc-card"
        ><view class="bc-title">{{ result || round?.status || '入口已失效' }}</view
        ><view class="bc-line mine" @tap="requireUser() && open({ tab: 'mine' })">我的套餐</view></view
      >
    </template>
    <template v-else-if="view === 'mine' || view === 'gift'">
      <template v-if="secondMine">
        <view v-if="!owner" class="cm-guest-wrap">
          <view class="cm-empty-stage">
            <image class="cm-empty-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
            <view class="cm-empty-title">登录后查看我的套餐</view>
            <view class="cm-empty-desc">登录后可查看本人持有的套餐卡、余次、有效期与购卡记录。</view>
            <view id="b-mine-login" class="cm-cta-solid" hover-class="cb-tap" aria-role="button" @tap="requireUser()">
              立即登录
            </view>
            <view class="cm-guest-secondary" hover-class="cb-tap" aria-role="button" @tap="openAllPlans">
              先逛在售套餐
            </view>
          </view>
        </view>
        <template v-else>
          <view class="cm-top-bar">
            <view v-if="ownedSummaries.length || saleRows.length" class="cm-top-head">
              <view class="cm-top-title-wrap">
                <text class="cm-top-title">我的套餐卡</text>
              </view>
              <view
                id="b-mine-shop"
                class="cm-shop-link"
                hover-class="cb-tap"
                aria-role="button"
                @tap="openAllPlans"
                >选购套餐 ›</view
              >
            </view>
            <view v-if="ownedSummaries.length || saleRows.length" class="cm-tabs">
              <view
                id="b-mine-tab-cards"
                class="cm-tab"
                :class="{ 'is-active': mineTab === 'cards' }"
                hover-class="cb-tap"
                aria-role="tab"
                :aria-selected="mineTab === 'cards'"
                @tap="mineTab = 'cards'"
              >
                <text>我的持卡</text>
                <text v-if="ownedSummaries.length" class="cm-tab-count">{{ ownedSummaries.length }}</text>
              </view>
              <view
                id="b-mine-tab-sales"
                class="cm-tab"
                :class="{ 'is-active': mineTab === 'sales' }"
                hover-class="cb-tap"
                aria-role="tab"
                :aria-selected="mineTab === 'sales'"
                @tap="mineTab = 'sales'"
              >
                <text>购卡记录</text>
                <text v-if="saleRows.length" class="cm-tab-count">{{ saleRows.length }}</text>
              </view>
            </view>
          </view>

          <view class="cm-body">
            <template v-if="mineTab === 'cards'">
              <view v-if="!ownedSummaries.length" class="cm-empty-stage">
                <image class="cm-empty-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
                <view class="cm-empty-title">还没有套餐卡</view>
                <view class="cm-empty-desc">购买套餐后可在此查看余次、有效期并直接预约。</view>
                <view
                  id="b-mine-empty-shop"
                  class="cm-cta-solid"
                  hover-class="cb-tap"
                  aria-role="button"
                  @tap="openAllPlans"
                  >选购套餐</view
                >
                <view
                  v-if="saleRows.length"
                  id="b-mine-empty-sales"
                  class="cm-empty-link"
                  hover-class="cb-tap"
                  aria-role="button"
                  @tap="mineTab = 'sales'"
                  >查看 {{ saleRows.length }} 笔购卡记录 ›</view
                >
              </view>
              <template v-else>
                <view class="cm-helper-row">
                  <text class="cm-helper-text">点开单张卡可预约使用，本人和家人都可用</text>
                </view>
                <view v-if="showMineFilters" class="cm-filter-row">
                  <view
                    v-for="f in [
                      { id: 'all', label: '全部 ' + ownedSummaries.length },
                      { id: 'active', label: '生效中 ' + activeCount },
                      { id: 'ended', label: '已结束 ' + endedCount },
                    ]"
                    :key="f.id"
                    :id="'b-mine-filter-' + f.id"
                    class="cm-filter-chip"
                    :class="{ 'is-active': effectiveMineFilter === f.id }"
                    hover-class="cb-tap"
                    aria-role="button"
                    @tap="mineFilter = f.id"
                    >{{ f.label }}</view
                  >
                </view>

                <view v-if="!filteredOwned.length" class="cm-filter-empty">
                  该分类暂无套餐卡
                </view>
                <view v-else class="cm-pass-list">
                  <view
                    v-for="item in filteredOwned"
                    :key="item.id"
                    :id="'b-pass-' + item.id"
                    class="cm-pass-card"
                    :class="{ 'is-ended': !item.active }"
                    hover-class="cb-tap"
                    aria-role="button"
                    @tap="openOwnedCard(item.id)"
                  >
                    <view class="cm-pass-head" :class="item.theme">
                      <view class="cm-pass-sheen" />
                      <view class="cm-pass-head-main">
                        <view class="cm-pass-name">{{ item.name }}</view>
                        <view class="cm-pass-sub">
                          <text class="cm-pass-label">{{ item.label }}</text>
                          <text
                            class="cm-source-tag"
                            :class="{ 'is-gift': item.isGiftedIn }"
                            >{{ item.sourceLabel }}</text
                          >
                        </view>
                      </view>
                      <view class="cm-pass-side">
                        <text
                          class="cm-state-pill"
                          :class="{
                            'is-waiting': item.state === '待激活',
                            'is-gift': item.state === '赠送中',
                            'is-refund': item.state === '退款中' || item.state === '售后冻结',
                            'is-held': item.state === '预约占用中',
                            'is-muted': !item.active,
                          }"
                          >{{ item.state }}</text
                        >
                        <image
                          class="cm-pass-crown"
                          src="/static/care/member-crown.svg"
                          mode="aspectFit"
                        />
                      </view>
                    </view>

                    <view class="cm-pass-body">
                      <view v-for="g in item.groups" :key="g.key" class="cm-group-row">
                        <view class="cm-group-left">
                          <view class="cm-group-title-line">
                            <text class="cm-group-name">{{ g.name }}</text>
                            <text v-if="g.scopeTag" class="cm-group-scope">{{ g.scopeTag }}</text>
                          </view>
                          <view v-if="g.serviceHint" class="cm-group-services">{{ g.serviceHint }}</view>
                        </view>
                        <view class="cm-group-right">
                          <text
                            class="cm-group-primary"
                            :class="{ 'is-frozen': item.isFrozen, 'is-muted': !item.active }"
                            >{{ g.primaryText }}</text
                          >
                          <text v-if="g.secondaryText" class="cm-group-secondary">{{ g.secondaryText }}</text>
                        </view>
                      </view>

                      <view
                        v-if="item.statusNotice"
                        class="cm-freeze-notice"
                        :class="{ 'is-refund': item.state === '退款中' }"
                        >{{ item.statusNotice }}</view
                      >

                      <view class="cm-pass-foot">
                        <view class="cm-pass-period">
                          <text
                            v-for="(seg, sIdx) in item.periodParts"
                            :key="sIdx"
                            class="cm-period-seg"
                            >{{ seg }}</text
                          >
                        </view>
                        <text class="cm-pass-action" :class="{ 'is-muted': !item.active }">{{
                          item.actionText
                        }}</text>
                      </view>
                    </view>
                  </view>
                </view>
              </template>
            </template>

            <template v-else>
              <view v-if="!saleRows.length" class="cm-sales-empty">
                <view class="cm-sales-empty-text">暂无购卡记录</view>
                <view class="cm-empty-link" hover-class="cb-tap" @tap="openAllPlans">去选购套餐 ›</view>
              </view>
              <view v-else class="cm-sales-list">
                <view
                  v-for="o in saleRows"
                  :key="o.no"
                  :id="'b-sale-' + o.no"
                  class="cm-sale-row"
                  hover-class="cb-tap"
                  aria-role="button"
                  @tap="openPurchaseRecord(o.no)"
                >
                  <view class="cm-sale-top">
                    <text class="cm-sale-name">{{ o.name }}</text>
                    <text
                      class="cm-sale-status"
                      :class="{ 'is-pending': o.pending || o.verifying, 'is-cancelled': o.status === '已取消' }"
                      >{{ o.statusText }} ›</text
                    >
                  </view>
                  <view class="cm-sale-bottom">
                    <view class="cm-sale-meta">
                      <text>{{ o.no }}</text>
                      <text v-if="o.created"> · {{ o.created }}</text>
                      <text v-if="o.giftedOut" class="cm-gifted-flag"> · 已赠出</text>
                    </view>
                    <text class="cm-sale-amount" :class="{ 'is-warn': o.amountInvalid }">{{
                      o.amountText
                    }}</text>
                  </view>
                </view>
              </view>
            </template>

            <view
              v-if="demoMode && owner === 'other'"
              id="b-mine-return-demo"
              class="cm-lab-return"
              hover-class="cb-tap"
              @tap="accountSlot('demo')"
              >开发预览 · 返回原购买账号 ›</view
            >
          </view>
        </template>
      </template>
      <template v-else>
      <view class="bc-hero"
        ><view class="bc-between"
          ><view class="bc-head">{{ view === 'gift' ? '可赠整卡' : '本人持有' }} · {{ cards.length }} 张</view
          ><view class="gold" @tap="open({})">购买套餐 ›</view></view
        ><view class="bc-sub">持卡人可为本人或家人预约，家人无需另行注册。</view></view
      >
      <view v-if="!cards.length" class="bc-card"
        >暂无{{ view === 'gift' ? '可赠的未激活整卡' : '持卡记录' }}</view
      >
      <view v-for="c in cards" :key="c.id" class="bc-card pass" hover-class="bc-press" @tap="open({ card: c.id })"
        ><view class="bc-between"
          ><view class="bc-title">{{ c.name }}</view
          ><text class="bc-tag">{{ passState(c, at) }}</text></view
        >
        <view v-for="g in groups(c)" :key="g.key || g.id" class="bc-row"
          >{{ g.group || g.name
          }}<text>可用 {{ left(g) }} · 已占 {{ g.held }} · 已用 {{ g.used }}</text></view
        >
        <view class="bc-note"
          >{{ cardLabel(c) }} · {{
            c.expires
              ? '有效至 ' + localTime(c.expires)
              : c.activateBy
                ? '激活截止 ' + localTime(c.activateBy)
                : '首用激活'
          }}
          ›</view
        ></view
      >
      <view class="bc-card" v-if="sales.length && view === 'mine'"
        ><view class="bc-title">我的购卡单</view>
        <view class="bc-row sale" v-for="o in sales" :key="o.no" @tap="go('benefits/purchase', { no: o.no })"
          ><view
            >{{ o.name
            }}<view class="bc-note"
              >{{ o.no }}{{ o.card && !owned.some((x) => x.id === o.card) ? ' · 已赠出' : '' }}</view
            ></view
          ><text>{{ o.status }}　¥{{ money(o.amount) }} ›</text></view
        ></view
      >
      <view v-if="demoMode && owner === 'other'" class="lab return" @tap="accountSlot('demo')"
        >开发预览 · 返回原购买账号 ›</view
      >
      </template>
    </template>
    <template v-else-if="view === 'card'">
      <template v-if="secondCardDetail">
        <view v-if="!owner" class="cd-shell">
          <view class="cm-empty-stage">
            <image class="cm-empty-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
            <view class="cm-empty-title">登录后查看持卡详情</view>
            <view class="cm-empty-desc">登录后可核对本人持有的套餐卡余次、有效期与可用服务。</view>
            <view
              id="b-card-login"
              class="cm-cta-solid"
              hover-class="cb-tap"
              aria-role="button"
              @tap="requireUser()"
              >立即登录</view
            >
            <view
              class="cm-guest-secondary"
              hover-class="cb-tap"
              aria-role="button"
              @tap="goHomeFresh"
              >返回首页</view
            >
          </view>
        </view>
        <view v-else-if="!card || !cardDetail" id="b-card-missing" class="cd-shell">
          <view class="cb-empty cd-missing-card">
            <view class="cb-empty-title">无法查看此套餐卡</view>
            <view class="cb-empty-desc">该卡可能已赠出给他人、不存在，或不在当前登录账号名下。</view>
            <view class="cb-empty-actions">
              <view
                id="b-card-back-mine"
                class="cb-cta-soft cb-empty-btn"
                hover-class="cb-tap"
                aria-role="button"
                @tap="openMine"
                >我的套餐</view
              >
              <view
                class="cb-outline-btn cb-empty-btn"
                hover-class="cb-tap"
                aria-role="button"
                @tap="back"
                >返回上一页</view
              >
            </view>
          </view>
        </view>
        <view v-else class="cd-shell">
          <!-- 按相邻 B 页面（E06 暖色卡面 / E08 持卡卡片 / E07 暖白分层）补全 -->
          <view
            id="b-card-hero"
            class="cd-hero-card"
            :class="[cardDetail.theme, { 'is-ended': !cardDetail.active }]"
          >
            <view class="cd-hero-sheen" />
            <view class="cd-hero-top">
              <view class="cd-hero-main">
                <view class="cd-hero-name">{{ cardDetail.name }}</view>
                <view class="cd-hero-tags">
                  <text class="cd-card-no">{{ cardDetail.label }}</text>
                  <text
                    class="cd-source-pill"
                    :class="{ 'is-gift': cardDetail.isGiftedIn }"
                    >{{ cardDetail.sourceLabel }}</text
                  >
                </view>
              </view>
              <text
                id="b-card-state"
                class="cd-state-pill"
                :class="{
                  'is-waiting': cardDetail.state === '待激活',
                  'is-gift': cardDetail.state === '赠送中',
                  'is-refund': cardDetail.state === '退款中' || cardDetail.state === '售后冻结',
                  'is-held': cardDetail.state === '预约占用中',
                  'is-muted': !cardDetail.active,
                }"
                >{{ cardDetail.state }}</text
              >
            </view>
            <view class="cd-hero-bottom">
              <view class="cd-hero-foot">
                <view class="cd-hero-period">
                  <text
                    v-for="(seg, pIdx) in cardDetail.periodParts"
                    :key="pIdx"
                    class="cd-period-seg"
                    >{{ seg }}</text
                  >
                </view>
                <view v-if="cardDetail.activationHint" class="cd-hero-hint">{{
                  cardDetail.activationHint
                }}</view>
              </view>
              <image
                class="cd-hero-crown"
                src="/static/care/member-crown.svg"
                mode="aspectFit"
              />
            </view>
          </view>

          <view
            v-if="cardDetail.statusNotice"
            class="cd-notice-bar"
            :class="{
              'is-refund': cardDetail.state === '退款中' || cardDetail.state === '售后冻结',
              'is-muted': !cardDetail.active,
            }"
          >
            <text class="cd-notice-text">{{ cardDetail.statusNotice }}</text>
          </view>

          <view v-if="activeGiftRound" id="b-card-gift-progress" class="cd-card cd-gift-card">
            <view class="cd-card-head">
              <text class="cd-card-title">赠送进度</text>
              <text class="cd-gift-no">{{ activeGiftRound.no }}</text>
            </view>
            <view class="cd-gift-meta">
              <text class="cd-gift-deadline"
                >领取截止 {{ localTime(activeGiftRound.end) }} · 重发不延期</text
              >
            </view>
            <view class="cd-gift-actions">
              <button
                id="b-card-share"
                class="cd-btn-primary"
                @tap="showGiftPanel('分享赠卡')"
                hover-class="cb-tap"
                >微信分享给好友</button
              >
              <view
                id="b-card-withdraw"
                class="cd-btn-outline"
                hover-class="cb-tap"
                aria-role="button"
                @tap="showGiftPanel('撤回赠送')"
                >撤回赠送</view
              >
            </view>
            <view
              v-if="demoMode"
              id="b-card-local-receive"
              class="cd-lab-link"
              hover-class="cb-tap"
              aria-role="button"
              @tap="localReceive"
              >开发预览 · 用另一个账号打开领取 ›</view
            >
          </view>

          <view class="cd-section-label">
            <text class="cd-section-title">{{
              cardDetail.multi ? '分组次数与可用服务' : '可用次数与服务'
            }}</text>
            <text v-if="cardDetail.multi" class="cd-section-sub">{{
              cardDetail.groups.length + ' 组独立计次'
            }}</text>
          </view>

          <view
            v-for="g in cardDetail.groups"
            :key="g.renderKey"
            class="cd-card cd-group-card"
            :class="{ 'is-ended': !cardDetail.active }"
          >
            <view class="cd-group-head">
              <view class="cd-group-title-wrap">
                <text class="cd-group-name">{{ g.name }}</text>
                <text v-if="g.scopeTag" class="cd-scope-tag">{{ g.scopeTag }}</text>
              </view>
              <text v-if="g.minutes" class="cd-group-duration">每次 {{ g.minutes }} 分钟</text>
            </view>
            <view v-if="g.scopeDesc" class="cd-group-desc">{{ g.scopeDesc }}</view>

            <view class="cd-metrics">
              <view v-for="mItem in g.metrics" :key="mItem.label" class="cd-metric">
                <text class="cd-metric-val" :class="'is-' + mItem.tone">{{ mItem.value }}</text>
                <text class="cd-metric-label">{{ mItem.label }}</text>
              </view>
            </view>

            <view class="cd-svc-list">
              <view
                v-for="svc in g.items"
                :key="svc.id"
                :id="'b-card-use-' + (g.key || 'default') + '-' + svc.id"
                class="cd-svc-row"
                :class="{ 'is-disabled': !svc.bookable }"
                :hover-class="svc.bookable ? 'cb-tap' : 'none'"
                :aria-role="svc.bookable ? 'button' : 'text'"
                :aria-disabled="!svc.bookable"
                @tap="svc.bookable && book(g.raw, svc.id)"
              >
                <view class="cd-svc-info">
                  <text class="cd-svc-name" :class="{ 'is-error': !svc.valid || svc.stopped }">{{
                    svc.name
                  }}</text>
                  <text
                    v-if="svc.note"
                    class="cd-svc-note"
                    :class="{ 'is-error': !svc.valid || svc.stopped }"
                    >{{ svc.note }}</text
                  >
                </view>
                <text
                  class="cd-svc-btn"
                  :class="{ 'is-primary': svc.bookable, 'is-error': !svc.valid || svc.stopped }"
                  >{{ svc.actionText }}</text
                >
              </view>
            </view>
          </view>

          <view class="cd-card cd-actions-card">
            <view
              v-if="canGiftCard"
              id="b-card-gift"
              class="cd-action-row"
              hover-class="cb-tap"
              aria-role="button"
              @tap="selectGift(card.id)"
            >
              <view class="cd-action-left">
                <text class="cd-action-title">整卡赠送</text>
                <text class="cd-action-desc">未激活整卡可赠亲友，领取不激活</text>
              </view>
              <text class="cd-action-link">去赠送 ›</text>
            </view>
            <view
              v-if="isOriginalBuyer && cardSale"
              id="b-card-receipt"
              class="cd-action-row"
              hover-class="cb-tap"
              aria-role="button"
              @tap="openCardReceipt"
            >
              <view class="cd-action-left">
                <text class="cd-action-title">原购卡单</text>
                <text class="cd-action-desc">{{ cardSale.no }}</text>
              </view>
              <text class="cd-action-meta">查看 ›</text>
            </view>
            <view
              v-if="isOriginalBuyer && cardSale && cardSale.status === '已完成'"
              id="b-card-after"
              class="cd-action-row"
              hover-class="cb-tap"
              aria-role="button"
              @tap="openCardAfterSale"
            >
              <view class="cd-action-left">
                <text class="cd-action-title">申请售后 / 退款</text>
                <text class="cd-action-desc">{{
                  cardSalePendingRefund ? '已有售后办理中，点此查看进度' : '整卡或分组退款按原单核算'
                }}</text>
              </view>
              <text class="cd-action-meta">{{ cardSalePendingRefund ? '查看进度 ›' : '去办理 ›' }}</text>
            </view>
            <view id="b-card-consult" class="cd-action-row is-consult">
              <custom-consultation class="cd-consult-host">
                <view class="cd-consult-inner" hover-class="cb-tap">
                  <view class="cd-action-left">
                    <text class="cd-action-title">{{
                      card.void ? '售后咨询' : '延期与售后咨询'
                    }}</text>
                    <text class="cd-action-desc">{{
                      card.void
                        ? '退款、停履约或归属问题联系客服'
                        : '延期、停履约或归属问题联系客服'
                    }}</text>
                  </view>
                  <text class="cd-action-meta">联系客服 ›</text>
                </view>
              </custom-consultation>
            </view>
          </view>


        </view>
      </template>
      <template v-else-if="card">
        <pass-third v-if="thirdAppearance" :title="card.name" :badge="passState(card, at)"
          :subtitle="cardLabel(card) + ' · ' + (card.buyer && card.buyer !== owner ? '好友赠送' : '本人购买')"
          :detail="card.expires ? '有效至 ' + localTime(card.expires) : '首次核销起 ' + validity(card) + (card.activateBy ? ' · 请于 ' + localTime(card.activateBy) + ' 前激活' : '')" />
        <view v-else class="bc-hero"
          ><view class="bc-between"
            ><view class="bc-head bc-grow">{{ card.name }}</view
            ><text class="gold">{{ passState(card, at) }}</text></view
          >
          <view class="bc-sub"
            >{{ cardLabel(card) }} · {{ card.buyer && card.buyer !== owner ? '好友赠送' : '本人购买' }}</view
          >
          <view class="bc-sub">{{
            card.expires
              ? '有效至 ' + localTime(card.expires)
              : '首次核销起 ' +
                validity(card) +
                (card.activateBy ? ' · 请于 ' + localTime(card.activateBy) + ' 前激活' : '')
          }}</view></view
        >
        <view v-for="g in groups(card)" :key="g.key || g.id" class="bc-card">
          <view class="bc-title">{{ g.group || g.name }}{{ g.ids.length > 1 ? ' · 共享次数' : '' }}</view>
          <view class="counts"
            ><view v-for="(v, i) in [left(g), g.held, g.used]" :key="i"
              ><view class="strong">{{ v }}</view
              >{{ ['可用', '已占', '已用'][i] }}</view
            ></view
          >
          <view v-if="g.locked || g.revoked" class="bc-note"
            >售后冻结 {{ g.locked || 0 }} · 已作废 {{ g.revoked || 0 }}</view
          >
          <view v-for="id in g.ids" :key="id" class="bc-row use" @tap="book(g, id)"
            >{{ service(id)?.name || '体验陪诊'
            }}<text class="bc-link">{{
              service(id) && left(g) && ['待激活', '可使用'].includes(passState(card, at))
                ? '预约 ›'
                : '暂不可约'
            }}</text></view
          >
        </view>
        <view class="bc-card" v-if="round">
          <view class="bc-title">赠送中 · {{ round.no }}</view
          ><view class="bc-note">领取截止 {{ localTime(round.end) }}，再次分享不会延期。</view>
          <button class="bc-primary" open-type="share">微信分享</button
          ><view class="bc-row withdraw" @tap="showGiftPanel('撤回赠送')">撤回赠送<text>›</text></view>
          <view class="lab preview" v-if="demoMode" @tap="localReceive"
            >开发预览 · 用另一个账号打开 ›</view
          ></view
        >
        <view class="bc-card">
          <view v-if="!giftReason(a, card)" class="bc-row gift" @tap="panel = '确认赠送'"
            >整卡赠送<text class="bc-link">赠给亲友 ›</text></view
          >
          <view
            v-if="card.buyer === owner"
            class="bc-row receipt"
            @tap="go('benefits/purchase', { no: card.order })"
            >购卡单与售后<text>›</text></view
          >
          <custom-consultation
            ><view class="bc-row">延期与售后咨询<text>联系客服 ›</text></view></custom-consultation
          ></view
        >
        <custom-panel v-if="panel" :title="panel" @close="closePanel">
          <view class="bc-note">{{ card.name }} · 共 {{ remaining(card) }} 次</view>
          <view class="bc-note">{{
            round ? '撤回后原分享入口立即失效。' : '发起后本卡冻结。对方领取后您不能再使用，也不能自行取回。'
          }}</view>
          <view class="bc-primary confirm" @tap="panel === '撤回赠送' ? respond('撤回') : start()">{{
            panel
          }}</view></custom-panel
        >
      </template>
      <view v-else class="bc-card" @tap="back">无权使用此卡，返回查看最新记录 ›</view>
    </template>
    <view v-else class="bc-card" @tap="back">无权使用此卡，返回查看最新记录 ›</view>
    <custom-panel v-if="secondPage && panel" second :title="panel" @close="closePanel">
      <view v-if="panel === '分享赠卡'" class="cg-sharing">
        <view class="cg-options">
          <view id="gift-friend" class="cg-option" hover-class="cb-tap" @tap="localReceive(false)">
            <view class="cg-tile"><image src="/static/care/gift-friend.svg" mode="aspectFit" /></view>
            模拟好友打开
          </view>
          <view id="gift-self" class="cg-option" hover-class="cb-tap" @tap="localReceive(true)">
            <view class="cg-tile"><image src="/static/care/gift-preview.svg" mode="aspectFit" /></view>
            本人预览
          </view>
        </view>
        <view class="cg-note">仅本机预览，好友打开会切换到另一个测试账号</view>
      </view>
      <view v-else-if="incoming" class="cd-panel-body">
        <view class="cd-panel-summary">{{ incoming.name }} · {{ cardLabel(incoming) }}</view>
        <view class="cd-panel-note">撤回后原分享链接立即失效，本卡解除冻结，归属不变。</view>
        <view class="cd-panel-actions">
          <view id="b-card-panel-cancel" class="cd-btn-outline" hover-class="cb-tap" @tap="closePanel">取消</view>
          <view id="gift-revoke" class="cd-btn-primary" hover-class="cb-tap" @tap="respond('撤回')">确认撤回</view>
        </view>
      </view>
      <view v-else class="cg-hint">本轮赠送已结束，请查看最新进度。</view>
    </custom-panel>
  </view>
  <view v-else-if="secondAppearance" class="care-page cards-b-page cb-stale-page">
    <view class="cb-list-shell">
      <view class="cb-empty">
        <view class="cb-empty-title">当前页面已失效</view>
        <view class="cb-empty-desc">登录账号或身份已发生变化，请返回首页重新查看。</view>
        <view class="cb-empty-actions">
          <view class="cm-cta-solid cm-stale-btn" hover-class="cb-tap" @tap="goHomeFresh">返回首页</view>
        </view>
      </view>
    </view>
  </view>
  <custom-page-status v-else-if="thirdAppearance" theme-class="entry-third" kind="empty" title="当前页面已失效"
    description="登录账号或身份已变化，请从首页重新进入。" primary="返回首页" @primary="go('index/index', {}, true)" />
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <live-cards
    :second="secondAppearance"
    :third="thirdAppearance"
    :state="liveState"
    :status-title="liveStatusTitle"
    :status-hint="liveStatusHint"
    :can-retry="liveCanRetry"
    :tab="liveTab"
    :cards="liveCards"
    :purchases="livePurchases"
    :expanded-id="liveExpandedId"
    :scope="liveScope"
    :cards-page="liveCardsPage"
    :purchases-page="livePurchasesPage"
    @retry="liveReload"
    @select-tab="liveSelectTab"
    @toggle="liveToggleExpand"
    @more="liveLoadMore"
    @purchase="livePurchase"
  />
  <!-- #endif -->
</template>
<style scoped lang="scss">
/* #ifdef PEIZHEN_PREVIEW */
@import "./benefits.scss";
@import "./gift.scss";
.cover {
  background: linear-gradient(145deg, var(--care-brand), #123d30 25%, var(--care-accent));
  border-radius: 0 !important;
}
.cover .bc-icon {
  height: 62px;
  width: 62px;
  margin-bottom: 9px;
}
.mark {
  position: absolute;
  right: -32px;
  top: -10px;
  width: 168px;
  height: 168px;
  opacity: 0.12;
}
.include {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  margin: 12px 0;
  font-size: 14px;
  color: #3f594c;
}
.include image {
  width: 16px;
  height: 16px;
}
.num {
  background: #e4f1e9;
  border-radius: 50%;
  width: 22px;
  line-height: 22px;
  font-size: 12px;
  text-align: center;
  color: #1a775b;
}
.counts {
  display: flex;
  justify-content: space-around;
  text-align: center;
  font-size: 12px;
  color: #63796e;
  background: #f1f7f3;
  padding: 12px;
  border-radius: 12px;
}
.counts .strong {
  font-size: 22px;
  margin-bottom: 4px;
}

/* 外观 B · E05 套餐列表与 E06 套餐详情（复刻阶段，保留图 12/13/14/15 构图） */
.cards-b-page {
  --cb-bg: #faf7f2;
  --cb-surface: #ffffff;
  --cb-ink: #2c241d;
  --cb-ink-strong: #4a2a0b;
  --cb-muted: #66584b;
  --cb-accent: #a6460f;
  --cb-line: #efe4d6;
  --cb-soft-bg: #fff5e8;
  --cb-soft-border: #ebcda8;
  --cb-cta-start: #ef9148;
  --cb-cta-end: #e76f28;
  --cb-shadow: 0 8rpx 26rpx rgba(94, 52, 18, 0.055);
  background: var(--cb-bg);
  color: var(--cb-ink);
  min-height: 100vh;
  padding-bottom: 0;
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.cards-b-page .care-header {
  background: #ffffff;
  color: var(--cb-ink);
  border-bottom: 1px solid #f4ede3;
}
.cb-tap {
  opacity: 0.78;
}

/* E05 列表 */
.cb-list-shell {
  padding: 20rpx 28rpx 44rpx;
  padding-bottom: calc(44rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(44rpx + env(safe-area-inset-bottom));
}
.cb-list-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  padding: 0 4rpx;
  margin-bottom: 16rpx;
}
.cb-list-title-wrap {
  display: flex;
  align-items: baseline;
  gap: 12rpx;
  min-width: 0;
}
.cb-list-title {
  font-size: max(17px, 34rpx);
  font-weight: 700;
  color: var(--cb-ink);
}
.cb-list-count {
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
}
.cb-mine-link {
  display: inline-flex;
  align-items: center;
  min-height: 44px;
  padding: 0 8rpx;
  font-size: max(13px, 26rpx);
  font-weight: 550;
  color: var(--cb-accent);
  flex-shrink: 0;
  user-select: none;
}
.cb-plan-list {
  display: flex;
  flex-direction: column;
  gap: 20rpx;
}
.cb-plan-card {
  display: flex;
  align-items: flex-start;
  gap: 22rpx;
  background: var(--cb-surface);
  border-radius: 24rpx;
  padding: 22rpx;
  box-shadow: var(--cb-shadow);
}
.cb-plan-photo {
  width: 132rpx;
  height: 132rpx;
  border-radius: 16rpx;
  flex-shrink: 0;
  background: #f6ede1;
}
.cb-plan-body {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 8rpx;
}
.cb-plan-top {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 12rpx;
}
.cb-plan-name {
  flex: 1;
  min-width: 0;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  color: var(--cb-ink);
  line-height: 1.32;
}
.cb-pill-tag {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(11px, 20rpx);
  font-weight: 600;
  color: var(--cb-accent);
  background: #fff1e2;
  padding: 4rpx 12rpx;
  border-radius: 999rpx;
}
.cb-pill-tag.is-muted {
  color: #6b635b;
  background: #f0ece7;
}
.cb-plan-desc {
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
  line-height: 1.45;
}
.cb-plan-meta {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8rpx 8rpx;
  font-size: max(11px, 21rpx);
  color: #6c5b4c;
  line-height: 1.35;
}
.cb-meta-part {
  white-space: nowrap;
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: #f6f0e8;
}
.cb-meta-gift {
  white-space: nowrap;
  font-size: max(10px, 20rpx);
  font-weight: 600;
  color: #9c410b;
  background: #fff1e0;
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
}
.cb-plan-foot {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 8rpx 14rpx;
  margin-top: 4rpx;
}
.cb-plan-price-wrap {
  display: inline-flex;
  align-items: baseline;
  color: #c84e12;
  font-weight: 700;
}
.cb-yen {
  font-size: max(12px, 24rpx);
  margin-right: 2rpx;
}
.cb-plan-price {
  font-size: max(18px, 36rpx);
  line-height: 1.1;
}
.cb-plan-unit {
  font-size: max(11px, 22rpx);
  font-weight: 500;
  color: var(--cb-muted);
  margin-left: 2rpx;
}
.cb-plan-stock {
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  flex: 1;
  min-width: 0;
}
.cb-plan-go {
  flex-shrink: 0;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: var(--cb-accent);
  white-space: nowrap;
}
.cb-plan-go.is-muted {
  color: var(--cb-muted);
}

/* 空态与失效兜底 */
.cb-empty {
  margin-top: 48rpx;
  background: var(--cb-surface);
  border-radius: 28rpx;
  padding: 56rpx 36rpx;
  text-align: center;
  box-shadow: var(--cb-shadow);
}
.cb-empty-title {
  font-size: max(16px, 32rpx);
  font-weight: 650;
  color: var(--cb-ink);
}
.cb-empty-desc {
  margin-top: 14rpx;
  font-size: max(13px, 26rpx);
  color: var(--cb-muted);
  line-height: 1.6;
}
.cb-empty-actions {
  display: flex;
  flex-wrap: wrap;
  justify-content: center;
  gap: 18rpx;
  margin-top: 34rpx;
}
.cb-empty-btn {
  min-width: 200rpx;
  padding: 0 32rpx;
}
.cb-outline-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  border-radius: 999rpx;
  border: 1px solid #dfd3c5;
  background: #ffffff;
  color: var(--cb-ink);
  font-size: max(14px, 27rpx);
  font-weight: 550;
  user-select: none;
}

/* E06 详情 */
.cb-detail {
  min-height: calc(100vh - 64px);
  display: flex;
  flex-direction: column;
}
.cb-detail-scroll {
  flex: 1;
  padding-bottom: 48rpx;
  padding-bottom: calc(48rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(48rpx + env(safe-area-inset-bottom));
}
.cb-detail-scroll.has-dock {
  padding-bottom: 168rpx;
  padding-bottom: calc(168rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(168rpx + env(safe-area-inset-bottom));
}
.cb-hero-area {
  padding: 16rpx 0 10rpx;
  background: linear-gradient(180deg, #ffffff 0%, #fcf8f3 100%);
}
.cb-swiper {
  height: 364rpx;
}
.cb-slide {
  padding: 0 10rpx;
  box-sizing: border-box;
  height: 100%;
}
.cb-single-wrap {
  padding: 0 32rpx;
}
.cb-pass-card {
  position: relative;
  overflow: hidden;
  height: 100%;
  min-height: 0;
  border-radius: 24rpx;
  padding: 0 28rpx 20rpx;
  display: flex;
  flex-direction: column;
  justify-content: space-between;
  color: var(--cb-ink-strong);
  box-shadow: 0 10rpx 24rpx rgba(130, 74, 24, 0.11);
  opacity: 0.9;
  transition: transform 220ms ease-out, opacity 220ms ease-out;
}
.cb-pass-card.is-active {
  opacity: 1;
}
.cb-pass-card.theme-apricot {
  background: linear-gradient(135deg, #f5cfb0 0%, #f9e4d1 55%, #f3d2b6 100%);
}
.cb-pass-card.theme-gold {
  background: linear-gradient(135deg, #f8e4a8 0%, #fcf2cf 56%, #f2d48c 100%);
}
.cb-pass-card.theme-honey {
  background: linear-gradient(135deg, #f2d4a6 0%, #faf0db 52%, #e9c58e 100%);
}
.cb-pass-card.theme-peach {
  background: linear-gradient(135deg, #f7cfc2 0%, #fde9e1 55%, #f2c3b3 100%);
}
.cb-pass-card.theme-sand {
  background: linear-gradient(135deg, #e9dac5 0%, #f7efe2 58%, #dfcbb0 100%);
}
.cb-sheen {
  position: absolute;
  top: -40rpx;
  bottom: -40rpx;
  left: 38%;
  width: 96rpx;
  background: linear-gradient(90deg, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, 0.36) 50%, rgba(255, 255, 255, 0) 100%);
  transform: rotate(22deg);
  pointer-events: none;
}
.cb-card-top {
  position: relative;
  z-index: 1;
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 12rpx;
  margin-left: -28rpx;
  margin-right: 0;
}
.cb-valid-badge {
  background: rgba(114, 62, 18, 0.8);
  color: #fffaf2;
  font-size: max(11px, 21rpx);
  font-weight: 550;
  padding: 8rpx 20rpx 8rpx 22rpx;
  border-radius: 0 0 18rpx 0;
  white-space: nowrap;
}
.cb-card-tag {
  background: rgba(255, 251, 244, 0.94);
  color: #98420c;
  font-size: max(11px, 20rpx);
  font-weight: 600;
  padding: 4rpx 14rpx;
  border-radius: 999rpx;
  flex-shrink: 0;
  white-space: nowrap;
  margin-top: 8rpx;
}
.cb-card-tag.is-muted {
  background: rgba(78, 67, 58, 0.88);
  color: #ffffff;
}
.cb-card-name {
  position: relative;
  z-index: 1;
  margin-top: 10rpx;
  font-size: max(19px, 40rpx);
  font-weight: 800;
  font-style: italic;
  line-height: 1.2;
  color: #4a2808;
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.cb-card-desc {
  position: relative;
  z-index: 1;
  align-self: flex-start;
  max-width: calc(100% - 168rpx);
  margin-top: 6rpx;
  background: rgba(126, 72, 22, 0.72);
  color: #fffaf3;
  font-size: max(11px, 21rpx);
  font-weight: 500;
  line-height: 1.32;
  padding: 5rpx 16rpx;
  border-radius: 999rpx;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.cb-card-bottom {
  position: relative;
  z-index: 1;
  margin-top: auto;
  padding-top: 8rpx;
  padding-right: 164rpx;
}
.cb-price-label {
  display: flex;
  align-items: center;
  gap: 8rpx;
  font-size: max(11px, 22rpx);
  color: #5e3610;
  font-weight: 550;
}
.cb-diamond {
  display: inline-block;
  width: 10rpx;
  height: 10rpx;
  border: 1.5px solid #744415;
  transform: rotate(45deg);
  flex-shrink: 0;
}
.cb-price-row {
  display: flex;
  align-items: baseline;
  gap: 4rpx;
  margin-top: 4rpx;
  color: #462406;
}
.cb-price-yen {
  font-size: max(15px, 29rpx);
  font-weight: 700;
}
.cb-price-num {
  font-size: max(22px, 44rpx);
  font-weight: 800;
  line-height: 1.06;
}
.cb-price-unit {
  font-size: max(12px, 23rpx);
  font-weight: 500;
  color: #623914;
  margin-left: 4rpx;
}
.cb-crown {
  position: absolute;
  right: 20rpx;
  bottom: 16rpx;
  width: 172rpx;
  height: 166rpx;
  pointer-events: none;
  opacity: 0.96;
}
.cb-dots {
  display: flex;
  justify-content: center;
  align-items: center;
  gap: 10rpx;
  margin-top: 14rpx;
}
.cb-dot {
  width: 10rpx;
  height: 10rpx;
  border-radius: 999rpx;
  background: #e2d3c0;
  transition: width 180ms ease-out, background-color 180ms ease-out;
}
.cb-dot.is-active {
  width: 28rpx;
  background: #e57c35;
}

/* 橙色操作区 */
.cb-action-area {
  padding: 14rpx 28rpx 4rpx;
}
.cb-cta-main {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 46px;
  border-radius: 999rpx;
  background: linear-gradient(90deg, var(--cb-cta-start) 0%, var(--cb-cta-end) 100%);
  color: #ffffff;
  font-size: max(16px, 31rpx);
  font-weight: 650;
  box-shadow: 0 8rpx 20rpx rgba(231, 111, 40, 0.22);
  user-select: none;
}
.cb-cta-main.is-disabled {
  background: #e5ded6;
  color: #62584f;
  box-shadow: none;
}
.cb-cta-main.is-handed-off {
  opacity: 0;
  pointer-events: none;
}
.cb-action-meta {
  text-align: center;
  margin-top: 12rpx;
  font-size: max(12px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.45;
}
.cb-quick-links {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 32rpx;
  margin-top: 2rpx;
}
.cb-quick-link {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  padding: 0 8rpx;
  font-size: max(13px, 26rpx);
  font-weight: 550;
  color: var(--cb-accent);
  white-space: nowrap;
  user-select: none;
}

/* 适用服务白卡 */
.cb-scope-card {
  margin: 14rpx 28rpx 0;
  background: var(--cb-surface);
  border-radius: 28rpx;
  padding: 30rpx 28rpx;
  box-shadow: var(--cb-shadow);
}
.cb-scope-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 10rpx 16rpx;
  margin-bottom: 14rpx;
}
.cb-scope-title {
  font-size: max(16px, 32rpx);
  font-weight: 700;
  color: var(--cb-ink);
}
.cb-scope-meta {
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
  white-space: nowrap;
}
.cb-svc-duration {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
}
.cb-group-block + .cb-group-block {
  margin-top: 22rpx;
  padding-top: 22rpx;
  border-top: 0.5px solid var(--cb-line);
}
.cb-group-strip {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  background: #fdf6ee;
  border-radius: 14rpx;
  padding: 12rpx 18rpx;
}
.cb-group-name {
  flex: 1;
  min-width: 0;
  font-size: max(14px, 28rpx);
  font-weight: 650;
  color: var(--cb-ink-strong);
}
.cb-group-quota {
  flex-shrink: 0;
  font-size: max(12px, 24rpx);
  font-weight: 650;
  color: var(--cb-accent);
  white-space: nowrap;
}
.cb-group-hint {
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
  margin: 10rpx 4rpx 8rpx;
  line-height: 1.5;
}
.cb-group-hint.is-single {
  margin: 0 0 12rpx;
}
.cb-svc-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18rpx;
  padding: 18rpx 4rpx;
  border-bottom: 0.5px solid #f4eee6;
}
.cb-svc-row:last-child {
  border-bottom: none;
  padding-bottom: 4rpx;
}
.cb-svc-main {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4rpx;
}
.cb-svc-name {
  font-size: max(14px, 29rpx);
  color: var(--cb-ink);
  font-weight: 500;
  line-height: 1.4;
}
.cb-svc-sub {
  font-size: max(12px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.4;
}
.cb-svc-quota {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(13px, 27rpx);
  font-weight: 600;
  color: var(--cb-accent);
}

/* 可比节省额条（仅严格同款等值可比时展示） */
.cb-savings-strip {
  margin: 18rpx 28rpx 0;
  padding: 20rpx 26rpx;
  border-radius: 20rpx;
  background: #fff4e4;
}
.cb-savings-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 8rpx 16rpx;
}
.cb-savings-badge {
  font-size: max(14px, 27rpx);
  font-weight: 700;
  color: #a4490f;
}
.cb-savings-avg {
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: #7c491d;
}
.cb-savings-note {
  margin-top: 8rpx;
  font-size: max(12px, 23rpx);
  color: #6b5239;
  line-height: 1.55;
}

/* 使用说明 */
.cb-usage-section {
  padding: 28rpx 30rpx 12rpx;
}
.cb-usage-title {
  font-size: max(14px, 27rpx);
  font-weight: 650;
  color: var(--cb-ink);
  margin-bottom: 14rpx;
}
.cb-usage-block + .cb-usage-block {
  margin-top: 18rpx;
}
.cb-usage-label {
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: #5c4b3b;
  margin-bottom: 6rpx;
}
.cb-usage-text {
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
  line-height: 1.7;
}
.cb-step-row {
  display: flex;
  align-items: flex-start;
  gap: 12rpx;
  margin-top: 10rpx;
}
.cb-step-num {
  flex-shrink: 0;
  width: 34rpx;
  height: 34rpx;
  line-height: 34rpx;
  text-align: center;
  border-radius: 50%;
  background: #f5e5d2;
  color: #9e4b11;
  font-size: max(11px, 20rpx);
  font-weight: 700;
  margin-top: 3rpx;
}
.cb-step-text {
  flex: 1;
  min-width: 0;
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
  line-height: 1.55;
}

/* 底部购买栏（图 13 / 图 15 浅暖奶油胶囊，仅首按钮离屏后展示） */
.cb-bottom-dock {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 8;
  background: var(--cb-bg);
  border-top: 0.5px solid #efe5d8;
  padding: 16rpx 28rpx 18rpx;
  padding-bottom: calc(18rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(18rpx + env(safe-area-inset-bottom));
}
.cb-cta-soft {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 46px;
  border-radius: 999rpx;
  background: var(--cb-soft-bg);
  border: 1px solid var(--cb-soft-border);
  color: #983d0a;
  font-size: max(15px, 29rpx);
  font-weight: 650;
  user-select: none;
}

/* 外观 B · E08 我的套餐（复刻图 06/16 空态与图 07 记录切换，沿用 E06 暖色卡面） */
.cm-top-bar {
  background: #ffffff;
  border-bottom: 1px solid #f2ebe1;
}
.cm-top-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  padding: 18rpx 28rpx 8rpx;
}
.cm-top-title-wrap {
  display: flex;
  align-items: baseline;
  gap: 12rpx;
  min-width: 0;
}
.cm-top-title {
  font-size: max(18px, 36rpx);
  font-weight: 700;
  color: var(--cb-ink);
}
.cm-top-count {
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
}
.cm-shop-link {
  display: inline-flex;
  align-items: center;
  min-height: 44px;
  padding: 0 6rpx;
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: var(--cb-accent);
  white-space: nowrap;
  flex-shrink: 0;
  user-select: none;
}
.cm-tabs {
  display: flex;
  padding: 0 28rpx;
  gap: 36rpx;
}
.cm-tab {
  position: relative;
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  min-height: 44px;
  font-size: max(14px, 28rpx);
  color: var(--cb-muted);
  font-weight: 500;
  user-select: none;
}
.cm-tab.is-active {
  color: var(--cb-accent);
  font-weight: 650;
}
.cm-tab.is-active::after {
  content: '';
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  height: 5rpx;
  border-radius: 999rpx;
  background: var(--cb-cta-end);
}
.cm-tab-count {
  font-size: max(11px, 21rpx);
  color: inherit;
  opacity: 0.85;
}
.cm-guest-wrap {
  padding: 40rpx 28rpx;
}
.cm-body {
  padding: 18rpx 28rpx 48rpx;
  padding-bottom: calc(48rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(48rpx + env(safe-area-inset-bottom));
}
.cm-empty-stage {
  padding: 86rpx 36rpx 60rpx;
  display: flex;
  flex-direction: column;
  align-items: center;
  text-align: center;
}
.cm-empty-crown {
  width: 108rpx;
  height: 104rpx;
  opacity: 0.72;
  margin-bottom: 24rpx;
}
.cm-empty-title {
  font-size: max(16px, 32rpx);
  font-weight: 650;
  color: var(--cb-ink);
}
.cm-empty-desc {
  margin-top: 12rpx;
  font-size: max(13px, 25rpx);
  line-height: 1.6;
  color: var(--cb-muted);
  max-width: 520rpx;
}
.cm-cta-solid {
  margin-top: 40rpx;
  width: 100%;
  max-width: 580rpx;
  min-height: 46px;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 999rpx;
  background: linear-gradient(90deg, var(--cb-cta-start) 0%, var(--cb-cta-end) 100%);
  color: #ffffff;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  box-shadow: 0 8rpx 20rpx rgba(231, 111, 40, 0.22);
  user-select: none;
}
.cm-stale-btn {
  margin-top: 0;
  max-width: 320rpx;
}
.cm-guest-secondary {
  margin-top: 18rpx;
  min-height: 44px;
  padding: 0 28rpx;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  font-size: max(13px, 26rpx);
  font-weight: 550;
  color: var(--cb-accent);
  user-select: none;
}
.cm-empty-link {
  margin-top: 18rpx;
  min-height: 44px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  font-size: max(13px, 26rpx);
  font-weight: 550;
  color: var(--cb-accent);
  user-select: none;
}
.cm-helper-row {
  padding: 0 4rpx 14rpx;
}
.cm-helper-text {
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
  line-height: 1.5;
}
.cm-filter-row {
  display: flex;
  flex-wrap: wrap;
  gap: 12rpx;
  margin-bottom: 18rpx;
}
.cm-filter-chip {
  min-height: 36px;
  padding: 0 22rpx;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 999rpx;
  background: #ffffff;
  border: 1px solid #e7ddd0;
  color: #5d4f43;
  font-size: max(12px, 23rpx);
  font-weight: 500;
  user-select: none;
}
.cm-filter-chip.is-active {
  background: #fff2e3;
  border-color: #e99a62;
  color: var(--cb-accent);
  font-weight: 650;
}
.cm-filter-empty {
  padding: 72rpx 24rpx;
  text-align: center;
  color: var(--cb-muted);
  font-size: max(13px, 26rpx);
}
.cm-pass-list {
  display: flex;
  flex-direction: column;
  gap: 20rpx;
}
.cm-pass-card {
  background: #ffffff;
  border-radius: 26rpx;
  overflow: hidden;
  box-shadow: var(--cb-shadow);
}
.cm-pass-card.is-ended {
  box-shadow: 0 6rpx 18rpx rgba(70, 56, 42, 0.045);
}
.cm-pass-head {
  position: relative;
  overflow: hidden;
  display: flex;
  align-items: stretch;
  justify-content: space-between;
  gap: 14rpx;
  padding: 22rpx 22rpx 18rpx 24rpx;
  background: linear-gradient(135deg, #f5cfb0 0%, #f9e4d1 58%, #f3d2b6 100%);
  color: var(--cb-ink-strong);
}
.cm-pass-head.theme-gold {
  background: linear-gradient(135deg, #f8e4a8 0%, #fcf2cf 56%, #f2d48c 100%);
}
.cm-pass-head.theme-honey {
  background: linear-gradient(135deg, #f2d4a6 0%, #faf0db 52%, #e9c58e 100%);
}
.cm-pass-head.theme-peach {
  background: linear-gradient(135deg, #f7cfc2 0%, #fde9e1 55%, #f2c3b3 100%);
}
.cm-pass-head.theme-sand {
  background: linear-gradient(135deg, #e9dac5 0%, #f7efe2 58%, #dfcbb0 100%);
}
.cm-pass-card.is-ended .cm-pass-head::before {
  content: '';
  position: absolute;
  inset: 0;
  background: rgba(247, 244, 239, 0.58);
  z-index: 1;
  pointer-events: none;
}
.cm-pass-sheen {
  position: absolute;
  top: -38rpx;
  bottom: -38rpx;
  left: 42%;
  width: 82rpx;
  background: linear-gradient(90deg, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, 0.36) 50%, rgba(255, 255, 255, 0) 100%);
  transform: rotate(22deg);
  z-index: 0;
  pointer-events: none;
}
.cm-pass-card.is-ended .cm-pass-sheen {
  opacity: 0.4;
}
.cm-pass-head-main {
  position: relative;
  z-index: 2;
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  justify-content: center;
}
.cm-pass-name {
  font-size: max(16px, 34rpx);
  font-weight: 800;
  font-style: italic;
  line-height: 1.24;
  color: #4a2808;
  overflow-wrap: anywhere;
}
.cm-pass-card.is-ended .cm-pass-name {
  color: #5a5047;
}
.cm-pass-sub {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8rpx;
  margin-top: 10rpx;
}
.cm-pass-label {
  font-size: max(11px, 21rpx);
  font-weight: 500;
  color: #5e3816;
}
.cm-pass-card.is-ended .cm-pass-label {
  color: #5f564d;
}
.cm-source-tag {
  font-size: max(10px, 20rpx);
  font-weight: 600;
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: rgba(255, 255, 255, 0.8);
  color: #6b411c;
  white-space: nowrap;
}
.cm-source-tag.is-gift {
  background: #fff0cc;
  color: #8c4308;
  box-shadow: inset 0 0 0 1px #e8bd72;
}
.cm-pass-card.is-ended .cm-source-tag {
  background: rgba(255, 255, 255, 0.82);
  color: #5a5149;
  box-shadow: none;
}
.cm-pass-side {
  position: relative;
  z-index: 2;
  flex: none;
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  justify-content: space-between;
  gap: 8rpx;
}
.cm-pass-crown {
  width: 72rpx;
  height: 70rpx;
  flex: none;
  opacity: 0.94;
}
.cm-pass-card.is-ended .cm-pass-crown {
  opacity: 0.34;
  filter: grayscale(0.65);
}
.cm-state-pill {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(11px, 21rpx);
  font-weight: 650;
  padding: 5rpx 14rpx;
  border-radius: 999rpx;
  background: rgba(255, 253, 249, 0.94);
  color: #9e410b;
}
.cm-state-pill.is-waiting {
  color: #8d4b0f;
}
.cm-state-pill.is-gift {
  background: #fff0d4;
  color: #8d4506;
}
.cm-state-pill.is-refund {
  background: #fdece6;
  color: #962f11;
}
.cm-state-pill.is-held {
  background: #fff4df;
  color: #8a4c0a;
}
.cm-state-pill.is-muted {
  background: rgba(255, 255, 255, 0.94);
  color: #453d36;
}
.cm-pass-body {
  padding: 16rpx 24rpx 10rpx;
}
.cm-group-row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16rpx;
  padding: 10rpx 0;
}
.cm-group-row + .cm-group-row {
  border-top: 0.5px solid #f4eee6;
}
.cm-group-left {
  flex: 1;
  min-width: 0;
}
.cm-group-title-line {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6rpx 10rpx;
}
.cm-group-name {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--cb-ink);
}
.cm-group-scope {
  font-size: max(10px, 20rpx);
  color: #8d4914;
  background: #fff4e6;
  padding: 2rpx 8rpx;
  border-radius: 6rpx;
  white-space: nowrap;
}
.cm-group-services {
  margin-top: 4rpx;
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.45;
}
.cm-group-right {
  flex-shrink: 0;
  text-align: right;
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 2rpx;
}
.cm-group-primary {
  font-size: max(14px, 27rpx);
  font-weight: 700;
  color: #c24b12;
  white-space: nowrap;
}
.cm-group-primary.is-frozen {
  color: #9b4512;
}
.cm-group-primary.is-muted {
  color: #6b6259;
}
.cm-group-secondary {
  font-size: max(11px, 21rpx);
  color: var(--cb-muted);
  white-space: nowrap;
}
.cm-freeze-notice {
  margin: 8rpx 0 4rpx;
  padding: 10rpx 14rpx;
  border-radius: 12rpx;
  background: #fff6ea;
  color: #8b4212;
  font-size: max(11px, 22rpx);
  line-height: 1.45;
}
.cm-freeze-notice.is-refund {
  background: #fdf1ec;
  color: #8f3a1d;
}
.cm-pass-foot {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  margin-top: 10rpx;
  padding-top: 14rpx;
  border-top: 0.5px solid #f4eee6;
  min-height: 44px;
}
.cm-pass-period {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 2rpx 12rpx;
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.45;
}
.cm-period-seg {
  white-space: nowrap;
}
.cm-pass-action {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(13px, 25rpx);
  font-weight: 600;
  color: var(--cb-accent);
}
.cm-pass-action.is-muted {
  color: #6c6259;
}

/* 购卡记录页签 */
.cm-sales-empty {
  padding: 112rpx 24rpx 48rpx;
  text-align: center;
}
.cm-sales-empty-text {
  font-size: max(14px, 27rpx);
  color: var(--cb-muted);
}
.cm-sales-list {
  display: flex;
  flex-direction: column;
  gap: 16rpx;
}
.cm-sale-row {
  background: #ffffff;
  border-radius: 22rpx;
  padding: 24rpx 24rpx;
  box-shadow: var(--cb-shadow);
}
.cm-sale-top {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 14rpx;
}
.cm-sale-name {
  flex: 1;
  min-width: 0;
  font-size: max(15px, 29rpx);
  font-weight: 650;
  color: var(--cb-ink);
  line-height: 1.35;
}
.cm-sale-status {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: #6a5b4e;
}
.cm-sale-status.is-pending {
  color: #c24b12;
}
.cm-sale-status.is-cancelled {
  color: #7b7269;
}
.cm-sale-bottom {
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  gap: 14rpx;
  margin-top: 10rpx;
}
.cm-sale-meta {
  flex: 1;
  min-width: 0;
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.5;
}
.cm-gifted-flag {
  color: #9e4b11;
  font-weight: 600;
}
.cm-sale-amount {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(15px, 30rpx);
  font-weight: 700;
  color: var(--cb-ink);
}
.cm-sale-amount.is-warn {
  color: #b43c12;
  font-size: max(12px, 24rpx);
  font-weight: 600;
}
.cm-lab-return {
  margin-top: 28rpx;
  min-height: 44px;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
}
/* 外观 B · E09 持卡详情与使用（按相邻 B 页面 E06/E07/E08 风格补全） */
.cd-shell {
  padding: 20rpx 28rpx 52rpx;
  padding-bottom: calc(52rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(52rpx + env(safe-area-inset-bottom));
}
.cd-missing-card {
  margin-top: 40rpx;
}
.cd-hero-card {
  position: relative;
  overflow: hidden;
  border-radius: 26rpx;
  padding: 28rpx 28rpx 24rpx;
  background: linear-gradient(135deg, #f5cfb0 0%, #f9e4d1 58%, #f3d2b6 100%);
  color: var(--cb-ink-strong);
  box-shadow: 0 10rpx 26rpx rgba(130, 74, 24, 0.11);
}
.cd-hero-card.theme-gold {
  background: linear-gradient(135deg, #f8e4a8 0%, #fcf2cf 56%, #f2d48c 100%);
}
.cd-hero-card.theme-honey {
  background: linear-gradient(135deg, #f2d4a6 0%, #faf0db 52%, #e9c58e 100%);
}
.cd-hero-card.theme-peach {
  background: linear-gradient(135deg, #f7cfc2 0%, #fde9e1 55%, #f2c3b3 100%);
}
.cd-hero-card.theme-sand {
  background: linear-gradient(135deg, #e9dac5 0%, #f7efe2 58%, #dfcbb0 100%);
}
.cd-hero-card.is-ended {
  box-shadow: 0 6rpx 18rpx rgba(70, 56, 42, 0.045);
}
.cd-hero-card.is-ended::before {
  content: '';
  position: absolute;
  inset: 0;
  background: rgba(247, 244, 239, 0.58);
  z-index: 1;
  pointer-events: none;
}
.cd-hero-sheen {
  position: absolute;
  top: -40rpx;
  bottom: -40rpx;
  left: 44%;
  width: 96rpx;
  background: linear-gradient(90deg, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, 0.36) 50%, rgba(255, 255, 255, 0) 100%);
  transform: rotate(22deg);
  z-index: 0;
  pointer-events: none;
}
.cd-hero-card.is-ended .cd-hero-sheen {
  opacity: 0.4;
}
.cd-hero-top {
  position: relative;
  z-index: 2;
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 14rpx;
}
.cd-hero-main {
  flex: 1;
  min-width: 0;
}
.cd-hero-name {
  font-size: max(18px, 38rpx);
  font-weight: 800;
  font-style: italic;
  line-height: 1.24;
  color: #4a2808;
  overflow-wrap: anywhere;
}
.cd-hero-card.is-ended .cd-hero-name {
  color: #5a5047;
}
.cd-hero-tags {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8rpx 10rpx;
  margin-top: 10rpx;
}
.cd-card-no {
  font-size: max(12px, 23rpx);
  font-weight: 500;
  color: #5e3816;
}
.cd-hero-card.is-ended .cd-card-no {
  color: #5f564d;
}
.cd-source-pill {
  font-size: max(11px, 20rpx);
  font-weight: 600;
  padding: 2rpx 12rpx;
  border-radius: 6rpx;
  background: rgba(255, 255, 255, 0.8);
  color: #6b411c;
  white-space: nowrap;
}
.cd-source-pill.is-gift {
  background: #fff0cc;
  color: #8c4308;
  box-shadow: inset 0 0 0 1px #e8bd72;
}
.cd-hero-card.is-ended .cd-source-pill {
  background: rgba(255, 255, 255, 0.82);
  color: #5a5149;
  box-shadow: none;
}
.cd-state-pill {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(11px, 22rpx);
  font-weight: 650;
  padding: 6rpx 16rpx;
  border-radius: 999rpx;
  background: rgba(255, 253, 249, 0.94);
  color: #9e410b;
}
.cd-state-pill.is-waiting {
  color: #8d4b0f;
}
.cd-state-pill.is-gift {
  background: #fff0d4;
  color: #8d4506;
}
.cd-state-pill.is-refund {
  background: #fdece6;
  color: #962f11;
}
.cd-state-pill.is-held {
  background: #fff4df;
  color: #8a4c0a;
}
.cd-state-pill.is-muted {
  background: rgba(255, 255, 255, 0.94);
  color: #453d36;
}
.cd-hero-bottom {
  position: relative;
  z-index: 2;
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  gap: 16rpx;
  margin-top: 22rpx;
}
.cd-hero-foot {
  flex: 1;
  min-width: 0;
}
.cd-hero-period {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4rpx 14rpx;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  line-height: 1.45;
  color: #533012;
}
.cd-hero-card.is-ended .cd-hero-period {
  color: #564d45;
}
.cd-period-seg {
  white-space: nowrap;
}
.cd-hero-hint {
  margin-top: 6rpx;
  font-size: max(11px, 22rpx);
  line-height: 1.45;
  color: #664220;
}
.cd-hero-crown {
  flex: none;
  width: 88rpx;
  height: 85rpx;
  opacity: 0.94;
}
.cd-hero-card.is-ended .cd-hero-crown {
  opacity: 0.34;
  filter: grayscale(0.65);
}

.cd-notice-bar {
  margin-top: 18rpx;
  padding: 16rpx 22rpx;
  border-radius: 18rpx;
  background: #fff5e6;
  color: #8a4110;
  font-size: max(12px, 24rpx);
  line-height: 1.5;
}
.cd-notice-bar.is-refund {
  background: #fdf0eb;
  color: #8f3719;
}
.cd-notice-bar.is-muted {
  background: #f2eee9;
  color: #5c544d;
}
.cd-notice-text {
  display: block;
}

.cd-card {
  margin-top: 20rpx;
  background: var(--cb-surface);
  border-radius: 26rpx;
  padding: 24rpx 24rpx;
  box-shadow: var(--cb-shadow);
}
.cd-card-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
}
.cd-card-title {
  font-size: max(15px, 30rpx);
  font-weight: 700;
  color: var(--cb-ink);
}
.cd-gift-no {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
}
.cd-gift-meta {
  margin-top: 8rpx;
}
.cd-gift-deadline {
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
  line-height: 1.5;
}
.cd-gift-actions {
  display: flex;
  align-items: center;
  gap: 16rpx;
  margin-top: 20rpx;
}
.cd-btn-primary {
  flex: 1.3;
  min-width: 0;
  min-height: 44px;
  padding: 0 24rpx;
  margin: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 999rpx;
  border: 0;
  background: linear-gradient(90deg, var(--cb-cta-start) 0%, var(--cb-cta-end) 100%);
  color: #ffffff;
  font-size: max(14px, 28rpx);
  font-weight: 650;
  line-height: 1.2;
  user-select: none;
  box-shadow: 0 8rpx 20rpx rgba(231, 111, 40, 0.2);
}
.cd-btn-primary::after {
  border: 0;
}
.cd-btn-outline {
  flex: 1;
  min-width: 0;
  min-height: 44px;
  padding: 0 20rpx;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 999rpx;
  border: 1px solid #e2d4c4;
  background: #ffffff;
  color: var(--cb-ink);
  font-size: max(14px, 27rpx);
  font-weight: 550;
  line-height: 1.2;
  user-select: none;
}
.cd-lab-link {
  margin-top: 12rpx;
  min-height: 44px;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: max(12px, 24rpx);
  color: var(--cb-accent);
  user-select: none;
}

.cd-section-label {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 12rpx;
  margin: 28rpx 4rpx 0;
}
.cd-section-title {
  font-size: max(15px, 30rpx);
  font-weight: 700;
  color: var(--cb-ink);
}
.cd-section-sub {
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
  white-space: nowrap;
}

.cd-group-card {
  padding-top: 22rpx;
  padding-bottom: 10rpx;
}
.cd-group-card.is-ended {
  opacity: 0.92;
}
.cd-group-head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 14rpx;
}
.cd-group-title-wrap {
  flex: 1;
  min-width: 0;
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8rpx 10rpx;
}
.cd-group-name {
  font-size: max(15px, 30rpx);
  font-weight: 700;
  color: var(--cb-ink);
  line-height: 1.35;
}
.cd-scope-tag {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(11px, 20rpx);
  font-weight: 600;
  color: #8f4710;
  background: #fff3e5;
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
}
.cd-group-duration {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
  margin-top: 4rpx;
}
.cd-group-desc {
  margin-top: 6rpx;
  font-size: max(12px, 23rpx);
  color: var(--cb-muted);
  line-height: 1.45;
}

.cd-metrics {
  display: flex;
  align-items: stretch;
  gap: 10rpx;
  margin-top: 18rpx;
  padding: 18rpx 12rpx;
  border-radius: 18rpx;
  background: #faf5ee;
}
.cd-metric {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 4rpx;
  text-align: center;
}
.cd-metric-val {
  font-size: max(20px, 42rpx);
  font-weight: 750;
  line-height: 1.15;
  color: var(--cb-ink);
  font-variant-numeric: tabular-nums;
}
.cd-metric-val.is-accent {
  color: #c24b12;
}
.cd-metric-val.is-warm {
  color: #9b5a12;
}
.cd-metric-val.is-frozen,
.cd-metric-val.is-refund {
  color: #9e3d12;
}
.cd-metric-val.is-muted {
  color: #6b6259;
}
.cd-metric-label {
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  white-space: nowrap;
}

.cd-svc-list {
  margin-top: 10rpx;
}
.cd-svc-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 52px;
  padding: 14rpx 0;
  border-bottom: 0.5px solid #f4ede3;
}
.cd-svc-row:last-child {
  border-bottom: 0;
}
.cd-svc-row.is-disabled {
  opacity: 0.86;
}
.cd-svc-info {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4rpx;
}
.cd-svc-name {
  font-size: max(14px, 29rpx);
  font-weight: 550;
  color: var(--cb-ink);
  line-height: 1.38;
  overflow-wrap: anywhere;
}
.cd-svc-name.is-error {
  color: #8f3a1d;
}
.cd-svc-note {
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.4;
}
.cd-svc-note.is-error {
  color: #9a3f1f;
}
.cd-svc-btn {
  flex-shrink: 0;
  white-space: nowrap;
  min-height: 36px;
  padding: 0 22rpx;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 999rpx;
  background: #f3efe9;
  color: #6b6158;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  user-select: none;
}
.cd-svc-btn.is-primary {
  background: linear-gradient(90deg, #fff5e8 0%, #ffeed8 100%);
  border: 1px solid #e9b988;
  color: #9f3f0c;
  box-shadow: 0 2rpx 8rpx rgba(180, 96, 30, 0.08);
}
.cd-svc-btn.is-error {
  background: #fdf0eb;
  color: #9b3e1f;
}

.cd-actions-card {
  padding: 6rpx 24rpx;
}
.cd-action-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 54px;
  padding: 16rpx 0;
  border-bottom: 0.5px solid #f4ede3;
  user-select: none;
}
.cd-action-row:last-child {
  border-bottom: 0;
}
.cd-action-row.is-consult {
  padding: 0;
  display: block;
}
.cd-consult-host {
  display: block;
  width: 100%;
}
.cd-consult-inner {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 54px;
  padding: 16rpx 0;
}
.cd-action-left {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4rpx;
}
.cd-action-title {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--cb-ink);
  line-height: 1.35;
}
.cd-action-desc {
  font-size: max(11px, 22rpx);
  color: var(--cb-muted);
  line-height: 1.4;
  overflow-wrap: anywhere;
}
.cd-action-link {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(13px, 25rpx);
  font-weight: 650;
  color: var(--cb-accent);
}
.cd-action-meta {
  flex-shrink: 0;
  white-space: nowrap;
  font-size: max(12px, 24rpx);
  color: var(--cb-muted);
}

.cd-panel-body {
  padding: 8rpx 0 10rpx;
}
.cd-panel-summary {
  font-size: max(15px, 29rpx);
  font-weight: 650;
  color: var(--cb-ink);
}
.cd-panel-note {
  margin-top: 12rpx;
  padding: 18rpx 20rpx;
  border-radius: 16rpx;
  background: #fff6ea;
  color: #7d3f12;
  font-size: max(13px, 25rpx);
  line-height: 1.6;
}
.cd-panel-actions {
  display: flex;
  align-items: center;
  gap: 16rpx;
  margin-top: 28rpx;
}

.cb-stale-page {
  min-height: 100vh;
}

@media (max-width: 340px) {
  .cb-pass-card {
    padding: 0 22rpx 16rpx;
  }
  .cb-card-top {
    margin-left: -22rpx;
    margin-right: 0;
  }
  .cb-card-name {
    font-size: 17px;
  }
  .cb-card-desc {
    max-width: calc(100% - 150rpx);
  }
  .cb-card-bottom {
    padding-right: 146rpx;
  }
  .cb-price-num {
    font-size: 20px;
  }
  .cb-crown {
    width: 156rpx;
    height: 150rpx;
    right: 16rpx;
    bottom: 14rpx;
  }
  .cb-quick-links {
    gap: 20rpx;
  }
  .cb-plan-photo {
    width: 112rpx;
    height: 112rpx;
  }
  .cm-pass-name {
    font-size: 16px;
  }
  .cm-pass-crown {
    width: 64rpx;
    height: 62rpx;
  }
  .cd-hero-crown {
    width: 76rpx;
    height: 74rpx;
  }
}

@media (prefers-reduced-motion: reduce) {
  .cb-pass-card,
  .cb-dot {
    transition: none;
  }
}
.care-third .pass {
  .bc-title { margin:0; }
  .bc-tag { flex:none; }
  .bc-row { flex-wrap:wrap; margin:12rpx 0; }
  .bc-row text { color:var(--care-link); font-size:13px; }
}
.care-third .bc-hero .gold { color:white; border-color:#8cd1cb; min-height:44px; display:flex; align-items:center; flex:none; }
.care-third .counts { background:var(--care-tint); border-radius:18rpx; }
.care-third .counts .strong { color:var(--care-link); }
.care-third .include { color:var(--care-text); line-height:22px; }
.care-third .include-check { width:18px; height:18px; flex:none; margin-top:2px; }
.care-third .include .bc-note { margin:3px 0 0; font-size:13px; }
.care-third .include .num { flex:none; color:var(--care-link); background:var(--care-tint); }
/* #endif */
</style>
