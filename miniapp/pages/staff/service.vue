<script setup>
import OrderFields from './components/order_fields.vue'
import { ref } from 'vue'
import { useStaffOrder, timerLabel } from '@/store/staff.js'
import { staffMoney } from '@/utils/staff-display.js'
import { localTime, minute } from '@/utils/format.js'
import { back, toast } from '@/store/local.js'
import { selectPhoto } from '@/utils/native.js'
const { row: r, act, time, fields, reveal, closeFields, message, tick } = useStaffOrder()
const text = ref(''),
  images = ref([]),
  panel = ref(''),
  units = ref(1),
  reason = ref('')
function ask(title) {
  panel.value = title
  reason.value = ''
}
async function photo() {
  const path = await selectPhoto()
  if (path && r.value?.stage === 'active') images.value.push(path)
}
function confirm() {
  const name = panel.value
  if (
    !act(name, {
      units: Number(units.value),
      text: text.value,
      images: [...images.value],
      reason: reason.value,
      confirmed: true,
    })
  )
    return
  panel.value = ''
  if (['完成', '中断'].includes(name)) {
    text.value = ''
    images.value = []
    closeFields()
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
  } else toast(name === '申请交接' ? '已提交客服，等待协调' : '加时进度已更新')
}
</script>
<template>
  <page-meta :page-style="panel || fields.length ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-work">
    <view class="care-header"><custom-page-header inverse back title="服务进度" /></view>
    <template v-if="r && r.stage === 'active' && r.started">
      <view class="bc-hero">
        <view class="bc-between"
          ><view class="bc-head">{{ r.name }}</view
          ><view class="bc-tag">{{ r.restricted ? '等待交接' : '服务中' }}</view></view
        >
        <view class="elapsed">{{ timerLabel(time - r.started, true) }}</view>
        <view class="bc-sub"
          >实际开始 {{ localTime(r.started) }}<view>预计结束 {{ localTime(r.end) }}</view></view
        >
      </view>
      <view class="bc-alert bc-spaced" v-if="message || r.restricted">{{ message || r.restricted }}</view>
      <view class="bc-card">
        <view v-if="!r.restricted" class="bc-row reveal" @tap="reveal()"
          >本单授权资料<text class="status">按需查看 ›</text></view
        >
        <view class="bc-row" v-if="r.rate"
          >加时与补款<text class="bc-link"
            >{{ r.rate }} 元 / {{ r.unit === 60 ? '小时' : r.unit + ' 分钟' }}</text
          ></view
        >
        <view class="bc-note" v-else>本项目不支持付费加时。</view>
        <view v-for="x in r.segments" :key="x.no" class="bc-row"
          ><view
            >加时 {{ x.minutes }} 分钟 · {{ staffMoney(x.amount) }}<view class="bc-note">{{ x.no }}</view></view
          >{{ x.status }}</view
        >
        <view v-if="r.rate" class="bc-note">实际履行的加时按补款金额 × {{ r.extraPercent }}% 单独计佣</view>
        <template v-if="r.extra">
          <view class="bc-alert"
            >{{ r.extra.by }}发起 · 加时 {{ r.extra.minutes }} 分钟 · {{ staffMoney(r.extra.amount) }}
            <view>{{ r.extra.status }}，到账复核前原结束时间不变。</view></view
          >
          <view class="bc-between" v-if="r.extra.status === '待双方确认'">
            <view class="bc-line" @tap="act('放弃加时')">放弃加时</view>
            <view v-if="r.extra.by === '下单人'" class="bc-primary approve" @tap="ask('同意加时')"
              >同意加时</view
            >
            <text v-else class="bc-small">待下单人确认</text>
          </view>
        </template>
        <view v-else-if="r.rate && !r.restricted" class="bc-line extra" @tap="ask('申请加时')">申请加时</view>
      </view>
      <view class="bc-card">
        <view class="bc-title">服务反馈 · {{ r.required ? '必填' : '选填' }}</view>
        <textarea
          v-model="text"
          class="feedback"
          placeholder="记录完成事项、交接结果及注意事项"
          :cursor-spacing="128"
        />
        <view class="bc-options">
          <image
            v-for="(src, i) in images"
            :key="src"
            class="preview"
            :src="src"
            mode="aspectFill"
            @tap="images.splice(i, 1)"
          />
        </view>
        <view class="bc-line photo" @tap="photo">添加反馈照片</view>
        <view class="bc-note">请避开病历、证件和无关人员。点击已选照片移除，签到照片不会用于反馈。</view>
      </view>
      <view class="bc-card">
        <view v-if="r.handover" class="bc-alert">{{ r.handover }} · 等待客服核实各方实际服务时段</view>
        <view v-else class="bc-row handover" @tap="ask('申请交接')">申请交接<text>›</text></view>
        <view class="bc-row bc-bad interrupt" @tap="ask('中断')">服务已中断，报告客服<text>›</text></view>
      </view>
      <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
      <view class="bc-bar">
        <view
          ><custom-consultation><view class="bc-line">联系客服</view></custom-consultation></view
        >
        <view class="bc-primary bc-grow complete" @tap="ask('完成')">提交完成</view>
      </view>
      <order-fields :fields="fields" :urgent="r.urgent" @close="closeFields" @urgent="reveal(true)" />
      <custom-panel v-if="panel" :title="panel === '完成' ? '确认提交完成' : panel" @close="panel = ''">
        <template v-if="panel === '申请加时' || panel === '同意加时'">
          <view class="bc-options" v-if="!r.extra">
            <view
              v-for="n in [1, 2, 3]"
              :key="n"
              class="bc-chip"
              :class="{ 'bc-on': n === units }"
              @tap="units = n"
              >{{ n * r.unit }} 分钟</view
            >
          </view>
          <view v-if="!r.extra" class="bc-row"
            >加时份数<input
              type="number"
              v-model.number="units"
              placeholder="填写计费单位数"
              :cursor-spacing="100"
          /></view>
          <view class="bc-note"
            >每份 {{ r.unit }} 分钟，延长 {{ r.extra ? r.extra.minutes : (units || 0) * r.unit }} 分钟</view
          >
          <view class="bc-row"
            >独立补款<text class="bc-money"
              >{{
                r.extra ? staffMoney(r.extra.amount) : staffMoney((Number(units) || 0) * Math.round(r.rate * 100))
              }}</text
            ></view
          >
          <view class="bc-row"
            >补款后预计结束<text>{{
              localTime(r.end + (r.extra ? r.extra.minutes : (Number(units) || 0) * r.unit) * minute)
            }}</text></view
          >
          <view class="bc-note">双方同意后由下单人补款，不使用会员优惠或权益。</view>
        </template>
        <template v-else-if="panel === '完成'">
          <view v-if="time < r.end" class="bc-alert"
            >尚未到预计结束时间，请确认约定事项已完成，用户同意无需继续。未履行的加时段将交客服核实。</view
          >
          <view class="bc-note">本次服务将停止计时并收回授权资料，等待下单人确认完成。</view>
        </template>
        <template v-else>
          <view class="bc-note">{{
            panel === '中断' ? '停止计时，暂停自动完成与相关结算，转客服核实。' : '交接生效前，原安排保留。'
          }}</view>
          <textarea
            class="reason"
            v-model="reason"
            placeholder="请填写原因及实际情况"
            :cursor-spacing="110"
          />
        </template>
        <view class="bc-primary confirm" @tap="confirm">{{
          panel === '完成' && time < r.end ? '用户已同意，确认结束' : '确认' + panel
        }}</view>
      </custom-panel>
    </template>
    <view class="bc-card" v-else>
      <view class="bc-title">{{ r ? r.title : '暂无查看权限' }}</view>
      <view class="bc-note">{{
        r && r.early ? '服务中断，已暂停自动完成，等待客服核实。' : '本单联系人、地址和证件资料已隐藏。'
      }}</view>
      <view class="bc-line" @tap="back">返回</view>
      <custom-staff-lab class="dev-staff" v-if="r" :no="r.no" @updated="tick" />
    </view>
  </view>
</template>
<style scoped>
.care-work .preview { display:block; width:86px; height:86px; margin:10px 0; border-radius:10px; }
.elapsed {
  font-weight: 600;
  font-size: 36px;
  line-height: 1.5;
  margin: 10px 0;
}
</style>
