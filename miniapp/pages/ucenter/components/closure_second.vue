<script setup>
defineProps({
  groups: Array, count: Number, free: String, selected: Boolean, verified: Boolean,
  message: String, demo: Boolean, events: Array,
})
const emit = defineEmits(['refresh', 'visit', 'waive', 'simulate', 'next'])
const icons = {
  '订单与售后': 'order-report', '服务人员待办': 'staff-case', '收入与提现': 'order-wallet',
  '会员与权益': 'order-coupons', '待客服核实': 'support', '账号归属': 'settings',
}
</script>

<template>
  <view class="closure">
    <view class="summary">
      <view class="headline">
        <image v-if="!count" src="/static/care/order-done.svg" />
        <text>{{ count ? '暂不能注销' : demo ? '可以继续注销' : '请联系客服核验身份' }}</text>
      </view>
      <view v-if="count" class="caption">两端还有 <text>{{ count }}</text> 项待办，处理后请重新检查</view>
      <view v-else class="caption">已检查两端订单、售后、付费权益与资金</view>
    </view>

    <view v-for="group in groups" :key="group.name" class="paper">
      <view class="title">
        <image class="icon" :src="'/static/care/' + icons[group.name] + '.svg'" />{{ group.name }}
      </view>
      <view v-for="row in group.rows" :key="row.id" class="bc-row lock" :id="'row-' + row.id"
        :hover-class="row.link ? 'bc-press' : 'none'" @tap="row.link && emit('visit', row.id)">
        <view class="bc-grow">
          <view class="pair"><text>{{ row.title }}</text><text v-if="row.amount" class="amount">{{ row.amount }}</text></view>
          <view v-if="row.note" class="detail">{{ row.note }}</view>
        </view>
        <view v-if="row.link" class="link">{{ row.link }}</view>
        <text v-else-if="group.name !== '待客服核实' && group.name !== '账号归属'" class="muted">需客服处理</text>
      </view>
    </view>
    <view v-if="free" class="paper">
      <view class="title"><image class="icon" src="/static/care/order-points.svg" />剩余免费权益</view>
      <view class="benefits">{{ free }}</view>
      <view v-if="count || !demo" class="detail space">注销前需要本人确认放弃，当前仍保留。</view>
      <view v-else class="waive" hover-class="bc-press" aria-role="checkbox" :aria-checked="selected" @tap="emit('waive')">
        <view class="circle" :class="{ checked: selected }" />
        我确认放弃上述权益，注销后无法找回
      </view>
    </view>
    <view class="paper impact">
      <view class="title">注销后会怎样</view>
      <view>用户和服务人员身份同时失效。个人资料、家庭档案和授权将清理，重新注册也无法恢复。必要交易凭据将限制访问并按规定保留。</view>
      <view class="alternative">退出登录可保留账号。只想暂停接单，请去服务人员工作台。</view>
    </view>
    <view v-if="message && !verified" class="message" role="status">{{ message }}</view>
    <view v-if="demo" class="demo">
      <picker class="simulate" :range="events" @change="emit('simulate', +$event.detail.value)">
        <view class="tool">开发预览 · 核验与客服结果 ›</view>
      </picker>
      <view>仅在本机模拟，不会注销真实账号</view>
    </view>
    <view class="bc-bar">
      <view class="service"><custom-consultation label="联系客服"><view class="help">联系客服</view></custom-consultation></view>
      <view v-if="count || !demo" class="bc-primary bc-grow refresh" @tap="emit('refresh')">重新检查</view>
      <view v-else-if="free && !selected" class="bc-grow waiting">请先确认放弃权益</view>
      <picker v-else-if="!verified" class="bc-grow verify" :range="events.slice(0, 2)" @change="emit('simulate', +$event.detail.value)">
        <view class="bc-primary">模拟本人核验</view>
      </picker>
      <view v-else class="bc-primary bc-grow next" @tap="emit('next')">核验通过，下一步</view>
    </view>
  </view>
</template>

<style scoped>
.closure { line-height: 1.5; overflow-wrap: anywhere; }
.summary { padding: 34rpx 36rpx; background: linear-gradient(115deg,#ffeed7,#fff8ee); }
.headline,.title,.waive,.link { display:flex; align-items:center; }
.headline { font-size:20px; font-weight:650; line-height:1.4; }
.headline image { width:23px; height:23px; margin-right:7px; }
.caption { margin-top:5px; font-size:13px; color:#785138; }
.caption text { color:var(--care-link); font-weight:650; font-size:15px; }
.paper { padding:0 32rpx; margin-top:18rpx; background:white; }
.title { min-height:46px; color:var(--care-text); font-weight:600; font-size:15px; }
.icon { width:19px; height:19px; margin-right:8px; }
.lock { font-size:14px; padding:11px 0; border-bottom:none; border-top:1px solid var(--care-border); }
.detail,.muted,.demo { color:var(--care-muted); font-size:12px; }
.detail { margin-top:3px; font-variant-numeric:tabular-nums; }
.amount { font-size:14px; color:var(--care-link); font-weight:550; margin-right:12rpx; font-variant-numeric:tabular-nums; }
.link { font-size:13px; color:var(--care-link); }
.link::after { content:''; width:6px; height:6px; margin:0 2px 0 5px; border:solid currentColor; border-width:1px 1px 0 0; transform:rotate(45deg); }
.pair { display:flex; flex-wrap:wrap; align-items:baseline; justify-content:space-between; gap:4px; }
.impact { color:#625e58; font-size:13px; line-height:1.7; padding-bottom:14px; }
.alternative { margin-top:10px; padding-top:10px; border-top:1px solid var(--care-border); }
.benefits { font-size:17px; font-weight:600; color:var(--care-link); }
.waive { padding:10px 0; min-height:48px; font-size:13px; }
.circle { flex:none; width:18px; height:18px; margin-right:8px; border:1px solid #afa9a4; border-radius:50%; }
.checked { border-color:var(--care-action); background:var(--care-action); }
.checked::after { content:''; display:block; width:5px; height:9px; border:solid white; border-width:0 2px 2px 0; margin:1px 0 0 5px; transform:rotate(45deg); }
.space { padding:4px 0 14px; }
.demo { text-align:center; margin:6px 0; }
.tool { line-height:44px; font-size:13px; color:#615d58; }
.message { color:var(--care-link); margin:14px 32rpx 0; font-size:13px; }
.bc-bar { padding-left:26rpx; padding-right:26rpx; box-shadow:none; }
.service { flex:0 0 88px; }
.help,.waiting { text-align:center; line-height:44px; }
.help { min-width:84px; padding:0 8rpx; color:var(--care-link); }
.waiting { border-radius:9rpx; color:#726f6b; background:#f3f3f3; }
</style>
