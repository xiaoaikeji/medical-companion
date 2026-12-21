<script setup>
import { computed, ref, watch } from 'vue'
import { onHide, onShow, onTabItemTap } from '@dcloudio/uni-app'
import { handleTabShow, requestTabLogin } from '@/utils/guest-tab.js'
import { bindPhone, demoMode, profile, readProfile, signedIn, signOut, updateProfile } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { locationPoint } from '@/utils/location.js'
import { organizationProfile, pageLinks } from '@/store/app-configuration.js'
import { appearanceClass, customTabBar, homeTabHidden, thirdAppearance } from '@/store/appearance.js'

// #ifdef PEIZHEN_PREVIEW
import { avatar as previewAvatar, nickname as previewNickname, saveAccount } from '@/store/account.js'
import CareMine from './components/care_mine.vue'
import { preview, startPreview } from '@/store/catalog.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { applyPresentation } from '@/store/appearance.js'
const rolePanel = ref(false)
watch([configurationStatus, preview], startPreview, { immediate: true })
// #endif

const myPage = '/pages/ucenter/index'
const choosingNickname = ref(false)
const nicknameDraft = ref('')
const pendingNickname = ref('')
let profileSave = Promise.resolve()
const saving = ref(false)
const canEdit = computed(() => signedIn.value)
const displayName = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (demoMode) return previewNickname.value || '微信用户'
  // #endif
  return (canEdit.value && (profile.value?.display_name || profile.value?.nickname)) || '微信用户'
})
const avatar = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (demoMode) return previewAvatar.value || ''
  // #endif
  return canEdit.value && profile.value?.avatar_url || ''
})
onShow(() => {
  handleTabShow(myPage)
  checkAppAccess()
  if (canEdit.value) {
    readProfile().catch(() => {}) // An offline refresh keeps the last confirmed profile.
  }
})
onTabItemTap(() => requestTabLogin(myPage))
onHide(closeNickname)
watch(() => profile.value?.user_no, closeNickname)


const serviceLinks = computed(() => pageLinks.value.profile_menu.filter(link =>
  link.link_type !== 'location' || locationPoint(organizationProfile.value)))
const phoneLabel = computed(() => profile.value?.mobile ? '尾号 ' + profile.value.mobile.slice(-4) + ' · 更换' : '绑定手机号')
const binding = ref(false)
async function authorizePhone(detail) {
  if (binding.value) return
  binding.value = true
  try {
    await bindPhone(detail)
    uni.showToast({ title: '手机号已验证', icon: 'none' })
  } catch (error) {
    uni.showToast({ title: error.message || '绑定失败，请重试', icon: 'none' })
  } finally {
    binding.value = false
  }
}
function phoneError() {
  uni.showToast({ title: '未取得授权，请重试', icon: 'none' })
}

function saveProfile(change) {
  const owner = profile.value?.user_no
  if (!canEdit.value || !owner) return
  // Closing the nickname keyboard can coincide with choosing a photo.
  profileSave = profileSave.then(async () => {
    if (!canEdit.value || profile.value?.user_no !== owner) return
    saving.value = true
    try {
      // #ifdef PEIZHEN_PREVIEW
      if (demoMode) return await saveAccount(change)
      // #endif
      await updateProfile(change)
    } catch (error) {
      if (canEdit.value && profile.value?.user_no === owner) {
        uni.showToast({ title: error.message, icon: 'none' })
      }
    } finally {
      saving.value = false
    }
  })
}

function chooseAvatar(avatarPath) {
  if (avatarPath) saveProfile({ avatarPath })
}

function chooseNickname() {
  if (choosingNickname.value || pendingNickname.value) return
  nicknameDraft.value = ''
  choosingNickname.value = true
}

function closeNickname() {
  choosingNickname.value = false
  pendingNickname.value = ''
}

function finishNickname(event) {
  if (!choosingNickname.value) return
  choosingNickname.value = false
  const nickname = (event.detail?.value ?? nicknameDraft.value).trim()
  if (!nickname || nickname === profile.value?.nickname) return
  if (uni.canIUse?.('input.bindnicknamereview')) pendingNickname.value = nickname
  else saveProfile({ nickname })
}

function nicknameReviewed({ detail }) {
  const nickname = pendingNickname.value
  pendingNickname.value = ''
  if (!nickname) return
  if (detail?.pass && !detail.timeout) saveProfile({ nickname })
  else {
    uni.showToast({ title: detail?.timeout ? '昵称检查超时，请重试' : '请重新选择昵称', icon: 'none' })
  }
}

async function finishLogout() {
  try {
    await signOut()
  } catch (error) {
    if (error.code === 'logout_storage_failed') {
      uni.showModal({
        title: '退出尚未完成', content: error.message, confirmText: '重试',
        success: ({ confirm }) => { if (confirm) finishLogout() },
      })
      return
    }
    uni.showToast({ title: '本机已退出，服务器注销待重试', icon: 'none' })
  }
  uni.switchTab({ url: '/pages/index/index' })
}

function confirmLogout() {
  uni.showModal({
    title: '温馨提示',
    content: '确定退出',
    cancelText: '知道了',
    cancelColor: '#bbbbbb',
    confirmText: '确定',
    confirmColor: '#63a9d9',
    success: ({ confirm }) => {
      if (confirm) finishLogout()
    },
  })
}
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="preview && rolePanel ? 'overflow:hidden' : ''" />
  <care-mine v-if="preview" @panel="rolePanel = $event" :links="serviceLinks" :phone-label="phoneLabel" @phone="authorizePhone" @failed="phoneError"
    @login="requestTabLogin(myPage)" @logout="confirmLogout" />
  <template v-else>
  <!-- #endif -->
  <view class="profile-page" :class="appearanceClass">
    <custom-page-header :back="homeTabHidden" />
    <view class="user-heading">
      <custom-account-avatar :src="avatar" :guest="!canEdit" size="120rpx" :disabled="saving || !profile"
        @choose="chooseAvatar" @login="requestTabLogin(myPage)" />
      <button v-if="canEdit" class="profile-name" hover-class="none" aria-label="选择微信昵称"
        :disabled="saving || !!pendingNickname || !profile" @tap="chooseNickname">{{ (choosingNickname && nicknameDraft) || displayName }}</button>
      <text v-else-if="demoMode && signedIn" class="profile-name">{{ displayName }}</text>
      <button v-else class="profile-name" hover-class="none" aria-label="微信登录" @tap="requestTabLogin(myPage)">{{ displayName }}</button>
    </view>
    <!-- WeChat presents nickname suggestions when this native input receives focus after a tap. -->
    <input v-if="canEdit && (choosingNickname || pendingNickname)" v-model="nicknameDraft" class="nickname-keyboard" type="nickname"
      aria-label="选择或填写昵称" confirm-type="done" :maxlength="100" :focus="choosingNickname" :adjust-position="false"
      @blur="finishNickname" @nicknamereview="nicknameReviewed" />
    <view v-if="serviceLinks.length || signedIn" class="services-panel">
      <view v-if="!thirdAppearance" class="services-title">账号与服务</view>
      <view class="service-list">
        <custom-page-link v-for="service in serviceLinks" :key="service.id" :link="service">
          <view class="service">
            <image v-if="service.image_url" class="service-icon" :src="service.image_url" mode="aspectFit" />
            <view v-else class="service-icon" aria-hidden="true" />
            <text>{{ service.name }}</text>
          </view>
        </custom-page-link>
        <custom-phone-authorization v-if="signedIn" :label="phoneLabel" :disabled="binding" @authorized="authorizePhone" @failed="phoneError" @denied="phoneError">
          <view class="service"><view class="service-icon phone-icon" aria-hidden="true" /><text>{{ binding ? '正在验证…' : phoneLabel }}</text></view>
        </custom-phone-authorization>
        <view v-if="signedIn" class="service logout" aria-role="button" @tap="confirmLogout">
          <view class="service-icon logout-icon"><view class="door" /><view class="arrow" /></view>
          <text>退出登录</text>
        </view>
      </view>
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <button v-if="demoMode" @tap="applyPresentation(null)">返回外观 A</button>
    <!-- #endif -->
    <custom-appearance-tab-bar v-if="customTabBar" :current="myPage" />
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  </template>
  <!-- #endif -->
</template>

<style scoped>
.profile-page { min-height: 100vh; background: linear-gradient(180deg,#97bee0 0%,#f4f4f6 78%); color: #111; }
.user-heading { display: flex; align-items: center; gap: 20rpx; margin: 38rpx 60rpx 0; color: #fff; font-size: 46rpx; }
.user-avatar, .profile-avatar-button { display: block; width: 120rpx; height: 120rpx; flex-shrink: 0; border-radius: 50%; }
.user-avatar.profile-monogram { display: flex; align-items: center; justify-content: center; background: #e9f3fb; color: #316790; font-size: 52rpx; font-weight: 600; line-height: 1; }
.user-heading button { margin: 0; padding: 0; background: transparent; color: inherit; line-height: inherit; }
.user-heading button::after { border: 0; }
.profile-name { min-width: 0; max-width: 100%; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; font-size: inherit; text-align: left; }
.nickname-keyboard { position: fixed; top: 0; left: 0; width: 1px; height: 1px; min-height: 0; opacity: 0; pointer-events: none; }
.services-panel { margin: 78rpx 32rpx 0; min-height: 326rpx; border-radius: 18rpx; background: #fff; padding: 30rpx 0 32rpx; box-sizing: border-box; }
.services-title { display: flex; align-items: center; gap: 12rpx; font-size: 32rpx; line-height: 48rpx; }
.services-title::before { content: ''; width: 8rpx; height: 30rpx; border-radius: 6rpx; background: #709af1; }
.service-list { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); row-gap: 32rpx; margin: 54rpx 28rpx 0; width: 85%; }
.service { display: flex; flex-direction: column; align-items: center; gap: 30rpx; font-size: 25rpx; line-height: 36rpx; text-align: center; overflow-wrap: anywhere; }
.service-icon { flex-shrink: 0; width: 68rpx; height: 66rpx; }
.phone-icon { display: flex; align-items: center; justify-content: center; }
.phone-icon::before { content: ''; width: 28rpx; height: 44rpx; border: 4rpx solid #686868; border-radius: 7rpx; background: linear-gradient(#686868, #686868) center 36rpx / 12rpx 4rpx no-repeat; }
.logout-icon { position: relative; color: #686868; }
.door { position: absolute; left: 10rpx; top: 13rpx; width: 23rpx; height: 36rpx; border: 4rpx solid; border-right: 0; border-radius: 5rpx 0 0 5rpx; }
.arrow { position: absolute; left: 20rpx; top: 27rpx; width: 26rpx; height: 14rpx; border-radius: 2rpx; background: currentColor; }
.arrow::after { content: ''; position: absolute; top: -9rpx; right: -14rpx; border-block: 16rpx solid transparent; border-left: 18rpx solid currentColor; }
.appearance-themed.profile-page {
  display: flex;
  flex-direction: column;
  background: linear-gradient(180deg, #97bee0, var(--appearance-surface) 72%);
}
.appearance-themed .services-panel { margin-bottom: auto; border-radius: var(--appearance-radius); }
.appearance-themed .service-list { width: auto; margin-right: 58rpx; }
.appearance-themed .service { gap: 24rpx; padding: 4rpx; }
.appearance-themed .services-title::before { background: var(--appearance-action); }
.appearance-c.profile-page { background: linear-gradient(180deg, #cec4a4, var(--appearance-surface) 42%); }
.appearance-c .user-heading { color: #403823; }
.appearance-c .services-panel {
  min-height: auto;
  margin-top: 24rpx;
  padding: 46rpx 26rpx;
}
.appearance-c .service-list { margin: 0; }
</style>
