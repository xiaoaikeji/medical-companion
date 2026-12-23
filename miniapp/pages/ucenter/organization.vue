<script setup>
// #ifdef PEIZHEN_PREVIEW
import { firstAppearance } from '@/store/appearance.js'
import { preview } from '@/store/catalog.js'
// #endif
import { appearanceClass } from '@/store/appearance.js'
import { computed, ref, watch } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import { configurationStatus, organizationProfile } from '@/store/app-configuration.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { callOrganization } from '@/utils/call-organization.js'
import { locationPoint, openLocation } from '@/utils/location.js'

const organization = organizationProfile
const imageRatio = ref(1)
watch(() => organization.value.image_url, () => { imageRatio.value = 1 })
const showImage = computed(() => organization.value.image_url && imageRatio.value > 0)
const hasIdentity = computed(() => organization.value.company_name || showImage.value)
const canNavigate = computed(() => !!locationPoint(organization.value))
const hasContact = computed(() => canNavigate.value || organization.value.address || organization.value.mobile || organization.value.time_range)
function sizeImage({ detail: { width, height } }) {
  imageRatio.value = height > 0 ? width / height : 1
}
// #ifdef PEIZHEN_PREVIEW
function leaveOrganization() {
  if (getCurrentPages().length > 1) uni.navigateBack()
  else uni.switchTab({ url: '/pages/ucenter/index' })
}
// #endif
onShow(checkAppAccess)
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="preview && firstAppearance && !hasIdentity && !hasContact && !organization.introduction" class="care-page">
    <view class="care-header"><custom-page-header title="关于我们" inverse back /></view>
    <custom-page-status theme-class="care-state" kind="empty" title="暂无机构资料"
      description="机构简介和联系方式尚未发布" primary="返回" @primary="leaveOrganization" />
  </view>
  <template v-else>
  <!-- #endif -->
  <view class="organization-page" :class="appearanceClass">
    <view class="organization-header"><custom-page-header title="关于我们" back /></view>
    <view v-if="hasIdentity || hasContact" class="organization-card">
      <view v-if="hasIdentity" class="organization-identity" :class="{ 'wide-image': showImage && imageRatio >= 1.5 }">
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
    <view v-if="!hasIdentity && !hasContact && !organization.introduction" class="organization-card organization-status" role="status">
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
</style>
