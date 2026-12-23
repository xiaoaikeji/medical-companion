<script setup>
import { computed, ref } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import {
  lab,
  active,
  allowed,
  go,
  user,
  records,
  exitPreview,
  refreshBenefits,
  synchronizeOrders,
  changeRole,
  toast,
  consume,
} from '@/store/local.js'
import { demoMode } from '@/store/session.js'
import { clearance, closeAccount } from '@/utils/closure.js'
import { claim } from '@/utils/benefits.js'
const epoch = lab.epoch
const a = computed(() => epoch === lab.epoch && active.value && user.value)
const result = computed(() => a.value && clearance(a.value, records()))
const verified = ref(false),
  waiver = ref(''),
  panel = ref(false),
  message = ref(''),
  busy = ref(false)
const events = ['测试身份核验通过', '测试身份核验失败', '模拟归属异常', '客服已核实归属', '领取本活动新人礼']
function refresh() {
  if (!a.value) return
  synchronizeOrders()
  refreshBenefits()
  verified.value = false
  waiver.value = ''
  message.value = ''
}
onShow(refresh)
function handle(i) {
  if (!demoMode || !a.value) return
  refresh()
  if (i === 0 || i === 1) {
    if (result.value.locks.length) return toast('请先处理未办事项')
    verified.value = i === 0 && !consume('核验失败')
    message.value = verified.value ? '仅本地测试身份核验完成，请本人确认。' : '身份核验未通过，原账号仍保留。'
  } else if (i === 2 || i === 3) {
    a.value.identityRisk = i === 2
    message.value = i === 2 ? '已提交客服核实' : '已复查全部未结事项，请重新核验。'
  } else if (i === 4) {
    message.value = claim(a.value, 'service', '新人') || '已领取本活动新人礼'
  }
}
function visit(item) {
  if (!a.value || !item.page) return
  const isStaff = item.page === 'staff/detail' || item.page === 'orders/review'
  if (item.page !== 'staff/income' && isStaff !== (lab.role === '服务人员')) {
    if (isStaff && !allowed.value) return toast('接单身份不可用，请联系客服处理原服务单')
    return changeRole(isStaff)
  }
  go(item.page, item.args)
}
async function confirm() {
  if (!a.value || !demoMode || busy.value || !panel.value) return
  busy.value = true
  panel.value = false
  const actor = a.value,
    path = actor.avatar
  synchronizeOrders()
  refreshBenefits()
  const error = closeAccount(actor, user.value, records(), {
    verified: verified.value,
    id: actor.id,
    waiver: waiver.value,
    confirm: true,
  })
  if (error) {
    message.value = error
    busy.value = false
    return
  }
  if (path) uni.getFileSystemManager().removeSavedFile({ filePath: path, fail() {} })
  await exitPreview('注销')
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view v-if="a" class="care-page bc care-equity">
    <view class="care-header"><custom-page-header inverse back title="注销账号" /></view>
    <view class="bc-hero">
      <view class="bc-head">{{
        result.locks.length ? '还有 ' + result.locks.length + ' 项待处理' : '两端业务检查完成'
      }}</view>
      <view class="bc-sub"
        >注销后用户和服务人员身份一同失效。家庭档案和授权将清理，重新注册不会恢复。</view
      ></view
    >
    <view class="bc-card">
      <view class="bc-title">订单、权益与资金</view>
      <view v-for="(x, i) in result.locks" :key="i" class="bc-row lock" @tap="visit(x)">
        <view class="bc-grow"
          >{{ x.title }}<view class="bc-note">{{ x.note }}</view></view
        >
        <text class="bc-link">{{ x.page ? '去处理 ›' : '人工核实' }}</text></view
      >
      <view v-if="!result.locks.length" class="bc-note">未发现未完订单、待退权益或未结资金。</view>
      <view class="bc-row refresh" @tap="refresh">重新检查<text class="bc-link">刷新 ›</text></view></view
    >
    <view class="bc-card" v-if="result.waiver">
      <view class="bc-title">剩余免费权益</view>
      <view class="bc-note">{{ result.waiver }}。放弃后将无法找回。</view>
      <view class="bc-row waive" @tap="waiver = waiver ? '' : result.waiver"
        >本人确认放弃以上权益<text class="bc-link">{{
          waiver === result.waiver ? '✓ 已确认' : '未确认'
        }}</text></view
      >
    </view>
    <view class="bc-card">
      <view class="bc-title">本人核验</view>
      <view class="bc-note"
        >仅退出登录可保留账号。注销后必要交易凭据按要求限制访问并保留。{{
          demoMode ? '本地预览不注销真实微信账号。' : '请联系平台核实身份。'
        }}</view
      >
      <view v-if="message" class="bc-alert">{{ message }}</view>
      <picker v-if="demoMode" class="simulate" :range="events" @change="handle(+$event.detail.value)"
        ><view class="dev">开发预览 · 核验与客服结果 ›</view></picker
      >
      <custom-consultation><view class="bc-line">联系客服处理未结事项</view></custom-consultation>
    </view>
    <view class="bc-bar"
      ><view
        class="bc-primary bc-grow next"
        :class="{ 'bc-muted': !!result.locks.length }"
        @tap="
          result.locks.length
            ? toast('请先处理未办事项')
            : !verified
              ? toast('请先核验本人身份')
              : result.waiver !== waiver
                ? toast('请确认剩余权益')
                : (panel = true)
        "
        >{{ result.locks.length ? '处理后再注销' : '下一步' }}</view
      ></view
    >
    <custom-panel v-if="panel" title="确认注销测试账号" @close="panel = false">
      <view class="bc-alert"
        >本人已了解两端将立即退出，资料与授权不可恢复。{{ waiver ? '确认放弃 ' + waiver + '。' : '' }}</view
      >
      <view class="bc-primary confirm" @tap="confirm">本人确认注销</view
      ><view class="bc-line keep" @tap="panel = false">保留账号</view>
    </custom-panel></view
  >
</template>
<style scoped>
.keep {
  margin-top: 12px;
}
</style>
