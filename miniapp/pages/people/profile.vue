<script setup>
import { ref, computed } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import {ratings} from '@/utils/reviews.js'
import { active, team, go, records, saved, toggleSave, people, personItems } from '@/store/local.js'
import { openOrders } from '@/store/orders.js'
import { catalog, region, regions, sheet, openService } from '@/store/catalog.js'
import { bookingWindow, serviceDuration } from '@/utils/catalog.js'
import { now } from '@/mock/booking.js'
import { formatTime } from '@/utils/format.js'
const id = ref('')
onLoad((q) => {
  id.value = q.id
})
const person = computed(() => people.value.find((p) => p.id === id.value))
const choosing = ref(false)
const resting = computed(() => {
  const worker = team.find((p) => p.id === id.value)
  return catalog.value?.people.some((p) => p.id === id.value) && worker?.rest &&
    worker.user !== active.value && !worker.disabled && !worker.accountDisabled && !worker.deleted
})
function book(item) {
  choosing.value = false
  openService(item.id, id.value)
}
const reviews=computed(()=>ratings(records(),id.value))
const projects = computed(() =>
  personItems(id.value).map((item) => ({
    ...item,
    first: bookingWindow(item, region.value, catalog.value.days, now).earliest,
  }))
)
</script>
<template>
  <page-meta :page-style="sheet || (person && choosing) ? 'overflow:hidden' : ''" />
  <view class="care-page bc">
    <view class="care-header"><custom-page-header inverse back title="人员主页" /></view>
    <view v-if="person">
      <view class="bc-hero">
        <view class="bc-between"
          ><image :src="'/static/care/' + person.avatar + '.png'" class="face" />
          <view class="bc-grow"
            ><view class="bc-head">{{ person.name }}</view
            ><view class="bc-sub">{{ person.title }} · {{ person.score || '暂无评价' }}</view
            ><view class="bc-sub">{{ person.exp }}</view></view
          >
          <view class="save" aria-role="button" @tap="toggleSave('p:' + id)">
            <text class="bc-star" :class="{ filled: saved('p:' + id) }" aria-hidden="true" />
            {{ saved('p:' + id) ? '已收藏' : '收藏' }}
          </view> </view
        ><view class="bc-sub">{{ person.intro }}</view>
      </view>
      <view class="bc-card">
        <view class="bc-between"
          ><view class="bc-title">服务范围</view
          ><view class="area bc-link" @tap="sheet = regions.length > 1">{{ region }} {{regions.length > 1?'▾':''}}</view></view
        >
        <view class="bc-options"
          ><text class="bc-tag" v-for="t in person.tags" :key="t">{{ t }}</text></view
        >
        <view class="bc-note">可约日 · 今天及未来 {{ catalog.days }} 天内按项目查看可选时段</view>
      </view>
      <view class="bc-card"
        ><view class="bc-title">可预约项目</view>
        <view class="project bc-row" hover-class="bc-press" v-for="item in projects" :key="item.id" @tap="book(item)">
          <image v-if="item.photo" class="bc-icon" :src="item.photo" mode="aspectFill" />
          <view v-else class="bc-icon bc-empty-photo">暂无图片</view><view
            class="bc-grow"
            >{{ item.name
            }}<view class="bc-note">{{ serviceDuration(item) }} · 最早 {{ formatTime(item.first) }}</view></view
          >
          <text class="bc-money">¥{{ item.price }}</text
          ><text class="bc-link">预约 ›</text>
        </view>
      </view>
      <view class="bc-card"
        ><view class="bc-title">公开评价</view>
        <view v-for="r in reviews" :key="r.id" class="bc-case public-review">
          <view class="bc-between">{{r.name}}<text><text class="bc-star filled rating" />{{r.stars}} 星</text></view>
          <view v-if="r.text" class="bc-note">{{r.text}}</view>
          <custom-case-images :images="r.images" readonly/>
        </view><view v-if="!reviews.length" class="bc-note">暂无评价</view></view>
      <view class="bc-bar">
        <view class="support">
          <custom-consultation><view class="bc-line consult">咨询客服</view></custom-consultation>
        </view>
        <view class="bc-link others" hover-class="bc-press" @tap="go('people/index')">换人</view>
        <view class="bc-primary bc-grow reserve" hover-class="bc-press"
          @tap="projects.length === 1 ? book(projects[0]) : choosing = true">预约服务</view>
      </view>
      <custom-panel v-if="choosing" title="选择预约项目" @close="choosing = false">
        <view class="bc-row book" hover-class="bc-press" v-for="item in projects" :key="item.id" @tap="book(item)">
          <view class="bc-grow">{{ item.name }}<view class="bc-note">{{ person.name }} · {{ serviceDuration(item) }}</view></view>
          <text class="bc-link">¥{{ item.price }} ›</text>
        </view>
      </custom-panel>
    </view>
    <custom-page-status v-else-if="!regions.length" kind="empty" theme-class="care-state" title="暂无可预约地区" primary="我的订单" @primary="openOrders('全部')" />
    <custom-page-status
      v-else
      kind="empty"
      theme-class="care-state"
      :title="resting ? '人员休息中，暂不接新单' : '当前地区不可约'"
      :description="resting ? '可选择其他服务人员，或稍后再来查看' : regions.length > 1 ? '请更换地区或重新选择服务人员' : '请重新选择服务人员'"
      primary="重新选人"
      :secondary="!resting && regions.length > 1 ? '切换地区' : ''"
      @primary="go('people/index', {}, true)"
      @secondary="sheet = regions.length > 1"
    />
    <custom-region v-if="regions.length > 1" panel />
  </view>
</template>
<style scoped>
.support { flex: none; width: 92px; }
.others { flex: none; padding: 12px 8px; font-size: 14px; }
.consult { padding: 9px 12px; }
.reserve { padding-inline: 10px; white-space: nowrap; }

.face {
  width: 76px;
  height: 76px;
  border-radius: 50%;
  border: 2px solid #fff9;
}
.save {
  display: flex;
  align-items: center;
  gap: 4px;
  padding: 12px 0;
  color: #ffdf9e;
}
.area {
  padding: 8px;
}
</style>
