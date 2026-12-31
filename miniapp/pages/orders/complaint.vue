<script setup>
import { secondAppearance, thirdAppearance as third } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import { currentOrder } from '@/store/booking.js'
import { user as a, consume, toast } from '@/store/local.js'
import { complain, complaintEvent } from '@/utils/reviews.js'
import { localTime } from '@/utils/format.js'
const { order: o } = currentOrder(),
  order = o,
  type = ref(''),
  text = ref(''),
  images = ref([]),
  focus = ref(false),
  error = ref(''),
  withdraw = ref(''),
  more = ref(false)
const pending = computed(() => withdraw.value && o.value?.complaints?.find(c => c.no === withdraw.value && !c.closed))
watch(pending, (c) => {
  if (third.value && !c) withdraw.value = ''
}, { flush: 'sync' })
const events = ['响应', '进度', '结案']
function send() {
  if (!o.value || o.value.legacy || (o.value.complaints?.length && !more.value)) return
  error.value = consume('提交失败')
    ? '提交失败，输入已保留'
    : complain(a.value, o.value, {
        type: type.value,
        text: text.value,
        images: images.value,
        key: Date.now(),
      }) || ''
  if (error.value) {
    focus.value = !text.value.trim()
    return
  }
  more.value = false
  type.value = text.value = ''
  images.value = []
}
function change(no, event) {
  if (!o.value) return
  if (third.value && event === '撤销' && (!pending.value || pending.value.no !== no)) return
  const err = complaintEvent(a.value, o.value, no, event)
  if (err) toast(err)
  withdraw.value = ''
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { COMPLAINT_TYPES, useLiveComplaint } from './live-complaint.js'
const {
  order,
  items,
  expanded,
  formOpen,
  showForm,
  type,
  text,
  textLength,
  formError,
  notice,
  pendingAction,
  busy,
  uncertain,
  message: statusText,
  failed,
  reload,
  toggleCase,
  openForm,
  closeForm,
  selectType,
  requestSubmit,
  openWithdraw,
  cancelConfirm,
  confirmAction,
} = useLiveComplaint()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="withdraw ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="pendingAction ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <view class="care-page bc care-equity" :class="{ 'care-second': secondAppearance, 'adjust-third': third, 'case-third': third, 'care-empty-screen': !order, 'care-safe-end': !order }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !third" back title="订单投诉" /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <template v-if="o && !o.legacy"
      ><view v-if="third" class="current">
        <view class="lead">{{ o.name }}<text>{{ o.status }}</text></view>
        <view>订单号 {{ o.no }}</view>
      </view>
      <view v-else class="bc-hero"
        ><view class="bc-head">{{ o.name }}</view
        ><view class="bc-sub">{{ o.no }} · {{ o.status }}</view></view
      >
      <view v-if="!o.complaints?.length || more" class="bc-card">
        <view class="bc-title">需要解决的问题</view>
        <view v-if="secondAppearance" class="bc-note">私密反馈 · 仅供有权限的平台人员核实</view>
        <view class="bc-options"
          ><view
            v-for="s in ['服务过程', '收费问题', '隐私安全', '其他']"
            :key="s"
            class="bc-chip type"
            :class="{ 'bc-on': s === type }"
            aria-role="button" :aria-pressed="s === type"
            @tap="type = s"
            >{{ s }}</view
          ></view
        >
        <textarea
          class="case-text description"
          :focus="focus"
          :cursor-spacing="100"
          v-model="text"
          placeholder="请说明经过和诉求"
        />
        <custom-case-images v-model:images="images" />
        <view class="bc-note">{{ third ? '材料仅供平台核实。如需退款，请另从原单申请。' : '材料仅供平台核实。退款请另从本单申请，提交投诉不会直接退款。' }}</view>
        <view class="bc-alert" v-if="error">{{ error }}</view>
        <view class="bc-bar"><view class="bc-primary bc-grow send" @tap="send">提交投诉</view></view></view
      >
      <view v-for="c in o.complaints" :key="c.no" class="bc-card">
        <view v-if="secondAppearance" class="bc-note">投诉编号 {{ c.no }}</view>
        <view class="bc-between case-head"
          ><view class="bc-title">{{ c.type }}{{ secondAppearance || third ? '' : ' · ' + c.no }}</view
          ><text class="bc-link">{{ c.status }}</text></view
        >
        <template v-if="third">
          <view class="meta">投诉单 {{ c.no }} · {{ localTime(c.at) }} 提交</view>
          <view class="case-body">{{ c.text }}</view>
        </template>
        <view v-else class="bc-note">{{ localTime(c.at) }} 提交 · {{ c.text }}</view
        ><custom-case-images :images="c.images" readonly />
        <template v-if="third">
          <view v-if="!c.closed && !c.feedback" class="milestones">
            <view v-if="!c.responded" class="bc-between">首次响应期限<text>{{ localTime(c.first) }}</text></view>
            <view class="bc-between">处理反馈期限<text>{{ localTime(c.due) }}</text></view>
          </view>
          <view v-for="(r, i) in c.replies" :key="i" class="reply">
            <view class="meta">平台回复 · {{ localTime(r.at) }}</view>
            <view>{{ r.reply }}</view>
          </view>
          <view v-if="c.closed" class="meta">结束时间 {{ localTime(c.closed) }}</view>
        </template>
        <view v-else-if="!c.closed" class="bc-note"
          >首次响应期限 {{ localTime(c.first) }}<br />处理反馈期限 {{ localTime(c.due) }}</view
        >
        <template v-if="!third">
          <view v-for="(r, i) in c.replies" :key="i" class="bc-alert">{{ localTime(r.at) }} · {{ r.reply }}</view>
        </template>
        <template v-if="!c.closed"
          ><view class="bc-row withdraw" @tap="withdraw = c.no">撤销本次投诉<text>›</text></view>
          <picker class="events" :range="events" @change="change(c.no, events[$event.detail.value])"
            ><view class="dev">开发预览 · 客服答复 ›</view></picker
          ></template
        ></view
      >
      <view v-if="o.complaints?.[0]?.closed && !more" class="bc-card bc-line another" @tap="more = true"
        >提交其他问题</view
      >
      <custom-panel :second="secondAppearance" v-if="withdraw && (!third || pending)" title="撤销投诉" @close="withdraw = ''"
        ><view v-if="third" class="application">{{ pending.type }} · {{ pending.no }}</view>
        <view class="bc-note">将保留处理记录，其他未决售后仍会继续。确认撤销本次投诉吗？</view
        ><view class="bc-primary confirm" :data-no="withdraw" @tap="change(third ? $event.currentTarget.dataset.no : withdraw, '撤销')">确认撤销</view></custom-panel
      > </template
    ><view v-else class="bc-card">请从本人原单进入</view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <template v-if="order">
      <view v-if="third" class="current">
        <view class="lead">{{ order.name }}<text>{{ order.status }}</text></view>
        <view>订单号 {{ order.no }}</view>
      </view>
      <view v-else class="bc-hero">
        <view class="bc-head">{{ order.name }}</view>
        <view class="bc-sub">{{ order.no }} · {{ order.status }}</view>
      </view>
      <view v-if="notice" class="bc-alert bc-spaced live-banner">
        <view class="live-banner-text">{{ notice }}</view>
        <view v-if="uncertain" class="bc-link live-refresh" aria-role="button" @tap="reload">刷新最新记录</view>
      </view>
      <view v-if="showForm" class="bc-card">
        <view class="bc-between live-head">
          <view class="bc-title">需要解决的问题</view>
          <view v-if="items.length" class="live-link-btn" aria-role="button" @tap="closeForm">收起</view>
        </view>
        <view class="bc-options">
          <view
            v-for="s in COMPLAINT_TYPES"
            :key="s"
            class="bc-chip type"
            :class="{ 'bc-on': s === type, 'bc-muted': busy || uncertain }"
            aria-role="button"
            :aria-pressed="s === type"
            @tap="selectType(s)"
            >{{ s }}</view
          >
        </view>
        <textarea
          class="case-text description"
          :maxlength="-1"
          :disabled="busy || uncertain"
          :cursor-spacing="100"
          v-model="text"
          placeholder="请说明经过和诉求（不含手机号或证件号）"
        />
        <view class="bc-between live-meta">
          <view class="bc-note">本次只提交文字投诉，不会发起退款。</view>
          <text class="live-count">{{ textLength }}/300</text>
        </view>
        <view v-if="formError" class="bc-alert">{{ formError }}</view>
        <view class="live-submit">
          <view
            class="bc-primary send"
            :class="{ 'bc-muted': busy || uncertain }"
            aria-role="button"
            @tap="requestSubmit"
            >{{ busy ? '处理中…' : '提交投诉' }}</view
          >
        </view>
      </view>
      <view v-for="c in items" :key="c.no" class="bc-card">
        <view class="bc-between case-head">
          <view class="bc-title">{{ c.type }}</view>
          <text class="bc-link status">{{ c.statusLabel }}</text>
        </view>
        <view class="meta">投诉单 {{ c.no }} · {{ c.submittedAt }} 提交</view>
        <view class="case-body" :class="{ 'live-clamp': !expanded[c.no] }">{{ c.description }}</view>
        <view class="bc-between live-case-bar">
          <view class="live-link-btn" aria-role="button" @tap="toggleCase(c.no)">{{ expanded[c.no] ? '收起详情' : '查看详情' }}</view>
          <view
            v-if="c.canWithdraw"
            class="live-link-btn withdraw-btn"
            :class="{ 'bc-muted': busy || uncertain }"
            aria-role="button"
            @tap="openWithdraw(c.no)"
            >撤销投诉</view
          >
          <view
            v-else-if="c.staleVersion"
            class="live-link-btn"
            aria-role="button"
            @tap="reload"
            >刷新后撤销</view
          >
        </view>
        <view v-if="expanded[c.no]" class="live-detail">
          <view class="milestones">
            <view class="bc-between">提交时间<text>{{ c.submittedAt }}</text></view>
            <template v-if="c.open">
              <view class="bc-between">首次响应期限<text>{{ c.respondBy }}</text></view>
              <view class="bc-between">处理反馈期限<text>{{ c.resolveBy }}</text></view>
            </template>
            <view v-if="c.withdrawnAt" class="bc-between">撤销时间<text>{{ c.withdrawnAt }}</text></view>
            <view v-if="c.closedAt" class="bc-between">结案时间<text>{{ c.closedAt }}</text></view>
          </view>
          <view v-if="c.updates.length" class="live-updates">
            <view v-for="(u, i) in c.updates" :key="i" class="reply">
              <view class="meta">{{ u.label }} · {{ u.at }}</view>
              <view v-if="u.reply" class="live-reply-text">{{ u.reply }}</view>
              <view v-if="u.nextStep" class="live-next">下一步：{{ u.nextStep }}</view>
            </view>
          </view>
          <view v-else class="meta">暂无处理进展</view>
        </view>
      </view>
      <view
        v-if="items.length && !formOpen && !uncertain"
        class="bc-card bc-line another"
        aria-role="button"
        @tap="openForm"
        >提交其他问题</view
      >
      <custom-panel
        v-if="pendingAction"
        sensitive
        :second="secondAppearance"
        :title="pendingAction.kind === 'create' ? '确认提交投诉' : '确认撤销投诉'"
        @close="cancelConfirm"
      >
        <template v-if="pendingAction.kind === 'create'">
          <view class="live-summary">
            <view class="live-summary-head">{{ pendingAction.type }}</view>
            <view class="live-summary-body">{{ pendingAction.description }}</view>
          </view>
          <view class="bc-note">确认提交这笔订单的投诉？提交后不会自动退款。</view>
        </template>
        <template v-else>
          <view class="application">{{ pendingAction.type }} · {{ pendingAction.no }}</view>
          <view class="bc-note">将保留处理记录，确认撤销本次投诉吗？</view>
        </template>
        <view class="bc-between live-confirm-bar">
          <view class="bc-line bc-grow" aria-role="button" @tap="cancelConfirm">取消</view>
          <view class="bc-primary bc-grow confirm" aria-role="button" @tap="confirmAction">{{ pendingAction.kind === 'create' ? '确认提交' : '确认撤销' }}</view>
        </view>
      </custom-panel>
    </template>
    <custom-page-status v-else fill class="care-empty-panel" theme-class="care-state" :kind="failed ? 'error' : 'page'" :title="statusText"
      :primary="failed ? '重新加载' : ''" @primary="reload" />
    <!-- #endif -->
  </view>
</template>

<style scoped lang="scss">
@import "./case.scss";
@import "./case-third.scss";
/* #ifndef PEIZHEN_PREVIEW */
@import "./live-complaint.scss";
/* #endif */
.case-third {
  .type { flex:1 0 40%; font-size:max(14px,28rpx); }
  .milestones { color:var(--care-muted); font-size:max(13px,26rpx); margin:22rpx 0; line-height:1.9; }
  .milestones .bc-between { flex-wrap:wrap; }
  .reply { margin:18rpx 0; padding:18rpx 22rpx; background:#f3f9f9; border-radius:14rpx; line-height:1.6; }
  .reply .meta { margin-bottom:6rpx; color:var(--care-link); }
  .withdraw { margin-top:20rpx; padding:0; border:0; border-top:1px solid #edf0f4; }
  .another { padding-block:16rpx; margin:20rpx 24rpx; }
}
</style>
