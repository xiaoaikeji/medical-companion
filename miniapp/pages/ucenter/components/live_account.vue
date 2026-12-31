<script setup>
import { computed } from 'vue'

const props = defineProps({
  account: { type: Object, required: true },
  secondAppearance: Boolean,
  thirdAppearance: Boolean,
  renderKey: { type: Number, default: 0 },
  inputKey: { type: Number, default: 0 },
  nicknameDraft: { type: String, default: '' },
  nicknameLength: { type: Number, default: 0 },
  nicknameError: { type: String, default: '' },
  reviewing: Boolean,
  queuedSave: Boolean,
  nicknameReviewed: Boolean,
  canSaveNickname: Boolean,
  savingNickname: Boolean,
  avatarBusy: Boolean,
  phoneBusy: Boolean,
  signingOut: Boolean,
  avatarDisabled: Boolean,
  nicknameInputDisabled: Boolean,
  phoneDisabled: Boolean,
  logoutDisabled: Boolean,
  closureDisabled: Boolean,
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  logoutConfirmOpen: Boolean,
})

const emit = defineEmits([
  'choose-avatar',
  'input-nickname',
  'focus-nickname',
  'blur-nickname',
  'review-nickname',
  'save-nickname',
  'authorize-phone',
  'phone-denied',
  'phone-failed',
  'request-logout',
  'cancel-logout',
  'confirm-logout',
  'open-closure',
])

const saveLabel = computed(() => {
  if (props.savingNickname) return '正在保存…'
  if (props.queuedSave) return '核验后保存…'
  if (props.reviewing) return '核验中…'
  return '保存昵称'
})

const phoneText = computed(() => {
  if (props.phoneBusy) return '正在验证…'
  if (props.account.hasMobile) {
    return props.account.phoneTail ? '尾号 ' + props.account.phoneTail + ' · 更换 ›' : '已绑定 · 更换 ›'
  }
  return '去绑定 ›'
})

const nicknameHint = computed(() => {
  if (props.reviewing) return props.queuedSave ? '核验通过后保存' : '正在核验昵称…'
  if (props.nicknameReviewed) return '昵称已通过核验'
  return '修改后点击保存'
})
</script>

<template>
  <view class="live-account" :class="{ 'live-second': secondAppearance, 'live-third': thirdAppearance }">
    <view
      v-if="notice"
      class="bc-alert bc-spaced notice-banner"
      :class="{
        'tone-success': noticeTone === 'success',
        'tone-info': noticeTone === 'info',
        'tone-warning': noticeTone === 'warning',
      }"
      :role="noticeTone === 'warning' ? 'alert' : 'status'"
    >{{ notice }}</view>

    <view class="bc-card profile-card">
      <view class="bc-title">个人资料</view>
      <view class="bc-row avatar-row">
        <text class="field-label bc-nowrap">头像</text>
        <view class="avatar-control">
          <text class="avatar-hint bc-nowrap">{{ avatarBusy ? '正在更新…' : '点击更换' }}</text>
          <custom-account-avatar
            size="104rpx"
            :src="account.avatarUrl"
            :disabled="avatarDisabled"
            @choose="emit('choose-avatar', $event)"
          />
        </view>
      </view>
      <view class="bc-row nickname-row">
        <text class="field-label bc-nowrap">昵称</text>
        <!-- 小程序只在 wx:for 内按 key 重建原生组件；旧输入框的核验回调随之失效。 -->
        <input
          v-for="key in [inputKey]"
          :key="key"
          class="nickname-input"
          :data-key="key"
          type="nickname"
          maxlength="100"
          confirm-type="done"
          :value="nicknameDraft"
          :disabled="nicknameInputDisabled"
          placeholder="选择或填写昵称"
          placeholder-style="color:#726f6b"
          :cursor-spacing="120"
          @input="emit('input-nickname', $event.detail?.value)"
          @focus="emit('focus-nickname', $event)"
          @blur="emit('blur-nickname', $event)"
          @nicknamereview="emit('review-nickname', $event)"
        />
      </view>
      <view class="nickname-meta">
        <text v-if="nicknameError" class="bc-bad meta-text" role="alert">{{ nicknameError }}</text>
        <text v-else class="bc-note meta-text" :class="{ 'hint-verified': nicknameReviewed }">{{ nicknameHint }}</text>
        <text class="char-count bc-nowrap">{{ nicknameLength }}/100</text>
      </view>
      <view
        class="bc-primary save-btn"
        :class="{ 'bc-muted': !canSaveNickname }"
        :hover-class="canSaveNickname ? 'bc-press' : 'none'"
        aria-role="button"
        @tap="emit('save-nickname')"
      >{{ saveLabel }}</view>
    </view>

    <view class="bc-card security-card">
      <view class="bc-title">账号安全</view>
      <custom-phone-authorization
        :key="renderKey"
        label="验证账号手机"
        :disabled="phoneDisabled"
        @authorized="emit('authorize-phone', $event)"
        @denied="emit('phone-denied')"
        @failed="emit('phone-failed')"
      >
        <view class="bc-row phone-row" :hover-class="phoneDisabled ? 'none' : 'bc-press'">
          <text class="field-label bc-nowrap">账号手机</text>
          <text class="bc-val bc-link phone-val">{{ phoneText }}</text>
        </view>
      </custom-phone-authorization>
      <view class="bc-note safety-note">验证账号不会修改家庭档案和订单联系电话。</view>
    </view>

    <view class="bc-card exit-card">
      <view
        class="bc-row exit-row"
        :class="{ 'bc-muted': logoutDisabled }"
        :hover-class="logoutDisabled ? 'none' : 'bc-press'"
        aria-role="button"
        @tap="emit('request-logout')"
      >{{ signingOut ? '正在退出…' : '退出登录' }}</view>
    </view>

    <view class="bc-card closure-card">
      <view
        class="bc-row closure-row"
        :class="{ 'bc-muted': closureDisabled }"
        :hover-class="closureDisabled ? 'none' : 'bc-press'"
        aria-role="button"
        @tap="emit('open-closure')"
      >
        <text class="bc-bad bc-nowrap closure-title">注销账号</text>
        <text class="bc-val closure-link">查看注销条件 ›</text>
      </view>
      <view class="bc-note closure-note">注销后，用户和服务人员身份将同时失效。</view>
    </view>

    <custom-panel
      v-if="logoutConfirmOpen"
      sensitive
      :second="!!secondAppearance"
      title="退出登录"
      @close="emit('cancel-logout')"
    >
      <view class="confirm-body">
        <view class="confirm-copy">仅退出当前登录，不会注销账号，下次登录仍可使用原资料。</view>
        <view class="confirm-actions">
          <view class="bc-line confirm-btn" aria-role="button" @tap="emit('cancel-logout')">暂不退出</view>
          <view
            class="bc-primary confirm-btn"
            :class="{ 'bc-muted': signingOut }"
            aria-role="button"
            @tap="emit('confirm-logout')"
          >{{ signingOut ? '正在退出…' : '确认退出' }}</view>
        </view>
      </view>
    </custom-panel>
  </view>
</template>

<style scoped>
.live-account {
  padding-bottom: calc(36rpx + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
}
.notice-banner {
  margin-top: 20rpx;
  margin-bottom: 4rpx;
}
.tone-success {
  background: #e7f6ed;
  color: #19684d;
}
.tone-info {
  background: #eaf4fb;
  color: #1f5578;
}
.tone-warning {
  background: #fff4e6;
  color: #85400d;
}
.field-label {
  flex: none;
  min-width: 72rpx;
  font-size: max(15px, 30rpx);
  color: var(--care-text);
  white-space: nowrap;
}
.avatar-row {
  min-height: max(72px, 148rpx);
  gap: 20rpx;
}
.avatar-control {
  display: flex;
  align-items: center;
  gap: 16rpx;
  flex: none;
}
.avatar-hint {
  font-size: max(13px, 26rpx);
  color: var(--care-muted);
}
.nickname-row {
  gap: 20rpx;
  min-height: max(54px, 112rpx);
  border-bottom: none;
}
.nickname-input {
  flex: 1;
  min-width: 0;
  width: 100%;
  box-sizing: border-box;
  min-height: 44px;
  height: 44px;
  padding: 0 20rpx;
  border: 1px solid var(--care-border);
  border-radius: 12rpx;
  background: var(--care-background);
  color: var(--care-text);
  font-size: max(15px, 30rpx);
  text-align: left;
}
.nickname-meta {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  margin: 4rpx 0 22rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.45;
}
.meta-text {
  flex: 1;
  min-width: 0;
  margin: 0;
  overflow-wrap: anywhere;
}
.hint-verified {
  color: var(--care-link);
}
.char-count {
  flex: none;
  color: var(--care-muted);
  font-variant-numeric: tabular-nums;
}
.save-btn {
  width: 100%;
  min-height: 44px;
  font-size: max(15px, 30rpx);
}
.phone-row {
  min-height: max(48px, 98rpx);
  gap: 16rpx;
}
.phone-val {
  font-size: max(14px, 28rpx);
  font-variant-numeric: tabular-nums;
}
.safety-note,
.closure-note {
  margin: 12rpx 0 0;
}
.exit-card {
  padding-top: 6rpx;
  padding-bottom: 6rpx;
}
.exit-row {
  justify-content: center;
  min-height: max(48px, 96rpx);
  border-bottom: none;
  font-size: max(15px, 30rpx);
  font-weight: 600;
  color: var(--care-text);
}
.closure-row {
  min-height: max(48px, 96rpx);
  gap: 16rpx;
  border-bottom: none;
}
.closure-title {
  font-size: max(15px, 30rpx);
  font-weight: 500;
}
.closure-link {
  font-size: max(14px, 28rpx);
  color: var(--care-muted);
}
.confirm-body {
  padding: 6rpx 2rpx 12rpx;
}
.confirm-copy {
  font-size: max(14px, 28rpx);
  line-height: 1.65;
  color: var(--care-text);
}
.confirm-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 16rpx;
  margin-top: 28rpx;
}
.confirm-btn {
  flex: 1 1 120px;
  min-height: 44px;
  text-align: center;
}
.live-second {
  --avatar-bg: #f2f2f2;
  --avatar-ink: #b9b5b0;
}
.live-second .bc-card {
  margin-left: 0;
  margin-right: 0;
  border-radius: 0;
  padding-left: 32rpx;
  padding-right: 32rpx;
}
.live-second .nickname-input {
  background: #f8f7f5;
  border-color: #e6e2dc;
  border-radius: 9rpx;
}
.live-third .nickname-input {
  background: #f3f6f8;
  border-color: var(--care-border);
  border-radius: 16rpx;
}
@media (max-width: 340px) {
  .avatar-row,
  .nickname-row {
    gap: 12rpx;
  }
  .avatar-hint {
    font-size: 12px;
  }
  .nickname-input {
    padding: 0 14rpx;
  }
  .live-second .bc-card {
    padding-left: 24rpx;
    padding-right: 24rpx;
  }
}
</style>
