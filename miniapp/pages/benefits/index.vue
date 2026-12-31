<script setup>
import BenefitThird from './components/benefit_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed, ref } from 'vue'
import { money, localTime, day } from '@/utils/format.js'
// #ifdef PEIZHEN_PREVIEW
import { avatar, nickname } from '@/store/account.js'
import { catalog } from '@/store/catalog.js'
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
import { pointEntry, discount, couponState, couponPast } from '@/utils/benefit-display.js'
import { demoMode } from '@/store/session.js'
function useBenefits() { return { valid: privatePage() } }
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useBenefits } from './live.js'
import BenefitMore from './components/benefit_more.vue'
// #endif
const tab = ref('member')
const records = ref(false)
const title = { member: '会员中心', points: '我的积分', coupons: '我的优惠券' }
const { valid, status, failed, reload, account, member, area, pages, more, openHistory, fees, points, movements, lots,
  // #ifndef PEIZHEN_PREVIEW
  openPurchase,
  // #endif
  frozen, choice, selectFilter, expandedId, expand, countText, couponBlocks, scopeText,
  claiming, claimNotice, collect, retryResult, needsReview } = useBenefits({ tab, records })

// 仅在当前可见的券列表均未取到首屏时合并展示。部分失败和翻页沿用各栏的入口。
const couponPanel = computed(() => {
  // #ifndef PEIZHEN_PREVIEW
  if (!valid.value || tab.value !== 'coupons' || !couponBlocks.value.length) return ''
  const visible = couponBlocks.value.map(block => pages.value[block.key])
  if (visible.every(page => !page.loaded && (page.error || page.loading))) {
    return visible.some(page => page.loading) ? 'loading' : 'error'
  }
  // #endif
  return ''
})
// #ifndef PEIZHEN_PREVIEW
function retryCoupons() {
  for (const block of couponBlocks.value) {
    if (pages.value[block.key].error) more(block.key)
  }
}
// #endif

// 仅当当前可见列表全部读完且确实为空时才合并提示，保留分栏错误、分页和重试。
const emptyBenefit = computed(() => {
  // #ifndef PEIZHEN_PREVIEW
  if (!valid.value) return null
  const complete = key => {
    const page = pages.value[key]
    return page.loaded && !page.error && !page.loading && !page.cursor
  }
  if (tab.value === 'points') {
    const filtered = secondAppearance.value && choice.value !== 0
    if ((!secondAppearance.value || filtered) && (!complete('batches') || lots.value.length)) return null
    if (!filtered && (!complete('operations') || movements.value.length)) return null
    const title = filtered ? (choice.value === 2 ? '未来 30 天暂无可用积分到期' : '暂无可用或冻结的积分')
      : secondAppearance.value ? '暂无积分变动' : '暂无积分记录'
    return { art: 'points', title }
  }
  if (tab.value === 'coupons' && couponBlocks.value.every(block => complete(block.key) && !block.tickets.length)) {
    const title = secondAppearance.value ? ['暂无可领活动', '暂无可用优惠券', '暂无已用或过期的优惠券'][choice.value] : '暂无优惠券'
    return { art: 'ticket', title }
  }
  if (tab.value === 'member' && records.value && complete('fees') && !fees.value.length) {
    return { art: 'receipt', title: choice.value ? '暂无该状态的购买记录' : '暂无会员购买记录' }
  }
  // #endif
  return null
})

// #ifdef PEIZHEN_PREVIEW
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
const filter = ref(0)
const expanded = ref('')
const service = ref('')
const saleFilters = ['全部', '待付款', '已完成']
const history = computed(() => purchases.value.filter(o => !filter.value || o.status === saleFilters[filter.value]))
const pending = computed(() => purchases.value.find(o => o.status === '待付款'))
const badges = ['', '/static/care/member-silver.svg', '/static/care/member-gold.svg', '/static/care/member-diamond.svg']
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
// #endif
</script>
<template>
  <view v-if="valid" :class="{ 'care-empty-screen': !!emptyBenefit || !!couponPanel, 'care-safe-end': !!emptyBenefit || !!couponPanel, 'care-third': thirdAppearance, 'care-second': secondAppearance, 'member-center': secondAppearance && tab === 'member' && !records }" class="care-page bc care-equity">
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="secondAppearance && records ? '会员购买记录' : title[tab]" /></view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="records ? '会员购买记录' : title[tab]" /></view>
    <!-- #endif -->
    <template v-if="tab === 'member'">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <template v-if="secondAppearance">
        <template v-if="records">
          <view class="ledger-tabs">
            <view v-for="(name, i) in saleFilters" :key="name" class="ledger-tab" :class="{chosen: filter === i}"
              :id="'sale-' + i" hover-class="bc-press" @tap="filter = i">{{ name }}</view>
          </view>
          <view v-if="!history.length" class="quiet">{{ purchases.length ? '暂无该状态的购买记录' : '暂无会员购买记录' }}</view>
          <view v-for="o in history" :key="o.no" class="sheet sale" hover-class="bc-press" @tap="showSale(o.no)">
            <view class="bc-between"><text class="name bc-grow">{{ o.name }}</text><text class="sale-state" :class="{ accent: o.status === '待付款' }">{{ o.payment === '核实中' ? '查款中' : o.status }}<text class="chevron" /></text></view>
            <view class="bc-between"><text class="muted bc-grow">{{ o.created }} · {{ o.no }}</text><text class="sale-amount">¥{{ money(o.amount) }}</text></view>
          </view>
        </template>
        <template v-else>
          <view class="profile-head">
            <custom-account-avatar size="100rpx" disabled aria-hidden="true" :src="avatar" />
            <view class="bc-grow">
              <view class="profile-name">{{ nickname || '微信用户' }}</view>
              <view class="profile-level"><image src="/static/care/order-crown.svg" />{{ level.name }} · 永久有效</view>
            </view>
            <view class="records" hover-class="bc-press" @tap="openRecords">购买记录<text class="chevron" /></view>
          </view>
          <view class="overview">
            <view class="progress-banner">
              <image class="watermark" src="/static/care/member-crown.svg" />
              <view v-if="next" class="distance">
                距{{ next.name }}还差 <text>{{ amount ? '¥' + money(delta) : delta }}</text>{{ amount ? '' : ' 次有效服务' }}
              </view>
              <view v-else class="distance">{{ upgrades.length ? '暂无自动升级条件' : '已达最高开放等级' }}</view>
              <view v-if="next" class="track"><view :style="{width: Math.min(100, p[m.basis] * 100 / next[m.basis]) + '%'}" /></view>
              <view class="stats">有效服务 {{ p.count }} 次　累计消费 ¥{{ money(p.amount) }}</view>
            </view>
            <view class="entitlement">
              <text class="bc-grow">{{ level.rank ? discount(level) : '当前等级暂无服务减免' }}</text>
              <text class="source">{{ a.level.source === '注册' ? '注册获得' : a.level.source }}</text>
            </view>
          </view>
          <view v-if="a.qualificationReview" class="bc-alert">{{ a.qualificationReview }}</view>
          <view v-if="pending" class="rule-row pending" hover-class="bc-press" @tap="showSale(pending.no)">
            <text class="bc-grow">{{ pending.name }} · {{ pending.payment === '核实中' ? '付款核实中' : '待付款' }}</text>
            <text class="accent">查看原单 ›</text>
          </view>
          <view v-if="upgrades.length" class="tiers">
            <view class="tiers-title">{{ pending ? '等级权益' : '升级会员' }}</view>
            <view v-for="l in choices" :key="l.rank" class="upgrade" :id="'level-' + l.rank"
              :hover-class="pending || l.quote.reason ? 'none' : 'bc-press'" @tap="chooseLevel(l)">
              <image class="tier-icon" :src="badges[l.rank] || '/static/care/order-crown.svg'" />
              <view class="bc-grow">
                <view class="name">{{ l.name }}</view>
                <view class="benefit">{{ discount(l) }}</view>
                <view v-if="l[m.basis]" class="condition">{{ amount ? '消费满 ¥' + money(l.amount) : '有效服务满 ' + l.count + ' 次' }}自动升级</view>
              </view>
              <view v-if="!pending && l.quote.reason" class="offer-unavailable">暂不可购买</view>
              <view v-else-if="!pending" class="offer-price">
                <view><text>¥</text>{{ money(l.quote.amount) }}</view>
                <text class="buy-label">{{ l.quote.off ? '补差升级' : level.rank ? '直接升级' : '直接开通' }}</text>
              </view>
            </view>
          </view>
          <view class="policy-note">仅享当前等级权益，升级后从新订单生效。</view>
          <picker v-if="demoMode" class="simulate" :range="['切换次数或消费升级', '切换补差或全价']" @change="scenario">
            <view class="lab">开发预览 · 升级依据与计价 ›</view>
          </picker>
        </template>
      </template>
      <template v-else>
      <benefit-third v-if="thirdAppearance" :tab="tab" :title="level.name"
        :subtitle="a.level.source + ' · ' + (level.rank ? '指定服务满' + money(level.minimum) + '元减' + money(level.off) + '元' : '可领取优惠券、使用积分和次卡')"
        :percent="next ? Math.min(100, p[m.basis] * 100 / next[m.basis]) : 100"
        :progress-text="next ? '距' + next.name + '还差 ' + (amount ? '¥' + money(delta) : delta + ' 次有效服务') : '已达最高开放等级'"
        :detail="'有效服务 ' + p.count + ' 次 · 累计消费 ¥' + money(p.amount) + ' · 按' + (amount ? '消费' : '次数') + '升级'" />
      <view v-else class="bc-hero">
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
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <template v-if="member && !records">
        <template v-if="secondAppearance">
          <view class="profile-head">
            <custom-account-avatar size="100rpx" disabled aria-hidden="true" :src="account.avatar" />
            <view class="bc-grow">
              <view class="profile-name">{{ account.name }}</view>
              <view class="profile-level"><image src="/static/care/order-crown.svg" />{{ member.name }} · 永久有效</view>
            </view>
            <view class="records" hover-class="bc-press" @tap="openHistory">购买记录<text class="chevron" /></view>
          </view>
          <view class="overview">
            <view class="progress-banner">
              <image class="watermark" src="/static/care/member-crown.svg" />
              <view class="distance">{{ member.distance }}</view>
              <view v-if="member.percent !== null" class="track"><view :style="{ width: member.percent + '%' }" /></view>
              <view class="stats">{{ member.stats }}</view>
            </view>
            <view class="entitlement"><text class="bc-grow">仅享当前等级权益</text><text class="source">{{ member.source }}</text></view>
          </view>
        </template>
        <benefit-third v-else-if="thirdAppearance" :tab="tab" :title="member.name" :subtitle="member.source"
          :percent="member.percent" :progress-text="member.distance" :detail="member.stats" />
        <view v-else class="bc-hero">
          <view class="bc-between"><view class="bc-head">{{ member.name }}</view><text class="gold">永久有效</text></view>
          <view class="bc-sub">{{ member.source }}</view>
          <view v-if="member.percent !== null" class="progress"><view :style="{ width: member.percent + '%' }" /></view>
          <view>{{ member.distance }}</view>
          <view class="bc-sub">{{ member.stats }}</view>
        </view>
        <view :class="secondAppearance ? 'tiers' : 'bc-card'">
          <view :class="secondAppearance ? 'tiers-title' : 'bc-title'">等级权益</view>
          <view v-if="area" class="bc-note">{{ area.path }} · 按单次服务金额核对</view>
          <view v-for="item in pages.services.items" :key="item.id" class="bc-row">
            <text class="bc-grow">{{ item.name }}</text>
            <text>满 {{ money(item.minimum) }} 元减 {{ money(item.discount) }} 元</text>
          </view>
          <benefit-more :page="pages.services" @more="more('services')"
            :empty="pages.services.items.length ? '' : area ? '当前地区暂无适用项目' : '请先在首页确认服务地区'" />
        </view>
        <view v-if="member.offers.length" :class="secondAppearance ? 'tiers' : 'bc-card'">
          <view :class="secondAppearance ? 'tiers-title' : 'bc-title'">升级方案</view>
          <view class="bc-row upgrade" v-for="offer in member.offers" :key="offer.key">
            <view class="bc-grow"><view class="strong">{{ offer.title }}</view><view class="bc-note">{{ offer.terms }}</view></view>
            <text class="bc-money">{{ offer.due }}</text>
          </view>
          <view class="bc-primary" aria-role="button" hover-class="bc-press" @tap="openPurchase()">选购会员</view>
        </view>
      </template>
      <view v-if="records || !secondAppearance" :class="emptyBenefit ? 'care-empty-slot' : secondAppearance ? '' : 'bc-card'">
        <view v-if="secondAppearance" class="ledger-tabs">
          <view v-for="(label, i) in ['全部', '待付款', '已完成']" :key="label" class="ledger-tab" :class="{chosen: choice === i}"
            hover-class="bc-press" @tap="selectFilter(i)">{{ label }}</view>
        </view>
        <view v-else-if="!records" class="bc-title">购买记录</view>
        <view v-for="order in fees" :key="order.id" :class="secondAppearance ? 'sheet sale' : 'bc-row sale'"
          hover-class="bc-press" @tap="expand('fees', order.id)">
          <view class="bc-grow">
            <view class="bc-between"><text class="strong bc-grow">{{ order.title }}</text>
              <text class="sale-state">{{ order.status }}<text class="chevron" :class="{ down: expandedId === order.id }" /></text></view>
            <view class="bc-between"><text class="bc-note bc-grow">{{ order.created }} · {{ order.number }}</text><text>{{ order.due }}</text></view>
            <view v-if="expandedId === order.id" class="bc-note">
              <view>{{ order.pricing }}</view><view>{{ order.paid }} · {{ order.refund }}</view>
              <view v-if="order.action" class="bc-line" aria-role="button" hover-class="bc-press" @tap.stop="openPurchase(order.id)">{{ order.action }}</view>
            </view>
          </view>
        </view>
        <custom-page-status v-if="emptyBenefit" class="care-empty-panel" fill theme-class="care-state" kind="empty"
          :art="emptyBenefit.art" :title="emptyBenefit.title" />
        <benefit-more v-else :page="pages.fees" @more="more('fees')" :empty="fees.length ? '' : '暂无相应的会员购买记录'" />
      </view>
      <!-- #endif -->
    </template>
    <template v-else-if="tab === 'points'">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <template v-if="secondAppearance">
        <view class="points-head">
          <view class="points-col">
            <view>{{ a.points < 0 ? '待补积分' : '可用积分' }}</view>
            <view class="balance">{{ Math.abs(a.points) }}<text>分</text></view>
          </view>
          <view class="points-col frozen">
            <view>冻结中</view>
            <view class="balance">{{ locked }}<text>分</text></view>
          </view>
        </view>
        <view v-if="a.points < 0" class="bc-alert">新增或退回的积分优先补足欠分。</view>
        <view class="ledger-tabs">
          <view v-for="(title,i) in ['变动明细','积分批次','即将到期']" :key="title" class="ledger-tab"
            :id="'points-' + i" :class="{chosen: filter === i}" hover-class="bc-press" @tap="filter = i; expanded = ''">{{ title }}</view>
        </view>
        <template v-if="!filter">
          <view v-if="!entries.length" class="quiet">暂无积分变动</view>
          <view v-for="(l,i) in entries" :key="l.id" class="movement sheet">
            <view class="entry" :id="'movement-' + i" :aria-expanded="expanded === l.id"
              hover-class="bc-press" @tap="expanded = expanded === l.id ? '' : l.id">
              <view class="ledger-icon" :class="{locked:l.type === '冻结'}">
                <image :src="l.spent ? '/static/care/member-used.svg' : l.type === '冻结' ? '/static/care/member-lock.svg' : '/static/care/order-points.svg'" />
              </view>
              <view class="bc-grow">
                <view class="name">{{ l.spent ? '冻结转抵扣' : l.type }}</view>
                <view class="muted">{{ localTime(l.at) }}</view>
              </view>
              <view class="movement-value">
                <view :class="{accent:l.amount > 0, settled:l.spent}">{{ l.spent ? l.quantity : l.quantity + ' 分' }}</view>
                <view class="muted">{{ l.balance }} 分</view>
              </view>
              <text class="chevron" :class="{down:expanded === l.id}" />
            </view>
            <view v-if="expanded === l.id" class="entry-details">
              <view v-if="l.no">来源或去向　{{ l.no }}</view>
              <view v-if="l.source">积分批次　{{ l.source }}</view>
              <view v-if="l.spent">已从冻结积分抵扣，可用余额不变。</view>
              <view v-else-if="l.type === '冻结'">已从可用积分转入冻结，支付时不再扣减。</view>
              <view v-if="l.offset">其中 {{ l.offset }} 分用于补欠。</view>
            </view>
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
      <benefit-third v-if="thirdAppearance" :tab="tab" :title="(a.points < 0 ? '待补积分 ' : '可用积分 ') + Math.abs(a.points)"
        :subtitle="'已冻结 ' + locked + ' 分 · 冻结时减少可用积分，抵扣时不再减。'"
        :detail="a.points < 0 ? '新增积分优先补足欠分。' : ''" />
      <view v-else class="bc-hero"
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
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <template v-if="secondAppearance">
        <view class="points-head">
          <view class="points-col"><view>可用积分</view><view class="balance">{{ points }}<text>分</text></view></view>
          <view class="points-col frozen"><view>冻结中</view>
            <view v-if="frozen !== null" class="balance">{{ frozen }}<text>分</text></view>
            <view v-else class="muted">详见积分批次</view>
          </view>
        </view>
        <view class="ledger-tabs">
          <view v-for="(label, i) in ['变动明细','积分批次','即将到期']" :key="label" class="ledger-tab"
            :class="{chosen: choice === i}" hover-class="bc-press" @tap="selectFilter(i)">{{ label }}</view>
        </view>
      </template>
      <benefit-third v-else-if="thirdAppearance" :tab="tab" :title="'可用积分 ' + points"
        :subtitle="frozen === null ? '冻结积分详见批次' : '已冻结 ' + frozen + ' 分'" detail="冻结时减少可用积分，抵扣时不再减。" />
      <view v-else class="bc-hero">
        <view>可用积分</view><view class="figure">{{ points }}</view>
        <view class="bc-sub">{{ frozen === null ? '冻结积分详见批次' : '已冻结 ' + frozen + ' 分' }} · 冻结时减少可用积分，抵扣时不再减。</view>
      </view>
      <custom-page-status v-if="emptyBenefit" class="care-empty-panel" fill theme-class="care-state" kind="empty"
        :art="emptyBenefit.art" :title="emptyBenefit.title" />
      <view v-else-if="!secondAppearance || choice" :class="secondAppearance ? '' : 'bc-card'">
        <view v-if="!secondAppearance" class="bc-title">积分批次</view>
        <view v-for="lot in lots" :key="lot.id" :class="secondAppearance ? 'sheet' : 'bc-row'">
          <view class="bc-grow">
            <view class="bc-between"><text>可用 {{ lot.available }} 分</text><text>冻结 {{ lot.held }} 分</text></view>
            <view class="bc-note">{{ lot.name }} · {{ lot.at }}</view>
            <view :class="lot.soon ? 'bc-bad' : 'bc-note'">{{ lot.period }}{{ lot.soon ? ' · 即将到期' : '' }}</view>
          </view>
        </view>
        <benefit-more :page="pages.batches" @more="more('batches')"
          :empty="lots.length ? '' : choice === 2 ? '未来 30 天暂无可用积分到期' : '暂无可用或冻结的积分'" />
      </view>
      <view v-if="!emptyBenefit && (!secondAppearance || choice === 0)" :class="secondAppearance ? '' : 'bc-card'">
        <view v-if="!secondAppearance" class="bc-title">变动明细</view>
        <view v-for="entry in movements" :key="entry.id" :class="secondAppearance ? 'movement sheet' : 'bc-row movement'">
          <view class="bc-grow" :class="{entry:secondAppearance}" @tap="secondAppearance && expand('operations', entry.id)">
            <view v-if="secondAppearance" class="ledger-icon" :class="{locked:entry.kind === 'hold'}">
              <image :src="entry.kind === 'spend' ? '/static/care/member-used.svg' : entry.kind === 'hold' ? '/static/care/member-lock.svg' : '/static/care/order-points.svg'" />
            </view>
            <view class="bc-grow">
              <view class="bc-between"><text>{{ entry.name }}</text><text class="strong">{{ entry.amount }} 分</text></view>
              <view class="bc-note">{{ entry.at }}</view>
              <view v-if="!secondAppearance || expandedId === entry.id" class="bc-note">
                {{ entry.change }}<view v-if="entry.note">{{ entry.note }}</view>
              </view>
            </view>
            <text v-if="secondAppearance" class="chevron" :class="{down:expandedId === entry.id}" />
          </view>
        </view>
        <benefit-more :page="pages.operations" @more="more('operations')" :empty="movements.length ? '' : '暂无积分变动'" />
      </view>
      <!-- #endif -->
    </template>
    <template v-else-if="tab === 'coupons'">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <template v-if="secondAppearance">
        <view class="ledger-tabs">
          <view v-for="(title,i) in ['领券中心','我的券','已用或过期']" :key="title" class="ledger-tab" :id="'coupons-' + i"
            :class="{chosen:filter === i}" hover-class="bc-press" @tap="filter = i; expanded = ''">{{ title }}</view>
        </view>
        <view v-if="!tickets.length" class="quiet">{{ ['暂无可领活动','还没有可用或已占用的券','暂无已使用或已过期的券'][filter] }}</view>
        <template v-else>
          <view class="ticket-tip"><text>我的可用券 {{ count }} 张</text><text>每单限一张，与会员减免二选一</text></view>
          <view v-for="c in tickets" :key="c.id" class="ticket" :class="{spent: filter === 2}">
            <view class="ticket-body">
              <view class="face">
                <view class="face-value">¥<text>{{ money(c.off) }}</text></view>
                <view>{{ c.minimum ? '满' + money(c.minimum) + '元' : '无门槛' }}</view>
              </view>
              <view class="bc-grow ticket-info">
                <view class="name">{{ c.name }}</view>
                <view v-if="c.scope" class="muted">{{ c.scope }}</view>
                <view class="validity">{{ c.period }}</view>
              </view>
            </view>
            <view class="ticket-foot">
              <view :id="'terms-' + c.id" class="ticket-fold bc-grow" :aria-expanded="expanded === c.id"
                hover-class="bc-press" @tap="expanded = expanded === c.id ? '' : c.id">
                <view class="bc-grow">{{ c.combine ? '可与积分同用' : '不可叠加积分' }}{{ !filter ? ' · 限领 ' + c.limit + ' 张' : '' }}</view>
                <text class="conditions">{{ expanded === c.id ? '收起' : '使用条件' }}<text class="chevron down" :class="{up:expanded === c.id}"/></text>
              </view>
              <view v-if="!filter && !c.reason" class="claim" :id="'claim-' + c.id" hover-class="gold-press" @tap="get(c)">领取</view>
              <view v-else class="ticket-state">{{ c.reason || '可使用' }}</view>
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
      <benefit-third v-if="thirdAppearance" :tab="tab" :title="'可用 ' + count + ' 张'"
        subtitle="单笔最多使用一张，优惠券与会员减免二选一" />
      <view v-else class="bc-hero"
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
          <template v-if="!c.activity && !claimReason(a, c)">
            <view v-if="thirdAppearance" class="coupon-claim" aria-role="button" hover-class="bc-press"
              @tap.stop="get(c)"><text>领取</text></view>
            <view v-else class="bc-line claim" @tap="get(c)">领取</view>
          </template>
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
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <template v-if="secondAppearance">
        <view class="ledger-tabs">
          <view v-for="(label, i) in ['领券中心','我的券','已用或过期']" :key="label" class="ledger-tab"
            :class="{chosen:choice === i}" hover-class="bc-press" @tap="selectFilter(i)">{{ label }}</view>
        </view>
        <view class="ticket-tip"><text>{{ countText }}</text><text>每单限一张，与会员减免二选一</text></view>
      </template>
      <benefit-third v-else-if="thirdAppearance" :tab="tab" :title="countText" subtitle="单笔最多使用一张，优惠券与会员减免二选一" />
      <view v-else class="bc-hero">
        <view class="bc-head">{{ countText }}</view><view class="bc-sub">单笔最多使用一张，优惠券与会员减免二选一</view>
      </view>
      <view v-if="claimNotice" class="bc-alert bc-spaced" role="alert">
        {{ claimNotice }}
        <view v-if="needsReview && !claiming" class="bc-row bc-link" @tap="retryResult">重新核对领取结果 ›</view>
      </view>
      <custom-page-status v-if="emptyBenefit" class="care-empty-panel" fill theme-class="care-state" kind="empty"
        :art="emptyBenefit.art" :title="emptyBenefit.title" />
      <custom-page-status v-else-if="couponPanel" class="care-empty-panel" fill theme-class="care-state"
        :kind="couponPanel" :title="couponPanel === 'error' ? '优惠券加载失败' : '正在加载优惠券…'"
        :primary="couponPanel === 'error' ? '重新加载' : ''" @primary="retryCoupons" />
      <view v-for="block in emptyBenefit || couponPanel ? [] : couponBlocks" :key="block.key" :class="secondAppearance ? '' : 'bc-card'">
        <view v-if="!secondAppearance" class="bc-title">{{ block.title }}</view>
        <view v-for="ticket in block.tickets" :key="ticket.id" :class="secondAppearance ? 'ticket' : 'bc-row'">
          <view class="bc-grow">
            <view :class="secondAppearance ? 'ticket-body' : 'bc-between'">
              <view :class="secondAppearance ? 'face' : 'bc-money'">
                <view :class="{ 'face-value': secondAppearance }">¥<text>{{ ticket.discount }}</text></view>
                <view class="bc-note">{{ ticket.threshold }}</view>
              </view>
              <view class="bc-grow ticket-info">
                <view class="name">{{ ticket.name }}</view>
                <view class="bc-note">{{ ticket.scope }}{{ secondAppearance && !block.owned ? '' : ' · ' + ticket.points }}</view>
                <view class="bc-note">{{ ticket.period }}</view>
                <view v-if="ticket.claimPeriod" class="bc-note">{{ ticket.claimPeriod }}</view>
                <view v-if="ticket.names" class="bc-note">{{ ticket.names }}</view>
              </view>
              <template v-if="!secondAppearance && !block.owned && ticket.action">
                <view v-if="thirdAppearance" class="coupon-claim" aria-role="button" hover-class="bc-press"
                  @tap.stop="collect(ticket.id, ticket.version, ticket.visit)"><text>{{ ticket.action }}</text></view>
                <view v-else class="bc-line" aria-role="button" hover-class="bc-press" @tap="collect(ticket.id, ticket.version, ticket.visit)">{{ ticket.action }}</view>
              </template>
            </view>
            <view v-if="secondAppearance && !block.owned" class="ticket-foot">
              <view class="ticket-fold bc-grow">{{ ticket.points }}</view>
              <view v-if="ticket.action" class="claim" hover-class="gold-press"
                @tap="collect(ticket.id, ticket.version, ticket.visit)">{{ ticket.action }}</view>
            </view>
            <view v-if="block.owned" :class="secondAppearance ? 'ticket-foot' : 'bc-between'" @tap="expand('owned', ticket.id)">
              <view class="ticket-fold bc-grow bc-link">{{ expandedId === ticket.id ? '收起' : '使用条件' }} ›</view>
              <text class="ticket-state">{{ ticket.status }}</text>
            </view>
            <view v-if="block.owned && expandedId === ticket.id" :class="secondAppearance ? 'ticket-detail' : 'bc-note'">
              {{ scopeText }}
            </view>
          </view>
        </view>
        <benefit-more :page="pages[block.key]" @more="more(block.key)"
          :empty="block.tickets.length ? '' : block.owned ? '暂无相应优惠券' : '暂无可领活动'" />
      </view>
      <!-- #endif -->
    </template>
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <custom-page-status v-else-if="thirdAppearance" theme-class="entry-third" kind="empty" title="当前页面已失效"
    description="登录账号或身份已变化，请从首页重新进入。" primary="返回首页" @primary="go('index/index', {}, true)" />
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-else class="care-page bc care-equity care-empty-screen care-safe-end" :class="{ 'care-third': thirdAppearance, 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="records ? '会员购买记录' : title[tab]" /></view>
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" :kind="failed ? 'error' : 'page'" :title="status" :primary="failed ? '重新加载' : ''" @primary="reload" />
  </view>
  <!-- #endif -->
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

.member-center {
  background:linear-gradient(#fff4e8 0,#fff9f3 260rpx,#f6f6f6 510rpx);
  --avatar-bg:#ffe4c1;
  --avatar-ink:#cd7835;
}
.profile-head,.upgrade,.entitlement,.entry,.points-head,.ticket-body,.ticket-fold,.ticket-foot {
  display:flex;
  align-items:center;
}
.profile-head {
  gap:20rpx;
  padding:34rpx 34rpx 30rpx;
  .profile-name { color:#312720; font-size:max(18px,36rpx); font-weight:650; }
  .profile-level { display:flex; align-items:center; margin-top:8rpx; font-size:max(12px,24rpx); color:#885626; }
  .profile-level image { width:30rpx; height:30rpx; margin-right:8rpx; }
}
.records,.sale-state { display:flex; align-items:center; font-size:max(13px,25rpx); color:#766252; }
.records { min-height:44px; }
.overview,.tiers,.pending { margin:0 var(--care-gutter); border-radius:24rpx; background:white; overflow:hidden; }
.progress-banner {
  position:relative;
  color:#67431e;
  background:linear-gradient(110deg,#fff1c9,#ffe2ba 68%,#ffdaae);
  padding:24rpx 32rpx 26rpx;
  .watermark { position:absolute; top:19rpx; right:24rpx; width:114rpx; height:112rpx; transform:rotate(12deg); opacity:.55; }
  .distance { position:relative; padding-right:96rpx; font-size:max(15px,30rpx); font-weight:600; }
  .distance text { color:var(--care-price, #c0440a); font-size:max(22px,46rpx); }
  .track { margin:17rpx 115rpx 14rpx 0; height:9rpx; background:#fff9ee; border-radius:8rpx; overflow:hidden; }
  .track view { height:100%; background:var(--care-brand); border-radius:inherit; }
  .stats { font-size:max(12px,24rpx); position:relative; margin-top:16rpx; color:#886033; }
}
.entitlement { padding:22rpx 32rpx; font-size:max(13px,26rpx); gap:12rpx; }
.source { font-size:max(12px,23rpx); color:var(--care-muted); }
.pending { margin-top:18rpx; min-height:48px; color:#784219; }
.tiers { margin-top:var(--care-gutter); padding:0 30rpx; }
.tiers-title { padding:28rpx 0 0; font-size:max(17px,34rpx); font-weight:650; }
.upgrade {
  gap:18rpx;
  padding:29rpx 0;
  .tier-icon { flex:none; width:68rpx; height:68rpx; align-self:flex-start; margin-top:5rpx; }
  .benefit { font-size:max(13px,26rpx); margin-top:8rpx; color:#554439; }
  .condition,.offer-unavailable { font-size:max(12px,23rpx); color:var(--care-muted); }
  .condition { margin-top:6rpx; }
  .offer-price { color:var(--care-link); text-align:center; min-width:136rpx; font-size:max(18px,37rpx); font-weight:650; }
  .offer-price text { font-size:max(13px,25rpx); }
  .buy-label { display:block; padding:8rpx 15rpx; margin-top:8rpx; background:#fff1e6; border-radius:40rpx; font-weight:550; }
  .offer-unavailable { max-width:5em; }
}
.upgrade + .upgrade { border-top:1px solid var(--care-border); }
.policy-note { font-size:max(12px,24rpx); text-align:center; color:var(--care-muted); padding:28rpx 16rpx; }
.simulate { margin:20rpx var(--care-gutter) 0; border-top:1px solid var(--care-border); }
.ledger-tabs { display:flex; background:white; }
.ledger-tab {
  flex:1;
  min-height:max(44px,98rpx);
  display:flex;
  align-items:center;
  justify-content:center;
  font-size:max(14px,27rpx);
  color:var(--care-muted);
  border-bottom:4rpx solid transparent;
  &.chosen { color:var(--care-link, #ad390a); border-color:var(--care-accent, #ef792b); font-weight:600; }
}
.quiet { text-align:center; padding:136rpx 20rpx; color:var(--care-muted); }
.sheet { margin-top:16rpx; background:white; padding:28rpx var(--member-edge); }
.sheet + .sheet { margin:0; border-top:1px solid var(--care-border); }
.sale .bc-between + .bc-between { margin-top:10rpx; }
.sale-amount { font-weight:600; font-size:32rpx; }
.points-head {
  padding:40rpx 0 42rpx;
  background:linear-gradient(110deg,#fff8ea,#ffeedb);
  color:#775133;
  font-size:max(13px,26rpx);
  .points-col { width:50%; text-align:center; }
  .balance { margin-top:8rpx; font-size:max(28px,60rpx); font-weight:650; color:var(--care-price, #c0440a); line-height:1.15; }
  .balance text { font-size:max(13px,25rpx); margin-left:7rpx; font-weight:500; }
  .frozen { border-left:1px solid #efd8bd; }
  .frozen .balance { color:#513824; }
}
.sheet.movement { padding-top:0; padding-bottom:0; }
.entry {
  gap:20rpx;
  padding:30rpx 0;
  .muted { margin-top:8rpx; font-weight:400; }
  .chevron { margin:0 6rpx 0 0; border-color:#a8a39f; }
}
.ledger-icon {
  flex:none; display:flex; align-items:center; justify-content:center;
  width:72rpx; height:72rpx; border-radius:50%; background:#fff3df;
  image { width:42rpx; height:42rpx; }
  &.locked { background:#edf3fb; }
}
.movement-value {
  text-align:right;
  font-size:max(16px,33rpx); font-weight:600;
  .settled { font-size:max(14px,28rpx); color:#79552f; font-weight:500; }
}
.entry-details { padding:20rpx 24rpx; margin-bottom:26rpx; background:#faf8f5; border-radius:12rpx; font-size:max(13px,24rpx); line-height:1.9; color:#685849; }
.ticket-tip {
  display:flex; align-items:center; justify-content:space-between; flex-wrap:wrap; gap:8rpx;
  font-size:max(12px,23rpx); margin:26rpx var(--member-edge) 0; color:var(--care-muted);
  text:first-child { color:var(--care-text); font-weight:550; }
}
.ticket {
  background:white; margin:var(--care-gutter); border-radius:18rpx;
  --ticket-ink:var(--care-price, #c0440a); --ticket-edge:#f4cea4; --ticket-paper:#fff5e8;
}
.ticket-body {
  position:relative; gap:26rpx; padding-right:20rpx;
  &::before,&::after {
    content:''; position:absolute; bottom:-12rpx; width:24rpx; height:24rpx;
    border-radius:50%; background:var(--care-background);
  }
  &::before { left:-12rpx; }
  &::after { right:-12rpx; }
}
.face {
  width:28%; flex:none; align-self:stretch; text-align:center;
  display:flex; flex-direction:column; align-items:center; justify-content:center;
  background:var(--ticket-paper); color:var(--ticket-ink); border-radius:18rpx 0 0 0;
  font-size:max(12px,24rpx); padding:20rpx 6rpx;
}
.face-value { font-size:max(16px,30rpx); font-weight:600; margin-bottom:4rpx; }
.face-value text { font-size:max(28px,62rpx); line-height:1.18; margin-left:3rpx; }
.ticket-info {
  padding:24rpx 0;
  .name { line-height:1.4; font-size:max(16px,31rpx); }
  .validity { font-size:max(12px,23rpx); color:#796957; margin-top:6rpx; }
}
.ticket-foot { margin:0 24rpx; gap:22rpx; border-top:1px dashed var(--ticket-edge); }
.ticket-fold,.ticket-state { font-size:max(12px,23rpx); line-height:1.45; color:#736d66; }
.ticket-fold { min-height:max(44px,94rpx); gap:10rpx; }
.conditions { color:#755331; flex:none; padding-right:4rpx; }
.ticket-state { max-width:7.3em; text-align:right; font-weight:500; }
.claim {
  position:relative; display:flex; align-items:center; justify-content:center;
  min-height:44px; min-width:max(60px,132rpx); color:white; font-size:max(14px,27rpx); font-weight:550; z-index:0;
  &::before { content:''; position:absolute; z-index:-1; inset:7px 0; background:var(--care-cta, linear-gradient(180deg,#cc4f0d,#b94208)); box-shadow:var(--care-cta-shadow, none); border-radius:40rpx; }
}
.ticket-detail { color:#655849; line-height:1.75; padding:0 26rpx 24rpx; font-size:max(12px,24rpx); }
.spent { --ticket-paper:#efefef; --ticket-edge:#ddd; --ticket-ink:#827970; }
.spent .name { color:#776f68; }
@media(max-width:350px) {
  .tiers { padding:0 20rpx; }
  .upgrade,.entry { gap:12rpx; }
  .upgrade .tier-icon { width:55rpx; height:55rpx; }
  .ticket-body { gap:18rpx; }
  .ticket-foot { margin:0 20rpx; }
  .ticket-fold { display:block; padding:12rpx 0; }
  .conditions { display:block; margin-top:4rpx; }
}
.care-third .bc-row .bc-money { font-size:17px; }
.care-third .upgrade { gap:16rpx; align-items:center; }
.coupon-claim { flex:none; display:flex; align-items:center; justify-content:center; min-height:44px; }
.coupon-claim text { background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); border-radius:22px; padding:7px 16px; color:white; font-size:14px; font-weight:500; }
</style>
