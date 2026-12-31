<script setup>
defineProps({
  scope: Object,
  second: Boolean,
  third: Boolean,
  state: String,
  statusTitle: String,
  statusHint: String,
  canRetry: Boolean,
  tab: String,
  cards: { type: Array, default: () => [] },
  purchases: { type: Array, default: () => [] },
  expandedId: { type: Number, default: null },
  cardsPage: { type: Object, default: () => ({}) },
  purchasesPage: { type: Object, default: () => ({}) },
})

const emit = defineEmits(['retry', 'select-tab', 'toggle', 'more', 'purchase'])
</script>

<template>
  <view
    class="care-page live-cards-page"
    :class="{ 'care-second': second, 'care-third': third,
      'only-empty': state === 'ready' && (tab === 'cards' ? cardsPage.loaded && !cards.length : purchasesPage.loaded && !purchases.length) }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!second && !third" back title="我的套餐" />
    </view>

    <custom-page-status
      v-if="state !== 'ready'"
      compact
      :fill="state !== 'loading' && state !== 'idle'"
      :class="{ 'lc-fill-status': state !== 'loading' && state !== 'idle' }"
      theme-class="care-state"
      :kind="state === 'loading' || state === 'idle' ? 'loading' : (state === 'guest' || state === 'role_denied' ? 'lock' : 'error')"
      :title="state === 'loading' || state === 'idle' ? '正在核验账号…' : (statusTitle || '暂时无法读取')"
      :description="state === 'loading' || state === 'idle' ? '' : statusHint"
      :primary="canRetry ? '重新加载' : ''"
      @primary="emit('retry')"
    />

    <template v-else>
      <view class="lc-tabs-wrap">
        <view class="lc-tabs" role="tablist">
          <view
            class="lc-tab"
            :class="{ 'is-active': tab === 'cards' }"
            hover-class="lc-tap"
            aria-role="tab"
            :aria-selected="tab === 'cards'"
            @tap="emit('select-tab', 'cards')"
          >我的套餐</view>
          <view
            class="lc-tab"
            :class="{ 'is-active': tab === 'purchases' }"
            hover-class="lc-tap"
            aria-role="tab"
            :aria-selected="tab === 'purchases'"
            @tap="emit('select-tab', 'purchases')"
          >购卡记录</view>
          <view class="lc-tab" hover-class="lc-tap" aria-role="button" @tap="emit('purchase', null)">选购套餐 ›</view>
        </view>
      </view>

      <view v-if="tab === 'cards'" class="lc-body">
        <custom-page-status
          v-if="!cardsPage.loaded && cardsPage.loading"
          compact
          theme-class="care-state"
          kind="loading"
          title="正在加载套餐卡…"
        />
        <custom-page-status
          v-else-if="!cardsPage.loaded && cardsPage.error"
          fill
          class="lc-fill-status"
          theme-class="care-state"
          kind="error"
          :title="cardsPage.error"
          primary="重新加载"
          @primary="emit('more', 'cards')"
        />
        <custom-page-status
          v-else-if="cardsPage.loaded && !cards.length"
          fill
          class="lc-fill-status care-empty-surface"
          theme-class="care-state"
          kind="empty"
          art="pass"
          title="暂无套餐卡"
        />
        <template v-else>
          <view class="lc-list">
            <view
              v-for="item in cards"
              :key="item.id"
              class="lc-card"
              :class="{ 'is-ended': item.ended }"
            >
              <view class="lc-card-head">
                <view class="lc-card-main">
                  <view class="lc-card-name">{{ item.name }}</view>
                </view>
                <view class="lc-card-side">
                  <text class="lc-pill" :class="{ 'is-muted': item.ended, 'is-pending': item.status === 'inactive' || item.status === 'gifting' || item.status === 'held' }">{{ item.statusLabel }}</text>
                  <image
                    v-if="second"
                    class="lc-crown"
                    src="/static/care/member-crown.svg"
                    mode="aspectFit"
                    aria-hidden="true"
                  />
                </view>
              </view>

              <view class="lc-card-body">
                <view v-for="(g, gIdx) in item.groups" :key="gIdx" class="lc-group-row">
                  <text class="lc-group-title">{{ g.title }}</text>
                  <view class="lc-group-usage">
                    <text class="lc-group-remaining">剩余 {{ g.remaining }} / 共 {{ g.units }} 次</text>
                  </view>
                </view>
              </view>

              <view
                class="lc-foot"
                hover-class="lc-tap"
                aria-role="button"
                :aria-expanded="expandedId === item.id"
                @tap="emit('toggle', 'cards', item.id)"
              >
                <view class="lc-period">
                  <text v-if="!item.activatedAtLabel && item.activateByLabel" class="lc-period-seg">激活截止 {{ item.activateByLabel }}</text>
                  <text v-if="item.expiresAtLabel" class="lc-period-seg">到期时间 {{ item.expiresAtLabel }}</text>
                  <text v-if="!item.activateByLabel && !item.expiresAtLabel" class="lc-period-seg">{{ item.periodFallback }}</text>
                </view>
                <view class="lc-toggle">
                  <text>{{ expandedId === item.id ? '收起' : '详情' }}</text>
                  <text class="lc-chevron" :class="{ 'is-up': expandedId === item.id }" aria-hidden="true" />
                </view>
              </view>

              <view v-if="expandedId === item.id" class="lc-detail">
                <view v-if="item.activatedAtLabel" class="lc-detail-row">
                  <text class="lc-detail-label">激活时间</text>
                  <text class="lc-detail-val">{{ item.activatedAtLabel }}</text>
                </view>
                <view v-if="!scope || scope.error" class="lc-detail-note">{{ scope ? scope.error : '正在查询使用明细…' }}</view>
                <template v-else>
                  <view class="lc-detail-row">有效期<text class="lc-detail-val">{{ scope.term }}</text></view>
                  <view v-for="g in scope.groups" :key="g.title" class="lc-scope">
                    <view class="lc-scope-title">{{ g.title }} · {{ g.services }}</view>
                    <view>{{ g.counts }}</view>
                  </view>
                </template>
              </view>
            </view>
          </view>

          <view
            v-if="cardsPage.loading"
            class="lc-more"
          >正在加载更多套餐卡…</view>
          <view
            v-else-if="cardsPage.error"
            class="lc-more is-error"
            hover-class="lc-tap"
            aria-role="button"
            @tap="emit('more', 'cards')"
          >{{ cardsPage.error }}</view>
          <view
            v-else-if="cardsPage.hasMore"
            class="lc-more is-action"
            hover-class="lc-tap"
            aria-role="button"
            @tap="emit('more', 'cards')"
          >已加载 {{ cards.length }}+ 张 · 点此加载更多</view>
          <view v-else class="lc-more">已显示全部 {{ cards.length }} 张套餐卡</view>
        </template>
      </view>

      <view v-else class="lc-body">
        <custom-page-status
          v-if="!purchasesPage.loaded && purchasesPage.loading"
          compact
          theme-class="care-state"
          kind="loading"
          title="正在加载购卡记录…"
        />
        <custom-page-status
          v-else-if="!purchasesPage.loaded && purchasesPage.error"
          fill
          class="lc-fill-status"
          theme-class="care-state"
          kind="error"
          :title="purchasesPage.error"
          primary="重新加载"
          @primary="emit('more', 'purchases')"
        />
        <custom-page-status
          v-else-if="purchasesPage.loaded && !purchases.length"
          fill
          class="lc-fill-status care-empty-surface"
          theme-class="care-state"
          kind="empty"
          art="receipt"
          title="暂无购卡记录"
        />
        <template v-else>
          <view class="lc-list">
            <view
              v-for="item in purchases"
              :key="item.id"
              class="lc-card lc-purchase"
              :class="{ 'is-ended': item.endedTone }"
            >
              <view class="lc-purchase-top">
                <text class="lc-purchase-name">{{ item.name }}</text>
                <text class="lc-pill" :class="{ 'is-pending': item.pendingTone, 'is-muted': item.endedTone }">{{ item.stateLabel }}</text>
              </view>

              <view class="lc-purchase-meta">
                <text class="lc-purchase-no">尾号 {{ item.suffix }}</text>
              </view>

              <view class="lc-money-row">
                <text class="lc-money-due">{{ item.dueText }}</text>
                <text class="lc-money-paid" :class="{ 'is-unknown': !item.paidKnown }">{{ item.paidText }}</text>
              </view>
              <view class="lc-refund-line">{{ item.refundText }}</view>
              <view v-if="item.pendingTone" class="lc-more is-action" aria-role="button" hover-class="lc-tap"
                @tap.stop="emit('purchase', item.id)">{{ item.state === 'reserved' ? '继续付款' : '核对付款结果' }}</view>

              <view
                class="lc-foot"
                hover-class="lc-tap"
                aria-role="button"
                :aria-expanded="expandedId === item.id"
                @tap="emit('toggle', 'purchases', item.id)"
              >
                <view class="lc-period">
                  <text v-if="item.reconcileNote" class="lc-period-seg">{{ item.reconcileNote }}</text>
                  <text v-else class="lc-period-seg">{{ item.createdLabel }}</text>
                </view>
                <view class="lc-toggle">
                  <text>{{ expandedId === item.id ? '收起' : '详情' }}</text>
                  <text class="lc-chevron" :class="{ 'is-up': expandedId === item.id }" aria-hidden="true" />
                </view>
              </view>

              <view v-if="expandedId === item.id" class="lc-detail">
                <view class="lc-detail-row">
                  <text class="lc-detail-label">记录编号</text>
                  <text class="lc-detail-val is-break">{{ item.number }}</text>
                </view>
                <view class="lc-detail-row">
                  <text class="lc-detail-label">创建时间</text>
                  <text class="lc-detail-val">{{ item.createdLabel }}</text>
                </view>
                <view class="lc-detail-row">
                  <text class="lc-detail-label">记录状态</text>
                  <text class="lc-detail-val">{{ item.stateLabel }}</text>
                </view>
                <view class="lc-detail-row">
                  <text class="lc-detail-label">应付金额</text>
                  <text class="lc-detail-val">{{ item.dueAmount }}</text>
                </view>
                <view class="lc-detail-row">
                  <text class="lc-detail-label">实付金额</text>
                  <text class="lc-detail-val">{{ item.paidKnown ? item.paidAmount : item.paidText }}</text>
                </view>
                <view class="lc-detail-row">
                  <text class="lc-detail-label">退款状态</text>
                  <text class="lc-detail-val">{{ item.refundStatusLabel }}</text>
                </view>
                <view class="lc-detail-row">
                  <text class="lc-detail-label">已退金额</text>
                  <text class="lc-detail-val">{{ item.refundedAmount }}</text>
                </view>
                <view v-if="item.reconcileNote" class="lc-detail-note">{{ item.reconcileNote }}</view>
              </view>
            </view>
          </view>

          <view
            v-if="purchasesPage.loading"
            class="lc-more"
          >正在加载更多记录…</view>
          <view
            v-else-if="purchasesPage.error"
            class="lc-more is-error"
            hover-class="lc-tap"
            aria-role="button"
            @tap="emit('more', 'purchases')"
          >{{ purchasesPage.error }}</view>
          <view
            v-else-if="purchasesPage.hasMore"
            class="lc-more is-action"
            hover-class="lc-tap"
            aria-role="button"
            @tap="emit('more', 'purchases')"
          >已加载 {{ purchases.length }}+ 条 · 点此加载更多</view>
          <view v-else class="lc-more">已显示全部 {{ purchases.length }} 条购卡记录</view>
        </template>
      </view>
    </template>
  </view>
</template>

<style scoped lang="scss">
@import "../live-cards.scss";
</style>
