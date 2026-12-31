<script setup>
import { computed, ref, watch } from 'vue'
const props = defineProps({ choosing: Boolean, region: String, regions: Array, provinces: Object, currentId: Number })
const emit = defineEmits(['confirm', 'cancel'])
const canChoose = computed(() => props.regions.length > 1)

// 预览沿用城市名，接口只以地区 ID 选中和提交。同名地区按已返回的上级路径区分。
const label = city => typeof city === 'string' ? city : city.name
const cityKey = city => typeof city === 'string' ? city : city.id
const groups = computed(() => {
  const options = new Map()
  for (const city of props.regions) {
    const name = (typeof city === 'string' ? props.provinces[city] : city.parent) || '其他地区'
    if (!options.has(name)) options.set(name, [])
    options.get(name).push(city)
  }
  return Array.from(options, ([name, cities]) => ({ name, cities }))
})
const grouped = computed(() => props.regions.some(city => typeof city === 'string' || city.parent))
const indices = ref([0, 0])
const moving = ref(false)
const cityList = computed(() => groups.value[indices.value[0]]?.cities || [])
const options = computed(() => cityList.value.map(city => ({ id: cityKey(city), name: label(city) })))
const selected = computed(() => cityList.value[indices.value[1]])
watch(() => props.choosing, visible => {
  moving.value = false
  if (!visible) return
  const current = city => cityKey(city) === (props.currentId ?? props.region)
  const row = Math.max(0, groups.value.findIndex(group => group.cities.some(current)))
  indices.value = [row, Math.max(0, groups.value[row]?.cities.findIndex(current) ?? 0)]
}, { immediate: true })
function roll({ detail }) {
  const [province, city] = grouped.value ? detail.value : [0, detail.value[0]]
  if (!props.choosing || !groups.value[province]) return
  indices.value = [province, province === indices.value[0] ? city : 0]
}
function confirm() {
  if (props.choosing && canChoose.value && !moving.value && selected.value) emit('confirm', cityKey(selected.value))
}
</script>

<template>
  <template v-if="choosing && canChoose">
    <view class="veil" @touchmove.stop.prevent @tap="emit('cancel')" />
    <view class="drawer" aria-role="dialog" aria-label="选择城市">
      <view class="close" aria-role="button" aria-label="取消" hover-class="press" @tap="emit('cancel')" />
      <view class="drawer-title">选择城市</view>
      <picker-view class="wheel" :value="grouped ? indices : [indices[1]]" indicator-style="height:48px" @change="roll"
        @pickstart="moving = true" @pickend="moving = false">
        <picker-view-column v-if="grouped">
          <view v-for="group in groups" :key="group.name" class="option"><text :class="{ long: group.name.length > 8 }">{{ group.name }}</text></view>
        </picker-view-column>
        <picker-view-column>
          <view v-for="city in options" :key="city.id" class="option">
            <text :class="{ long: city.name.length > 8 }">{{ city.name }}</text>
          </view>
        </picker-view-column>
      </picker-view>
      <button class="action confirm" :aria-disabled="moving" hover-class="press" @tap="confirm">确认</button>
    </view>
  </template>
</template>

<style scoped>
.action { min-height:44px; display:flex; align-items:center; justify-content:center; background:linear-gradient(108deg,#eb722a,#ef8035); color:white; border-radius:var(--care-button-radius, 999px); font-size:34rpx; width:69%; margin:60rpx auto 0; line-height:88rpx; }
.press { opacity:.72; }
.action[aria-disabled="true"].press { opacity:1; }
.action:not([aria-disabled="true"]) { transition:opacity 110ms cubic-bezier(.2,.8,.2,1),transform 110ms cubic-bezier(.2,.8,.2,1); }
.action:not([aria-disabled="true"]).press { transform:scale(.985); }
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
@media (prefers-reduced-motion:reduce) {
  .drawer { animation:none; }
  .action:not([aria-disabled="true"]) { transition:none; }
  .action:not([aria-disabled="true"]).press { transform:none; }
}
</style>
