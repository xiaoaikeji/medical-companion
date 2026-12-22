<script setup>
import { careIcons } from '@/config/care-icons.js'
import { computed, watch } from 'vue'
import { onShow, onPullDownRefresh } from '@dcloudio/uni-app'
import { filters, orderCard } from '@/utils/orders.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { handleTabShow, requestTabLogin } from '@/utils/guest-tab.js'
import { startPreview, preview } from '@/store/catalog.js'
import { filter, owner, orderState, visibleOrders, fetchOrders } from '@/store/orders.js'

import { go, synchronizeOrders } from '@/store/local.js'
function visit(o,action='') {
  go(action==='pay' && o.status==='待付款' ? 'booking/pay' : 'orders/detail',{no:o.no,action})
}
const url = '/pages/orders/index'
const focusTab = computed(() => 'tab-' + Math.max(0, filters.indexOf(filter.value) - 2))
const rows = computed(() => visibleOrders.value.map(orderCard))
watch(configurationStatus, startPreview, { immediate: true })
watch(owner, user => { if (user) fetchOrders() }, { immediate: true })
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
  select(filter.value)
})
onPullDownRefresh(async () => {
  try { await fetchOrders() } finally { uni.stopPullDownRefresh() }
})
</script>

<template>
  <view v-if="preview" class="care-page">
    <view class="care-header">
      <custom-page-header title="我的订单" inverse />
      <view v-if="owner" class="filter-strip">
        <scroll-view scroll-x enhanced :show-scrollbar="false" :scroll-into-view="focusTab">
          <view class="tabs">
            <view v-for="(name,i) in filters" :id="'tab-' + i" :key="name" class="filter" :class="{ act: filter === name }" @tap="select(name)">{{ name }}</view>
          </view>
        </scroll-view>
      </view>
    </view>
    <custom-page-status v-if="!owner" theme-class="care-state" kind="lock" title="登录后查看订单"
      description="登录后可查看本人的预约和服务进度" primary="去登录" @primary="requestTabLogin(url)" />
    <custom-page-status v-else-if="orderState === 'error'" theme-class="care-state" kind="error"
      title="订单加载失败" description="请稍后重试，当前筛选会保留" primary="重新加载" @primary="fetchOrders()" />
    <custom-page-status v-else-if="orderState === 'loading'" theme-class="care-state" kind="loading" title="正在加载订单…" />
    <custom-page-status v-else-if="!rows.length" theme-class="care-state" kind="empty"
      :title="filter === '全部' ? '暂无订单' : '暂无' + filter + '订单'"
      :description="filter === '全部' ? '预约成功后，可在这里查看服务进度' : '切换到全部订单，查看其他服务记录'"
      :primary="filter === '全部' ? '浏览服务' : '查看全部订单'" @primary="showMore" />
    <view v-else>
      <view v-for="order in rows" :key="order.no" class="ocard" @tap="visit(order)">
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
              <view class="obtn-s" hover-class="pressed" aria-role="button" @tap.stop="visit(order,'pay')">{{order.payment==='核实中'?'查款':'去支付'}}</view>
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
</template>

<style scoped>
.filter-strip { position:relative; background:white; }
.filter-strip::after { content:''; pointer-events:none; position:absolute; inset:0 0 0 auto; width:24px; background:linear-gradient(90deg,transparent,#fff); }
.tabs { display:flex; width:max-content; background:#fff; padding:0 24px 0 6px; }
.filter { text-align:center; line-height:44px; position:relative; font-size:13px; color:#5c7266; min-width:18vw; padding:0 9px; }
.filter.act { color:#16775d; font-weight:600; }
.filter.act::after { content:""; position:absolute; bottom:3px; left:50%; transform:translateX(-50%); width:20px; height:3px; background:#2e8b6e; border-radius:2px; }
.ocard { background:white; margin:12px; border-radius:15px; padding:16px 15px 13px; box-shadow:0 4px 16px rgba(26,90,71,.05); }
.ohead,.ofoot,.metadata { display:flex; justify-content:space-between; align-items:center; gap:6px; flex-wrap:wrap; }
.ohead { margin-bottom:13px; }
.otitle { font-size:17px; font-weight:600; }
.ostat { font-size:12px; font-weight:600; color:#197459; background:#e7f6ed; padding:4px 10px; border-radius:14px; }
.ostat.pay { background:#fff1e6; color:#bf5126; }
.ostat.done { background:#f2f5f3; color:#61776b; }
.oinfo { display:flex; align-items:center; font-size:13px; color:#445e50; margin:8px 0; }
.oinfo .art { width:16px; height:16px; flex:none; margin-right:8px; }
.coord-note { margin:12px 0; padding:10px 12px; border-radius:9px; background:#f2f8f4; font-size:12px; line-height:1.65; color:#3c6555; }
.estimated { font-size:12px; margin-right:5px; font-weight:500; }
.metadata { color:#6a8073; font-size:10px; margin-top:14px; font-variant-numeric:tabular-nums; }
.ofoot { border-top:1px solid #e2ebe5; margin-top:12px; padding-top:12px; }
.amount { color:#d55e2c; font-weight:700; font-size:20px; font-variant-numeric:tabular-nums; }
.currency { font-size:13px; margin-right:2px; }
.oact { display:flex; gap:8px; align-items:center; }
.obtn-g,.obtn-s { display:flex; justify-content:center; align-items:center; padding:0 16px; height:36px; border-radius:20px; font-size:13px; font-weight:500; transition:transform .12s; }
.obtn-g { border:1px solid #d2e1d8; color:#415c50; }
.obtn-s { color:white; background:linear-gradient(135deg,#2e8b6e,#1a5a47); }
.pressed { transform:scale(.97); }
.simulate { text-align:center; font-size:11px; padding:15px; color:#72877c; }
@media (max-width:340px) { .obtn-g,.obtn-s { padding:0 12px; } }
@media (prefers-reduced-motion:reduce) { .obtn-g,.obtn-s { transition:none; } }
</style>
