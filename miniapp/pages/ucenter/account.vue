<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, onUnmounted, ref, watch } from 'vue'
import { active, lab, toast, go } from '@/store/local.js'
import { avatar, nickname, chooseAvatar, saveAccount, verifyPhone, mobile, saving, binding } from '@/store/account.js'
import AccountThird from './components/account_third.vue'
import { signOut } from '@/store/session.js'

const epoch = lab.epoch
const valid = computed(() => active.value && epoch === lab.epoch)
const name = ref(nickname.value || '')
const review = ref('')
const editing = ref(false)
const reviewing = ref(false)
const queuedSave = ref(false)
const reviewedValue = ref('')
const inputKey = ref(0)

const trimmedName = computed(() => name.value.trim())
const dirty = computed(() => trimmedName.value !== (nickname.value || '').trim())
const canSave = computed(() =>
  dirty.value &&
  !!trimmedName.value &&
  !review.value &&
  !saving.value &&
  !reviewing.value &&
  !queuedSave.value
)
const saveLabel = computed(() => {
  if (saving.value) return '正在保存…'
  if (reviewing.value) return queuedSave.value ? '核验通过后保存…' : '正在核验昵称…'
  return canSave.value ? '保存修改' : '修改后保存'
})

let reviewTarget = ''
let reviewTimer = 0

function supportsNicknameReview() {
  return !!uni.canIUse?.('input.bindnicknamereview')
}

function clearReview() {
  if (reviewTimer) {
    clearTimeout(reviewTimer)
    reviewTimer = 0
  }
  reviewing.value = false
  queuedSave.value = false
  reviewTarget = ''
}

function beginReview(value, queue) {
  if (reviewing.value && reviewTarget === value) {
    if (queue) queuedSave.value = true
    return
  }
  clearReview()
  const key = inputKey.value
  reviewTarget = value
  reviewing.value = true
  queuedSave.value = queue
  reviewTimer = setTimeout(() => {
    if (key !== inputKey.value || !reviewing.value) return
    clearReview()
    reviewedValue.value = ''
    review.value = '昵称核验超时，请修改后重试'
  }, 5000)
}

watch(nickname, (next, prev) => {
  if (name.value.trim() === (prev || '').trim()) name.value = next || ''
})

watch(valid, (ok) => {
  if (!ok) clearReview()
})

onUnmounted(clearReview)

function startEdit() {
  if (editing.value || !valid.value || saving.value) return
  if (reviewing.value) return toast('正在核验昵称，请稍候')
  inputKey.value++
  editing.value = true
}

function onInput() {
  review.value = ''
  reviewedValue.value = ''
}

function finishEdit(event) {
  const value = event?.detail?.value
  if (typeof value === 'string') name.value = value
  editing.value = false
  const next = name.value.trim()
  if (!next || next === (nickname.value || '').trim() || reviewedValue.value === next) {
    clearReview()
    return
  }
  if (supportsNicknameReview()) beginReview(next, queuedSave.value)
  else clearReview()
}

function reviewed(event) {
  const detail = event?.detail
  if (!secondAppearance.value) {
    review.value = detail?.pass && !detail?.timeout ? '' : '请修改昵称后重试'
    return
  }
  const key = event?.currentTarget?.dataset?.key
  if (key != null && Number(key) !== inputKey.value) return
  if (!valid.value || !reviewing.value || !reviewTarget || name.value.trim() !== reviewTarget) return
  const target = reviewTarget
  const shouldSave = queuedSave.value
  clearReview()
  if (detail?.pass && !detail?.timeout) {
    review.value = ''
    reviewedValue.value = target
    if (shouldSave && !saving.value && target !== (nickname.value || '').trim()) {
      reviewedValue.value = ''
      saveAccount({ nickname: target })
    }
  } else {
    reviewedValue.value = ''
    review.value = detail?.timeout ? '昵称核验超时，请修改后重试' : '请修改昵称后重试'
  }
}

function save() {
  if (!valid.value || saving.value) return
  const value = name.value.trim()
  if (!value || review.value) return toast(review.value || '请填写昵称')
  if (secondAppearance.value && !dirty.value) return toast('请先修改昵称')
  if (secondAppearance.value) {
    if (reviewing.value) {
      if (!queuedSave.value) {
        queuedSave.value = true
        toast('正在核验昵称，请稍候')
      }
      return
    }
    if (supportsNicknameReview() && reviewedValue.value !== value) {
      editing.value = false
      beginReview(value, true)
      toast('正在核验昵称，请稍候')
      return
    }
  }
  editing.value = false
  reviewedValue.value = ''
  saveAccount({ nickname: value })
}

async function leave() {
  await signOut()
  uni.reLaunch({ url: '/pages/index/index' })
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveAccount from './components/live_account.vue'
import { useLiveAccount } from './live-account.js'

const {
  ready,
  keepLiveMounted,
  viewAccount,
  statusView,
  renderKey,
  inputKey,
  nicknameDraft,
  nicknameLength,
  nicknameError,
  reviewing,
  queuedSave,
  nicknameReviewed,
  canSaveNickname,
  savingNickname,
  avatarBusy,
  phoneBusy,
  signingOut,
  avatarDisabled,
  nicknameInputDisabled,
  phoneDisabled,
  logoutDisabled,
  closureDisabled,
  notice,
  noticeTone,
  logoutConfirmOpen,
  onNicknameInput,
  onNicknameFocus,
  onNicknameBlur,
  onNicknameReview,
  saveNickname,
  chooseAvatar,
  authorizePhone,
  onPhoneDenied,
  onPhoneFailed,
  requestLogout,
  cancelLogout,
  confirmLogout,
  openClosure,
  onStatusAction,
} = useLiveAccount()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="valid && secondAppearance" class="care-page care-second bc b-account">
    <view class="care-header"><custom-page-header back title="我的资料" /></view>

    <view class="b-sheet">
      <view class="bc-row b-avatar b-sep" style="--avatar-bg:#f2f2f2;--avatar-ink:#c6c6c6">
        <text class="bc-nowrap">头像</text>
        <custom-account-avatar class="account-photo" size="108rpx" :src="avatar" :disabled="saving" @choose="chooseAvatar" />
      </view>
      <view
        class="b-nick"
        :hover-class="editing || reviewing ? 'none' : 'b-row-press'"
        :hover-start-time="0"
        :hover-stay-time="120"
        @tap="startEdit"
      >
        <view class="bc-row b-nick-row" :class="{ 'b-editing': editing }">
          <text class="bc-nowrap">昵称</text>
          <view v-if="!editing" class="b-nick-view" :class="{ 'b-placeholder': !name.trim() }">
            {{ name.trim() || '如何称呼您' }}
          </view>
          <input
            v-if="editing || reviewing"
            :data-key="inputKey"
            :class="editing ? 'nickname b-input' : 'nickname b-input-hold'"
            v-model="name"
            type="nickname"
            maxlength="100"
            confirm-type="done"
            :focus="editing"
            :cursor-spacing="120"
            placeholder="如何称呼您"
            placeholder-style="color:#726f6b"
            @input="onInput"
            @blur="finishEdit"
            @nicknamereview="reviewed"
          />
        </view>
        <view v-if="editing || review" class="b-nick-meta">
          <text v-if="review" class="bc-bad">{{ review }}</text>
          <text v-if="editing" class="b-count">{{ name.length }}/100</text>
        </view>
      </view>
    </view>

    <view class="bc-note b-note b-group-title">账号与管理</view>
    <view class="b-sheet">
      <custom-phone-authorization
        label="验证账号手机"
        :disabled="binding"
        @authorized="verifyPhone"
        @denied="toast('未授权，原资料已保留')"
        @failed="toast('未能获取手机号，请重试')"
      >
        <view
          class="bc-row phone"
          :class="{ 'b-sep': lab.role === '用户' }"
          hover-class="b-row-press"
          :hover-start-time="0"
          :hover-stay-time="120"
        >
          <text class="bc-nowrap">账号手机</text>
          <view class="bc-val bc-link b-arrow">{{ binding ? '正在验证…' : mobile ? '尾号 ' + mobile.slice(-4) + ' · 更换' : '去验证' }}</view>
        </view>
      </custom-phone-authorization>
      <view
        v-if="lab.role === '用户'"
        class="bc-row family"
        hover-class="b-row-press"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="go('family/index')"
      >
        <text class="bc-nowrap">家庭档案</text>
        <view class="bc-val b-muted b-arrow">管理档案</view>
      </view>
    </view>
    <view class="bc-note b-note">验证账号不会修改档案和本单联系电话。</view>

    <view class="b-sheet b-gap">
      <view
        class="bc-row b-center logout"
        hover-class="b-row-press"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="leave"
      >退出登录</view>
    </view>

    <view class="b-sheet b-gap">
      <view
        class="bc-row close-account"
        hover-class="b-row-press"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="go('ucenter/closure')"
      >
        <text class="bc-nowrap bc-bad">注销账号</text>
        <view class="bc-val b-muted b-arrow">查看注销条件</view>
      </view>
    </view>
    <view class="bc-note b-note b-risk-note">注销后，用户和服务人员身份将同时失效。</view>

    <view class="bc-bar b-footer">
      <view
        class="bc-primary bc-grow save b-save"
        :class="{ 'b-save-idle': !canSave && !saving && !queuedSave, 'bc-muted': saving || queuedSave }"
        :hover-class="canSave ? 'b-save-press' : 'none'"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="save"
      >{{ saveLabel }}</view>
    </view>
  </view>
  <view v-else-if="valid && thirdAppearance" class="care-page care-third">
    <view class="care-header"><custom-page-header back title="个人资料与账号" /></view>
    <account-third :avatar="avatar" :name="name" :phone-tail="mobile ? mobile.slice(-4) : ''" :review="review"
      :saving="saving" :binding="binding" :family="lab.role === '用户'" @choose="chooseAvatar"
      @edit="name = $event; onInput()" @review="reviewed({ detail: $event })"
      @authorized="verifyPhone" @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')"
      @family="go('family/index')" @leave="leave" @closure="go('ucenter/closure')" @save="save" />
  </view>
  <view v-else-if="valid" class="care-page bc">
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
      ><view class="bc-row logout" hover-class="bc-press" @tap="leave">退出登录</view>
    </view>
    <view class="bc-card risk">
      <view class="bc-row bc-bad close-account" hover-class="bc-press" @tap="go('ucenter/closure')">
        注销账号<text>查看注销条件 ›</text>
      </view>
      <view class="bc-note">注销后，用户和服务人员身份将同时失效。</view>
    </view>
  </view>
  <custom-page-status v-else-if="thirdAppearance" theme-class="entry-third" kind="empty" title="当前页面已失效"
    description="登录账号或身份已变化，请从首页重新进入。" primary="返回首页" @primary="go('index/index', {}, true)" />
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="logoutConfirmOpen ? 'overflow:hidden' : ''" />
  <view class="care-page bc live-account-page" :class="{ 'care-empty-screen': !ready, 'care-safe-end': !ready, 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="个人资料与账号" />
    </view>
    <live-account class="live-account-content"
      v-if="keepLiveMounted"
      v-show="ready"
      :account="viewAccount"
      :second-appearance="secondAppearance"
      :third-appearance="thirdAppearance"
      :render-key="renderKey"
      :input-key="inputKey"
      :nickname-draft="nicknameDraft"
      :nickname-length="nicknameLength"
      :nickname-error="nicknameError"
      :reviewing="reviewing"
      :queued-save="queuedSave"
      :nickname-reviewed="nicknameReviewed"
      :can-save-nickname="canSaveNickname"
      :saving-nickname="savingNickname"
      :avatar-busy="avatarBusy"
      :phone-busy="phoneBusy"
      :signing-out="signingOut"
      :avatar-disabled="avatarDisabled"
      :nickname-input-disabled="nicknameInputDisabled"
      :phone-disabled="phoneDisabled"
      :logout-disabled="logoutDisabled"
      :closure-disabled="closureDisabled"
      :notice="notice"
      :notice-tone="noticeTone"
      :logout-confirm-open="logoutConfirmOpen"
      @choose-avatar="chooseAvatar"
      @input-nickname="onNicknameInput"
      @focus-nickname="onNicknameFocus"
      @blur-nickname="onNicknameBlur"
      @review-nickname="onNicknameReview"
      @save-nickname="saveNickname"
      @authorize-phone="authorizePhone"
      @phone-denied="onPhoneDenied"
      @phone-failed="onPhoneFailed"
      @request-logout="requestLogout"
      @cancel-logout="cancelLogout"
      @confirm-logout="confirmLogout"
      @open-closure="openClosure"
    />
    <custom-page-status
      v-if="!ready"
      fill class="care-empty-panel"
      theme-class="care-state"
      :kind="statusView.kind"
      :title="statusView.title"
      :description="statusView.description"
      :primary="statusView.primary"
      @primary="onStatusAction"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.risk { margin-top: 24px; padding: 6px 14px 12px; }
.risk .bc-row { border-bottom: none; }
.risk .bc-note { margin: 0; }

.b-account {
  --b-px: 32rpx;
}
.b-sheet {
  background: var(--care-card);
}
.b-gap {
  margin-top: 24rpx;
}
.b-account .bc-row {
  position: relative;
  gap: 24rpx;
  min-height: max(50px, 106rpx);
  padding: 18rpx var(--b-px);
  border-bottom: none;
  font-size: max(15px, 30rpx);
}
.b-account .bc-row:active,
.b-account .bc-primary:active {
  opacity: 1;
}
.b-account .b-sep::after {
  content: '';
  position: absolute;
  left: var(--b-px);
  right: 0;
  bottom: 0;
  height: 1px;
  background: #eae7e2;
  transform: scaleY(0.5);
  transform-origin: 0 100%;
  pointer-events: none;
}
.b-account .bc-nowrap {
  flex: none;
  line-height: 1.5;
}
.b-account .b-avatar {
  min-height: max(76px, 156rpx);
  padding: 24rpx var(--b-px);
}
.b-account .b-nick-row {
  align-items: flex-start;
  min-height: max(54px, 114rpx);
  padding: 32rpx var(--b-px);
}
.b-account .b-nick-row.b-editing {
  align-items: center;
  padding: 13rpx var(--b-px);
}
.b-nick-view {
  flex: 1;
  min-width: 0;
  text-align: right;
  font-weight: 500;
  color: #1f1e1c;
  line-height: 1.5;
  overflow-wrap: anywhere;
}
.b-account .b-placeholder,
.b-account .b-muted {
  color: var(--care-muted);
  font-weight: 400;
}
.b-account .b-input {
  height: max(44px, 88rpx);
  font-size: max(16px, 30rpx);
  font-weight: 500;
  color: #1f1e1c;
  caret-color: var(--care-action);
}
.b-account .b-input-hold {
  position: fixed;
  top: 0;
  left: -200vw;
  width: 1px;
  height: 1px;
  min-height: 0;
  opacity: 0;
  pointer-events: none;
}
.b-nick-meta {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 16rpx;
  margin-top: -6rpx;
  padding: 0 var(--b-px) 18rpx;
  font-size: 12px;
}
.b-nick-meta .bc-bad {
  margin-right: auto;
}
.b-count {
  color: var(--care-muted);
  font-variant-numeric: tabular-nums;
}
.b-account .bc-val {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  font-size: max(14px, 28rpx);
  line-height: 1.4;
}
.b-account .b-arrow::after {
  content: '';
  flex: none;
  width: 12rpx;
  height: 12rpx;
  margin: 0 3rpx 0 12rpx;
  border-top: 3rpx solid #c2bdb6;
  border-right: 3rpx solid #c2bdb6;
  transform: rotate(45deg);
}
.b-account .b-center {
  justify-content: center;
  font-weight: 500;
}
.b-account .b-row-press {
  background: #f7f6f4;
}
.b-account .b-note {
  margin: 0;
  padding: 12rpx var(--b-px) 0;
  line-height: 1.55;
}
.b-account .b-group-title {
  padding: 26rpx var(--b-px) 10rpx;
}
.b-account .b-footer {
  box-shadow: none;
  border-top-color: #eceae6;
  padding: 20rpx var(--b-px) calc(20rpx + constant(safe-area-inset-bottom));
  padding: 20rpx var(--b-px) calc(20rpx + env(safe-area-inset-bottom, 0px));
}
.b-account .b-save {
  font-size: max(15px, 30rpx);
  user-select: none;
  box-shadow: 0 6rpx 16rpx rgba(233, 99, 34, 0.22);
  transition: transform 140ms cubic-bezier(0.23, 1, 0.32, 1), background-color 160ms ease-out, color 160ms ease-out, opacity 140ms ease-out;
}
.b-account .b-save-idle {
  background: #f2f1ef;
  color: #6e6a64;
  font-weight: 500;
  box-shadow: inset 0 0 0 1px #e8e6e2;
}
.b-account .b-save-press {
  transform: scale(0.985);
  opacity: 0.9;
}
@media (prefers-reduced-motion: reduce) {
  .b-account .b-save {
    transition: none;
  }
  .b-account .b-save-press {
    transform: none;
  }
}
@media (max-width: 340px) {
  .b-account {
    --b-px: 28rpx;
  }
}
/* #endif */
/* #ifndef PEIZHEN_PREVIEW */
.live-account-page {
  overflow-wrap: anywhere;
}
/* #endif */
</style>