<script setup>
import { computed, ref } from 'vue'
import { privatePage, user, toggleSave, go, people, toast } from '@/store/local.js'
import { catalog, openService, region } from '@/store/catalog.js'
import { services } from '@/mock/services.js'
import { staff } from '@/mock/home.js'
import { availability } from '@/utils/catalog.js'
const valid = privatePage()
const group = ref('s')
const rows = computed(() =>
  valid.value
    ? user.value.saved
        .filter((k) => k.startsWith(group.value + ':'))
        .map((key) => {
          const id = key.slice(2)
          const service = group.value === 's'
          const item = (service ? services : staff).find((p) => p.id === id)
          const disabled = service
            ? availability(
                catalog.value?.items.find((s) => s.id === id),
                region.value,
                catalog.value?.days
              )
            : !people.value.some((p) => p.id === id)
          return {
            key,
            id,
            name: item?.name || '已失效',
            photo: item?.photo || '/static/care/' + item?.avatar + '.png',
            disabled,
          }
        })
    : []
)
function visit(r) {
  if (r.disabled) return toast('当前地区或项目不可约')
  if (group.value === 's') openService(r.id)
  else go('people/profile', { id: r.id })
}
</script>
<template>
  <view v-if="valid" class="care-page bc">
    <view class="care-header"><custom-page-header inverse back title="我的收藏" /></view>
    <view class="bc-options bc-spaced"
      ><view class="bc-chip services" :class="{ 'bc-on': group === 's' }" @tap="group = 's'">服务项目</view
      ><view class="bc-chip people" :class="{ 'bc-on': group === 'p' }" @tap="group = 'p'">服务人员</view></view
    >
    <view class="bc-card bc-between" v-for="r in rows" :key="r.key" @tap="visit(r)"
      ><image class="bc-icon" mode="aspectFill" :src="r.photo" /><view class="bc-grow"
        >{{ r.name }}<view class="bc-note">{{ r.disabled ? '当前不可约' : region + ' · 查看详情 ›' }}</view></view
      ><view class="bc-chip remove" @tap.stop="toggleSave(r.key)">取消收藏</view></view
    >
    <custom-page-status
      v-if="!rows.length"
      theme-class="care-state"
      kind="empty"
      title="暂无收藏"
      description="在项目详情或人员主页点星标即可收藏"
    />
  </view>
</template>
