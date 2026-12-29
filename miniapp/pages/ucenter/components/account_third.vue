<script setup>
defineProps({
  avatar: String, name: String, phoneTail: String, review: String,
  saving: Boolean, binding: Boolean, family: Boolean,
})
const emit = defineEmits([
  'choose', 'edit', 'review', 'authorized', 'denied', 'failed', 'family', 'leave', 'closure', 'save',
])
</script>

<template>
  <view class="account-page">
    <view class="bc-card">
      <view class="avatar-row">
        <custom-account-avatar :src="avatar" :disabled="saving" @choose="emit('choose', $event)" />
        <view class="bc-grow">
          <view class="card-title">个人资料</view>
          <view class="hint">点击头像可更换</view>
        </view>
      </view>
      <view class="field-block">
        <label class="nick-label" for="account-nickname">昵称</label>
        <input id="account-nickname" class="nick-input" type="nickname" maxlength="100" :value="name" :disabled="saving"
          placeholder="选择或填写昵称" @input="emit('edit', $event.detail.value)"
          @nicknamereview="emit('review', $event.detail)" />
      </view>
      <view v-if="review" class="bc-note bc-bad">{{ review }}</view>
      <view class="bc-primary" :class="{ 'bc-muted': saving }" aria-role="button" @tap="emit('save')">
        {{ saving ? '正在保存…' : '保存资料' }}
      </view>
    </view>

    <view class="bc-card">
      <custom-phone-authorization label="验证账号手机" :disabled="binding"
        @authorized="emit('authorized', $event)" @denied="emit('denied')" @failed="emit('failed')">
        <view class="bc-between item">
          <text class="bc-nowrap">账号手机</text>
          <text class="bc-link">{{ binding ? '正在验证…' : phoneTail ? '尾号 ' + phoneTail + ' · 更换 ›' : '去验证 ›' }}</text>
        </view>
      </custom-phone-authorization>
      <view class="hint">验证账号不会修改档案和订单中的联系电话。</view>
      <view v-if="family" class="bc-between item family" aria-role="button" hover-class="bc-press" @tap="emit('family')">
        <text>家庭档案</text><text class="bc-link">管理档案 ›</text>
      </view>
    </view>
    <view class="bc-card logout" aria-role="button" hover-class="bc-press" @tap="emit('leave')">退出登录</view>
    <view class="bc-card">
      <view class="bc-between item" hover-class="bc-press" aria-role="button" @tap="emit('closure')">
        <text class="bc-bad">注销账号</text><text class="hint">查看注销条件 ›</text>
      </view>
      <view class="hint">注销后，用户和服务人员身份将同时失效。</view>
    </view>
  </view>
</template>

<style scoped>
.account-page { padding-bottom:calc(24rpx + env(safe-area-inset-bottom)); }
.avatar-row { display:flex; align-items:center; gap:24rpx; }
.card-title { font-size:17px; font-weight:650; margin-bottom:4px; }
.hint { font-size:13px; color:var(--care-muted); line-height:1.55; }
.field-block { display:flex; flex-direction:column; align-items:stretch; margin:28rpx 0; }
.nick-label { font-size:14px; font-weight:500; }
.nick-input { display:block; box-sizing:border-box; width:100%; min-width:0; background:#f3f6f8; height:44px; border-radius:16rpx; padding:0 24rpx; margin-top:14rpx; font-size:16px; }
.item { min-height:44px; font-size:15px; font-weight:500; }
.family { border-top:1px solid var(--care-border); margin-top:22rpx; padding-top:12rpx; }
.logout { text-align:center; font-weight:600; font-size:15px; }
</style>
