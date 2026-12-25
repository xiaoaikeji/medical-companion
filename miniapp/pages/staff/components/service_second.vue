<script setup>
import { computed, ref, watch } from 'vue'
import { localTime } from '@/utils/format.js'
import { staffMoney } from '@/utils/staff-display.js'

const props = defineProps({
  order: { type: Object, required: true },
  time: { type: Number, default: 0 },
  elapsed: { type: String, default: '00:00:00' },
  text: { type: String, default: '' },
  images: { type: Array, default: () => [] },
  maxPhotos: { type: Number, default: 6 },
  picking: Boolean,
  formError: { type: String, default: '' },
  message: { type: String, default: '' },
  canEditFeedback: Boolean,
  canViewAuth: Boolean,
  canApplyExtra: Boolean,
  canRespondExtra: Boolean,
  canAbandonExtra: Boolean,
  canHandover: Boolean,
  canInterrupt: Boolean,
  completeBlockReason: { type: String, default: '' },
})

const emit = defineEmits([
  'reveal',
  'ask-extra',
  'approve-extra',
  'abandon-extra',
  'input-text',
  'pick-photo',
  'remove-photo',
  'preview-photo',
  'ask-handover',
  'ask-interrupt',
  'open-income',
  'open-arrival',
])

const brokenPhotos = ref({})
watch(
  () => props.images,
  (list) => {
    const keep = {}
    for (const src of list || []) {
      if (brokenPhotos.value[src]) keep[src] = true
    }
    brokenPhotos.value = keep
  },
  { deep: true },
)

function markBroken(src) {
  brokenPhotos.value = { ...brokenPhotos.value, [src]: true }
}

const isActiveStarted = computed(() => props.order.stage === 'active' && !!props.order.started)
const isHistory = computed(() => props.order.stage === 'history')
const isPreStart = computed(() => props.order.stage === 'active' && !props.order.started)
const isOverdue = computed(() => isActiveStarted.value && props.time >= props.order.end)

const shortDateTime = (ms) => {
  const value = localTime(ms)
  return value === '时间待补' ? value : value.slice(5)
}

const unitLabel = computed(() =>
  props.order.unit === 60 ? '小时' : props.order.unit + ' 分钟',
)

const statusBadge = computed(() => {
  const r = props.order
  if (r.restricted && r.handover) return { label: '资格受限 · 交接核实中', tone: 'danger' }
  if (r.restricted) return { label: '资格受限 · 待交接', tone: 'danger' }
  if (r.handover) return { label: '交接协调中', tone: 'warn' }
  return { label: '服务中', tone: 'live' }
})

const nextGuide = computed(() => {
  const r = props.order
  if (r.restricted && r.handover) {
    return '请停止受限服务，等待客服核实交接。授权资料已隐藏，暂不能加时或提交完成。'
  }
  if (r.restricted) {
    return '请先停止受限服务，已隐藏授权资料并停用加时与正常提交，请联系客服并申请交接或报告中断。'
  }
  if (r.handover) {
    return '客服正在核实交接。当前安排保留，暂不能加时或提交完成。'
  }
  if (r.extra?.status === '待双方确认' && r.extra.by === '下单人') {
    return '下单人已发起加时，请先核对并选择同意或放弃。'
  }
  if (r.extra) {
    return '加时' + r.extra.status + '，核实补款成功前原结束时间不变。'
  }
  if (r.missing?.length) {
    return '待下单人重新授权材料（' + r.missing.join('、') + '）后继续办理。'
  }
  if (props.time >= r.end) {
    return '已到预计结束时间，请' + (r.required ? '填写服务反馈后' : '') + '提交完成。'
  }
  return (
    '可查看授权资料' +
    (r.rate ? '或申请加时' : '') +
    '，结束后' +
    (r.required ? '填写反馈并' : '') +
    '提交。'
  )
})

const extraNote = computed(() => {
  const r = props.order
  const x = r.extra
  if (!x) return ''
  if (r.restricted) {
    return x.status === '待双方确认'
      ? '资格待复核期间暂不可同意或继续加时，原结束时间不变。'
      : '已有补款' + x.status + '；资格待复核期间原结束时间不变，后续由客服核实。'
  }
  if (r.handover) {
    if (x.status === '待双方确认') {
      return '原结束时间不变，可放弃本次申请。'
    }
    return '已有补款' + x.status + '；交接待核实期间原结束时间不变，待客服核实。'
  }
  if (x.status === '待双方确认' && x.by === '下单人') {
    return '核对后可同意或放弃，核实补款成功才延长结束时间。'
  }
  if (x.status === '待双方确认') {
    return '等待下单人确认并补款，核实成功前原结束时间不变。'
  }
  if (x.status === '待补款') {
    return '双方已确认，待下单人独立补款，核实成功前原结束时间不变。'
  }
  return '补款结果核实中，核实成功前原结束时间不变。'
})

const extraWaitText = computed(() => (props.order.handover ? '' : '待下单人确认'))

const hasOvertimeContent = computed(
  () => !!props.order.rate || !!props.order.extra || (props.order.segments?.length || 0) > 0,
)

const extraNotice = computed(() => {
  const r = props.order
  if (props.message && props.message !== nextGuide.value && props.message !== r.restricted) {
    return props.message
  }
  if (r.warning && r.warning !== nextGuide.value && r.warning !== r.restricted) {
    return r.warning
  }
  return ''
})

function segmentTone(status = '') {
  if (/已完成|履行中|已付待履行/.test(status)) return 'ok'
  if (/核实|核退|部分履约/.test(status)) return 'warn'
  if (/关闭/.test(status)) return 'muted'
  return 'info'
}

const historyTitle = computed(() => {
  const r = props.order
  if (r.status === '已完成' && r.early) return '提前结束 · 已处理'
  if (r.status === '已完成') return '订单已正式完单'
  if (r.early) return '服务已中断 · 客服核实中'
  if (r.paused) return '已提交完成 · 自动确认暂停'
  return '待下单人确认完成'
})

const historyDesc = computed(() => {
  const r = props.order
  if (r.status === '已完成' && r.early) {
    return '客服已核实本次实际履约并结案，佣金结算以「我的收入」为准。'
  }
  if (r.status === '已完成') {
    return '已完成正式完单，佣金按规则进入结算周期，实际入账以「我的收入」为准。'
  }
  if (r.early) {
    return '已停止计时，自动完成与相关结算已暂停，等待客服核实实际时段与结果。'
  }
  if (r.paused) {
    return '存在未结异议或售后事项，自动完成已暂停，处理完成后再继续计期。'
  }
  if (r.completeAt) {
    return '服务已结束，尚未正式完单。无异议时将于 ' + localTime(r.completeAt) + ' 自动完单。'
  }
  return '服务已结束，尚未正式完单，等待下单人核对确认。'
})

const stepOfficialSub = computed(() => {
  const r = props.order
  if (r.status === '已完成') return '已完单'
  if (r.early || r.paused) return '已暂停'
  return '待确认'
})

const stepSettleSub = computed(() =>
  props.order.status === '已完成' ? '按周期结算' : '未入账',
)
</script>

<template>
  <view class="b-service">
    <!-- 状态 1：服务中（已验证开始） -->
    <template v-if="isActiveStarted">
      <view class="overview" :class="{ restricted: !!order.restricted }">
        <view class="overview-top">
          <text class="timer-label">已服务时长</text>
          <view class="live-pill" :class="statusBadge.tone">
            <view v-if="statusBadge.tone === 'live'" class="live-dot" aria-hidden="true" />
            <text>{{ statusBadge.label }}</text>
          </view>
        </view>
        <view class="elapsed-clock" :class="{ restricted: !!order.restricted }">{{ elapsed }}</view>
        <view class="time-strip">
          <view class="time-col">
            <text class="time-key">实际开始</text>
            <text class="time-val">{{ shortDateTime(order.started) }}</text>
          </view>
          <view class="time-sep" aria-hidden="true" />
          <view class="time-col">
            <view class="time-key-row">
              <text class="time-key">预计结束</text>
              <text v-if="isOverdue && !order.restricted" class="due-pill">已到时</text>
            </view>
            <text class="time-val strong">{{ shortDateTime(order.end) }}</text>
          </view>
        </view>
        <view class="next-guide" :class="{ warn: !!order.restricted }">{{ nextGuide }}</view>
      </view>

      <!-- 本单摘要与授权资料入口 -->
      <view class="paper summary">
        <view class="subject">
          <view class="subject-main">
            <text class="service-name">{{ order.name }}</text>
            <text class="kind">{{ order.type }}</text>
          </view>
          <text class="surname">{{ order.person }}</text>
        </view>
        <view class="stop">
          <image src="/static/care/order-visit.svg" aria-hidden="true" />
          <text>{{ order.area }}</text>
        </view>
        <template v-if="!order.restricted">
          <view v-if="order.ability" class="meta-line">指定能力 · {{ order.ability }}</view>
          <view v-if="order.task" class="task-box">
            <text>{{ order.task }}</text>
            <text v-if="order.delivery"> · {{ order.delivery }}</text>
          </view>
        </template>
        <view v-if="extraNotice" class="notice" role="alert">{{ extraNotice }}</view>
        <view
          v-if="canViewAuth"
          class="auth-row b-reveal"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          @tap="emit('reveal')"
        >
          <text class="auth-label">本单授权资料</text>
          <view class="row-go">
            <text>按需查看</text>
            <view class="chevron-right" aria-hidden="true" />
          </view>
        </view>
      </view>

      <!-- 加时与分段补款 -->
      <view class="paper overtime-card">
        <view v-if="!hasOvertimeContent" class="compact-row">
          <text class="card-title">加时与补款</text>
          <text class="unsupported-text">本项目不支持付费加时</text>
        </view>
        <template v-else>
          <view class="card-head">
            <text class="card-title">加时与补款</text>
            <text v-if="order.rate" class="rate-text">
              {{ staffMoney(Math.round(order.rate * 100)) }} / {{ unitLabel }}
            </text>
          </view>

          <view v-if="order.extra" class="extra-box">
            <view class="extra-top">
              <text class="extra-title">{{ order.extra.by }}发起加时</text>
              <text class="tag-pill warn">{{ order.extra.status }}</text>
            </view>
            <view class="extra-fact">
              <text class="extra-duration">延长 {{ order.extra.minutes }} 分钟</text>
              <text class="extra-money">{{ staffMoney(order.extra.amount) }}</text>
            </view>
            <view class="extra-note">{{ extraNote }}</view>
            <view v-if="canAbandonExtra" class="extra-actions">
              <view
                class="extra-btn line b-extra-abandon"
                hover-class="line-press"
                :hover-start-time="0"
                :hover-stay-time="90"
                aria-role="button"
                @tap="emit('abandon-extra')"
              >放弃加时</view>
              <view
                v-if="canRespondExtra"
                class="extra-btn primary b-extra-approve"
                hover-class="cta-press"
                :hover-start-time="0"
                :hover-stay-time="90"
                aria-role="button"
                @tap="emit('approve-extra')"
              >同意加时</view>
              <text v-else-if="extraWaitText" class="extra-wait">{{ extraWaitText }}</text>
            </view>
          </view>

          <view
            v-else-if="canApplyExtra"
            class="apply-extra-btn b-extra-apply"
            hover-class="line-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="emit('ask-extra')"
          >申请加时</view>

          <view v-else-if="order.rate" class="extra-muted-tip">
            {{ order.restricted ? '资格待复核期间暂不可申请加时' : '交接协调期间暂不可发起或同意加时' }}
          </view>

          <view v-if="order.segments?.length" class="seg-section">
            <view class="seg-title">分段补款记录（{{ order.segments.length }}）</view>
            <view v-for="(seg, idx) in order.segments" :key="seg.no" class="seg-row">
              <view class="seg-left">
                <text class="seg-name">第 {{ idx + 1 }} 段 · {{ seg.minutes }} 分钟</text>
                <text class="seg-no">{{ seg.no }}</text>
              </view>
              <view class="seg-right">
                <text class="seg-money">{{ staffMoney(seg.amount) }}</text>
                <text class="seg-status" :class="segmentTone(seg.status)">{{ seg.status }}</text>
              </view>
            </view>
          </view>

          <view v-if="order.rate" class="rule-foot" :class="{ divided: !!order.segments?.length }">
            独立补款不享优惠或权益；实际履行的加时按补款 × {{ order.extraPercent }}% 单独计佣。
          </view>
        </template>
      </view>

      <!-- 服务反馈（受限态隐藏） -->
      <view v-if="canEditFeedback" class="paper feedback-card">
        <view class="card-head">
          <view class="feedback-head-left">
            <text class="card-title">服务反馈</text>
            <text class="tag-pill" :class="order.required ? 'req' : 'opt'">
              {{ order.required ? '必填' : '选填' }}
            </text>
          </view>
          <text class="char-count">{{ text.length }} / 500</text>
        </view>
        <textarea
          class="b-feedback-input"
          :value="text"
          maxlength="500"
          :cursor-spacing="128"
          placeholder="记录完成事项、交接结果及注意事项（勿填证件或无关隐私）"
          placeholder-style="color:#726f6b"
          @input="emit('input-text', $event)"
        />
        <view class="photo-grid">
          <view v-for="(src, idx) in images" :key="idx + ':' + src" class="photo-cell">
            <image
              v-if="!brokenPhotos[src]"
              class="photo-img"
              :src="src"
              mode="aspectFill"
              @tap="emit('preview-photo', idx)"
              @error="markBroken(src)"
            />
            <view
              v-else
              class="photo-img photo-fallback"
              aria-role="button"
              @tap="emit('preview-photo', idx)"
            >预览失败</view>
            <view
              class="b-photo-remove"
              aria-role="button"
              aria-label="删除照片"
              hover-class="remove-press"
              :hover-start-time="0"
              :hover-stay-time="70"
              @tap.stop="emit('remove-photo', idx)"
            ><text class="remove-glyph">×</text></view>
          </view>
          <view
            v-if="images.length < maxPhotos"
            class="photo-add b-photo-add"
            :class="{ busy: picking }"
            hover-class="row-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            :aria-label="picking ? '正在选择照片' : '添加反馈照片'"
            @tap="!picking && emit('pick-photo')"
          >
            <view class="plus-mark" aria-hidden="true" />
            <text class="add-label">{{ picking ? '选择中…' : '添加照片' }}</text>
            <text class="add-count">{{ images.length }}/{{ maxPhotos }}</text>
          </view>
        </view>
        <view class="privacy-tip">
          请避开病历、证件和无关人员；签到照单独保留，不会作为反馈图展示。
        </view>
        <view v-if="formError" class="inline-error" role="alert">{{ formError }}</view>
      </view>

      <!-- 交接与中断 -->
      <view class="paper assist-card">
        <view class="card-title">交接与中断</view>
        <view v-if="order.handover" class="handover-box">
          <view class="handover-title">{{ order.handover }}</view>
          <view class="handover-sub">客服确认生效前保留原安排，实际服务时段将由客服逐段核实。</view>
        </view>
        <view
          v-else-if="canHandover"
          class="assist-row b-handover-row"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          @tap="emit('ask-handover')"
        >
          <view class="assist-body">
            <text class="assist-title">申请交接</text>
            <text class="assist-desc">无法继续时申请客服协调换人；生效前原安排保留</text>
          </view>
          <view class="row-go">
            <text>去申请</text>
            <view class="chevron-right" aria-hidden="true" />
          </view>
        </view>
        <view class="assist-divider" />
        <view
          v-if="canInterrupt"
          class="assist-row b-interrupt-row"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          @tap="emit('ask-interrupt')"
        >
          <view class="assist-body">
            <text class="assist-title danger">服务已中断，报告客服</text>
            <text class="assist-desc">立即停止计时并收回授权资料，暂停自动完成与结算，转客服核实</text>
          </view>
          <view class="row-go danger">
            <text>上报</text>
            <view class="chevron-right" aria-hidden="true" />
          </view>
        </view>
      </view>
    </template>

    <!-- 状态 2：已提交完成 / 中断 / 已完单（回看摘要，资料已收回） -->
    <template v-else-if="isHistory">
      <view class="overview history">
        <view class="history-title">{{ historyTitle }}</view>
        <view class="history-desc">{{ historyDesc }}</view>
        <view class="steps">
          <view class="step done">
            <text class="step-name">服务结束</text>
            <text class="step-sub">{{ shortDateTime(order.end) }}</text>
          </view>
          <view class="step-line done" aria-hidden="true" />
          <view class="step" :class="order.status === '已完成' ? 'done' : 'active'">
            <text class="step-name">正式完单</text>
            <text class="step-sub">{{ stepOfficialSub }}</text>
          </view>
          <view class="step-line" :class="{ done: order.status === '已完成' }" aria-hidden="true" />
          <view class="step">
            <text class="step-name">佣金结算</text>
            <text class="step-sub">{{ stepSettleSub }}</text>
          </view>
        </view>
      </view>

      <view class="paper summary">
        <view class="revoke-banner">
          本单联系方式、详细地址、证件等授权资料已立即收回，仅保留必要进度摘要。
        </view>
        <view class="subject">
          <view class="subject-main">
            <text class="service-name">{{ order.name }}</text>
            <text class="kind">{{ order.type }}</text>
          </view>
          <text class="surname">{{ order.person }}</text>
        </view>
        <view class="fact-list">
          <view class="fact-row">
            <text class="fact-key">服务地点</text>
            <text class="fact-val">{{ order.area }}</text>
          </view>
          <view class="fact-row">
            <text class="fact-key">预约时间</text>
            <text class="fact-val">{{ order.time }}</text>
          </view>
          <view class="fact-row">
            <text class="fact-key">实际结束</text>
            <text class="fact-val">{{ localTime(order.end) }}</text>
          </view>
          <view class="fact-row">
            <text class="fact-key">当前状态</text>
            <text class="fact-val accent">{{ order.status }}</text>
          </view>
          <view class="fact-row">
            <text class="fact-key">订单编号</text>
            <text class="fact-val">{{ order.no }}</text>
          </view>
        </view>
        <view
          v-if="order.status === '已完成'"
          class="auth-row b-income-link"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          @tap="emit('open-income')"
        >
          <text class="auth-label">查看我的收入</text>
          <view class="row-go">
            <text>核对结算明细</text>
            <view class="chevron-right" aria-hidden="true" />
          </view>
        </view>
      </view>
    </template>

    <!-- 状态 3：已接单但尚未验证开始 -->
    <template v-else-if="isPreStart">
      <view class="overview">
        <view class="history-title">服务尚未开始</view>
        <view class="history-desc">请先完成到场签到与开工验证，验证通过后才开始服务计时。</view>
      </view>
      <view class="paper summary">
        <view class="subject">
          <view class="subject-main">
            <text class="service-name">{{ order.name }}</text>
            <text class="kind">{{ order.type }}</text>
          </view>
          <text class="surname">{{ order.person }}</text>
        </view>
        <view class="stop">
          <image src="/static/care/order-watch.svg" aria-hidden="true" />
          <text>{{ order.time }}</text>
        </view>
        <view class="stop">
          <image src="/static/care/order-visit.svg" aria-hidden="true" />
          <text>{{ order.area }}</text>
        </view>
        <view v-if="order.restricted || order.warning" class="notice" role="alert">
          {{ order.restricted || order.warning }}
        </view>
      </view>
    </template>

    <view class="lab-slot">
      <slot name="lab" />
    </view>
  </view>
</template>

<style scoped lang="scss">
.b-service {
  --svc-surface: #faf8f6;
  --svc-edge: #e6ded6;
  --svc-danger: #c33219;
  --svc-danger-bg: #fff5f3;
  --svc-danger-edge: #f1beb3;
  --svc-ok: #286d42;
  --svc-ok-bg: #eef8f1;
  --svc-warn: #94430f;
  --svc-warn-bg: #fff2e0;
  padding-bottom: calc(108px + env(safe-area-inset-bottom, 0px));
  color: var(--care-text);
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}

.overview {
  background: linear-gradient(#ffffff, #fff2e7);
  padding: 12rpx 32rpx 58rpx;
}

.overview.restricted {
  background: linear-gradient(#ffffff, #fff0ec);
}

.overview-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
}

.timer-label {
  font-size: max(14px, 28rpx);
  font-weight: 500;
  color: var(--care-muted);
}

.live-pill {
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  flex: none;
  padding: 6rpx 16rpx;
  border-radius: 999px;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  line-height: 1.3;
  white-space: nowrap;
}

.live-pill.live {
  background: var(--care-tint);
  color: var(--care-link);
}

.live-pill.warn {
  background: var(--svc-warn-bg);
  color: var(--svc-warn);
}

.live-pill.danger {
  background: var(--svc-danger-bg);
  color: var(--svc-danger);
}

.live-dot {
  width: 10rpx;
  height: 10rpx;
  border-radius: 50%;
  background: var(--care-brand);
  animation: pulse 2s ease-in-out infinite;
}

@keyframes pulse {
  0%, 100% { opacity: 1; }
  50% { opacity: 0.4; }
}

.elapsed-clock {
  margin-top: 10rpx;
  font-size: max(36px, 72rpx);
  font-weight: 700;
  letter-spacing: -0.02em;
  line-height: 1.15;
  color: var(--care-text);
  font-variant-numeric: tabular-nums;
}

.elapsed-clock.restricted {
  color: var(--svc-danger);
}

.time-strip {
  display: flex;
  align-items: center;
  gap: 20rpx;
  margin-top: 22rpx;
  padding: 18rpx 20rpx;
  border-radius: 12rpx;
  background: rgba(255, 255, 255, 0.78);
  border: 1px solid #f0dfd0;
}

.time-col {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 6rpx;
}

.time-sep {
  width: 1px;
  height: 44rpx;
  background: #e9d6c5;
  flex: none;
}

.time-key-row {
  display: flex;
  align-items: center;
  gap: 8rpx;
  flex-wrap: wrap;
}

.time-key {
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.3;
}

.due-pill {
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: var(--svc-warn-bg);
  color: var(--svc-warn);
  font-size: max(11px, 21rpx);
  font-weight: 600;
  line-height: 1.3;
}

.time-val {
  font-size: max(14px, 28rpx);
  font-weight: 500;
  color: var(--care-text);
  line-height: 1.35;
}

.time-val.strong {
  font-weight: 650;
  color: var(--care-link);
}

.next-guide {
  margin-top: 18rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.55;
  color: var(--care-link);
}

.next-guide.warn {
  color: var(--svc-danger);
  font-weight: 500;
}

.history-title {
  font-size: 40rpx;
  font-weight: 650;
  line-height: 1.3;
  color: var(--care-text);
}

.history-desc {
  margin-top: 10rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.55;
  color: var(--care-link);
}

.steps {
  display: flex;
  align-items: center;
  gap: 10rpx;
  margin-top: 26rpx;
}

.step {
  position: relative;
  display: flex;
  flex-direction: column;
  padding-left: 24rpx;
  min-width: 0;
  flex: none;
}

.step::before {
  content: '';
  position: absolute;
  left: 0;
  top: 10rpx;
  width: 10rpx;
  height: 10rpx;
  border-radius: 50%;
  border: 4rpx solid #d8cdc3;
  background: #ffffff;
}

.step.active::before {
  border-color: var(--care-brand);
  background: #fff5e9;
}

.step.done::before {
  border-color: var(--care-brand);
  background: var(--care-brand);
}

.step-name {
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: var(--care-muted);
  line-height: 1.3;
  white-space: nowrap;
}

.step.active .step-name,
.step.done .step-name {
  color: var(--care-text);
}

.step-sub {
  margin-top: 4rpx;
  font-size: max(11px, 21rpx);
  color: var(--care-muted);
  line-height: 1.35;
  white-space: nowrap;
}

.step-line {
  flex: 1;
  min-width: 12rpx;
  height: 3rpx;
  background: #dfd2c6;
  margin-top: -20rpx;
}

.step-line.done {
  background: var(--care-brand);
}

.paper {
  margin: 20rpx 24rpx 0;
  padding: 26rpx 28rpx;
  border-radius: 18rpx;
  background: #ffffff;
  color: var(--care-text);
  font-size: max(13px, 27rpx);
  line-height: 1.55;
}

.summary {
  position: relative;
  margin-top: -30rpx;
}

.revoke-banner {
  margin-bottom: 20rpx;
  padding: 16rpx 18rpx;
  border: 1px solid #f2c496;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 25rpx);
  line-height: 1.55;
}

.subject {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 14rpx;
}

.subject-main {
  min-width: 0;
  flex: 1;
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8rpx 12rpx;
}

.service-name {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.35;
}

.kind {
  display: inline-block;
  margin: 0;
  padding: 3rpx 12rpx;
  border-radius: 6rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(11px, 22rpx);
  font-weight: 500;
  line-height: 1.35;
}

.surname {
  flex: none;
  font-size: max(13px, 26rpx);
  color: var(--care-muted);
}

.stop {
  display: flex;
  align-items: flex-start;
  gap: 12rpx;
  margin-top: 14rpx;
  font-size: max(13px, 26rpx);
  color: var(--care-text);
}

.stop image {
  flex: none;
  width: 32rpx;
  height: 32rpx;
  margin-top: 4rpx;
}

.meta-line {
  margin-top: 12rpx;
  font-size: max(13px, 25rpx);
  color: var(--care-muted);
}

.task-box {
  margin-top: 14rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: var(--svc-surface);
  color: var(--care-text);
  font-size: max(13px, 25rpx);
  line-height: 1.55;
}

.notice {
  margin-top: 16rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 25rpx);
  line-height: 1.55;
}

.auth-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 46px;
  margin: 20rpx 0 -10rpx;
  padding-top: 8rpx;
  border-top: 1px solid var(--care-border);
  user-select: none;
}

.auth-label {
  font-size: max(14px, 27rpx);
  font-weight: 500;
  color: var(--care-text);
}

.row-go {
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  flex: none;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-link);
  white-space: nowrap;
}

.row-go.danger {
  color: var(--svc-danger);
}

.chevron-right {
  width: 11rpx;
  height: 11rpx;
  flex: none;
  border-top: 3rpx solid currentColor;
  border-right: 3rpx solid currentColor;
  transform: rotate(45deg);
}

.card-head,
.compact-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  flex-wrap: wrap;
}

.card-title {
  font-size: max(15px, 30rpx);
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.4;
}

.unsupported-text,
.rate-text {
  font-size: max(13px, 25rpx);
  color: var(--care-muted);
}

.rate-text {
  color: var(--care-link);
  font-weight: 500;
}

.extra-box {
  margin-top: 18rpx;
  padding: 20rpx;
  border: 1px solid #f2c496;
  border-radius: 12rpx;
  background: var(--care-tint);
}

.extra-top,
.extra-fact {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  flex-wrap: wrap;
}

.extra-title {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--care-text);
}

.extra-fact {
  margin-top: 12rpx;
}

.extra-duration {
  font-size: max(14px, 28rpx);
  font-weight: 500;
  color: var(--care-text);
}

.extra-money {
  font-size: max(18px, 36rpx);
  font-weight: 700;
  color: var(--care-price);
  font-variant-numeric: tabular-nums;
}

.extra-note {
  margin-top: 10rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-link);
  line-height: 1.55;
}

.extra-actions {
  display: flex;
  align-items: center;
  gap: 16rpx;
  margin-top: 18rpx;
}

.extra-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  padding: 0 24rpx;
  border-radius: 9rpx;
  font-size: max(14px, 27rpx);
  font-weight: 500;
  user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}

.extra-btn.line {
  flex: none;
  border: 1px solid #e6c6aa;
  background: #ffffff;
  color: var(--care-link);
}

.extra-btn.primary {
  flex: 1;
  min-width: 0;
  background: var(--care-action);
  color: #ffffff;
  font-weight: 600;
}

.extra-wait {
  flex: 1;
  text-align: right;
  font-size: max(13px, 25rpx);
  color: var(--care-muted);
}

.apply-extra-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  margin-top: 18rpx;
  border: 1px solid #f0b692;
  border-radius: 9rpx;
  background: #ffffff;
  color: var(--care-link);
  font-size: max(14px, 28rpx);
  font-weight: 500;
  user-select: none;
  transition: transform 120ms ease-out, background-color 120ms ease-out;
}

.extra-muted-tip {
  margin-top: 14rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: var(--svc-surface);
  color: var(--care-muted);
  font-size: max(13px, 25rpx);
}

.seg-section {
  margin-top: 20rpx;
  padding-top: 18rpx;
  border-top: 1px solid var(--care-border);
}

.seg-title {
  font-size: max(13px, 25rpx);
  font-weight: 600;
  color: var(--care-muted);
  margin-bottom: 10rpx;
}

.seg-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  padding: 14rpx 0;
  border-bottom: 1px solid var(--care-border);
}

.seg-row:last-child {
  border-bottom: 0;
  padding-bottom: 4rpx;
}

.seg-left {
  display: flex;
  flex-direction: column;
  gap: 4rpx;
  min-width: 0;
  flex: 1;
}

.seg-name {
  font-size: max(14px, 27rpx);
  font-weight: 500;
  color: var(--care-text);
}

.seg-no {
  font-size: max(12px, 22rpx);
  color: var(--care-muted);
}

.seg-right {
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 4rpx;
  flex: none;
}

.seg-money {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
  font-variant-numeric: tabular-nums;
}

.seg-status {
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  font-size: max(11px, 22rpx);
  font-weight: 500;
}

.seg-status.ok {
  background: var(--svc-ok-bg);
  color: var(--svc-ok);
}

.seg-status.warn {
  background: var(--svc-warn-bg);
  color: var(--svc-warn);
}

.seg-status.muted {
  background: var(--svc-surface);
  color: var(--care-muted);
}

.seg-status.info {
  background: var(--care-tint);
  color: var(--care-link);
}

.rule-foot {
  margin-top: 16rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
  color: var(--care-muted);
}

.rule-foot.divided {
  padding-top: 14rpx;
  border-top: 1px solid var(--care-border);
}

.feedback-head-left {
  display: flex;
  align-items: center;
  gap: 12rpx;
}

.tag-pill {
  padding: 4rpx 12rpx;
  border-radius: 6rpx;
  font-size: max(11px, 22rpx);
  font-weight: 600;
  line-height: 1.3;
}

.tag-pill.req {
  background: var(--svc-danger-bg);
  color: var(--svc-danger);
}

.tag-pill.opt {
  background: var(--svc-surface);
  color: var(--care-muted);
}

.tag-pill.warn {
  background: #ffffff;
  color: var(--svc-warn);
  border: 1px solid #f0cba4;
}

.char-count {
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
}

.b-feedback-input {
  width: 100%;
  height: 112px;
  margin-top: 16rpx;
  padding: 20rpx 22rpx;
  box-sizing: border-box;
  border: 1px solid var(--svc-edge);
  border-radius: 10rpx;
  background: var(--svc-surface);
  color: var(--care-text);
  font-size: 16px;
  line-height: 1.55;
  caret-color: var(--care-action);
}

.photo-grid {
  display: flex;
  flex-wrap: wrap;
  gap: 16rpx;
  margin-top: 20rpx;
}

.photo-cell,
.photo-add {
  position: relative;
  width: 152rpx;
  height: 152rpx;
  border-radius: 12rpx;
  overflow: hidden;
  flex: none;
}

.photo-img {
  width: 100%;
  height: 100%;
  display: block;
  background: #eee7df;
}

.photo-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: max(12px, 22rpx);
  color: var(--care-muted);
}

.b-photo-remove {
  position: absolute;
  top: 0;
  right: 0;
  width: 44px;
  height: 44px;
  display: flex;
  align-items: flex-start;
  justify-content: flex-end;
  padding: 6rpx 6rpx 0 0;
  box-sizing: border-box;
  z-index: 1;
  user-select: none;
}

.remove-glyph {
  width: 22px;
  height: 22px;
  border-radius: 50%;
  background: rgba(48, 46, 43, 0.72);
  color: #ffffff;
  font-size: 16px;
  line-height: 20px;
  text-align: center;
  font-weight: 600;
}

.remove-press {
  opacity: 0.75;
}

.photo-add {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 6rpx;
  border: 1px dashed #e6b28d;
  background: #fffaf4;
  color: var(--care-link);
  box-sizing: border-box;
  user-select: none;
}

.photo-add.busy {
  opacity: 0.6;
}

.plus-mark {
  position: relative;
  width: 28rpx;
  height: 28rpx;
}

.plus-mark::before,
.plus-mark::after {
  content: '';
  position: absolute;
  background: currentColor;
  border-radius: 2rpx;
}

.plus-mark::before {
  left: 0;
  right: 0;
  top: 50%;
  height: 4rpx;
  transform: translateY(-50%);
}

.plus-mark::after {
  top: 0;
  bottom: 0;
  left: 50%;
  width: 4rpx;
  transform: translateX(-50%);
}

.add-label {
  font-size: max(12px, 23rpx);
  font-weight: 500;
  line-height: 1.2;
}

.add-count {
  font-size: max(11px, 20rpx);
  color: var(--care-muted);
  line-height: 1.2;
}

.privacy-tip {
  margin-top: 16rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
  color: var(--care-muted);
}

.inline-error {
  margin-top: 16rpx;
  padding: 14rpx 18rpx;
  border: 1px solid var(--svc-danger-edge);
  border-radius: 10rpx;
  background: var(--svc-danger-bg);
  color: var(--svc-danger);
  font-size: max(13px, 25rpx);
  line-height: 1.5;
}

.handover-box {
  margin-top: 16rpx;
  padding: 16rpx 18rpx;
  border: 1px solid #f2c496;
  border-radius: 10rpx;
  background: var(--care-tint);
}

.handover-title {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--care-link);
}

.handover-sub {
  margin-top: 6rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-link);
  line-height: 1.55;
}

.assist-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18rpx;
  min-height: 54px;
  padding: 16rpx 0;
  user-select: none;
}

.assist-body {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 6rpx;
}

.assist-title {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
}

.assist-title.danger {
  color: var(--svc-danger);
}

.assist-desc {
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  line-height: 1.5;
}

.assist-divider {
  height: 1px;
  background: var(--care-border);
  margin: 4rpx 0;
}

.fact-list {
  margin-top: 16rpx;
}

.fact-row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 20rpx;
  min-height: 44px;
  padding: 12rpx 0;
  border-bottom: 1px solid var(--care-border);
}

.fact-row:last-child {
  border-bottom: 0;
}

.fact-key {
  flex: none;
  color: var(--care-muted);
}

.fact-val {
  text-align: right;
  font-weight: 500;
  color: var(--care-text);
  overflow-wrap: anywhere;
}

.fact-val.accent {
  color: var(--care-link);
  font-weight: 600;
}

.row-press {
  background: #f8f5f1;
}

.line-press {
  transform: scale(0.985);
  background: var(--care-tint);
}

.cta-press {
  opacity: 0.9;
  transform: scale(0.985);
}

.lab-slot {
  padding: 8rpx 24rpx 0;
}

@media (prefers-reduced-motion: reduce) {
  .live-dot {
    animation: none;
  }
  .extra-btn,
  .apply-extra-btn {
    transition: none;
  }
  .line-press,
  .cta-press {
    transform: none;
  }
}
</style>
