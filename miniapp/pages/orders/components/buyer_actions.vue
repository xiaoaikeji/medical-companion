<script setup>
defineProps({ state: { type: Object, required: true } })
const emit = defineEmits(['begin', 'dismiss', 'pick', 'write', 'submit', 'check'])
</script>

<template>
  <view v-if="state.canCancel || state.canConfirm || state.notice" class="bc-card">
    <view v-if="state.notice" class="bc-note" role="status">{{ state.notice }}</view>
    <view v-if="state.canCheck" class="action bc-line" role="button" @tap="emit('check')">核对原订单</view>
    <view v-if="state.canConfirm" class="bc-note">请在服务实际完成后确认。</view>
    <view v-if="state.canConfirm" class="action bc-primary" role="button" @tap="emit('begin', 'confirm')">确认服务完成</view>
    <view v-if="state.canCancel" class="action bc-line" role="button" @tap="emit('begin', 'cancel')">取消订单</view>
  </view>
  <custom-panel v-if="state.panel" sensitive :title="state.panel === 'cancel' ? '取消订单' : '确认服务完成'"
    @close="emit('dismiss')">
    <template v-if="state.panel === 'cancel'">
      <view class="bc-note">取消不代表已退款，退款情况请以订单的退款状态为准。</view>
      <view class="bc-options">
        <view v-for="item in state.reasons" :key="item.value" class="bc-chip" :class="{ 'bc-on': item.value === state.reason }"
          role="button" @tap="emit('pick', item.value)">{{ item.label }}</view>
      </view>
      <input class="bc-input" placeholder="补充说明（选填）" :value="state.note" maxlength="300" :cursor-spacing="90"
        @input="emit('write', $event.detail.value)" />
      <view v-if="state.error" class="bc-alert" role="alert">{{ state.error }}</view>
      <view class="action bc-primary" role="button" @tap="emit('submit')">确认取消订单</view>
    </template>
    <template v-else>
      <view class="bc-note">请确认本次服务已经实际完成。这是完成确认，不是同意提前结束服务。</view>
      <view class="action bc-primary" role="button" @tap="emit('submit')">确认已实际完成</view>
    </template>
  </custom-panel>
</template>

<style scoped>
.action { box-sizing:border-box; min-height:44px; margin-top:12px; display:flex; align-items:center; justify-content:center; }
.bc-chip { min-height:44px; box-sizing:border-box; }
.bc-input { min-height:44px; box-sizing:border-box; margin-top:12px; }
.bc-alert { margin-top:12px; }
</style>
