<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { orderMoney } from '@/utils/orders.js'
import OrderFields from './components/order_fields.vue'
import { ref, computed, watch } from 'vue'
import { onHide } from '@dcloudio/uni-app'
import DetailSecond from './components/detail_second.vue'
import { demoMode } from '@/store/session.js'
import { invitationTime, staffMoney } from '@/utils/staff-display.js'
import { useStaffOrder } from '@/store/staff.js'
import { careIcons } from '@/config/care-icons.js'
import { go, back, toast } from '@/store/local.js'
import { localTime } from '@/utils/format.js'
import { selectPhoto } from '@/utils/native.js'
import { toMs, dateKey } from '@/utils/schedule.js'
const { member: p, row: r, shown, at, time, act, message, fields, reveal, closeFields, open, tick } = useStaffOrder()
const panel = ref(''),
  reason = ref(''),
  photo = ref(''),
  date = ref(''),
  departure = ref(''),
  journey = ref('')
const secondCompensation = computed(() => secondAppearance.value && r.value?.stage === 'compensation')
const secondDetail = computed(() => secondAppearance.value && !secondCompensation.value)
const invitation = computed(() => r.value?.stage === 'invite')
const deadline = computed(() => invitation.value ? invitationTime(r.value.until, at.value) : null)
const live = computed(() => r.value?.stage === 'active')
const action = computed(() => (invitation.value ? '拒接' : r.value?.started ? '申请交接' : '申请退出'))
const decision = computed(() => {
  const order = r.value
  if (!shown.value || !order || (!invitation.value && !live.value)) return ''
  if (order.exit === '待审核' || order.handover) return ''
  return [order.no, order.version, order.round, order.stage, order.status, order.started, order.arrived,
    order.exit, order.restricted, order.warning, order.missing, action.value].join('|')
})
let openedFor = ''
function dismiss() {
  if (!panel.value) return
  if (secondAppearance.value) message.value = ''
  panel.value = reason.value = openedFor = ''
}
watch(decision, () => {
  if (secondAppearance.value && panel.value && openedFor !== decision.value) dismiss()
}, { flush: 'sync' })
onHide(() => { if (secondAppearance.value) dismiss() })
function request() {
  if (secondAppearance.value) {
    tick()
    if (!decision.value || panel.value || fields.value.length) return
    openedFor = decision.value
  }
  panel.value = action.value
  reason.value = ''
}
function submit() {
  if (secondAppearance.value) {
    tick()
    if (!openedFor || openedFor !== decision.value || panel.value !== action.value) return dismiss()
  }
  const name = panel.value
  if (!act(name, { reason: reason.value })) return
  dismiss()
  if (name === '拒接') back()
  else toast('已提交客服，原安排保留')
}
async function choose() {
  const path = await selectPhoto()
  if (path && r.value) photo.value = path
}
function compensation() {
  if (
    act('申请补偿', {
      reason: reason.value,
      journey: journey.value,
      departure: toMs(date.value || dateKey(time.value), departure.value),
      photo: photo.value,
    })
  )
    toast('已提交补偿申请')
}
function accept() {
  if (secondAppearance.value && panel.value) return
  if (act('接受')) toast('已接单')
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveDetail from './components/live_detail.vue'
import { useLiveStaffDetail } from './live-detail.js'
const {
  kind,
  ready,
  loading,
  busy,
  error,
  invalidQuery,
  terminalError,
  canRetry,
  detail,
  expired,
  deadlineLabel,
  deadlineUrgent,
  canRespond,
  resting,
  notice,
  noticeTone,
  confirming,
  declineReason,
  declineError,
  declineOptions,
  submittedResult,
  reload,
  openTask,
  goBack,
  openAccept,
  openDecline,
  pickDeclineReason,
  cancelConfirm,
  submitDecision,
} = useLiveStaffDetail()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel || fields.length ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-work" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header"
      ><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="invitation ? '邀请详情' : '服务单详情'"
    /></view>
    <template v-if="r && p">
      <DetailSecond v-if="secondDetail" class="staff-detail" :order="r" :deadline="deadline"
        :message="message" :action="decision ? action : ''" @request="request" @reveal="reveal()"
        @help="act('求助', { reason: '缺少材料' })" @income="go('staff/income')"
        @review="go('orders/review', { no: r.no })" />
      <view v-else-if="secondCompensation" class="bc-hero">
        <view class="bc-between">
          <text class="bc-head">{{ r.name }}</text><text class="bc-tag">已取消</text>
        </view>
        <view class="bc-sub">原服务单 {{ r.no }}</view>
        <view class="bc-sub">{{ r.time }} · {{ r.area }}</view>
      </view>
      <view v-else class="bc-hero">
        <view class="bc-between"
          ><view class="bc-head">{{ r.title }}</view>
          <text v-if="deadline" class="deadline" :class="{ urgent: deadline.urgent }">{{ deadline.label }}</text></view
        >
        <view class="bc-sub">{{
          invitation
            ? '请在倒计时结束前处理，超时后邀请自动撤回'
            : r.stage === 'history'
              ? '服务已结束，敏感资料已收回'
              : r.stage === 'compensation'
                ? '原服务已取消，可申请出发或到场补偿'
                : r.missing.length
                  ? '人员已接单，等待下单人补齐并授权材料'
                  : r.started
                    ? '服务进行中'
                    : r.arrived
                      ? '已签到，等待验证开始'
                      : '到场后请先签到，再验证开始'
        }}</view>
      </view>
      <view
        v-if="!secondDetail && (message || r.warning || r.restricted || (invitation && p.rest))"
        class="bc-alert bc-spaced"
        >{{ message || r.restricted || r.warning || '休息中，请先在工作台恢复接单' }}</view
      >
      <view v-if="!secondAppearance" class="bc-card">
        <view class="bc-between"
          ><view class="field-title">{{ r.name }}</view
          ><text class="bc-tag">{{ r.type }}</text></view
        >
        <view class="meta"
          ><image :src="careIcons.calendar" />{{ r.time }} 至 {{ localTime(r.end).slice(5) }}</view
        >
        <view class="meta"><image :src="careIcons.pin" />{{ r.area }}</view>
        <view class="meta"><image :src="careIcons.person" />{{ r.person }} {{ r.ability || '' }}</view>
        <view class="bc-rule" />
        <view class="bc-between"
          ><text class="bc-note">订单号</text><text class="bc-small">{{ r.no }}</text></view
        >
        <template v-if="invitation || live">
          <view class="bc-between"
            >预估基础佣金<text class="bc-money">{{ staffMoney(r.estimate) }}</text></view
          >
          <view class="bc-note">{{ r.formula }}，有争议时暂停结算</view>
        </template>
      </view>
      <view v-if="!secondAppearance && live" class="bc-card">
        <view class="bc-title">履约进度</view>
        <view class="bc-row" v-if="r.task">{{ r.task }} · {{ r.delivery }}</view>
        <view class="bc-alert" v-if="r.missing.length"
          >待补材料 · {{ r.missing.join('、') }}。未齐前请勿开始。</view
        >
        <view class="bc-row reveal" v-if="!r.restricted" @tap="reveal()"
          >本单授权资料<text class="status">按需查看 ›</text></view
        >
        <view class="bc-row"
          >到场签到<text>{{ r.arrived ? localTime(r.arrived) : r.checkin || '未签到' }}</text></view
        >
        <view v-if="r.late" class="bc-note">实际到场晚 {{ r.late }} 分钟，已提醒客服核实。</view>
        <view v-if="r.started" class="bc-row"
          >验证开始<text>{{ localTime(r.started) }}</text></view
        >
        <view v-if="r.help || r.exit || r.handover" class="bc-alert"
          >{{ r.help || r.handover || '退出申请 · ' + r.exit }} {{ r.exitResult || '' }}</view
        >
        <view v-if="r.missing.length" class="backlink" @tap="act('求助', { reason: '缺少材料' })"
          >缺少材料，联系平台处理 ›</view
        >
        <view v-if="r.exit !== '待审核' && !r.handover" class="backlink request" :class="{ 'bc-bad': !r.started }" @tap="request"
          >{{ action }} ›</view
        >
      </view>
      <view v-if="!secondAppearance && r.stage === 'history'" class="bc-card">
        <view class="bc-title">服务记录</view>
        <view class="bc-note">{{
          r.paused
            ? '自动完成已暂停，等待客服处理'
            : r.early
              ? '提前结束，已处理'
              : r.completeAt
                ? '已提交完成，等待用户确认'
                : '用户信息已隐藏'
        }}</view>
      </view>
      <view v-if="r.stage === 'compensation'" class="bc-card">
        <view class="bc-title">出发与到场补偿</view>
        <view v-if="secondCompensation" class="bc-note">核准后计入本人平台余额，不抵扣用户退款。外部转账须另行申请提现。</view>
        <view v-if="r.compensation" class="bc-alert result"
          >{{ r.compensation }} {{ r.result || '' }}
          <view v-if="r.compensationAmount"
            >{{ secondCompensation ? '¥' + orderMoney(r.compensationAmount) : staffMoney(r.compensationAmount) }} · 流水 {{ r.compensationFund }}</view
          >
        </view>
        <template v-else>
          <view class="bc-note">已出发或到场且未开始服务可申请，金额由平台核实，不影响用户退款。</view>
          <view class="bc-row"
            >出发时间<picker mode="date" @change="date = $event.detail.value"
              >{{ date || dateKey(time) }} ›</picker
            >
            <picker class="departure" mode="time" @change="departure = $event.detail.value"
              >{{ departure || '选择时间' }} ›</picker
            ></view
          >
          <input class="bc-input journey" :cursor-spacing="100" placeholder="行程说明" v-model="journey" />
          <input class="bc-input cause" :cursor-spacing="100" placeholder="申请原因" v-model="reason" />
          <view class="bc-row" @tap="choose"
            >出发凭证<text>{{ photo ? '已选择' : '选择图片' }} ›</text></view
          >
          <picker
            v-if="demoMode"
            class="sample"
            :range="['载入虚构行程凭证']"
            @change="photo = '/static/care/three.png'"
            ><view class="bc-note">开发预览 · 虚构凭证 ›</view></picker
          >
          <view class="bc-primary compensation" @tap="compensation">提交补偿申请</view>
        </template>
      </view>
      <view
        v-if="(!secondAppearance && r.stage === 'history') || r.stage === 'compensation'"
        class="bc-card bc-row income"
        @tap="go('staff/income')"
        >我的收入<text class="bc-link">查看明细 ›</text></view
      >
      <view
        v-if="!secondAppearance && r.status === '已完成'"
        class="bc-card bc-row review"
        @tap="go('orders/review', { no: r.no })"
        >评价下单人<text class="bc-link">仅平台可见 ›</text></view
      >
      <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
      <view class="bc-bar" v-if="invitation">
        <view class="bc-line reject" aria-role="button" @tap="request">拒绝邀请</view>
        <view v-if="secondDetail && r.warning" class="bc-grow">
          <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
        </view>
        <view v-else class="bc-primary bc-grow accept" aria-role="button" :class="{ 'bc-muted': p.rest }" @tap="accept">接受邀请</view>
      </view>
      <view class="bc-bar" v-if="live">
        <view :class="{ 'bc-grow': secondDetail && !r.started && (r.restricted || r.missing.length) }">
          <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
        </view>
        <view class="bc-primary bc-grow next" v-if="r.started" @tap="open('service')">服务中与结束</view>
        <view
          class="bc-primary bc-grow next"
          v-else-if="!r.restricted && !r.missing.length"
          @tap="open('arrival')"
          >{{ r.arrived ? '验证开始' : r.checkin === '客服核实中' ? '查看签到进度' : '到场签到' }}</view
        >
        <text v-else-if="!secondAppearance" class="bc-small">等待核实</text>
      </view>
      <order-fields
        class="privacy" :second="secondDetail"
        :fields="fields"
        :urgent="r.urgent"
        @close="closeFields"
        @urgent="reveal(true)"
      />
      <custom-panel class="decision" v-if="panel" :title="panel" :second="secondDetail" @close="dismiss">
        <view v-if="secondDetail" class="decision-note">{{ invitation ? '拒接后释放预留时段，由客服重新安排。' :
          r.started ? '请说明交接原因，客服确认前仍由你负责本单。' : '审核通过前，原安排仍然保留。' }}</view>
        <view v-else class="bc-note">{{
          invitation ? '拒接后释放本次预留时段，安排交回客服处理。' : '请说明原因，客服核实前保留原安排。'
        }}</view>
        <view v-if="invitation" class="bc-options">
          <view
            v-for="s in ['时间冲突', '距离过远', '临时有事']"
            :key="s"
            class="bc-chip reason"
            :class="{ 'bc-on': reason === s }"
            @tap="reason = s"
            >{{ s }}</view
          >
        </view>
        <textarea class="bc-input explain" v-model="reason" :fixed="secondDetail" :cursor-spacing="100"
          :placeholder="secondDetail && invitation ? '请选择或填写拒接原因' : '填写原因'" />
        <view class="bc-primary confirm" :class="{ decline: invitation }" @tap="submit">{{ invitation ? '确认拒接' : '提交申请' }}</view>
      </custom-panel>
    </template>
    <view v-else-if="secondAppearance" class="unavailable">
      <image src="/static/care/order-blank.svg" aria-hidden="true" />
      <view class="bc-title">安排已失效</view>
      <view>邀请已结束、安排已变更或当前身份无权查看。</view>
      <view class="return" aria-role="button" hover-class="bc-press" @tap="back">返回 ›</view>
    </view>
    <view v-else class="bc-card"
      ><view class="bc-title">安排已失效</view
      ><view class="bc-note">邀请已结束、安排已变更或当前身份无权查看。</view
      ><view class="bc-line" @tap="back">返回</view></view
    >
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="confirming ? 'overflow:hidden' : ''" />
  <LiveDetail class="live-detail-content"
    :second="!!secondAppearance"
    :third="!!thirdAppearance"
    :kind="kind"
    :ready="ready"
    :loading="loading"
    :busy="busy"
    :error="error"
    :invalid-query="invalidQuery"
    :terminal-error="terminalError"
    :can-retry="canRetry"
    :detail="detail"
    :expired="expired"
    :deadline-label="deadlineLabel"
    :deadline-urgent="deadlineUrgent"
    :can-respond="canRespond"
    :resting="resting"
    :notice="notice"
    :notice-tone="noticeTone"
    :confirming="confirming"
    :decline-reason="declineReason"
    :decline-error="declineError"
    :decline-options="declineOptions"
    :submitted-result="submittedResult"
    @task="openTask"
    @reload="reload"
    @back="goBack"
    @accept="openAccept"
    @decline="openDecline"
    @pick-reason="pickDeclineReason"
    @cancel-confirm="cancelConfirm"
    @submit-decision="submitDecision"
  />
  <!-- #endif -->
</template>
<style scoped lang="scss">
/* #ifdef PEIZHEN_PREVIEW */
@import "../orders/case.scss";
.care-work .decline { background:#ac412b; }
.care-work .reject { border-color:#e3b8ab; color:#a63e28; }
.care-second .bc-tag { background:var(--care-tint); color:var(--care-link); }
.care-second .result { color:var(--care-link); font-size:27rpx; }
.care-second .bc-input { min-height:44px; background:#faf8f6; padding:0 20rpx; margin-top:14rpx; }
.care-second .compensation { margin-top:20rpx; }
.care-second .reject { border:0; color:var(--care-link); background:transparent; }
.care-second .decline { background:var(--care-action); }
.decision-note { padding:20rpx 24rpx; background:var(--care-tint); color:var(--care-link); border-radius:9rpx; font-size:max(13px,27rpx); line-height:1.6; }
.care-second .bc-options { display:flex; gap:12rpx; flex-wrap:wrap; margin-top:16rpx; }
.care-second .reason { flex:1; white-space:nowrap; padding:0 6rpx; font-size:max(13px,26rpx); min-height:44px; }
.care-second .explain { margin:20rpx 0; padding:20rpx; text-align:left; border-radius:9rpx; color:var(--care-text); line-height:1.55; }
.unavailable { text-align:center; color:var(--care-muted); padding:46rpx 24rpx; font-size:max(12px,25rpx); }
.unavailable image { width:176rpx; height:184rpx; margin-bottom:21rpx; }
.return { line-height:48px; color:var(--care-link); font-size:15px; }
.care-third .meta { align-items:flex-start; font-size:14px; }
.care-third .meta image { margin-top:6rpx; flex:none; }
.care-third .bc-rule { background:var(--care-border); margin:24rpx 0; }
.care-third .reveal { font-weight:500; }
.care-third .bc-bar .reject { color:#a63e28; border-color:#e3b8ab; }
/* #endif */
</style>
