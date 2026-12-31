<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { ref, computed, watch } from 'vue'
import { currentOrder } from '@/store/booking.js'
import { user } from '@/store/local.js'
import { orderMoney as money } from '@/utils/orders.js'
import { localTime, minute } from '@/utils/format.js'
import { requestExtra, approveExtra, payExtra, extraBlockReason } from '@/utils/fulfillment.js'
import { finish } from '@/utils/booking.js'
const { order: o } = currentOrder()
const unit = computed(() => o.value?.item.extraUnitMinutes ?? 60)
const units = ref(1),
  mode = ref(0),
  message = ref('')
const queryChoice = ref(0)
const queryEvents = ['仍在核实', '确认补款到账', '确认未付并关单']
const blocked = computed(() => extraBlockReason(user.value, o.value))
const phase = computed(() => o.value?.extra?.status || '申请加时')
const querying = computed(() => phase.value === '核实中' || (phase.value === '待补款' && !!blocked.value))
const canDismiss = computed(() => {
  const d = o.value
  return d?.status === '服务中' && d.extra?.status === '待双方确认' &&
    !d.extra.no && !d.extra.paymentNo && !d.reserved
})
const action = computed(() => {
  if (querying.value) return '查询原补款'
  if (blocked.value) return ''
  if (phase.value === '申请加时') return '申请加时'
  if (phase.value === '待双方确认' && o.value.extra.by === '人员') return '同意加时'
  if (phase.value === '待补款') return '确认微信补款'
  return ''
})
// 预估使用本单计费单位。非法输入不展示虚构金额或越界日期。
const extension = computed(() => {
  const d = o.value
  if (!d) return null
  const count = Number(units.value)
  if (!d.extra && (!Number.isSafeInteger(count) || count < 1)) return null
  const minutes = d.extra?.minutes ?? count * unit.value
  const amount = d.extra?.amount ?? count * Math.round(d.item.extra * 100)
  const end = finish(d) + minutes * minute
  if (!Number.isSafeInteger(minutes) || !Number.isSafeInteger(amount) || !Number.isFinite(new Date(end + 480 * minute).getTime())) return null
  return { minutes, amount, end }
})
const events = ['正常补款', '排班冲突', '补款核实中', '确认未付并关单', '到账时冲突']
// 同一位置会换成下一步操作。原单、申请或可办状态改变后，旧按钮和选择器都失效。
const step = ref(0)
watch(
  () => [o.value, o.value?.version, o.value?.extra, o.value?.extra?.paymentNo, phase.value, blocked.value],
  () => {
    step.value++
    mode.value = queryChoice.value = 0
    message.value = ''
  },
  { flush: 'sync' }
)
function isCurrent(event) {
  const data = event?.currentTarget?.dataset
  return data && Number(data.step) === step.value && data.phase === phase.value
}
function simulate(event) {
  if (!isCurrent(event)) return
  if (querying.value) queryChoice.value = +event.detail.value
  else mode.value = +event.detail.value
}
function dismiss(event) {
  if (isCurrent(event) && canDismiss.value) o.value.extra = null
}
let lastTap = -Infinity
function submit(event) {
  const d = o.value
  if (!d || !isCurrent(event) || !action.value) return
  if (Number.isFinite(event.timeStamp)) {
    if (event.timeStamp - lastTap < 400) return
    lastTap = event.timeStamp
  }
  const a = user.value
  const conflict = !querying.value && (mode.value === 1 || mode.value === 4)
  const previous = d.scenario
  if (conflict) d.scenario = '下一单占用'
  try {
    if (!d.extra) message.value = requestExtra(a, d, Number(units.value), '下单人')
    else if (d.extra.status === '待双方确认') message.value = approveExtra(a, d, '下单人')
    else if (querying.value)
      message.value = payExtra(a, d, ['核实中', '成功', '关单'][queryChoice.value], true, d.extra.paymentNo)
    else
      message.value = payExtra(
        a,
        d,
        mode.value === 2 ? '核实中' : mode.value === 3 ? '关单' : '成功'
      )
  } finally {
    if (conflict) d.scenario = previous
    mode.value = queryChoice.value = 0
  }
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useLiveExtra } from './live-extra.js'
const {
  quickMinutes,
  order,
  overtime,
  supplements,
  supplementsVerified,
  highlightedSupplementNo,
  uncertainPaymentSegment,
  unresolvedSupplements,
  payableSupplement,
  queryableSupplement,
  blockedReason,
  ineligible,
  canView,
  phase,
  phaseTitle,
  minutesInput,
  preview,
  pendingConfirm,
  formError,
  notice,
  noticeTone,
  needsVerification,
  verificationMessage,
  previewing,
  submitting,
  preparingSupplementPay,
  payingSupplement,
  queryingSupplement,
  reloading,
  busy,
  canCompose,
  canAct,
  statusText,
  failed,
  setQuickMinutes,
  requestPreview,
  requestPropose,
  requestAgree,
  requestDecline,
  requestCreateSupplement,
  requestPaySupplement,
  querySupplementPayment,
  cancelConfirm,
  confirmAction,
  acknowledgeVerification,
  reload,
  openOriginalOrder,
} = useLiveExtra()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="o && (o.extra || (o.item.extra && (o.status === '服务中' || o.segments.length)))" class="care-page bc" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="加时与补款" /></view>
    <view v-if="thirdAppearance" class="current">
      <view class="lead">{{ o.name }}<text>{{ o.person }}</text></view>
      <view>{{ o.ended ? '实际结束' : '当前预计结束' }}　{{ localTime(o.ended || finish(o)) }}</view>
    </view>
    <view v-if="secondAppearance" class="bc-hero">
      <view class="bc-head">{{ phase === '核实中' ? '补款核实中' : o.extra ? o.extra.status : '加时与补款' }}</view>
      <view class="bc-sub">{{ o.name }} · {{ o.person }}</view>
    </view>
    <view class="bc-card">
      <view v-if="!secondAppearance && !thirdAppearance" class="bc-title">{{ o.name }} · {{ o.person }}</view>
      <view class="bc-row"
        >原单<text>{{ o.no }}</text></view
      >
      <view class="bc-row" v-if="!thirdAppearance">{{ secondAppearance && o.ended ? '实际结束' : '当前预计结束' }}<text>{{ localTime(secondAppearance && o.ended ? o.ended : finish(o)) }}</text></view
      >
      <view v-if="blocked && (o.status === '服务中' || o.extra)" class="bc-alert">
        {{ blocked }}{{ querying ? '。仅可查原补款。' : '。' }}
      </view>
    </view>
    <view class="bc-card" v-if="o.extra || !blocked">
      <view v-if="thirdAppearance" class="bc-title">{{ !o.extra ? (o.segments.length ? '再次加时试算' : '选择加时时长') : phase === '核实中' ? '补款核实中' : o.extra.status }}</view>
      <view v-if="thirdAppearance && o.extra" class="bc-note">{{ o.extra.by === '人员' ? '服务人员' : o.extra.by }}发起</view>
      <view v-if="!thirdAppearance" class="bc-title">{{ o.extra ? (secondAppearance && o.extra.by === '人员' ? '服务人员' : o.extra.by) + '发起' : '选择加时时长' }}<text v-if="o.extra && !secondAppearance"> · {{ o.extra.status }}</text></view>
      <view class="bc-options" v-if="!o.extra"
        ><view
          class="bc-chip unit"
          v-for="i in [1, 2, 3]"
          :key="i"
          :class="{ 'bc-on': units === i }"
          @tap="units = i"
          >{{ i*unit }} 分钟</view
        ></view
      >
      <view v-if="!o.extra" class="bc-row">购买份数<input v-model.number="units" type="number" placeholder="填写计费单位数" :cursor-spacing="100"/></view>
      <template v-if="thirdAppearance">
        <template v-if="extension">
          <view class="bc-row amount">{{ o.extra ? '加时' : '拟加时' }} {{ extension.minutes }} 分钟<text class="bc-money">¥{{ money(extension.amount) }}</text></view>
          <view class="bc-row" v-if="!blocked">补款生效后结束<text>{{ localTime(extension.end) }}</text></view>
        </template>
        <view v-else class="bc-alert">请核对加时份数和时长</view>
      </template>
      <view v-else class="bc-row"
        >{{ blocked ? '申请加时' : '延长' }} {{ o.extra ? o.extra.minutes : (Number(units)||0) * unit }} 分钟<text class="bc-money"
          >¥{{ o.extra ? money(o.extra.amount) : money((Number(units)||0)*Math.round(o.item.extra*100)) }}</text
        ></view
      >
      <view v-if="!thirdAppearance && !blocked" class="bc-row"
        >补款生效后结束<text>{{
          localTime(finish(o) + (o.extra ? o.extra.minutes : (Number(units)||0) * unit) * minute)
        }}</text></view
      >
      <view v-if="!blocked" class="bc-note"
        ><template v-if="thirdAppearance">每 {{ unit }} 分钟 ¥{{ o.item.extra }}，双方同意后单独补款。仍由原人员服务，不用优惠、积分或次卡。</template>
        <template v-else>按原约定每 {{unit}} 分钟 ¥{{ o.item.extra }}，双方确认后独立补款。无优惠，不用积分和次卡，不再派人。</template></view
      >
      <view v-if="o.extra && o.extra.no" class="bc-note"
        >补款单 {{ o.extra.no }}<view>支付编号 {{ o.extra.paymentNo }}</view></view
      >
      <view class="bc-alert" v-if="message">{{ message }}</view>
      <view v-if="canDismiss" class="bc-line dismiss" :data-step="step" :data-phase="phase" @tap="dismiss"
        >放弃本次加时</view
      >
    </view>
    <view class="bc-card" v-if="o.segments.length"
      ><view class="bc-title">分段记录</view>
      <view v-for="x in o.segments" :key="x.no"
        ><view class="bc-row"
          >{{ x.minutes }} 分钟 · {{ (secondAppearance || thirdAppearance) && x.status === '款项待客服核实' ? '已收款，未延长，待客服核实' : x.status }}<text>¥{{ money(x.amount) }}</text></view
        ><view class="bc-note">{{ x.no }} · {{ x.paymentNo }}</view></view
      >
    </view>
    <picker v-if="!blocked || querying" :data-step="step" :data-phase="phase" :range="querying ? queryEvents : events" :value="querying ? queryChoice : mode" @change="simulate"
      ><view class="bc-note bc-spaced">开发预览 · {{ querying ? queryEvents[queryChoice] : events[mode] }} ›</view></picker
    >
    <view class="bc-bar" v-if="action || (!blocked && phase === '待双方确认')">
      <view v-if="action" class="bc-primary bc-grow submit" :data-step="step" :data-phase="phase" @tap="submit">{{ action }}</view>
      <view v-else class="bc-note">等待服务人员同意</view>
    </view>
  </view>
  <view v-else class="care-page" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="加时与补款" /></view>
    <view class="bc-card">当前无法查看加时，请返回原单核实。</view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="pendingConfirm ? 'overflow:hidden' : ''" />
  <view
    v-if="canView"
    class="care-page bc live-extra"
    :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="加时与补款" />
    </view>
    <view v-if="thirdAppearance && order" class="current">
      <view class="lead">{{ order.name }}<text>{{ order.status }}</text></view>
      <view>当前预计结束　<text class="time-value">{{ overtime.expectedEndText }}</text></view>
    </view>
    <view v-else-if="secondAppearance && order" class="bc-hero">
      <view class="bc-head">{{ phaseTitle }}</view>
      <view class="bc-sub">{{ order.name }} · {{ order.status }}</view>
    </view>

    <view class="bc-card">
      <view v-if="!secondAppearance && !thirdAppearance && order" class="bc-title summary-title">
        {{ order.name }} · {{ order.status }}
      </view>
      <view class="bc-row">
        <text class="field-label">原单号</text>
        <text class="bc-val order-no">{{ order ? order.no : overtime.number }}</text>
      </view>
      <view v-if="!thirdAppearance" class="bc-row">
        <text class="field-label">当前预计结束</text>
        <text class="bc-val time-value">{{ overtime.expectedEndText }}</text>
      </view>
    </view>

    <view
      v-if="notice && !needsVerification"
      class="bc-alert bc-spaced"
      :class="{
        'notice-success': noticeTone === 'success',
        'notice-info': noticeTone === 'info',
        'notice-warning': noticeTone === 'warning',
      }"
      :role="noticeTone === 'warning' ? 'alert' : 'status'"
    >{{ notice }}</view>

    <template v-if="needsVerification">
      <view class="bc-alert bc-spaced notice-warning" role="alert">{{ verificationMessage }}</view>
      <view class="bc-card">
        <view class="bc-title">最新已核对状态</view>
        <view class="bc-row">
          <text class="field-label">预计结束</text>
          <text class="bc-val time-value">{{ overtime.expectedEndText }}</text>
        </view>
        <view class="bc-row">
          <text class="field-label">当前进度</text>
          <text class="bc-val">{{ phaseTitle }}</text>
        </view>
        <template v-if="overtime.plan">
          <view class="bc-row">
            <text class="field-label">发起方</text>
            <text class="bc-val">{{ overtime.fromLabel }}</text>
          </view>
          <view class="bc-row">
            <text class="field-label">加时方案</text>
            <text class="bc-val">{{ overtime.plan.minutes }} 分钟 · ¥{{ overtime.plan.payableText }}</text>
          </view>
          <view class="bc-row">
            <text class="field-label">拟延长时段</text>
            <text class="bc-val time-value">{{ overtime.plan.period }}</text>
          </view>
        </template>
        <view class="verify-actions">
          <view class="bc-line verify-btn" aria-role="button" @tap="reload">重新加载</view>
          <view class="bc-primary verify-btn" aria-role="button" @tap="acknowledgeVerification">已核对最新状态</view>
        </view>
      </view>
    </template>

    <template v-else>
      <view v-if="!supplementsVerified" class="bc-card">
        <view class="bc-title">补款记录待核实</view>
        <view class="bc-alert notice-warning">{{ blockedReason }}</view>
        <view class="verify-actions">
          <view class="bc-line verify-btn" aria-role="button" @tap="openOriginalOrder">返回原订单</view>
          <view class="bc-primary verify-btn" aria-role="button" @tap="reload">重新加载</view>
        </view>
      </view>

      <view v-if="overtime.from !== null && overtime.plan" class="bc-card">
        <view class="bc-title">{{ phaseTitle }}</view>
        <view class="bc-row">
          <text class="field-label">发起方</text>
          <text class="bc-val">{{ overtime.fromLabel }}</text>
        </view>
        <view class="bc-row">
          <text class="field-label">加时时长</text>
          <text class="bc-val">{{ overtime.plan.minutes }} 分钟</text>
        </view>
        <view class="bc-row">
          <text class="field-label">计费规则</text>
          <text class="bc-val">每 {{ overtime.plan.unitMinutes }} 分钟 ¥{{ overtime.plan.unitPriceText }} × {{ overtime.plan.units }} 份</text>
        </view>
        <view class="bc-row">
          <text class="field-label">拟延长时段</text>
          <text class="bc-val time-value">{{ overtime.plan.period }}</text>
        </view>
        <view class="bc-row amount-row">
          <text class="field-label">{{ phase === 'approved' ? '补款单金额' : '预计补款' }}</text>
          <text class="bc-money">¥{{ overtime.plan.payableText }}</text>
        </view>
        <view class="bc-note">
          <template v-if="phase === 'buyer_waiting'">服务人员同意后，你还需补款才能延长服务。</template>
          <template v-else-if="phase === 'worker_proposal'">同意方案后，还需生成补款单并付款。</template>
          <template v-else-if="phase === 'approved'">生成补款单不会扣款，付款后服务才会延长。</template>
          <template v-else>当前加时状态暂无法识别，请重新加载或返回原订单核实。</template>
        </view>
        <view
          v-if="canAct && (phase === 'buyer_waiting' || phase === 'approved')"
          class="bc-line secondary-btn"
          :class="{ 'bc-muted': busy }"
          aria-role="button"
          @tap="requestDecline"
        >{{ phase === 'buyer_waiting' ? '撤回本次申请' : '放弃本次加时' }}</view>
      </view>

      <view v-else-if="canCompose" class="bc-card">
        <view class="bc-title">申请加时</view>
        <view class="bc-options quick-options">
          <view
            v-for="m in quickMinutes"
            :key="m"
            class="bc-chip quick-chip"
            :class="{ 'bc-on': minutesInput === String(m), 'bc-muted': busy }"
            aria-role="button"
            @tap="setQuickMinutes(m)"
          >{{ m }} 分钟</view>
        </view>
        <view class="bc-row">
          <text class="field-label">加时时长（分钟）</text>
          <input
            class="minutes-input"
            v-model="minutesInput"
            type="number"
            :maxlength="-1"
            :disabled="busy"
            placeholder="输入分钟数"
            :cursor-spacing="100"
          />
        </view>
        <view v-if="!preview" class="bc-note">不足一个计费单位，按一个单位计算。</view>
        <view v-if="formError" class="bc-alert notice-warning" role="alert">{{ formError }}</view>
        <view
          class="bc-line preview-btn"
          :class="{ 'bc-muted': busy }"
          aria-role="button"
          @tap="requestPreview"
        >{{ previewing ? '正在试算…' : preview ? '重新试算' : '试算费用' }}</view>

        <view v-if="preview" class="preview-card">
          <view class="bc-title">试算结果</view>
          <view v-if="preview.rounded" class="bc-row">
            <text class="field-label">输入时长</text>
            <text class="bc-val">{{ preview.requestedMinutes }} 分钟</text>
          </view>
          <view class="bc-row">
            <text class="field-label">计费时长</text>
            <text class="bc-val">{{ preview.plan.minutes }} 分钟</text>
          </view>
          <view class="bc-row">
            <text class="field-label">计费规则</text>
            <text class="bc-val">每 {{ preview.plan.unitMinutes }} 分钟 ¥{{ preview.plan.unitPriceText }} × {{ preview.plan.units }} 份</text>
          </view>
          <view class="bc-row">
            <text class="field-label">拟延长时段</text>
            <text class="bc-val time-value">{{ preview.plan.period }}</text>
          </view>
          <view class="bc-row amount-row">
            <text class="field-label">预计补款</text>
            <text class="bc-money">¥{{ preview.plan.payableText }}</text>
          </view>
          <view class="bc-note">双方同意并完成补款后，服务时间才会延长。</view>
        </view>
      </view>

      <view v-else-if="phase === 'idle' && !blockedReason" class="bc-card">
        <view class="bc-note">当前暂无进行中的加时方案。</view>
      </view>

      <view v-if="supplementsVerified && supplements.length" class="bc-card">
        <view class="bc-title">补款记录</view>
        <view v-if="unresolvedSupplements.length && !notice" class="bc-alert notice-warning">{{ blockedReason }}</view>
        <view
          v-for="item in supplements"
          :key="item.number"
          class="supplement-item"
          :class="{ highlighted: highlightedSupplementNo === item.number }"
        >
          <view class="bc-between supplement-head">
            <text class="supplement-main">加时 {{ item.minutes }} 分钟</text>
            <text class="supplement-amount">{{ item.amountText }}</text>
          </view>
          <view class="supplement-meta">
            <text class="order-no">补款单 {{ item.number }}</text>
            <text v-if="item.badgeTone === 'closed'" class="bc-muted">{{ item.badgeText }}</text>
            <text v-else class="supplement-badge" :class="{ resolved: item.badgeTone === 'extended' }">{{ uncertainPaymentSegment === item.number ? '待查询结果' : item.badgeText }}</text>
          </view>
          <view class="bc-note">{{ uncertainPaymentSegment === item.number ? '支付结果待核实，尚未延长，请勿重复支付' : item.effectText }} · 创建于 {{ item.createdAtText }}</view>
          <view
            v-if="payableSupplement && payableSupplement.number === item.number"
            class="bc-primary secondary-btn"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            @tap="requestPaySupplement(item.number)"
          >{{ preparingSupplementPay ? '正在核对补款…' : payingSupplement ? '正在处理支付…' : '支付加时费' }}</view>
          <view
            v-else-if="queryableSupplement && queryableSupplement.number === item.number"
            class="bc-line secondary-btn"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            @tap="querySupplementPayment(item.number)"
          >{{ queryingSupplement ? '正在查询结果…' : '查询支付结果' }}</view>
        </view>
        <view class="bc-line record-link" aria-role="button" @tap="openOriginalOrder">返回订单详情</view>
      </view>

      <view v-if="canCompose && preview" class="bc-bar">
        <view
          class="bc-primary bc-grow"
          :class="{ 'bc-muted': busy }"
          aria-role="button"
          @tap="requestPropose"
        >{{ submitting ? '正在提交…' : '发出加时申请' }}</view>
      </view>
      <view v-else-if="canAct && phase === 'worker_proposal'" class="bc-bar">
        <view class="bar-actions">
          <view class="bc-line" :class="{ 'bc-muted': busy }" aria-role="button" @tap="requestDecline">拒绝</view>
          <view class="bc-primary bc-grow" :class="{ 'bc-muted': busy }" aria-role="button" @tap="requestAgree">
            {{ submitting ? '正在提交…' : '同意加时方案' }}
          </view>
        </view>
      </view>
      <view v-else-if="canAct && phase === 'approved'" class="bc-bar">
        <view class="bc-primary bc-grow" :class="{ 'bc-muted': busy }" aria-role="button" @tap="requestCreateSupplement">
          {{ submitting ? '正在生成…' : '生成加时补款单' }}
        </view>
      </view>
    </template>

    <custom-panel
      v-if="pendingConfirm"
      sensitive
      :second="!!secondAppearance"
      :title="pendingConfirm.title"
      @close="cancelConfirm"
    >
      <view class="confirm-body">
        <view v-for="item in pendingConfirm.items" :key="item.label" class="bc-row confirm-row">
          <text class="field-label">{{ item.label }}</text>
          <text class="bc-val" :class="{ 'confirm-highlight': item.highlight }">{{ item.value }}</text>
        </view>
        <view v-if="pendingConfirm.warning" class="bc-alert" :class="pendingConfirm.danger ? 'notice-warning' : 'notice-info'">
          {{ pendingConfirm.warning }}
        </view>
        <view class="confirm-actions">
          <view class="bc-line confirm-btn" aria-role="button" @tap="cancelConfirm">{{ pendingConfirm.cancelLabel }}</view>
          <view class="bc-primary confirm-btn" :class="{ 'bc-muted': submitting }" aria-role="button" @tap="confirmAction">
            {{ submitting ? '正在处理…' : pendingConfirm.confirmLabel }}
          </view>
        </view>
      </view>
    </custom-panel>
  </view>
  <view
    v-else-if="ineligible"
    class="care-page bc live-extra care-empty-screen care-safe-end"
    :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="加时与补款" />
    </view>
    <view v-if="notice" class="bc-alert bc-spaced notice-warning" role="alert">{{ notice }}</view>
    <view v-if="order" class="bc-card">
      <view class="bc-title summary-title">{{ order.name }} · {{ order.status }}</view>
      <view class="bc-note order-no">原单号 {{ order.no }}</view>
      <view v-if="order.time" class="bc-note">{{ order.time }} · {{ order.payment }}</view>
    </view>
    <custom-page-status
      fill
      class="care-empty-panel"
      theme-class="care-state"
      title="当前订单暂不支持加时"
      description="仅服务中的原预约订单（已支付或权益结清、无退款且未完成）支持发起加时。"
      primary="返回原订单"
      secondary="重新加载"
      @primary="openOriginalOrder"
      @secondary="reload"
    />
  </view>
  <view
    v-else
    class="care-page bc live-extra care-empty-screen care-safe-end"
    :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="加时与补款" />
    </view>
    <custom-page-status
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="reloading ? 'loading' : failed ? 'error' : 'page'"
      :title="statusText"
      :primary="failed ? '重新加载' : ''"
      @primary="reload"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped lang="scss">
@import "./case.scss";
@import "./adjust-third.scss";
.adjust-third {
  .unit { flex:1; padding:12rpx 4rpx; }
  .amount { margin-top:16rpx; padding:24rpx 0; border-top:2rpx dashed #e0e5e9; border-bottom:none; }
  .amount .bc-money { color:var(--care-price); font-size:max(21px,44rpx); }
  .dismiss { margin-top:24rpx; }
  .bc-bar .bc-note { width:100%; line-height:44px; margin:0; text-align:center; }
}
/* #ifndef PEIZHEN_PREVIEW */
@import "./live-extra.scss";
/* #endif */
</style>
