<script setup>
import { avatar, nickname } from '@/store/account.js'
import { secondAppearance } from '@/store/appearance.js'
import { catalog } from '@/store/catalog.js'
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import {
  user as a,
  privatePage,
  back,
  go,
  market as m,
  refreshBenefits,
  toast,
  businessTime,
} from '@/store/local.js'
import { claimReason, couponReason, claim, couponCount, progress, feeQuote, mine, ordered } from '@/utils/benefits.js'
import { money, localTime, day } from '@/utils/format.js'
import { pointEntry, discount, couponState, couponPast } from '@/utils/benefit-display.js'
import { demoMode } from '@/store/session.js'
const valid = privatePage(),
  tab = ref('member'),
  title = { member: '会员中心', points: '我的积分', coupons: '我的优惠券' }
onLoad((q) => {
  if (Object.keys(title).includes(q.tab)) tab.value = q.tab
  records.value = tab.value === 'member' && q.records === '1'
  if (tab.value === 'coupons' && q.service) {
    const stack = getCurrentPages()
    if (stack[stack.length - 2]?.route === 'pages/booking/index') service.value = q.service
  }
})
onShow(() => { if (valid.value) refreshBenefits() })
const level = computed(() => m.levels[a.value.level.rank]),
  p = computed(() => progress(a.value))
const upgrades = computed(() => m.levels.filter((l) => l.rank > level.value.rank && l.enabled))
const next = computed(() => upgrades.value.find((l) => l[m.basis]))
const amount = computed(() => m.basis === 'amount')
const delta = computed(() => (next.value ? Math.max(0, next.value[m.basis] - p.value[m.basis]) : 0))
const purchases = computed(() => mine(a.value).filter((x) => x.kind === 'fee'))
const batches = computed(() => ordered(a.value).filter((b) => b.free || b.locked))
const entries = computed(() => a.value.pointLog.map(pointEntry))
const locked = computed(() => batches.value.reduce((n, b) => n + b.locked, 0))
const until = (t) => (t ? localTime(t).slice(0, 10) : '长期有效')
const now = ref(businessTime())
onShow(() => (now.value = businessTime()))
const records = ref(false)
const filter = ref(0)
const expanded = ref('')
const service = ref('')
const saleFilters = ['全部', '待付款', '已完成']
const history = computed(() => purchases.value.filter(o => !filter.value || o.status === saleFilters[filter.value]))
const pending = computed(() => purchases.value.find(o => o.status === '待付款'))
const choices = computed(() => upgrades.value.map(l => ({ ...l, quote: feeQuote(a.value, l.rank) })))
function openRecords() {
  if (valid.value) go('benefits/index', { tab: 'member', records: 1 })
}
function showSale(no) {
  if (valid.value && purchases.value.some(o => o.no === no)) go('benefits/purchase', { no })
}
function chooseLevel(l) {
  if (!valid.value) return
  if (pending.value) return toast('请先处理原会员订单')
  const price = feeQuote(a.value, l.rank)
  if (price.reason) return toast(price.reason)
  go('benefits/purchase', { rank: l.rank })
}
const expiresSoon = b => b.free > 0 && b.expires > now.value && b.expires - now.value <= 30 * day
const shownBatches = computed(() => filter.value === 2 ? batches.value.filter(expiresSoon) : batches.value)
const booking = computed(() => service.value && catalog.value?.items.find(x => x.id === service.value))
const tickets = computed(() => {
  if (!valid.value || tab.value !== 'coupons') return []
  const preview = booking.value && { item: booking.value, price: Math.round(booking.value.price * 100) }
  const owned = filter.value !== 0
  const list = owned ? a.value.coupons : m.activities.filter(c => c.channels?.includes('主动领取'))
  return list.filter(c => !owned || (couponPast(c, now.value) === (filter.value === 2))).map(c => {
    const reason = owned ? couponState(c, now.value) : claimReason(a.value, c)
    const period = c.expires ? localTime(c.expires) + ' 到期' : '领取后 ' + c.validDays + ' 天有效'
    const match = preview && !reason && owned ? couponReason(c, preview, now.value) : ''
    return { ...c, period, reason: reason || match }
  })
})
const count = computed(() => couponCount(a.value, now.value))
function get(c) {
  if (!valid.value || tab.value !== 'coupons') return
  const reason = claim(a.value, c.id)
  now.value = businessTime()
  toast(reason || '已放入我的优惠券')
}
function scenario(e) {
  if (!valid.value || !demoMode) return
  if (+e.detail.value === 0) m.basis = amount.value ? 'count' : 'amount'
  else m.mode = m.mode === '补差' ? '全价' : '补差'
  refreshBenefits()
}
</script>
<template>
  <view v-if="valid" :class="{ 'care-second': secondAppearance, 'member-theme': secondAppearance && tab === 'member' && !records }" class="care-page bc care-equity">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance || (tab === 'member' && !records)" back :title="secondAppearance && records ? '会员购买记录' : title[tab]" /></view>
    <template v-if="tab === 'member'">
      <template v-if="secondAppearance">
        <template v-if="records">
          <view class="ledger-tabs">
            <view v-for="(name, i) in saleFilters" :key="name" class="ledger-tab" :class="{chosen: filter === i}"
              :id="'sale-' + i" hover-class="bc-press" @tap="filter = i">{{ name }}</view>
          </view>
          <view v-if="!history.length" class="quiet">{{ purchases.length ? '暂无该状态的购买记录' : '暂无会员购买记录' }}</view>
          <view v-for="o in history" :key="o.no" class="sheet sale" hover-class="bc-press" @tap="showSale(o.no)">
            <view class="bc-between"><text class="name bc-grow">{{ o.name }}</text><text class="accent">{{ o.payment === '核实中' ? '查款中' : o.status }} ›</text></view>
            <view class="bc-between"><text class="muted bc-grow">{{ o.created }} · {{ o.no }}</text><text>¥{{ money(o.amount) }}</text></view>
          </view>
        </template>
        <template v-else>
          <view class="member-top">
            <custom-account-avatar size="94rpx" disabled aria-hidden="true" :src="avatar" />
            <view class="bc-grow">
              <view class="member-name">{{ nickname || '微信用户' }} <text>{{ level.name }}</text></view>
              <view class="member-desc">{{ level.rank ? discount(level) : '完成服务或购买升级' }}</view>
              <view class="history-link records" hover-class="bc-press" @tap="openRecords">购买记录 ›</view>
            </view>
            <image class="royal" src="/static/care/member-crown.svg" />
          </view>
          <view class="member-paper">
            <view class="gold-band overview">
              <view class="bc-between">
                <text class="name">{{ next ? '升级进度' : '会员资格' }}</text>
                <text class="source">{{ a.level.source }} · 永久有效</text>
              </view>
              <view v-if="next" class="gap">
                距{{ next.name }}还差 {{ amount ? '¥' + money(delta) : delta + ' 次有效服务' }}
              </view>
              <view v-else class="gap">{{ upgrades.length ? '暂无更高等级的自动升级条件' : '已达最高开放等级' }}</view>
              <view v-if="next" class="track"><view :style="{width: Math.min(100, p[m.basis] * 100 / next[m.basis]) + '%'}" /></view>
              <view class="stats">有效服务 {{ p.count }} 次　累计消费 ¥{{ money(p.amount) }}</view>
            </view>
            <view v-if="a.qualificationReview" class="bc-alert">{{ a.qualificationReview }}</view>
            <view v-if="pending" class="rule-row pending" hover-class="bc-press" @tap="showSale(pending.no)">
              <text class="bc-grow">{{ pending.name }} · {{ pending.payment === '核实中' ? '付款核实中' : '待付款' }}</text>
              <text class="accent">查看原单 ›</text>
            </view>
            <view class="section-title">{{ pending ? '等级权益' : upgrades.length ? '升级选择' : '当前权益' }}</view>
            <view v-if="!upgrades.length" class="muted">当前等级适用于之后的新订单，具体减免以项目结算为准。</view>
            <view v-for="l in choices" :key="l.rank" class="gold-band upgrade" :id="'level-' + l.rank"
              :hover-class="pending || l.quote.reason ? 'none' : 'gold-press'" @tap="chooseLevel(l)">
              <view class="seal"><image src="/static/care/member-crown.svg" /></view>
              <view class="bc-grow">
                <view class="name">{{ l.name }}</view>
                <view class="benefit">{{ discount(l) }}</view>
                <view v-if="l[m.basis]" class="condition">{{ amount ? '累计消费 ¥' + money(l.amount) : '有效服务满 ' + l.count + ' 次' }}自动升级</view>
              </view>
              <view v-if="!pending && l.quote.reason" class="offer-unavailable">暂不可购买</view>
              <view v-else-if="!pending" class="offer-price">
                <view>{{ l.quote.off ? '补差' : level.rank ? '升级' : '开通' }}</view>
                <text>¥{{ money(l.quote.amount) }} ›</text>
              </view>
            </view>
            <view v-if="upgrades.length" class="fine-print">仅享当前等级权益，升级后从新订单生效。减免以适用服务的结算结果为准。</view>
            <picker v-if="demoMode" class="simulate" :range="['切换次数或消费升级', '切换补差或全价']" @change="scenario">
              <view class="lab">开发预览 · 升级依据与计价 ›</view>
            </picker>
          </view>
        </template>
      </template>
      <template v-else>
      <view class="bc-hero">
        <view class="bc-between"
          ><view class="bc-head">{{ level.name }}</view
          ><text class="gold">永久有效</text></view
        >
        <view class="bc-sub"
          >{{ a.level.source }} ·
          {{
            level.rank
              ? '指定服务满' + money(level.minimum) + '元减' + money(level.off) + '元'
              : '可领取优惠券、使用积分和次卡'
          }}</view
        >
        <view class="progress"
          ><view :style="{ width: (next ? Math.min(100, (p[m.basis] * 100) / next[m.basis]) : 100) + '%' }"
        /></view>
        <view v-if="next"
          >距{{ next.name }}还差 {{ amount ? '¥' + money(delta) : delta + ' 次有效服务' }}</view
        ><view v-else>已达最高开放等级</view>
        <view class="bc-sub"
          >有效服务 {{ p.count }} 次　累计消费 ¥{{ money(p.amount) }} · 按{{
            amount ? '消费' : '次数'
          }}升级</view
        >
      </view>
      <view class="bc-alert bc-spaced" v-if="a.qualificationReview">{{ a.qualificationReview }}</view>
      <view class="bc-card" v-if="upgrades.length"
        ><view class="bc-title">升级选择</view>
        <view
          class="bc-row upgrade"
          v-for="l in upgrades"
          :key="l.rank"
          @tap="chooseLevel(l)"
        >
          <view class="bc-grow"
            ><view class="strong">{{ l.name }}</view>
            <view class="bc-note"
              >满{{ money(l.minimum) }}减{{ money(l.off) }} ·
              {{ amount ? '累计 ¥' + money(l.amount) : '服务满 ' + l.count + ' 次' }}可升级</view
            ></view
          >
          <text class="bc-link">{{ feeQuote(a, l.rank).reason || (m.mode + ' ¥' + money(feeQuote(a, l.rank).amount) + ' ›') }}</text></view
        >
      </view>
      <view class="bc-card"
        ><view class="bc-title">购买记录</view>
        <view class="bc-note" v-if="!purchases.length">暂无付费升级记录</view>
        <view
          class="bc-row sale"
          v-for="o in purchases"
          :key="o.no"
          @tap="go('benefits/purchase', { no: o.no })"
          >{{ o.name }} · {{ o.no }}<text>{{ o.status }}　¥{{ money(o.amount) }} ›</text></view
        >
      </view>
      <picker v-if="demoMode" :range="['切换次数或消费升级', '切换补差或全价']" @change="scenario"
        ><view class="lab">开发预览 · 升级依据与计价 ›</view></picker
      >
      </template>
    </template>
    <template v-else-if="tab === 'points'">
      <template v-if="secondAppearance">
        <view class="points-head">
          <view class="bc-between">
            <view class="bc-grow"><view>{{ a.points < 0 ? '待补积分' : '可用积分' }}</view><view class="balance">{{ Math.abs(a.points) }}</view></view>
            <view class="frozen">冻结中<view>{{ locked }} 分</view></view>
          </view>
          <view class="points-note">{{ a.points < 0 ? '新增或退回的积分优先补足欠分。' : '冻结时已扣减可用积分，抵扣时不再扣减。' }}</view>
        </view>
        <view class="ledger-tabs">
          <view v-for="(title,i) in ['变动明细','积分批次','即将到期']" :key="title" class="ledger-tab"
            :id="'points-' + i" :class="{chosen: filter === i}" hover-class="bc-press" @tap="filter = i">{{ title }}</view>
        </view>
        <template v-if="!filter">
          <view v-if="!entries.length" class="quiet">暂无积分变动</view>
          <view v-for="l in entries" :key="l.id" class="sheet movement">
            <view class="bc-between">
              <text class="name bc-grow">{{ l.type }}</text><text class="change" :class="{accent:l.amount > 0}">{{ l.quantity }}</text>
            </view>
            <view class="muted">{{ localTime(l.at) }} · {{ l.no }}</view>
            <view class="muted">{{ l.source ? '批次 ' + l.source + ' · ' : '' }}{{ l.balance }} 分</view>
            <view v-if="l.spent || l.offset" class="accent remark">{{ l.spent ? '由冻结积分抵扣，可用余额不变' : '其中 ' + l.offset + ' 分用于补欠' }}</view>
          </view>
        </template>
        <template v-else>
          <view v-if="!shownBatches.length" class="quiet">{{ filter === 2 ? '未来 30 天暂无可用积分到期' : '暂无可用或冻结的积分' }}</view>
          <view v-for="b in shownBatches" :key="b.id" class="sheet">
            <view class="bc-between"><text class="name">可用 {{ b.free }} 分</text><text>冻结 {{ b.locked }} 分</text></view>
            <view class="muted">{{ b.no }} · 批次 {{ b.id }}</view>
            <view class="muted" :class="{accent:expiresSoon(b)}">{{ b.expires ? localTime(b.expires) + ' 到期' : '长期有效' }}</view>
          </view>
        </template>
      </template>
      <template v-else>
      <view class="bc-hero"
        ><view>{{ a.points < 0 ? '待补积分' : '可用积分' }}</view
        ><view class="figure">{{ Math.abs(a.points) }}</view>
        <view class="bc-sub">已冻结 {{ locked }} 分 · 冻结时减少可用积分，抵扣时不再减。</view>
        <view v-if="a.points < 0" class="bc-sub">新增积分优先补足欠分。</view>
      </view>
      <view class="bc-card"
        ><view class="bc-title">积分批次</view>
        <view class="bc-row" v-for="b in batches" :key="b.id"
          ><view
            >{{ b.no }} · {{ until(b.expires) }}{{ b.expires ? ' 到期' : '' }}
            <view class="bc-note">批次 {{ b.id }} · 可用 {{ b.free }} · 冻结 {{ b.locked }}</view></view
          ><text v-if="b.expires > now && b.expires - now < day * 30" class="bc-bad">即将到期</text></view
        >
        <view v-if="!batches.length" class="bc-note"
          >暂无可用批次。服务正式完成或购卡到账后可获积分。</view
        ></view
      >
      <view class="bc-card"
        ><view class="bc-title">变动明细</view
        ><view v-if="!a.pointLog.length" class="bc-note">暂无积分流水</view>
        <view v-for="l in entries" :key="l.id" class="bc-row movement">
          <view class="bc-grow">
            <view class="bc-between">
              <text class="bc-grow">{{ l.type }} · {{ l.no }}</text>
              <text class="strong">{{ l.quantity }}</text>
            </view>
            <view class="bc-note">{{ localTime(l.at) }}{{ l.source ? ' · 批次 ' + l.source : '' }}</view>
            <view class="bc-note">{{ l.balance }} 分{{ l.offset ? ' · 补欠 ' + l.offset + ' 分' : '' }}</view>
          </view>
        </view>
      </view>
      </template>
    </template>
    <template v-else-if="tab === 'coupons'">
      <template v-if="secondAppearance">
        <view class="ledger-tabs">
          <view v-for="(title,i) in ['领券中心','我的券','已用或过期']" :key="title" class="ledger-tab" :id="'coupons-' + i"
            :class="{chosen:filter === i}" hover-class="bc-press" @tap="filter = i; expanded = ''">{{ title }}</view>
        </view>
        <view v-if="!tickets.length" class="quiet">{{ ['暂无可领活动','还没有可用或已占用的券','暂无已使用或已过期的券'][filter] }}</view>
        <template v-else>
          <view class="ticket-tip">{{ booking ? '账户可用' : '可用' }} {{ count }} 张 · 单笔限用一张，与会员减免二选一</view>
          <view v-for="c in tickets" :key="c.id" class="ticket" :class="{spent: filter === 2}">
            <view class="ticket-body">
              <view class="face">
                <view class="face-value">¥<text>{{ money(c.off) }}</text></view>
                <view>{{ c.minimum ? '满' + money(c.minimum) + '元' : '无门槛' }}</view>
              </view>
              <view class="bc-grow ticket-info">
                <view class="name">{{ c.name }}</view>
                <view v-if="c.scope" class="muted">{{ c.scope }}</view>
                <view class="muted">{{ c.period }}</view>
              </view>
              <view v-if="!filter && !c.reason" class="claim" :id="'claim-' + c.id" hover-class="gold-press" @tap="get(c)">领取</view>
              <view v-else class="ticket-state">{{ c.reason || '可使用' }}</view>
            </view>
            <view :id="'terms-' + c.id" class="ticket-fold" hover-class="bc-press" @tap="expanded = expanded === c.id ? '' : c.id">
              <text class="bc-grow">{{ c.combine ? '可与积分同用' : '不可叠加积分' }}{{ !filter ? ' · 每人限领 ' + c.limit + ' 张' : '' }}</text>
              <text>{{ expanded === c.id ? '收起' : '使用条件' }} {{ expanded === c.id ? '−' : '＋' }}</text>
            </view>
            <view v-if="expanded === c.id" class="ticket-detail">
              <view>{{ c.scope || c.name }}，按抵扣前售价核对门槛。抵扣不超过本单适用金额。</view>
              <view v-if="filter">券号 {{ c.id }}{{ c.held ? ' · 订单 ' + c.held : '' }}</view>
              <view v-else>领取截至 {{ localTime(c.until) }}</view>
            </view>
          </view>
        </template>
        <view v-if="booking" class="bc-bar"><view class="bc-primary bc-grow return-plan" hover-class="bc-press" @tap="back">返回结算选券</view></view>
      </template>
      <template v-else>
      <view class="bc-hero"
        ><view class="bc-head">可用 {{ count }} 张</view
        ><view class="bc-sub">单笔最多使用一张，优惠券与会员减免二选一</view></view
      >
      <view v-for="block in ['领券中心', '我的优惠券']" :key="block" class="bc-card"
        ><view class="bc-title">{{ block }}</view>
        <view class="bc-note" v-if="block === '我的优惠券' && !a.coupons.length">还没有领取优惠券</view>
        <view class="bc-row" v-for="c in block === '领券中心' ? m.activities : a.coupons" :key="c.id">
          <text class="bc-money">¥{{ money(c.off) }}</text
          ><view class="bc-grow"
            >{{ c.scope || c.name }}
            <view class="bc-note"
              >{{ c.minimum ? '满 ' + money(c.minimum) + ' 元' : '无门槛' }} ·
              {{ c.combine ? '可用积分' : '不能叠加积分'
              }}<view>{{
                c.activity ? '有效至 ' + until(c.expires) : '领取后 ' + c.validDays + ' 天有效'
              }}</view></view
            ></view
          >
          <view class="bc-line claim" v-if="!c.activity && !claimReason(a, c)" @tap="get(c)">领取</view>
          <text v-else class="bc-small">{{
            !c.activity
              ? claimReason(a, c)
              : c.used
                ? '已使用'
                : c.held
                  ? '已占用'
                  : c.expires <= now
                    ? '已过期'
                    : '可使用'
          }}</text>
        </view></view
      >
      </template>
    </template>
  </view>
</template>
<style scoped lang="scss">
@import "./benefits.scss";
.progress {
  margin: 20px 0 12px;
  height: 6px;
  background: #ffffff35;
  border-radius: 6px;
  overflow: hidden;
}
.progress view {
  height: 100%;
  background: #e4c487;
}
.movement .bc-note {
  margin: 3px 0 0;
  font-variant-numeric: tabular-nums;
}

.overview {
  display:block;
  .gap { margin-top:18rpx; color:#623719; }
  .track { margin:14rpx 0; height:8rpx; background:#fff9e8; border-radius:6rpx; overflow:hidden; }
  .track view { height:100%; background:#cc7123; }
  .stats,.source { font-size:max(12px,23rpx); }
  .stats { margin-top:10rpx; }
}
.upgrade {
  min-height:142rpx;
  .benefit { font-size:max(13px,25rpx); margin-top:5rpx; }
  .condition,.offer-price,.offer-unavailable { font-size:max(12px,22rpx); }
  .condition { margin-top:5rpx; }
  .offer-price { color:#8e4214; text-align:right; }
  .offer-price text { font-size:max(16px,31rpx); font-weight:650; }
  .offer-unavailable { max-width:5em; text-align:right; }
}
.ledger-tabs { display:flex; background:white; }
.ledger-tab {
  flex:1;
  min-height:max(44px,98rpx);
  display:flex;
  align-items:center;
  justify-content:center;
  font-size:max(13px,26rpx);
  color:var(--care-muted);
  border-bottom:4rpx solid transparent;
  &.chosen { color:#994812; border-color:var(--care-brand); font-weight:600; }
}
.quiet { text-align:center; padding:136rpx 20rpx; color:var(--care-muted); }
.sheet { margin-top:16rpx; background:white; padding:26rpx var(--member-edge); }
.sheet + .sheet { margin:0; border-top:1px solid var(--care-border); }
.sale .bc-between + .bc-between { margin-top:8rpx; }
.points-head {
  padding:34rpx var(--member-edge);
  color:#65300f;
  background:linear-gradient(115deg,#ffdfab,#ffcb9a);
  .balance { font-size:64rpx; font-weight:650; line-height:1.3; }
  .frozen { padding:0 6% 0 10%; border-left:1px solid #bc79465e; }
  .frozen view { font-weight:600; font-size:32rpx; margin-top:6rpx; }
  .points-note { font-size:max(12px,23rpx); margin-top:14rpx; }
}
.change { font-size:32rpx; font-weight:600; }
.remark { margin-top:8rpx; font-size:max(12px,23rpx); }
.ticket-tip { font-size:max(12px,23rpx); margin:26rpx var(--member-edge) 0; color:var(--care-muted); }
.ticket { background:white; margin:22rpx var(--care-gutter); border-radius:18rpx; overflow:hidden; }
.ticket-body { display:flex; align-items:center; padding-right:20rpx; gap:20rpx; }
.face {
  width:27%;
  flex:none;
  background:linear-gradient(120deg,#ffefd8,#ffe5c9);
  color:#a64d17;
  font-size:max(12px,23rpx);
  align-self:stretch;
  display:flex; flex-direction:column; align-items:center; justify-content:center;
  padding:18rpx 6rpx;
}
.face-value { font-size:28rpx; font-weight:600; }
.face-value text { font-size:max(23px,50rpx); margin-left:3rpx; }
.ticket-info { padding:24rpx 0; min-height:168rpx; }
.ticket-state { max-width:7.2em; flex:none; text-align:right; color:var(--care-link); font-size:max(12px,23rpx); }
.claim {
  display:flex; align-items:center; justify-content:center; min-height:44px;
  position:relative; min-width:60px; color:white; font-weight:600; z-index:0;
  &::before { content:''; position:absolute; inset:4px 0; background:linear-gradient(105deg,#ed781e,#d95212); border-radius:40rpx; z-index:-1; }
}
.ticket-fold {
  border-top:1px dashed #eadbcb;
  display:flex; align-items:center; gap:12rpx;
  min-height:44px;
  padding:0 22rpx;
  font-size:max(12px,23rpx); color:var(--care-muted);
}
.ticket-detail { color:var(--care-muted); line-height:1.6; padding:0 22rpx 22rpx; font-size:max(12px,23rpx); }
.spent .face { background:#f0efed; }
.spent .face,.spent .ticket-state { color:#706d69; }
@media(max-width:350px) {
  .ticket-body,.upgrade { gap:12rpx; }
  .upgrade { padding:18rpx; }
}
</style>
