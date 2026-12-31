<script setup>
defineProps({
  view: { type: Object, required: true },
  second: Boolean,
  third: Boolean,
})
const emit = defineEmits(['action', 'retry', 'history'])
const icons = { guest: 'lock', role_denied: 'lock', loading: 'loading' }
</script>
<template>
  <view class="care-page live-purchase care-empty-screen" :class="{ 'care-second': second, 'care-third': third,
    'care-safe-end': !['choose', 'review', 'purchase'].includes(view.stage)
      || (view.stage === 'choose' && !view.hint && !view.busy && !view.plans.length) }">
    <view class="care-header">
      <custom-page-header :inverse="!second && !third" back :title="view.kind === 'member' ? '开通会员' : view.kind === 'pass' ? '购买套餐卡' : '购买'" />
    </view>
    <template v-if="!['choose', 'review', 'purchase'].includes(view.stage)">
      <custom-page-status
        fill class="care-empty-panel"
        theme-class="care-state"
        :kind="icons[view.stage] || (view.stage === 'done' ? 'page' : 'error')"
        :title="view.title || '正在核验账号…'"
        :description="view.message || view.hint"
        :primary="view.stage === 'error' ? '重新加载' : ['unknown', 'missing', 'done'].includes(view.stage) ? '查看购买记录' : ''"
        @primary="view.stage === 'error' ? emit('retry') : emit('history')"
      />
    </template>
    <view v-else class="lp-body care-empty-slot">
      <view v-if="view.message" class="lp-note" role="status">{{ view.message }}</view>
      <template v-if="view.stage === 'choose'">
        <view v-if="view.areas.length" class="lp-card">
          <view class="lp-title">服务地区</view>
          <view class="lp-chips">
            <button v-for="area in view.areas" :key="area.id" class="lp-chip" :class="{ on: area.id === view.areaId }" :disabled="view.busy" @tap="emit('action', 'selectArea', area.id)">{{ area.path }}</button>
          </view>
        </view>
        <view v-if="view.hint" class="lp-empty">{{ view.hint }}</view>
        <custom-page-status v-else-if="!view.plans.length && !view.busy" fill class="care-empty-slot care-empty-surface" theme-class="care-state"
          kind="empty" :art="view.kind === 'member' ? 'member' : 'pass'"
          :title="view.kind === 'member' ? '当前暂无可购买的会员升级' : '当前地区暂无可购买的套餐卡'" />
        <view v-for="plan in view.plans" :key="plan.key" class="lp-card" :class="{ on: view.selected?.key === plan.key }" aria-role="button" @tap="emit('action', 'selectPlan', plan.key)">
          <view class="lp-row"><text class="lp-title">{{ plan.name }}</text><text class="lp-price">{{ plan.price }}</text></view>
          <view v-if="plan.due" class="lp-sub">{{ plan.due }}</view>
          <view v-if="plan.compare" class="lp-sub">{{ plan.compare }}</view>
          <view v-if="view.selected?.key !== plan.key && view.kind === 'pass'" class="lp-sub">{{ plan.lines[0] }}</view>
          <view v-if="view.selected?.key !== plan.key" class="lp-sub">查看方案 ›</view>
          <template v-if="view.selected?.key === plan.key">
            <view v-for="(line, index) in view.selected.lines" :key="index" class="lp-sub">{{ line }}</view>
          </template>
        </view>
        <button v-if="view.hasMore" class="lp-button plain" :disabled="view.busy" @tap="emit('action', 'moreOffers')">加载更多套餐</button>
        <view v-if="view.selected && view.kind === 'pass'" class="lp-card">
          <view class="lp-title">优惠与积分</view>
          <view v-if="view.points === null" class="lp-sub">积分暂不可用</view>
          <view v-else class="lp-row lp-option" aria-role="checkbox" :aria-checked="view.usePoints" @tap="emit('action', 'togglePoints')">
            <text>使用积分（可用 {{ view.points }} 分）</text><text>{{ view.usePoints ? '已选' : '未选' }}</text>
          </view>
          <view class="lp-row lp-option" aria-role="radio" :aria-checked="view.couponId === null" @tap="emit('action', 'selectCoupon', null)">
            <text>不使用优惠券</text><text>{{ view.couponId === null ? '已选' : '' }}</text>
          </view>
          <view v-for="coupon in view.coupons" :key="coupon.id" class="lp-row lp-option" aria-role="radio" :aria-checked="view.couponId === coupon.id" @tap="emit('action', 'selectCoupon', coupon.id)">
            <view class="lp-main"><view>{{ coupon.name }}</view><view class="lp-sub">{{ coupon.detail }}</view></view>
            <text>{{ view.couponId === coupon.id ? '已选' : '' }}</text>
          </view>
          <button v-if="view.moreCoupons" class="lp-button plain" :disabled="view.busy" @tap="emit('action', 'moreCoupons')">加载更多优惠券</button>
          <view class="lp-sub">可用优惠和抵扣金额以结算为准</view>
        </view>
        <button v-if="view.selected" class="lp-button" :disabled="view.busy" @tap="emit('action', 'quote')">{{ view.busy ? '处理中…' : '核对费用' }}</button>
      </template>
      <template v-else-if="view.stage === 'review'">
        <view class="lp-card">
          <view class="lp-title">{{ view.cost.name }}</view>
          <view v-for="row in view.cost.rows" :key="row[0]" class="lp-row lp-sub"><text>{{ row[0] }}</text><text>{{ row[1] }}</text></view>
          <view class="lp-row"><text>应付</text><text class="lp-price">{{ view.cost.due }}</text></view>
        </view>
        <button class="lp-button" :disabled="view.busy" @tap="emit('action', 'confirm')">{{ view.busy ? '提交中…' : view.cost.action }}</button>
        <button class="lp-button plain" :disabled="view.busy" @tap="emit('action', 'revise')">返回修改</button>
      </template>
      <template v-else>
        <view class="lp-card">
          <view class="lp-title">{{ view.purchase.name }}</view>
          <view class="lp-row lp-sub"><text>记录编号</text><text class="lp-main lp-end">{{ view.purchase.number }}</text></view>
          <view class="lp-row lp-sub"><text>状态</text><text>{{ view.purchase.state }}</text></view>
          <view class="lp-row"><text>应付</text><text class="lp-price">{{ view.purchase.due }}</text></view>
        </view>
        <button v-if="view.purchase.canPay" class="lp-button" :disabled="view.busy" @tap="emit('action', 'pay')">微信支付 {{ view.purchase.due }}</button>
        <button v-if="view.purchase.canQuery" class="lp-button plain" :disabled="view.busy" @tap="emit('action', 'query')">{{ view.busy ? '处理中…' : '查询付款结果' }}</button>
      </template>
      <button class="lp-button plain" @tap="emit('history')">查看购买记录</button>
    </view>
  </view>
</template>
<style scoped lang="scss">
@import "../live-purchase.scss";
</style>
