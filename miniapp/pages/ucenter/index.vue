<script setup>
import { computed, ref, watch } from 'vue'
import { onHide, onShow, onTabItemTap } from '@dcloudio/uni-app'
import { handleTabShow, requestTabLogin } from '@/utils/guest-tab.js'
import { bindPhone, demoMode, profile, readProfile, signedIn, signOut, updateProfile } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { locationPoint } from '@/utils/location.js'
import { organizationProfile, pageLinks } from '@/store/app-configuration.js'
import { appearanceClass, customTabBar, homeTabHidden, thirdAppearance } from '@/store/appearance.js'

import MineFirst from './components/mine_first.vue'
// #ifdef PEIZHEN_PREVIEW
import MineThird from './components/mine_third.vue'
import MineSecond from './components/mine_second.vue'
import {
  avatar as previewAvatar, nickname as previewNickname, saveAccount, chooseAvatar as choosePreviewAvatar,
  saving as previewSaving, binding as previewBinding, verifyPhone, mobile,
} from '@/store/account.js'
import { preview, startPreview } from '@/store/catalog.js'
import { appName, configurationStatus } from '@/store/app-configuration.js'
import { applyPresentation, careAppearance, secondAppearance } from '@/store/appearance.js'
import { shortcuts, openOrders, owner, orderCount } from '@/store/orders.js'
import {
  checkpoint, market, refreshBenefits, businessTime, team, go, user, notice, allowed, changeRole,
  lab, accountSlot, resetPreview, exitPreview, toast,
} from '@/store/local.js'
import { remaining, passState, couponCount } from '@/utils/benefits.js'
import { identityMenu } from '@/utils/orders.js'
import { saveFamily } from '@/utils/family.js'
import { lookupNotice } from '@/utils/arrangements.js'
import { pauseApp } from '@/utils/app-access.js'
import { cards as originals } from '@/mock/orders.js'
import { profileScenarios, longNickname, sampleApplication } from '@/mock/profile.js'

const showCare = computed(() => preview.value && careAppearance.value)
watch(configurationStatus, startPreview, { immediate: true })
onShow(() => { if (preview.value) refreshBenefits() })

const rolePanel = ref(false)
const longName = ref(false)
watch(() => lab.epoch, () => { longName.value = false }, { flush: 'sync' })
watch([() => lab.epoch, allowed, showCare], closeRolePanel, { flush: 'sync' })
onHide(closeRolePanel)
function closeRolePanel() {
  rolePanel.value = false
}
function openRolePanel() {
  if (owner.value && allowed.value) rolePanel.value = true
}
function enterStaff() {
  if (!rolePanel.value || !owner.value || !allowed.value) return
  closeRolePanel()
  changeRole(true)
}

// 展示只接收可见摘要，不向组件传递完整订单、钱包或手机号。
const account = computed(() => {
  if (!owner.value) return null
  const current = user.value
  const identity = identityMenu(current.application, lab.open, allowed.value)
  const wallet = current.wallet
  return {
    nickname: longName.value ? longNickname : previewNickname.value,
    avatar: previewAvatar.value, hasMobile: !!mobile.value, identity, allowed: allowed.value,
    level: market.levels[current.level?.rank || 0].name,
    hasIncome: !!(identity.income || wallet?.log.length || wallet?.commission.length || wallet?.requests.length),
    coupons: couponCount(current, businessTime()), points: current.points, orders: orderCount.value,
  }
})
const cards = computed(() => {
  if (!owner.value) return []
  return user.value.passes.map(pass => ({
    id: pass.id, name: pass.name, icon: originals.find(item => item.name === pass.name)?.icon || 'ticket',
    balance: passState(pass, businessTime()) + ' · 余' + remaining(pass) + '次',
  })).sort((a, b) => Number(a.id === 'heart') - Number(b.id === 'heart'))
})

const options = profileScenarios(team, demoMode)
const scenarios = options.map(option => option.label)
function changeScenario(index) {
  const option = options[index]
  if (!option) return
  if (option.orderSlot) return accountSlot(option.orderSlot)
  if (option.account) return accountSlot(option.account, true)
  const choice = option.label
  if (choice.includes('虚构样例')) return checkpoint(choice.startsWith('继续'))
  if (choice === '打开上次模拟提醒') {
    const result = lookupNotice(user.value, notice.value)
    if (result.error) return toast(result.error)
    return go('orders/detail', { no: result.order.no })
  }
  if (choice === '应用暂停') return pauseApp()
  if (choice.startsWith('外观')) return applyPresentation({ appearance: choice.slice(-1) })
  if (choice === '重置样例') return resetPreview()
  if (choice === '模拟账号二' || choice === '返回账号一') return accountSlot(choice === '返回账号一' ? 'demo' : 'other')
  if (choice === '切换入驻开关') {
    lab.open = !lab.open
    return toast(lab.open ? '已开放申请' : '已关闭新申请')
  }
  if (choice.includes('失败')) {
    lab.fault = choice
    return toast('下次' + choice)
  }
  if (choice === '过期续登') return exitPreview('过期')
  if (choice === '注销检查') return go('ucenter/closure')
  if (choice === '清结测试账号') return accountSlot('settled')
  if (choice === '账号停用') return exitPreview('停用')
  if (!owner.value) return
  if (choice === '补齐至10份档案') {
    for (let i = user.value.family.length; i < 10; i++)
      saveFamily(user.value, { name: '体验家人' + (i + 1), relation: '家人' }, true)
    return toast('模拟档案已补齐')
  }
  const application = sampleApplication(choice)
  if (application !== undefined) {
    if (user.value.application?.week) return toast('请先切回普通测试账号')
    user.value.application = application
  }
  longName.value = choice === '长昵称'
}
// #endif

// #ifndef PEIZHEN_PREVIEW
import { isSessionAppCurrent } from '@/store/session.js'
let openingPersonal = false
import { firstAppearance } from '@/store/appearance.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { careIcons } from '@/config/care-icons.js'
import { useStaffEntry } from './staff-entry.js'
const { entryLabel, incomeEntry, switching, enterWorkbench } = useStaffEntry()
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
  // #ifndef PEIZHEN_PREVIEW
  openingPersonal = false
  // #endif
  handleTabShow(myPage)
  checkAppAccess()
  if (canEdit.value) {
    readProfile().catch(() => {}) // An offline refresh keeps the last confirmed profile.
  }
})
onTabItemTap(() => requestTabLogin(myPage))
onHide(closeNickname)
watch(() => profile.value?.user_no, closeNickname)


// #ifdef PEIZHEN_PREVIEW
const serviceLinks = computed(() => pageLinks.value.profile_menu.filter(link =>
  link?.link_type !== 'location' || locationPoint(organizationProfile.value)))
// #endif
const phoneLabel = computed(() => profile.value?.mobile ? '尾号 ' + profile.value.mobile.slice(-4) + ' · 更换' : '绑定手机号')
// #ifndef PEIZHEN_PREVIEW
// Only expose the current profile's display fields to the A component.
const account = computed(() => signedIn.value ? {
  nickname: (choosingNickname.value && nicknameDraft.value) || displayName.value,
  avatar: avatar.value, ready: !!profile.value?.user_no, hasMobile: !!profile.value?.mobile,
} : null)

const personalReady = computed(() => account.value?.ready &&
  configurationStatus.value === 'ready' && isSessionAppCurrent())
const familyReady = computed(() => firstAppearance.value && personalReady.value)
function openPersonal(url) {
  if (openingPersonal || switching.value || !personalReady.value || !isSessionAppCurrent()) return
  openingPersonal = true
  uni.navigateTo({ url, fail: () => {
    openingPersonal = false
    uni.showToast({ title: '暂时无法打开，请重试', icon: 'none' })
  } })
}
function openFamily() {
  if (familyReady.value) openPersonal('/pages/family/index')
}
function openSaved() { openPersonal('/pages/ucenter/saved') }
function openSettings() { openPersonal('/pages/ucenter/account') }
// 不带账号参数，收入页按当前会话重新核对本人。
function openIncome() {
  if (incomeEntry.value) openPersonal('/pages/staff/income?tab=summary')
}
function switchIdentity() {
  if (!openingPersonal && !binding.value && !saving.value && personalReady.value) enterWorkbench()
}
function openMyOrders() { openPersonal('/pages/orders/index') }
const benefitLinks = [
  { tab: 'coupons', title: '我的优惠券', icon: '/static/care/order-coupons.svg' },
  { tab: 'member', title: '会员中心', icon: '/static/care/order-crown.svg' },
  { tab: 'points', title: '我的积分', icon: '/static/care/order-points.svg' },
  { tab: 'cards', title: '我的套餐', icon: '/static/care/order-card.svg' },
]
function openBenefit(tab) {
  if (tab === 'cards') return openPersonal('/pages/benefits/cards')
  if (benefitLinks.some(link => link.tab === tab)) openPersonal('/pages/benefits/index?tab=' + tab)
}

function editNickname() {
  if (!signedIn.value || saving.value || configurationStatus.value === 'disabled') return
  if (!profile.value?.user_no) {
    readProfile().catch(() => uni.showToast({ title: '暂时无法读取资料，请重试', icon: 'none' }))
    return
  }
  chooseNickname()
}

// A closed or unavailable profile menu must not repopulate itself from the preview.
const accountLinks = computed(() => {
  if (configurationStatus.value !== 'ready') return []
  return pageLinks.value.profile_menu.flatMap(link => {
    if (link?.link_type === 'location' && !locationPoint(organizationProfile.value)) return []
    if (!link?.id || typeof link.name !== 'string' || !link.name.trim()) return []
    const { link_type: type, url, params } = link
    let icon = careIcons.document
    if (type === 'page') {
      if (url === '/pages/ucenter/organization') icon = careIcons.about
      else if (url === '/pages/ucenter/feedback') icon = careIcons.document
      else return []
    } else if (type === 'contact') icon = careIcons.support
    else if (type === 'location') icon = careIcons.pin
    else if (type === 'tab') {
      if (url !== '/pages/index/index' && url !== myPage) return []
      if (url === myPage) icon = careIcons.person
    } else if (type === 'webview') {
      if (typeof url !== 'string' || !/^https:\/\//i.test(url)) return []
    } else if (type === 'miniprogram') {
      if (!params?.target_appid) return []
    } else if (type !== 'none') return []
    return [{ ...link, icon: link.image_url || icon }]
  })
})
const serviceLinks = accountLinks
// #endif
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
  <page-meta :page-style="rolePanel ? 'overflow:hidden' : ''" />
  <mine-second v-if="showCare && secondAppearance" class="care-profile" :account="account" :epoch="lab.epoch" :app-name="appName"
    :cards="cards" :shortcuts="shortcuts" :links="serviceLinks" :scenarios="scenarios"
    :saving="previewSaving" :binding="previewBinding" :role-panel="rolePanel"
    @roles="openRolePanel" @dismiss="closeRolePanel" @staff="enterStaff"
    @login="requestTabLogin(myPage)" @logout="confirmLogout" @edit="go('ucenter/account')"
    @avatar="owner && choosePreviewAvatar($event)" @phone="verifyPhone"
    @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')"
    @member="go('benefits/index', { tab: $event })" @cards="go('benefits/cards', { tab: 'mine' })"
    @card="go('benefits/cards', { card: $event })" @orders="openOrders" @family="go('family/index')"
    @saved="go('ucenter/saved')" @join="go('join/index')" @income="go('staff/income')"
    @shop="go('benefits/cards')" @scenario="changeScenario" />
  <mine-third v-else-if="showCare && thirdAppearance" class="care-profile" :account="account" :epoch="lab.epoch" :app-name="appName"
    :cards="cards" :shortcuts="shortcuts" :links="serviceLinks" :scenarios="scenarios"
    :saving="previewSaving" :binding="previewBinding" :role-panel="rolePanel"
    @roles="openRolePanel" @dismiss="closeRolePanel" @staff="enterStaff"
    @login="requestTabLogin(myPage)" @logout="confirmLogout" @edit="go('ucenter/account')"
    @avatar="owner && choosePreviewAvatar($event)" @phone="verifyPhone"
    @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')"
    @member="go('benefits/index', { tab: $event })" @cards="go('benefits/cards', { tab: 'mine' })"
    @card="go('benefits/cards', { card: $event })" @orders="openOrders" @family="go('family/index')"
    @saved="go('ucenter/saved')" @join="go('join/index')" @income="go('staff/income')"
    @scenario="changeScenario" />
  <mine-first v-else-if="showCare" class="care-profile" :account="account" :epoch="lab.epoch" :app-name="appName"
    :cards="cards" :shortcuts="shortcuts" :links="serviceLinks" :scenarios="scenarios"
    :saving="previewSaving" :binding="previewBinding" :role-panel="rolePanel"
    @roles="openRolePanel" @dismiss="closeRolePanel" @staff="enterStaff"
    @login="requestTabLogin(myPage)" @logout="confirmLogout" @edit="go('ucenter/account')"
    @avatar="owner && choosePreviewAvatar($event)" @phone="verifyPhone"
    @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')"
    @member="go('benefits/index', { tab: $event })" @cards="go('benefits/cards', { tab: 'mine' })"
    @card="go('benefits/cards', { card: $event })" @orders="openOrders" @family="go('family/index')"
    @saved="go('ucenter/saved')" @join="go('join/index')" @income="go('staff/income')"
    @scenario="changeScenario" />
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <mine-first v-if="firstAppearance" class="care-profile" :account="account" :epoch="profile?.user_no"
    :staff-label="personalReady ? entryLabel : ''" @identity="switchIdentity" @settings="openSettings"
    :wallet-entry="personalReady && !!incomeEntry" @wallet="openIncome"
    :family-ready="familyReady" @family="openFamily" @saved="openSaved"
    :benefits="personalReady ? benefitLinks : []" @member="openBenefit" @orders="openMyOrders"
    :links="accountLinks" :back="homeTabHidden" :show-bar="customTabBar"
    :saving="saving || !profile" :binding="binding" @login="requestTabLogin(myPage)" @logout="confirmLogout"
    @edit="editNickname" @avatar="chooseAvatar" @phone="authorizePhone" @failed="phoneError" @denied="phoneError" />
  <!-- #endif -->
  <view v-else class="profile-page" :class="appearanceClass">
    <custom-page-header :back="homeTabHidden" />
    <view class="user-heading">
      <custom-account-avatar :src="avatar" :guest="!canEdit" size="120rpx" :disabled="saving || !profile"
        @choose="chooseAvatar" @login="requestTabLogin(myPage)" />
      <button v-if="canEdit" class="profile-name" hover-class="none" aria-label="选择微信昵称"
        :disabled="saving || !!pendingNickname || !profile" @tap="chooseNickname">{{ (choosingNickname && nicknameDraft) || displayName }}</button>
      <text v-else-if="demoMode && signedIn" class="profile-name">{{ displayName }}</text>
      <button v-else class="profile-name" hover-class="none" aria-label="微信登录" @tap="requestTabLogin(myPage)">{{ displayName }}</button>
    </view>
    <view v-if="serviceLinks.length || signedIn" class="services-panel">
      <view v-if="!thirdAppearance" class="services-title">账号与服务</view>
      <view class="service-list">
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="personalReady" class="service" aria-role="button" @tap="openMyOrders">
          <image class="service-icon" :src="careIcons.calendar" mode="aspectFit" /><text>我的订单</text>
        </view>
        <view v-if="personalReady" class="service" aria-role="button" @tap="openSaved">
          <image class="service-icon" :src="careIcons.favorite" mode="aspectFit" /><text>我的收藏</text>
        </view>
        <template v-if="personalReady">
          <view v-for="link in benefitLinks" :key="link.tab" class="service" aria-role="button" @tap="openBenefit(link.tab)">
            <image class="service-icon" :src="link.icon" mode="aspectFit" /><text>{{ link.title }}</text>
          </view>
          <view class="service live-settings" aria-role="button" @tap="openSettings">
            <image class="service-icon" :src="careIcons.settings" mode="aspectFit" /><text>账号设置</text>
          </view>
          <view v-if="incomeEntry" class="service live-wallet" aria-role="button" @tap="openIncome">
            <image class="service-icon" :src="careIcons.work" mode="aspectFit" /><text>我的收入</text>
          </view>
          <view v-if="entryLabel" class="service live-identity" aria-role="button" @tap="switchIdentity">
            <image class="service-icon" :src="careIcons.work" mode="aspectFit" /><text>{{ entryLabel }}</text>
          </view>
        </template>
        <!-- #endif -->
        <custom-page-link v-for="service in serviceLinks" :key="service.id" :link="service">
          <view class="service">
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <image v-if="service.image_url" class="service-icon" :src="service.image_url" mode="aspectFit" />
            <view v-else class="service-icon" aria-hidden="true" />
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <image class="service-icon" :src="service.icon" mode="aspectFit" />
            <!-- #endif -->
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
  <!-- WeChat presents nickname suggestions when this native input receives focus after a tap. -->
  <input v-if="canEdit && (choosingNickname || pendingNickname)" v-model="nicknameDraft" class="nickname-keyboard" type="nickname"
    aria-label="选择或填写昵称" confirm-type="done" :maxlength="100" :focus="choosingNickname" :adjust-position="false"
    @blur="finishNickname" @nicknamereview="nicknameReviewed" />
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
