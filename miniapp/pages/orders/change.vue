<script setup>
import { computed, ref, reactive } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import { user, back, go, selection, businessTime, selectableWorkers } from '@/store/local.js'
import { currentOrder, place } from '@/store/booking.js'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { midnight } from '@/utils/schedule.js'
import { day, localTime, minute } from '@/utils/format.js'
import { mayAmend, amend, changeRequest } from '@/utils/arrangements.js'
import { checkSlot } from '@/utils/booking.js'
const { order: o } = currentOrder()
const kind = ref('联系信息'),
  message = ref(''),
  reason = ref(''),
  key = 'change' + Date.now()
const form = reactive({}),
  patch = ref({})
const version = ref()
const canEdit = computed(() => mayAmend(user.value, o.value) && version.value === o.value.version)
const at = ref(businessTime())
const dates = computed(() =>
  Array.from(
    { length: o.value.days + 1 },
    (_, i) => midnight(at.value) + i * day + (o.value.item.nightWindow ? 1320 : 660) * minute
  )
)
// 自选时分沿用刚选的日期，即使该日的快捷时刻已满，也不跳回今天。
const pickedDay = ref(0)
const clockBase = computed(() => patch.value.start || pickedDay.value || dates.value[0])
const people = computed(() =>
  selectableWorkers({ ...o.value, clockAt: at.value, requested: '', assigned: '' }, user.value)
    .filter(p => p.id !== (o.value.assigned || o.value.requested))
)
onLoad(() => {
  if (!mayAmend(user.value, o.value)) return
  version.value = o.value.version
  const { contact, phone, remark } = o.value
  Object.assign(form, { contact, phone, remark })
})
onShow(() => {
  if (!canEdit.value) return
  at.value = businessTime()
  if (selection.key === key && selection.patientId) {
    patch.value = {
      patientId: selection.patientId,
      summary: user.value.family.find((p) => p.id === selection.patientId)?.name,
    }
    selection.key = selection.patientId = ''
  }
  if (place.key === key && place.result) {
    patch.value = { ...place.result, summary: place.result.location }
    place.key = ''
    place.result = null
  }
})
function switchTo(s) {
  if (thirdAppearance.value && (kind.value === s || !canEdit.value)) return
  pickedDay.value = 0
  kind.value = s
  patch.value = {}
  message.value = ''
}
function selectTime(start) {
  if (thirdAppearance.value) {
    if (!canEdit.value || kind.value !== '改期') return
    pickedDay.value = start
  }
  const s = checkSlot(user.value, { ...o.value, start, clockAt: businessTime() })
  if (s.error || s.empty) {
    patch.value = {}
    message.value = s.error || '时段已满，请重选'
    return
  }
  patch.value = { start, summary: localTime(start) }
  message.value = ''
}
function timeChange(e) {
  if (thirdAppearance.value && (!canEdit.value || kind.value !== '改期')) return
  const [h, m] = e.detail.value.split(':').map(Number)
  const midnight = Math.floor((clockBase.value + 480 * minute) / day) * day - 480 * minute
  selectTime(midnight + (h * 60 + m) * minute)
}
function browse() {
  uni.switchTab({ url: '/pages/service/index' })
}
function family() {
  if (thirdAppearance.value && !canEdit.value) return
  selection.key = key
  selection.patientId = ''
  go('family/index', { pick: key })
}
function address() {
  if (thirdAppearance.value && !canEdit.value) return
  place.key = key
  place.result = null
  go('booking/place', {
    region: o.value.region,
    home: ['nursing', 'sharedchild'].includes(o.value.item.category) || o.value.item.id === 'chronic' ? 1 : 0,
  })
}
const saved = ref(false)
function save() {
  if (saved.value || !canEdit.value) return
  message.value =
    kind.value === '联系信息'
      ? amend(user.value, o.value, form)
      : changeRequest(user.value, o.value, kind.value, patch.value, reason.value)
  if (!message.value) {
    saved.value = true
    back()
  }
}
</script>
<template>
  <view v-if="canEdit" class="care-page bc" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="修改预约" /></view>
    <view v-if="thirdAppearance" class="current">
      <view class="lead">{{ o.name }}<text v-if="o.patient">{{ o.patient }}</text></view>
      <view>{{ o.time }} · {{ o.person || o.requestedPerson || '平台安排' }}</view>
      <view v-if="o.location">{{ o.location }}</view>
    </view>
    <view class="bc-card change-summary">
      <template v-if="!thirdAppearance">
      <view class="bc-title">{{ o.name }} · {{ o.patient }}</view>
      <view class="bc-note">{{ o.time }} · {{ o.person || o.requestedPerson || '平台安排' }}</view>
      </template>
      <view class="bc-options"
        ><view
          :id="'kind-' + i" class="bc-chip kind"
          v-for="(s,i) in ['联系信息', '改期', '换人', '换对象', '变更地点', '换项目']"
          :key="s"
          :class="{ 'bc-on': kind === s }"
          @tap="switchTo(s)"
          >{{ s }}</view
        ></view
      >
    </view>
    <view class="bc-card" v-if="kind === '联系信息'">
      <view class="bc-title">仅修改本单</view>
      <view class="bc-row"
        >联系人<input password class="name" v-model="form.contact" :placeholder="thirdAppearance ? '填写本单联系人' : ''" :cursor-spacing="120"
      /></view>
      <view class="bc-row"
        >联系电话<input password class="phone" v-model="form.phone" :placeholder="thirdAppearance ? '填写联系电话' : ''" maxlength="11" :cursor-spacing="120"
      /></view>
      <view class="bc-row"
        >备注<input v-model="form.remark" placeholder="不能通过备注更改地点或项目" :cursor-spacing="120"
      /></view>
    </view>
    <view class="bc-card" v-else-if="kind === '换项目'">
      <view class="bc-title">请先核对新项目再取消重订</view>
      <view class="bc-note"
        >新项目按当前价格及可约时间重新确认，不能直接补差。开始前取消原单全退，已占用权益按退款规则处理。</view
      >
      <view class="bc-line" @tap="browse">查看可预约项目</view>
    </view>
    <view class="bc-card" v-else>
      <view class="bc-title">申请{{ kind }}</view>
      <view class="bc-note">客服复核及您确认前保留原安排，变更生效后需重新核对签到和授权。</view>
      <template v-if="kind === '改期' && thirdAppearance">
        <scroll-view class="week" scroll-x :show-scrollbar="false">
          <view class="dates">
            <view v-for="(s,i) in dates" :key="s" class="day slot"
              :class="{ picked: patch.start === s }" aria-role="button" @tap="selectTime(s)">
              <text :class="{ 'current-day': midnight(clockBase) === midnight(s) }">{{ i === 0 ? '今天' : i === 1 ? '明天' : localTime(s).slice(5,10) }}</text>
              <text>{{ localTime(s).slice(11) }}</text>
            </view>
          </view>
        </scroll-view>
        <picker mode="time" :value="localTime(clockBase).slice(11)" @change="timeChange">
          <view class="bc-row">自选时间<text class="bc-link">{{ localTime(clockBase).slice(5,10) }}　选择时分 ›</text></view>
        </picker>
      </template>
      <template v-else-if="kind === '改期'">
        <view class="bc-options"
          ><view
            class="bc-chip slot"
            v-for="s in dates"
            :key="s"
            :class="{ 'bc-on': patch.start === s }"
            @tap="selectTime(s)"
            >{{ localTime(s).slice(5) }}</view
          ></view
        >
        <picker mode="time" @change="timeChange"
          ><view class="bc-row">自选时间<text>›</text></view></picker
        >
      </template>
      <view v-if="kind === '换人'">
        <view
          class="bc-row worker" :class="{ picked: thirdAppearance && patch.requested === p.id }"
          v-for="p in people"
          :key="p.id"
          @tap="patch = { requested: p.id, summary: p.name }"
          >{{ p.name }}<text>{{ p.district || o.region }} ›</text></view
        >
        <view class="bc-note" v-if="!people.length">暂无其他人员，可先联系平台</view>
      </view>
      <view class="bc-row patient" v-if="kind === '换对象'" @tap="family">选择服务对象 ›</view>
      <textarea v-if="kind === '换对象' && patch.patientId && o.item.category === 'agency'" class="case-text new-task"
        v-model="patch.task" :cursor-spacing="120" placeholder="重新填写新对象的办理事项" />
      <view class="bc-row address" v-if="kind === '变更地点'" @tap="address">重新选择地点 ›</view>
      <view class="bc-alert" v-if="patch.summary">{{ thirdAppearance ? '拟变更为' : '新安排' }} · {{ patch.summary }}</view>
      <input class="bc-input reason" v-model="reason" placeholder="请说明变更原因" :cursor-spacing="125" />
    </view>
    <view class="bc-alert bc-spaced" v-if="message">{{ message }}</view>
    <view class="bc-bar" v-if="kind !== '换项目'"
      ><view class="bc-primary bc-grow save" @tap="save">{{
        kind === '联系信息' ? '保存修改' : '提交申请'
      }}</view></view
    >
  </view>
  <view v-else class="care-page" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="修改预约" /></view>
    <view class="bc-card">当前订单不可修改，请返回查看最新状态。</view>
  </view>
</template>
<style scoped lang="scss">
@import "./case.scss";
@import "./adjust-third.scss";
.care-second .change-summary { margin:0; border-radius:0; padding:30rpx 28rpx; }
.care-second .change-summary .bc-options { margin-top:24rpx; }
.care-second .kind { flex:1 0 26%; text-align:center; }
.adjust-third {
  .change-summary { margin-top:0; padding:14rpx; }
  .change-summary .bc-options { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:10rpx; margin:0; }
  .kind { padding:6rpx; }
  .reason { width:100%; box-sizing:border-box; }
  .week { width:100%; margin-top:20rpx; }
  .dates { display:flex; gap:12rpx; }
  .day { flex:none; width:132rpx; display:flex; flex-direction:column; align-items:center; gap:6rpx; padding:16rpx 0; border-radius:18rpx; font-size:max(13px,26rpx); background:#f5f6f9; }
  .current-day { color:var(--care-link); font-weight:600; }
  .picked { background:var(--care-tint); color:var(--care-link); box-shadow:inset 0 0 0 1px #64bdb7; }
  .worker { padding-inline:16rpx; border-radius:12rpx; }
  .new-task { background:#f4f6f9; border-radius:18rpx; width:100%; height:180rpx; padding:16rpx; box-sizing:border-box; }
  .bc-alert:not(.bc-spaced) { color:var(--care-link); background:var(--care-tint); }
}
</style>
