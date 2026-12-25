<script setup>
import { computed, ref, watch } from 'vue'
import { localTime } from '@/utils/format.js'

const REASONS = ['现场禁拍', '定位失败', '现场禁拍且定位失败']
const CONTACT_OPTIONS = ['未接听', '关机或无法接通', '已联系上']

const props = defineProps({
  order: { type: Object, required: true },
  time: { type: Number, default: 0 },
  locating: Boolean,
  capturing: Boolean,
  point: { type: Object, default: null },
  photo: { type: String, default: '' },
  note: { type: String, default: '' },
  reason: { type: String, default: '' },
  failed: Boolean,
  exception: Boolean,
  code: { type: String, default: '' },
  codeError: { type: String, default: '' },
  formError: { type: String, default: '' },
  message: { type: String, default: '' },
  canCheckin: Boolean,
  canVerify: Boolean,
  submitting: Boolean,
  contactDisabled: Boolean,
  canReportAbsent: Boolean,
  absentReason: { type: String, default: '' },
  helpDisabled: Boolean,
})

const emit = defineEmits([
  'locate',
  'camera',
  'clear-photo',
  'input-note',
  'toggle-exception',
  'select-reason',
  'input-reason',
  'input-code',
  'clear-code',
  'start',
  'contact',
  'request-help',
])

const photoBroken = ref(false)
watch(
  () => props.photo,
  () => {
    photoBroken.value = false
  },
)

const pending = computed(() => props.order.checkin === '客服核实中')
const needsSupplement = computed(() => !props.order.arrived && props.order.checkin === '需补充')
const hasMissingMaterials = computed(() => (props.order.missing?.length || 0) > 0)
const isCancelReview = computed(() => /取消待核实/.test(props.order.warning || ''))

const missingItems = computed(() =>
  [!props.point ? '定位' : '', !props.photo ? '现场标识照片' : ''].filter(Boolean),
)
const providedItems = computed(() =>
  [props.point ? '当前位置' : '', props.photo ? '现场标识照片' : ''].filter(Boolean),
)

const period = computed(() => {
  const start = props.order.time || localTime(props.order.start)
  const end = localTime(props.order.end)
  return start + ' – ' + (start.slice(0, 10) === end.slice(0, 10) ? end.slice(11) : end.slice(5))
})

const statusTitle = computed(() => {
  const r = props.order
  if (r.started && r.restricted) return '服务受限 · 待交接'
  if (r.started) return '服务已开始'
  if (!r.arrived && pending.value) return '异常待核实'
  if (needsSupplement.value) return '需补充凭证'
  if (!r.arrived && !props.canCheckin) return '暂不可签到'
  if (!r.arrived) return '待到场签到'
  if (r.help) return '客服核实中'
  if (hasMissingMaterials.value) return '待补齐材料'
  return '已到场'
})

const statusHint = computed(() => {
  const r = props.order
  if (r.restricted) return r.restricted
  if (isCancelReview.value) return r.warning
  if (r.started) return '已正式开始服务，可前往服务页记录进度与反馈'
  if (!r.arrived && pending.value) return '客服正在核实实际到场时间，核实通过后仍须验证开始'
  if (needsSupplement.value) return r.checkinResult || '请按客服意见补充所在区域及现场标识'
  if (!r.arrived) return '签到仅证明到场，不计服务时长、不核销次卡'
  if (r.help) return r.help
  if (hasMissingMaterials.value) return '待下单人补齐并授权 · ' + r.missing.join('、')
  return r.late
    ? '实际到场晚 ' + r.late + ' 分钟，已提醒客服。验证后开始计时，用次卡预约的订单同时核销。'
    : '验证后开始计时。用次卡预约的订单同时核销。'
})

const extraNotice = computed(() => {
  const r = props.order
  if (props.message && props.message !== statusHint.value) return props.message
  if (r.warning && !isCancelReview.value && r.warning !== statusHint.value) return r.warning
  return ''
})

const stepCheckinSub = computed(() => {
  const r = props.order
  if (r.arrived) return localTime(r.arrived).slice(5)
  if (pending.value) return '核实中'
  if (needsSupplement.value) return '需补充'
  if (!props.canCheckin) return '暂不可签到'
  return '未完成'
})

const stepVerifySub = computed(() => {
  const r = props.order
  if (r.started) return localTime(r.started).slice(5)
  if (!r.arrived) return '未开始'
  if (r.help) return '处理中'
  if (hasMissingMaterials.value) return '待补材料'
  return '待核对'
})

const verifyPauseText = computed(() => {
  const r = props.order
  if (r.started) return ''
  if (r.restricted || isCancelReview.value) return '当前状态暂不可验证开始，请等待客服核实结果。'
  if (r.help) {
    return '客服处理期间暂停验码；恢复验证或由客服协助开始后将更新本页，期间不计时、不核销。'
  }
  if (hasMissingMaterials.value) {
    return '材料齐备并授权后才可验码开始，可通过下方「缺少材料」提醒平台跟进。'
  }
  return ''
})

const locateText = computed(() => {
  if (props.locating) return '正在定位…'
  if (props.point) return '已定位 · 重取'
  if (props.failed) return '定位失败 · 重试'
  return '单次定位'
})

const canReportTime = computed(() => !!props.order.reportAt && props.time >= props.order.reportAt)

const materialSub = computed(() =>
  hasMissingMaterials.value
    ? '材料未齐时提醒平台跟进，等待期间不计服务时长'
    : '所需证件或本单授权未齐时，联系平台跟进',
)
</script>

<template>
  <view class="b-arrival">
    <view class="overview">
      <view class="status-title">{{ statusTitle }}</view>
      <view class="status-hint" :class="{ warn: order.restricted || isCancelReview || needsSupplement || hasMissingMaterials }">
        {{ statusHint }}
      </view>
      <view class="steps">
        <view class="step" :class="{ done: !!order.arrived, active: !order.arrived }">
          <text class="step-name">签到</text>
          <text class="step-sub">{{ stepCheckinSub }}</text>
        </view>
        <view class="step-line" :class="{ done: !!order.arrived }" aria-hidden="true" />
        <view class="step" :class="{ done: !!order.started, active: !!order.arrived && !order.started }">
          <text class="step-name">开工验证</text>
          <text class="step-sub">{{ stepVerifySub }}</text>
        </view>
      </view>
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
        <text>{{ period }}</text>
      </view>
      <view class="stop">
        <image src="/static/care/order-visit.svg" aria-hidden="true" />
        <text>{{ order.area }}</text>
      </view>
      <view v-if="extraNotice" class="notice" role="alert">{{ extraNotice }}</view>
    </view>

    <!-- 状态 A：已开始（区分受限待交接与正常进行中） -->
    <view v-if="order.started" class="paper state-card">
      <template v-if="order.restricted">
        <view class="card-title">停止受限服务，配合交接</view>
        <view class="pending-tip">请立即停止受限服务并留存现场交接情况，先联系客服确认，也可进入服务页查看交接进度。</view>
      </template>
      <template v-else>
        <view class="card-title">服务进行中</view>
        <view class="state-desc">服务已正式开始并进入时长计时，请前往服务页跟进履约事项与反馈。</view>
      </template>
      <view class="fact-list">
        <view class="fact-row">
          <text class="fact-key">预计结束</text>
          <text class="fact-val">{{ localTime(order.end) }}</text>
        </view>
      </view>
    </view>

    <!-- 状态 B：异常签到核实中 -->
    <view v-else-if="!order.arrived && pending" class="paper state-card">
      <view class="card-title">核实进度</view>
      <view class="fact-list">
        <view class="fact-row">
          <text class="fact-key">计时与核销</text>
          <text class="fact-val">不计服务时长、不核销次卡</text>
        </view>
        <view class="fact-row">
          <text class="fact-key">后续步骤</text>
          <text class="fact-val">通过后仍须输入 6 位验证码</text>
        </view>
      </view>
      <view class="pending-tip">如需补充现场情况，退回后可在本页重新提交凭证，或直接联系客服核实。</view>
    </view>

    <!-- 状态 C0：受限/取消待核实/待补材料，暂不可签到 -->
    <view v-else-if="!order.arrived && !canCheckin" class="paper state-card">
      <view class="card-title">当前暂不可签到</view>
      <view class="pending-tip">待相关核实或材料齐备后恢复签到；等待期间不计服务时长、不核销次卡，如需协助请联系客服。</view>
    </view>

    <!-- 状态 C：签到前 -->
    <template v-else-if="!order.arrived">
      <view class="paper form-card">
        <view class="card-title">到场凭证</view>

        <view
          class="proof-row b-locate"
          :class="{ disabled: locating }"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          :aria-label="locateText"
          @tap="!locating && emit('locate')"
        >
          <view class="row-label">
            <text v-if="!exception || !missingItems.length" class="req">*</text>
            <text>当前位置</text>
          </view>
          <view class="status-pill" :class="{ ok: !!point, fail: failed && !point, busy: locating }">
            <view class="status-dot" aria-hidden="true" />
            <text>{{ locateText }}</text>
            <view v-if="!locating" class="chevron-right" aria-hidden="true" />
          </view>
        </view>

        <view class="photo-block">
          <view class="block-head">
            <view class="row-label">
              <text v-if="!exception || !missingItems.length" class="req">*</text>
              <text>现场标识照片</text>
            </view>
            <view class="photo-head-actions">
              <text class="tag-pill" :class="{ ok: !!photo }">{{ photo ? '已拍摄' : '待拍摄' }}</text>
              <view
                v-if="photo"
                class="clear-btn b-clear-photo"
                hover-class="row-press"
                :hover-start-time="0"
                :hover-stay-time="90"
                aria-role="button"
                aria-label="清除照片"
                @tap.stop="emit('clear-photo')"
              >清除</view>
            </view>
          </view>
          <view
            class="photo-slot b-camera"
            :class="{ filled: !!photo }"
            hover-class="row-press"
            :hover-start-time="0"
            :hover-stay-time="100"
            aria-role="button"
            :aria-label="photo ? '重新拍摄现场标识照片' : '拍摄现场标识照片'"
            @tap="!capturing && emit('camera')"
          >
            <template v-if="photo">
              <image
                v-if="!photoBroken"
                class="photo-thumb"
                :src="photo"
                mode="aspectFill"
                @error="photoBroken = true"
              />
              <view v-else class="photo-thumb photo-fallback" aria-hidden="true">已选</view>
              <view class="photo-info">
                <text class="photo-title">{{ photoBroken ? '图片预览失败，可重新拍摄' : '已拍摄现场标识照片' }}</text>
                <text class="photo-meta">仅用于核实到场，不用于服务反馈</text>
              </view>
              <text class="photo-action">重拍</text>
            </template>
            <template v-else>
              <view class="camera-mark" aria-hidden="true">
                <view class="camera-top" />
                <view class="camera-body"><view class="camera-lens" /></view>
              </view>
              <view class="photo-info">
                <text class="photo-title">{{ capturing ? '正在打开相机…' : '拍摄现场标识' }}</text>
                <text class="photo-meta">如医院标牌、科室导诊台外观</text>
              </view>
              <view class="photo-go">
                <text>去拍摄</text>
                <view class="chevron-right" aria-hidden="true" />
              </view>
            </template>
          </view>
        </view>

        <view class="privacy-tip">仅点击时定位一次；请避开人脸、病历、证件和门牌。禁拍时展开下方异常签到。</view>

        <view class="note-block">
          <view class="row-label">
            <text class="req">*</text>
            <text>到场说明</text>
          </view>
          <textarea
            class="b-note-input"
            :value="note"
            maxlength="200"
            :cursor-spacing="120"
            placeholder="填写到场位置及现场情况（勿填隐私信息）"
            placeholder-style="color:#726f6b"
            @input="emit('input-note', $event)"
          />
        </view>

        <view v-if="formError" class="inline-error" role="alert">{{ formError }}</view>
      </view>

      <view class="paper anomaly-card">
        <view
          class="anomaly-head b-anomaly-toggle"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          :aria-expanded="exception"
          @tap="emit('toggle-exception')"
        >
          <view class="anomaly-title-wrap">
            <text class="anomaly-title">禁拍或定位失败</text>
            <text v-if="!exception && failed && !point" class="anomaly-badge">建议展开</text>
          </view>
          <view class="anomaly-right">
            <text>{{ exception ? '收起' : '异常签到' }}</text>
            <view class="chevron-down" :class="{ up: exception }" aria-hidden="true" />
          </view>
        </view>

        <view v-if="exception" class="anomaly-body">
          <template v-if="missingItems.length">
            <view class="anomaly-summary">
              <view class="summary-line">
                <text class="summary-label">当前缺项</text>
                <text class="summary-val warn">{{ missingItems.join('、') }}</text>
              </view>
              <view class="summary-line">
                <text class="summary-label">可交凭证</text>
                <text class="summary-val">{{
                  providedItems.length ? providedItems.join('、') + '、到场说明' : '到场说明（定位与照片暂缺）'
                }}</text>
              </view>
              <view class="summary-tip">请如实写明异常原因，提交后由客服核实实际到场时间；核实通过后仍须验证开始。</view>
            </view>

            <view class="reason-chips">
              <view
                v-for="item in REASONS"
                :key="item"
                class="b-reason-chip"
                :class="{ on: reason === item }"
                hover-class="chip-press"
                :hover-start-time="0"
                :hover-stay-time="90"
                aria-role="button"
                @tap="emit('select-reason', item)"
              >{{ item }}</view>
            </view>

            <input
              class="b-reason-input"
              :value="reason"
              maxlength="80"
              confirm-type="done"
              :cursor-spacing="100"
              placeholder="请选择或填写异常原因"
              placeholder-style="color:#726f6b"
              @input="emit('input-reason', $event)"
            />
          </template>
          <view v-else class="anomaly-ready">
            当前定位与现场标识照片均已齐全，无需异常签到，可直接确认到场签到。
          </view>
        </view>
      </view>
    </template>

    <!-- 状态 D：已签到待验证与异常上报 -->
    <template v-else>
      <view class="paper verify-card">
        <view class="card-head">
          <text class="card-title">服务验证码</text>
          <text class="code-count" :class="{ invalid: !!codeError }">{{ code.length }} / 6 位</text>
        </view>

        <view v-if="verifyPauseText" class="pause-banner" role="alert">{{ verifyPauseText }}</view>

        <view class="code-wrap" :class="{ invalid: !!codeError, disabled: !canVerify }">
          <input
            class="b-code-input"
            :value="code"
            type="number"
            maxlength="6"
            confirm-type="done"
            :disabled="!canVerify"
            :cursor-spacing="125"
            aria-label="本单六位数字验证码"
            placeholder="输入 6 位数字验证码"
            placeholder-style="font-size:16px;letter-spacing:0;font-weight:400;color:#726f6b"
            @input="emit('input-code', $event)"
            @confirm="canVerify && emit('start')"
          />
          <view
            v-if="code.length && canVerify"
            class="code-clear"
            hover-class="row-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            aria-label="清空验证码"
            @tap.stop="emit('clear-code')"
          >清空</view>
        </view>

        <view class="code-meta" :class="{ invalid: !!codeError }" role="alert">
          {{ codeError || '请下单人确认到场后提供 6 位验证码；输入错误不会跳转，可直接修改重试。' }}
        </view>
      </view>

      <view class="paper assist-card">
        <view class="card-title">异常上报与协助</view>

        <view class="assist-section">
          <view class="assist-section-head">
            <text class="assist-title">联系不上用户</text>
            <text v-if="order.reportAt" class="wait-pill" :class="{ ready: canReportTime }">
              {{ canReportTime ? '已到上报时间' : '等待中' }}
            </text>
          </view>
          <view class="wait-box">
            <view class="wait-main">最早 {{ localTime(order.reportAt) }} 可上报</view>
            <view class="wait-rule">从预约与实际到场较晚者起等待，期间不计时、不核销</view>
          </view>

          <picker
            class="b-contact-picker"
            :range="CONTACT_OPTIONS"
            :disabled="contactDisabled"
            @change="emit('contact', $event)"
          >
            <view
              class="assist-action-row"
              :class="{ disabled: contactDisabled }"
              hover-class="row-press"
              :hover-start-time="0"
              :hover-stay-time="100"
              aria-role="button"
            >
              <text class="assist-action-label">登记联系结果</text>
              <view class="assist-action-go">
                <text>{{ contactDisabled ? '暂不可记录' : '去记录' }}</text>
                <view v-if="!contactDisabled" class="chevron-right" aria-hidden="true" />
              </view>
            </view>
          </picker>

          <view v-if="order.contacts?.length" class="contact-log">
            <view v-for="(item, idx) in order.contacts" :key="idx" class="log-item">
              <view class="log-dot" aria-hidden="true" />
              <text class="log-text">{{ item }}</text>
            </view>
          </view>
          <view v-else class="contact-empty">上报失联前，请先尝试联系本单联系人并登记结果。</view>

          <view
            class="b-lost-btn"
            :class="{ disabled: !canReportAbsent }"
            hover-class="line-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            :aria-disabled="!canReportAbsent"
            @tap="canReportAbsent && emit('request-help', '联系不上用户')"
          >{{ order.help ? '客服核实处理中' : '仍未联系上，上报客服' }}</view>
          <view v-if="!canReportAbsent && absentReason" class="absent-hint">{{ absentReason }}</view>
        </view>

        <view class="assist-divider" />

        <view
          class="assist-item b-assist-code"
          :class="{ disabled: helpDisabled }"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          :aria-disabled="helpDisabled"
          @tap="!helpDisabled && emit('request-help', '无法取得验证码')"
        >
          <view class="assist-item-body">
            <text class="assist-title">无法取得验证码</text>
            <text class="assist-desc">老人无手机或下单人无法给码，须由客服核实协助，不得跳过验证</text>
          </view>
          <view class="assist-item-go">
            <text>{{ order.help ? '处理中' : '请求协助' }}</text>
            <view v-if="!order.help" class="chevron-right" aria-hidden="true" />
          </view>
        </view>

        <view class="assist-divider" />

        <view
          class="assist-item b-assist-material"
          :class="{ disabled: helpDisabled }"
          hover-class="row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          :aria-disabled="helpDisabled"
          @tap="!helpDisabled && emit('request-help', '缺少材料')"
        >
          <view class="assist-item-body">
            <text class="assist-title">缺少材料</text>
            <text class="assist-desc">{{ materialSub }}</text>
          </view>
          <view class="assist-item-go">
            <text>{{ order.help ? '处理中' : '联系平台' }}</text>
            <view v-if="!order.help" class="chevron-right" aria-hidden="true" />
          </view>
        </view>
      </view>
    </template>

    <view class="lab-slot">
      <slot name="lab" />
    </view>
  </view>
</template>

<style scoped lang="scss">
.b-arrival {
  --arr-surface: #faf8f6;
  --arr-edge: #e6ded6;
  --arr-danger: #c33219;
  --arr-danger-bg: #fff5f3;
  --arr-danger-edge: #f1beb3;
  --arr-ok: #286d42;
  --arr-ok-bg: #eef8f1;
  padding-bottom: calc(108px + env(safe-area-inset-bottom, 0px));
  color: var(--care-text);
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}

.overview {
  background: linear-gradient(#ffffff, #fff2e7);
  padding: 12rpx 32rpx 58rpx;
}

.status-title {
  font-size: 42rpx;
  font-weight: 650;
  line-height: 1.3;
  color: var(--care-text);
}

.status-hint {
  margin-top: 10rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.55;
  color: var(--care-link);
}

.status-hint.warn {
  color: var(--arr-danger);
}

.steps {
  display: flex;
  align-items: center;
  gap: 14rpx;
  margin-top: 26rpx;
}

.step {
  position: relative;
  display: flex;
  flex-direction: column;
  padding-left: 28rpx;
  min-width: 0;
}

.step::before {
  content: '';
  position: absolute;
  left: 0;
  top: 11rpx;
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
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: var(--care-muted);
  line-height: 1.3;
}

.step.active .step-name,
.step.done .step-name {
  color: var(--care-text);
}

.step-sub {
  margin-top: 4rpx;
  font-size: max(11px, 22rpx);
  color: var(--care-muted);
  line-height: 1.35;
}

.step-line {
  flex: 1;
  min-width: 24rpx;
  max-width: 84rpx;
  height: 3rpx;
  background: #dfd2c6;
  margin-top: -18rpx;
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

.subject {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 14rpx;
  margin-bottom: 18rpx;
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
  margin-top: 12rpx;
  font-size: max(13px, 26rpx);
  color: var(--care-text);
}

.stop image {
  flex: none;
  width: 32rpx;
  height: 32rpx;
  margin-top: 4rpx;
}

.notice {
  margin-top: 18rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 25rpx);
  line-height: 1.55;
}

.card-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
}

.card-title {
  font-size: max(15px, 30rpx);
  font-weight: 600;
  color: var(--care-text);
  line-height: 1.4;
}

.state-desc,
.pending-tip {
  margin-top: 14rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.6;
  color: var(--care-muted);
}

.fact-list {
  margin-top: 14rpx;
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
}

.fact-val.accent {
  color: var(--care-link);
  font-weight: 600;
}

.pending-tip {
  margin-top: 18rpx;
  padding: 16rpx 18rpx;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
}

.proof-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 48px;
  margin-top: 14rpx;
  padding: 12rpx 0;
  border-bottom: 1px solid var(--care-border);
  user-select: none;
  transition: background-color 120ms ease-out, opacity 120ms ease-out;
}

.proof-row.disabled {
  opacity: 0.65;
}

.row-label {
  display: flex;
  align-items: center;
  gap: 6rpx;
  font-size: max(14px, 28rpx);
  font-weight: 500;
  color: var(--care-text);
}

.req {
  color: var(--arr-danger);
  font-weight: 600;
}

.status-pill {
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  flex: none;
  padding: 8rpx 14rpx;
  border-radius: 999px;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(12px, 25rpx);
  font-weight: 500;
}

.status-pill.ok {
  background: var(--arr-ok-bg);
  color: var(--arr-ok);
}

.status-pill.fail {
  background: var(--arr-danger-bg);
  color: var(--arr-danger);
}

.status-pill.busy {
  background: var(--arr-surface);
  color: var(--care-muted);
}

.status-dot {
  width: 10rpx;
  height: 10rpx;
  border-radius: 50%;
  background: currentColor;
}

.chevron-right {
  width: 11rpx;
  height: 11rpx;
  flex: none;
  border-top: 3rpx solid currentColor;
  border-right: 3rpx solid currentColor;
  transform: rotate(45deg);
}

.chevron-down {
  width: 11rpx;
  height: 11rpx;
  flex: none;
  border-right: 3rpx solid currentColor;
  border-bottom: 3rpx solid currentColor;
  transform: rotate(45deg) translate(-2rpx, -2rpx);
  transition: transform 160ms cubic-bezier(0.23, 1, 0.32, 1);
}

.chevron-down.up {
  transform: rotate(-135deg) translate(-2rpx, -2rpx);
}

.photo-block {
  margin-top: 22rpx;
}

.block-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
}

.photo-head-actions {
  display: flex;
  align-items: center;
  gap: 10rpx;
}

.tag-pill {
  padding: 4rpx 12rpx;
  border-radius: 6rpx;
  background: var(--arr-surface);
  color: var(--care-muted);
  font-size: max(11px, 22rpx);
  font-weight: 500;
}

.tag-pill.ok {
  background: var(--arr-ok-bg);
  color: var(--arr-ok);
}

.clear-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 36px;
  padding: 0 14rpx;
  border-radius: 8rpx;
  background: var(--arr-surface);
  color: var(--care-muted);
  font-size: max(12px, 24rpx);
  user-select: none;
}

.photo-slot {
  display: flex;
  align-items: center;
  gap: 18rpx;
  min-height: 76px;
  margin-top: 14rpx;
  padding: 18rpx 20rpx;
  border: 1px dashed #e6b28d;
  border-radius: 12rpx;
  background: #fffaf4;
  user-select: none;
  transition: background-color 120ms ease-out, border-color 120ms ease-out;
}

.photo-slot.filled {
  border-style: solid;
  border-color: var(--arr-edge);
  background: var(--arr-surface);
}

.camera-mark {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  flex: none;
  width: 76rpx;
  height: 76rpx;
  border-radius: 12rpx;
  background: #fff0e0;
}

.camera-top {
  width: 22rpx;
  height: 6rpx;
  border-radius: 3rpx 3rpx 0 0;
  background: var(--care-link);
  margin-bottom: -1rpx;
}

.camera-body {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 44rpx;
  height: 30rpx;
  border-radius: 6rpx;
  border: 3rpx solid var(--care-link);
}

.camera-lens {
  width: 14rpx;
  height: 14rpx;
  border-radius: 50%;
  border: 3rpx solid var(--care-link);
}

.photo-thumb {
  flex: none;
  width: 88rpx;
  height: 88rpx;
  border-radius: 10rpx;
  background: #eee7df;
}

.photo-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  color: var(--care-muted);
  font-size: max(12px, 24rpx);
}

.photo-info {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4rpx;
}

.photo-title {
  font-size: max(14px, 27rpx);
  font-weight: 500;
  color: var(--care-text);
}

.photo-meta {
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}

.photo-action,
.photo-go {
  display: inline-flex;
  align-items: center;
  gap: 6rpx;
  flex: none;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-link);
}

.privacy-tip {
  margin-top: 16rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
  color: var(--care-muted);
}

.note-block {
  margin-top: 22rpx;
}

.b-note-input {
  width: 100%;
  height: 98px;
  margin-top: 12rpx;
  padding: 20rpx 22rpx;
  box-sizing: border-box;
  border-radius: 10rpx;
  border: 1px solid var(--arr-edge);
  background: var(--arr-surface);
  color: var(--care-text);
  font-size: 16px;
  line-height: 1.55;
  caret-color: var(--care-action);
}

.inline-error {
  margin-top: 16rpx;
  padding: 14rpx 18rpx;
  border-radius: 10rpx;
  border: 1px solid var(--arr-danger-edge);
  background: var(--arr-danger-bg);
  color: var(--arr-danger);
  font-size: max(13px, 25rpx);
  line-height: 1.5;
}

.anomaly-card {
  padding-top: 12rpx;
  padding-bottom: 12rpx;
}

.anomaly-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  min-height: 48px;
  user-select: none;
}

.anomaly-title-wrap {
  display: flex;
  align-items: center;
  gap: 12rpx;
  min-width: 0;
  flex-wrap: wrap;
}

.anomaly-title {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
}

.anomaly-badge {
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: var(--arr-danger-bg);
  color: var(--arr-danger);
  font-size: max(11px, 22rpx);
  font-weight: 500;
}

.anomaly-right {
  display: inline-flex;
  align-items: center;
  gap: 10rpx;
  flex: none;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-link);
}

.anomaly-body {
  padding: 12rpx 0 18rpx;
  border-top: 1px solid var(--care-border);
}

.anomaly-summary {
  padding: 18rpx 20rpx;
  border: 1px solid #f2c496;
  border-radius: 10rpx;
  background: var(--care-tint);
}

.summary-line {
  display: flex;
  align-items: flex-start;
  gap: 16rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.55;
}

.summary-line + .summary-line {
  margin-top: 8rpx;
}

.summary-label {
  flex: none;
  color: var(--care-link);
  font-weight: 500;
}

.summary-val {
  flex: 1;
  min-width: 0;
  color: var(--care-text);
  font-weight: 500;
}

.summary-val.warn {
  color: var(--arr-danger);
  font-weight: 600;
}

.summary-tip {
  margin-top: 12rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
  color: var(--care-link);
}

.reason-chips {
  display: flex;
  flex-wrap: wrap;
  gap: 12rpx;
  margin-top: 18rpx;
}

.b-reason-chip {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 40px;
  padding: 0 22rpx;
  border: 1px solid var(--arr-edge);
  border-radius: 9rpx;
  background: #ffffff;
  color: var(--care-text);
  font-size: max(13px, 26rpx);
  user-select: none;
  transition: background-color 120ms ease-out, border-color 120ms ease-out, color 120ms ease-out;
}

.b-reason-chip.on {
  border-color: var(--care-brand);
  background: var(--care-tint);
  color: var(--care-link);
  font-weight: 600;
}

.b-reason-input {
  width: 100%;
  min-height: 46px;
  margin-top: 16rpx;
  padding: 0 22rpx;
  box-sizing: border-box;
  border: 1px solid var(--arr-edge);
  border-radius: 10rpx;
  background: var(--arr-surface);
  color: var(--care-text);
  font-size: 16px;
  caret-color: var(--care-action);
}

.anomaly-ready {
  padding: 16rpx 18rpx;
  border-radius: 10rpx;
  background: var(--arr-ok-bg);
  color: var(--arr-ok);
  font-size: max(13px, 25rpx);
  line-height: 1.55;
}

.code-count {
  flex: none;
  font-size: max(12px, 25rpx);
  font-weight: 500;
  color: var(--care-muted);
}

.code-count.invalid {
  color: var(--arr-danger);
}

.pause-banner {
  margin-top: 16rpx;
  padding: 16rpx 18rpx;
  border: 1px solid #f2c496;
  border-radius: 10rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 25rpx);
  line-height: 1.55;
}

.code-wrap {
  position: relative;
  display: flex;
  align-items: center;
  margin-top: 20rpx;
  border: 1px solid var(--arr-edge);
  border-radius: 12rpx;
  background: var(--arr-surface);
  transition: border-color 120ms ease-out, background-color 120ms ease-out;
}

.code-wrap.invalid {
  border-color: var(--arr-danger);
  background: var(--arr-danger-bg);
}

.code-wrap.disabled {
  opacity: 0.6;
}

.b-code-input {
  flex: 1;
  min-width: 0;
  height: 58px;
  padding: 0 56px;
  box-sizing: border-box;
  color: var(--care-text);
  font-size: 24px;
  font-weight: 600;
  letter-spacing: 8px;
  text-align: center;
  font-variant-numeric: tabular-nums;
  caret-color: var(--care-action);
}

.code-clear {
  position: absolute;
  right: 4px;
  top: 50%;
  transform: translateY(-50%);
  display: flex;
  align-items: center;
  justify-content: center;
  min-width: 44px;
  min-height: 44px;
  padding: 0 12px;
  font-size: max(13px, 25rpx);
  color: var(--care-muted);
  user-select: none;
}

.code-meta {
  margin-top: 14rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
  color: var(--care-muted);
}

.code-meta.invalid {
  color: var(--arr-danger);
  font-weight: 500;
}

.assist-section {
  margin-top: 18rpx;
}

.assist-section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  flex-wrap: wrap;
}

.assist-title {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
}

.wait-pill {
  padding: 4rpx 12rpx;
  border-radius: 6rpx;
  background: var(--arr-surface);
  color: var(--care-muted);
  font-size: max(11px, 22rpx);
  font-weight: 500;
}

.wait-pill.ready {
  background: var(--care-tint);
  color: var(--care-link);
}

.wait-box {
  margin-top: 12rpx;
  padding: 16rpx 18rpx;
  border-radius: 10rpx;
  background: var(--arr-surface);
}

.wait-main {
  font-size: max(13px, 26rpx);
  font-weight: 600;
  color: var(--care-text);
}

.wait-rule {
  margin-top: 4rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  line-height: 1.5;
}

.assist-action-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14rpx;
  min-height: 46px;
  margin-top: 10rpx;
  padding: 8rpx 0;
  user-select: none;
}

.assist-action-row.disabled {
  opacity: 0.55;
}

.assist-action-label {
  font-size: max(14px, 27rpx);
  color: var(--care-text);
}

.assist-action-go {
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-link);
}

.contact-log {
  margin-top: 6rpx;
  padding: 12rpx 16rpx;
  border-radius: 10rpx;
  background: var(--arr-surface);
}

.log-item {
  display: flex;
  align-items: center;
  gap: 12rpx;
  padding: 6rpx 0;
  font-size: max(12px, 25rpx);
  color: var(--care-text);
}

.log-dot {
  flex: none;
  width: 8rpx;
  height: 8rpx;
  border-radius: 50%;
  background: var(--care-brand);
}

.log-text {
  min-width: 0;
  flex: 1;
}

.contact-empty {
  margin-top: 4rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  line-height: 1.5;
}

.b-lost-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  margin-top: 18rpx;
  padding: 0 24rpx;
  border: 1px solid #f0b692;
  border-radius: 9rpx;
  background: #ffffff;
  color: var(--care-link);
  font-size: max(14px, 27rpx);
  font-weight: 500;
  user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out, background-color 120ms ease-out;
}

.b-lost-btn.disabled {
  border-color: var(--arr-edge);
  color: var(--care-muted);
  background: var(--arr-surface);
}

.absent-hint {
  margin-top: 10rpx;
  text-align: center;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.45;
}

.assist-divider {
  height: 1px;
  background: var(--care-border);
  margin: 22rpx 0;
}

.assist-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18rpx;
  min-height: 52px;
  padding: 6rpx 0;
  user-select: none;
}

.assist-item.disabled {
  opacity: 0.55;
}

.assist-item-body {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 6rpx;
}

.assist-desc {
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  line-height: 1.5;
}

.assist-item-go {
  display: inline-flex;
  align-items: center;
  gap: 8rpx;
  flex: none;
  font-size: max(13px, 25rpx);
  font-weight: 500;
  color: var(--care-link);
  white-space: nowrap;
}

.row-press {
  background: #f8f5f1;
}

.chip-press {
  opacity: 0.8;
}

.line-press {
  transform: scale(0.985);
  background: var(--care-tint);
}

.lab-slot {
  padding: 8rpx 24rpx 0;
}

@media (prefers-reduced-motion: reduce) {
  .proof-row,
  .photo-slot,
  .chevron-down,
  .b-reason-chip,
  .code-wrap,
  .b-lost-btn {
    transition: none;
  }
  .line-press {
    transform: none;
  }
}
</style>
