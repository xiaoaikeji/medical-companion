<script setup>
defineOptions({ options: { virtualHost: true, styleIsolation: 'apply-shared' } })

const props = defineProps({
  secondAppearance: Boolean,
  thirdAppearance: Boolean,
  canView: Boolean,
  loading: Boolean,
  failed: Boolean,
  blockedReason: String,
  statusTitle: String,
  statusDescription: String,
  canRetry: Boolean,
  busy: Boolean,
  ownerSummary: Object,
  check: Object,
  previewView: Object,
  previewing: Boolean,
  confirming: Boolean,
  selectedCouponIds: Array,
  pointsChecked: Boolean,
  canPreview: Boolean,
  canConfirmNow: Boolean,
  selectionHint: String,
  notice: String,
  noticeTone: String,
})

const emit = defineEmits(['refresh', 'preview', 'toggle-coupon', 'toggle-points', 'toggle-all', 'confirm'])

function isCouponSelected(id) {
  return Array.isArray(props.selectedCouponIds) && props.selectedCouponIds.includes(id)
}
</script>

<template>
  <view
    class="lc-wrap"
    :class="{
      'lc-second': secondAppearance,
      'lc-third': thirdAppearance,
      'lc-first': !secondAppearance && !thirdAppearance,
    }"
  >
    <custom-page-status
      v-if="!canView"
      compact
      theme-class="care-state"
      :kind="loading ? 'loading' : blockedReason ? 'lock' : 'error'"
      :title="statusTitle"
      :description="statusDescription"
      :primary="canRetry ? '重新检查' : ''"
      @primary="emit('refresh')"
    />

    <template v-else-if="check && ownerSummary">
      <view class="lc-hero" :class="'lc-hero-' + check.tone">
        <view class="lc-hero-top">
          <text class="lc-pill" :class="'lc-pill-' + check.tone">{{ check.badge }}</text>
        </view>
        <view class="bc-head lc-headline">{{ check.headline }}</view>
        <view class="lc-hero-summary">{{ check.summary }}</view>
        <view class="lc-owner">
          <text class="lc-owner-role">当前身份：{{ ownerSummary.roleLabel }}</text>
          <text class="lc-owner-text">{{ ownerSummary.summaryText }}</text>
        </view>
        <view class="lc-counters">
          <view class="lc-counter">
            <text class="lc-counter-num" :class="{ 'lc-num-danger': check.counts.review > 0 }">{{ check.counts.review }}</text>
            <text class="lc-counter-label">需人工核实</text>
          </view>
          <view class="lc-counter">
            <text class="lc-counter-num" :class="{ 'lc-num-warning': check.counts.pending > 0 }">{{ check.counts.pending }}</text>
            <text class="lc-counter-label">待处理</text>
          </view>
          <view class="lc-counter">
            <text class="lc-counter-num" :class="{ 'lc-num-accent': check.counts.needsWaiver > 0 }">{{ check.counts.needsWaiver }}</text>
            <text class="lc-counter-label">待核对权益</text>
          </view>
        </view>
      </view>

      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="{
          'lc-notice-success': noticeTone === 'success',
          'lc-notice-info': noticeTone === 'info',
          'lc-notice-warning': noticeTone === 'warning',
        }"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <view class="bc-card">
        <view class="bc-between lc-card-head">
          <view class="bc-title lc-title">注销申请进度</view>
          <text class="lc-tag" :class="'lc-tag-' + check.progress.tone">{{ check.progress.statusLabel }}</text>
        </view>
        <view class="bc-row">
          <text class="lc-label">当前状态</text>
          <text class="bc-val">{{ check.progress.statusLabel }}</text>
        </view>
        <view class="bc-row">
          <text class="lc-label">账号状态</text>
          <text class="bc-val">{{ check.progress.accountLabel }}</text>
        </view>
        <view v-if="check.progress.number" class="bc-row">
          <text class="lc-label">申请单号</text>
          <text class="bc-val lc-num">{{ check.progress.number }}</text>
        </view>
        <view v-if="check.progress.requestedAtText" class="bc-row">
          <text class="lc-label">申请时间</text>
          <text class="bc-val lc-num">{{ check.progress.requestedAtText }}</text>
        </view>
        <view class="bc-note">{{ check.progress.note }}</view>
      </view>

      <view v-if="!check.groups.length" class="bc-card">
        <view class="bc-title lc-title">条件检查结果</view>
        <view class="bc-note">未发现未完结订单、待退付费权益、未结资金或待核对免费权益。</view>
      </view>

      <view v-for="group in check.groups" :key="group.key" class="bc-card lc-group">
        <view class="bc-between lc-card-head">
          <view class="bc-title lc-title">{{ group.title }}</view>
          <text class="lc-tag" :class="'lc-tag-' + group.tone">共 {{ group.items.length }} 项</text>
        </view>
        <view class="bc-note lc-group-sub">{{ group.subtitle }}</view>
        <view v-for="item in group.items" :key="item.id" class="lc-issue">
          <view class="lc-issue-top">
            <view class="lc-issue-main">
              <text class="lc-cat">{{ item.category }}</text>
              <text class="lc-issue-title">{{ item.title }}</text>
            </view>
            <text class="lc-issue-count lc-num" :class="'lc-count-' + group.tone">{{ item.countText }}</text>
          </view>
          <view v-if="item.detailText" class="lc-issue-detail lc-num">{{ item.detailText }}</view>
          <view class="bc-note lc-issue-hint">{{ item.hint }}</view>
          <view v-if="item.numbers.length" class="lc-numbers-box">
            <view class="lc-numbers-head">
              <text>相关订单号</text>
              <text v-if="item.truncatedNote" class="lc-num">{{ item.truncatedNote }}</text>
            </view>
            <view class="lc-numbers-list">
              <text v-for="no in item.numbers" :key="no" class="lc-order-no lc-num">{{ no }}</text>
            </view>
          </view>
        </view>
      </view>

      <view class="bc-card">
        <view class="bc-between lc-card-head">
          <view class="bc-title lc-title">权益概览</view>
          <text v-if="check.benefitsUnknown" class="lc-tag lc-tag-danger">含待核实项</text>
        </view>
        <view v-for="row in check.benefitsRows" :key="row.key" class="bc-row">
          <text class="lc-label">{{ row.label }}</text>
          <text
            class="bc-val lc-num"
            :class="{
              'bc-bad': row.tone === 'danger',
              'lc-unknown': row.tone === 'unknown',
              'bc-link': row.tone === 'accent',
              'lc-warn-text': row.tone === 'warning',
            }"
          >{{ row.value }}</text>
        </view>
        <view v-if="check.benefitsUnknown" class="bc-alert lc-inline-alert">
          部分权益数据暂无法核实，已标为「待核实」，不按 0 计算。
        </view>
      </view>

      <view class="bc-card">
        <view class="bc-between lc-card-head">
          <view class="bc-title lc-title">资金与结算概览</view>
          <text v-if="check.fundsUnknown" class="lc-tag lc-tag-danger">含待核实项</text>
        </view>
        <view v-if="check.fundsAllZero" class="bc-note">
          未发现待结算收入、账户余额、冻结资金、提现在途或待追回款项（最低提现门槛 {{ check.minimumText }}）。
        </view>
        <template v-else>
          <view v-for="row in check.fundsRows" :key="row.key" class="bc-row">
            <text class="lc-label">{{ row.label }}</text>
            <text
              class="bc-val lc-num"
              :class="{
                'bc-bad': row.tone === 'danger',
                'lc-unknown': row.tone === 'unknown',
                'lc-warn-text': row.tone === 'warning',
              }"
            >{{ row.value }}</text>
          </view>
        </template>
        <view v-if="check.fundsUnknown" class="bc-alert lc-inline-alert">
          部分资金数据暂无法核实，已标为「待核实」，不按 0 计算。
        </view>
      </view>

      <view v-if="check.canPreview || previewView" class="bc-card lc-benefits-card">
        <view class="bc-title lc-title">免费权益明细核对</view>
        <view class="bc-alert lc-inline-alert lc-notice-info">
          核对权益仅用于确认当前剩余免费优惠券与可用积分明细，不会提交注销申请，也不会放弃或扣除任何权益。
        </view>

        <template v-if="!previewView">
          <view v-if="check.freeSummaryText" class="bc-note">待核对概况：{{ check.freeSummaryText }}</view>
          <view
            class="bc-line lc-full-btn"
            :class="{ 'bc-muted': !canPreview }"
            aria-role="button"
            @tap="emit('preview')"
          >{{ previewing ? '正在读取免费权益…' : '查看并核对免费权益' }}</view>
        </template>

        <template v-else-if="previewView.canConfirm">
          <view class="bc-between lc-select-bar">
            <text class="lc-select-title">请逐项勾选以下清单</text>
            <view
              class="lc-select-all"
              :class="{ 'bc-muted': busy }"
              aria-role="button"
              @tap="emit('toggle-all')"
            >{{ canConfirmNow ? '清空选择' : '全选全部' }}</view>
          </view>

          <view
            v-for="coupon in previewView.coupons"
            :key="coupon.id"
            class="lc-check-item"
            :class="{ 'lc-checked': isCouponSelected(coupon.id), 'bc-muted': busy }"
            aria-role="checkbox"
            :aria-checked="isCouponSelected(coupon.id)"
            @tap="emit('toggle-coupon', coupon.id)"
          >
            <view class="lc-box" :class="{ 'lc-box-on': isCouponSelected(coupon.id) }">
              <text v-if="isCouponSelected(coupon.id)" class="lc-tick">✓</text>
            </view>
            <view class="bc-grow">
              <view class="lc-check-head">
                <text class="lc-coupon-name">第 {{ coupon.order }} 张 · {{ coupon.name }}</text>
                <text class="lc-coupon-val lc-num">{{ coupon.discountText }}</text>
              </view>
              <view class="bc-note lc-check-meta">{{ coupon.thresholdText }} · {{ coupon.scopeText }} · {{ coupon.pointsText }} · {{ coupon.statusText }}</view>
              <view class="bc-note lc-check-meta lc-num">有效期：{{ coupon.periodText }}</view>
            </view>
          </view>

          <view
            v-if="previewView.points > 0"
            class="lc-check-item"
            :class="{ 'lc-checked': pointsChecked, 'bc-muted': busy }"
            aria-role="checkbox"
            :aria-checked="pointsChecked"
            @tap="emit('toggle-points')"
          >
            <view class="lc-box" :class="{ 'lc-box-on': pointsChecked }">
              <text v-if="pointsChecked" class="lc-tick">✓</text>
            </view>
            <view class="bc-grow">
              <view class="lc-check-head">
                <text class="lc-coupon-name">可用积分</text>
                <text class="lc-coupon-val lc-num">{{ previewView.points }} 分</text>
              </view>
              <view class="bc-note lc-check-meta">仅核对当前积分数量，不会扣除或放弃</view>
            </view>
          </view>

          <view class="bc-note lc-progress-tip lc-num">
            <template v-if="previewView.coupons.length">已勾选 {{ selectedCouponIds.length }}/{{ previewView.coupons.length }} 张免费优惠券</template>
            <template v-if="previewView.coupons.length && previewView.points > 0"> · </template>
            <template v-if="previewView.points > 0">可用积分{{ pointsChecked ? '已勾选' : '未勾选' }}</template>
          </view>

          <view v-if="selectionHint" class="bc-alert lc-inline-alert lc-notice-warning" role="alert">
            {{ selectionHint }}
          </view>

          <view
            class="bc-primary lc-full-btn"
            :class="{ 'bc-muted': !canConfirmNow || busy }"
            aria-role="button"
            @tap="emit('confirm')"
          >{{ confirming ? '正在核对权益…' : '核对权益' }}</view>
          <view class="bc-note lc-footnote">点击「核对权益」仅完成清单比对，不提交注销申请，不放弃任何权益。</view>
        </template>

        <template v-else>
          <view class="bc-alert lc-inline-alert lc-notice-success" role="status">
            <view class="lc-done-title">已完成免费权益清单核对</view>
            <view class="lc-done-desc">本次核对未提交注销申请，未放弃或扣除任何优惠券与积分，账号仍正常使用。</view>
          </view>
          <view v-if="previewView.coupons.length" class="lc-matched-list">
            <view v-for="coupon in previewView.coupons" :key="coupon.id" class="lc-matched-row">
              <text class="bc-grow">第 {{ coupon.order }} 张 · {{ coupon.name }}</text>
              <text class="lc-num">{{ coupon.discountText }}</text>
            </view>
          </view>
          <view v-if="previewView.points > 0" class="lc-matched-row">
            <text class="bc-grow">可用积分</text>
            <text class="lc-num">{{ previewView.points }} 分</text>
          </view>
        </template>
      </view>

      <view class="bc-card">
        <view class="bc-title lc-title">核对说明</view>
        <view class="bc-note">
          本页仅用于查看注销前条件与核对剩余免费权益明细，不提供提交注销、放弃权益或撤回注销申请功能。用户端与服务人员端属于同一账号；如遇需人工核实事项，请联系客服处理。
        </view>
      </view>

      <view class="bc-bar lc-bar">
        <view class="bc-grow">
          <custom-consultation label="联系客服">
            <view class="bc-line lc-bar-help">联系客服</view>
          </custom-consultation>
        </view>
        <view class="bc-grow">
          <view
            class="bc-primary lc-bar-refresh"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            @tap="emit('refresh')"
          >{{ loading ? '正在检查…' : '重新检查' }}</view>
        </view>
      </view>
    </template>
  </view>
</template>

<style scoped>
.lc-wrap {
  padding-bottom: calc(96px + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
}
.lc-num {
  font-variant-numeric: tabular-nums;
}
.lc-hero {
  padding: 18px var(--care-gutter);
  background: var(--care-hero);
  color: #fff;
}
.lc-second .lc-hero {
  background: linear-gradient(115deg, #ffeed7, #fff8ee);
  color: var(--care-text);
}
.lc-third .lc-hero {
  margin: var(--care-gutter) var(--care-gutter) 0;
  border-radius: var(--care-radius);
  background: linear-gradient(125deg, #d9f5f2, #f0fcfa);
  color: var(--care-text);
}
.lc-hero-top {
  margin-bottom: 8px;
}
.lc-pill {
  display: inline-block;
  padding: 3px 10px;
  border-radius: 999px;
  font-size: 12px;
  font-weight: 600;
  background: rgba(255, 255, 255, 0.22);
  color: #fff;
}
.lc-second .lc-pill,
.lc-third .lc-pill {
  background: var(--care-tint);
  color: var(--care-link);
}
.lc-second .lc-pill-danger,
.lc-third .lc-pill-danger {
  background: #fcebe8;
  color: #b23b2a;
}
.lc-second .lc-pill-warning,
.lc-third .lc-pill-warning {
  background: #fff3df;
  color: #8a5216;
}
.lc-second .lc-pill-clear,
.lc-third .lc-pill-clear {
  background: #e7f6ed;
  color: #19684d;
}
.lc-headline {
  font-size: 19px;
  line-height: 1.4;
}
.lc-hero-summary {
  margin-top: 6px;
  font-size: 12px;
  line-height: 1.6;
  color: rgba(255, 255, 255, 0.9);
}
.lc-second .lc-hero-summary,
.lc-third .lc-hero-summary {
  color: var(--care-muted);
}
.lc-owner {
  display: flex;
  flex-direction: column;
  gap: 2px;
  margin-top: 12px;
  padding: 8px 10px;
  border-radius: 10px;
  background: rgba(255, 255, 255, 0.14);
  font-size: 12px;
  line-height: 1.5;
}
.lc-second .lc-owner,
.lc-third .lc-owner {
  background: rgba(255, 255, 255, 0.8);
  color: var(--care-text);
}
.lc-owner-role {
  font-weight: 600;
}
.lc-owner-text {
  opacity: 0.92;
}
.lc-counters {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 8px;
  margin-top: 12px;
}
.lc-counter {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  padding: 8px 4px;
  border-radius: 10px;
  background: rgba(255, 255, 255, 0.14);
}
.lc-second .lc-counter,
.lc-third .lc-counter {
  background: #fff;
  border: 1px solid var(--care-border);
}
.lc-counter-num {
  font-size: 18px;
  font-weight: 700;
  line-height: 1.25;
  font-variant-numeric: tabular-nums;
}
.lc-second .lc-num-danger,
.lc-third .lc-num-danger {
  color: #b23b2a;
}
.lc-second .lc-num-warning,
.lc-third .lc-num-warning {
  color: #8a5216;
}
.lc-second .lc-num-accent,
.lc-third .lc-num-accent {
  color: var(--care-link);
}
.lc-counter-label {
  margin-top: 2px;
  font-size: 11px;
  opacity: 0.9;
}
.lc-card-head {
  align-items: center;
  margin-bottom: 8px;
  flex-wrap: wrap;
}
.lc-title {
  margin-bottom: 0;
}
.lc-label {
  flex: none;
  white-space: nowrap;
  color: var(--care-muted);
}
.lc-tag {
  flex: none;
  display: inline-block;
  padding: 2px 8px;
  border-radius: 6px;
  font-size: 11px;
  font-weight: 600;
  background: var(--care-tint, #e5f4ec);
  color: var(--care-link);
}
.lc-tag-danger {
  background: #fcebe8;
  color: #b23b2a;
}
.lc-tag-warning {
  background: #fff3df;
  color: #8a5216;
}
.lc-tag-info {
  background: #eaf4fb;
  color: #1f5578;
}
.lc-tag-normal {
  background: #f1f4f2;
  color: var(--care-muted);
}
.lc-tag-accent {
  background: var(--care-tint, #e5f4ec);
  color: var(--care-link);
}
.lc-group-sub {
  margin-top: 0;
  margin-bottom: 8px;
}
.lc-issue {
  padding: 12px 0;
  border-top: 1px solid var(--care-border);
}
.lc-issue-top {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 8px;
}
.lc-issue-main {
  flex: 1;
  min-width: 0;
}
.lc-cat {
  display: inline-block;
  margin-right: 6px;
  padding: 1px 6px;
  border-radius: 4px;
  font-size: 11px;
  color: var(--care-muted);
  background: #f3f5f4;
  vertical-align: middle;
}
.lc-issue-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.45;
}
.lc-issue-count {
  flex: none;
  font-size: 13px;
  font-weight: 600;
  white-space: nowrap;
}
.lc-count-danger {
  color: #b23b2a;
}
.lc-count-warning {
  color: #8a5216;
}
.lc-count-accent {
  color: var(--care-link);
}
.lc-issue-detail {
  margin-top: 4px;
  font-size: 13px;
  font-weight: 500;
  color: var(--care-text);
}
.lc-issue-hint {
  margin: 4px 0 0;
}
.lc-numbers-box {
  margin-top: 8px;
  padding: 8px 10px;
  border-radius: 8px;
  background: #f6f8f7;
}
.lc-second .lc-numbers-box {
  background: #faf7f2;
}
.lc-third .lc-numbers-box {
  background: #f3f6f8;
}
.lc-numbers-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 4px;
  font-size: 11px;
  color: var(--care-muted);
  margin-bottom: 6px;
}
.lc-numbers-list {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
}
.lc-order-no {
  padding: 3px 8px;
  border-radius: 6px;
  background: #fff;
  border: 1px solid var(--care-border);
  font-size: 12px;
  color: var(--care-text);
}
.lc-unknown {
  color: #8a5216;
  font-weight: 600;
}
.lc-warn-text {
  color: #8a5216;
}
.lc-inline-alert {
  margin: 10px 0 0;
}
.lc-notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.lc-notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.lc-notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.lc-full-btn {
  width: 100%;
  margin-top: 12px;
  min-height: 44px;
}
.lc-select-bar {
  margin-top: 12px;
  margin-bottom: 8px;
}
.lc-select-title {
  font-size: 13px;
  font-weight: 600;
  color: var(--care-text);
}
.lc-select-all {
  display: flex;
  align-items: center;
  min-height: 44px;
  padding: 0 4px;
  font-size: 13px;
  font-weight: 500;
  color: var(--care-link);
}
.lc-check-item {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  min-height: 48px;
  padding: 10px;
  margin-top: 8px;
  border-radius: 10px;
  border: 1px solid var(--care-border);
  background: #fff;
}
.lc-checked {
  border-color: var(--care-link);
  background: #f5fbf8;
}
.lc-second .lc-checked {
  background: #fff8f1;
}
.lc-third .lc-checked {
  background: var(--care-tint);
}
.lc-box {
  flex: none;
  display: flex;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  margin-top: 2px;
  border-radius: 5px;
  border: 1px solid #9aa8a2;
  background: #fff;
}
.lc-box-on {
  border-color: var(--care-link);
  background: var(--care-link);
  color: #fff;
}
.lc-tick {
  font-size: 13px;
  font-weight: 700;
  line-height: 1;
}
.lc-check-head {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
}
.lc-coupon-name {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}
.lc-coupon-val {
  flex: none;
  font-size: 14px;
  font-weight: 700;
  color: var(--care-price);
  white-space: nowrap;
}
.lc-check-meta {
  margin: 3px 0 0;
  line-height: 1.45;
}
.lc-progress-tip {
  margin: 10px 0 0;
  text-align: center;
}
.lc-footnote {
  margin: 8px 0 0;
  text-align: center;
}
.lc-done-title {
  font-weight: 600;
  font-size: 14px;
}
.lc-done-desc {
  margin-top: 4px;
}
.lc-matched-list {
  margin-top: 8px;
}
.lc-matched-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 8px 0;
  border-top: 1px solid var(--care-border);
  font-size: 13px;
  color: var(--care-text);
}
.lc-bar-help {
  min-width: 88px;
  min-height: 44px;
  padding: 0 12px;
  white-space: nowrap;
}
.lc-bar-refresh {
  min-height: 44px;
}
@media (max-width: 340px) {
  .lc-hero {
    padding: 14px 12px;
  }
  .lc-headline {
    font-size: 17px;
  }
  .lc-counters {
    gap: 6px;
  }
  .lc-counter-num {
    font-size: 16px;
  }
  .lc-issue-top {
    flex-wrap: wrap;
  }
  .lc-bar {
    gap: 8px;
  }
  .lc-bar-help {
    min-width: 78px;
    padding: 0 10px;
    font-size: 13px;
  }
}
</style>
