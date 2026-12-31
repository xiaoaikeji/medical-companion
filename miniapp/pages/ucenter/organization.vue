<script setup>
// #ifdef PEIZHEN_PREVIEW
import { careAppearance, secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { appName } from '@/store/app-configuration.js'
import { preview } from '@/store/catalog.js'
// #endif
import { appearanceClass } from '@/store/appearance.js'
import { computed, ref, watch } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import { configurationStatus, organizationProfile } from '@/store/app-configuration.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { callOrganization } from '@/utils/call-organization.js'
import { locationPoint, openLocation } from '@/utils/location.js'

// #ifdef PEIZHEN_PREVIEW
const orgTitle = computed(() => thirdAppearance.value ? '联系平台' : '关于我们')
const showDesk = computed(() => thirdAppearance.value && ['ready', 'demo'].includes(configurationStatus.value))
const orgTheme = computed(() => thirdAppearance.value ? 'contact-third' : secondAppearance.value ? 'care-page care-second about-b' : appearanceClass.value)
const careOrganization = computed(() => preview.value && careAppearance.value && !secondAppearance.value && !thirdAppearance.value)
// #endif
// #ifndef PEIZHEN_PREVIEW
import { firstAppearance, thirdAppearance } from '@/store/appearance.js'
const orgTitle = '关于我们'
const showDesk = false
const orgTheme = appearanceClass
const careOrganization = firstAppearance
// #endif
const organization = computed(() => {
  // #ifdef PEIZHEN_PREVIEW
  if (!secondAppearance.value && !thirdAppearance.value) return organizationProfile.value
  // #endif
  // #ifndef PEIZHEN_PREVIEW
  if (!firstAppearance.value) return organizationProfile.value
  // #endif
  // 配置读取中或失败时，不能继续展示上次的机构、号码或导航点。
  if (configurationStatus.value !== 'ready') return {}
  const data = { ...organizationProfile.value }
  for (const key of ['company_name', 'mobile', 'time_range', 'introduction', 'image_url', 'address'])
    data[key] = typeof data[key] === 'string' ? data[key].trim() : ''
  return data
})
const imageRatio = ref(1)
watch(() => organization.value.image_url, () => { imageRatio.value = 1 })
const showImage = computed(() => organization.value.image_url && imageRatio.value > 0)
const hasIdentity = computed(() => organization.value.company_name || showImage.value)
const canNavigate = computed(() => !!locationPoint(organization.value))
const hasContact = computed(() => canNavigate.value || organization.value.address || organization.value.mobile || organization.value.time_range)
function sizeImage({ detail: { width, height } }) {
  imageRatio.value = height > 0 ? width / height : 1
}
const aboutState = computed(() => {
  if (configurationStatus.value === 'loading') return 'loading'
  if (configurationStatus.value === 'error') return 'error'
  if (configurationStatus.value === 'disabled') return 'pause'
  return hasIdentity.value || hasContact.value || organization.value.introduction ? 'profile' : 'empty'
})
function leaveOrganization() {
  if (getCurrentPages().length > 1) uni.navigateBack()
  else uni.switchTab({ url: '/pages/ucenter/index' })
}
onShow(checkAppAccess)
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="(secondAppearance && aboutState !== 'profile') || (thirdAppearance && !showDesk)"
    class="care-page care-empty-screen care-safe-end" :class="secondAppearance ? 'care-second' : 'contact-state'">
    <view class="care-header"><custom-page-header :title="orgTitle" back /></view>
    <custom-page-status v-if="aboutState === 'loading'" class="entry" theme-class="entry-second" kind="loading" title="正在读取机构资料…" />
    <custom-page-status v-else-if="aboutState === 'error'" class="entry" theme-class="entry-second" kind="error"
      title="暂时无法读取机构资料" description="请稍后重试。" primary="重试" secondary="返回"
      @primary="checkAppAccess()" @secondary="leaveOrganization" />
    <custom-service-paused v-else-if="aboutState === 'pause'" />
    <custom-page-status v-else class="entry care-empty-panel" theme-class="entry-second" kind="empty" art="organization" fill
      title="暂无机构资料" primary="返回" @primary="leaveOrganization" />
  </view>
  <template v-else>
  <!-- #endif -->
  <view v-if="careOrganization && aboutState !== 'profile'" class="care-page care-empty-screen care-safe-end">
    <view class="care-header"><custom-page-header title="关于我们" inverse back /></view>
    <custom-page-status v-if="aboutState === 'loading'" fill class="care-empty-panel" theme-class="care-state" kind="loading" title="正在读取机构资料…" />
    <custom-page-status v-else-if="aboutState === 'error'" fill class="care-empty-panel" theme-class="care-state" kind="error"
      title="暂时无法读取机构资料" description="请稍后重试。" primary="重试" secondary="返回"
      @primary="checkAppAccess()" @secondary="leaveOrganization" />
    <custom-service-paused v-else-if="aboutState === 'pause'" />
    <custom-page-status v-else class="care-empty-panel" theme-class="care-state" kind="empty" art="organization" fill
      title="暂无机构资料" primary="返回" @primary="leaveOrganization" />
  </view>
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-else-if="aboutState === 'empty' || aboutState === 'loading' || aboutState === 'error'" class="care-page care-empty-screen care-safe-end" :class="thirdAppearance ? 'care-third' : 'care-second'">
    <view class="organization-header"><custom-page-header :title="orgTitle" back /></view>
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" :kind="aboutState" art="organization"
      :title="aboutState === 'loading' ? '正在读取机构资料…' : aboutState === 'error' ? '暂时无法读取机构资料' : '暂无机构资料'"
      :primary="aboutState === 'error' ? '重试' : ''" @primary="checkAppAccess()" />
  </view>
  <!-- #endif -->
  <view v-else class="organization-page" :class="orgTheme">
    <view class="organization-header"><custom-page-header :title="orgTitle" back /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <template v-if="showDesk">
      <view class="contact-cover">
        <image src="/static/care/recruit-second.jpg" mode="aspectFill" aria-hidden="true" />
        <view class="caption">有问题？<text>找客服</text></view>
      </view>
      <view class="contact-desk">
        <view class="contact-intro">
          <image src="/static/care/c-chat.svg" aria-hidden="true" />
          <view><view class="contact-name">{{ appName }}</view>平台客服</view>
        </view>
        <image class="guide" src="/static/care/guide.png" mode="aspectFit" aria-hidden="true" />
        <custom-consultation label="在线咨询"><view class="chat" hover-class="link-pressed">在线咨询</view></custom-consultation>
      </view>
    </template>
    <!-- #endif -->
    <view v-if="hasIdentity || hasContact" class="organization-card">
      <view v-if="hasIdentity" class="organization-identity" :class="{ 'wide-image': showImage && imageRatio >= 1.5 }">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <image v-if="secondAppearance && !showImage" class="about-icon" src="/static/care/info.svg" aria-hidden="true" />
        <!-- #endif -->
        <view v-if="organization.company_name" class="organization-name">{{ organization.company_name }}</view>
        <image v-if="showImage" :key="organization.image_url" class="organization-image" :src="organization.image_url"
          mode="aspectFit" aria-label="机构图片" :style="imageRatio >= 1.5 ? { aspectRatio: String(imageRatio) } : {}"
          @load="sizeImage" @error="imageRatio = 0" />
      </view>
      <view v-if="organization.address || canNavigate" class="location">
        <view v-if="organization.address" class="address-copy">
          <text class="field-label">机构地址</text>
          <view class="address-value">{{ organization.address }}</view>
        </view>
        <button v-if="canNavigate" class="route-link" hover-class="link-pressed" @tap="openLocation()">
          地图导航<view class="chevron" aria-hidden="true" />
        </button>
      </view>
      <button v-if="organization.mobile" class="organization-field phone-field" hover-class="link-pressed"
        :aria-label="'拨打机构电话 ' + organization.mobile" @tap="callOrganization(organization.mobile)">
        <text class="field-label">联系电话</text><text class="field-value">{{ organization.mobile }}</text>
      </button>
      <view v-if="organization.time_range" class="organization-field">
        <text class="field-label">营业时间</text><text class="field-value">{{ organization.time_range }}</text>
      </view>
    </view>
    <view v-if="organization.introduction" class="organization-card">
      <view class="intro-title">机构简介</view>
      <view class="organization-introduction">{{ organization.introduction }}</view>
    </view>
    <view v-if="!showDesk && !hasIdentity && !hasContact && !organization.introduction" class="organization-card organization-status" role="status">
      {{ configurationStatus === 'loading' ? '正在读取机构资料' : configurationStatus === 'error' ? '机构资料暂不可用' : '暂无机构资料' }}
    </view>
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  </template>
  <!-- #endif -->
</template>

<style scoped>
.organization-page { min-height: 100vh; box-sizing: border-box; padding-bottom: max(24rpx, env(safe-area-inset-bottom)); background: #f6f7f9; color: #111; }
.organization-header { position: sticky; z-index: 1; top: 0; background: #fff; }
.organization-card { margin: 20rpx 20rpx 0; padding: 0 26rpx; border-radius: 18rpx; background: #fff; font-size: max(30rpx, 16px); line-height: 1.55; }
.organization-identity { display: flex; align-items: center; justify-content: space-between; gap: 24rpx; padding: 30rpx 0; }
.organization-name { min-width: 0; font-size: max(38rpx, 20px); font-weight: 600; line-height: 1.35; overflow-wrap: anywhere; }
.organization-image { flex: none; display: block; width: 112rpx; height: 112rpx; border-radius: 12rpx; }
.wide-image { flex-direction: column; align-items: stretch; }
.wide-image .organization-image { width: 100%; height: auto; max-height: 320rpx; }
.location { display: flex; align-items: center; justify-content: space-between; gap: 20rpx; padding: 22rpx 0; }
.location:not(:first-child), .organization-field:not(:first-child) { border-top: 1rpx solid #eee; }
.address-copy { min-width: 0; }
.field-label { flex: none; color: #666; font-size: max(28rpx, 15px); }
.address-value { margin-top: 6rpx; overflow-wrap: anywhere; white-space: pre-wrap; }
.route-link, .phone-field { margin: 0; border: 0; color: #2877b7; font-size: max(30rpx, 16px); line-height: 1.5; }
.route-link::after, .phone-field::after { border: 0; }
.route-link { flex: none; display: flex; align-items: center; justify-content: center; gap: 8rpx; min-height: max(88rpx, 48px); padding: 0 12rpx; border-radius: 10rpx; background: #edf6fc; color: #326b94; font-size: max(28rpx, 15px); }
.chevron { width: 10rpx; height: 10rpx; border-top: 2rpx solid currentColor; border-right: 2rpx solid currentColor; transform: rotate(45deg); }
.organization-field { display: flex; align-items: center; justify-content: space-between; gap: 24rpx; box-sizing: border-box; min-height: max(92rpx, 48px); padding: 18rpx 0; }
.phone-field { width: 100%; border-radius: 0; background: #fff; text-align: left; }
.field-value { min-width: 0; text-align: right; white-space: pre-wrap; overflow-wrap: anywhere; }
.link-pressed { background: #f1f7fa; }
.intro-title { padding-top: 26rpx; font-size: max(32rpx, 17px); font-weight: 600; }
.organization-introduction { padding: 12rpx 0 28rpx; color: #444; line-height: 1.75; white-space: pre-wrap; overflow-wrap: anywhere; }
.organization-status { padding: 28rpx 26rpx; color: #666; }
.appearance-themed.organization-page { background: var(--appearance-surface); }
.appearance-themed .organization-card { border-radius: var(--appearance-radius); }
.appearance-themed .route-link { color: var(--appearance-accent); background: var(--appearance-tint); }
.appearance-themed .phone-field { color: var(--appearance-accent); }
/* #ifndef PEIZHEN_PREVIEW */
.organization-page:not(.appearance-themed) .route-link, .organization-page:not(.appearance-themed) .phone-field { color: var(--care-link, #126349); }
.organization-page:not(.appearance-themed) .route-link { background: var(--care-tint, #eaf3ed); }
.organization-page:not(.appearance-themed) .link-pressed { background: #f1f6f3; }
/* #endif */
/* #ifdef PEIZHEN_PREVIEW */
.organization-page.contact-third { background:linear-gradient(155deg,#f4a34e,#ffc36a 73%,#ffad52); color:#202124; }
.contact-cover { position:relative; height:680rpx; overflow:hidden; }
.contact-cover image { position:absolute; top:0; right:0; width:100%; height:100%; }
.contact-cover::after { position:absolute; inset:0; content:''; background:linear-gradient(165deg,#ffc274 4%,transparent 45%),linear-gradient(0deg,#ffb961,transparent 26%); }
.caption { position:relative; z-index:1; padding:42rpx 0 0 45rpx; font-size:64rpx; font-weight:1000; -webkit-text-stroke:2rpx; letter-spacing:2rpx; transform:skew(-7deg); text-shadow:0 4rpx white,0 -4rpx white,-4rpx 0 white,4rpx 0 white,0 8rpx #7d451739; }
.caption text { color:#ee6622; }
.contact-desk,.contact-third .organization-card { position:relative; background:#fff; margin:28rpx 46rpx; border-radius:40rpx; padding:0 34rpx; overflow-wrap:anywhere; }
.contact-desk { margin-top:-104rpx; padding:32rpx 48rpx 42rpx; border-radius:60rpx; }
.contact-intro { display:flex; align-items:center; gap:20rpx; font-size:26rpx; color:#9c501e; }
.contact-intro image { width:94rpx; height:94rpx; flex:none; }
.contact-name { font-size:34rpx; font-weight:600; color:#212126; line-height:1.5; }
.guide { display:block; width:300rpx; height:310rpx; margin:4rpx auto 30rpx; }
.chat { display:flex; align-items:center; justify-content:center; min-height:44px; height:88rpx; border-radius:50rpx; font-size:33rpx; background:#ee742c; color:white; }
.link-pressed.chat { opacity:.75; }
.contact-third .route-link,.contact-third .phone-field { color:#14736f; }
.contact-third .route-link { background:#edf9f7; }
.contact-third .organization-header { z-index:2; }
.contact-state .care-header { background:#fff; }
.organization-page.about-b { background:var(--care-background); color:var(--care-text); }
.about-b .organization-card { margin:18rpx 0 0; border-radius:0; padding:0 32rpx; font-size:14px; }
.about-b .organization-header + .organization-card { margin-top:0; }
.about-b .organization-identity { justify-content:flex-start; gap:16rpx; padding:32rpx 0; }
.about-b .organization-name { font-size:18px; line-height:1.5; }
.about-icon { filter:hue-rotate(232deg) saturate(1.25); flex:none; width:22px; height:22px; }
.about-b .location,.about-b .organization-field { gap:16rpx; min-height:50px; border-color:var(--care-border); }
.about-b .location { position:relative; }
.about-b .address-copy { flex:1; }
.about-b .address-copy .field-label { padding-right:96px; }
.about-b .address-value { margin-top:14rpx; }
.about-b .address-copy + .route-link { position:absolute; top:0; right:0; }
.about-b .field-label { color:var(--care-muted); font-size:14px; }
.about-b .phone-field { color:var(--care-link); font-size:15px; font-weight:500; line-height:1.55; }
.about-b .route-link { min-height:44px; background:transparent; color:var(--care-link); font-size:14px; padding:0 4px; }
.about-b .intro-title { font-size:15px; }
.about-b .organization-introduction { color:var(--care-text); }
.about-b .link-pressed { background:var(--care-tint); }
/* #endif */
</style>
