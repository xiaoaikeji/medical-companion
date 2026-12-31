<script setup>
defineProps({ inset: Boolean, items: { type: Array, required: true } })
</script>

<template>
  <swiper class="carousel" :class="{ inset }" :interval="5000" indicator-active-color="#fff" :indicator-dots="items.length > 1" :autoplay="items.length > 1" :circular="items.length > 1">
    <swiper-item v-for="item in items" :key="item.id">
      <custom-page-link :link="item">
        <image class="cover" :src="item.image_url" mode="aspectFill" :aria-label="item.name" />
      </custom-page-link>
    </swiper-item>
  </swiper>
</template>

<style scoped>
/* 与后台上传建议的 1412 × 448 同比例，三种外观共用素材。 */
.carousel { height: auto; aspect-ratio: 1412 / 448; margin: var(--care-gutter, 24rpx); overflow: hidden; border-radius: 24rpx; }
.inset { position: relative; z-index: 2; margin: var(--care-gutter, 12px) 0 0; border-radius: 11px; }
.cover { display: block; width: 100%; height: 100%; }
</style>
