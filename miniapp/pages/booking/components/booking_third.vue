<script setup>
import { ref } from 'vue'
import { serviceDuration } from '@/utils/catalog.js'

defineProps({
  item: Object, region: String, agency: Boolean, home: Boolean, elder: Boolean, urgent: Boolean,
  message: String, errors: Object, patient: String, suggested: String, contact: String, phone: String,
  task: String, delivery: String, location: String, time: String, timeHint: String, conflict: String,
  staff: String, staffWarning: String, careLabel: String, remark: String, plan: String, notice: String,
})
const emit = defineEmits(['open', 'family', 'contact', 'phone', 'blur', 'task', 'location', 'calendar', 'care', 'remark', 'plans'])
const fallback = ref(false)
</script>

<template>
  <view class="booking-third">
    <view class="wash">
      <view class="product" aria-role="button" hover-class="press" @tap="emit('open', '服务内容')">
        <image v-if="item.photo && !fallback" :src="item.photo" mode="aspectFill" @error="fallback = true" />
        <image v-else src="/static/care/c-clinic.svg" mode="aspectFit" />
        <view class="intro">
          <view class="title">{{ item.name }}</view>
          <view class="duration">{{ item.perVisit ? '按次服务 · ' : '服务时长 ' }}{{ serviceDuration(item) }}</view>
        </view>
        <view class="more">服务内容</view>
      </view>
    </view>
    <view v-if="message" class="alert" role="alert">{{ message }}</view>
    <view class="sheet">
      <view class="head">
        <view class="caption">{{ agency ? '代办安排' : home ? '上门安排' : '就诊安排' }}</view>
        <view class="city" aria-role="button" hover-class="press" @tap="emit('open','服务地区')">
          <view class="pin" />{{ region || '选择服务地区' }}<view class="down" />
        </view>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <template v-if="agency">
        <view class="row"><text class="required">办理事项</text>
          <input class="task" :value="task" :cursor-spacing="124" placeholder="请填写办理事项" @input="emit('task', $event.detail.value)" />
        </view>
        <view v-if="errors.task" class="warning">{{ errors.task }}</view>
        <view class="row delivery" aria-role="button" hover-class="press" @tap="emit('open','交接方式')">
          <text class="required">交接方式</text><view class="value" :class="{ muted: !delivery }">{{ delivery || '请选择' }}</view>
        </view>
        <view v-if="errors.delivery" class="warning">{{ errors.delivery }}</view>
      </template>
      <!-- #endif -->
      <view class="row location" aria-role="button" hover-class="press" @tap="emit('location')">
        <text :class="{ required: !agency }">{{ elder ? '长者所在地' : home ? '上门地址' : '就诊医院' }}</text>
        <view class="value" :class="{ muted: !location }">{{ location || (agency ? '可后补' : home ? '填写本次地址' : '选择医院和院区') }}</view>
      </view>
      <view v-if="errors.location || agency || elder" class="hint" :class="{ warning: errors.location }">{{ errors.location ||
        (elder ? '按长者所在地安排，可留家属电话。' : '医院和证件可后补，时间未定可选择稍后补时间。') }}</view>
      <view class="row date" aria-role="button" hover-class="press" @tap="emit('calendar')">
        <text class="required">服务时间</text><view class="value" :class="{ muted: !time }">{{ time || '选择日期和时段' }}</view>
      </view>
      <view v-if="errors.time || conflict || timeHint" class="hint" :class="{ warning: errors.time || conflict }">{{ errors.time || conflict || timeHint }}</view>
      <view class="row staff" aria-role="button" hover-class="press" @tap="emit('open','服务人员')">
        <text>服务人员</text><view class="value" :class="{ warning: staffWarning || errors.staff }">{{ staff }}</view>
      </view>
      <view v-if="staffWarning" class="warning" @tap="emit('open','服务人员')">{{ staffWarning }}</view>
    </view>

    <view class="sheet">
      <view class="head"><view class="caption">本单资料</view></view>
      <view class="row patient" aria-role="button" hover-class="press" @tap="emit('family')">
        <text class="required">服务对象</text>
        <view class="value" :class="{ muted: !patient }">{{ patient || (suggested ? '原对象 ' + suggested + ' · 去确认' : '请选择服务对象') }}</view>
      </view>
      <view v-if="errors.patient" class="warning">{{ errors.patient }}</view>
      <view class="row"><text class="required">联系人</text>
        <input class="contact" :value="contact" aria-label="本单联系人" placeholder="请填写姓名"
          :cursor-spacing="124" @input="emit('contact', $event.detail.value)" />
      </view>
      <view v-if="errors.contact" class="warning">{{ errors.contact }}</view>
      <view class="row"><text class="required">联系电话</text>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <input class="phone" :value="phone" aria-label="联系电话" type="number" maxlength="11" placeholder="请填写联系电话"
          :cursor-spacing="124" @input="emit('phone', $event.detail.value)" @blur="emit('blur')" />
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <input class="phone" :value="phone" aria-label="联系电话" type="text" maxlength="30" placeholder="请填写联系电话"
          :cursor-spacing="124" @input="emit('phone', $event.detail.value)" @blur="emit('blur')" />
        <!-- #endif -->
      </view>
      <view v-if="errors.phone" class="warning">{{ errors.phone }}</view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="!agency" class="row care" aria-role="button" hover-class="press" @tap="emit('care')">
        <text :class="{ required: urgent }">{{ urgent ? '照护与紧急联系' : '本次照护' }}</text>
        <view class="value">{{ careLabel }}</view>
      </view>
      <view v-if="errors.emergency" class="warning">{{ errors.emergency }}</view>
      <view class="remark-label">服务需求</view>
      <textarea class="remark" :value="remark" :cursor-spacing="130" maxlength="140" auto-height
        placeholder="选填，可补充本次服务需求" @input="emit('remark', $event.detail.value)" />
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="urgent" class="row care" aria-role="button" hover-class="press" @tap="emit('care')">
        <text class="required">紧急联系</text><view class="value">{{ careLabel }}</view>
      </view>
      <view v-if="errors.emergency" class="warning">{{ errors.emergency }}</view>
      <!-- #endif -->
    </view>

    <view class="sheet">
      <view class="head"><view class="caption">费用与优惠</view></view>
      <view class="row plan" aria-role="button" hover-class="press" @tap="emit('plans')">
        <text>结算方式</text><view class="value">{{ plan }}</view>
      </view>
      <view class="terms">{{ item.extra ? '' : item.notice }} {{ notice }}</view>
    </view>
  </view>
</template>

<style scoped>
.booking-third { color:#22262a; font-size:max(14px,29rpx); line-height:1.5; overflow-wrap:anywhere; }
.wash { padding:30rpx 36rpx 56rpx; margin-bottom:-48rpx; background:linear-gradient(180deg,#d3f6f5,#edf9f9 72%,#f4f5f9); }
.product,.head,.caption,.row,.city,.more,.value { display:flex; align-items:center; }
.product { gap:24rpx; margin-bottom:24rpx; }
.product image { flex:none; width:112rpx; height:112rpx; border-radius:50%; border:4rpx solid #fff; }
.intro { flex:1; min-width:0; }
.title { font-size:36rpx; font-weight:650; line-height:1.35; }
.duration { color:#486164; margin-top:10rpx; font-size:26rpx; }
.more,.city { color:var(--care-link, #096a69); font-size:max(13px,26rpx); gap:12rpx; min-height:44px; }
.more::after,.value::after { content:''; flex:none; width:11rpx; height:11rpx; border-top:3rpx solid; border-right:3rpx solid; transform:rotate(45deg); }
.sheet { margin:0 24rpx 24rpx; padding:0 32rpx 8rpx; background:white; border-radius:30rpx; }
.head { justify-content:space-between; gap:20rpx; min-height:104rpx; }
.caption { font-weight:650; font-size:33rpx; gap:14rpx; }
.caption::before { content:''; width:9rpx; height:29rpx; background:linear-gradient(#45c8bb,#3dacb2); border-radius:8rpx; }
.city { max-width:55%; }
.pin { width:23rpx; height:23rpx; border:3rpx solid; border-radius:50% 50% 50% 0; transform:rotate(-45deg); position:relative; margin-bottom:6rpx; }
.pin::after { content:''; position:absolute; inset:5rpx; border-radius:50%; background:currentColor; }
.down { border:8rpx solid transparent; border-top-color:currentColor; margin-top:8rpx; }
.row,.remark-label { border-top:1rpx solid #edf0f3; min-height:max(46px,100rpx); justify-content:space-between; gap:16rpx; padding:18rpx 0; }
.required::after { content:'*'; margin-left:6rpx; color:#df542d; }
.row text { flex:none; }
.value,.row input { flex:1; min-width:0; justify-content:flex-end; gap:16rpx; color:var(--care-link, #096a69); text-align:right; font-size:inherit; }
.row input { color:#22262a; min-height:32px; }
.value::after { color:#acb2bc; margin-right:4rpx; }
.muted { color:#858c97; }
.hint,.warning,.terms { color:#697380; font-size:max(12px,25rpx); line-height:1.65; padding:0 0 18rpx; }
.hint,.warning { margin-top:-8rpx; }
.warning,.alert { color:#b5431c; }
.value.warning { margin:0; padding:0; font-size:inherit; }
.alert { margin:0 24rpx 24rpx; background:#fff4e6; border-radius:18rpx; padding:22rpx 28rpx; font-size:27rpx; }
.remark-label { min-height:0; padding-top:26rpx; }
.remark { box-sizing:border-box; width:100%; min-height:122rpx; line-height:1.6; font-size:28rpx; padding:20rpx; background:#f6f7fa; border-radius:16rpx; margin-bottom:24rpx; }
.terms { padding-bottom:22rpx; }
.press { opacity:.65; }
</style>
