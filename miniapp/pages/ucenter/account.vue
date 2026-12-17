<script setup>
import { ref } from 'vue'
import { active, lab, user, toast, exitPreview, consume, go } from '@/store/local.js'
import { avatar, nickname, chooseAvatar, saveAccount, verifyPhone, mobile, saving, binding } from '@/store/account.js'
import { signOut } from '@/store/session.js'
import { computed } from 'vue'
const epoch = lab.epoch
const valid = computed(() => active.value && epoch === lab.epoch)
const name = ref(nickname.value || '')
const panel = ref(''), message = ref(''), review = ref('')
function reviewed({ detail }) {
  review.value = detail.pass && !detail.timeout ? '' : '请修改昵称后重试'
}
function save() {
  if (!valid.value || saving.value) return
  if (!name.value.trim() || review.value) return toast(review.value || '请填写昵称')
  saveAccount({ nickname: name.value.trim() })
}
async function leave() {
  await signOut()
  uni.reLaunch({ url: '/pages/index/index' })
}
function close() {
  if (
    user.value.orders.some((o) => !['已取消', '已完成'].includes(o.status) || o.refund === '退款处理中') ||
    user.value.passes.some((c) => c.count) ||
    user.value.application ||
    user.value.points ||
    user.value.coupons.length
  ) {
    message.value = '请先处理未完订单、退款、人员资格或剩余权益，再联系平台核实。'
    panel.value = ''
    return
  }
  if (consume('核验失败')) return toast('身份核验失败')
  exitPreview('注销')
}
</script>
<template>
  <view v-if="valid" class="care-page bc">
    <view class="care-header"><custom-page-header inverse back title="个人资料与账号" /></view>
    <view class="bc-card">
      <view class="bc-title">个人资料</view>
      <view class="bc-row">头像
        <custom-account-avatar class="account-photo" :src="avatar" :disabled="saving" @choose="chooseAvatar" />
      </view>
      <view class="bc-row">昵称
        <input class="nickname" v-model="name" type="nickname" maxlength="100" placeholder="选择或填写昵称"
          @input="review = ''" @nicknamereview="reviewed" />
      </view>
      <custom-phone-authorization label="验证账号手机" :disabled="binding" @authorized="verifyPhone"
        @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')">
        <view class="bc-row phone">账号手机<text class="bc-link">{{ binding ? '正在验证…' : mobile ? '尾号 ' + mobile.slice(-4) + ' · 更换' : '去验证' }} ›</text></view>
      </custom-phone-authorization>
      <view class="bc-note">验证账号不会修改档案和本单联系电话。</view>
      <view class="bc-primary save" @tap="save">{{ saving ? '正在保存…' : '保存资料' }}</view>
    </view>
    <view class="bc-card"
      ><view v-if="lab.role === '用户'" class="bc-row" @tap="go('family/index')">家庭档案<text>›</text></view
      ><view class="bc-row logout" @tap="leave">退出登录</view
      ><view class="bc-row bc-bad close-account" @tap="panel = '注销账号'">注销账号</view></view
    >
    <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
    <custom-panel v-if="panel" :title="panel" @close="panel = ''">
      <view class="bc-note"
          >注销将退出两端并清理资料。未完订单、退款及权益须先处理，重新注册不会恢复原账号。</view
        ><view class="bc-primary confirm" @tap="close">本次核验并确认注销</view>
    </custom-panel>
  </view>
</template>
