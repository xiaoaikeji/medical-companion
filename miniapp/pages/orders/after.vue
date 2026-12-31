<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import { demoMode } from '@/store/session.js'
import { currentOrder } from '@/store/booking.js'
import { user as a, toast, consume } from '@/store/local.js'
import {
  available,
  payments,
  held,
  cardFor,
  estimate,
  applyRefund,
  refundEvent,
  planRefund,
  cents,
} from '@/utils/refunds.js'
import { left, groupFor } from '@/utils/benefits.js'
import { orderMoney as money } from '@/utils/orders.js'
import { localTime } from '@/utils/format.js'
const { order: o } = currentOrder(true)
const order = o
const third = computed(() => thirdAppearance.value && !o.value?.kind)
const index = ref(0),
  mode = ref('整卡退出'),
  count = ref(1),
  sum = ref(''),
  reason = ref(''),
  focus = ref(false),
  panel = ref(false),
  error = ref('')
const bills = computed(() => (o.value ? payments(o.value) : []))
const x = computed(() => bills.value[index.value])
const netCap = computed(() => x.value ? available(x.value) : 0)
const card = computed(() => (o.value?.kind === 'card' ? cardFor(a.value, o.value) : null))
const history = computed(() => [...(x.value?.refunds || [])].reverse())
const processing = computed(() => history.value.some(r => !r.closed))
const g = computed(() => groupFor(card.value, mode.value))
const pass = computed(() => !index.value && o.value?.quote?.pass)
const shares = computed(() => (g.value ? [{ key: g.value.key, n: count.value }] : []))
const suggested = computed(() =>
  g.value
    ? estimate(x.value, card.value, shares.value)
    : mode.value === '整卡退出' || o.value.kind === 'fee' || x.value.status === '未履行待核退'
      ? netCap.value
      : null,
)
const amount = computed(() => (sum.value ? cents(sum.value) : undefined))
const transferable = computed(() => !card.value || card.value.owner === a.value.id)
const can = computed(
  () => !!x.value && !!o.value && ['已付款','权益结清'].includes(o.value.payment) &&
    (o.value.kind || o.value.started || o.value.status === '已取消') &&
    (netCap.value > 0 ||
    (!x.value.amount &&
      !x.value.restored &&
      !x.value.refunds?.some((r) => !r.closed) &&
      (pass.value ? o.value.used && !o.value.returned : o.value.kind === 'fee' || x.value.quote?.coupon || x.value.quote?.points))),
)
const title = computed(() =>
  pass.value
    ? '申请退次'
    : o.value.kind === 'fee'
      ? '会员售后'
      : card.value
        ? '购卡售后'
        : index.value
          ? '加时售后'
          : '服务售后',
)
const plan = computed(() =>
  planRefund(a.value, x.value, Math.min(netCap.value, amount.value ?? suggested.value ?? 0)),
)
function billLabel(i) {
  if (!i) return '原服务'
  const bill = bills.value[i]
  // 未付关闭等分段不在可退列表内，编号仍与原单明细一致。
  const number = o.value.segments.indexOf(bill) + 1
  return '加时 ' + number + (bill.minutes ? ' · ' + bill.minutes + ' 分钟' : '')
}
// 原单变动或加时分段失效时，不能把打开的申请带到另一笔。
watch([o, x, () => o.value?.version, () => o.value?.payment], () => {
  if (!third.value) return
  panel.value = false
  if (!x.value) index.value = 0
}, { flush: 'sync' })
// 首次申请会先建立退款列表再写入明细，等本次同步写入完成后再读额度。
watch(netCap, () => {
  if (third.value) panel.value = false
})
const applyLabel = computed(() => {
  if (!can.value) return processing.value ? '申请处理中' : '暂无可退份额'
  if (!third.value || pass.value) return title.value
  return x.value.amount ? '申请退款' : '申请退还权益'
})
const events = ['核准', '未明', '成功', '本地写入失败', '补记', '核实失败', '驳回', '客服核定金额']
function event(r, i) {
  if (!x.value || !demoMode) return
  if (events[i] === '客服核定金额') {
    const bill = x.value
    if (r.status !== '待审核') return toast('原笔已核实')
    return uni.showModal({
      title: '开发预览 · 客服定额',
      editable: true,
      placeholderText: '核定金额（元）',
      success: (res) => {
        if (!res.confirm || !o.value || x.value !== bill) return
        const err = refundEvent(a.value, o.value, bill, r.no, '核准', {
          amount: cents(res.content),
          reason: '本地客服已核实原单与协商金额',
        })
        if (err) toast(err)
      },
    })
  }
  const err = refundEvent(a.value, o.value, x.value, r.no, events[i])
  if (err) toast(err)
}
let key, openingCap
function choose(value) {
  mode.value = value
  count.value = 1
  sum.value = ''
  error.value = ''
}
function start() {
  if (third.value && (!can.value || panel.value || o.value.legacy)) return
  if (third.value) openingCap = netCap.value
  key = 'request-' + Date.now()
  choose(card.value && !card.value.void ? '整卡退出' : o.value.kind === 'fee' ? '退会' : '仅退金额')
  if (!transferable.value) choose('仅退金额')
  reason.value = ''
  panel.value = true
}
function send() {
  focus.value = false
  if (!can.value || !panel.value || !o.value) return
  if (third.value && openingCap !== available(x.value)) {
    panel.value = false
    return toast('可申请额度已变化，请重新核对')
  }
  if (!reason.value.trim()) {
    focus.value = true
    error.value = '请填写申请原因'
    return
  }
  if (g.value && !sum.value) {
    error.value = '分组退请先确认金额，避免误退整卡'
    return
  }
  if (consume('提交失败')) {
    error.value = '网络异常，已保留申请内容'
    return
  }
  const res = applyRefund(a.value, o.value, x.value, {
    key,
    amount: amount.value,
    reason: reason.value,
    exit: mode.value === '整卡退出',
    keep: mode.value === '只退差额',
    shares: shares.value,
  })
  if (res.error) {
    error.value = res.error
    return
  }
  panel.value = false
  toast('已提交，进度以原笔记录为准')
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useAfterSales } from './live-after.js'

const {
  tabs,
  order,
  tab,
  originalRefunds,
  cancellation,
  benefitRequests,
  passReturns,
  supplements,
  sectionLoading,
  sectionError,
  hasMoreSupplements,
  supplementsLoadingMore,
  supplementsMoreError,
  selectedSegment,
  segmentRefunds,
  segmentLoaded,
  segmentLoading,
  segmentError,
  message: statusText,
  failed,
  reload,
  selectTab,
  retrySection,
  loadMoreSupplements,
  selectSegment,
  retrySegmentRefunds,
} = useAfterSales()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <view class="care-page bc care-equity" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance, 'case-third': thirdAppearance, 'care-empty-screen': !order, 'care-safe-end': !order }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="售后与退款" /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <template v-if="x && !o.legacy && ['已付款','权益结清'].includes(o.payment) && (o.kind || o.started || o.status === '已取消')">
      <view v-if="thirdAppearance" class="current">
        <view class="lead">{{ o.name }}<text>{{ o.status }}</text></view>
        <view v-if="o.kind">{{ x.no }} · 退款退回原支付渠道</view>
        <view v-else>订单号 {{ o.no }}</view>
      </view>
      <view v-else class="bc-hero"
        ><view class="bc-between"
          ><text class="bc-head">{{ o.name }}</text
          ><text class="gold">{{ o.status }}</text></view
        >
        <view class="bc-sub">{{ x.no }} · {{ pass ? '按原核销记录办理' : '退款退回原支付渠道' }}</view>
        <view v-if="x.amount" class="ledger"
          ><view v-for="(v, i) in [x.refunded || 0, held(x), netCap]" :key="i"
            ><view>¥{{ money(v) }}</view
            ><text>{{ ['已退', '在途', '可申请'][i] }}</text></view
          ></view
        >
      </view>
      <view v-if="!third && bills.length > 1" class="bc-card bc-options"
        ><view
          v-for="(b, i) in bills"
          :key="b.no"
          class="bc-chip bill"
          :class="{ 'bc-on': i === index }"
          @tap="index = i"
          >{{ i ? '加时 ' + i : '基础服务' }} · ¥{{ money(b.amount) }}</view
        ></view
      >
      <view class="bc-card" :class="{ purchase: thirdAppearance && o.kind }">
        <template v-if="thirdAppearance">
          <view v-if="o.kind" class="bc-title">{{ title }}</view>
          <view v-if="third && bills.length > 1" class="bc-options bills">
            <view v-for="(b, i) in bills" :key="b.no" class="bc-chip bill" :class="{ 'bc-on': i === index }"
              aria-role="button" :aria-pressed="i === index" @tap="index = i">{{ billLabel(i) }}</view>
          </view>
          <view v-if="third && index" class="meta">补款单 {{ x.no }} · {{ x.status }}</view>
          <template v-if="x.amount || o.kind">
            <view class="bc-between cash"><text>原实付</text><text class="bc-money">¥{{ money(x.amount) }}</text></view>
            <view v-if="x.amount" class="balances">
              <view v-for="(v, i) in [x.refunded || 0, held(x), netCap]" :key="i">
                <view class="meta">{{ ['已退', '在途', '可申请'][i] }}</view>¥{{ money(v) }}
              </view>
            </view>
          </template>
          <view v-else class="bc-title">{{ pass ? '次卡核销' : '权益抵扣' }}</view>
        </template>
        <view v-else class="bc-title">{{ title }}</view>
        <view v-if="pass" class="bc-note">{{
          o.returned
            ? '已退回原卡 1 次'
            : o.used
              ? '核实后退回原卡本组 1 次，不退购卡款。'
              : '未开始，本次预约已释放占用。'
        }}</view>
        <view v-else-if="!thirdAppearance" class="bc-row"
          >原实付<text class="bc-money">¥{{ money(x.amount) }}</text></view
        >
        <view v-if="o.kind === 'fee'" class="bc-note"
          >升级抵扣 ¥{{ money(o.quote.off) }} ·
          {{ o.quote.from || '无前序付费单' }}。退会将复核原资格，只退差额须保留净实付。</view
        >
        <view v-if="card && !transferable" class="bc-alert"
          >已被领取，需客服核实双方权益，款项仅按原单处理。</view
        >
        <template v-else-if="card"
          ><view v-for="item in card.groups" :key="item.key" class="bc-row"
            >{{ item.name
            }}<text
              >可用 {{ left(item) }} · 占 {{ item.held }} · 用 {{ item.used }} · 锁 {{ item.locked }}</text
            ></view
          ></template
        >
        <view v-if="card?.gift" class="bc-alert">请先在持卡详情撤回赠送</view>
        <view v-if="o.kind === 'card' && a.qualificationReview" class="bc-note">{{
          a.qualificationReview
        }}</view>
        <view v-if="third && x.quote?.coupon && !x.quote.points" class="bc-note">已用券，退清后核对可返份额。</view>
        <view v-else-if="x.quote?.points || x.quote?.coupon" class="bc-note"
          >原抵扣 {{ x.quote.points }} 分{{ x.quote.coupon ? ' · 已用券' : '' }}，退清后核对可返份额。</view
        >
      </view>
      <view class="bc-card"
        ><view class="bc-title">处理进度</view
        ><view v-if="third && !history.length" class="bc-note">暂无申请记录</view>
        <view v-else-if="!x.refunds?.length" class="bc-note">{{ pass && !o.used ? '本单未核销，无需申请退次。' : '暂无申请。提交后可在这里逐笔核对。' }}</view>
        <view v-for="r in history" :key="r.no" class="bc-case">
          <view v-if="third" class="bc-between case-head">
            <text class="meta">申请单 {{ r.no }}</text><text class="bc-link status">{{ r.conflict || r.status }}</text>
          </view>
          <view v-else class="bc-between" :class="{ 'case-head': thirdAppearance }"
            ><text :class="{ meta: thirdAppearance }">{{ r.no }} · {{ r.kind === 'card' ? '购卡' : r.kind === 'fee' ? '会费' : r.kind }}</text
            ><text class="bc-link status">{{ r.conflict || r.status }}</text></view
          >
          <template v-if="thirdAppearance">
            <view class="case-body">{{ r.reason }}</view>
            <view class="meta">{{ localTime(r.at) }} 提交</view>
            <view v-if="x.amount" class="bc-note">
              {{ r.requested == null ? '申请客服核定' : '申请 ¥' + money(r.requested) }}
              <text v-if="o.kind || r.approved || r.closed || r.amount !== r.requested"> · {{ r.approved ? '核准' : r.closed ? '已释放' : '预留' }} ¥{{ money(r.amount) }}</text>
            </view>
          </template>
          <view v-else class="bc-note">{{ localTime(r.at) }} · {{ r.reason }}</view>
          <view v-if="!thirdAppearance && x.amount" class="bc-note"
            >申请 {{ r.requested == null ? '客服核定' : '¥' + money(r.requested) }} ·
            {{ r.approved ? '核准' : r.closed ? '已释放' : '预留' }} ¥{{ money(r.amount) }}</view
          >
          <view v-if="r.shares.length && transferable" class="bc-note"
            >{{ r.exit ? '整卡退出' : '分组退'
            }}{{ r.reference != null ? ' · 参考 ¥' + money(r.reference) : ' · 缺参考价值，待核实' }}</view
          >
          <view v-if="!r.closed && x.amount && (!third || r.status !== '待审核')" :class="secondAppearance ? 'case-note' : 'bc-note'">{{
            r.status === '待补记' ? '渠道已退，待补记权益。请勿重复申请。' :
            r.status === '结果未知' ? '正在核实原退款，请勿重复申请。' :
            r.approved ? '已核准，等待原渠道退款结果。' : '申请已登记，等待审核。'
          }}</view>
          <view class="bc-note" v-if="r.plan && !r.conflict && (r.receipt || r.status === '权益已退')"
            >{{ r.auto ? '自动审核' : '客服核准' }} ·
            {{ r.receipt ? '退款凭证 ' + r.receipt : '权益已处理' }}
            <text v-if="r.closed && r.plan.credit"> · 返 {{ r.plan.credit - (r.expired || 0) }} 分</text
            ><text v-if="r.closed && r.plan.recover"> · 扣回 {{ r.plan.recover }} 赠分</text> {{ r.closed ? r.plan.voucher : '' }}</view
          >
          <view v-if="r.status === '已驳回' || r.status === '已失败'" class="bc-note">本次未退款，可联系客服核实。</view>
          <picker
            v-if="demoMode && !r.closed"
            class="simulate"
            :range="events"
            @change="event(r, $event.detail.value)"
            ><view class="dev">开发预览 · 客服与渠道事件 ›</view></picker
          >
        </view></view
      >
      <view class="bc-bar"
        ><view style="width: 108px; flex: none"
          ><custom-consultation><view class="bc-line">联系客服</view></custom-consultation></view
        ><view class="bc-primary bc-grow apply" :class="{ 'bc-muted': !can }" @tap="can && start()">{{
          applyLabel
        }}</view></view
      >
      <custom-panel :second="secondAppearance" class="case-panel" v-if="panel" :title="title" @close="panel = false">
        <view v-if="third" class="application">
          <view>{{ billLabel(index) }} · {{ x.no }}</view>
          <view class="bc-note">{{ pass ? '核准后退回原卡 1 次' : x.amount ? '最多申请 ¥' + money(netCap) + '，退款原路退回' : '请客服核对可退权益' }}</view>
        </view>
        <view v-else-if="thirdAppearance" class="application">
          <view>{{ o.name }} · {{ x.no }}</view>
          <view class="bc-note">本次上限 ¥{{ money(netCap) }} · 其他在途已扣除</view>
        </view>
        <view v-else class="bc-note">{{
          pass ? '核准后退 1 次' : '本次上限 ¥' + money(netCap) + ' · 其他在途已扣除'
        }}</view>
        <view v-if="card && !card.void && transferable" class="bc-options"
          ><view
            v-for="item in card.groups"
            :key="item.key"
            class="bc-chip group"
            :class="{ 'bc-on': mode === item.key }"
            @tap="left(item) && choose(item.key)"
            >{{ item.name }}</view
          ></view
        >
        <view v-if="(card && transferable && !card.void) || o.kind === 'fee'" class="bc-options"
          ><view
            v-for="s in card ? ['整卡退出', '仅退金额'] : ['退会', '只退差额']"
            :key="s"
            class="bc-chip"
            :class="{ 'bc-on': mode === s }"
            @tap="choose(s)"
            >{{ s }}</view
          ></view
        >
        <view v-if="g" class="bc-row"
          >本组退次<view class="bc-options"
            ><view class="bc-chip" @tap="count = Math.max(1, count - 1)">−</view
            ><view class="bc-chip">{{ count }}</view
            ><view class="bc-chip more" @tap="count = Math.min(left(g), count + 1)">＋</view></view
          ></view
        >
        <view v-if="x.amount" class="bc-row"
          >申请金额（元）<input
            v-model="sum"
            type="digit"
            class="amount"
            :cursor-spacing="100"
            :placeholder="suggested == null ? '留空交客服核定' : '参考 ' + money(suggested)"
        /></view>
        <view class="bc-note" v-if="g"
          >按购卡时各组参考价值累计分摊 ·
          {{ suggested == null ? '缺少依据，待核实' : '参考 ¥' + money(suggested) }}</view
        >
        <view v-if="card" class="bc-note"
          >整卡退出或退清实付将作废全部剩余次数。分组退请填写申请金额，申请金额与份额分别核定。</view
        >
        <view v-if="o.kind === 'fee'" class="bc-note">退会将结束本笔资格，退清前客服将核对后续升级单。</view>
        <textarea
          v-model="reason"
          class="case-text reason"
          :focus="focus"
          :cursor-spacing="90"
          placeholder="请说明申请原因，勿填写病历和联系方式"
        />
        <view v-if="amount || suggested" class="bc-note"
          >预计{{ plan.recover ? '扣回 ' + plan.recover + ' 赠分，' : '' }}积分余额
          {{ a.points + plan.credit - plan.recover }} {{ plan.voucher }}，以核准及到账结果为准。</view
        >
        <view v-if="error" class="bc-alert">{{ error }}</view
        ><view class="bc-primary send" @tap="send">提交申请</view></custom-panel
      > </template
    ><view v-else class="bc-card">未找到本人原交易</view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <template v-if="order">
      <view v-if="thirdAppearance" class="current">
        <view class="lead">{{ order.name }}<text>{{ order.status }}</text></view>
        <view>订单号 {{ order.no }}</view>
      </view>
      <view v-else class="bc-hero">
        <view class="bc-between">
          <text class="bc-head">{{ order.name }}</text>
          <text class="gold">{{ order.status }}</text>
        </view>
        <view class="bc-sub">订单号 {{ order.no }}</view>
      </view>
      <view class="bc-card">
        <view class="bc-title">原单概况</view>
        <view class="bc-row">原单应付<text>{{ order.due }}</text></view>
        <view class="bc-row">原单实付<text>{{ order.paid }}</text></view>
        <view class="bc-row">原单已退<text>{{ order.refunded }}</text></view>
        <view class="bc-row">退款状态<text class="bc-link status">{{ order.refundStatus }}</text></view>
      </view>
      <view class="bc-card">
        <view class="bc-options live-tabs">
          <view
            v-for="item in tabs"
            :key="item.key"
            class="bc-chip bill live-tab"
            :class="{ 'bc-on': tab === item.key }"
            aria-role="button"
            :aria-pressed="tab === item.key"
            @tap="selectTab(item.key)"
          >{{ item.label }}</view>
        </view>
      </view>
      <view v-if="tab === 'original' && cancellation" class="bc-card">
        <view class="bc-title">取消退款进度</view>
        <view v-if="cancellation.note" class="bc-note">{{ cancellation.note }}</view>
        <view v-else class="bc-case">
          <view class="bc-between" :class="{ 'case-head': thirdAppearance }">
            <text :class="{ meta: thirdAppearance }">退款单 {{ cancellation.refundNo }}</text>
            <text class="bc-link status">{{ cancellation.statusLabel }}</text>
          </view>
          <view class="bc-note">申请金额 {{ cancellation.requestedLabel }}</view>
          <view class="bc-note">{{ cancellation.resultLabel }}</view>
        </view>
      </view>
      <view v-if="tab === 'original'" class="bc-card">
        <view class="bc-title">原单退款记录</view>
        <view class="bc-note">申请金额与实际退款可能不同，请以退款结果为准。</view>
        <view v-if="sectionLoading" class="bc-note">正在读取原单退款记录…</view>
        <template v-else-if="sectionError">
          <view class="bc-note">{{ sectionError }}</view>
          <view class="bc-line live-retry" aria-role="button" @tap="retrySection">重新加载</view>
        </template>
        <view v-else-if="!originalRefunds.length" class="bc-note">暂无原单退款记录</view>
        <view v-for="item in originalRefunds" :key="item.refundNo" class="bc-case">
          <view class="bc-between" :class="{ 'case-head': thirdAppearance }">
            <text :class="{ meta: thirdAppearance }">退款单 {{ item.refundNo }}</text>
            <text class="bc-link status">{{ item.statusLabel }}</text>
          </view>
          <view class="bc-note">申请金额 {{ item.requestedLabel }}</view>
          <view :class="thirdAppearance ? 'meta' : 'bc-note'">{{ item.requestedAt }} 提交</view>
        </view>
      </view>
      <view v-else-if="tab === 'benefits'" class="bc-card">
        <view class="bc-title">退分退券记录</view>
        <view v-if="sectionLoading" class="bc-note">正在读取退分退券记录…</view>
        <template v-else-if="sectionError">
          <view class="bc-note">{{ sectionError }}</view>
          <view class="bc-line live-retry" aria-role="button" @tap="retrySection">重新加载</view>
        </template>
        <view v-else-if="!benefitRequests.length" class="bc-note">暂无退分退券记录</view>
        <view v-for="(item, idx) in benefitRequests" :key="idx" class="bc-case">
          <view class="bc-between" :class="{ 'case-head': thirdAppearance }">
            <text :class="{ meta: thirdAppearance }">{{ item.requestedAt }} 提交</text>
            <text class="bc-link status">{{ item.statusLabel }}</text>
          </view>
          <view class="bc-note">退还积分 {{ item.creditedLabel }} · 优惠券 {{ item.couponLabel }}</view>
          <view v-if="item.reviewedAt" :class="thirdAppearance ? 'meta' : 'bc-note'">审核时间 {{ item.reviewedAt }}</view>
        </view>
      </view>
      <view v-else-if="tab === 'pass'" class="bc-card">
        <view class="bc-title">退次记录</view>
        <view v-if="sectionLoading" class="bc-note">正在读取退次记录…</view>
        <template v-else-if="sectionError">
          <view class="bc-note">{{ sectionError }}</view>
          <view class="bc-line live-retry" aria-role="button" @tap="retrySection">重新加载</view>
        </template>
        <view v-else-if="!passReturns.length" class="bc-note">暂无退次记录</view>
        <view v-for="(item, idx) in passReturns" :key="idx" class="bc-case">
          <view class="bc-between" :class="{ 'case-head': thirdAppearance }">
            <text>{{ item.name }}</text>
            <text class="bc-link status">{{ item.statusLabel }}</text>
          </view>
          <view class="bc-note">服务分组 {{ item.group }}</view>
          <view :class="thirdAppearance ? 'meta' : 'bc-note'">{{ item.requestedAt }} 提交</view>
          <view v-if="item.reviewedAt" :class="thirdAppearance ? 'meta' : 'bc-note'">审核时间 {{ item.reviewedAt }}</view>
        </view>
      </view>
      <template v-else-if="tab === 'supplements'">
        <view class="bc-card">
          <view class="bc-title">加时补款分段</view>
          <view v-if="sectionLoading" class="bc-note">正在读取加时补款记录…</view>
          <template v-else-if="sectionError">
            <view class="bc-note">{{ sectionError }}</view>
            <view class="bc-line live-retry" aria-role="button" @tap="retrySection">重新加载</view>
          </template>
          <view v-else-if="!supplements.length" class="bc-note">暂无加时补款记录</view>
          <template v-else>
            <view
              v-for="seg in supplements"
              :key="seg.number"
              class="bc-case live-seg"
              :class="{ 'live-seg-on': selectedSegment && selectedSegment.number === seg.number }"
              aria-role="button"
              @tap="selectSegment(seg.number)"
            >
              <view class="bc-between" :class="{ 'case-head': thirdAppearance }">
                <text>补款单 {{ seg.number }}</text>
                <text class="bc-link status">{{ seg.statusLabel }}</text>
              </view>
              <view class="bc-note">加时 {{ seg.minutes }} 分钟 · 应付 {{ seg.dueLabel }}</view>
              <view class="bc-note">支付 {{ seg.paymentLabel }} · 退款 {{ seg.refundLabel }}</view>
              <view class="bc-note">{{ seg.extensionReview ? '时长待核实' : seg.counted ? '已计入服务时长' : '未计入服务时长' }}</view>
              <view :class="thirdAppearance ? 'meta' : 'bc-note'">创建 {{ seg.createdAt }}<text v-if="seg.scheduledAt"> · 预约 {{ seg.scheduledAt }}</text></view>
              <view class="bc-note bc-link">{{ selectedSegment && selectedSegment.number === seg.number ? '已选中 · 下方查看本段退款' : '查看本段退款记录 ›' }}</view>
            </view>
            <view v-if="supplementsLoadingMore" class="bc-note">正在加载更多加时分段…</view>
            <template v-else-if="supplementsMoreError">
              <view class="bc-note">{{ supplementsMoreError }}</view>
              <view class="bc-line live-retry" aria-role="button" @tap="loadMoreSupplements">重试加载更多</view>
            </template>
            <view v-else-if="hasMoreSupplements" class="bc-line live-retry" aria-role="button" @tap="loadMoreSupplements">加载更多加时分段</view>
          </template>
        </view>
        <view v-if="selectedSegment" class="bc-card">
          <view class="bc-title">加时分段退款记录</view>
          <view class="bc-note">补款单 {{ selectedSegment.number }} · 加时 {{ selectedSegment.minutes }} 分钟 · 以下金额为本段申请金额</view>
          <view v-if="segmentLoading" class="bc-note">正在读取本段退款记录…</view>
          <template v-else-if="segmentError">
            <view class="bc-note">{{ segmentError }}</view>
            <view class="bc-line live-retry" aria-role="button" @tap="retrySegmentRefunds">重新加载</view>
          </template>
          <view v-else-if="segmentLoaded && !segmentRefunds.length" class="bc-note">该加时分段暂无退款记录</view>
          <view v-for="item in segmentRefunds" :key="item.refundNo" class="bc-case">
            <view class="bc-between" :class="{ 'case-head': thirdAppearance }">
              <text :class="{ meta: thirdAppearance }">退款单 {{ item.refundNo }}</text>
              <text class="bc-link status">{{ item.statusLabel }}</text>
            </view>
            <view class="bc-note">申请金额 {{ item.requestedLabel }}</view>
            <view :class="thirdAppearance ? 'meta' : 'bc-note'">{{ item.requestedAt }} 提交</view>
          </view>
        </view>
      </template>
    </template>
    <custom-page-status
      v-else
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="failed ? 'error' : 'page'" :title="statusText"
      :primary="failed ? '重新加载' : ''"
      @primary="reload"
    />
    <!-- #endif -->
  </view>
</template>

<style scoped lang="scss">
@import "./case.scss";
@import "./case-third.scss";
.case-third {
  .bills { margin:0 0 18rpx; }
  .bill { flex:auto; padding:12rpx 18rpx; font-size:max(13px,26rpx); }
  .cash { margin:12rpx 0 20rpx; font-weight:600; flex-wrap:wrap; }
  .bc-money { white-space:normal; font-size:max(20px,43rpx); }
  .balances { display:flex; gap:14rpx; flex-wrap:wrap; border-top:1px dashed #dbe2e8; padding:22rpx 0 4rpx; font-variant-numeric:tabular-nums; }
  .balances>view { flex:1 1 auto; font-weight:600; }
  .balances>view:last-child { text-align:right; color:var(--care-link); }
  .balances .meta { font-weight:400; margin-bottom:6rpx; }
  .purchase .balances { margin-bottom:16rpx; }
  .bc-case { border-color:#ebeff2; }
  .bc-title + .bc-case { padding-top:0; }
  .bc-case:last-child { padding-bottom:0; }
}
/* #ifndef PEIZHEN_PREVIEW */
.care-page.bc { padding-bottom:calc(24rpx + env(safe-area-inset-bottom)); overflow-wrap:anywhere; }
.live-tabs { flex-wrap:wrap; gap:12rpx; }
.live-tab { flex:1 1 auto; text-align:center; padding:12rpx 18rpx; min-height:44px; display:flex; align-items:center; justify-content:center; }
.live-retry { margin-top:16rpx; text-align:center; }
.live-seg { border-radius:12rpx; padding:18rpx 16rpx; }
.live-seg-on { background:var(--care-tint); }
/* #endif */
</style>
