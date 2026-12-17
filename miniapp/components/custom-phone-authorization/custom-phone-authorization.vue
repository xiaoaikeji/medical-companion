<script setup>
import { phoneAuthorizationOutcome } from '@/utils/phone-authorization.js'
defineProps({ label: { type: String, required: true }, disabled: Boolean })
const emit = defineEmits(['authorized', 'denied', 'failed'])
function receivePhone(event) {
  const outcome = phoneAuthorizationOutcome(event?.detail)
  if (outcome === 'authorized') emit('authorized', { code: event.detail.code })
  else emit(outcome)
}
</script>
<template>
  <view class="phone-trigger">
    <slot />
    <button class="phone-hit" :disabled="disabled" :aria-label="label" open-type="getPhoneNumber" @getphonenumber="receivePhone" />
  </view>
</template>
<style scoped>
.phone-trigger { position: relative; }
.phone-hit { position: absolute; inset: 0; width: 100%; height: 100%; padding: 0; margin: 0; opacity: 0; }
</style>
