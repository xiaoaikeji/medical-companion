<script setup>
import { appearanceClass } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { lab, consume, restoreLogin } from '@/store/local.js'
import { preview } from '@/store/catalog.js'
import { onHide } from '@dcloudio/uni-app'
import { careAppearance, secondAppearance } from '@/store/appearance.js'
const register = ref(null)
const careLogin = computed(() => preview.value && careAppearance.value && !secondAppearance.value)
const secondLogin = secondAppearance
const loginClass = computed(() => secondLogin.value ? 'care-page care-second login-second' : appearanceClass.value)
function cancelRegistration() {
  if (register.value) feedback.value = ''
  register.value = null
}
onHide(cancelRegistration)
function currentRegistration(attempt) {
  return attempt && attempt === register.value && !leaving && !lab.disabled && lab.closed &&
    preview.value && attempt.epoch === lab.epoch && attempt.successor === lab.successor
}
// #endif
// #ifndef PEIZHEN_PREVIEW
const careLogin = false
const secondLogin = false
const loginClass = appearanceClass
// #endif
import { computed, ref, watch } from 'vue'
import { onLoad, onUnload } from '@dcloudio/uni-app'
import { demoMode, readProfile, retryEntryReports, signedIn, signIn } from '@/store/session.js'
import { loginFailureState } from '@/utils/login-context.js'

import { openEnterpriseChat } from '@/utils/consultation.js'

function leaveLogin() {
  if (getCurrentPages().length > 1) uni.navigateBack()
  else uni.switchTab({ url: '/pages/ucenter/index' })
}

const continueConsultation = ref(false)
const feedback = ref('')
const busy = ref(false)
const profileRetry = ref(false)
const privacyVisible = ref(false)
const privacyName = ref('《用户隐私保护指引》')
const privacySupported = computed(() => typeof wx !== 'undefined' &&
  typeof wx.getPrivacySetting === 'function' && typeof wx.openPrivacyContract === 'function')
let target = {}
let leaving = false
onLoad(options => {
  target = options
})
watch(privacySupported, supported => {
  if (supported) {
    wx.getPrivacySetting({ success: settings => {
      if (!leaving && privacySupported.value) showPrivacy(settings)
    } })
  } else {
    privacyVisible.value = false
  }
}, { immediate: true })
onUnload(() => { leaving = true })
watch(signedIn, active => {
  if (!active) profileRetry.value = false
})

const retryingProfile = computed(() => profileRetry.value && signedIn.value)
const buttonText = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (currentRegistration(register.value)) return busy.value ? '注册中…' : '确认重新注册'
  if (secondLogin.value && lab.closed) return '重新注册'
  // #endif
  if (retryingProfile.value) return busy.value ? '读取中…' : '重新读取'
  return busy.value ? '登录中…' : demoMode ? '体验登录' : '微信登录'
})

async function login() {
  if (busy.value || leaving) return
  // #ifdef PEIZHEN_PREVIEW
  if (privacyVisible.value) return
  if (lab.disabled) { cancelRegistration(); feedback.value = '账号已停用，暂不能登录'; return }
  if (lab.closed && !preview.value) { feedback.value = '暂时无法核实应用状态，请稍后重试'; return }
  if (lab.closed && !currentRegistration(register.value)) {
    register.value = { epoch: lab.epoch, successor: lab.successor }
    feedback.value = '原账号已注销。再次点击确认注册新账号，不恢复原资料。'
    return
  }
  const attempt = lab.closed ? register.value : null
  if (preview.value && consume('登录失败')) {
    cancelRegistration()
    feedback.value = '登录失败，请重试'
    return
  }
  // #endif
  busy.value = true
  feedback.value = ''
  const retryOnly = retryingProfile.value
  try {
    if (retryOnly) {
      await readProfile()
      retryEntryReports()
    } else {
      if (privacySupported.value) {
        const settings = await new Promise((resolve, reject) => wx.getPrivacySetting({ success: resolve, fail: reject }))
        if (leaving || showPrivacy(settings)) return
      }
      // #ifdef PEIZHEN_PREVIEW
      if (lab.disabled || (attempt ? !currentRegistration(attempt) : lab.closed)) return
      // #endif
      await signIn()
      // #ifdef PEIZHEN_PREVIEW
      // 重注完成前保持原身份关闭，防止被中断的核验或旧页面提前启用新账号。
      if (attempt) {
        if (!currentRegistration(attempt) || !signedIn.value) return
        lab.closed = false
        cancelRegistration()
      }
      // #endif
    }
    profileRetry.value = false
    if (leaving) return
    if (target.target === 'consultation') {
      continueConsultation.value = true
      openEnterpriseChat()
    } else leaveLogin()
  } catch (error) {
    // #ifdef PEIZHEN_PREVIEW
    if (attempt && !currentRegistration(attempt)) return
    cancelRegistration()
    // #endif
    const next = loginFailureState(error, signedIn.value)
    profileRetry.value = next.profileRetry
    feedback.value = next.feedback
  } finally {
    busy.value = false
  }
}

function showPrivacy({ needAuthorization, privacyContractName }) {
  privacyName.value = privacyContractName || '《用户隐私保护指引》'
  privacyVisible.value = needAuthorization === true
  return privacyVisible.value
}

function openPrivacy() {
  wx.openPrivacyContract({ fail: () => uni.showToast({ title: '暂时无法打开隐私保护指引', icon: 'none' }) })
}

function rejectPrivacy() {
  // #ifdef PEIZHEN_PREVIEW
  cancelRegistration()
  // #endif
  privacyVisible.value = false
  leaveLogin()
}
</script>

<template>
  <view class="login-page" :class="[loginClass, { 'care-login': careLogin }]">
    <view :class="{ 'care-header': careLogin || secondLogin }"><custom-page-header title="授权登录" :inverse="careLogin" back /></view>
    <view class="login-content">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="secondLogin" class="identity">
        <image class="brand" src="/static/care/watermark.png" mode="aspectFit" aria-label="小艾陪诊" />
        <view class="brand-name">小艾陪诊</view>
      </view>
      <view v-else-if="careLogin" class="care-logo"><image class="app-logo" src="/static/care/watermark.png" mode="aspectFit" aria-label="小艾陪诊" /></view>
      <template v-else>
      <!-- #endif -->
      <image class="app-logo" src="/static/ucenter/app-logo.png" mode="aspectFit" aria-label="应用标志" />
      <!-- #ifdef PEIZHEN_PREVIEW -->
      </template>
      <!-- #endif -->
      <view v-if="continueConsultation && signedIn" class="permission">
        <custom-consultation label="进入客服"><view class="login-button">进入客服</view></custom-consultation>
      </view>
      <view v-else class="permission">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <template v-if="secondLogin">
          <text class="permission-title">{{ lab.disabled ? '账号已停用' : lab.closed ? (register ? '确认注册新账号' : '原账号已注销') : demoMode ? '本机体验' : '微信账号登录' }}</text>
          <text class="permission-note">{{ lab.disabled ? '请联系平台核实账号状态。' : lab.closed
            ? (register ? '原来的资料、订单与授权不会转入新账号。' : '如需继续使用小艾陪诊，请重新注册。') : '登录后可查看订单、家庭档案和账号资料。' }}</text>
          <text v-if="feedback && !register" class="permission-result" role="status">{{ feedback }}</text>
        </template>
        <template v-else>
        <!-- #endif -->
        <text class="permission-title">{{ demoMode ? '本机体验' : '微信账号登录' }}</text>
        <text class="permission-note">登录后可查看本人资料和管理手机号。</text>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        </template>
        <!-- #endif -->
        <button class="login-button" :disabled="busy" @tap="login">{{ buttonText }}</button>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="preview && lab.disabled" class="bc-note" @tap="restoreLogin()">开发预览 · 恢复账号</view>
        <!-- #endif -->
        <text v-if="feedback && !secondLogin" class="permission-result" role="status">{{ feedback }}</text>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="secondLogin && demoMode" class="local-note">仅供本机预览，不会登录真实微信账号</view>
      <!-- #endif -->
    </view>
    <view v-if="privacyVisible" class="privacy-mask" @touchmove.stop.prevent>
      <view class="privacy-dialog" aria-role="dialog" aria-label="用户隐私保护提示">
        <text class="privacy-title">用户隐私保护提示</text>
        <view class="privacy-copy">
          使用相关服务前，请阅读
          <text class="privacy-link" aria-role="link" @tap="openPrivacy">{{ privacyName }}</text>。
          您可以同意后继续，也可以返回。
        </view>
        <button class="privacy-agree" open-type="agreePrivacyAuthorization"
          @agreeprivacyauthorization="privacyVisible = false">同意并继续</button>
        <button class="privacy-reject" @tap="rejectPrivacy">不同意</button>
      </view>
    </view>
  </view>
</template>

<style scoped>
.login-content { padding: 88rpx 60rpx 0; text-align: center; }
.app-logo { display: block; width: 348rpx; height: 348rpx; margin: 0 auto; }
.permission { margin-top: 40rpx; padding-top: 76rpx; border-top: 1rpx solid #e6e6e6; }
.permission-title, .permission-note { display: block; }
.permission-title { color: #333; font-size: 29rpx; line-height: 44rpx; }
.permission-note { margin-top: 19rpx; color: #999; font-size: 24rpx; line-height: 36rpx; }
.login-button { width: 100%; height: 70rpx; margin-top: 84rpx; border-radius: 35rpx; background: #5ba6e7; color: #fff; font-size: 27rpx; line-height: 70rpx; }
.login-button::after { border: 0; }
.permission-result { display: block; margin-top: 24rpx; color: #536777; font-size: 26rpx; line-height: 38rpx; }
.appearance-themed .login-button { min-height: 72rpx; background: var(--appearance-action); line-height: 72rpx; }
.appearance-themed .permission-note { color: #6d6d6d; }
.privacy-mask {
  position: fixed;
  z-index: 8;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  background: rgba(18, 21, 25, .43);
}
.privacy-dialog {
  box-sizing: border-box;
  width: 560rpx;
  max-width: 86vw;
  padding: 49rpx 52rpx 36rpx;
  border-radius: var(--appearance-radius);
  background: linear-gradient(180deg, #e8effc, #f9fafc);
}
.privacy-title { display: block; text-align: center; color: #252b34; font-size: 32rpx; font-weight: 600; }
.privacy-copy { margin: 36rpx 0; color: #444e5f; font-size: 27rpx; line-height: 1.75; overflow-wrap: anywhere; }
.privacy-link { color: var(--appearance-accent); font-weight: 600; }
.privacy-agree, .privacy-reject { margin: 0; font-size: 27rpx; line-height: 72rpx; }
.privacy-agree { border-radius: 18rpx; color: #fff; background: var(--appearance-action); }
.privacy-reject { margin-top: 18rpx; color: #2e3541; background: transparent; }
.privacy-agree::after, .privacy-reject::after { border: 0; }
/* #ifdef PEIZHEN_PREVIEW */
.care-login { background: linear-gradient(180deg,#edf7f0,#fbfdfb 65%); min-height:100vh; }
.care-logo { display:flex; align-items:center; justify-content:center; width:348rpx; height:348rpx; margin:auto; }
.care-logo .app-logo { width:260rpx; height:260rpx; }
.care-login .permission { position:relative; border-top-color:#d7e5dc; }
.care-login .permission::before { content:''; position:absolute; width:38px; height:3px; background:var(--care-gold); border-radius:2px; top:-2px; left:calc(50% - 19px); }
.care-login .permission .permission-title { font-size:18px; font-weight:600; color:var(--care-brand); }
.care-login .permission .permission-note { color:var(--care-muted); font-size:13px; }
.care-login .permission .login-button { min-height:44px; line-height:44px; border-radius:24px; background:linear-gradient(115deg,#308869,#185840); color:white; font-size:15px; font-weight:600; box-shadow:0 5px 13px rgba(26,90,71,.13); }
.login-second .login-content { padding:0 32rpx calc(44rpx + env(safe-area-inset-bottom)); background:linear-gradient(180deg,#fff0dc, var(--care-background) 540rpx); }
.identity { padding:68rpx 0 56rpx; }
.brand { display:block; width:188rpx; height:188rpx; margin:auto; }
.brand-name { color:var(--care-text); font-size:40rpx; font-weight:650; letter-spacing:2rpx; }
.login-second .permission { border:0; margin:0; border-radius:18rpx; padding:44rpx 36rpx; background:#fff; text-align:left; }
.login-second .permission-title { font-size:17px; color:var(--care-text); font-weight:600; }
.login-second .permission-note,.local-note { margin-top:8px; color:var(--care-muted); font-size:13px; line-height:1.6; }
.local-note { margin-top:18px; font-size:12px; }
.login-second .permission-result { margin-top:12px; color:var(--care-link); }
.login-second .login-button,.login-second .privacy-agree { margin-top:48rpx; height:auto; padding:0; min-height:44px; line-height:44px; text-align:center; font-size:15px; font-weight:600; border-radius:9rpx; background:var(--care-action); }
.login-second .login-button[disabled] { opacity:.65; color:white; }
.login-second .privacy-dialog { align-self:flex-end; width:100%; max-width:none; padding:40rpx 40rpx calc(24rpx + env(safe-area-inset-bottom)); border-radius:24rpx 24rpx 0 0; background:#fff; max-height:82vh; overflow-y:auto; }
.login-second .privacy-copy { color:var(--care-text); margin:28rpx 0; }
.login-second .privacy-link { color:var(--care-link); }
.login-second .privacy-reject { line-height:44px; color:var(--care-muted); margin-top:8px; }
/* #endif */
</style>
