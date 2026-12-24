<script setup>
import { ref, computed } from 'vue'
import { secondAppearance } from '@/store/appearance.js'
import { currentOrder } from '@/store/booking.js'
import { user } from '@/store/local.js'
import { orderMoney as money } from '@/utils/orders.js'
import { localTime, minute } from '@/utils/format.js'
import { requestExtra, approveExtra, payExtra } from '@/utils/fulfillment.js'
import { finish } from '@/utils/booking.js'
const { order: o } = currentOrder()
const unit=computed(()=>o.value?.item.extraUnitMinutes??60)
const units = ref(1),
  mode = ref(0),
  message = ref('')
const queryChoice = ref(0)
const queryEvents = ['仍在核实', '确认补款到账', '确认未付并关单']
const querying = computed(() => o.value?.extra?.status === '核实中')
const events = ['正常补款', '排班冲突', '补款核实中', '确认未付并关单', '到账时冲突']
function simulate({ detail }) {
  if (querying.value) queryChoice.value = +detail.value
  else mode.value = +detail.value
}
let lastTap = -Infinity
function submit(event) {
  const d = o.value
  if (!d || d.status !== '服务中') return
  // 同一位置的按钮会从同意加时变成补款。旧事件和连续点按不可跨步。
  const shown = event?.currentTarget?.dataset?.phase
  if (shown && shown !== (d.extra?.status || '申请加时')) return
  if (Number.isFinite(event?.timeStamp)) {
    if (event.timeStamp - lastTap < 400) return
    lastTap = event.timeStamp
  }
  const a = user.value
  if (mode.value === 1 || mode.value === 4) d.scenario = '下一单占用'
  try {
    if (!d.extra) message.value = requestExtra(a, d, Number(units.value), '下单人')
    else if (d.extra.status === '待双方确认') message.value = approveExtra(a, d, '下单人')
    else if (querying.value)
      message.value = payExtra(a, d, ['核实中', '成功', '关单'][queryChoice.value], true)
    else
      message.value = payExtra(
        a,
        d,
        mode.value === 2 ? '核实中' : mode.value === 3 ? '关单' : '成功'
      )
  } finally {
    d.scenario = ''
    mode.value = queryChoice.value = 0
  }
}
</script>
<template>
  <view v-if="o && o.item.extra && (o.status === '服务中' || o.segments.length)" class="care-page bc" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back title="加时与补款" /></view>
    <view v-if="secondAppearance" class="bc-hero">
      <view class="bc-head">{{ o.extra ? o.extra.status : '加时与补款' }}</view>
      <view class="bc-sub">{{ o.name }} · {{ o.person }}</view>
    </view>
    <view class="bc-card">
      <view v-if="!secondAppearance" class="bc-title">{{ o.name }} · {{ o.person }}</view>
      <view class="bc-row"
        >原单<text>{{ o.no }}</text></view
      >
      <view class="bc-row"
        >当前预计结束<text>{{ localTime(finish(o)) }}</text></view
      >
    </view>
    <view class="bc-card" v-if="o.status === '服务中'">
      <view class="bc-title">{{ o.extra ? o.extra.by + '发起 · ' + o.extra.status : '选择加时时长' }}</view>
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
      <view class="bc-row"
        >延长 {{ o.extra ? o.extra.minutes : (Number(units)||0) * unit }} 分钟<text class="bc-money"
          >¥{{ o.extra ? money(o.extra.amount) : money((Number(units)||0)*Math.round(o.item.extra*100)) }}</text
        ></view
      >
      <view class="bc-row"
        >补款生效后结束<text>{{
          localTime(finish(o) + (o.extra ? o.extra.minutes : (Number(units)||0) * unit) * minute)
        }}</text></view
      >
      <view class="bc-note"
        >按原约定每 {{unit}} 分钟 ¥{{ o.item.extra }}，双方确认后独立补款。无优惠，不用积分和次卡，不再派人。</view
      >
      <view v-if="o.extra && o.extra.no" class="bc-note"
        >补款单 {{ o.extra.no }}<view>支付编号 {{ o.extra.paymentNo }}</view></view
      >
      <view class="bc-alert" v-if="message">{{ message }}</view>
      <view v-if="o.extra && o.extra.status === '待双方确认'" class="bc-line dismiss" @tap="o.extra = null"
        >放弃本次加时</view
      >
    </view>
    <view class="bc-card" v-if="o.segments.length"
      ><view class="bc-title">分段记录</view>
      <view v-for="x in o.segments" :key="x.no"
        ><view class="bc-row"
          >{{ x.minutes }} 分钟 · {{ x.status }}<text>¥{{ money(x.amount) }}</text></view
        ><view class="bc-note">{{ x.no }} · {{ x.paymentNo }}</view></view
      >
    </view>
    <picker :range="querying ? queryEvents : events" :value="querying ? queryChoice : mode" @change="simulate"
      ><view class="bc-note bc-spaced">开发预览 · {{ querying ? queryEvents[queryChoice] : events[mode] }} ›</view></picker
    >
    <view class="bc-bar" v-if="o.status === '服务中'">
      <view v-if="o.extra && o.extra.by === '下单人' && o.extra.status === '待双方确认'" class="bc-note"
        >等待服务人员同意</view
      >
      <view v-else class="bc-primary bc-grow submit" :data-phase="o.extra ? o.extra.status : '申请加时'" @tap="submit">{{
        !o.extra
          ? '申请加时'
          : o.extra.status === '待双方确认'
            ? '同意加时'
            : o.extra.status === '核实中'
              ? '查询原补款'
              : '确认微信补款'
      }}</view>
    </view>
  </view>
  <view v-else class="care-page" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back title="加时与补款" /></view>
    <view class="bc-card">当前无法查看加时，请返回原单核实。</view>
  </view>
</template>
<style scoped lang="scss">
@import "./case.scss";
</style>
