<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { currentOrder, returnToMember } from '@/store/booking.js'
import { user, fallback,go } from '@/store/local.js'
import { settled, queryOriginal, queryChannels } from '@/utils/settlement.js'
import { money } from '@/utils/format.js'
const { order: o, open } = currentOrder(true)
const queryChoice = ref(0)
const expired = ref(false)
let timer
function stop() { clearTimeout(timer) }
onShow(() => {
  stop()
  const remaining = (o.value?.deadline || 0) - Date.now()
  expired.value = remaining <= 0
  if (remaining > 0) timer = setTimeout(() => { expired.value = true }, remaining)
})
onHide(stop)
onUnload(stop)
const querying = computed(() => {
  const x = o.value
  return x?.status === '待付款' && (!thirdAppearance.value || x.amount > 0) && (x.payment === '核实中' || expired.value)
})
const canRetry = computed(() => {
  const x = o.value
  return x?.status === '待付款' && x.payment === '未付' && x.amount > 0 && !x.review && !expired.value
})
const outcome = computed(() => {
  const x = o.value
  if (!x) return {}
  if (x.payment === '已关闭') return { tone: 'closed', heading: '交易已关闭', note: '本单未付款，相关占用已释放' }
  if (settled(x)) {
    const covered = x.payment === '权益结清'
    let note
    if (x.kind) note = x.card ? '新卡已发放，可在卡片详情中查看' : '新等级已生效，可在会员中心查看'
    else if (x.status === '已取消') note = '预约已取消，请在原订单查看处理进度'
    else if (x.status !== '待确认') note = x.status
    else if (x.review) note = x.review
    else if (x.assigned) note = '服务人员已接单，请查看待补资料'
    else if (!x.start) note = '请在订单中补充服务时间'
    else if (x.invitation) note = '已邀请' + x.invitation.name + '，等待接单'
    else note = '等待平台安排服务人员'
    return { tone: 'success', heading: covered ? '权益已确认' : '支付成功', note }
  }
  if (x.status !== '待付款') return { tone: 'waiting', heading: x.status, note: '请在原订单查看进度' }
  if (x.payment === '核实中') return { tone: 'waiting', heading: '款项核实中', note: x.review || '请查询原单，勿重复支付' }
  if (!x.amount) return { tone: 'waiting', heading: '待确认权益', note: '请返回原订单核对，无需现金支付' }
  if (expired.value) return { tone: 'waiting', heading: '付款时间已到', note: '请查询原单确认交易结果' }
  if (x.review) return { tone: 'waiting', heading: '暂不能付款', note: x.review }
  return {
    tone: x.result === '支付失败' ? 'failed' : 'waiting',
    heading: x.result || '尚未付款',
    note: (x.kind ? '订单' : '预约') + '仍保留，请在付款期限内完成支付',
  }
})
function retry() {
  if (!o.value || o.value.busy || !canRetry.value) return
  if (Date.now() >= o.value.deadline) {
    expired.value = true
    return
  }
  open('booking/pay', true)
}
const title = computed(
  () =>
    ({ 已付款: '支付成功', 权益结清: '权益已确认', 核实中: '支付结果核实中', 已关闭: '交易已关闭' })[
      o.value.payment
    ] ||
    (querying.value && '付款时间已到') || o.value.result ||
    '尚未付款'
)
const hint = computed(() =>
  o.value.kind&&settled(o.value)?(o.value.card?'新卡已发放，预约时再选择服务对象':'新等级已生效，可在会员中心查看') :settled(o.value)
    ? o.value.payment === '权益结清'
      ? '已占用本次权益，验证开始后核销'
      : o.value.hold
        ? '已通知指定人员，请等待接单'
        : '客服将核实安排，请留意订单进度'
    : querying.value
      ? '查询原交易，不会重复扣款'
      : o.value.payment === '已关闭'
        ? '未支付，相关占用已释放'
        : '订单仍未支付，可在截止前继续支付'
)
function detail(){
 const x=o.value
 if(!x || (thirdAppearance.value && x.busy))return
 if(!x.kind)return open('orders/detail',true)
 if(!settled(x))return go('benefits/purchase',{no:x.no},true)
 if((secondAppearance.value || thirdAppearance.value) && x.kind==='fee')return returnToMember()
 return x.card?go('benefits/cards',{card:x.card},true):go('benefits/index',{},true)
}
function home() {
  uni.switchTab({ url: fallback })
}
function query() {
  if (!o.value || o.value.busy || !querying.value) return
  queryOriginal(user.value, o.value, queryChoice.value)
  queryChoice.value = 0
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useLiveResult } from './live-payment.js'
const {
  order,
  outcome,
  querying,
  reloading,
  busy,
  notice,
  noticeTone,
  canQuery,
  canRefresh,
  canOpenDetail,
  statusText,
  failed,
  queryPayment,
  reload,
  openDetail,
} = useLiveResult()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="thirdAppearance" class="care-page cashier-c result-c">
    <view class="care-header"><custom-page-header back title="支付结果" /></view>
    <template v-if="o">
      <view class="status" role="status">
        <view class="scene" aria-hidden="true">
          <image src="/static/care/c-clinic.svg" mode="aspectFit" />
          <view class="seal" :class="outcome.tone"><view /></view>
        </view>
        <view class="heading">{{ outcome.heading }}</view>
        <view class="message">{{ outcome.note }}</view>
      </view>
      <view class="receipt">
        <view class="summary">
          <view class="name">{{ o.name }}</view>
          <view v-if="o.amount > 0 && o.status !== '待客服协调'" class="figure">
            <text>{{ settled(o) ? '实付' : canRetry ? '待付' : '原单' }}</text>
            <text class="amount">¥{{ money(o.amount) }}</text>
          </view>
          <text v-else-if="o.amount === 0 && o.payment === '权益结清'" class="benefit">无需支付</text>
        </view>
        <view class="tear" />
        <view v-if="o.quote?.pass" class="row">本次用卡<text>{{ o.quote.label }}</text></view>
        <view v-if="o.quote?.pass && o.occupied && !o.used && o.payment === '权益结清'" class="muted pass">已占用 1 次，服务开始后核销</view>
        <view class="row">订单号<text selectable>{{ o.no }}</text></view>
        <view v-if="o.paymentNo" class="row">支付单号<text selectable>{{ o.paymentNo }}</text></view>
      </view>
      <view class="result-actions">
        <button v-if="querying" class="primary query" :disabled="o.busy" @tap="query">{{ o.busy ? '正在查询…' : '查询原单' }}</button>
        <button v-else-if="canRetry" class="primary retry" :disabled="o.busy" @tap="retry">继续支付</button>
        <button class="detail" :class="{ primary: !querying && !canRetry }" :disabled="o.busy" @tap="detail">
          {{ o.kind && settled(o) ? o.card ? '查看新卡' : '会员中心' : '查看订单' }}
        </button>
        <button v-if="!querying && !canRetry" class="home" @tap="home">返回首页</button>
      </view>
      <picker v-if="querying && o.paymentNo" class="query-channel" :disabled="o.busy" :range="queryChannels" :value="queryChoice" @change="queryChoice = +$event.detail.value">
        <view class="preview">开发预览 · {{ queryChannels[queryChoice] }} ›</view>
      </picker>
    </template>
    <view v-else class="missing">当前无法查看这笔订单<button class="primary home" @tap="home">返回首页</button></view>
  </view>
  <view v-else-if="o" class="care-page bc" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back title="支付结果" /></view>
    <view v-if="secondAppearance" class="band" />
    <view class="wrap">
      <view class="mark">{{ settled(o) ? '✓' : o.payment === '核实中' ? '…' : '!' }}</view>
      <view class="title">{{ title }}</view
      ><view class="bc-note"
        >{{ !secondAppearance && !o.kind && settled(o) ? o.name : '' }}<view>{{ hint }}</view></view
      >
      <view class="amt">¥{{ money(o.amount) }}</view
      ><view class="bc-note">订单号 {{ o.no }}</view>
      <view v-if="secondAppearance && !o.kind" class="service">{{ o.name }} · {{ o.status }}</view>
      <picker v-if="querying && o.paymentNo" class="query-channel" :range="queryChannels" :value="queryChoice" @change="queryChoice = +$event.detail.value">
        <view class="bc-note">开发预览 · {{ queryChannels[queryChoice] }} ›</view>
      </picker>
      <view class="bc-between actions">
        <view class="bc-line bc-grow detail" @tap="detail">{{o.kind&&settled(o)?o.card?'查看新卡':'会员中心':'查看订单'}}</view>
        <view v-if="querying" class="bc-primary bc-grow query" @tap="query">{{ o.busy ? '核实中…' : '查原单' }}</view>
        <view v-else-if="o.status === '待付款'" class="bc-primary bc-grow retry" @tap="open('booking/pay', true)"
          >继续支付</view
        >
        <view v-else class="bc-primary bc-grow home" @tap="home">返回首页</view>
      </view>
    </view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view
    v-if="order"
    class="care-page bc live-payment live-result"
    :class="{ 'care-second': secondAppearance, 'care-third cashier-c': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="支付结果" />
    </view>
    <view v-if="thirdAppearance" class="live-hero-wrap">
      <view class="live-hero-card" :class="'is-' + outcome.tone" role="status">
        <view class="live-seal" :class="'is-' + outcome.tone" aria-hidden="true">
          <view class="live-seal-mark" />
        </view>
        <view class="live-result-heading">{{ outcome.heading }}</view>
        <view class="live-hero-note">{{ outcome.note }}</view>
        <view class="live-tear" />
      </view>
    </view>
    <view v-else class="live-hero" :class="'is-' + outcome.tone" role="status">
      <view class="live-seal" :class="'is-' + outcome.tone" aria-hidden="true">
        <view class="live-seal-mark" />
      </view>
      <view class="live-result-heading">{{ outcome.heading }}</view>
      <view class="live-hero-note">{{ outcome.note }}</view>
    </view>

    <view
      v-if="notice"
      class="bc-alert bc-spaced"
      :class="{ 'notice-success': noticeTone === 'success', 'notice-warning': noticeTone === 'warning' }"
      :role="noticeTone === 'warning' ? 'alert' : 'status'"
    >{{ notice }}</view>

    <view class="bc-card">
      <view class="bc-title">订单与费用</view>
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
      <view v-if="order.completed" class="bc-row">
        <text class="field-label">完成时间</text>
        <text class="bc-val">{{ order.completed }}</text>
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

    <view class="live-result-actions">
      <view
        v-if="canQuery"
        class="bc-primary live-result-btn"
        aria-role="button"
        @tap="queryPayment"
      >{{ querying ? '正在查询…' : '查询付款结果' }}</view>
      <view
        class="bc-line live-result-btn"
        :class="{ 'bc-muted': !canRefresh }"
        aria-role="button"
        @tap="reload"
      >{{ reloading ? '正在刷新…' : '刷新订单状态' }}</view>
      <view
        class="live-result-btn"
        :class="[canQuery ? 'bc-line' : 'bc-primary', { 'bc-muted': !canOpenDetail }]"
        aria-role="button"
        @tap="openDetail"
      >返回订单详情</view>
    </view>
  </view>
  <view
    v-else
    class="care-page bc live-payment live-result care-empty-screen care-safe-end"
    :class="{ 'care-second': secondAppearance, 'care-third cashier-c': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="支付结果" />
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
.wrap {
  text-align: center;
  padding: 50px 20px 20px;
}
.mark {
  width: 70px;
  line-height: 70px;
  border-radius: 50%;
  background: var(--care-action);
  font-size: 38px;
  color: white;
  margin: 0 auto;
}
.title {
  font-size: 18px;
  font-weight: 700;
  color: var(--care-brand);
  margin-top: 18px;
}
.amt {
  font-size: 26px;
  font-weight: 700;
  color: #d96b3b;
  margin-top: 14px;
}
.actions {
  margin-top: 40px;
}
.query-channel { display:block; padding-top:22px; min-height:44px; }
.care-second .band { height:185rpx; background:var(--care-hero); }
.care-second .wrap { position:relative; margin:-112rpx 22rpx 0; border-radius:18rpx; padding:52rpx 34rpx 44rpx; background:white; }
.care-second .mark { width:116rpx; line-height:116rpx; font-size:66rpx; }
.care-second .title { color:var(--care-text); font-size:36rpx; margin:28rpx 0 16rpx; }
.care-second .amt { color:var(--care-price); font-size:55rpx; font-variant-numeric:tabular-nums; }
.service { margin-top:35rpx; padding:24rpx 16rpx; background:var(--care-tint); font-size:27rpx; overflow-wrap:anywhere; }
.care-second .actions { gap:20rpx; margin-top:52rpx; }
.care-second .actions .bc-grow { flex:1; min-height:44px; box-sizing:border-box; }
</style>

<style scoped lang="scss" src="./payment-third.scss"></style>
<style scoped>
.result-c { padding-bottom:calc(26rpx + env(safe-area-inset-bottom)); }
.status { text-align:center; padding:clamp(42rpx,7vh,128rpx) 48rpx 44rpx; }
.scene { position:relative; width:280rpx; height:218rpx; margin:0 auto 28rpx; }
.scene image { width:100%; height:100%; }
.seal { width:90rpx; height:90rpx; position:absolute; right:17rpx; bottom:0; border:7rpx solid #f4f5f9; border-radius:50%; display:flex; justify-content:center; align-items:center; color:#fff; }
.success { background:linear-gradient(130deg,#49c5ad,#29a8b4); }
.success view { width:36rpx; height:20rpx; margin-bottom:8rpx; border:solid; border-width:0 0 6rpx 6rpx; transform:rotate(-45deg); }
.waiting { background:#ee8137; }
.waiting view { border:4rpx solid; width:46rpx; height:46rpx; border-radius:50%; position:relative; }
.waiting view::before { content:''; position:absolute; top:15%; left:43%; width:26%; height:34%; border:solid; border-width:0 0 4rpx 4rpx; transform:skewY(22deg); }
.closed { background:#82929f; }
.closed view { background:currentColor; width:34rpx; height:5rpx; border-radius:6rpx; }
.failed { background:#dc6936; }
.failed view { width:6rpx; height:26rpx; border-radius:6rpx; margin-bottom:10rpx; position:relative; background:currentColor; }
.failed view::after { content:''; position:absolute; top:32rpx; left:0; width:6rpx; height:6rpx; background:currentColor; border-radius:50%; }
.heading { font-size:max(21px,44rpx); font-weight:600; }
.message { font-size:max(14px,28rpx); color:var(--care-muted); margin-top:10rpx; }
.receipt { margin:0 36rpx; padding:28rpx 34rpx 22rpx; }
.summary { display:flex; align-items:center; justify-content:space-between; gap:22rpx; flex-wrap:wrap; padding-bottom:24rpx; }
.name { flex:1 1 48%; min-width:0; font-size:max(15px,31rpx); font-weight:600; }
.figure { display:flex; gap:10rpx; align-items:baseline; color:var(--care-muted); font-size:25rpx; }
.amount { font-size:38rpx; }
.benefit { color:#116f71; }
.tear { margin-bottom:14rpx; }
.pass { text-align:right; margin-bottom:12rpx; }
.result-actions { margin:50rpx auto 0; width:340rpx; min-width:158px; }
.result-actions button { margin:8rpx auto; width:100%; }
.result-c .query-channel { padding:0; }
</style>
<style scoped lang="scss">
/* #ifndef PEIZHEN_PREVIEW */
@import "./live-payment.scss";
/* #endif */
</style>
