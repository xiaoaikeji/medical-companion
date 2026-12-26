<script setup>
import { computed, ref, watch } from 'vue'
const props = defineProps({ choosing: Boolean, region: String, regions: Array, provinces: Object })
const emit = defineEmits(['confirm', 'cancel'])
const canChoose = computed(() => props.regions.length > 1)

// 滚动只改弹层草稿，确认时按当前开放的城市名交还原选区动作。
const groups = computed(() => {
  const options = new Map()
  for (const city of props.regions) {
    const name = props.provinces[city] || '其他地区'
    if (!options.has(name)) options.set(name, [])
    options.get(name).push(city)
  }
  return Array.from(options, ([name, cities]) => ({ name, cities }))
})
const indices = ref([0, 0])
const moving = ref(false)
const cityList = computed(() => groups.value[indices.value[0]]?.cities || [])
const selected = computed(() => cityList.value[indices.value[1]])
watch(() => props.choosing, visible => {
  moving.value = false
  if (!visible) return
  const row = Math.max(0, groups.value.findIndex(group => group.cities.includes(props.region)))
  indices.value = [row, Math.max(0, groups.value[row]?.cities.indexOf(props.region) ?? 0)]
}, { immediate: true })
function roll({ detail }) {
  const [province, city] = detail.value
  if (!props.choosing || !groups.value[province]) return
  indices.value = [province, province === indices.value[0] ? city : 0]
}
function confirm() {
  if (props.choosing && canChoose.value && !moving.value && selected.value) emit('confirm', selected.value)
}
</script>

<template>
  <template v-if="choosing && canChoose">
    <view class="veil" @touchmove.stop.prevent @tap="emit('cancel')" />
    <view class="drawer" aria-role="dialog" aria-label="选择城市">
      <view class="close" aria-role="button" aria-label="取消" hover-class="press" @tap="emit('cancel')" />
      <view class="drawer-title">选择城市</view>
      <picker-view class="wheel" :value="indices" indicator-style="height:48px" @change="roll"
        @pickstart="moving = true" @pickend="moving = false">
        <picker-view-column>
          <view v-for="group in groups" :key="group.name" class="option">{{ group.name }}</view>
        </picker-view-column>
        <picker-view-column>
          <view v-for="city in cityList" :key="city" class="option">
            <text :class="{ long: city.length > 8 }">{{ city }}</text>
          </view>
        </picker-view-column>
      </picker-view>
      <button class="action confirm" :aria-disabled="moving" hover-class="press" @tap="confirm">确认</button>
    </view>
  </template>
</template>

<style scoped>
.action { min-height:44px; display:flex; align-items:center; justify-content:center; background:linear-gradient(108deg,#eb722a,#ef8035); color:white; border-radius:99rpx; font-size:34rpx; width:69%; margin:60rpx auto 0; line-height:88rpx; }
.press { opacity:.72; }
.veil,.drawer { position:fixed; left:0; right:0; bottom:0; z-index:12; }
.veil { top:0; background:rgba(0,0,0,.55); }
.drawer { background:white; height:64vh; border-radius:42rpx 42rpx 0 0; display:flex; flex-direction:column; color:#303337; box-sizing:border-box; padding:70rpx 0 max(22rpx,env(safe-area-inset-bottom)); animation:up .21s ease-out; }
.drawer-title { font-size:48rpx; font-weight:650; padding:0 40rpx; }
.close { position:absolute; top:20rpx; right:20rpx; width:44px; height:44px; display:flex; align-items:center; justify-content:center; }
.close::before,.close::after { content:''; position:absolute; width:36rpx; height:1.5px; background:#303337; transform:rotate(45deg); }
.close::after { transform:rotate(-45deg); }
.wheel { flex:1; min-height:0; width:100%; }
.option { display:flex; justify-content:center; align-items:center; text-align:center; padding:0 12rpx; font-size:min(18px,34rpx); line-height:1.25; }
.option .long { max-width:7em; overflow-wrap:anywhere; font-size:min(16px,32rpx); }
.confirm { width:95%; margin:16rpx auto 0; font-size:30rpx; font-weight:600; }
.confirm::after { border:0; }
@keyframes up { from { transform:translateY(100%); } }
@media (prefers-reduced-motion:reduce) { .drawer { animation:none; } }
</style>
