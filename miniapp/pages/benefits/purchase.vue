<script setup>
import { avatar, nickname } from '@/store/account.js'
import { secondAppearance } from '@/store/appearance.js'
import { returnToMember } from '@/store/booking.js'
import { discount } from '@/utils/benefit-display.js'
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import { user as a, privatePage, go, market as m, toast, refreshBenefits, consume } from '@/store/local.js'
import { offers, quote } from '@/utils/booking.js'
import { feeQuote, mine, validity } from '@/utils/benefits.js'
import { purchase, closeOrder } from '@/utils/settlement.js'
import { money } from '@/utils/format.js'
const valid = privatePage(),
  q = ref({}),
  choice = ref(''),
  points = ref(true),
  panel = ref(false),
  key = 'buy-' + Date.now(),
  error = ref('')
onLoad((args) => (q.value = args))
onShow(() => {
  if (!valid.value) return
  refreshBenefits()
  if (secondFee.value) error.value = ''
  if (secondFee.value && !sale.value && item.value) shown.value = feeQuote(a.value, item.value.rank)
})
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
const shown = ref(null)
const current = computed(() => m.levels[a.value.level.rank])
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
const draft = computed(() => ({
  item: item.value,
  kind: 'card',
  price: item.value.price,
  plan: choice.value,
  usePoints: points.value,
}))
const price = computed(
  () => sale.value?.quote || (fee.value ? (secondFee.value && shown.value) || feeQuote(a.value, item.value.rank) : quote(a.value, draft.value)),
)
const amountTitle = computed(() => {
  const payment = sale.value?.payment
  if (!payment || payment === '未付') return '应付'
  if (payment === '已关闭') return '原应付'
  return payment === '核实中' ? '原单' : payment
})
const choices = computed(() => offers(a.value, draft.value))
function submit() {
  if (!valid.value || !item.value || price.value.reason) return
  if (consume('提交失败')) {
    error.value = '暂时无法提交，已保留选择，请重试'
    if (secondFee.value) toast(error.value)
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
      return
    }
    if (secondFee.value && r.order.item.rank !== item.value.rank) {
      toast('请先处理已有会员订单')
      return go('benefits/purchase', { no: r.order.no }, true)
    }
    o = r.order
  }
  go(o.status === '待付款' ? 'booking/pay' : 'booking/result', { no: o.no }, true)
}
function cancel() {
  if (!sale.value || sale.value.status !== '待付款' || sale.value.payment === '核实中') return
  closeOrder(a.value, sale.value)
  toast('已确认关单')
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view v-if="valid" class="care-page bc care-equity" :class="{ 'care-second': secondFee, 'member-theme': secondFee }">
    <view class="care-header"
      ><custom-page-header inverse back :title="secondFee ? (sale ? '会员订单' : current.rank ? '确认升级' : '确认开通') : sale ? '购买记录' : fee ? '确认升级' : '确认购卡'"
    /></view>
    <template v-if="secondFee && item">
      <view class="member-top">
        <custom-account-avatar size="94rpx" disabled aria-hidden="true" :src="avatar" />
        <view class="bc-grow">
          <view class="member-name">{{ nickname || '微信用户' }} <text>{{ sale ? '当前' : '' }}{{ current.name }}</text></view>
          <view class="member-desc">{{ sale ? '本单按购买时的规则计价' : '开通后享受指定服务减免' }}</view>
          <view class="history-link records" hover-class="bc-press" @tap="openRecords">购买记录 ›</view>
        </view>
        <image class="royal" src="/static/care/member-crown.svg" />
      </view>
      <view class="member-paper">
        <view class="gold-band target">
          <text class="bc-grow">{{ item.name }} · 永久有效</text>
          <text v-if="!price.reason">售价 ¥{{ money(price.price) }}</text>
        </view>
        <template v-if="!price.reason">
          <view class="charge-line">
            <view class="disc paid-check">¥</view>
            <view class="bc-grow">
              <view class="name">{{ price.mode === '补差' ? '补差计价' : '全额购买' }}</view>
              <view class="muted">{{ price.off ? '原付费资格抵扣' : price.mode === '补差' ? '暂无可抵扣的付费资格' : '按等级售价支付' }}</view>
            </view>
            <view v-if="price.off" class="credit">−¥{{ money(price.off) }}</view>
            <view v-else class="checked">✓</view>
          </view>
          <view v-if="sale" class="receipt">
            <view class="bc-row">订单编号<text class="bc-val">{{ sale.no }}</text></view>
            <view class="bc-row">购买时间<text>{{ sale.created }}</text></view>
            <view class="bc-row">订单状态<text>{{ sale.status }}</text></view>
            <view v-if="sale.review" class="bc-alert">{{ sale.review }}</view>
            <view v-if="sale.status === '已完成'" class="bc-row after" @tap="go('orders/after',{ no:sale.no })">售后与退款<text class="bc-link">{{ sale.refund || '查看或申请' }} ›</text></view>
          </view>
          <view class="rule-row rules" hover-class="bc-press" @tap="panel = true">
            <view class="disc info">i</view>
            <view class="bc-grow"><view class="name">升级规则</view><view class="muted">了解计价方式和权益生效时间</view></view>
            <text>查看 ›</text>
          </view>
        </template>
        <view v-if="price.reason || error" class="bc-alert">{{ price.reason || error }}</view>
        <view class="section-title">会员权益</view>
        <view class="gold-band perk"><view class="seal">✓</view><text class="bc-grow">{{ discount(item) }}</text></view>
        <view class="gold-band perk"><view class="seal"><image src="/static/care/member-crown.svg" /></view><text class="bc-grow">本人或为家人预约，均可按本账号等级享受</text></view>
        <view class="fine-print">完成升级后从下一笔新订单生效。会费不使用积分或优惠券，不赠积分，不计入升级进度。</view>
        <view v-if="sale && sale.status === '待付款' && sale.payment !== '核实中'" class="cancel" hover-class="bc-press" @tap="cancel">取消购买并核实关单</view>
      </view>
      <view class="pay-dock">
        <view v-if="price.reason" class="bc-primary bc-grow" @tap="center">返回会员中心</view>
        <view v-else class="gold-action">
          <view class="bc-grow sum">{{ amountTitle }} ¥{{ money(price.amount) }}</view>
          <view v-if="sale && sale.status !== '待付款'" class="pay-action center" hover-class="gold-press" @tap="center">会员中心</view>
          <view v-else class="pay-action submit" hover-class="gold-press" @tap="submit">{{ sale ? sale.payment === '核实中' ? '查询原单' : '查看支付' : !price.amount ? '确认结清' : current.rank ? '确认升级' : '确认开通' }}</view>
        </view>
      </view>
      <custom-panel v-if="panel" second title="升级规则" @close="panel = false">
        <view class="bc-note">{{ price.mode === '补差' ? '当前付费等级的有效实付与已承接抵扣可用于补差，最多抵至目标售价。自动升级和赠送等级不抵扣。' : '按目标等级的当前售价全额购买，原资格不抵扣。' }}</view>
        <view class="bc-note">等级永久有效，仅享当前等级权益。升级不改变历史订单，单次服务的会员减免与优惠券二选一。</view>
        <view class="bc-primary done" hover-class="bc-press" @tap="panel = false">我知道了</view>
      </custom-panel>
    </template>
    <template v-else-if="item">
      <view class="bc-card"
        ><view class="bc-title">{{ fee ? '会员权益' : '套餐信息' }}</view>
        <view class="bc-row"
          ><image v-if="item.photo" class="bc-icon" :src="item.photo" mode="aspectFill" /><view
            class="bc-grow"
            ><view class="strong">{{ item.name }}</view
            ><view class="bc-note">{{ fee ? '永久有效 · 新单生效' : item.desc }}</view></view
          ><text class="bc-money">¥{{ money(item.price) }}</text></view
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
        <view class="bc-row" v-if="fee"
          >{{ price.mode }} · 原资格可抵<text>−¥{{ money(price.off) }}</text></view
        >
        <template v-else>
          <view class="bc-row choose" @tap="!sale && (panel = true)"
            >优惠选择<text class="bc-val">{{ price.label }}{{ sale ? '' : ' ›' }}</text></view
          >
          <view class="bc-row"
            >指定套餐券<text>−¥{{ money(price.off) }}</text></view
          >
          <view class="bc-row"
            >使用 {{ price.points }} 分<text>−¥{{ money(price.credit) }}</text></view
          ></template
        >
        <view class="bc-row"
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
          >合计 <text class="bc-money">¥{{ money(price.amount) }}</text></view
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
        <view class="bc-row" @tap="points = !points"
          >可用 {{ Math.max(a.points, 0) }} 分<text>{{
            !price.combine ? '不可用积分' : points ? '已使用 ' + price.points + ' 分' : '不用积分'
          }}</text></view
        >
        <view class="bc-row" @tap="go('benefits/index', { tab: 'coupons' })">查看可领券<text>›</text></view>
        <view class="bc-primary done" @tap="panel = false">确认选择</view></custom-panel
      >
    </template>
    <view v-else class="bc-card">暂无可查看的购买记录</view>
  </view>
</template>

<style scoped lang="scss">
@import "./benefits.scss";

.target { min-height:110rpx; font-size:max(15px,29rpx); font-weight:650; }
.charge-line {
  display:flex; align-items:center; gap:20rpx;
  margin-top:28rpx; border:1px solid #efe7de;
  min-height:120rpx; padding:19rpx 26rpx; border-radius:var(--member-round);
}
.disc,.checked { border-radius:50%; background:#e79948; color:white; width:50rpx; height:50rpx; display:flex; align-items:center; justify-content:center; flex:none; }
.paid-check { color:#218957; background:#e1f7ea; font-size:34rpx; }
.info { font-family:Georgia,serif; font-weight:700; font-size:32rpx; }
.checked { width:32rpx; height:32rpx; font-size:22rpx; }
.credit { color:var(--care-link); font-weight:600; }
.perk { min-height:118rpx; padding:23rpx 32rpx; font-weight:600; }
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
</style>
