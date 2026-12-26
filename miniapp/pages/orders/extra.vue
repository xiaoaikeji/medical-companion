<script setup>
import { ref, computed, watch } from 'vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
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
</script>
<template>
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
</style>
