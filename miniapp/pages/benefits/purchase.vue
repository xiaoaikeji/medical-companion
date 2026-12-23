<script setup>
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
onShow(refreshBenefits)
const sale = computed(() => valid.value && mine(a.value).find((x) => x.no === q.value.no))
const fee = computed(() => (sale.value ? sale.value.kind === 'fee' : !!q.value.rank))
const item = computed(() =>
  q.value.no
    ? sale.value?.item
    : fee.value
      ? m.levels[+q.value.rank]
      : m.plans.find((p) => p.id === q.value.plan),
)
const draft = computed(() => ({
  item: item.value,
  kind: 'card',
  price: item.value.price,
  plan: choice.value,
  usePoints: points.value,
}))
const price = computed(
  () => sale.value?.quote || (fee.value ? feeQuote(a.value, item.value.rank) : quote(a.value, draft.value)),
)
const choices = computed(() => offers(a.value, draft.value))
function submit() {
  if (!valid.value || !item.value) return
  if (consume('提交失败')) return (error.value = '暂时无法提交，已保留选择，请重试')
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
    if (r.error) return (error.value = r.error)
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
  <view v-if="valid" class="care-page bc care-equity">
    <view class="care-header"
      ><custom-page-header inverse back :title="sale ? '购买记录' : fee ? '确认升级' : '确认购卡'"
    /></view>
    <template v-if="item">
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
</style>
