<script setup>
import { computed } from 'vue'
const props = defineProps({
  secondAppearance: Boolean,
  thirdAppearance: Boolean,
  ready: Boolean,
  loading: Boolean,
  error: String,
  tab: String,
  pageTitle: String,
  summary: Object,
  entries: Array,
  entriesLoaded: Boolean,
  entriesNextBeforeId: Number,
  entriesLoading: Boolean,
  entriesLoadingMore: Boolean,
  entriesError: String,
  expandedEntryId: Number,
  withdrawals: Array,
  withdrawalsLoaded: Boolean,
  withdrawalsNextBeforeId: Number,
  withdrawalsLoading: Boolean,
  withdrawalsLoadingMore: Boolean,
  withdrawalsError: String,
  expandedWithdrawal: String,
  highlightedWithdrawal: String,
  inspectingWithdrawal: Boolean,
  inspectError: String,
  rules: Object,
  rulesLoading: Boolean,
  rulesError: String,
  amountInput: String,
  selectedChannel: String,
  channelInputs: Object,
  agreed: Boolean,
  formError: String,
  effectiveAvailableText: String,
  activeChannelFields: Array,
  estimatedQuote: Object,
  previewDisplay: Object,
  pendingCancel: Object,
  previewing: Boolean,
  submitting: Boolean,
  preparingCancel: Boolean,
  cancelling: Boolean,
  verifying: Boolean,
  needsReview: Boolean,
  reviewVerifiedRead: Boolean,
  reviewMessage: String,
  notice: String,
  noticeTone: String,
  busy: Boolean,
  canStartPreview: Boolean,
})

const emit = defineEmits([
  'switch-tab', 'reload', 'refresh-summary',
  'refresh-entries', 'load-more-entries', 'toggle-entry',
  'refresh-withdrawals', 'load-more-withdrawals', 'toggle-withdrawal', 'inspect-withdrawal',
  'refresh-rules', 'amount', 'fill-all', 'channel', 'field', 'toggle-agreed',
  'preview', 'cancel-preview', 'confirm-withdrawal',
  'request-cancel', 'dismiss-cancel', 'confirm-cancel',
  'verify', 'acknowledge',
])

const NAV_TABS = [
  { key: 'summary', label: '总览' },
  { key: 'ledger', label: '明细' },
  { key: 'cash', label: '提现' },
  { key: 'records', label: '记录' },
]

function closePanel() {
  if (props.previewDisplay) emit('cancel-preview')
  else if (props.pendingCancel) emit('dismiss-cancel')
}
const emptyLedger = computed(() => props.ready && props.tab === 'ledger' && props.entriesLoaded &&
  !props.entries?.length && !props.entriesError && props.entriesNextBeforeId === null)
const emptyRecords = computed(() => props.ready && props.tab === 'records' && props.withdrawalsLoaded &&
  !props.withdrawals?.length && !props.withdrawalsError && props.withdrawalsNextBeforeId === null)
</script>

<template>
  <view
    class="care-page bc live-income"
    :class="[secondAppearance ? 'care-second' : thirdAppearance ? 'care-third care-equity' : 'care-equity',
      { 'care-empty-screen': !ready || emptyLedger || emptyRecords, 'care-safe-end': !ready || emptyLedger || emptyRecords }]"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="pageTitle" />
    </view>

    <custom-page-status
      v-if="!ready"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="loading ? 'loading' : 'error'"
      :title="loading ? '正在核对账号与收入…' : (error || '暂时无法查看收入')"
      :primary="!loading ? '重新加载' : ''"
      @primary="emit('reload')"
    />

    <template v-else>
      <view class="li-tabs" role="tablist">
        <view
          v-for="item in NAV_TABS"
          :key="item.key"
          class="li-tab"
          :class="{ active: tab === item.key, 'bc-muted': busy && tab !== item.key }"
          role="tab"
          :aria-selected="tab === item.key"
          @tap="emit('switch-tab', item.key)"
        >{{ item.label }}</view>
      </view>

      <view v-if="needsReview" class="bc-card li-review" role="alert">
        <view class="li-review-title">需要核对最新记录</view>
        <view class="li-review-text">{{ reviewMessage }}</view>
        <view class="li-review-actions">
          <view
            class="bc-line li-action-btn"
            :class="{ 'bc-muted': verifying }"
            aria-role="button"
            @tap="emit('verify')"
          >{{ verifying ? '正在核对…' : '重新核对' }}</view>
          <view
            class="bc-primary li-action-btn"
            :class="{ 'bc-muted': !reviewVerifiedRead || busy }"
            aria-role="button"
            @tap="emit('acknowledge')"
          >我已核对最新记录</view>
        </view>
      </view>

      <view
        v-else-if="notice"
        class="bc-alert bc-spaced li-notice"
        :class="{
          'notice-success': noticeTone === 'success',
          'notice-info': noticeTone === 'info',
          'notice-warning': noticeTone === 'warning',
        }"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <template v-if="tab === 'summary' && summary">
        <view class="bc-hero li-hero">
          <view class="bc-between li-hero-top">
            <text>可提现余额（元）</text>
            <view class="li-hero-refresh" aria-role="button" @tap="emit('refresh-summary')">刷新</view>
          </view>
          <view class="figure li-figure">{{ summary.availableText }}</view>
          <view class="li-parts">
            <view class="li-part">
              <text class="li-part-label">待结算</text>
              <text class="li-part-val">{{ summary.pendingText }}</text>
            </view>
            <view class="li-part">
              <text class="li-part-label">暂停结算</text>
              <text class="li-part-val">{{ summary.pausedText }}</text>
            </view>
            <view class="li-part">
              <text class="li-part-label">提现冻结</text>
              <text class="li-part-val">{{ summary.frozenText }}</text>
            </view>
          </view>
          <view class="li-hero-note">待结算、暂停结算与提现冻结金额不计入可提现余额。</view>
        </view>

        <view v-if="summary.recoveryDue > 0" class="bc-alert bc-spaced li-notice notice-warning">
          待追回 {{ summary.recoveryDueText }}，后续入账将优先抵扣。
          <text v-if="summary.shortfall > 0">当前仍差 {{ summary.shortfallText }}，暂不可提现。</text>
        </view>

        <view class="bc-card">
          <view class="bc-title">账户概况</view>
          <view class="bc-row">
            <text class="li-label">账面余额</text>
            <text class="bc-val li-num">{{ summary.balanceText }}</text>
          </view>
          <view v-if="summary.reviewCount > 0" class="bc-row">
            <text class="li-label">待复核笔数</text>
            <text class="bc-val li-num">{{ summary.reviewCount }} 笔</text>
          </view>
          <view class="bc-row li-link-row" aria-role="button" @tap="emit('switch-tab', 'ledger')">
            <text>收支明细</text>
            <text class="bc-link">佣金、冻结与扣回 ›</text>
          </view>
          <view class="bc-row li-link-row" aria-role="button" @tap="emit('switch-tab', 'records')">
            <text>提现记录</text>
            <text class="bc-link">查看进度与撤回 ›</text>
          </view>
        </view>

        <view class="bc-note bc-spaced">提交提现后将冻结申请全额，打款完成后才会扣除冻结款。</view>

        <view class="bc-bar">
          <view
            class="bc-primary bc-grow li-bar-btn"
            :class="{ 'bc-muted': busy || needsReview }"
            aria-role="button"
            @tap="emit('switch-tab', 'cash')"
          >申请提现</view>
        </view>
      </template>

      <template v-else-if="tab === 'ledger'">
        <view class="bc-card" :class="{ 'care-empty-slot': emptyLedger }">
          <view class="bc-between li-card-head">
            <view class="bc-title li-title-inline">收支明细</view>
            <view
              class="bc-link li-mini-btn"
              :class="{ 'bc-muted': entriesLoading || entriesLoadingMore }"
              aria-role="button"
              @tap="emit('refresh-entries')"
            >{{ entriesLoading ? '刷新中…' : '刷新' }}</view>
          </view>

          <view v-if="entriesError" class="bc-alert li-notice notice-warning" role="alert">{{ entriesError }}</view>
          <view v-if="entriesLoading && !entriesLoaded" class="li-empty">正在读取收支明细…</view>
          <custom-page-status v-else-if="emptyLedger" class="care-empty-slot" fill theme-class="care-state" kind="empty" art="receipt" title="暂无收支明细" />
          <view v-else-if="entriesLoaded && !entries.length" class="li-empty">暂无收支明细</view>

          <view
            v-for="item in entries"
            :key="item.id"
            class="bc-case li-entry"
            @tap="emit('toggle-entry', item.id)"
          >
            <view class="bc-between li-entry-head">
              <view class="li-entry-title">
                <text class="li-kind">{{ item.kindLabel }}</text>
                <text v-if="item.bucketLabel" class="li-bucket">{{ item.bucketLabel }}</text>
              </view>
              <text class="li-amount" :class="{ credit: item.isCredit }">{{ item.displayAmount }}</text>
            </view>
            <view class="li-entry-meta">
              <text>{{ item.note }}</text>
              <text class="li-time">{{ item.createdAtText }} {{ expandedEntryId === item.id ? '▴' : '▾' }}</text>
            </view>
            <view v-if="expandedEntryId === item.id" class="li-details">
              <view v-for="fact in item.details" :key="fact[0]" class="li-fact">
                <text class="li-fact-k">{{ fact[0] }}</text>
                <text class="li-fact-v">{{ fact[1] }}</text>
              </view>
            </view>
          </view>

          <view
            v-if="entriesLoaded && entriesNextBeforeId !== null"
            class="bc-line li-more-btn"
            :class="{ 'bc-muted': entriesLoadingMore || entriesLoading }"
            aria-role="button"
            @tap="emit('load-more-entries')"
          >{{ entriesLoadingMore ? '正在加载…' : '加载更多' }}</view>
        </view>
      </template>

      <template v-else-if="tab === 'cash'">
        <view class="bc-card">
          <view class="bc-between li-card-head">
            <view class="bc-title li-title-inline">提现金额</view>
            <view
              class="bc-link li-mini-btn"
              :class="{ 'bc-muted': rulesLoading || busy }"
              aria-role="button"
              @tap="emit('refresh-rules')"
            >{{ rulesLoading ? '读取中…' : '刷新规则' }}</view>
          </view>

          <view v-if="rulesError" class="bc-alert li-notice notice-warning" role="alert">{{ rulesError }}</view>
          <view v-if="rulesLoading && !rules" class="li-empty">正在读取提现规则…</view>

          <template v-else-if="rules">
            <view class="li-avail-row">
              <text>可提现余额</text>
              <text class="li-avail-num">{{ effectiveAvailableText }}</text>
            </view>
            <view v-if="summary && summary.recoveryDue > 0" class="bc-alert li-notice notice-warning">
              待追回 {{ summary.recoveryDueText }}，仅可提取扣除待追回后的可用余额。
            </view>
            <view v-if="summary && !summary.canApply" class="bc-alert li-notice notice-warning">
              当前账户暂不可申请提现。
            </view>
            <view v-if="rules.dailyLimit <= 0 || rules.applied >= rules.dailyLimit" class="bc-alert li-notice notice-warning">
              今日提现申请次数已达上限（{{ rules.applied }} / {{ rules.dailyLimit }}）。
            </view>

            <view class="bc-row li-input-row">
              <text class="li-currency">¥</text>
              <input
                class="li-amount-input"
                type="digit"
                :value="amountInput"
                :disabled="busy || needsReview"
                placeholder="输入提现金额"
                :cursor-spacing="130"
                @input="emit('amount', $event.detail.value)"
              />
              <view
                class="bc-link li-mini-btn"
                :class="{ 'bc-muted': busy || needsReview || !summary || !summary.canApply }"
                aria-role="button"
                @tap="emit('fill-all')"
              >全部</view>
            </view>

            <view class="bc-note">
              最低 {{ rules.minText }} · 今日已申请 {{ rules.applied }} / {{ rules.dailyLimit }} 次 · 待结算与冻结金额不可提现
            </view>
            <view class="bc-row">
              <text class="li-label">手续费</text>
              <text class="bc-val li-num">{{ rules.feeText }}</text>
            </view>
            <view class="bc-row">
              <text class="li-label">预计到账</text>
              <text class="bc-val li-num li-net">{{ estimatedQuote ? estimatedQuote.netText : '—' }}</text>
            </view>
          </template>
        </view>

        <view v-if="rules" class="bc-card">
          <view class="bc-title">本人收款方式</view>
          <view v-if="!rules.channelOptions.length" class="bc-note">暂无开放的收款方式</view>
          <template v-else>
            <view class="bc-options">
              <view
                v-for="opt in rules.channelOptions"
                :key="opt.key"
                class="bc-chip li-channel-chip"
                :class="{ 'bc-on': selectedChannel === opt.key, 'bc-muted': busy || needsReview }"
                role="radio"
                :aria-checked="selectedChannel === opt.key"
                @tap="emit('channel', opt.key)"
              >{{ opt.label }}</view>
            </view>

            <view v-for="field in activeChannelFields" :key="selectedChannel + ':' + field.name" class="li-field">
              <text class="li-field-label">{{ field.label }}</text>
              <input
                class="bc-input li-field-input"
                type="text"
                :maxlength="1024"
                :value="channelInputs[field.name] || ''"
                :disabled="busy || needsReview"
                :placeholder="field.placeholder"
                :cursor-spacing="120"
                @input="emit('field', { name: field.name, value: $event.detail.value })"
              />
            </view>

            <view
              class="bc-row li-agree-row"
              :class="{ 'bc-muted': busy || needsReview }"
              role="checkbox"
              :aria-checked="agreed"
              @tap="emit('toggle-agreed')"
            >
              <view class="li-check" :class="{ checked: agreed }" />
              <text class="li-agree-text">我确认以上收款账户为本人所有</text>
            </view>
          </template>

          <view class="bc-note">核对信息不会冻结资金；确认提交后将冻结申请全额，不代表已打款。</view>
          <view v-if="formError" class="bc-alert li-notice notice-warning" role="alert">{{ formError }}</view>
        </view>

        <view class="bc-bar">
          <view
            class="bc-primary bc-grow li-bar-btn"
            :class="{ 'bc-muted': !canStartPreview }"
            aria-role="button"
            @tap="emit('preview')"
          >{{ previewing ? '正在核对…' : '核对提现信息' }}</view>
        </view>
      </template>

      <template v-else-if="tab === 'records'">
        <view class="bc-hero li-hero li-hero-compact">
          <view class="bc-between li-hero-top">
            <text>提现冻结 {{ summary ? summary.frozenYuanText : '—' }}</text>
            <view
              class="li-hero-refresh"
              :class="{ 'bc-muted': withdrawalsLoading || withdrawalsLoadingMore }"
              aria-role="button"
              @tap="emit('refresh-withdrawals')"
            >{{ withdrawalsLoading ? '刷新中…' : '刷新' }}</view>
          </view>
          <view class="bc-sub">审核通过后仍冻结，打款成功仅扣冻结款；驳回、失败或撤回将全额解冻。</view>
        </view>

        <view v-if="withdrawalsError" class="bc-alert bc-spaced li-notice notice-warning" role="alert">{{ withdrawalsError }}</view>
        <view v-if="inspectError" class="bc-alert bc-spaced li-notice notice-warning" role="alert">{{ inspectError }}</view>

        <view v-if="withdrawalsLoading && !withdrawalsLoaded" class="bc-card li-empty">正在读取提现记录…</view>
        <custom-page-status v-else-if="emptyRecords" class="care-empty-panel" fill theme-class="care-state" kind="empty" art="receipt" title="暂无提现记录" />
        <view v-else-if="withdrawalsLoaded && !withdrawals.length" class="bc-card li-empty">暂无提现记录</view>

        <view
          v-for="row in withdrawals"
          :key="row.number"
          class="bc-card li-record"
          :class="{ highlighted: highlightedWithdrawal === row.number }"
        >
          <view class="li-record-head" aria-role="button" @tap="emit('toggle-withdrawal', row.number)">
            <view class="bc-between li-record-line">
              <text class="li-record-amount">{{ row.amountText }}</text>
              <text class="li-status" :class="'status-' + row.statusTone">{{ row.statusLabel }}</text>
            </view>
            <view class="bc-between li-record-line li-record-sub">
              <text>{{ row.channelLabel }} · {{ row.account }}</text>
              <text class="li-time">{{ row.createdAtText }} {{ expandedWithdrawal === row.number ? '▴' : '▾' }}</text>
            </view>
          </view>

          <view v-if="expandedWithdrawal === row.number" class="li-details">
            <view class="li-fact"><text class="li-fact-k">提现单号</text><text class="li-fact-v">{{ row.number }}</text></view>
            <view class="li-fact"><text class="li-fact-k">收款账户</text><text class="li-fact-v">{{ row.channelLabel }} · {{ row.account }}</text></view>
            <view class="li-fact"><text class="li-fact-k">申请金额</text><text class="li-fact-v">{{ row.amountText }}</text></view>
            <view class="li-fact"><text class="li-fact-k">手续费</text><text class="li-fact-v">{{ row.feeText }}</text></view>
            <view v-if="row.netText" class="li-fact">
              <text class="li-fact-k">{{ row.netLabel }}</text>
              <text class="li-fact-v">{{ row.netText }}</text>
            </view>
            <view class="li-fact"><text class="li-fact-k">申请时间</text><text class="li-fact-v">{{ row.createdAtText }}</text></view>
            <view v-if="row.paidAtText" class="li-fact"><text class="li-fact-k">打款时间</text><text class="li-fact-v">{{ row.paidAtText }}</text></view>
            <view v-if="row.withdrawnAtText" class="li-fact"><text class="li-fact-k">撤回时间</text><text class="li-fact-v">{{ row.withdrawnAtText }}</text></view>
            <view class="li-fact"><text class="li-fact-k">当前进度</text><text class="li-fact-v">{{ row.progressNote }}</text></view>
            <view v-if="row.reason" class="bc-alert li-notice notice-warning">{{ row.reason }}</view>

            <view class="li-record-actions">
              <view
                class="bc-line li-action-btn"
                :class="{ 'bc-muted': inspectingWithdrawal }"
                aria-role="button"
                @tap="emit('inspect-withdrawal', row.number)"
              >{{ inspectingWithdrawal ? '刷新中…' : '刷新此笔' }}</view>
              <view
                v-if="row.canCancel"
                class="bc-line li-action-btn li-cancel-btn"
                :class="{ 'bc-muted': busy || needsReview }"
                aria-role="button"
                @tap="emit('request-cancel', row.number)"
              >{{ preparingCancel ? '正在核对…' : '撤回申请' }}</view>
            </view>
          </view>
        </view>

        <view
          v-if="withdrawalsLoaded && withdrawalsNextBeforeId !== null"
          class="bc-card li-more-card"
        >
          <view
            class="bc-line li-more-btn"
            :class="{ 'bc-muted': withdrawalsLoadingMore || withdrawalsLoading }"
            aria-role="button"
            @tap="emit('load-more-withdrawals')"
          >{{ withdrawalsLoadingMore ? '正在加载…' : '加载更多' }}</view>
        </view>
      </template>

      <custom-panel
        v-if="previewDisplay || pendingCancel"
        sensitive
        :second="secondAppearance"
        :title="previewDisplay ? '确认提现申请' : '确认撤回提现'"
        @close="closePanel"
      >
        <view v-if="previewDisplay" class="li-panel-body">
          <view class="bc-row li-panel-row">
            <text class="li-label">收款方式</text>
            <text class="bc-val">{{ previewDisplay.channelLabel }}</text>
          </view>
          <view class="bc-row li-panel-row">
            <text class="li-label">收款账户</text>
            <text class="bc-val li-num">{{ previewDisplay.account }}</text>
          </view>
          <view class="bc-row li-panel-row">
            <text class="li-label">申请金额</text>
            <text class="bc-val li-num">{{ previewDisplay.amountText }}</text>
          </view>
          <view class="bc-row li-panel-row">
            <text class="li-label">手续费</text>
            <text class="bc-val li-num">{{ previewDisplay.feeText }}</text>
          </view>
          <view class="bc-row li-panel-row li-panel-total">
            <text class="li-label">预计到账</text>
            <text class="bc-val bc-money">{{ previewDisplay.netText }}</text>
          </view>
          <view class="bc-row li-panel-row">
            <text class="li-label">核算时可用</text>
            <text class="bc-val li-num">{{ previewDisplay.availableText }}</text>
          </view>
          <view class="bc-alert li-notice notice-warning">
            确认提交后将冻结申请全额，这不代表已打款。审核与打款结果请以提现记录为准。
          </view>
          <view class="li-panel-actions">
            <view class="bc-line li-action-btn" aria-role="button" @tap="emit('cancel-preview')">返回修改</view>
            <view
              class="bc-primary li-action-btn"
              :class="{ 'bc-muted': submitting }"
              aria-role="button"
              @tap="emit('confirm-withdrawal')"
            >{{ submitting ? '正在提交…' : '确认提交申请' }}</view>
          </view>
        </view>

        <view v-else-if="pendingCancel" class="li-panel-body">
          <view class="bc-row li-panel-row">
            <text class="li-label">提现单号</text>
            <text class="bc-val li-num">{{ pendingCancel.number }}</text>
          </view>
          <view class="bc-row li-panel-row">
            <text class="li-label">收款账户</text>
            <text class="bc-val li-num">{{ pendingCancel.channelLabel }} · {{ pendingCancel.account }}</text>
          </view>
          <view class="bc-row li-panel-row li-panel-total">
            <text class="li-label">解冻金额</text>
            <text class="bc-val bc-money">{{ pendingCancel.amountText }}</text>
          </view>
          <view class="bc-alert li-notice notice-info">
            撤回免手续费，冻结金额将全额退回账户余额；若有核准追回，将按规则优先抵扣。
          </view>
          <view class="li-panel-actions">
            <view class="bc-line li-action-btn" aria-role="button" @tap="emit('dismiss-cancel')">暂不撤回</view>
            <view
              class="bc-primary li-action-btn"
              :class="{ 'bc-muted': cancelling }"
              aria-role="button"
              @tap="emit('confirm-cancel')"
            >{{ cancelling ? '正在撤回…' : '确认撤回' }}</view>
          </view>
        </view>
      </custom-panel>
    </template>
  </view>
</template>

<style scoped>
.live-income {
  padding-bottom: calc(96px + env(safe-area-inset-bottom));
  font-variant-numeric: tabular-nums;
  overflow-wrap: anywhere;
}
.li-tabs {
  display: flex;
  background: var(--care-card);
  border-bottom: 1px solid var(--care-border);
}
.li-tab {
  flex: 1;
  min-width: 0;
  min-height: 44px;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 14px;
  color: var(--care-muted);
  border-bottom: 2px solid transparent;
  padding: 0 4px;
  box-sizing: border-box;
}
.li-tab.active {
  color: var(--care-link);
  border-bottom-color: var(--care-accent);
  font-weight: 600;
}
.li-review {
  border: 1px solid #f0cba1;
  background: #fff7eb;
}
.li-review-title {
  font-size: 15px;
  font-weight: 600;
  color: #85400d;
  margin-bottom: 6px;
}
.li-review-text {
  font-size: 13px;
  line-height: 1.6;
  color: #6f4016;
}
.li-review-actions,
.li-record-actions,
.li-panel-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 12px;
}
.li-action-btn {
  flex: 1 1 120px;
  min-height: 44px;
  text-align: center;
}
.li-notice {
  margin-top: 10px;
  margin-bottom: 10px;
}
.live-income .bc-alert.notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.live-income .bc-alert.notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.live-income .bc-alert.notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.li-hero {
  background: var(--care-hero);
  color: white;
}
.li-hero-top {
  gap: 8px;
  flex-wrap: wrap;
  font-size: 13px;
}
.li-hero-refresh {
  min-height: 36px;
  min-width: 44px;
  display: flex;
  align-items: center;
  justify-content: flex-end;
  font-size: 13px;
  opacity: 0.92;
}
.li-figure {
  font-size: 32px;
  font-weight: 650;
  margin: 8px 0 12px;
  overflow-wrap: anywhere;
}
.li-parts {
  display: flex;
  flex-wrap: wrap;
  gap: 10px 8px;
  border-top: 1px solid rgba(255, 255, 255, 0.24);
  padding-top: 12px;
}
.li-part {
  flex: 1 1 82px;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.li-part-label {
  font-size: 12px;
  opacity: 0.85;
}
.li-part-val {
  font-size: 15px;
  font-weight: 600;
  overflow-wrap: anywhere;
}
.li-hero-note {
  margin-top: 10px;
  font-size: 12px;
  line-height: 1.5;
  opacity: 0.88;
}
.li-hero-compact {
  padding-top: 16px;
  padding-bottom: 16px;
}
.li-card-head {
  gap: 8px;
  margin-bottom: 8px;
}
.li-title-inline {
  margin-bottom: 0;
}
.li-mini-btn {
  min-height: 44px;
  min-width: 44px;
  display: flex;
  align-items: center;
  justify-content: flex-end;
  font-size: 13px;
  flex: none;
}
.li-label {
  flex: none;
  color: var(--care-muted);
}
.li-num {
  font-variant-numeric: tabular-nums;
}
.li-link-row {
  min-height: 48px;
}
.li-empty {
  text-align: center;
  font-size: 13px;
  color: var(--care-muted);
  padding: 20px 8px;
}
.li-entry {
  min-height: 48px;
}
.li-entry-head {
  align-items: baseline;
  gap: 8px;
  flex-wrap: wrap;
}
.li-entry-title {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
  flex-wrap: wrap;
}
.li-kind {
  font-size: 15px;
  font-weight: 600;
  color: var(--care-text);
}
.li-bucket {
  font-size: 11px;
  color: var(--care-muted);
  background: var(--care-background);
  border-radius: 4px;
  padding: 1px 6px;
}
.li-amount {
  font-size: 16px;
  font-weight: 650;
  color: var(--care-text);
  margin-left: auto;
  overflow-wrap: anywhere;
}
.li-amount.credit {
  color: var(--care-link);
}
.li-entry-meta {
  display: flex;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 4px 10px;
  margin-top: 6px;
  font-size: 12px;
  color: var(--care-muted);
}
.li-time {
  white-space: nowrap;
}
.li-details {
  margin-top: 10px;
  padding: 10px 12px;
  background: var(--care-background);
  border-radius: 10px;
}
.li-fact {
  display: flex;
  justify-content: space-between;
  align-items: baseline;
  gap: 12px;
  padding: 4px 0;
  font-size: 13px;
}
.li-fact-k {
  flex: none;
  color: var(--care-muted);
}
.li-fact-v {
  min-width: 0;
  text-align: right;
  color: var(--care-text);
  overflow-wrap: anywhere;
}
.li-more-btn {
  margin-top: 12px;
  width: 100%;
  min-height: 44px;
}
.li-more-card {
  padding: 8px 12px;
}
.li-avail-row {
  display: flex;
  justify-content: space-between;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 6px;
  font-size: 13px;
  color: var(--care-muted);
  margin-bottom: 6px;
}
.li-avail-num {
  font-size: 16px;
  font-weight: 600;
  color: var(--care-text);
}
.li-input-row {
  min-height: 52px;
}
.li-currency {
  font-size: 22px;
  font-weight: 650;
  color: var(--care-text);
  flex: none;
}
.li-amount-input {
  flex: 1;
  min-width: 0;
  font-size: 22px;
  font-weight: 600;
  text-align: left;
  color: var(--care-text);
}
.li-net {
  color: var(--care-price);
  font-weight: 650;
}
.li-channel-chip {
  min-height: 44px;
  min-width: 88px;
}
.li-field {
  margin-top: 10px;
}
.li-field-label {
  display: block;
  font-size: 13px;
  color: var(--care-muted);
  margin-bottom: 4px;
}
.li-field-input {
  width: 100%;
  box-sizing: border-box;
  min-height: 44px;
  margin: 0;
}
.li-agree-row {
  justify-content: flex-start;
  min-height: 44px;
  margin-top: 8px;
}
.li-check {
  width: 18px;
  height: 18px;
  border-radius: 50%;
  border: 1px solid #aeb8b3;
  flex: none;
  position: relative;
  box-sizing: border-box;
}
.li-check.checked {
  background: var(--care-brand, var(--care-accent));
  border-color: var(--care-brand, var(--care-accent));
}
.li-check.checked::after {
  content: '';
  position: absolute;
  left: 5px;
  top: 2px;
  width: 4px;
  height: 8px;
  border: solid #fff;
  border-width: 0 2px 2px 0;
  transform: rotate(45deg);
}
.li-agree-text {
  font-size: 13px;
  color: var(--care-text);
}
.li-bar-btn {
  min-height: 44px;
  text-align: center;
}
.li-record.highlighted {
  box-shadow: inset 0 0 0 1px var(--care-accent);
}
.li-record-head {
  min-height: 48px;
}
.li-record-line {
  gap: 8px;
  flex-wrap: wrap;
}
.li-record-sub {
  margin-top: 6px;
  font-size: 12px;
  color: var(--care-muted);
}
.li-record-amount {
  font-size: 17px;
  font-weight: 650;
  color: var(--care-text);
}
.li-status {
  font-size: 12px;
  font-weight: 600;
  padding: 2px 8px;
  border-radius: 6px;
}
.status-pending,
.status-processing {
  background: var(--care-tint, #e5f4ec);
  color: var(--care-link);
}
.status-paid {
  background: #e7f6ed;
  color: #19684d;
}
.status-rejected,
.status-failed {
  background: #fff4e6;
  color: #85400d;
}
.status-cancelled {
  background: var(--care-background);
  color: var(--care-muted);
}
.bc-line.li-cancel-btn {
  color: #a33723;
  border-color: #e4b7ad;
}
.li-panel-body {
  padding: 4px 2px 10px;
}
.li-panel-row {
  align-items: flex-start;
}
.li-panel-total {
  border-top: 1px dashed var(--care-border);
  border-bottom: none;
  padding-top: 12px;
}
@media (prefers-reduced-motion: reduce) {
  .live-income .bc-primary,
  .live-income .bc-line,
  .live-income .bc-chip {
    transition: none;
    transform: none;
  }
}
</style>
