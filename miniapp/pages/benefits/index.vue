<script setup>
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import {
  user as a,
  privatePage,
  go,
  market as m,
  refreshBenefits,
  toast,
  businessTime,
} from '@/store/local.js'
import { claimReason, claim, couponCount, progress, feeQuote, mine, ordered } from '@/utils/benefits.js'
import { money, localTime, day } from '@/utils/format.js'
import { pointEntry } from '@/utils/benefit-display.js'
import { demoMode } from '@/store/session.js'
const valid = privatePage(),
  tab = ref('member'),
  title = { member: '会员中心', points: '我的积分', coupons: '我的优惠券' }
onLoad((q) => {
  if (Object.keys(title).includes(q.tab)) tab.value = q.tab
})
onShow(refreshBenefits)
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
const count = computed(() => couponCount(a.value, now.value))
function get(c) {
  if (valid.value) toast(claim(a.value, c.id) || '已放入我的优惠券')
}
function scenario(e) {
  if (!valid.value || !demoMode) return
  if (+e.detail.value === 0) m.basis = amount.value ? 'count' : 'amount'
  else m.mode = m.mode === '补差' ? '全价' : '补差'
  refreshBenefits()
}
</script>
<template>
  <view v-if="valid" class="care-page bc care-equity">
    <view class="care-header"><custom-page-header inverse back :title="title[tab]" /></view>
    <template v-if="tab === 'member'">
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
          @tap="go('benefits/purchase', { rank: l.rank })"
        >
          <view class="bc-grow"
            ><view class="strong">{{ l.name }}</view>
            <view class="bc-note"
              >满{{ money(l.minimum) }}减{{ money(l.off) }} ·
              {{ amount ? '累计 ¥' + money(l.amount) : '服务满 ' + l.count + ' 次' }}可升级</view
            ></view
          >
          <text class="bc-link">{{ m.mode }} ¥{{ money(feeQuote(a, l.rank).amount) }} ›</text></view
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
    <template v-else-if="tab === 'points'">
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
    <template v-else-if="tab === 'coupons'">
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
</style>
