<script setup>
import { selectPhoto } from '@/utils/native.js'
import { lab } from '@/store/local.js'
const props = defineProps({ images: { type: Array, required: true }, readonly: Boolean })
const emit = defineEmits(['update:images'])
const epoch = lab.epoch
let choosing = false
async function choose() {
  if (choosing || props.readonly) return
  choosing = true
  try {
    const path = await selectPhoto()
    if (path && epoch === lab.epoch && !props.readonly) emit('update:images', [...props.images, path])
  } finally {
    choosing = false
  }
}
function remove(i) {
  emit(
    'update:images',
    props.images.filter((_, n) => n !== i),
  )
}
function inspect(src) {
  if (lab.epoch === epoch) uni.previewImage({ current: src, urls: props.images })
}
</script>
<template>
  <view class="grid" v-if="images.length || !readonly">
    <view v-for="(path, i) in images" :key="i" class="tile"
      ><image mode="aspectFill" :lazy-load="true" :src="path" @tap="inspect(path)" />
      <view
        v-if="!readonly"
        class="remove"
        aria-role="button"
        :aria-label="'删除第' + (i + 1) + '张'"
        @tap.stop="remove(i)"
        >移除</view
      ></view
    >
    <view v-if="!readonly" class="add" @tap="choose">＋ 图片</view></view
  >
</template>
<style scoped>
.grid {
  display: flex;
  gap: 10px;
  flex-wrap: wrap;
  margin: 10px 0;
}
.add,
image,
.tile {
  width: 76px;
  min-height: 76px;
  box-sizing: border-box;
}
image {
  display: block;
  height: 76px;
  border-radius: 10px;
  background: #eef6f1;
}
.add,
.remove {
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 12px;
  color: var(--case-accent, #1a5a47);
}
.add {
  border: 1px dashed var(--case-edge, #9bb6a8);
  border-radius: 10px;
  height: 76px;
  background: var(--case-paper, #f5f9f6);
}
.remove {
  min-height: 44px;
}
.add:active,
.remove:active {
  opacity: 0.7;
}
</style>
