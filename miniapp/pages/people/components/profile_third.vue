<script setup>
import { reactive } from 'vue'
import { serviceDuration } from '@/utils/catalog.js'
import { formatTime } from '@/utils/format.js'

defineProps({
  person: { type: Object, required: true }, favorite: Boolean, saving: Boolean,
  region: String, changeable: Boolean, dates: Array, day: String, items: Array,
})
const emit = defineEmits(['favorite', 'region', 'day', 'book', 'others'])
const failed = reactive({})
</script>

<template>
  <view class="profile">
    <view class="card person">
      <view class="top">
        <image v-if="person.avatar && failed.face !== person.avatar" class="avatar" mode="aspectFill"
          :src="'/static/care/' + person.avatar + '.png'" :data-avatar="person.avatar"
          @error="failed.face = $event.currentTarget.dataset.avatar" />
        <view v-else class="avatar fallback">{{ person.name.slice(0, 1) }}</view>
        <view class="main">
          <view class="headline">
            <text class="name">{{ person.name }}</text>
            <text v-if="person.title" class="title">{{ person.title }}</text>
          </view>
          <view class="meta">
            <text v-if="person.exp">{{ person.exp }}</text>
            <text v-if="person.score" class="score"><text class="bc-star filled" aria-hidden="true" /> {{ person.score }}</text>
            <text v-else>暂无评价</text>
          </view>
        </view>
        <view class="favorite" :class="{ saved: favorite }" hover-class="pressed" aria-role="button" :aria-disabled="saving" @tap="emit('favorite')">
          <text class="bc-star" :class="{ filled: favorite }" aria-hidden="true" />{{ saving ? '处理中' : favorite ? '已收藏' : '收藏' }}
        </view>
      </view>
      <view v-if="person.intro" class="intro">{{ person.intro }}</view>
      <view class="tags"><text v-for="tag in person.tags" :key="tag">{{ tag }}</text></view>
    </view>
    <view class="card calendar">
      <view class="location" :aria-role="changeable ? 'button' : 'text'" @tap="changeable && emit('region')">
        <text class="heading">{{ dates.length ? '可约日期' : '服务地区' }}</text>
        <text class="place">{{ region }}{{ person.district }}{{ changeable ? '  ›' : '' }}</text>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <scroll-view scroll-x enhanced :show-scrollbar="false">
        <view class="dates">
          <view v-for="date in dates" :key="date" class="date" :class="{ selected: day === date }"
            aria-role="button" hover-class="pressed" @tap="emit('day', date)">{{ date || '全部' }}</view>
        </view>
      </scroll-view>
      <view class="note">按日期查看项目，预约时再选具体时段</view>
      <!-- #endif -->
    </view>
    <view class="card projects">
      <view class="heading">{{ dates.length ? '可预约项目' : '服务项目' }}</view>
      <view v-for="item in items" :key="item.id" class="item" aria-role="button" hover-class="pressed" @tap="emit('book', item)">
        <image v-if="item.photo && failed['item-' + item.id] !== item.photo" class="cover" mode="aspectFill"
          :src="item.photo" :data-avatar="item.photo" @error="failed['item-' + item.id] = $event.currentTarget.dataset.avatar" />
        <view v-else class="cover fallback">{{ item.name.slice(0, 1) }}</view>
        <view class="main">
          <view class="item-name">{{ item.name }}</view>
          <view class="meta"><text>{{ item.duration || serviceDuration(item) }}</text><text v-if="item.first">最早 {{ formatTime(item.first) }}</text></view>
          <view class="bottom">
            <text v-if="item.price != null && item.price !== ''" class="price">¥{{ item.price }}</text>
            <text class="book-now">{{ item.first ? '预约' : '详情' }}</text>
          </view>
        </view>
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="!items.length" class="empty">
        {{ day ? '该日期暂无可预约项目' : '暂无可预约项目' }}
        <view class="reset" aria-role="button" @tap="day ? emit('day', '') : emit('others')">{{ day ? '查看其他日期' : '重新选人' }}</view>
      </view>
      <!-- #endif -->
    </view>
  </view>
</template>

<style scoped>
.profile { padding:0 24rpx; line-height:1.5; color:#272d32; overflow-wrap:anywhere; }
.card { background:white; margin-bottom:var(--care-gutter, 24rpx); border-radius:18rpx; padding:26rpx; box-shadow:0 5rpx 20rpx #293a4208; }
.person { margin-top:12rpx; }
.top,.location,.item,.bottom,.headline,.tags,.meta,.dates { display:flex; align-items:center; gap:20rpx; }
.top,.item { align-items:flex-start; }
.avatar,.cover { flex:none; display:block; width:max(52px,118rpx); height:max(52px,118rpx); border-radius:50%; background:var(--care-tint, #e8f7f5); }
.cover { width:max(66px,158rpx); height:max(66px,158rpx); border-radius:14rpx; }
.fallback { display:flex; align-items:center; justify-content:center; font-size:40rpx; color:var(--care-link, #096a69); }
.main { min-width:0; flex:1; }
.headline,.tags,.meta,.bottom { flex-wrap:wrap; gap:6rpx 14rpx; }
.name { font-size:max(18px,36rpx); font-weight:650; }
.heading,.item-name { font-size:max(15px,30rpx); font-weight:600; }
.heading { flex:none; }
.title,.meta,.note,.empty,.tags text { font-size:max(12px,24rpx); color:#636d77; }
.title,.place,.reset { color:var(--care-link, #096a69); }
.meta { margin-top:6rpx; }
.score { color:#b65010; }
.favorite,.date,.reset { display:flex; align-items:center; justify-content:center; min-height:44px; flex:none; }
.favorite { gap:5rpx; color:var(--care-link, #096a69); font-size:max(12px,24rpx); position:relative; padding:0 16rpx; }
.favorite::before { content:''; position:absolute; inset:5px 0; border:1px solid #b2dedb; border-radius:40rpx; }
.saved { color:#b65010; }
.saved::before { border-color:#f3cfb2; }
.intro { margin-top:18rpx; font-size:max(13px,26rpx); line-height:1.6; color:#49535e; }
.tags { gap:10rpx; margin-top:16rpx; }
.tags text { color:var(--care-link, #096a69); background:var(--care-tint, #e8f7f5); border-radius:8rpx; padding:5rpx 14rpx; }
.calendar { padding-top:6rpx; }
.location { min-height:44px; justify-content:space-between; }
.place { min-width:0; text-align:right; font-size:max(13px,26rpx); }
.dates { gap:12rpx; white-space:nowrap; }
.date { min-width:92rpx; padding:0 16rpx; background:#f4f5f9; color:#49535e; border-radius:14rpx; font-size:max(13px,26rpx); }
.selected,.book-now { color:white; background:var(--care-action, #087772); }
.book-now { background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); }
.selected { font-weight:600; }
.note { margin-top:16rpx; }
.item { padding:24rpx 0; border-bottom:1px solid #eff1f4; }
.item:last-child { padding-bottom:0; border:0; }
.bottom { margin-top:10rpx; }
.price { color:var(--care-price, #bf4e1c); font-size:max(18px,36rpx); font-weight:650; font-variant-numeric:tabular-nums; }
.book-now { margin-left:auto; border-radius:var(--care-button-radius, 999px); padding:10rpx 32rpx; font-size:max(14px,28rpx); }
.empty { margin-top:24rpx; text-align:center; }
.pressed { opacity:.72; }
</style>
