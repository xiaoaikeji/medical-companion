<script setup>
import { careIcons } from '@/config/care-icons.js'
import ListThird from './components/list_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import ListSecond from './components/list_second.vue'
import { onPullDownRefresh } from '@dcloudio/uni-app'
// #ifdef PEIZHEN_PREVIEW
import { computed, watch, ref } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { filters, orderCard } from '@/utils/orders.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { handleTabShow, requestTabLogin } from '@/utils/guest-tab.js'
import { startPreview, preview } from '@/store/catalog.js'
import { filter, owner, orderCount, orderEntry, orderState, visibleOrders, fetchOrders } from '@/store/orders.js'

import { go, synchronizeOrders, lab } from '@/store/local.js'
function visit(o,action='') {
  if (!owner.value || !visibleOrders.value.some(row => row.no === o.no)) return
  go(action==='pay' && o.status==='待付款' ? 'booking/pay' : 'orders/detail',{no:o.no,action})
}
const url = '/pages/orders/index'
const focusTab = computed(() => 'tab-' + Math.max(0, filters.indexOf(filter.value) - 2))
const showFilters = computed(() => owner.value && (!thirdAppearance.value || orderCount.value > 0 || filter.value !== '全部'))
const rows = computed(() => visibleOrders.value.map(row => {
  const summary = orderCard(row)
  // C 列表只附带原项目本地配图，仍由 orderCard 决定其余可见字段。
  if (thirdAppearance.value && row.item?.photo?.startsWith('/static/care/')) summary.photo = row.item.photo
  return summary
}))
watch(configurationStatus, startPreview, { immediate: true })
const now = ref(Date.now())
let timer, lastEntry
function stopClock() { clearInterval(timer) }
onHide(stopClock)
onUnload(stopClock)
watch([owner, () => lab.epoch], () => { if (owner.value) fetchOrders() }, { flush: 'post' })
function showMore() {
  if (filter.value === '全部') uni.switchTab({ url: '/pages/service/index' })
  else select('全部')
}
function select(name) {
  filter.value = name
  uni.pageScrollTo({ scrollTop: 0, duration: 0 })
}
onShow(() => {
  synchronizeOrders()
  handleTabShow(url)
  stopClock()
  now.value = Date.now()
  timer = setInterval(() => { now.value = Date.now() }, 1000)
  if (owner.value && (orderState.value === 'idle' || lab.fault === '列表失败')) fetchOrders()
  if (lastEntry !== orderEntry.value) {
    lastEntry = orderEntry.value
    select(filter.value)
  }
})
onPullDownRefresh(async () => {
  try { await fetchOrders() } finally { uni.stopPullDownRefresh() }
})
// #endif
// #ifndef PEIZHEN_PREVIEW
import { computed, ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { appearanceTabBar } from '@/store/appearance.js'
import { requestTabLogin } from '@/utils/guest-tab.js'
import { useLiveOrders } from './live-list.js'
const { rows, state, statusTitle, statusHint, canRetry, more, loadingMore, moreError,
  refresh, retry, nextPage, retryMore, visit, selectStatus, filterTitle } = useLiveOrders()
// 经底栏进入且当前配置仍含本页，才显示底栏，游客按标签页规则引导登录。
const fromTab = ref(false)
const showBar = computed(() => fromTab.value && appearanceTabBar.value.some(tab => tab.url === '/pages/orders/index'))
onLoad(options => {
  fromTab.value = options?.tab === '1'
  if (showBar.value) requestTabLogin('/pages/orders/index')
  else if (options?.status) selectStatus(options.status)
})
onPullDownRefresh(async () => {
  try { await refresh() } finally { uni.stopPullDownRefresh() }
})
// #endif
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="preview" class="care-page" :class="{ 'care-second': secondAppearance, 'orders-third': thirdAppearance }">
    <view class="care-header">
      <custom-page-header title="我的订单" :inverse="!secondAppearance && !thirdAppearance" />
      <view v-if="showFilters" class="filter-strip">
        <scroll-view class="strip-scroll" scroll-x enhanced :show-scrollbar="false" :scroll-into-view="focusTab">
          <view class="tabs">
            <view v-for="(name,i) in filters" :id="'tab-' + i" :key="name" class="filter" :class="{ act: filter === name }" @tap="select(name)">
              <image v-if="thirdAppearance && filter === name" class="curve" src="/static/care/c-curve.svg" aria-hidden="true" />
              <text>{{ name }}</text>
            </view>
          </view>
        </scroll-view>
      </view>
    </view>
    <list-third v-if="thirdAppearance" :guest="!owner" :disabled-account="lab.disabled" :rows="rows" :state="orderState" :filter="filter" :now="now"
      @login="requestTabLogin(url)" @visit="visit" @retry="fetchOrders()" @more="showMore" />
    <custom-page-status v-else-if="!owner" theme-class="care-state" kind="lock" title="登录后查看订单"
      description="登录后可查看本人的预约和服务进度" primary="去登录" @primary="requestTabLogin(url)" />
    <list-second v-else-if="secondAppearance" :rows="rows" :state="orderState" :filter="filter" :now="now"
      @visit="visit" @retry="fetchOrders()" @more="showMore" />
    <custom-page-status v-else-if="orderState === 'error'" theme-class="care-state" kind="error"
      title="订单加载失败" description="请稍后重试，当前筛选会保留" primary="重新加载" @primary="fetchOrders()" />
    <custom-page-status v-else-if="orderState === 'loading'" theme-class="care-state" kind="loading" title="正在加载订单…" />
    <custom-page-status v-else-if="!rows.length" theme-class="care-state" kind="empty"
      :title="filter === '全部' ? '暂无订单' : '暂无' + filter + '订单'"
      :description="filter === '全部' ? '预约成功后，可在这里查看服务进度' : '切换到全部订单，查看其他服务记录'"
      :primary="filter === '全部' ? '浏览服务' : '查看全部订单'" @primary="showMore" />
    <view v-else>
      <view v-for="order in rows" :key="order.no" class="bc-panel ocard" @tap="visit(order)">
        <view class="ohead">
          <view class="otitle">{{ order.name }}</view>
          <view class="ostat" :class="{ pay: order.canPay, done: ['已完成','已取消'].includes(order.status) }">{{ order.status }}</view>
        </view>
        <view class="oinfo"><image class="art" :src="careIcons.calendar" />{{ order.coordinating ? '期望时间 · ' : '' }}{{ order.time }}</view>
        <view class="oinfo"><image class="art" :src="careIcons.pin" />{{ order.location }}</view>
        <view class="oinfo"><image class="art" :src="careIcons.person" aria-hidden="true" />{{ order.type }} · {{ order.arrangement }}</view>
        <view v-if="order.coordinating" class="coord-note">该时段暂时无人可接，暂不收费，不占用权益。请在客服提出安排后确认人选、时间和最终金额。</view>
        <view v-if="order.refund" class="oinfo">退款进度：{{ order.refund }}</view>
        <view class="metadata"><text>订单号 {{ order.no }}</text><text>{{ order.created }} 下单</text></view>
        <view class="ofoot">
          <view class="amount"><text v-if="order.coordinating" class="estimated">预估应付</text><text class="currency">¥</text>{{ order.amountLabel }}</view>
          <view class="oact" @tap.stop>
            <template v-if="order.canPay">
              <view class="obtn-g" hover-class="pressed" aria-role="button" @tap.stop="visit(order,'cancel')">取消</view>
              <view class="obtn-s" hover-class="pressed" aria-role="button" @tap.stop="visit(order,'pay')">{{order.payment==='核实中'||order.deadline<=now?'查款':'去支付'}}</view>
            </template>
            <view v-else-if="order.coordinating" class="obtn-g" hover-class="pressed" aria-role="button" @tap.stop="visit(order,'cancel')">取消申请</view>
            <custom-consultation v-else-if="order.status === '待服务'"><view class="obtn-g" hover-class="pressed" aria-role="button">联系客服</view></custom-consultation>
            <view v-else class="obtn-g" hover-class="pressed" aria-role="button" @tap.stop="visit(order)">查看详情</view>
          </view>
        </view>
      </view>
    </view>
    <view v-if="owner && rows.length && orderState === 'ready'" class="simulate" @longpress="fetchOrders('加载失败')">已显示全部 {{ rows.length }} 笔订单</view>
    <custom-appearance-tab-bar :current="url" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view class="care-page" :class="{ 'care-second': secondAppearance, 'orders-third': thirdAppearance, 'care-empty-screen': !rows.length, 'care-safe-end': !rows.length && !showBar }">
    <view class="care-header">
      <custom-page-header :title="filterTitle ? filterTitle + '订单' : '我的订单'" :inverse="!secondAppearance && !thirdAppearance" back />
    </view>
    <list-third :class="{ 'care-empty-slot': !rows.length }" v-if="thirdAppearance" :rows="rows" :state="state" :filter="filterTitle" :message="statusTitle" :hint="statusHint"
      :retryable="canRetry" @visit="visit" @retry="retry" />
    <list-second :class="{ 'care-empty-slot': !rows.length }" v-else-if="secondAppearance" :rows="rows" :state="state" :filter="filterTitle" :message="statusTitle" :hint="statusHint"
      :retryable="canRetry" @visit="visit" @retry="retry" />
    <custom-page-status v-else-if="state === 'guest' || state === 'role_denied'" fill class="care-empty-panel" theme-class="care-state" kind="lock"
      :title="statusTitle" :description="statusHint" />
    <custom-page-status v-else-if="state === 'blocked'" fill class="care-empty-panel" theme-class="care-state" kind="error" :title="statusTitle" />
    <custom-page-status v-else-if="state === 'error'" fill class="care-empty-panel" theme-class="care-state" kind="error"
      :title="statusTitle || '订单加载失败'" :description="statusHint || '请稍后重试'" primary="重新加载" @primary="retry" />
    <custom-page-status v-else-if="state === 'loading' || state === 'idle'" fill class="care-empty-panel" theme-class="care-state" kind="loading" title="正在加载订单…" />
    <custom-page-status v-else-if="!rows.length" fill class="care-empty-panel" theme-class="care-state" kind="empty" art="calendar"
      :title="filterTitle ? '暂无' + filterTitle + '订单' : '暂无订单'" />
    <view v-else>
      <view v-for="order in rows" :key="order.no" class="bc-panel ocard" @tap="visit(order)">
        <view class="ohead">
          <view class="otitle">{{ order.name }}</view>
          <view class="ostat" :class="{ pay: order.dueTone, done: order.doneTone }">{{ order.status }}</view>
        </view>
        <view class="oinfo"><image class="art" :src="careIcons.calendar" />{{ order.timeTitle }} {{ order.scheduledLabel }}</view>
        <view class="oinfo">支付状态：{{ order.paymentLabel }}</view>
        <view class="oinfo">退款状态：{{ order.refundLabel }}</view>
        <view class="metadata"><text>订单号 {{ order.no }}</text><text>{{ order.createdLabel }} 下单</text></view>
        <view class="ofoot">
          <view class="amount">
            <template v-if="order.hasAmount"><text class="currency">¥</text>{{ order.amountLabel }}</template>
            <text v-else class="estimated">金额{{ order.amountLabel }}</text>
          </view>
          <view class="oact" @tap.stop>
            <view class="obtn-g" hover-class="pressed" aria-role="button" @tap.stop="visit(order)">查看详情</view>
          </view>
        </view>
      </view>
    </view>
    <view v-if="state === 'ready' && rows.length && more" class="simulate" aria-role="button" @tap="moreError ? retryMore() : nextPage()">
      {{ moreError ? '更多订单加载失败，点此重试' : loadingMore ? '正在加载更多订单…' : '已加载 ' + rows.length + '+ 笔订单 · 点此加载更多' }}
    </view>
    <view v-else-if="state === 'ready' && rows.length" class="simulate">已显示全部 {{ rows.length }} 笔订单</view>
    <custom-appearance-tab-bar v-if="showBar" current="/pages/orders/index" />
  </view>
  <!-- #endif -->
</template>

<style scoped>
.filter-strip { position:relative; background:white; }
.filter-strip::after { content:''; pointer-events:none; position:absolute; inset:0 0 0 auto; width:24px; background:linear-gradient(90deg,transparent,#fff); }
.tabs { display:flex; width:max-content; background:#fff; padding:0 24px 0 6px; }
.filter { text-align:center; line-height:44px; position:relative; font-size:13px; color:var(--care-muted); min-width:18vw; padding:0 9px; }
.filter.act { color:var(--care-link, #126349); font-weight:600; }
.filter::after { content:""; pointer-events:none; position:absolute; bottom:5px; left:50%; width:20px; height:3px; background:var(--care-accent, #258365); border-radius:3px; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.filter.act::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
.filter:active { opacity:.72; }
.ocard { padding:16px 15px 13px; }
.ohead,.ofoot,.metadata { display:flex; justify-content:space-between; align-items:center; gap:6px; flex-wrap:wrap; }
.ohead { margin-bottom:13px; }
.otitle { font-size:17px; font-weight:600; }
.ostat { font-size:12px; font-weight:600; color:#197459; background:#e7f6ed; padding:4px 10px; border-radius:14px; }
.ostat.pay { background:#fff1e6; color:#bf5126; }
.ostat.done { background:#f2f5f3; color:#61776b; }
.oinfo { display:flex; align-items:center; font-size:13px; color:#445e50; margin:8px 0; }
.oinfo .art { width:16px; height:16px; flex:none; margin-right:8px; }
.coord-note { margin:12px 0; padding:10px 12px; border-radius:9px; background:var(--care-background); font-size:12px; line-height:1.65; color:#3c6555; }
.estimated { font-size:12px; margin-right:5px; font-weight:500; }
.metadata { color:#6a8073; font-size:10px; margin-top:14px; font-variant-numeric:tabular-nums; }
.ofoot { border-top:1px solid var(--care-border); margin-top:12px; padding-top:12px; }
.amount { color:var(--care-price, #d55e2c); font-weight:700; font-size:20px; font-variant-numeric:tabular-nums; }
.currency { font-size:13px; margin-right:2px; }
.oact { display:flex; gap:8px; align-items:center; }
.obtn-g,.obtn-s { display:flex; justify-content:center; align-items:center; padding:0 16px; height:36px; border-radius:var(--care-button-radius, 999px); font-size:13px; font-weight:500; transition:transform .12s; }
.obtn-g { border:1px solid #d2e1d8; color:#415c50; }
.obtn-s { color:white; background:var(--care-cta, var(--care-action, #155746)); box-shadow:var(--care-cta-shadow, none); }
.pressed { transform:scale(.97); }
.simulate { text-align:center; font-size:11px; padding:15px; color:#72877c; }
@media (max-width:340px) { .obtn-g,.obtn-s { padding:0 12px; } }
.care-second .filter-strip::after { content:none; }
.care-second .tabs { padding:0; }
.care-second .filter { box-sizing:border-box; flex:none; min-width:20vw; padding:0 14rpx; height:max(44px,98rpx); line-height:max(44px,98rpx); font-size:max(13px,29rpx); white-space:nowrap; color:#746a62; }
.care-second .filter.act { color:var(--care-link, #ad390a); }
.care-second .filter::after { width:22px; background:var(--care-accent, #ef792b); }
.orders-third { --care-background:#f4f5f9; --care-text:#272d32; --care-link:#096a69; --care-accent:#19928e; --care-price:#bf4e1c; }
.orders-third .care-header { background:white; }
.orders-third .filter-strip { background:linear-gradient(white,#f4f5f9); padding:10rpx 24rpx 0; }
.orders-third .strip-scroll { border-radius:18rpx 18rpx 0 0; overflow:hidden; background:var(--care-rail, linear-gradient(102deg,#0a7776,#087772)); }
.orders-third .filter-strip::after { display:none; }
.orders-third .tabs { background:transparent; padding:0; }
.orders-third .filter { flex:none; white-space:nowrap; font-size:max(13px,28rpx); min-width:18.72vw; padding:0 26rpx; color:white; line-height:max(44px,86rpx); }
.orders-third .filter.act { color:var(--care-link, #096a69); }
.orders-third .filter::after { background:var(--care-link, #096a69); }
.orders-third .curve { position:absolute; inset:0; width:100%; height:100%; }
.orders-third .filter text { position:relative; }
.orders-third .act:first-child::before,.orders-third .act:last-child::before { content:''; position:absolute; top:0; bottom:0; width:50%; background:white; }
.orders-third .act:first-child::before { left:0; }
.orders-third .act:last-child::before { right:0; }
.orders-third .simulate { color:#70787d; padding-top:4px; }
@media (prefers-reduced-motion:reduce) {
  .obtn-g,.obtn-s { transition:none; }
  .pressed { transform:none; opacity:.72; }
  .filter::after,.filter.act::after { transform:translateX(-50%); transition:none; }
}
</style>
