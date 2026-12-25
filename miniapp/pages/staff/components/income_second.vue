<script setup>
import { computed } from 'vue'
import { staffMoney } from '@/utils/staff-display.js'

const props = defineProps({
  summary: Boolean, balance: Object, commissions: Number, requests: Number, estimates: Array,
  index: Number, bills: Array,
})
const emit = defineEmits(['ledger', 'cash', 'records', 'filter', 'toggle', 'order'])
const parts = computed(() => [
  ['待结算', staffMoney(props.balance.waiting, '')],
  ['暂停结算', staffMoney(props.balance.paused, '')],
  ['提现冻结', staffMoney(props.balance.frozen, '')],
])
const wide = computed(() => parts.value.some(item => item[1].length > 10))
const free = computed(() => staffMoney(props.balance.free, ''))
</script>

<template>
  <view class="income">
    <template v-if="summary">
      <view class="sunrise">
        <view class="balance" :class="{ large: free.length > 11 }">
          <view class="available">
            <view class="caption">可用余额（元）</view>
            <view class="number" :class="{ compact: free.length > 16 }">{{ free }}</view>
          </view>
          <view class="cash" hover-class="bc-press" aria-role="button" @tap="emit('cash')">申请提现</view>
        </view>
        <view class="parts" :class="{ stacked: wide }">
          <view v-for="part in parts" :key="part[0]" class="part">
            <text>{{ part[0] }}</text><view>{{ part[1] }}</view>
          </view>
        </view>
        <view v-if="balance.owed" class="debt">待追回 {{ staffMoney(balance.owed) }}，后续可用余额将优先扣回。</view>
      </view>
      <view class="box">
        <view class="row commission" hover-class="bc-press" aria-role="button" @tap="emit('ledger', 0)">
          <image src="/static/care/order-report.svg" class="icon" />
          <text class="grow">佣金明细</text><text class="minor">{{ commissions }} 笔</text><view class="arrow" />
        </view>
        <view class="row flow" hover-class="bc-press" aria-role="button" @tap="emit('ledger', 1)">
          <image src="/static/care/order-wallet.svg" class="icon" />
          <text class="grow">资金变动</text><text class="minor">收支与冻结</text><view class="arrow" />
        </view>
        <view class="row records" hover-class="bc-press" aria-role="button" @tap="emit('records')">
          <image src="/static/care/order-watch.svg" class="icon" />
          <text class="grow">提现记录</text><text class="minor">{{ requests }} 笔</text><view class="arrow" />
        </view>
      </view>
      <view v-if="estimates.length" class="box">
        <view class="title"><text>预估基础佣金</text><text class="minor">完单后核定</text></view>
        <view v-for="item in estimates" :key="item.no" class="row estimate"
          :class="{ multiline: item.name.length > 10 || staffMoney(item.amount).length > 14 }"
          :hover-class="item.link ? 'bc-press' : 'none'" @tap="item.link && emit('order', item.link)">
          <view class="grow">{{ item.name }}<view class="minor">{{ item.no }}</view></view>
          <text class="expected">{{ staffMoney(item.amount) }}</text><view v-if="item.link" class="arrow" />
        </view>
      </view>
      <view class="foot">佣金到期复核后入账，出发补偿单列在资金变动中。</view>
    </template>
    <template v-else>
      <view class="switch">
        <view v-for="(label, i) in ['服务佣金', '资金变动']" :key="label" class="filter"
          :class="{ chosen: index === i }" aria-role="button" @tap="emit('filter', i)">{{ label }}</view>
      </view>
      <view v-if="!bills.length" class="empty">{{ index ? '暂无资金变动' : '暂无佣金记录' }}</view>
      <view v-for="bill in bills" :key="bill.id" class="bill">
        <view class="head" hover-class="bc-press" aria-role="button" @tap="emit('toggle', bill.id)">
          <view class="grow">
            <view class="line">
              <text class="kind" :class="{ long: !index && bill.name.length > 9 }">{{ index || !bill.name ? bill.kind : bill.name }}</text>
              <view class="sum" :class="{ credit: bill.credit }">
                <text v-if="bill.bucket" class="minor bucket">{{ bill.bucket }}</text>{{ bill.amount }}
              </view>
            </view>
            <view v-if="!index" class="line project">
              <text class="grow">{{ bill.kind }}</text>
              <text class="state" :class="{ pending: bill.due, paused: bill.state === '暂停结算' }">{{ bill.state }}</text>
            </view>
            <view v-else-if="bill.state || bill.name" class="direction">{{ bill.state || bill.name }}</view>
            <view class="minor">{{ bill.time }}</view>
          </view>
          <view class="arrow" :class="{ up: bill.details.length }" />
        </view>
        <view v-if="bill.details.length" class="receipt">
          <view v-if="bill.due" class="fact"><text>预计结算</text><text>{{ bill.due }}</text></view>
          <view v-if="bill.state === '暂停结算'" class="message">待复核后再结算，尚未转入可用余额。</view>
          <view v-for="fact in bill.details" :key="fact[0]" class="fact">
            <text>{{ fact[0] }}</text><text>{{ fact[1] }}</text>
          </view>
          <view v-if="bill.link" class="original" hover-class="bc-press" aria-role="button"
            @tap="emit('order', bill.link)">查看原服务单<view class="arrow" /></view>
        </view>
      </view>
    </template>
  </view>
</template>

<style scoped>
.income {
  --fine:max(12px,24rpx);
  --body:max(14px,28rpx);
  --edge:30rpx;
  font-size:var(--body);
  font-variant-numeric:tabular-nums;
  overflow-wrap:anywhere;
}
.grow { flex:1; min-width:0; }
.minor,.foot,.empty { font-size:var(--fine); color:var(--care-muted); font-weight:400; }
.sunrise {
  padding:36rpx 26rpx 0;
  background:linear-gradient(166deg,#ffe6c2,#fff2df 52%,var(--care-background) 95%);
}
.balance,.parts,.row,.title,.switch,.head,.line,.fact,.original { display:flex; align-items:center; }
.balance { justify-content:space-between; gap:14rpx; padding:0 10rpx 30rpx; color:#64391d; }
.available { min-width:0; }
.caption { font-size:max(13px,26rpx); }
.number { font-size:68rpx; line-height:1.23; font-weight:650; margin-top:9rpx; letter-spacing:-1rpx; }
.cash {
  color:white; background:var(--care-action); font-weight:550; padding:0 30rpx;
  min-height:44px; display:flex; align-items:center; border-radius:50px; flex:none;
}
.large { flex-wrap:wrap; }
.large .cash { margin-left:auto; }
.large .number { font-size:54rpx; }
.large .compact { font-size:48rpx; letter-spacing:0; }
.parts,.box { background:white; border-radius:22rpx; }
.parts { text-align:center; padding:28rpx 0; }
.part { flex:1; min-width:0; font-weight:600; font-size:32rpx; }
.part + .part { border-left:1px solid var(--care-border); }
.part text { display:block; font-size:var(--fine); font-weight:400; color:var(--care-muted); margin-bottom:8rpx; }
.stacked { padding:14rpx var(--edge); display:block; }
.stacked .part { display:flex; justify-content:space-between; align-items:center; padding:12rpx 0; border:0; }
.stacked text { margin:0; }
.debt,.message { padding:18rpx 4rpx 0; color:var(--care-link); font-size:var(--fine); }
.box { margin:20rpx 26rpx 0; padding:0 26rpx; }
.row,.title,.head,.original { gap:18rpx; }
.row { min-height:max(52px,108rpx); font-size:max(15px,29rpx); }
.row + .row,.title + .row,.bill + .bill,.original { border-top:1px solid var(--care-border); }
.icon { width:44rpx; height:44rpx; }
.arrow {
  width:12rpx; height:12rpx; border:solid #a7a39e; border-width:0 3rpx 3rpx 0;
  transform:rotate(-45deg); margin-right:4rpx; flex:none;
}
.title { justify-content:space-between; padding:24rpx 0; font-size:max(15px,30rpx); font-weight:600; }
.estimate { padding:22rpx 0; flex-wrap:wrap; }
.estimate .grow { min-width:36%; }
.multiline .grow { flex-basis:100%; }
.expected { margin-left:auto; font-weight:550; color:#804a23; }
.foot { margin:22rpx 36rpx 0; line-height:1.65; }
.switch,.bill { background:white; }
.filter {
  text-align:center; flex:1; line-height:max(46px,94rpx); color:var(--care-muted);
  border-bottom:4rpx solid transparent;
}
.chosen { color:var(--care-link); border-color:var(--care-accent); font-weight:600; }
.empty { text-align:center; padding-top:144rpx; }
.bill { padding:0 var(--edge); display:flow-root; }
.head { padding:25rpx 0; min-height:68px; }
.line { justify-content:space-between; gap:6rpx 16rpx; flex-wrap:wrap; }
.kind,.sum { font-size:max(15px,31rpx); font-weight:600; }
.kind.long { width:100%; }
.sum { font-size:max(16px,34rpx); margin-left:auto; }
.bucket { margin-right:8rpx; }
.credit,.pending { color:var(--care-link); }
.project,.direction { margin:6rpx 0; font-size:max(13px,26rpx); }
.state { font-size:var(--fine); }
.paused { color:#88520b; background:#fff3d9; border-radius:7rpx; padding:2rpx 10rpx; }
.direction { color:#755137; }
.minor { line-height:1.6; }
.up { transform:rotate(-135deg); }
.receipt { background:#faf8f5; padding:14rpx 22rpx; border-radius:14rpx; margin-bottom:24rpx; }
.message { padding:8rpx 0; }
.fact { gap:20rpx; align-items:baseline; padding:7rpx 0; font-size:max(13px,26rpx); }
.fact text:first-child { flex:none; color:var(--care-muted); }
.fact text:last-child { text-align:right; margin-left:auto; }
.original { justify-content:flex-end; color:var(--care-link); min-height:44px; margin:10rpx 0 -10rpx; }
.original .arrow { border-color:currentColor; }
</style>
