<script setup>
// #ifdef PEIZHEN_PREVIEW
import { avatar, nickname } from '@/store/account.js'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { returnToMember } from '@/store/booking.js'
import {
  cardLabel,
  cardPointsUnavailable,
  discount,
  isValidCents,
  isValidPlanPrice,
  planActivationText,
  planCardTheme,
  planGroupSummary,
  purchaseFeeState,
} from '@/utils/benefit-display.js'
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import {
  user as a,
  privatePage,
  go,
  market as m,
  toast,
  refreshBenefits,
  consume,
  businessTime,
} from '@/store/local.js'
import { services } from '@/mock/services.js'
import { offers, quote } from '@/utils/booking.js'
import { availability, feeQuote, mine, passState, validity } from '@/utils/benefits.js'
import { purchase, closeOrder } from '@/utils/settlement.js'
import { localTime, money } from '@/utils/format.js'

const valid = privatePage(),
  q = ref({}),
  choice = ref(''),
  points = ref(true),
  panel = ref(false),
  key = 'buy-' + Date.now(),
  error = ref(''),
  at = ref(businessTime()),
  trialChoice = ref(''),
  trialPoints = ref(true),
  cardShown = ref(null)

const sale = computed(() => valid.value && mine(a.value).find((x) => x.no === q.value.no))
const fee = computed(() => (sale.value ? sale.value.kind === 'fee' : !!q.value.rank))
const item = computed(() =>
  q.value.no
    ? sale.value?.item
    : fee.value
      ? m.levels[+q.value.rank]
      : m.plans.find((p) => p.id === q.value.plan),
)
const secondFee = computed(() => secondAppearance.value && fee.value)
const secondCard = computed(() => secondAppearance.value && !fee.value)
const invalidPlanPrice = computed(
  () => !fee.value && !sale.value && Boolean(item.value) && !isValidPlanPrice(item.value.price),
)
const shown = ref(null)
const current = computed(() => m.levels[a.value.level.rank])
const serviceById = (id) =>
  (typeof services !== 'undefined' && Array.isArray(services) ? services : []).find((x) => x.id === id)

onLoad((args) => {
  q.value = args || {}
  at.value = businessTime()
  if (secondCard.value && valid.value && !sale.value && item.value) {
    cardShown.value = draft.value
      ? quote(a.value, draft.value)
      : { reason: '套餐价格异常，暂不可购买' }
  }
})
onShow(() => {
  if (!valid.value) return
  refreshBenefits()
  at.value = businessTime()
  if (secondFee.value) error.value = ''
  if (secondFee.value && !sale.value && item.value) shown.value = feeQuote(a.value, item.value.rank)
  if (secondCard.value) {
    error.value = ''
    if (!sale.value && item.value) {
      cardShown.value = draft.value
        ? quote(a.value, draft.value)
        : { reason: '套餐价格异常，暂不可购买' }
    }
  }
})

function openRecords() {
  if (!valid.value) return
  const pages = getCurrentPages()
  const prev = pages[pages.length - 2]
  if (prev?.route === 'pages/benefits/index' && prev.options?.records === '1') return uni.navigateBack()
  go('benefits/index', { tab: 'member', records: 1 })
}
function center() {
  if (valid.value) returnToMember()
}

const draft = computed(() =>
  !item.value || fee.value || (!sale.value && !isValidPlanPrice(item.value.price))
    ? null
    : {
        item: item.value,
        kind: 'card',
        price: item.value.price,
        plan: choice.value,
        usePoints: points.value,
      },
)
const price = computed(() => {
  if (!valid.value || !item.value) return { reason: '' }
  if (sale.value?.quote) return sale.value.quote
  if (fee.value) return (secondFee.value && shown.value) || feeQuote(a.value, item.value.rank)
  if (!isValidPlanPrice(item.value.price)) return { reason: '套餐价格异常，暂不可购买' }
  if (secondCard.value) return cardShown.value || quote(a.value, draft.value)
  return quote(a.value, draft.value)
})
const amountTitle = computed(() => {
  const payment = sale.value?.payment
  if (!payment || payment === '未付') return '应付'
  if (payment === '已关闭') return '原应付'
  return payment === '核实中' ? '原单' : payment
})
const choices = computed(() =>
  !valid.value || !draft.value ? [] : offers(a.value, draft.value),
)
const offerLabel = computed(() => {
  const selected = price.value
  if (!thirdAppearance.value || selected.id !== 'cash') return selected.label
  return selected.credit > 0 ? '积分抵扣' : '未使用优惠'
})
const pointsLabel = computed(() => {
  if (!price.value.combine) return '不可用积分'
  if (!points.value) return '不用积分'
  if (thirdAppearance.value && !price.value.points) return '暂无可抵积分'
  return '已使用 ' + price.value.points + ' 分'
})

// 外观 B · E07 购卡确认与旧单展示态（严格读快照，不写业务内核）
const cardAvailability = computed(() => {
  const currentAt = at.value
  if (!valid.value || !item.value || fee.value || sale.value) return { stock: '不限', reason: '' }
  const holder = a.value?.time ? a.value : { ...a.value, time: () => currentAt }
  return availability(holder, item.value)
})
const pendingCardSale = computed(() => {
  if (!valid.value || !item.value || fee.value || sale.value) return null
  return mine(a.value).find((o) => o.status === '待付款' && o.kind === 'card' && o.item.id === item.value.id) || null
})
const cardGroups = computed(() =>
  !item.value || fee.value
    ? { isCombo: false, totalCount: 0, summaryTag: '', groups: [] }
    : planGroupSummary(item.value, serviceById),
)
const cardActivation = computed(() =>
  !item.value || fee.value ? null : planActivationText(item.value),
)
const issuedCard = computed(() =>
  sale.value?.card && valid.value ? a.value.passes.find((c) => c.id === sale.value.card) || null : null,
)
const giftedOut = computed(() => Boolean(sale.value?.card && !issuedCard.value))
const feeState = computed(() =>
  purchaseFeeState(sale.value, price.value, choices.value, item.value, a.value?.points || 0),
)
const buyerName = computed(() => {
  const localNick = typeof nickname !== 'undefined' ? nickname?.value : ''
  return localNick || a.value?.nickname || '微信用户'
})
const saleBanner = computed(() => {
  const o = sale.value
  if (!o) return null
  if (o.busy || o.payment === '核实中') {
    return {
      tone: 'warn',
      title: '支付结果核实中',
      desc: '请勿重复付款或下单，点击下方按钮查询原交易结果。',
    }
  }
  if (o.status === '待付款') {
    if (!isValidCents(o.amount)) {
      return {
        tone: 'warn',
        title: '原单金额待核对',
        desc: '本单金额记录异常，请核实后再操作，暂不发起支付。',
      }
    }
    return {
      tone: 'warm',
      title: '待付款购卡单',
      desc: o.amount === 0 ? '本单为权益结清，请完成确认后发卡。' : '库存与名额已临时保留，请在截止前完成付款。',
    }
  }
  if (o.status === '已完成') {
    return {
      tone: 'done',
      title: o.payment === '权益结清' ? '权益结清 · 已发卡' : '购卡已完成',
      desc: giftedOut.value
        ? '本单已发卡，对应套餐卡已赠出，归当前受赠人持有。'
        : issuedCard.value
          ? '套餐卡已发放到本人账号，可前往持卡详情预约使用。'
          : '本单已完成，以下为下单时的价格与权益快照。',
    }
  }
  return {
    tone: 'muted',
    title: '订单已取消',
    desc: o.payment === '已关闭' ? '已确认未付款并关闭订单，原占用已释放。' : '本购卡单已取消，以下为原下单快照。',
  }
})
const cardAlert = computed(() => {
  if (!secondCard.value) return ''
  if (sale.value?.review) return sale.value.review
  if (error.value) return error.value
  if (invalidPlanPrice.value) return '套餐价格配置异常，暂不可提交购卡，请返回核对。'
  if (sale.value && feeState.value.amountInvalid) return '原单金额记录异常，请核实后再操作。'
  if (!sale.value && price.value?.reason) return price.value.reason + '，请重新选择优惠后再确认。'
  if (!sale.value && cardAvailability.value.reason && !pendingCardSale.value)
    return cardAvailability.value.reason + '，当前暂不能继续购买。'
  if (pendingCardSale.value) return '您有一笔同款待付款购卡单（' + pendingCardSale.value.no + '），请先处理原单，避免重复占用。'
  return ''
})
const cardPrimaryText = computed(() => {
  const o = sale.value
  if (o) {
    if (o.status === '待付款') {
      if (feeState.value.amountInvalid) return '金额待核对'
      return o.busy ? '核实中…' : o.payment === '核实中' ? '查询原单' : '前往支付'
    }
    if (o.status === '已完成') return issuedCard.value ? '查看持卡详情' : '我的套餐'
    return '重新选购套餐'
  }
  if (invalidPlanPrice.value) return '价格异常暂不可购'
  if (cardAvailability.value.reason && !pendingCardSale.value) return cardAvailability.value.reason
  if (pendingCardSale.value) return '处理待付单'
  if (feeState.value.unknown) return '重选优惠'
  if (feeState.value.zeroDue) return '确认结清发卡'
  return '提交购卡单'
})
const cardPrimaryDisabled = computed(() =>
  (!sale.value && (invalidPlanPrice.value || (Boolean(cardAvailability.value.reason) && !pendingCardSale.value))) ||
  Boolean(sale.value && sale.value.status === '待付款' && feeState.value.amountInvalid),
)
const issuedSummary = computed(() => {
  const c = issuedCard.value
  if (!c) return ''
  return cardLabel(c) + ' · ' + passState(c, at.value)
})
const cardFooterNote = computed(() => {
  if (feeState.value.priceInvalid) return '价格异常，暂不可提交'
  if (feeState.value.unknown) return '优惠或金额需重新核对'
  if (feeState.value.zeroDue) return '零元应付 · 不发起微信支付'
  if (feeState.value.totalDiscount > 0) return '已优惠 ¥' + money(feeState.value.totalDiscount)
  return feeState.value.eligibleCoupons > 0 ? '未选优惠 · 有可用券' : '按套餐价结算'
})

// 弹窗内试算，关闭不写回，点“确认选择”才写回 choice/points/cardShown
const trialDraft = computed(() =>
  !item.value || fee.value || (!sale.value && !isValidPlanPrice(item.value.price))
    ? null
    : {
        item: item.value,
        kind: 'card',
        price: item.value.price,
        plan: trialChoice.value,
        usePoints: trialPoints.value,
      },
)
const trialChoices = computed(() =>
  !valid.value || !trialDraft.value ? [] : offers(a.value, trialDraft.value),
)
const trialTotal = computed(() =>
  !valid.value || !trialDraft.value ? { reason: '' } : quote(a.value, trialDraft.value),
)
const trialPointReason = computed(() =>
  !trialDraft.value ? '' : cardPointsUnavailable(trialTotal.value, item.value, a.value?.points || 0),
)
const trialFeeState = computed(() =>
  purchaseFeeState(null, trialTotal.value, trialChoices.value, item.value, a.value?.points || 0),
)

function openOfferPanel() {
  if (!valid.value || sale.value || fee.value || !item.value) return
  if (invalidPlanPrice.value) {
    toast('套餐价格异常，暂不可购买')
    return
  }
  trialChoice.value = choice.value
  trialPoints.value = points.value
  panel.value = true
}
function selectTrialChoice(p) {
  if (!valid.value || !p || p.reason) return
  trialChoice.value = p.id
}
function toggleTrialPoints() {
  if (!valid.value || trialPointReason.value) return
  trialPoints.value = !trialPoints.value
}
function confirmOfferPanel() {
  if (!valid.value || !item.value || fee.value) {
    panel.value = false
    return
  }
  if (!draft.value || !isValidPlanPrice(item.value.price)) {
    error.value = '套餐价格异常，暂不可购买'
    cardShown.value = { reason: error.value }
    toast(error.value)
    panel.value = false
    return
  }
  if (trialTotal.value?.reason) {
    toast(trialTotal.value.reason)
    return
  }
  choice.value = trialChoice.value
  points.value = trialPoints.value
  cardShown.value = quote(a.value, draft.value)
  error.value = ''
  panel.value = false
}
function openCouponCenter() {
  if (!valid.value) return
  panel.value = false
  go('benefits/index', { tab: 'coupons' })
}
function openCardsList() {
  if (!valid.value) return
  go('benefits/cards', {})
}
function openMineCards() {
  if (!valid.value) return
  go('benefits/cards', { tab: 'mine' })
}
function openIssuedOrMine() {
  if (!valid.value) return
  if (issuedCard.value) return go('benefits/cards', { card: issuedCard.value.id })
  openMineCards()
}
function openAfterSale() {
  if (!valid.value || !sale.value || sale.value.status !== '已完成') return
  go('orders/after', { no: sale.value.no })
}
function openPendingSale() {
  if (!valid.value || !pendingCardSale.value) return
  go('benefits/purchase', { no: pendingCardSale.value.no }, true)
}

function submit() {
  if (!valid.value || !item.value) return
  if (!fee.value && !sale.value) {
    if (!isValidPlanPrice(item.value.price)) {
      error.value = '套餐价格异常，暂不可购买'
      if (secondCard.value) cardShown.value = { reason: error.value }
      toast(error.value)
      return
    }
    if (secondCard.value && pendingCardSale.value) return openPendingSale()
    if (secondCard.value && cardAvailability.value.reason) return toast(cardAvailability.value.reason)
    const shownQuote = price.value
    if (secondCard.value && shownQuote?.reason) return openOfferPanel()
    if (
      !shownQuote ||
      shownQuote.reason ||
      !isValidPlanPrice(shownQuote.price) ||
      !isValidCents(shownQuote.amount) ||
      shownQuote.amount > shownQuote.price
    ) {
      error.value = shownQuote?.reason || '购卡金额待核对，请重新确认'
      if (secondCard.value) {
        cardShown.value = draft.value ? quote(a.value, draft.value) : { reason: error.value }
      }
      toast(error.value)
      return
    }
  }
  if (secondCard.value && sale.value) {
    const oExisting = sale.value
    if (oExisting.status === '已完成') return openIssuedOrMine()
    if (oExisting.status === '已取消') return go('benefits/cards', { plan: item.value.id })
    if (oExisting.status === '待付款' && !isValidCents(oExisting.amount)) {
      toast('原单金额待核对，请核实订单状态')
      return
    }
    if (oExisting.busy) return toast('支付结果确认中，请稍候')
    return go('booking/pay', { no: oExisting.no }, true)
  }
  if (price.value?.reason) return
  if (sale.value?.busy) return toast('支付结果确认中，请稍候')
  if (consume('提交失败')) {
    error.value = '暂时无法提交，已保留选择，请重试'
    if (secondFee.value || secondCard.value) toast(error.value)
    return
  }
  let o = sale.value
  if (!o) {
    const r = purchase(
      a.value,
      fee.value ? 'fee' : 'card',
      fee.value ? item.value.rank : item.value.id,
      price.value,
      key,
      choice.value,
      points.value,
    )
    if (r.error) {
      error.value = r.error
      if (secondFee.value) {
        shown.value = feeQuote(a.value, item.value.rank)
        toast(r.error)
      }
      if (secondCard.value) {
        at.value = businessTime()
        cardShown.value = draft.value
          ? quote(a.value, draft.value)
          : { reason: '套餐价格异常，暂不可购买' }
        toast(r.error)
      }
      return
    }
    if (r.order.busy) return toast('支付结果确认中，请稍候')
    if (secondFee.value && r.order.item.rank !== item.value.rank) {
      toast('请先处理已有会员订单')
      return go('benefits/purchase', { no: r.order.no }, true)
    }
    o = r.order
  }
  go(o.status === '待付款' ? 'booking/pay' : 'booking/result', { no: o.no }, true)
}
function cancel() {
  const o = sale.value
  if (!valid.value || !o || o.status !== '待付款') return
  if (o.busy || o.payment !== '未付') return toast('支付结果确认中，请稍候')
  const closed = closeOrder(a.value, o)
  if (!valid.value || sale.value !== o) return
  toast(closed && o.payment === '已关闭' && o.status === '已取消' ? '已确认关单' : '暂未关单，请核对订单状态')
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import LivePurchase from './components/live_purchase.vue'
import { useLivePurchase } from './live-purchase.js'
// typeof 保护：既有预览测试会执行整个脚本段。
const live = typeof useLivePurchase === 'function' ? useLivePurchase() : null
// #endif
</script>
<template>
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <live-purchase v-if="live" :view="live.view.value" :second="secondAppearance" :third="thirdAppearance"
    @action="live.act" @retry="live.retry" @history="live.history" />
  <!-- #endif -->
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view
    v-if="valid"
    class="care-page bc care-equity"
    :class="{
      'care-third': thirdAppearance,
      'care-second': secondFee || secondCard,
      'member-theme': secondFee,
      'purchase-b-page': secondCard,
    }"
  >
    <view class="care-header">
      <custom-page-header
        :inverse="!secondCard && !thirdAppearance"
        back
        :title="
          secondFee
            ? sale
              ? '会员订单'
              : current.rank
                ? '确认升级'
                : '确认开通'
            : secondCard
              ? sale
                ? '购卡单详情'
                : '确认购卡'
              : sale
                ? '购买记录'
                : fee
                  ? '确认升级'
                  : '确认购卡'
        "
      />
    </view>
    <template v-if="secondFee && item">
      <view class="member-top">
        <custom-account-avatar size="94rpx" disabled aria-hidden="true" :src="avatar" />
        <view class="bc-grow">
          <view class="member-name">{{ nickname || '微信用户' }} <text>{{ sale ? '当前' : '' }}{{ current.name }}</text></view>
          <view class="member-desc">{{ sale ? '本单按购买时的规则计价' : '开通后享受指定服务减免' }}</view>
          <view class="history-link records" hover-class="bc-press" @tap="openRecords">购买记录<text class="chevron" /></view>
        </view>
        <image class="royal" src="/static/care/member-crown.svg" />
      </view>
      <view class="member-paper">
        <view class="gold-band target">
          <image src="/static/care/order-crown.svg" />
          <view class="bc-grow">{{ item.name }} <text class="duration">永久有效</text></view>
          <text v-if="price.off" class="list-price">售价 ¥{{ money(price.price) }}</text>
        </view>
        <template v-if="!price.reason">
          <view class="charge-line">
            <image class="summary-icon" src="/static/care/order-wallet.svg" />
            <view class="bc-grow">
              <view class="name">{{ price.off ? '原付费资格抵扣' : '全额购买' }}</view>
              <view class="muted">{{ price.off ? '按付费等级补差升级' : price.mode === '补差' && price.prior ? '暂无可抵扣的付费资格' : '按会员等级售价结算' }}</view>
            </view>
            <view v-if="price.off" class="credit">−¥{{ money(price.off) }}</view>
          </view>
          <view v-if="sale" class="receipt">
            <view class="bc-row">订单编号<text class="bc-val">{{ sale.no }}</text></view>
            <view class="bc-row">购买时间<text>{{ sale.created }}</text></view>
            <view class="bc-row">订单状态<text>{{ sale.busy || sale.payment === '核实中' ? '支付核实中' : sale.status }}</text></view>
            <view v-if="sale.review" class="bc-alert">{{ sale.review }}</view>
            <view v-if="sale.status === '已完成'" class="bc-row after" @tap="go('orders/after',{ no:sale.no })">售后与退款<text class="bc-link">{{ sale.refund || '查看或申请' }} ›</text></view>
          </view>
          <view class="rule-row rules" hover-class="bc-press" @tap="panel = true">
            <image class="summary-icon" src="/static/care/order-report.svg" />
            <view class="bc-grow"><view class="name">升级规则</view><view class="muted">了解计价方式和权益生效时间</view></view>
            <text class="read-rule">查看<text class="chevron" /></text>
          </view>
        </template>
        <view v-if="price.reason || error" class="bc-alert">{{ price.reason || error }}</view>
        <view class="section-title">会员权益</view>
        <view class="gold-band perk"><view class="seal"><image src="/static/care/member-cut.svg" /></view><text class="bc-grow">{{ discount(item) }}</text></view>
        <view class="gold-band perk"><view class="seal"><image src="/static/care/member-family.svg" /></view><text class="bc-grow">本人或为家人预约均可享受</text></view>
        <view class="fine-print">新等级从下一笔订单生效。会费不能用积分或券，不赠分，不计入升级进度。</view>
        <view v-if="sale && sale.status === '待付款' && sale.payment !== '核实中'" class="cancel" hover-class="bc-press" @tap="cancel">取消购买并核实关单</view>
      </view>
      <view class="pay-dock">
        <view v-if="price.reason" class="bc-primary bc-grow" @tap="center">返回会员中心</view>
        <view v-else class="gold-action">
          <view class="bc-grow sum">{{ amountTitle }} ¥{{ money(price.amount) }}</view>
          <view v-if="sale && sale.status !== '待付款'" class="pay-action center" hover-class="gold-press" @tap="center">会员中心</view>
          <view v-else class="pay-action submit" hover-class="gold-press" @tap="submit">{{ sale ? sale.busy ? '核实中' : sale.payment === '核实中' ? '查询原单' : '查看支付' : !price.amount ? '确认结清' : current.rank ? '确认升级' : '确认开通' }}</view>
        </view>
      </view>
      <custom-panel v-if="panel" second title="升级规则" @close="panel = false">
        <view class="bc-note">{{ price.mode === '补差' ? '当前付费等级的有效实付与已承接抵扣可用于补差，最多抵至目标售价。自动升级和赠送等级不抵扣。' : '按目标等级的当前售价全额购买，原资格不抵扣。' }}</view>
        <view class="bc-note">等级永久有效，仅享当前等级权益。升级不改变历史订单，单次服务的会员减免与优惠券二选一。</view>
        <view class="bc-primary done" hover-class="bc-press" @tap="panel = false">我知道了</view>
      </custom-panel>
    </template>
    <template v-else-if="secondCard && item">
      <view class="pb-shell">
        <view v-if="saleBanner" class="pb-status-bar" :class="'is-' + saleBanner.tone">
          <view class="pb-status-title">{{ saleBanner.title }}</view>
          <view class="pb-status-desc">{{ saleBanner.desc }}</view>
        </view>

        <view class="pb-card pb-plan-card">
          <view class="pb-pass-head" :class="planCardTheme(item)">
            <view class="pb-pass-sheen" />
            <view class="pb-pass-main">
              <view class="pb-pass-name">{{ item.name }}</view>
              <view class="pb-pass-tags">
                <text class="pb-pass-chip">有效期 {{ validity(item) }}</text>
              </view>
            </view>
            <image class="pb-pass-crown" src="/static/care/member-crown.svg" mode="aspectFit" />
          </view>

          <view class="pb-section-body">
            <view class="pb-line-row">
              <text class="pb-row-label">购买人</text>
              <view class="pb-buyer-val">
                <text class="pb-buyer-name">{{ buyerName }}</text>
              </view>
            </view>

            <view class="pb-groups-block">
              <view class="pb-sub-title">{{ cardGroups.isCombo ? '适用服务（分组计次）' : '适用服务' }}</view>
              <view v-for="g in cardGroups.groups" :key="g.key" class="pb-group-item">
                <view class="pb-group-top">
                  <text class="pb-group-name">{{ g.name }}</text>
                  <text class="pb-group-quota">{{ g.quotaLabel }}</text>
                </view>
                <view class="pb-group-scope">
                  <text v-if="g.shared">{{ g.items.map((it) => it.name).join('、') }}（合计不累加）</text>
                  <text v-else>每次 {{ g.minutes }} 分钟</text>
                </view>
                <view v-if="g.shared" class="pb-group-scope">每次 {{ g.minutes }} 分钟</view>
              </view>
            </view>

            <view class="pb-rules-box">
              <view class="pb-rule-item">
                <text class="pb-rule-k">生效方式</text>
                <view class="pb-rule-v">
                  <view>{{ cardActivation.mode }}</view>
                  <view v-if="cardActivation.deadline" class="pb-rule-sub">{{ cardActivation.deadline }}</view>
                </view>
              </view>
              <view v-if="issuedCard && issuedCard.expires" class="pb-rule-item">
                <text class="pb-rule-k">当前有效</text>
                <text class="pb-rule-v is-strong">有效至 {{ localTime(issuedCard.expires) }}</text>
              </view>
              <view class="pb-rule-item">
                <text class="pb-rule-k">赠送规则</text>
                <text class="pb-rule-v">{{ cardActivation.gift }}</text>
              </view>
              <view class="pb-rule-hint">购卡无需填就医信息，预约时再选服务对象、医院和时间。</view>
            </view>
          </view>
        </view>

        <view class="pb-card pb-fee-card">
          <view class="pb-card-heading">费用与优惠</view>
          <view class="pb-fee-row">
            <text class="pb-row-label">{{ sale ? '套餐原价' : '套餐价' }}</text>
            <text class="pb-fee-num" :class="{ 'is-warn': feeState.originalInvalid }">{{
              feeState.originalPriceText
            }}</text>
          </view>

          <view
            v-if="!sale"
            id="b-purchase-offer"
            class="pb-offer-row"
            :class="{ 'is-warn': feeState.unknown }"
            :hover-class="feeState.priceInvalid ? 'none' : 'pb-tap'"
            aria-role="button"
            @tap="openOfferPanel"
          >
            <text class="pb-offer-label">优惠与积分</text>
            <view class="pb-offer-right">
              <text class="pb-offer-val" :class="{ 'is-warn': feeState.unknown }">{{
                feeState.offerSummary
              }}</text>
              <text v-if="!feeState.priceInvalid" class="chevron" />
            </view>
          </view>

          <view v-if="feeState.couponOff > 0" class="pb-fee-row">
            <text class="pb-row-label">指定套餐券</text>
            <text class="pb-fee-minus">−¥{{ money(feeState.couponOff) }}</text>
          </view>
          <view v-if="feeState.pointsCredit > 0" class="pb-fee-row">
            <text class="pb-row-label">积分抵扣（{{ feeState.pointsUsed }} 分）</text>
            <text class="pb-fee-minus">−¥{{ money(feeState.pointsCredit) }}</text>
          </view>

          <template v-if="sale">
            <view class="pb-fee-row pb-total-row">
              <text class="pb-total-label">{{ feeState.payableLabel }}</text>
              <text class="pb-total-num" :class="{ 'is-zero': feeState.zeroDue }">{{
                feeState.payableText
              }}</text>
            </view>
            <view class="pb-meta-divider" />
            <view class="pb-meta-row">
              <text class="pb-row-label">订单编号</text>
              <text class="pb-meta-val">{{ sale.no }}</text>
            </view>
            <view class="pb-meta-row">
              <text class="pb-row-label">下单时间</text>
              <text class="pb-meta-val">{{ sale.created }}</text>
            </view>
            <view v-if="sale.card" class="pb-meta-row">
              <text class="pb-row-label">发卡状态</text>
              <text class="pb-meta-val">{{
                issuedCard ? issuedSummary : '已赠出（归受赠人持有）'
              }}</text>
            </view>
            <view
              v-if="sale.status === '已完成'"
              id="b-purchase-after"
              class="pb-after-row"
              hover-class="pb-tap"
              aria-role="button"
              @tap="openAfterSale"
            >
              <text class="pb-row-label">售后与退款</text>
              <text class="pb-after-link">{{ sale.refund || '查看或申请' }} ›</text>
            </view>
          </template>
          <view v-else class="pb-fee-note">
            套餐不支持会员价和普通服务券，仅可用指定套餐券；积分按套餐规则抵扣。
          </view>
        </view>

        <view v-if="cardAlert" class="pb-alert">{{ cardAlert }}</view>

        <view
          v-if="sale && sale.status === '待付款' && sale.payment !== '核实中' && !sale.busy"
          id="b-purchase-cancel"
          class="pb-cancel-btn"
          hover-class="pb-tap"
          aria-role="button"
          @tap="cancel"
          >取消购买并核实关单</view
        >
      </view>

      <view class="pb-dock">
        <template v-if="!sale">
          <view class="pb-dock-sum">
            <view class="pb-dock-top">
              <text class="pb-dock-label">{{ feeState.payableLabel }}</text>
              <text
                class="pb-dock-amount"
                :class="{ 'is-unknown': feeState.unknown, 'is-zero': feeState.zeroDue }"
                >{{ feeState.payableText }}</text
              >
            </view>
            <view class="pb-dock-sub">{{ cardFooterNote }}</view>
          </view>
          <view
            id="b-purchase-submit"
            class="pb-dock-btn"
            :class="{ 'is-disabled': cardPrimaryDisabled }"
            hover-class="pb-tap"
            aria-role="button"
            @tap="submit"
            >{{ cardPrimaryText }}</view
          >
        </template>
          <view
            v-else
            id="b-purchase-submit"
            class="pb-dock-btn is-full"
            :class="{ 'is-disabled': cardPrimaryDisabled }"
            hover-class="pb-tap"
            aria-role="button"
            @tap="submit"
            >{{ cardPrimaryText }}</view
          >
      </view>

      <custom-panel v-if="panel" second title="选择优惠" @close="panel = false">
        <view class="pb-sheet-tip">这里只先算价，不会马上扣券或积分。购卡不用会员价，只能用指定本套餐的券。</view>
        <view
          v-for="p in trialChoices"
          :key="p.id"
          :id="'b-offer-option-' + p.id"
          class="pb-choice"
          :class="{
            'is-selected': !p.reason && trialTotal.id === p.id,
            'is-unavailable': Boolean(p.reason),
          }"
          :hover-class="p.reason ? 'none' : 'pb-tap'"
          aria-role="button"
          @tap="selectTrialChoice(p)"
        >
          <view class="pb-choice-main">
            <view class="pb-choice-name">
              <text v-if="!p.reason && trialTotal.id === p.id" class="pb-choice-check">✓</text>
              <text>{{ p.label }}</text>
            </view>
            <view class="pb-choice-desc">{{
              p.reason
                ? p.reason
                : p.coupon
                  ? p.combine
                    ? '可与积分同用'
                    : '不可与积分同用'
                  : '不使用优惠券'
            }}</view>
          </view>
          <text v-if="!p.reason" class="pb-choice-amt">¥{{ money(p.amount) }}</text>
        </view>

        <view
          id="b-offer-points"
          class="pb-points-row"
          :hover-class="trialPointReason || Math.max(a.points, 0) === 0 ? 'none' : 'pb-tap'"
          aria-role="button"
          @tap="toggleTrialPoints"
        >
          <template v-if="Math.max(a.points, 0) === 0">
            <text class="pb-choice-name">积分抵扣</text>
            <text class="pb-points-empty">暂无可用积分</text>
          </template>
          <template v-else>
            <view class="pb-choice-main">
              <view class="pb-choice-name">可用 {{ a.points }} 积分</view>
              <view class="pb-choice-desc">{{
                trialPointReason ||
                '每 ' + (item.pointsRate ?? 100) + ' 分抵 1 元，单笔最多抵 ' + (item.pointsCap ?? 10) + '%'
              }}</view>
            </view>
            <text
              v-if="!trialPointReason"
              class="pb-points-toggle"
              :class="{ 'is-on': trialPoints }"
              >{{ trialPoints ? '✓ 已启用' : '使用积分' }}</text
            >
          </template>
        </view>

        <view
          id="b-offer-coupons"
          class="pb-coupon-link"
          hover-class="pb-tap"
          aria-role="button"
          @tap="openCouponCenter"
        >
          <text>查看可领优惠券</text>
          <text class="pb-coupon-go">去领券 ›</text>
        </view>

        <view class="pb-sheet-summary">
          <view v-if="trialTotal.reason" class="pb-alert">{{ trialTotal.reason }}</view>
          <template v-else>
            <view v-if="trialFeeState.couponOff > 0 || trialFeeState.pointsCredit > 0" class="pb-sheet-detail">
              <text v-if="trialFeeState.couponOff > 0">券减 ¥{{ money(trialFeeState.couponOff) }}</text>
              <text v-if="trialFeeState.pointsCredit > 0"
                >积分用 {{ trialFeeState.pointsUsed }} 分抵 ¥{{ money(trialFeeState.pointsCredit) }}</text
              >
            </view>
            <view class="pb-sheet-payable">
              <text class="pb-row-label">{{ trialFeeState.payableLabel }}</text>
              <text class="pb-sheet-due">{{ trialFeeState.payableText }}</text>
            </view>
          </template>
          <view
            id="b-offer-confirm"
            class="pb-dock-btn is-full"
            hover-class="pb-tap"
            aria-role="button"
            @tap="confirmOfferPanel"
            >{{ trialTotal.reason ? '请重选优惠' : '确认选择' }}</view
          >
        </view>
      </custom-panel>
    </template>
    <template v-else-if="secondCard">
      <view class="pb-shell">
        <view class="pb-empty">
          <view class="pb-empty-title">{{
            q.no ? '购卡记录不存在或无权查看' : '套餐方案不存在或已下架'
          }}</view>
          <view class="pb-empty-desc">
            {{
              q.no
                ? '请核对当前登录账号，仅购买人本人可查看对应购卡单。'
                : '您可以返回在售套餐重新选购，或查看本人已有持卡。'
            }}
          </view>
          <view class="pb-empty-actions">
            <view class="pb-dock-btn pb-empty-btn" hover-class="pb-tap" @tap="openCardsList">在售套餐</view>
            <view class="pb-outline-btn pb-empty-btn" hover-class="pb-tap" @tap="openMineCards">我的套餐</view>
          </view>
        </view>
      </view>
    </template>
    <template v-else-if="item">
      <view class="bc-card purchase-summary"
        ><view class="bc-title">{{ fee ? '会员权益' : '套餐信息' }}</view>
        <view class="bc-row"
          ><image v-if="item.photo" class="bc-icon" :src="item.photo" mode="aspectFill" /><view
            class="bc-grow"
            ><view class="strong">{{ item.name }}</view
            ><view class="bc-note">{{ fee ? '永久有效 · 新单生效' : item.desc }}</view></view
          ><text v-if="!thirdAppearance || price.reason" class="bc-money">¥{{ money(item.price) }}</text></view
        >
        <view class="bc-row"
          >购买人<text class="bc-val">{{ a.nickname }}</text></view
        >
        <view v-if="sale" class="bc-row"
          >订单号<text>{{ sale.no }} · {{ sale.status }}</text></view
        >
        <view class="bc-note" v-if="!fee"
          >{{ item.giftable ? '发卡后 ' + item.activateDays + ' 天内首次核销激活' : '购卡到账即生效' }} ·
          有效期 {{ validity(item) }}。预约时再选择服务对象及时间。</view
        >
        <view v-else class="bc-note">会费不使用券或积分，不参与赠分及服务进度。</view>
      </view>
      <view class="bc-card" v-if="!price.reason"
        ><view class="bc-title">费用明细</view>
        <view class="bc-row"
          >{{ fee ? '目标等级售价' : '套餐售价' }}<text>¥{{ money(item.price) }}</text></view
        >
        <template v-if="fee && thirdAppearance">
          <view class="bc-row">升级方式<text>{{ price.mode }}</text></view>
          <view class="bc-row" v-if="price.off > 0">原资格抵扣<text class="deduction">−¥{{ money(price.off) }}</text></view>
        </template>
        <view class="bc-row" v-else-if="fee"
          >{{ price.mode }} · 原资格可抵<text>−¥{{ money(price.off) }}</text></view
        >
        <template v-else>
          <view class="bc-row choose" @tap="!sale && (panel = true)">
            {{ thirdAppearance && sale ? '已选优惠' : '优惠选择' }}
            <text class="bc-val">{{ offerLabel }}{{ sale ? '' : ' ›' }}</text>
          </view>
          <view v-if="!thirdAppearance || price.off > 0" class="bc-row"
            >指定套餐券<text class="deduction">−¥{{ money(price.off) }}</text></view
          >
          <view v-if="!thirdAppearance || price.credit > 0" class="bc-row"
            >使用 {{ price.points }} 分<text class="deduction">−¥{{ money(price.credit) }}</text></view
          ></template
        >
        <view v-if="!thirdAppearance" class="bc-row"
          >{{ sale ? sale.payment : '应付' }}<text class="bc-money">¥{{ money(price.amount) }}</text></view
        >
        <view v-if="sale?.review" class="bc-alert">{{ sale.review }}</view>
      </view>
      <view v-if="sale?.status==='已完成'" class="bc-card bc-row after" @tap="go('orders/after',{no:sale.no})">售后与退款<text class="bc-link">{{sale.refund||'查看或申请'}} ›</text></view>
      <view class="bc-alert bc-spaced" v-if="price.reason || error">{{ price.reason || error }}</view>
      <view
        v-if="sale && sale.status === '待付款' && sale.payment !== '核实中'"
        class="bc-line bc-spaced cancel"
        @tap="cancel"
        >取消购买并核实关单</view
      >
      <view class="bc-bar" v-if="!price.reason">
        <view class="bc-grow"
          >{{ thirdAppearance ? (sale ? sale.payment : '应付') : '合计' }} <text class="bc-money">¥{{ money(price.amount) }}</text></view
        >
        <view
          v-if="sale?.status === '已完成'"
          class="bc-primary"
          @tap="go(sale.card ? 'benefits/cards' : 'benefits/index', { card: sale.card })"
          >{{ sale.card ? '查看套餐' : '会员中心' }}</view
        >
        <view v-else-if="sale?.status !== '已取消'" class="bc-primary submit" @tap="submit">{{
          sale ? '查看支付' : !price.amount ? '确认结清' : fee ? '确认升级' : '提交购卡单'
        }}</view></view
      >
      <custom-panel v-if="panel" title="选择优惠" @close="panel = false">
        <view class="bc-note">购卡仅限指定套餐券，不能使用会员减免。</view>
        <view v-for="p in choices" :key="p.id" class="bc-row option" @tap="!p.reason && (choice = p.id)"
          >{{ price.id === p.id ? '✓ ' : '' }}{{ p.label
          }}<text>{{ p.reason || '实付 ¥' + money(p.amount) }}</text></view
        >
        <view class="bc-row" @tap="points = !points">
          可用 {{ Math.max(a.points, 0) }} 分<text>{{ pointsLabel }}</text>
        </view>
        <view class="bc-row" @tap="go('benefits/index', { tab: 'coupons' })">查看可领券<text>›</text></view>
        <view class="bc-primary done" @tap="panel = false">确认选择</view></custom-panel
      >
    </template>
    <custom-page-status v-else-if="thirdAppearance" compact theme-class="care-state" kind="empty"
      :title="q.no ? '购买记录不存在或无权查看' : fee ? '当前会员等级不可购买' : '套餐方案不存在或已下架'"
      description="请从原入口重新选择。" />
    <view v-else class="bc-card">暂无可查看的购买记录</view>
  </view>
  <view v-else-if="secondAppearance" class="care-page cards-stale">
    <view class="pb-shell">
      <view class="pb-empty">
        <view class="pb-empty-title">当前页面已失效</view>
        <view class="pb-empty-desc">登录账号或身份已发生变化，请返回首页重新进入。</view>
        <view class="pb-empty-actions">
          <view class="pb-dock-btn pb-empty-btn" hover-class="pb-tap" @tap="go('index/index', {}, true)">返回首页</view>
        </view>
      </view>
    </view>
  </view>
  <custom-page-status v-else-if="thirdAppearance" theme-class="entry-third" kind="empty" title="当前页面已失效"
    description="登录账号或身份已变化，请从首页重新进入。" primary="返回首页" @primary="go('index/index', {}, true)" />
  <!-- #endif -->
</template>
<style scoped lang="scss">
/* #ifdef PEIZHEN_PREVIEW */
@import "./benefits.scss";

.target {
  min-height:112rpx; gap:12rpx; font-size:max(16px,32rpx); font-weight:650;
  image { width:42rpx; height:42rpx; }
  .duration { margin-left:6rpx; font-size:max(12px,23rpx); font-weight:500; }
  .list-price { font-size:max(15px,29rpx); }
}
.charge-line {
  display:flex; align-items:center; gap:20rpx;
  min-height:126rpx; padding:26rpx;
  border-bottom:1px solid var(--care-border);
}
.summary-icon { width:46rpx; height:46rpx; flex:none; }
.credit { color:var(--care-link); font-weight:650; font-size:34rpx; }
.read-rule { font-size:max(13px,25rpx); }
.perk {
  min-height:118rpx; padding:20rpx 30rpx; font-size:max(15px,28rpx);
  font-weight:550; color:#84491e;
}
.cancel { min-height:44px; display:flex;align-items:center;justify-content:center;color:var(--care-muted);margin-top:16rpx; }
.pay-dock {
  position:fixed; bottom:0; left:0; right:0; z-index:5;
  background:white; padding:18rpx var(--member-edge) calc(22rpx + env(safe-area-inset-bottom));
}
.gold-action {
  display:flex; align-items:stretch; background:linear-gradient(105deg,#ed903e,#f6a054);
  border-radius:80rpx; font-size:max(16px,31rpx); font-weight:650;
  .sum { display:flex; align-items:center; color:#502400; padding:14rpx 0 14rpx 40rpx; }
}
.pay-action { display:flex; align-items:center; justify-content:center; width:43%; min-height:max(46px,88rpx); border-radius:72rpx; background:#ffedac; color:#954111; }

/* 外观 B · E07 购卡确认 */
.purchase-b-page {
  --pb-bg: #faf7f2;
  --pb-surface: #ffffff;
  --pb-ink: #2c241d;
  --pb-ink-strong: #4a2a0b;
  --pb-muted: #66584b;
  --pb-accent: #a6460f;
  --pb-line: #efe4d6;
  --pb-cta-start: #ef9148;
  --pb-cta-end: #e76f28;
  --pb-shadow: 0 8rpx 26rpx rgba(94, 52, 18, 0.055);
  background: var(--pb-bg);
  color: var(--pb-ink);
  min-height: 100vh;
  padding-bottom: 164rpx;
  padding-bottom: calc(164rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(164rpx + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.purchase-b-page .care-header {
  background: #ffffff;
  color: var(--pb-ink);
  border-bottom: 1px solid #f4ede3;
}
.pb-tap {
  opacity: 0.78;
}
.pb-shell {
  padding: 20rpx 28rpx 32rpx;
}
.pb-status-bar {
  border-radius: 20rpx;
  padding: 20rpx 24rpx;
  margin-bottom: 18rpx;
  background: #fff3e4;
  color: #7c380e;
}
.pb-status-bar.is-warn {
  background: #fff0df;
  color: #8f3c0a;
}
.pb-status-bar.is-done {
  background: #f5efe6;
  color: #4f3a24;
}
.pb-status-bar.is-muted {
  background: #f0ece7;
  color: #5b534b;
}
.pb-status-title {
  font-size: max(15px, 30rpx);
  font-weight: 700;
}
.pb-status-desc {
  margin-top: 6rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.5;
}
.pb-card {
  background: var(--pb-surface);
  border-radius: 26rpx;
  overflow: hidden;
  box-shadow: var(--pb-shadow);
}
.pb-card + .pb-card {
  margin-top: 20rpx;
}
.pb-pass-head {
  position: relative;
  overflow: hidden;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  padding: 26rpx 26rpx 24rpx;
  color: var(--pb-ink-strong);
  background: linear-gradient(135deg, #f5cfb0 0%, #f9e4d1 55%, #f3d2b6 100%);
}
.pb-pass-head.theme-gold {
  background: linear-gradient(135deg, #f8e4a8 0%, #fcf2cf 56%, #f2d48c 100%);
}
.pb-pass-head.theme-honey {
  background: linear-gradient(135deg, #f2d4a6 0%, #faf0db 52%, #e9c58e 100%);
}
.pb-pass-head.theme-peach {
  background: linear-gradient(135deg, #f7cfc2 0%, #fde9e1 55%, #f2c3b3 100%);
}
.pb-pass-head.theme-sand {
  background: linear-gradient(135deg, #e9dac5 0%, #f7efe2 58%, #dfcbb0 100%);
}
.pb-pass-sheen {
  position: absolute;
  top: -36rpx;
  bottom: -36rpx;
  left: 42%;
  width: 84rpx;
  background: linear-gradient(90deg, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, 0.34) 50%, rgba(255, 255, 255, 0) 100%);
  transform: rotate(22deg);
  pointer-events: none;
}
.pb-pass-main {
  position: relative;
  z-index: 1;
  flex: 1;
  min-width: 0;
}
.pb-pass-name {
  font-size: max(17px, 34rpx);
  font-weight: 800;
  line-height: 1.28;
  color: #4a2808;
}
.pb-pass-tags {
  display: flex;
  flex-wrap: wrap;
  gap: 8rpx;
  margin-top: 12rpx;
}
.pb-pass-chip {
  font-size: max(11px, 21rpx);
  font-weight: 600;
  color: #6b3c14;
  background: rgba(255, 252, 246, 0.85);
  padding: 4rpx 14rpx;
  border-radius: 999rpx;
  white-space: nowrap;
}
.pb-pass-crown {
  position: relative;
  z-index: 1;
  width: 92rpx;
  height: 90rpx;
  flex: none;
  opacity: 0.92;
}
.pb-section-body {
  padding: 12rpx 26rpx 26rpx;
}
.pb-line-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 46px;
  border-bottom: 0.5px solid #f4eee6;
}
.pb-row-label {
  font-size: max(13px, 26rpx);
  color: var(--pb-muted);
  flex: none;
}
.pb-buyer-val {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 10rpx;
  min-width: 0;
  flex: 1;
}
.pb-buyer-name {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--pb-ink);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.pb-groups-block {
  padding: 20rpx 0 18rpx;
}
.pb-sub-title {
  font-size: max(14px, 27rpx);
  font-weight: 650;
  color: var(--pb-ink);
  margin-bottom: 12rpx;
}
.pb-group-item + .pb-group-item {
  margin-top: 14rpx;
  padding-top: 14rpx;
  border-top: 0.5px solid #f4eee6;
}
.pb-group-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
}
.pb-group-name {
  flex: 1;
  min-width: 0;
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--pb-ink);
}
.pb-group-quota {
  flex: none;
  white-space: nowrap;
  font-size: max(13px, 25rpx);
  font-weight: 650;
  color: var(--pb-accent);
}
.pb-group-scope,
.pb-group-services {
  margin-top: 4rpx;
  font-size: max(12px, 23rpx);
  color: var(--pb-muted);
  line-height: 1.5;
}
.pb-rules-box {
  background: #faf6f0;
  border-radius: 16rpx;
  padding: 18rpx 20rpx;
}
.pb-rule-item {
  display: flex;
  align-items: flex-start;
  gap: 14rpx;
  font-size: max(12px, 23rpx);
  line-height: 1.55;
}
.pb-rule-item + .pb-rule-item {
  margin-top: 8rpx;
}
.pb-rule-k {
  flex: none;
  color: #7c6958;
  font-weight: 550;
}
.pb-rule-v {
  flex: 1;
  min-width: 0;
  color: #3f3328;
}
.pb-rule-v.is-strong {
  color: var(--pb-accent);
  font-weight: 600;
}
.pb-rule-sub {
  margin-top: 2rpx;
  color: #5b4938;
}
.pb-rule-hint {
  margin-top: 10rpx;
  padding-top: 10rpx;
  border-top: 0.5px solid #ede2d4;
  font-size: max(11px, 22rpx);
  color: var(--pb-muted);
  line-height: 1.5;
}

.pb-fee-card {
  padding: 24rpx 26rpx 22rpx;
}
.pb-card-heading {
  font-size: max(15px, 30rpx);
  font-weight: 700;
  color: var(--pb-ink);
  margin-bottom: 12rpx;
}
.pb-fee-row,
.pb-meta-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 40px;
}
.pb-fee-num {
  font-size: max(15px, 29rpx);
  font-weight: 600;
  color: var(--pb-ink);
}
.pb-fee-num.is-warn {
  color: #b43c12;
  font-size: max(13px, 25rpx);
}
.pb-fee-minus {
  font-size: max(14px, 28rpx);
  font-weight: 650;
  color: #c24b12;
}
.pb-offer-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  min-height: 46px;
  margin: 8rpx 0;
  padding: 10rpx 18rpx;
  border-radius: 14rpx;
  background: #fff6eb;
  user-select: none;
}
.pb-offer-row.is-warn {
  background: #fff0e4;
}
.pb-offer-label {
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: #7c3b12;
  flex: none;
}
.pb-offer-right {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 4rpx;
  min-width: 0;
  flex: 1;
  color: #9e4511;
}
.pb-offer-val {
  font-size: max(13px, 25rpx);
  font-weight: 550;
  text-align: right;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.pb-offer-val.is-warn {
  color: #b43c12;
  font-weight: 650;
}
.pb-total-row {
  margin-top: 6rpx;
  padding-top: 14rpx;
  border-top: 0.5px solid #f0e6d9;
}
.pb-total-label {
  font-size: max(14px, 28rpx);
  font-weight: 650;
  color: var(--pb-ink);
}
.pb-total-num {
  font-size: max(20px, 40rpx);
  font-weight: 800;
  color: #c84e12;
}
.pb-total-num.is-zero {
  color: #98460e;
}
.pb-meta-divider {
  height: 0.5px;
  background: #f0e6d9;
  margin: 10rpx 0 8rpx;
}
.pb-meta-val {
  flex: 1;
  min-width: 0;
  text-align: right;
  font-size: max(13px, 25rpx);
  color: #463a2f;
}
.pb-after-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  min-height: 44px;
  margin-top: 6rpx;
  padding-top: 8rpx;
  border-top: 0.5px solid #f0e6d9;
  user-select: none;
}
.pb-after-link {
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: var(--pb-accent);
}
.pb-fee-note {
  margin-top: 10rpx;
  font-size: max(11px, 22rpx);
  line-height: 1.55;
  color: var(--pb-muted);
}
.pb-alert {
  margin-top: 18rpx;
  padding: 18rpx 22rpx;
  border-radius: 16rpx;
  background: #fff2e2;
  color: #8f3e0e;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
}
.pb-cancel-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  margin-top: 16rpx;
  font-size: max(13px, 26rpx);
  color: var(--pb-muted);
  user-select: none;
}

/* 底部结算栏 */
.pb-dock {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 8;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 20rpx;
  background: #ffffff;
  border-top: 0.5px solid #efe5d8;
  padding: 16rpx 28rpx 18rpx;
  padding-bottom: calc(18rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(18rpx + env(safe-area-inset-bottom));
}
.pb-dock-sum {
  flex: 1;
  min-width: 0;
}
.pb-dock-top {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 6rpx 10rpx;
}
.pb-dock-label {
  font-size: max(12px, 24rpx);
  color: var(--pb-muted);
}
.pb-dock-amount {
  font-size: max(20px, 42rpx);
  font-weight: 800;
  line-height: 1.1;
  color: #c84e12;
}
.pb-dock-amount.is-unknown {
  font-size: max(16px, 32rpx);
  color: #b43c12;
}
.pb-dock-amount.is-zero {
  color: #98460e;
}
.pb-dock-sub {
  margin-top: 4rpx;
  font-size: max(11px, 21rpx);
  color: var(--pb-muted);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.pb-dock-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  min-width: 224rpx;
  min-height: 46px;
  padding: 0 34rpx;
  border-radius: 999rpx;
  background: linear-gradient(90deg, var(--pb-cta-start) 0%, var(--pb-cta-end) 100%);
  color: #ffffff;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  box-shadow: 0 8rpx 18rpx rgba(231, 111, 40, 0.22);
  user-select: none;
}
.pb-dock-btn.is-full {
  flex: 1;
  width: 100%;
}
.pb-dock-btn.is-disabled {
  background: #e5ded6;
  color: #62584f;
  box-shadow: none;
}

/* 优惠选择弹窗 */
.pb-sheet-tip {
  font-size: max(12px, 23rpx);
  color: #6e5f52;
  line-height: 1.5;
  margin-bottom: 14rpx;
}
.pb-choice {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  padding: 20rpx 22rpx;
  border-radius: 16rpx;
  border: 1px solid #f0e6d9;
  background: #faf7f2;
  margin-bottom: 14rpx;
  user-select: none;
}
.pb-choice.is-selected {
  background: #fff5e9;
  border-color: #ec9654;
}
.pb-choice.is-unavailable {
  background: #f5f3f0;
  border-color: transparent;
  opacity: 0.78;
}
.pb-choice-main {
  flex: 1;
  min-width: 0;
}
.pb-choice-name {
  display: flex;
  align-items: center;
  gap: 8rpx;
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: #2c241d;
}
.pb-choice-check {
  color: #c84e12;
  font-weight: 800;
}
.pb-choice-desc {
  margin-top: 4rpx;
  font-size: max(12px, 22rpx);
  color: #6e5f52;
  line-height: 1.45;
}
.pb-choice-amt {
  flex: none;
  font-size: max(15px, 29rpx);
  font-weight: 700;
  color: #c84e12;
  white-space: nowrap;
}
.pb-points-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 54px;
  padding: 18rpx 4rpx;
  border-top: 0.5px solid #efe4d6;
  border-bottom: 0.5px solid #efe4d6;
  user-select: none;
}
.pb-points-empty {
  flex: none;
  font-size: max(12px, 24rpx);
  color: #7c6d60;
}
.pb-points-toggle {
  flex: none;
  white-space: nowrap;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: #a6460f;
  background: #fff2e3;
  padding: 10rpx 20rpx;
  border-radius: 999rpx;
}
.pb-points-toggle.is-on {
  background: linear-gradient(90deg, #ef9148, #e76f28);
  color: #ffffff;
}
.pb-coupon-link {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 46px;
  font-size: max(13px, 26rpx);
  color: #3d3127;
  user-select: none;
}
.pb-coupon-go {
  color: #a6460f;
  font-weight: 600;
}
.pb-sheet-summary {
  position: sticky;
  bottom: 0;
  background: #ffffff;
  padding: 16rpx 0 8rpx;
  border-top: 0.5px solid #f0e6d9;
}
.pb-sheet-detail {
  display: flex;
  flex-wrap: wrap;
  gap: 8rpx 18rpx;
  font-size: max(12px, 23rpx);
  color: #9e4511;
  margin-bottom: 6rpx;
}
.pb-sheet-payable {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  margin-bottom: 14rpx;
}
.pb-sheet-due {
  font-size: max(19px, 38rpx);
  font-weight: 800;
  color: #c84e12;
}

/* 空态与失效兜底 */
.cards-stale {
  background: #faf7f2;
  min-height: 100vh;
}
.pb-empty {
  margin-top: 64rpx;
  background: #ffffff;
  border-radius: 28rpx;
  padding: 56rpx 36rpx;
  text-align: center;
  box-shadow: 0 8rpx 26rpx rgba(94, 52, 18, 0.055);
}
.pb-empty-title {
  font-size: max(16px, 32rpx);
  font-weight: 650;
  color: #2c241d;
}
.pb-empty-desc {
  margin-top: 14rpx;
  font-size: max(13px, 26rpx);
  color: #66584b;
  line-height: 1.6;
}
.pb-empty-actions {
  display: flex;
  flex-wrap: wrap;
  justify-content: center;
  gap: 18rpx;
  margin-top: 34rpx;
}
.pb-empty-btn {
  min-width: 200rpx;
}
.pb-outline-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 46px;
  padding: 0 32rpx;
  border-radius: 999rpx;
  border: 1px solid #dfd3c5;
  background: #ffffff;
  color: #2c241d;
  font-size: max(14px, 27rpx);
  font-weight: 550;
  user-select: none;
}
@media (max-width: 340px) {
  .pb-dock-btn {
    min-width: 196rpx;
    padding: 0 24rpx;
  }
}
.care-third .purchase-summary {
  background:linear-gradient(155deg,#e0f7f4,white 60%);
  .bc-title { margin-bottom:16rpx; color:var(--care-link); }
  .strong { color:var(--care-text); font-size:16px; }
  .bc-icon { width:108rpx; height:108rpx; }
  .bc-row { align-items:center; padding-top:20rpx; padding-bottom:20rpx; }
}
.care-third .choose .bc-val { color:var(--care-link); }
.care-third .bc-line.cancel { margin:20rpx var(--care-gutter); }
.care-third .deduction { color:var(--care-price); font-weight:600; }
.care-third .bc-bar { padding-left:24rpx; padding-right:24rpx; }
.care-third .bc-bar .bc-primary { flex:none; min-width:38%; }
.care-third .bc-money { font-size:18px; }
/* #endif */
</style>
