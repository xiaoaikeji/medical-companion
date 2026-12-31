<script setup>
import { ref, computed, watch, nextTick } from 'vue'
import ProfileThird from './components/profile_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { serviceDuration } from '@/utils/catalog.js'
import { formatTime } from '@/utils/format.js'
const failed = ref({})
const choosing = ref(false)
// #ifdef PEIZHEN_PREVIEW
const status = null
import { onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { cityProvinces } from '@/mock/catalog.js'
import { ratings } from '@/utils/reviews.js'
import { active, bookingTeam, go, records, saved, toggleSave, people, personItems, refreshPeople, back, toast } from '@/store/local.js'
import { openOrders } from '@/store/orders.js'
import { catalog, region, regions, sheet, selectRegion, openService, error, refreshCatalog } from '@/store/catalog.js'
const id = ref('')
onLoad(q => { id.value = q.id })
onShow(refreshPeople)
const person = computed(() => people.value.find(p => p.id === id.value))
const resting = computed(() => {
  const worker = bookingTeam.value.find(p => p.id === id.value)
  return catalog.value?.people.some(p => p.id === id.value) && worker?.rest &&
    worker.user !== active.value && !worker.disabled && !worker.accountDisabled && !worker.deleted
})
const reviews = computed(() => ratings(records(), id.value))
const day = ref('')
const dateKey = t => formatTime(t).slice(0, 5).replace('-', '/')
const projects = computed(() => personItems(id.value))
const dates = computed(() => ['', ...new Set(projects.value.flatMap(s => s.dates).sort((a, b) => a - b).map(dateKey))])
const shown = computed(() => projects.value.map(s => ({
  ...s, first: s.dates.find(t => !day.value || dateKey(t) === day.value),
})).filter(s => s.first))
watch(region, () => { day.value = ''; choosing.value = false })
let viewed = false
let closed = false
onUnload(() => { closed = true })
watch([person, error], async () => {
  if (!person.value || error.value) return
  await nextTick()
  if (!closed && !viewed && person.value && !error.value) {
    viewed = true
    console.info('本地人员主页浏览', id.value)
  }
})
function others() {
  const stack = getCurrentPages()
  if (stack[stack.length - 2]?.route === 'pages/people/index') return back()
  go('people/index', {}, true)
}
function book(item) {
  choosing.value = false
  refreshPeople()
  if (!shown.value.some(s => s.id === item.id)) return toast('可约时间已变化，请重新选择')
  openService(item.id, id.value)
}
const location = null
const isFavorite = computed(() => saved('p:' + id.value))
const saving = false
const picture = null
const projectTitle = '可预约项目'
const viewService = book
function selectDay(value) { day.value = value }
function favorite() { toggleSave('p:' + id.value) }
function openAreas() { sheet.value = regions.value.length > 1 }
function closeAreas() { sheet.value = false }
function selectArea(value) { if (sheet.value) selectRegion(value) }
// #endif
// #ifndef PEIZHEN_PREVIEW
import { usePublicProfile } from './public-profile.js'
const { location, status, sheet, region, regions, openAreas, closeAreas, selectArea, reload, person, reviews,
  more, nextReviews, error, loading, favorite, saving, showPhoto, closePhoto, picture, viewService, others } = usePublicProfile()
const cityProvinces = null
const isFavorite = computed(() => !!person.value?.favorite)
const shown = computed(() => person.value?.items || [])
const dates = []
function selectDay() {}
const day = ''
const projectTitle = '服务项目'
watch(person, () => { choosing.value = false })
function inspect(item) {
  choosing.value = false
  viewService(item)
}
// #endif
</script>
<template>
  <page-meta :page-style="sheet || picture || (person && choosing) ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="{ 'care-empty-screen': !!status, 'care-safe-end': !!status, 'care-second': secondAppearance, 'profile-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="人员主页" /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-page-status v-if="error" theme-class="care-state" kind="error" title="人员资料加载失败" primary="重试" @primary="refreshCatalog" />
    <custom-page-status v-else-if="!catalog" theme-class="care-state" kind="loading" title="正在核对可约项目…" />
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-page-status v-if="status" fill class="care-empty-panel" theme-class="care-state" :kind="status.kind" :title="status.title"
      :primary="status.action || ''" @primary="reload" :secondary="person == null && status.kind === 'empty' && regions.length > 1 && region ? '切换地区' : ''" @secondary="openAreas" />
    <!-- #endif -->
    <view v-else-if="person">
      <profile-third v-if="thirdAppearance" :person="person" :favorite="isFavorite" :saving="saving"
        :region="region" :changeable="regions.length > 1" :dates="dates" :day="day" :items="shown"
        @favorite="favorite" @region="openAreas"
        @day="selectDay" @book="viewService" @others="others" />
      <template v-else-if="secondAppearance">
        <view class="sunrise">
          <view class="identity">
            <image v-if="person.avatar && !failed.face" class="photo" mode="aspectFill"
              :src="'/static/care/' + person.avatar + '.png'" @error="failed.face = true" />
            <view v-else class="photo bc-empty-photo">{{ person.name.slice(0,1) }}</view>
            <view class="bc-grow">
              <view class="full-name">{{ person.name }}</view>
              <view class="career">{{ person.title }}</view>
              <view v-if="person.exp" class="career">{{ person.exp }}</view>
            </view>
            <view class="save" aria-role="button" hover-class="bc-press" :aria-disabled="saving" @tap="favorite">
              <text class="bc-star" :class="{ filled: isFavorite }" />{{ saving ? '处理中' : isFavorite ? '已收藏' : '收藏' }}
            </view>
          </view>
          <view v-if="person.intro" class="profile-copy">{{ person.intro }}</view>
          <view class="skills"><text v-for="t in person.tags" :key="t">{{ t }}</text></view>
        </view>
        <view class="bc-card calendar">
          <view class="bc-between"><view class="heading">{{ dates.length ? '可约日期' : '服务地区' }}</view>
            <view class="area bc-link" @tap="openAreas">{{ region }}{{ person.district }} {{ regions.length > 1 ? '▾' : '' }}</view>
          </view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <scroll-view scroll-x enhanced :show-scrollbar="false">
            <view class="date-list"><view v-for="date in dates" :key="date" class="day" :class="{ picked: date === day }"
              aria-role="button" @tap="day = date">{{ date || '全部' }}</view></view>
          </scroll-view>
          <view class="bc-note">按日期查看项目，预约时再选具体时段</view>
          <!-- #endif -->
        </view>
      </template>
      <template v-else>
      <view class="bc-hero">
        <view class="bc-between"
          ><view v-if="!person.avatar || failed.face" class="face bc-empty-photo">{{ person.name.slice(0,1) }}</view><image v-else @error="failed.face = true" :src="'/static/care/' + person.avatar + '.png'" class="face" />
          <view class="bc-grow"
            ><view class="bc-head">{{ person.name }}</view
            ><view class="bc-sub">{{ person.title ? person.title + ' · ' : '' }}{{ person.score || '暂无评价' }}</view
            ><view v-if="person.exp" class="bc-sub">{{ person.exp }}</view></view
          >
          <view class="save" aria-role="button" :aria-disabled="saving" @tap="favorite">
            <text class="bc-star" :class="{ filled: isFavorite }" aria-hidden="true" />
            {{ saving ? '处理中' : isFavorite ? '已收藏' : '收藏' }}
          </view> </view
        ><view class="bc-sub">{{ person.intro }}</view>
      </view>
      <view class="bc-card">
        <view class="bc-between"
          ><view class="bc-title">服务范围</view
          ><view class="area bc-link" @tap="openAreas">{{ region }} {{regions.length > 1?'▾':''}}</view></view
        >
        <view class="bc-options"
          ><text class="bc-tag" v-for="t in person.tags" :key="t">{{ t }}</text></view
        >
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="bc-note">可约日 · 今天及未来 {{ catalog.days }} 天内按项目查看可选时段</view>
        <!-- #endif -->
      </view>
      </template>
      <view v-if="!thirdAppearance" class="bc-card projects"><view class="bc-title">{{ projectTitle }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="!shown.length" class="bc-link area" @tap="day = ''">当日暂无可约项目，查看其他日期 ›</view>
        <!-- #endif -->
        <view class="project bc-row" hover-class="bc-press" v-for="item in shown" :key="item.id" @tap="viewService(item)">
          <image v-if="item.photo && !failed[item.id]" @error="failed[item.id] = true" class="bc-icon" :src="item.photo" mode="aspectFill" />
          <view v-else class="bc-icon bc-empty-photo fallback">{{ item.name.slice(0,1) }}</view><view
            class="bc-grow"
            >{{ item.name
            }}<view class="bc-note">{{ item.duration || serviceDuration(item) }}<text v-if="item.first"> · 最早 {{ formatTime(item.first) }}</text></view></view
          >
          <text class="bc-money">¥{{ item.price }}</text
          ><text class="bc-link">{{ item.first ? '预约' : '详情' }} ›</text>
        </view>
      </view>
      <view class="bc-card"
        ><view class="bc-title">公开评价{{ secondAppearance && person.score ? ' · ' + person.score : '' }}</view>
        <view v-for="r in reviews" :key="r.id" class="bc-case public-review">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view class="bc-between">{{r.name}}<text><text class="bc-star filled rating" />{{r.stars}} 星</text></view>
          <view v-if="r.text" class="bc-note">{{r.text}}</view>
          <custom-case-images :images="r.images" readonly/>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <view class="bc-between">{{ r.name }}<text><text class="bc-star filled rating" />{{ r.rating }} 星</text></view>
          <view v-if="r.content" class="bc-note">{{ r.content }}</view>
          <view v-if="r.photo_count" class="bc-options">
            <view v-for="pos in r.photo_count" :key="pos" class="bc-link photo-link"
              aria-role="button" @tap="showPhoto(r.id, pos)">查看图片 {{ pos }}</view>
          </view>
          <!-- #endif -->
        </view>
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="more" class="bc-link photo-link" aria-role="button" @tap="nextReviews">{{ error ? '加载失败，点此重试' : loading ? '正在读取…' : '更多评价' }}</view>
        <!-- #endif -->
        <view v-if="!reviews.length" class="bc-note">暂无评价</view></view>
      <view class="bc-bar">
        <view class="support">
          <custom-consultation><view class="bc-line consult">咨询客服</view></custom-consultation>
        </view>
        <view class="bc-link others" hover-class="bc-press" @tap="others">换人</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="thirdAppearance && !shown.length && !day" class="bc-primary bc-grow reserve" hover-class="bc-press" @tap="others">重新选人</view>
        <view v-else class="bc-primary bc-grow reserve" hover-class="bc-press"
          @tap="!shown.length ? day = '' : shown.length === 1 ? book(shown[0]) : choosing = true">{{ shown.length ? '预约服务' : '查看其他日期' }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="bc-primary bc-grow reserve" aria-role="button" hover-class="bc-press"
          @tap="shown.length === 1 ? inspect(shown[0]) : choosing = true">查看服务</view>
        <!-- #endif -->
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <custom-panel v-if="choosing" :second="secondAppearance" title="选择预约项目" @close="choosing = false">
        <view class="bc-row book" hover-class="bc-press" v-for="item in shown" :key="item.id" @tap="viewService(item)">
          <view class="bc-grow">{{ item.name }}<view class="bc-note">{{ person.name }} · {{ serviceDuration(item) }}</view></view>
          <text class="bc-link">{{ item.price != null && item.price !== '' ? '¥' + item.price + ' ›' : '›' }}</text>
        </view>
      </custom-panel>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <custom-panel v-if="choosing" :second="secondAppearance" title="选择服务" @close="choosing = false">
        <view class="bc-row book" v-for="item in shown" :key="item.id" aria-role="button" @tap="inspect(item)">
          <view class="bc-grow">{{ item.name }}<view class="bc-note">{{ item.duration }}</view></view>
          <text class="bc-link">¥{{ item.price }} ›</text>
        </view>
      </custom-panel>
      <custom-panel v-if="picture" sensitive :second="secondAppearance" title="评价图片" @close="closePhoto">
        <image v-if="picture.src" class="review-photo" mode="widthFix" :src="picture.src" @error="closePhoto" />
        <view v-else class="care-message">正在读取图片…</view>
      </custom-panel>
      <!-- #endif -->
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-page-status v-else-if="!regions.length" kind="empty" theme-class="care-state" title="暂无可预约地区" primary="我的订单" @primary="openOrders('全部')" />
    <custom-page-status
      v-else
      kind="empty"
      theme-class="care-state"
      :title="resting ? '人员休息中，暂不接新单' : '当前地区不可约'"
      :description="resting ? '可选择其他服务人员，或稍后再来查看' : regions.length > 1 ? '请更换地区或重新选择服务人员' : '请重新选择服务人员'"
      primary="重新选人"
      :secondary="!resting && regions.length > 1 ? '切换地区' : ''"
      @primary="others"
      @secondary="sheet = regions.length > 1"
    />
    <!-- #endif -->
    <custom-region-third v-if="thirdAppearance && regions.length > 1" :choosing="sheet"
      :region="region" :current-id="location?.id" :regions="regions" :provinces="cityProvinces"
      @cancel="closeAreas" @confirm="selectArea" />
    <custom-region v-else-if="regions.length > 1" :second="secondAppearance" panel
      :location="location" @close="closeAreas" @select="selectArea" />
  </view>
</template>
<style scoped>
.review-photo { width:100%; display:block; }
.photo-link { min-height:44px; display:flex; align-items:center; }
.profile-third {
  --care-background:#f4f5f9;
  --care-text:#272d32;
  --care-brand:#272d32;
  --care-accent:#19928e;
  --care-link:#096a69;
  --care-action:#087772;
  --care-cta:linear-gradient(180deg,#0d817c,#076e6a);
  --care-cta-shadow:inset 0 1px 0 rgba(255,255,255,.18),0 2px 6px rgba(8,119,114,.2);
  --care-price:#bf4e1c;
  --care-tint:#e8f7f5;
  --care-gold:#4dbcb4;
  --care-shadow:none;
  --care-radius:18rpx;
  --care-gutter:24rpx;
  --care-status-ink:#272d32;
  --care-status-muted:#636d77;
  --care-status-action:#087772;
  overflow-wrap:anywhere;
}
.profile-third .care-header { background:linear-gradient(white 40%,#f4f5f9); }
.profile-third .consult { color:var(--care-link); border-color:#b2dedb; }
.profile-third .others { display:flex; min-height:44px; align-items:center; padding:0 8px; }
.profile-third .bc-note { color:#636d77; }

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
.sunrise { background:linear-gradient(155deg,#fff5e7,white 80%); padding:32rpx 28rpx 24rpx; border-top:8rpx solid var(--care-brand); }
.identity,.skills,.date-list { display:flex; align-items:center; gap:20rpx; }
.photo { width:150rpx; height:150rpx; border-radius:50%; border:5rpx solid white; flex:none; font-size:48rpx; }
.full-name { font-size:36rpx; font-weight:650; overflow-wrap:anywhere; }
.career,.profile-copy { font-size:24rpx; color:var(--care-muted); line-height:1.55; margin-top:6rpx; }
.profile-copy { margin-top:20rpx; color:var(--care-text); font-size:26rpx; }
.sunrise .save { display:flex; flex-direction:column; color:var(--care-link); font-size:22rpx; min-width:44px; flex:none; }
.sunrise .bc-star { font-size:20px; }
.skills { gap:14rpx; margin-top:16rpx; flex-wrap:wrap; }
.skills text { font-size:23rpx; background:var(--care-tint); color:var(--care-link); border-radius:6rpx; padding:6rpx 14rpx; }
.calendar { padding-top:8rpx; }
.heading { font-size:30rpx; font-weight:650; flex:none; }
.calendar .area { text-align:right; padding-right:0; min-height:44px; line-height:28px; }
.date-list { gap:12rpx; padding:4rpx 0 16rpx; }
.day { background:var(--care-background); font-size:24rpx; line-height:40px; text-align:center; width:114rpx; flex:none; border-radius:9rpx; }
.picked { color:white; background:var(--care-action); font-weight:600; }
.care-second .project .bc-icon { width:114rpx; height:114rpx; flex:none; border-radius:8rpx; }
.care-second .project .fallback { font-size:36rpx; }
.care-second .project { gap:14rpx; padding:18rpx 0; font-size:28rpx; }
.care-second .project .bc-note { font-size:23rpx; }
.care-second .project .bc-money { flex:none; font-size:30rpx; }
.care-second .project .bc-link { white-space:nowrap; }
.care-second .others { min-width:44px; text-align:center; }
@media (max-width:340px) {
  .care-second .project .bc-icon { width:92rpx; height:100rpx; }
  .career,.day,.care-second .project .bc-note { font-size:11px; }
  .care-second .support { width:94px; }
  .care-second .consult { padding-inline:6px; white-space:nowrap; }
}
</style>
