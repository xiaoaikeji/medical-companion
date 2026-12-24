<script setup>
import { ref, watch } from 'vue'
const props = defineProps({
  src: String,
  disabled: Boolean,
  guest: Boolean,
  size: { type: String, default: '56px' },
})
const emit = defineEmits(['choose', 'login'])
const loaded = ref(false)
watch(
  () => props.src,
  () => {
    loaded.value = false
  },
)
function chosen(event) {
  const path = event.detail?.avatarUrl
  if (path && !props.disabled && !props.guest) emit('choose', path)
}
</script>
<template>
  <view class="account-avatar" :style="{ width: size, height: size }" @tap.stop>
    <view v-if="!loaded" class="silhouette" aria-hidden="true"
      ><view class="head" /><view class="shoulders"
    /></view>
    <image
      v-if="src"
      :key="src"
      class="photo"
      :style="{ opacity: loaded ? 1 : 0 }"
      mode="aspectFill"
      :src="src"
      @load="loaded = true"
      @error="loaded = false"
    />
    <button
      v-if="!guest"
      class="hit"
      open-type="chooseAvatar"
      aria-label="更换头像"
      :disabled="disabled"
      @chooseavatar="chosen"
    />
    <button v-else class="hit" aria-label="登录" @tap.stop="emit('login')" />
  </view>
</template>
<style scoped>
.account-avatar {
  position: relative;
  flex: none;
  border-radius: 50%;
  overflow: hidden;
  background: var(--avatar-bg, #e5f1eb);
  box-shadow: 0 0 0 2px #ffffff6b;
}
.photo,
.hit,
.silhouette {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
}
.hit {
  padding: 0;
  margin: 0;
  opacity: 0;
}
.silhouette {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
}
.head,
.shoulders {
  background: var(--avatar-ink, #287259);
}
.head {
  width: 30%;
  height: 30%;
  border-radius: 50%;
}
.shoulders {
  width: 56%;
  height: 25%;
  margin-top: 6%;
  border-radius: 50% 50% 14% 14% / 80% 80% 20% 20%;
}
</style>
