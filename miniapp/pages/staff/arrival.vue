<script setup>
import { computed, ref } from 'vue'
import { useStaffOrder } from '@/store/staff.js'
import { localTime } from '@/mock/booking.js'
import { selectPhoto } from '@/utils/native.js'
import { back, toast } from '@/store/local.js'
const { row: r, act, time, open, message, tick } = useStaffOrder()
const locating = ref(false),
  point = ref(null),
  photo = ref(''),
  note = ref(''),
  reason = ref('')
const failed = ref(false),
  exception = ref(false),
  code = ref('')
const pending = computed(() => r.value?.checkin === '客服核实中')
const missing = computed(() =>
  [!point.value ? '定位' : '', !photo.value ? '现场照片' : ''].filter(Boolean).join('、'),
)
async function locate() {
  if (locating.value) return
  locating.value = true
  point.value = null
  failed.value = false
  try {
    const { latitude, longitude } = await uni.getLocation({ type: 'gcj02' })
    if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) throw new Error()
    if (r.value) point.value = { latitude, longitude }
  } catch {
    failed.value = exception.value = true
  } finally {
    locating.value = false
  }
}
async function camera() {
  const path = await selectPhoto(true)
  if (path && r.value) photo.value = path
}
function check() {
  if (locating.value) return toast('请等待定位结果')
  if (
    act('签到', {
      point: point.value,
      photo: photo.value,
      note: note.value,
      reason: exception.value ? reason.value : '',
    })
  ) {
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    toast(r.value.arrived ? '已签到，请验证开始' : '已提交客服核实')
  }
}
function start() {
  if (act('验证', { code: code.value.trim() })) open('service', true)
  else {
    code.value = ''
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
  }
}
function help(s) {
  if (act('求助', { reason: s })) toast('已提交客服处理')
}
function logContact(e) {
  act('联系', { reason: ['未接听', '关机或无法接通', '已联系上'][+e.detail.value] })
}
</script>
<template>
  <view class="care-page bc work">
    <view class="care-header"
      ><custom-page-header inverse back :title="r && r.arrived ? '验证开始' : '到场签到'"
    /></view>
    <template v-if="r && r.stage === 'active'">
      <view class="bc-hero"
        ><view class="bc-head">{{ r.name }}</view
        ><view class="bc-sub">{{ r.time }} · {{ r.area }}</view></view
      >
      <view class="bc-alert bc-spaced" v-if="message || r.restricted || r.warning">{{
        message || r.restricted || r.warning
      }}</view>
      <view v-if="r.started" class="bc-card"
        ><view class="bc-primary" @tap="open('service', true)">进入服务</view></view
      >
      <template v-else-if="!r.arrived">
        <view class="bc-card" v-if="pending">
          <view class="bc-title">异常签到 · 客服核实中</view
          ><view class="bc-note">核实通过后再验证开始，等待期间不计服务时长。</view>
          <custom-consultation><view class="bc-line">联系客服</view></custom-consultation>
        </view>
        <template v-else>
          <view class="bc-card">
            <view class="bc-title">到场凭证</view>
            <view class="bc-alert" v-if="r.checkinResult">{{ r.checkinResult }}</view>
            <view class="bc-row locate" @tap="locate"
              >当前位置<text class="status"
                >{{
                  locating
                    ? '正在定位…'
                    : point
                      ? '已定位 · 重新获取'
                      : failed
                        ? '定位失败 · 重试'
                        : '单次定位'
                }}
                ›</text
              ></view
            >
            <view class="bc-row camera" @tap="camera"
              >现场标识<text class="status">{{ photo ? '重新拍照' : '打开相机' }} ›</text></view
            >
            <image v-if="photo" class="preview" :src="photo" mode="aspectFill" />
            <view class="bc-note"
              >仅在点击时获取一次位置。拍摄现场标识，请避开人脸、病历、证件和门牌。禁拍时请用异常签到。</view
            >
            <textarea
              v-model="note"
              class="note"
              placeholder="填写到场位置和现场情况"
              :cursor-spacing="115"
            />
          </view>
          <view class="bc-card">
            <view class="bc-row anomaly" @tap="exception = !exception"
              >禁拍或定位失败<text class="status">{{ exception ? '收起' : '异常签到' }} ›</text></view
            >
            <template v-if="exception">
              <view class="bc-note"
                >缺少{{ missing || '无' }}。请提交能取得的凭证，由客服核实实际到场时间。</view
              >
              <view class="bc-options"
                ><view
                  v-for="v in ['现场禁拍', '定位失败', '现场禁拍且定位失败']"
                  :key="v"
                  class="bc-chip reason"
                  :class="{ 'bc-on': reason === v }"
                  @tap="reason = v"
                  >{{ v }}</view
                ></view
              >
              <input v-model="reason" class="bc-input" placeholder="填写异常原因" :cursor-spacing="100" />
            </template>
          </view>
          <view class="bc-bar"
            ><view class="bc-primary bc-grow submit" @tap="check">{{
              exception && missing ? '提交异常签到' : '确认到场签到'
            }}</view></view
          >
        </template>
      </template>
      <template v-else>
        <view class="bc-card">
          <view class="bc-title">验证开始</view>
          <view class="bc-note"
            >{{ localTime(r.arrived) }} 到场签到
            {{ r.late ? ' · 迟到 ' + r.late + ' 分钟，已提醒客服' : '' }}</view
          >
          <view class="bc-alert" v-if="r.missing.length">材料待补，暂不能开始</view>
          <view class="bc-alert" v-if="r.help">{{ r.help }}</view>
          <input
            v-model="code"
            class="digits"
            type="number"
            maxlength="6"
            placeholder="输入本单验证码"
            :cursor-spacing="125"
          />
          <view class="bc-note">请下单人确认到场后提供验证码。验证通过才开始计时，并核销适用的次卡。</view>
          <view class="bc-primary start" @tap="start">验证并开始服务</view>
        </view>
        <view class="bc-card">
          <view class="bc-title">异常上报</view>
          <view class="bc-row assist" @tap="help('无法取得验证码')"
            >无法取得验证码<text class="bc-link">请求协助 ›</text></view
          >
          <view class="bc-row" @tap="help('缺少材料')">缺少材料<text class="bc-link">联系平台 ›</text></view>
          <picker :range="['未接听', '关机或无法接通', '已联系上']" @change="logContact"
            ><view class="bc-row">联系不上用户<text class="bc-link">记录联系结果 ›</text></view></picker
          >
          <view v-for="(v, i) in r.contacts" :key="i" class="bc-note">{{ v }}</view>
          <view class="bc-note">从预约与实际到场较晚者起等待，最早 {{ localTime(r.reportAt) }} 上报。</view>
          <view class="bc-line lost" :class="{ 'bc-muted': time < r.reportAt }" @tap="help('联系不上用户')"
            >仍未联系上，提交客服</view
          >
        </view>
      </template>
      <custom-staff-lab class="dev-staff" :no="r.no" @updated="tick" />
    </template>
    <view v-else class="bc-card" @tap="back">安排已变化，返回查看最新进度 ›</view>
  </view>
</template>
<style scoped>
.digits {
  height: 58px;
  font-size: 22px;
  text-align: center;
  background: #f1f7f3;
  border-radius: 12px;
  margin: 14px 0;
}
</style>
