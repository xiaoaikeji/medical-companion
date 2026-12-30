<script setup>
defineProps({ items: { type: Array, required: true } })
</script>

<template>
  <swiper class="carousel" :indicator-dots="items.length > 1" :autoplay="items.length > 1" :circular="items.length > 1">
    <swiper-item v-for="item in items" :key="item.id">
      <custom-page-link :link="item">
        <image class="cover" :src="item.image_url" mode="aspectFill" :aria-label="item.name" />
      </custom-page-link>
    </swiper-item>
  </swiper>
</template>

<style scoped>
.carousel { height: 264rpx; margin: 16rpx 24rpx; overflow: hidden; border-radius: 24rpx; }
.cover { display: block; width: 100%; height: 100%; }
</style>
