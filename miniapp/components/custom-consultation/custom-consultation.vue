<script setup>
import { computed } from 'vue'
import { contact, configurationStatus } from '@/store/app-configuration.js'
import { signedIn } from '@/store/session.js'
import { openEnterpriseChat } from '@/utils/consultation.js'
import { checkAppAccess } from '@/utils/app-access.js'

defineOptions({ options: { virtualHost: true } })
defineProps({ label: { type: String, default: '在线客服' } })
const ready = computed(() => ['ready', 'demo'].includes(configurationStatus.value))
const loginRequired = computed(() => contact.value.consult_requires_login && !signedIn.value)
const native = computed(() => ready.value && !loginRequired.value && !contact.value.consult_url)
function open() {
  if (!ready.value) {
    checkAppAccess()
    return uni.showToast({ title: '正在读取客服配置，请稍后再点', icon: 'none' })
  }
  if (loginRequired.value) return uni.navigateTo({ url: '/pages/ucenter/login?target=consultation' })
  openEnterpriseChat()
}
</script>

<template>
  <button v-if="native" class="consult" open-type="contact" hover-class="none" :aria-label="label"><slot>{{ label }}</slot></button>
  <button v-else class="consult" hover-class="none" :aria-label="label" @tap="open"><slot>{{ label }}</slot></button>
</template>

<style scoped>
.consult { display: block; box-sizing: border-box; width: 100%; margin: 0; padding: 0; border: 0; color: inherit; background: transparent; font-size: inherit; line-height: inherit; text-align: inherit; }
.consult::after { border: 0; }
</style>
