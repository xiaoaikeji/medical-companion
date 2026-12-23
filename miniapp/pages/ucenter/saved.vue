<script setup>
import { computed, ref } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import { secondAppearance } from '@/store/appearance.js'
import { privatePage, user, toggleSave, go, people, toast, refreshPeople } from '@/store/local.js'
import { catalog, openService, region, regions, sheet, error, refreshCatalog, serviceFocus } from '@/store/catalog.js'
import { availability, serviceDuration } from '@/utils/catalog.js'

const valid = privatePage()
const group = ref('s')
const failed = ref({})
onShow(refreshPeople)
const rows = computed(() => {
  if (!valid.value || !catalog.value) return []
  const service = group.value === 's'
  return user.value.saved.filter(key => key.startsWith(group.value + ':')).map(key => {
    const id = key.slice(2)
    const item = (service ? catalog.value.items : catalog.value.people).find(p => p.id === id)
    const person = !service && people.value.find(p => p.id === id)
    const reason = service ? availability(item, region.value, catalog.value.days)
      : !person ? '当前地区暂不可约' : ''
    return {
      id, key, reason, name: item?.name || (service ? '项目已下架' : '服务人员暂不可用'),
      photo: service ? item?.photo : item?.avatar && '/static/care/' + item.avatar + '.png',
      info: service ? item && serviceDuration(item) : item?.title,
      price: service ? item?.price : person?.price,
    }
  })
})
function browse() {
  if (group.value === 'p') return go('people/index')
  serviceFocus.value = null
  uni.switchTab({ url: '/pages/service/index' })
}
function visit(row) {
  if (!valid.value) return
  if (!region.value) return toast('请先选择服务地区')
  if (group.value === 's') openService(row.id)
  else go('people/profile', { id: row.id })
}
</script>
<template>
  <page-meta :page-style="sheet ? 'overflow:hidden' : ''" />
  <view v-if="valid" class="care-page bc" :class="{ 'care-second': secondAppearance }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance" back title="我的收藏" />
      <view v-if="secondAppearance" class="tabs">
        <view class="services" :class="{ selected: group === 's' }" @tap="group = 's'">服务项目</view>
        <view class="people" :class="{ selected: group === 'p' }" @tap="group = 'p'">服务人员</view>
      </view>
    </view>
    <view v-if="!secondAppearance" class="bc-options bc-spaced">
      <view class="bc-chip services" :class="{ 'bc-on': group === 's' }" @tap="group = 's'">服务项目</view>
      <view class="bc-chip people" :class="{ 'bc-on': group === 'p' }" @tap="group = 'p'">服务人员</view>
    </view>
    <view v-else class="location"><custom-region dark /><text>按当前地区查看可约情况</text></view>
    <custom-page-status v-if="error" kind="error" theme-class="care-state" title="收藏加载失败"
      primary="重新加载" @primary="refreshCatalog" />
    <custom-page-status v-else-if="!catalog" kind="loading" theme-class="care-state" title="正在读取收藏…" />
    <view v-else-if="rows.length">
      <view class="bc-card bc-between row" v-for="r in rows" :key="r.key" hover-class="bc-press" @tap="visit(r)">
        <image v-if="r.photo && !failed[r.key]" class="bc-icon" mode="aspectFill" :src="r.photo" @error="failed[r.key] = true" />
        <view v-else class="bc-icon bc-empty-photo">{{ group === 'p' ? r.name.slice(0,1) : '暂无图片' }}</view>
        <view class="bc-grow">
          <view class="name">{{ r.name }}</view>
          <view class="bc-note">{{ r.reason || (secondAppearance ? r.info : region + ' · 查看详情 ›') }}</view>
          <view v-if="secondAppearance && !r.reason" class="price">¥{{ r.price.toFixed(2) }}<text>/次{{ group === 'p' ? '起' : '' }}</text></view>
        </view>
        <view class="bc-chip remove" aria-role="button" @tap.stop="valid && toggleSave(r.key)">取消收藏</view>
      </view>
    </view>
    <custom-page-status v-else theme-class="care-state" kind="empty" title="暂无收藏"
      description="在项目详情或人员主页点星标即可收藏"
      :primary="secondAppearance ? (group === 'p' ? '去选人员' : '去选服务') : ''" @primary="browse" />
    <custom-region v-if="regions.length > 1" :second="secondAppearance" panel />
  </view>
</template>
<style scoped>
.tabs { background:var(--care-brand); display:flex; padding-top:12rpx; }
.tabs view { flex:1; text-align:center; line-height:44px; font-size:28rpx; color:white; border-radius:12rpx 12rpx 0 0; }
.tabs .selected { color:var(--care-link); background:white; position:relative; font-weight:650; }
.selected::after { content:''; width:44rpx; height:5rpx; position:absolute; left:50%; bottom:0; transform:translateX(-50%); background:var(--care-brand); }
.location { display:flex; align-items:center; justify-content:space-between; padding:0 24rpx; background:white; font-size:23rpx; color:var(--care-muted); }
.location text { flex:none; }
.care-second .row { gap:20rpx; padding:22rpx; }
.care-second .bc-icon { width:144rpx; height:144rpx; flex:none; border-radius:9rpx; }
.care-second .name { font-weight:600; font-size:29rpx; overflow-wrap:anywhere; }
.care-second .remove { display:flex; min-height:44px; align-items:center; color:var(--care-link); flex:none; background:none; font-size:24rpx; padding:0; }
.price { margin-top:6rpx; color:var(--care-price); font-weight:600; font-size:32rpx; }
.price text { font-weight:400; font-size:22rpx; }
</style>
