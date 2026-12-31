<script setup>
import { appName } from '@/store/app-configuration.js'
// #ifdef PEIZHEN_PREVIEW
import { appearanceClass } from '@/store/appearance.js'
import { lab, consume, restoreLogin } from '@/store/local.js'
import { preview } from '@/store/catalog.js'
import { onHide } from '@dcloudio/uni-app'
import { careAppearance, secondAppearance, thirdAppearance } from '@/store/appearance.js'
const register = ref(null)
const thirdLogin = computed(() => preview.value && thirdAppearance.value)
const loginBlocked = computed(() => lab.disabled && thirdLogin.value)
const careLogin = computed(() => preview.value && careAppearance.value && !secondAppearance.value && !thirdLogin.value)
const secondLogin = secondAppearance
const loginClass = computed(() => secondLogin.value ? 'care-page care-second login-second'
  : thirdLogin.value ? 'login-third' : appearanceClass.value)
const permissionTitle = computed(() => demoMode ? '本机体验' : '微信账号登录')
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
const loginBlocked = false
import { firstAppearance, secondAppearance, thirdAppearance } from '@/store/appearance.js'
const careLogin = firstAppearance
const secondLogin = false
const loginClass = ''
// #endif
import { computed, ref, watch } from 'vue'
import { onLoad, onUnload } from '@dcloudio/uni-app'
import { demoMode, readProfile, retryEntryReports, signedIn, signIn } from '@/store/session.js'
import { loginFailureState } from '@/utils/login-context.js'

import { openEnterpriseChat } from '@/utils/consultation.js'

const themeClass = computed(() => secondAppearance.value ? 'care-page care-second theme-B'
  : thirdAppearance.value ? 'care-page care-third theme-C' : 'care-page theme-A')

function leaveLogin() {
  if (getCurrentPages().length > 1) uni.navigateBack()
  else uni.switchTab({ url: '/pages/ucenter/index' })
}

const continueConsultation = ref(false)
const feedback = ref('')
const busy = ref(false)
const profileRetry = ref(false)
// #ifdef PEIZHEN_PREVIEW
const contractAvailable = typeof wx !== 'undefined' && typeof wx.openPrivacyContract === 'function'
function openPrivacy() {
  wx.openPrivacyContract({ fail: () => uni.showToast({ title: '暂时无法打开隐私保护指引', icon: 'none' }) })
}
// #endif
let target = {}
let leaving = false
onLoad(options => {
  target = options
})
onUnload(() => { leaving = true })
watch(signedIn, active => {
  if (!active) profileRetry.value = false
})

const retryingProfile = computed(() => profileRetry.value && signedIn.value)
const buttonText = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (loginBlocked.value) return '暂不能登录'
  if (currentRegistration(register.value)) return busy.value ? '注册中…' : '确认重新注册'
  if (lab.closed && (secondLogin.value || thirdLogin.value)) return '重新注册'
  // #endif
  if (retryingProfile.value) return busy.value ? '读取中…' : '重新读取'
  if (busy.value) return '登录中…'
  // #ifdef PEIZHEN_PREVIEW
  if (demoMode) return '体验登录'
  // #endif
  return '微信登录'
})

async function login() {
  if (busy.value || leaving) return
  // #ifdef PEIZHEN_PREVIEW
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
      const authorized = await requestPrivacy()
      if (leaving) return
      // #ifdef PEIZHEN_PREVIEW
      if (lab.disabled || (attempt ? !currentRegistration(attempt) : lab.closed)) return
      // #endif
      if (!authorized) {
        // #ifdef PEIZHEN_PREVIEW
        cancelRegistration()
        // #endif
        leaveLogin()
        return
      }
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

// 只在用户主动登录时请求，由微信判断是否需要展示原生指引。
function requestPrivacy() {
  if (typeof wx === 'undefined' || typeof wx.requirePrivacyAuthorize !== 'function') {
    throw new Error('当前微信不支持隐私授权，请更新微信后重试')
  }
  return new Promise((resolve, reject) => {
    wx.requirePrivacyAuthorize({
      success: () => resolve(true),
      fail: error => {
        if (/privacy permission is not authorized|deny|denied|disagree|refuse|cancel/i.test(error?.errMsg || '')) {
          resolve(false)
        } else {
          reject(new Error('暂时无法完成微信隐私授权，请重试'))
        }
      },
    })
  })
}
</script>

<template>
  <view class="login-page" :class="[loginClass, themeClass, { 'care-login': careLogin }]">
    <custom-page-header title="授权登录" back />
    <view class="login-content">
      <view class="brand-lockup">
        <view class="brand-mark">
          <image class="brand-glyph" src="/static/ucenter/companion-mark.svg" mode="aspectFit" aria-hidden="true" />
        </view>
        <text class="brand-name">{{ appName || '小艾陪诊' }}</text>
      </view>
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
        <view v-else-if="thirdLogin" class="registration">
          <text v-if="lab.disabled">账号已停用，请联系平台核实</text>
          <text v-else-if="lab.closed && !register">原账号已注销，继续使用需重新注册</text>
        </view>
        <template v-else>
          <text class="permission-title">{{ permissionTitle }}</text>
          <text class="permission-note">登录后可查看本人资料和管理手机号。</text>
        </template>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <text class="permission-note">登录后可查看本人资料和管理手机号。</text>
        <!-- #endif -->
        <button class="login-button" :disabled="busy || loginBlocked" :loading="busy" @tap="login">{{ buttonText }}</button>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="preview && lab.disabled" class="bc-note" @tap="restoreLogin()">开发预览 · 恢复账号</view>
        <!-- #endif -->
        <text v-if="feedback && !secondLogin" class="permission-result" role="status">{{ feedback }}</text>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="thirdLogin" class="privacy-note">
        <view v-if="demoMode">仅供本机体验，不会登录真实微信账号</view>
        <text v-if="contractAvailable" class="privacy-link" aria-role="link" @tap="openPrivacy">《用户隐私保护指引》</text>
      </view>
      <view v-if="secondLogin && demoMode" class="local-note">仅供本机预览，不会登录真实微信账号</view>
      <!-- #endif -->
    </view>
  </view>
</template>

<style scoped>
.login-page { box-sizing: border-box; display: flex; flex-direction: column; min-height: 100vh; }
.login-content { box-sizing: border-box; flex: 1; display: flex; flex-direction: column; padding: 32px calc(var(--care-gutter) + 12px) calc(20px + env(safe-area-inset-bottom)); text-align: center; }

/* 上下 auto 外边距让标识与操作成组居中，空间不足时自动收为 0。 */
.brand-lockup { display: flex; flex-direction: column; align-items: center; margin-top: auto; }
.brand-mark { width: 80px; height: 80px; overflow: hidden; border-radius: 25%; background: var(--care-brand); }
.brand-glyph { display: block; width: 100%; height: 100%; }
.brand-name { max-width: 100%; overflow-wrap: anywhere; margin-top: 14px; padding-left: 2px; color: var(--care-text); font-size: 26px; font-weight: 700; line-height: 1.3; letter-spacing: 2px; }
.permission { margin-top: 24px; margin-bottom: auto; padding-bottom: 8vh; }
.permission-note { display: block; color: var(--care-muted); font-size: 14px; line-height: 1.6; }

.login-button { box-sizing: border-box; display: flex; align-items: center; justify-content: center; width: 100%; padding: 8px 16px; line-height: 1.4; border-radius: var(--care-button-radius, 999px); min-height: 50px; margin: 32px 0 0; background: var(--care-brand); color: #fff; font-size: 19px; font-weight: 700; }
.login-button.button-hover { opacity: .82; }
.login-page .login-button[disabled] { background: #e7eae9; color: #4d5753; }
.login-button::after { border: 0; }
.permission-result { display: block; margin-top: 16px; padding: 10px 12px; border-radius: 10px; background: #fff4e6; color: #85400d; font-size: 14px; line-height: 1.6; text-align: left; overflow-wrap: anywhere; }

.theme-A { background: linear-gradient(180deg, #e4f1e8, var(--care-background) 70%); }
.theme-A .brand-name { color: var(--care-brand); }
.theme-A .brand-lockup::after { content: ''; width: 32px; height: 3px; margin-top: 12px; border-radius: 2px; background: var(--care-gold); }
.theme-B { background: linear-gradient(180deg, #fff0dc, #fffaf2 70%); }
.theme-B .login-button { background: var(--care-action); }
.theme-C { background: #fff; }
.theme-C .brand-name { color: var(--care-brand); }
.theme-C .login-button { background: var(--care-hero); }
/* #ifdef PEIZHEN_PREVIEW */
.permission-title { display: block; margin-bottom: 8px; color: var(--care-text); font-size: 18px; font-weight: 600; }
.registration text { display: block; color: var(--care-muted); font-size: 14px; line-height: 1.6; }
.permission .bc-note { display: flex; align-items: center; justify-content: center; min-height: 44px; margin: 8px 0 0; color: var(--care-link); font-size: 13px; }
.local-note, .privacy-note { color: var(--care-muted); font-size: 12px; line-height: 1.6; }
.privacy-note .privacy-link { color: var(--care-link); display: inline-flex; align-items: center; justify-content: center; min-height: 44px; padding: 0; overflow-wrap: anywhere; }
/* #endif */
</style>
