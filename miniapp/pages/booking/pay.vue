<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { ref, computed } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { careIcons } from '@/config/care-icons.js'
import { localTime, money } from '@/utils/format.js'
import { currentOrder } from '@/store/booking.js'
import { user, go, back } from '@/store/local.js'
import { checkout, channels, queryOriginal, queryChannels } from '@/utils/settlement.js'
const { order: o, open } = currentOrder(true)
const queryChoice = ref(0)
const imageError = ref(false)
const coverError = ref('')
const modes = [...channels, '模拟付款期限已到']
function simulate(e) {
  if (!o.value || o.value.busy) return
  const index = +e.detail.value
  if (querying.value) queryChoice.value = index
  else if (index === channels.length) {
    o.value.deadline = Date.now()
    tick.value = Date.now()
  } else choice.value = index
}
const tick = ref(Date.now()),
  choice = ref(0)
let timer, active = false
function stop() {
  active = false
  clearInterval(timer)
}
onShow(() => {
  stop()
  active = true
  tick.value = Date.now()
  timer = setInterval(() => (tick.value = Date.now()), 1000)
})
onHide(stop)
onUnload(stop)
const left = computed(() => Math.max(0, Math.ceil(((o.value?.deadline || 0) - tick.value) / 1000)))
const countdown = computed(() => Math.floor(left.value / 60) + ':' + String(left.value % 60).padStart(2, '0'))
const querying = computed(() => o.value?.status === '待付款' && (o.value.payment === '核实中' || !left.value))
const step = computed(() => {
  const x = o.value
  if (!x || x.status !== '待付款' || !Number.isSafeInteger(x.amount) || x.amount < 0) return 'detail'
  if (x.payment === '核实中') return 'query'
  if (x.payment !== '未付') return 'detail'
  if (x.amount && !left.value) return 'query'
  if (x.review) return 'detail'
  return x.amount ? 'pay' : 'cover'
})
const photo = computed(() => {
  const src = o.value?.item?.photo
  return src?.startsWith('/static/care/') ? src : ''
})
const paymentLabel = computed(() => {
  const x = o.value
  if (step.value === 'pay') return '应付金额'
  if (step.value === 'cover') return '无需现金支付'
  if (x?.payment === '已付款') return '原实付金额'
  if (x?.payment === '权益结清') return '权益已结清'
  if (x?.payment === '已关闭') return '交易已关闭'
  if (x?.status === '待客服协调') return '待客服协调'
  return '原单金额'
})
function detail() {
  const x = o.value
  if (!x || x.busy) return
  if (x.kind) go('benefits/purchase', { no: x.no }, true)
  else open('orders/detail', true)
}
async function pay(intent) {
  if (!o.value || o.value.busy || !active) return
  const current = o.value
  const third = thirdAppearance.value
  if (third) {
    tick.value = Date.now()
    // 旧的查款按钮不能在状态变化后变成一次新付款。
    if (intent !== step.value || intent === 'detail') return
  }
  if (third ? intent === 'query' : querying.value) await queryOriginal(user.value, current, queryChoice.value)
  else await checkout(user.value, current, choice.value)
  if (!active || o.value !== current) return
  if (third && current.status === '待付款' && !current.amount) {
    coverError.value = '暂时无法确认权益，请返回订单核对安排'
    return
  }
  if (!current.review || (third && current.status !== '待付款')) open('booking/result', true)
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useLivePay } from './live-payment.js'
const {
  order,
  payMode,
  pendingConfirm,
  cashierPending,
  uncertain,
  busy,
  busyLabel,
  reloading,
  notice,
  noticeTone,
  pageTitle,
  hero,
  expired,
  countdown,
  canPay,
  canCover,
  canQuery,
  canRefresh,
  canOpenResult,
  canOpenDetail,
  statusText,
  failed,
  requestPay,
  requestCover,
  cancelConfirm,
  confirmAction,
  queryPayment,
  reload,
  openResult,
  openDetail,
} = useLivePay()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="thirdAppearance" class="care-page cashier-c">
    <view class="care-header"><custom-page-header back :title="!o || step === 'detail' ? '订单信息' : step === 'query' ? '查询原单' : step === 'cover' ? '确认权益' : '支付订单'" /></view>
    <template v-if="o">
      <view class="aqua">
        <view class="receipt">
          <view class="balance">
            <view class="label">{{ paymentLabel }}</view>
            <view v-if="o.amount > 0 && o.status !== '待客服协调'" class="amount"><text>¥</text>{{ money(o.amount) }}</view>
            <template v-if="step === 'pay'">
              <view class="remaining"><view class="clock" />剩余付款时间 <text>{{ countdown }}</text></view>
              <view v-if="o.hold" class="muted reserved">该时段为你保留至付款截止时间</view>
            </template>
            <view v-else-if="step === 'query'" class="hint">{{ o.payment === '核实中' ? '款项核实中，请勿重复支付' : '付款时间已到，请查询原单' }}</view>
            <view v-else-if="o.status === '待客服协调'" class="hint">安排确认前暂不收费</view>
            <view v-else-if="o.review || coverError" class="hint">{{ o.review || coverError }}</view>
          </view>
          <view class="tear" />
          <view class="subject">
            <image v-if="photo && !imageError" :src="photo" mode="aspectFill" aria-hidden="true" @error="imageError = true" />
            <view class="caption">
              <view class="name">{{ o.name }}</view>
              <view class="muted">{{ o.kind === 'fee' ? '会员等级' : o.kind ? '所购套餐' : localTime(o.start) }}</view>
            </view>
          </view>
          <view class="row" v-if="!o.kind">服务人员<text>{{ o.person || o.requestedPerson || '平台安排' }}</text></view>
          <view class="row" v-if="o.quote?.label && !o.kind">结算方式<text>{{ o.quote.label }}{{ o.quote.points ? ' · 用 ' + o.quote.points + ' 积分' : '' }}</text></view>
          <view class="row">订单号<text selectable>{{ o.no }}</text></view>
          <view v-if="o.paymentNo" class="row">支付单号<text selectable>{{ o.paymentNo }}</text></view>
        </view>
      </view>
      <view v-if="step === 'pay'" class="method-c">
        <image :src="careIcons.payment" aria-hidden="true" />微信支付<view class="check" />
      </view>
      <picker v-if="step === 'pay' || (step === 'query' && o.paymentNo)" class="channel"
        :disabled="o.busy" :range="step === 'query' ? queryChannels : modes" :value="step === 'query' ? queryChoice : choice" @change="simulate">
        <view class="preview">开发预览 · {{ step === 'query' ? queryChannels[queryChoice] : modes[choice] }} ›</view>
      </picker>
      <view class="dock">
        <button v-if="step === 'query'" class="primary query" :disabled="o.busy" @tap="pay('query')">{{ o.busy ? '正在查询…' : '查询原单' }}</button>
        <button v-else-if="step === 'pay'" class="primary pay" :disabled="o.busy" @tap="pay('pay')">{{ o.busy ? '正在核对…' : '确认支付' }}</button>
        <button v-else-if="step === 'cover' && !coverError" class="primary cover" :disabled="o.busy" @tap="pay('cover')">确认使用权益</button>
        <button v-else class="primary detail" :disabled="o.busy" @tap="detail">查看订单</button>
      </view>
    </template>
    <view v-else class="missing">当前无法查看这笔订单<button class="primary" @tap="back">返回</button></view>
  </view>
  <view v-else-if="o" class="bc care-page" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back :title="querying ? '查询原单' : '支付订单'" /></view>
    <view class="sum"
      ><view>{{ querying ? '原单金额' : '支付金额' }}</view>
      <view class="num"><text>¥</text>{{ money(o.amount) }}</view>
      <view v-if="querying" class="bc-alert">{{ o.payment === '核实中' ? '款项核实中，请勿重复支付。' : '付款时间已到，请查询原单。' }}</view>
      <view v-else-if="o.status === '待付款'" class="pay-time">
        剩余付款时间 {{ countdown }}
        <view v-if="left && o.hold" class="bc-note">该时段为你保留至付款截止时间</view>
      </view>
    </view>
    <view v-if="!querying && o.status === '待付款'" class="bc-card method">
      <view class="bc-title">选择支付方式</view>
      <view class="bc-between way"
        ><image class="wx" :src="careIcons.payment" aria-hidden="true" /><text class="bc-grow">微信支付</text><view class="radio"
      /></view>
    </view>
    <view class="bc-card">
      <view class="bc-title">订单信息</view>
      <template v-if="secondAppearance && !o.kind">
        <view class="bc-row">服务时间<text class="bc-val">{{ localTime(o.start) }}</text></view>
        <view class="bc-row">服务人员<text class="bc-val">{{ o.requestedPerson || o.person || '平台安排' }}</text></view>
        <view class="bc-row" v-if="o.quote?.label">结算方式<text class="bc-val">{{ o.quote.label }}{{ o.quote.points ? ' · 用 ' + o.quote.points + ' 积分' : '' }}</text></view>
      </template>
      <view class="bc-row"
        >{{o.kind==='fee'?'目标等级':o.kind?'所购套餐':'服务项目'}}<text class="bc-val">{{ o.name }}</text></view
      >
      <view class="bc-row"
        >订单编号<text>{{ o.no }}</text></view
      >
      <view class="bc-row" v-if="o.paymentNo"
        >支付编号<text>{{ o.paymentNo }}</text></view
      >
      <view v-if="o.review" class="bc-alert">{{ o.review }}</view>
    </view>
    <picker v-if="o.status === '待付款' && (!querying || o.paymentNo)" class="channel" :range="querying ? queryChannels : modes" :value="querying ? queryChoice : choice" @change="simulate"
      ><view class="bc-spaced bc-note">开发预览 · {{ querying ? queryChannels[queryChoice] : modes[choice] }} ›</view></picker
    >
    <view class="bc-bar"
      ><view class="bc-small"
        >{{ querying ? '原单' : '应付' }} <text class="bc-money">¥{{ money(o.amount) }}</text></view
      >
      <view v-if="o.status !== '待付款' || o.review" class="bc-primary" @tap="o.kind?go('benefits/purchase',{no:o.no},true):open('orders/detail',true)"
        >查看订单</view
      >
      <view v-else class="bc-primary pay" hover-class="bc-press" @tap="pay">{{ o.busy ? '正在核对…' : querying ? '查询原单' : '确认支付' }}</view>
    </view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="pendingConfirm ? 'overflow:hidden' : ''" />
  <view
    v-if="order"
    class="care-page bc live-payment"
    :class="{ 'care-second': secondAppearance, 'care-third cashier-c': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="pageTitle" />
    </view>
    <view v-if="thirdAppearance" class="live-hero-wrap">
      <view class="live-hero-card" :class="'is-' + hero.tone">
        <view class="live-hero-label">{{ hero.label }}</view>
        <view class="live-hero-amount">{{ hero.amountText }}</view>
        <view v-if="hero.note" class="live-hero-note">{{ hero.note }}</view>
        <view v-if="countdown" class="live-hero-note live-countdown">剩余付款时间 {{ countdown }}</view>
        <view class="live-tear" />
      </view>
    </view>
    <view v-else class="live-hero" :class="'is-' + hero.tone">
      <view class="live-hero-label">{{ hero.label }}</view>
      <view class="live-hero-amount">{{ hero.amountText }}</view>
      <view v-if="hero.note" class="live-hero-note">{{ hero.note }}</view>
      <view v-if="countdown" class="live-hero-note live-countdown">剩余付款时间 {{ countdown }}</view>
    </view>

    <view
      v-if="notice"
      class="bc-alert bc-spaced"
      :class="{ 'notice-success': noticeTone === 'success', 'notice-warning': noticeTone === 'warning' }"
      :role="noticeTone === 'warning' ? 'alert' : 'status'"
    >{{ notice }}</view>

    <view v-if="payMode === 'pay' && !expired && !uncertain && !cashierPending" class="bc-card">
      <view class="bc-title">支付方式</view>
      <view class="bc-between live-method-row">
        <view class="live-method-mark" aria-hidden="true" />
        <text class="bc-grow">微信支付</text>
        <view class="live-method-check" aria-hidden="true" />
      </view>
    </view>

    <view class="bc-card">
      <view class="bc-title">订单信息</view>
      <view class="bc-row">
        <text class="field-label">服务项目</text>
        <text class="bc-val">{{ order.name }}</text>
      </view>
      <view class="bc-row">
        <text class="field-label">订单状态</text>
        <text class="bc-val">{{ order.status }}</text>
      </view>
      <view class="bc-row">
        <text class="field-label">支付状态</text>
        <text class="bc-val">{{ order.payment }}</text>
      </view>
      <view class="bc-row">
        <text class="field-label">原单应付</text>
        <text class="bc-val">{{ order.dueText }}</text>
      </view>
      <view class="bc-row">
        <text class="field-label">原单实付</text>
        <text class="bc-val">{{ order.paidText }}</text>
      </view>
      <view v-if="order.showRefundRow" class="bc-row">
        <text class="field-label">退款状态</text>
        <text class="bc-val">{{ order.refund }}{{ order.hasRefunded ? ' · 已退 ' + order.refundedText : '' }}</text>
      </view>
      <view v-if="order.time" class="bc-row">
        <text class="field-label">预约时间</text>
        <text class="bc-val">{{ order.time }}</text>
      </view>
      <view v-if="order.created" class="bc-row">
        <text class="field-label">下单时间</text>
        <text class="bc-val">{{ order.created }}</text>
      </view>
      <view class="bc-row">
        <text class="field-label">订单号</text>
        <text class="bc-val live-order-no" selectable>{{ order.no }}</text>
      </view>
    </view>

    <view v-if="canQuery || canOpenResult" class="live-sub-actions">
      <view
        v-if="canOpenResult"
        class="bc-line live-sub-btn"
        aria-role="button"
        @tap="openResult"
      >查看支付结果</view>
      <view
        v-if="canQuery"
        class="bc-line live-sub-btn"
        aria-role="button"
        @tap="openDetail"
      >返回订单详情</view>
    </view>

    <view class="bc-bar">
      <view v-if="cashierPending" class="bc-primary bc-grow bc-muted live-dock-btn">{{ busyLabel }}</view>
      <template v-else-if="canPay">
        <view class="bc-line live-dock-btn live-dock-side" aria-role="button" @tap="openDetail">订单详情</view>
        <view class="bc-primary live-dock-btn live-dock-main" aria-role="button" @tap="requestPay">确认支付</view>
      </template>
      <template v-else-if="canCover">
        <view class="bc-line live-dock-btn live-dock-side" aria-role="button" @tap="openDetail">订单详情</view>
        <view class="bc-primary live-dock-btn live-dock-main" aria-role="button" @tap="requestCover">确认使用权益</view>
      </template>
      <template v-else-if="canQuery">
        <view
          class="bc-line live-dock-btn live-dock-side"
          :class="{ 'bc-muted': !canRefresh }"
          aria-role="button"
          @tap="reload"
        >刷新状态</view>
        <view class="bc-primary live-dock-btn live-dock-main" aria-role="button" @tap="queryPayment">查询付款结果</view>
      </template>
      <template v-else>
        <view
          class="bc-line live-dock-btn live-dock-side"
          :class="{ 'bc-muted': !canRefresh }"
          aria-role="button"
          @tap="reload"
        >{{ busy ? busyLabel : '刷新状态' }}</view>
        <view
          class="bc-primary live-dock-btn live-dock-main"
          :class="{ 'bc-muted': !canOpenDetail }"
          aria-role="button"
          @tap="openDetail"
        >返回订单详情</view>
      </template>
    </view>

    <custom-panel
      v-if="pendingConfirm"
      sensitive
      :second="!!secondAppearance"
      :title="pendingConfirm.title"
      @close="cancelConfirm"
    >
      <view class="confirm-body">
        <view class="bc-note">{{ pendingConfirm.note }}</view>
        <view v-for="item in pendingConfirm.items" :key="item.label" class="bc-row confirm-row">
          <text class="field-label">{{ item.label }}</text>
          <text class="bc-val" :class="{ 'confirm-accent': item.accent, 'live-order-no': item.label === '订单号' }">{{ item.value }}</text>
        </view>
        <view class="confirm-actions">
          <view class="bc-line confirm-btn" aria-role="button" @tap="cancelConfirm">{{ pendingConfirm.cancelLabel }}</view>
          <view class="bc-primary confirm-btn" aria-role="button" @tap="confirmAction">{{ pendingConfirm.confirmLabel }}</view>
        </view>
      </view>
    </custom-panel>
  </view>
  <view
    v-else
    class="care-page bc live-payment care-empty-screen care-safe-end"
    :class="{ 'care-second': secondAppearance, 'care-third cashier-c': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="订单支付" />
    </view>
    <custom-page-status
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="reloading ? 'loading' : failed ? 'error' : 'page'"
      :title="statusText"
      :primary="failed ? '重新加载' : ''"
      @primary="reload"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
.sum {
  text-align: center;
  padding: 26px 0 10px;
  color: #526c5f;
  font-size: 12px;
}
.num {
  font-size: 38px;
  font-weight: 700;
  color: var(--care-price);
  margin-top: 6px;
}
.num text {
  font-size: 18px;
}
.way {
  font-size: 13px;
  padding: 12px;
}
.wx { width:30px; height:30px; }
.pay-time { font-size:13px; font-weight:500; color:#87501b; font-variant-numeric:tabular-nums; margin-top:5px; }
.radio {
  border: 2px solid var(--care-accent);
  background: var(--care-accent);
  box-shadow: inset 0 0 0 4px white;
  border-radius: 50%;
  width: 18px;
  height: 18px;
}
.pay {
  padding: 12px 26px;
}
.care-second .sum { background:var(--care-hero); color:white; padding:44rpx 34rpx 65rpx; font-size:27rpx; }
.care-second .sum + .bc-card { position:relative; margin-top:-32rpx; }
.care-second .num { font-size:80rpx; font-weight:650; color:white; line-height:1.35; }
.care-second .pay-time,.care-second .pay-time .bc-note { color:white; margin-top:12rpx; }
.care-second .way { padding:28rpx 0 6rpx; font-size:29rpx; }
.care-second .radio { border-color:var(--care-brand); background:var(--care-brand); }
.care-second .bc-bar .bc-primary { flex:1; }
.care-second .bc-small { min-width:35%; }
.care-second .bc-money { font-size:35rpx; }
.care-second .channel { min-height:44px; display:block; }
.care-second .bc-row text { min-width:0; max-width:70%; overflow-wrap:anywhere; text-align:right; }
/* #ifndef PEIZHEN_PREVIEW */
.live-countdown { font-variant-numeric:tabular-nums; font-weight:600; }
/* #endif */
</style>

<style scoped lang="scss" src="./payment-third.scss"></style>
<style scoped>
.aqua { background:linear-gradient(180deg,#d4f6f2,#f4f5f9 345rpx); padding:28rpx 24rpx 0; }
.receipt { padding:0 34rpx 30rpx; }
.balance { padding:46rpx 0 38rpx; text-align:center; }
.label { font-size:30rpx; font-weight:500; }
.amount { font-size:80rpx; line-height:1.3; margin:8rpx 0 20rpx; }
.amount text { font-size:42rpx; margin-right:6rpx; }
.remaining { display:inline-flex; align-items:center; gap:12rpx; background:#eaf9f7; color:#126e6e; padding:9rpx 22rpx; border-radius:40rpx; font-size:max(13px,26rpx); }
.remaining text { font-variant-numeric:tabular-nums; font-weight:600; }
.clock { width:26rpx; height:26rpx; border:3rpx solid; border-radius:50%; position:relative; }
.clock::after { content:''; position:absolute; top:14%; left:43%; width:28%; height:32%; border:solid currentColor; border-width:0 0 2rpx 2rpx; transform:skewY(22deg); }
.reserved,.hint { margin-top:18rpx; }
.hint { font-size:27rpx; color:#a74717; }
.subject,.method-c { display:flex; align-items:center; gap:22rpx; }
.subject { margin:30rpx 0 14rpx; }
.subject image { width:104rpx; height:104rpx; flex:none; border-radius:20rpx; }
.caption { min-width:0; }
.name { font-size:33rpx; font-weight:600; margin-bottom:8rpx; }
.method-c { margin:22rpx 24rpx 0; padding:30rpx 34rpx; background:white; border-radius:28rpx; font-size:30rpx; }
.method-c image { width:48rpx; height:48rpx; }
.check { width:36rpx; height:36rpx; background:#269f99; border-radius:50%; margin-left:auto; }
.check::after { content:''; display:block; width:15rpx; height:8rpx; border:solid white; border-width:0 0 3rpx 3rpx; transform:rotate(-45deg); margin:9rpx auto; }
.dock { position:fixed; bottom:0; left:0; right:0; background:white; border-radius:32rpx 32rpx 0 0; padding:16rpx 42rpx calc(16rpx + env(safe-area-inset-bottom)); }
.dock .primary { width:100%; padding:0 32rpx; }
</style>
<style scoped lang="scss">
/* #ifndef PEIZHEN_PREVIEW */
@import "./live-payment.scss";
/* #endif */
</style>
