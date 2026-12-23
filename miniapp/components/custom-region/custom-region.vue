<script setup>
import { careIcons } from '@/config/care-icons.js'
import { region, regions, selectRegion, sheet } from '@/store/catalog.js'
import { ref, computed, watch } from 'vue'
defineProps({ panel: Boolean, second: Boolean, dark: Boolean })
const search = ref('')
const matches = computed(() => regions.value.filter(city => city.includes(search.value.trim())))
watch(sheet, visible => { if (visible) search.value = '' })
</script>

<template>
  <view v-if="!panel" class="city" :class="{ dark }" :aria-label="region || (regions.length ? '选择服务地区' : '暂无可预约地区')" :aria-role="regions.length > 1 ? 'button' : 'text'" @tap="sheet = regions.length > 1">
    <image v-if="!dark" class="art" :src="careIcons.pin" /><text class="name">{{ region ? region + (region.length === 2 ? '市' : '') : regions.length ? '选地区' : '未开放' }}</text>
    <text v-if="regions.length > 1" class="i">▾</text>
  </view>
  <template v-else-if="second">
    <custom-panel v-if="sheet" second title="选择服务地区" @close="sheet = false">
      <input v-model="search" class="bc-input" placeholder="搜索已开放的地区" />
      <view class="cp-grid second-grid">
        <view v-for="city in matches" :key="city" class="cp-i" hover-class="pressed"
          :class="{ act: city === region }" aria-role="button" @tap="selectRegion(city)">{{ city }}</view>
      </view>
      <view v-if="!matches.length" class="care-message">未找到已开放地区</view>
      <view class="bc-note">请按实际服务地点选择地区</view>
      <view class="bc-primary" @tap="sheet = false">取消</view>
    </custom-panel>
  </template>
  <view v-else class="overlay" :class="{ visible: sheet }" :aria-hidden="!sheet">
    <view class="mask" @touchmove.stop.prevent @tap="sheet = false" />
    <view class="cp-panel">
      <view class="grip" /><view class="cp-h"><text class="b">选择服务地区</text><view class="cp-x" hover-class="pressed" aria-role="button" aria-label="关闭" @tap="sheet = false">✕</view></view>
      <view class="cp-t">{{ region ? '当前服务地区 · ' + region : '请选择实际需要服务的地区' }}</view>
      <scroll-view scroll-y class="region-scroll">
        <view class="cp-grid">
          <view v-for="city in regions" :key="city" class="cp-i" hover-class="pressed" :class="{ act: city === region }" @tap="selectRegion(city)">{{ city }}</view>
        </view>
      </scroll-view>
    </view>
  </view>
</template>

<style scoped>
.city { position:relative; display:flex; align-items:center; color:#fff; font-size:13px; font-weight:500; white-space:nowrap; }
.city.dark { color:var(--care-muted); font-size:24rpx; }
.city .art { width:15px; height:15px; margin-right:3px; filter:brightness(0) invert(1); flex:none; }
.city .i { font-style:normal; font-size:11px; margin-left:2px; opacity:.85 }
.cp-panel .cp-h { display:flex; align-items:center; justify-content:center; position:relative; margin-bottom:6px }
.cp-panel .cp-h .b { font-size:17px; font-weight:650; color:var(--care-brand); }
.cp-panel .cp-x { position:absolute; right:0; font-size:14px; color:#93A69A;  }
.cp-panel .cp-t { font-size:12px; color:#63776d; text-align:center; margin:6px 0 18px; }
.cp-grid { display:flex; flex-wrap:wrap; gap:9px }
.cp-grid .cp-i { width:calc(25% - 7px); box-sizing:border-box; text-align:center; font-size:13px; color:#385747; background:var(--care-background); border:1px solid transparent; border-radius:10px; min-height:44px; padding:10px 3px; }
.cp-grid .cp-i.act { color:#fff; font-weight:700; background:var(--care-action); border-color:var(--care-gold) }
.city { height:44px; max-width:100%; }
.region-scroll { max-height:58vh; }
.name { min-width:0; overflow:hidden; text-overflow:ellipsis; }
.overlay,.mask { position:fixed; inset:0; z-index:20; }
.overlay { visibility:hidden; transition:visibility 0s .18s; }
.visible { visibility:visible; transition-delay:0s; }
.mask { background:rgba(10,35,27,.5); opacity:0; transition:opacity .18s; }
.cp-panel { position:fixed; bottom:0; left:0; right:0; z-index:21; background:white; border-radius:20px 20px 0 0; padding:16px 14px calc(24px + env(safe-area-inset-bottom)); box-shadow:0 -8px 30px rgba(18,61,48,.2); transform:translateY(110%); transition:transform .18s cubic-bezier(.32,.72,0,1); }
.visible .mask { opacity:1; transition-duration:.24s; }
.visible .cp-panel { transform:translateY(0); transition-duration:.24s; }
.cp-h .b { font-weight:700; }
.cp-panel .cp-x { right:-10px; width:44px; text-align:center; line-height:44px; }
.cp-grid .cp-i { overflow-wrap:anywhere; display:flex; align-items:center; justify-content:center; }
@media (prefers-reduced-motion: reduce) { .overlay,.mask,.cp-panel { transition:none; } }
.pressed { opacity:.68; }
.grip { width:32px; height:4px; border-radius:4px; background:#dce7df; margin:-6px auto 16px; }
.second-grid .cp-i { width:calc(33.333% - 6px); border-radius:10rpx; color:var(--care-text); }
.second-grid .cp-i.act { background:var(--care-tint); color:var(--care-link); border-color:#f6bf96; }
</style>
