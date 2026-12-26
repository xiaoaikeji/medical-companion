<script setup>
import { secondAppearance, thirdAppearance as third } from '@/store/appearance.js'
import { computed, ref, watch } from 'vue'
import { currentOrder } from '@/store/booking.js'
import { user as a, consume, toast } from '@/store/local.js'
import { complain, complaintEvent } from '@/utils/reviews.js'
import { localTime } from '@/utils/format.js'
const { order: o } = currentOrder(),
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
</script>
<template>
  <page-meta :page-style="withdraw ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-equity" :class="{ 'care-second': secondAppearance, 'adjust-third': third, 'case-third': third }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !third" back title="订单投诉" /></view>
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
  </view>
</template>

<style scoped lang="scss">
@import "./case.scss";
@import "./case-third.scss";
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
