<script setup>
import { computed, ref } from 'vue'
import PeopleThird from './components/people_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { watchEffect } from 'vue'
import { onShow, onHide } from '@dcloudio/uni-app'
import { cityProvinces } from '@/mock/catalog.js'
import { openOrders } from '@/store/orders.js'
import { people, go, consume, refreshPeople, toast } from '@/store/local.js'
import { catalog, region, regions, sheet, error, selectRegion, refreshCatalog } from '@/store/catalog.js'
const emptyScreen = false
const showBar = true
const failedImages = ref({})
const tags = computed(() => ['全部', ...new Set(people.value.flatMap(p => p.tags))])
const selected = ref('全部')
const failed = ref(consume('列表失败'))
const visible = ref(false)
onShow(() => {
  refreshPeople()
  visible.value = true
})
onHide(() => { visible.value = false })

// 主页也能换城。只在列表可见且当前地区名单就绪后核对，避免加载中误清或在后台提示。
watchEffect(() => {
  if (!visible.value || failed.value || error.value || !region.value || catalog.value?.region !== region.value) return
  if (tags.value.includes(selected.value)) return
  const previous = selected.value
  selected.value = '全部'
  toast('暂无' + previous + '人员，已选全部')
})

const filtered = computed(() =>
  people.value.filter((p) => selected.value === '全部' || p.tags.includes(selected.value))
)
const filters = computed(() => tags.value.map(name => ({ id: name, name })))
const selectedSkill = selected
const activeFilterIndex = computed(() => Math.max(0, tags.value.indexOf(selected.value)))
const countLabel = computed(() => !error.value && !failed.value && region.value && catalog.value && filtered.value.length
  ? filtered.value.length + ' 位服务人员' : '')
const cityLabel = computed(() => region.value ? region.value + (region.value.length === 2 ? '市' : '') : '选择地区')
const canSwitch = computed(() => regions.value.length > 1)
function openAreas() { if (canSwitch.value) sheet.value = true }
function selectSkill(tag) { selected.value = tag }
function browse() {
  uni.switchTab({ url: '/pages/service/index' })
}
function open(p) {
  go('people/profile', { id: p.id })
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { usePeopleDirectory } from './directory.js'
import { onLoad } from '@dcloudio/uni-app'
import { appearanceTabBar } from '@/store/appearance.js'
const fromTab = ref(false)
const showBar = computed(() => fromTab.value && appearanceTabBar.value.some(tab => tab.url === '/pages/people/index'))
onLoad(options => { fromTab.value = options?.tab === '1' })
const cityProvinces = null
const {
  rows, filters, selectedSkill, activeFilterIndex, countLabel,
  region, regions, sheet, location, status, more, loading, failure,
  selectSkill, openAreas, closeAreas, selectArea, nextPage, reload, open,
} = usePeopleDirectory()
const emptyScreen = computed(() => !rows.value.length || Boolean(status.value))
const cityLabel = computed(() => thirdAppearance.value && region.value ? region.value : location.value.label)
const canSwitch = computed(() => location.value.switchable)
// #endif
</script>
<template>
  <page-meta :page-style="sheet ? 'overflow:hidden' : ''" />
  <view class="care-page" :class="{ 'people-first': !secondAppearance && !thirdAppearance, 'care-second': secondAppearance, 'people-third': thirdAppearance, 'care-empty-screen': emptyScreen, 'care-safe-end': emptyScreen && !showBar }">
    <view class="care-header">
      <custom-page-header title="优选服务人员" :inverse="!secondAppearance && !thirdAppearance" back />
      <view v-if="regions.length" class="directory-heading">
        <view class="area-line">
          <view class="location" :aria-role="canSwitch ? 'button' : 'text'" :aria-label="region || cityLabel" @tap="openAreas">
            <view class="pin" aria-hidden="true" />
            <text class="place-name">{{ cityLabel }}</text>
            <view v-if="canSwitch" class="caret" aria-hidden="true" />
          </view>
          <text v-if="!emptyScreen && countLabel" class="result-count">{{ countLabel }}</text>
        </view>
        <scroll-view v-if="filters.length > 1" class="tag-strip" scroll-x enhanced :show-scrollbar="false"
          :scroll-into-view="'filter-' + Math.max(0, activeFilterIndex - 2)">
          <view class="cfilters">
            <view v-for="(item, i) in filters" :id="'filter-' + i" :key="item.id ?? 'all'"
              class="cf" :class="{ on: selectedSkill === item.id }" aria-role="button"
              :aria-selected="selectedSkill === item.id" @tap="selectSkill(item.id)">
              <text>{{ item.name }}</text>
            </view>
          </view>
        </scroll-view>
      </view>
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-page-status
      v-if="error || failed"
      kind="error"
      theme-class="care-state"
      title="人员加载失败"
      primary="重新加载"
      @primary="failed = false; refreshCatalog()"
    />
    <custom-page-status
      v-else-if="!regions.length" kind="empty" theme-class="care-state" title="暂无可预约地区"
      description="已提交的预约仍可在我的订单查看" primary="查看我的订单" @primary="openOrders('全部')" />
    <custom-page-status v-else-if="!region" kind="empty" theme-class="care-state" title="请选择服务地区"
      primary="选择地区" @primary="sheet = regions.length > 1" />
    <custom-page-status v-else-if="!catalog" theme-class="care-state" kind="loading" title="正在查找服务人员…" />
    <custom-page-status v-else-if="!people.length" kind="empty" theme-class="care-state"
      title="当前地区暂无可指定人员" description="可浏览服务，由平台按实际地点和时间匹配"
      primary="浏览服务" :secondary="regions.length > 1 ? '切换地区' : ''"
      @primary="browse" @secondary="sheet = regions.length > 1" />
    <custom-page-status v-else-if="!filtered.length"
      theme-class="care-state"
      kind="empty"
      title="暂无匹配的服务人员"
      :description="region + ' · 试试其他服务项目'"
      primary="查看全部"
      @primary="selected = '全部'"
    />
    <people-third v-else-if="thirdAppearance" :people="filtered" @open="open" />
    <view v-else-if="secondAppearance" class="results">
      <view v-for="p in filtered" :key="p.id" class="person-card" hover-class="bc-press" @tap="open(p)">
        <view class="portrait-box">
          <image v-if="p.avatar && !failedImages[p.id]" class="portrait" mode="aspectFill"
            :src="'/static/care/' + p.avatar + '.png'" @error="failedImages[p.id] = true" />
          <view v-else class="portrait initial">{{ p.name.slice(0, 1) }}</view>
          <view class="rating-line">{{ p.score ? '★ ' + p.score : '暂无评价' }}</view>
        </view>
        <view class="bio">
          <view class="person-name">{{ p.name }}<text class="verified">平台认证</text></view>
          <view class="career">{{ p.title }} · {{ p.exp }}</view>
          <view class="intro">{{ p.intro }}</view>
          <view class="skills"><text v-for="t in p.tags" :key="t">{{ t }}</text></view>
        </view>
        <view class="actions">
          <view class="from">¥{{ p.price.toFixed(2) }}<text>/次起</text></view>
          <view @tap.stop><custom-consultation><view class="ask">咨询</view></custom-consultation></view>
          <view class="choose" aria-role="button" hover-class="bc-press" @tap.stop="open(p)">选服务</view>
        </view>
      </view>
    </view>
    <view v-else v-for="p in filtered" :key="p.id" class="cc2" @tap="open(p)">
      <view class="ct2"
        ><image v-if="p.avatar && !failedImages[p.id]" class="av2" mode="aspectFill" :src="'/static/care/' + p.avatar + '.png'" @error="failedImages[p.id] = true" />
          <view v-else class="av2 bc-empty-photo">{{ p.name.slice(0,1) }}</view><view class="bs">
          <view class="nr"
            ><text class="nm">{{ p.name }}</text
            ><text class="ti">{{ p.title }}</text></view
          >
          <view class="ex">{{ p.exp.replace('年经验 · ', '年从业经验 · 已完成') }}</view>
          <view class="rt"
            ><text v-if="p.score" class="star bc-star filled rating" aria-hidden="true" />{{ p.score || '暂无评价'
            }}<text class="vf">· 平台认证</text></view
          ></view
        ></view
      >
      <view class="it">{{ p.intro }}</view>
      <view class="tg"
        ><text class="tag" v-for="t in p.tags" :key="t">{{ t }}</text></view
      >
      <view class="cb2"
        ><view class="pr"><text class="small">¥</text>{{ p.price }}<text class="i">/次起</text></view>
        <view class="ac"
          ><view @tap.stop
            ><custom-consultation><view class="g btn">咨询</view></custom-consultation></view
          ><view class="p btn" @tap.stop="open(p)">立即预约</view></view
        ></view
      >
    </view>
    <custom-region-third v-if="thirdAppearance && regions.length > 1" :choosing="sheet"
      :region="region" :regions="regions" :provinces="cityProvinces"
      @cancel="sheet = false" @confirm="sheet && selectRegion($event)" />
    <custom-region v-else-if="regions.length > 1" :second="secondAppearance" panel />
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-page-status v-if="status" fill class="care-empty-panel" art="provider" theme-class="care-state" :kind="status.kind" :title="status.title"
      :primary="status.action || ''" @primary="reload" />
    <custom-page-status v-else-if="!rows.length && selectedSkill !== null"
      fill class="care-empty-panel" art="provider" theme-class="care-state" kind="empty" title="暂无匹配的服务人员"
      primary="查看全部" @primary="selectSkill(null)" />
    <custom-page-status v-else-if="!rows.length"
      fill class="care-empty-panel" art="provider" theme-class="care-state" kind="empty" title="当前地区暂无服务人员"
      :primary="regions.length > 1 ? '切换地区' : ''" @primary="openAreas" />
    <people-third v-else-if="thirdAppearance" :people="rows" @open="open" />
    <view v-else class="person-list">
      <view v-for="p in rows" :key="p.id" class="directory-card" hover-class="bc-press" @tap="open(p)">
        <view class="identity">
          <view class="initial" aria-hidden="true">{{ p.initial }}</view>
          <view class="details">
            <view class="headline">
              <text class="name">{{ p.name }}</text>
              <text v-if="p.title" class="role">{{ p.title }}</text>
            </view>
            <view class="reviews">
              <text v-if="p.score" class="bc-star filled rating" aria-hidden="true" />{{ p.ratingText }}
            </view>
          </view>
        </view>
        <view v-if="p.tags.length" class="specialties">
          <text v-for="tag in p.tags" :key="tag">{{ tag }}</text>
        </view>
        <view class="card-footer">
          <view class="price"><text>¥</text>{{ p.price }}<text class="unit">起</text></view>
          <view class="card-buttons">
            <view @tap.stop><custom-consultation><view class="action">咨询</view></custom-consultation></view>
            <view class="action primary" aria-role="button" hover-class="bc-press" @tap.stop="open(p)">查看主页</view>
          </view>
        </view>
      </view>
    </view>
    <view v-if="!status && rows.length && more" class="bc-note more" aria-role="button" @tap="failure ? reload() : nextPage()">
      {{ failure ? '加载失败，点此重试' : loading ? '正在加载…' : '加载更多' }}
    </view>
    <custom-region-third v-if="thirdAppearance && regions.length > 1" :choosing="sheet"
      :region="region" :current-id="location?.id" :regions="regions" :provinces="cityProvinces"
      @cancel="closeAreas" @confirm="selectArea" />
    <custom-region v-else-if="regions.length > 1" :second="secondAppearance" panel
      :location="location" @close="closeAreas" @select="selectArea" />
    <custom-appearance-tab-bar v-if="showBar" current="/pages/people/index" />
    <!-- #endif -->
  </view>
</template>
<style scoped>
/* 地区和筛选共用连续底色。短列表铺满容器，长列表由外层横向滚动。 */
.care-page .care-header { background:var(--care-background); }
.people-first .care-header {
  color:white;
  background:linear-gradient(112deg,#104c40,#155746 53%,#20765b);
  border-radius:0 0 18px 18px;
}
.directory-heading { color:white; }
.area-line,.location,.cfilters,.cf { display:flex; align-items:center; }
.area-line { padding:0 16px; justify-content:space-between; gap:14px; }
.location { min-height:44px; min-width:0; gap:8px; font-size:14px; font-weight:600; }
.place-name { overflow:hidden; white-space:nowrap; text-overflow:ellipsis; }
.pin {
  display:flex; align-items:center; justify-content:center; flex:none;
  width:13px; height:13px; margin-bottom:3px; border:1.6px solid currentColor;
  border-radius:60% 60% 60% 14%; transform:rotate(-45deg);
}
.pin::after { content:''; width:4px; height:4px; border-radius:50%; background:currentColor; }
.caret { flex:none; width:6px; height:6px; border:solid currentColor; border-width:0 1.5px 1.5px 0; transform:rotate(45deg); margin:-3px 2px 0 1px; }
.result-count { flex:none; font-size:12px; color:#e0f3e9; }
.tag-strip { display:block; width:100%; padding-bottom:7px; box-sizing:border-box; }
.cfilters { width:max-content; min-width:100%; gap:8px; padding:0 var(--care-gutter); }
.cf { flex:none; min-height:44px; justify-content:center; font-size:13px; font-weight:500; white-space:nowrap; }
.cf text { display:block; min-width:28px; text-align:center; padding:0 15px; line-height:31px; border-radius:999px; background:rgba(255,255,255,.13); }
.cf.on text { color:var(--care-brand); background:white; text-shadow:.35px 0 currentColor; }
.cf:active { opacity:.78; }
.care-page.care-second .care-header { background:white; }
.care-second .directory-heading { background:var(--care-hero); border-radius:0; }
.care-second .result-count { color:white; }
.care-second .tag-strip { padding:0; background:white; }
.care-second .cfilters { gap:0; padding:0; }
.care-second .cf { position:relative; flex:1 0 auto; color:#6d6056; font-size:14px; }
.care-second .cf text { background:none; }
.care-second .cf.on text { color:var(--care-link); }
.care-second .cf::after {
  content:''; position:absolute; bottom:4px; width:24px; height:3px; border-radius:2px;
  background:var(--care-accent); opacity:0; transform:scaleX(.7); transition:transform .14s ease-out,opacity .14s;
}
.care-second .cf.on::after { opacity:1; transform:scaleX(1); }
.people-third .directory-heading { background:linear-gradient(#e2f7f5,#f4f5f9); border-radius:0; color:var(--care-text); }
.people-third .pin { color:var(--care-brand); }
.people-third .result-count { color:#586974; }
.people-third .tag-strip { margin:0 var(--care-gutter); width:calc(100% - 2 * var(--care-gutter)); border-radius:12px; background:white; padding:0; overflow:hidden; }
.people-third .cfilters { gap:2px; padding:0 4px; }
.people-third .cf { flex:1 0 auto; color:#53616d; }
.people-third .cf text { flex:1; background:none; border-radius:9px; line-height:36px; }
.people-third .cf.on text { color:white; background:var(--care-cta); text-shadow:none; }
@media (prefers-reduced-motion:reduce) { .care-second .cf::after { transition:none; } }

/* #ifdef PEIZHEN_PREVIEW */
.cc2 {
  background: #fff;
  border-radius: 14px;
  padding: 13px;
  margin: var(--care-gutter);
  box-shadow: 0 4px 14px rgba(26, 90, 71, 0.05);
}
.cc2 .ct2 {
  display: flex;
  align-items: center;
}
.cc2 .av2 {
  width: 52px;
  height: 52px;
  border-radius: 50%;
  background: #e4f1e9;
}
.cc2 .bs {
  flex: 1;
  margin-left: 10px;
  min-width: 0;
}
.cc2 .nr {
  display: flex;
  align-items: center;
  gap: 7px;
}
.cc2 .nm {
  font-size: 15px;
  font-weight: 700;
}
.cc2 .ti {
  font-size: 10px;
  color: var(--care-link, #126349);
  background: #e4f1e9;
  padding: 2px 7px;
  border-radius: 8px;
}
.cc2 .ex {
  font-size: 10px;
  color: #798d82;
  margin-top: 4px;
}
.cc2 .rt {
  display: flex;
  align-items: center;
  margin-top: 4px;
  font-size: 12px;
  color: #82591d;
}
.cc2 .rt .star {
  font-size: 12px;
  margin-right: 4px;
}
.cc2 .rt .vf {
  color: #576e61;
  margin-left: 4px;
}
.cc2 .it {
  font-size: 11px;
  color: var(--care-muted);
  line-height: 1.6;
  margin-top: 11px;
}
.cc2 .tg {
  margin-top: 9px;
}
.cc2 .tg .tag {
  font-size: 9px;
  color: var(--care-brand);
  background: #e4f1e9;
  padding: 3px 8px;
  border-radius: 5px;
  margin-right: 6px;
}
.cc2 .cb2 {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-top: 12px;
  padding-top: 11px;
  border-top: 1px solid var(--care-border);
}
.cc2 .pr {
  font-size: 19px;
  font-weight: 700;
  color: var(--care-price, #b64f1d);
}
.cc2 .pr .small {
  font-size: 11px;
}
.cc2 .pr .i {
  font-style: normal;
  font-size: 10px;
  color: var(--care-muted, #5f7369);
  font-weight: 400;
}
.cc2 .ac {
  display: flex;
  gap: 8px;
}
.cc2 .ac .btn {
  font-size: 11px;
  padding: 7px 14px;
  border-radius: var(--care-button-radius, 999px);
}
.cc2 .ac .g {
  border: 1px solid var(--care-border);
  color: var(--care-muted);
}
.cc2 .ac .p {
  background: var(--care-cta, linear-gradient(135deg, #217a5e, #104d40));
  box-shadow: var(--care-cta-shadow, none);
  color: #fff;
}
.results { padding:0 var(--care-gutter) calc(28rpx + env(safe-area-inset-bottom)); }
.person-card { display:flex; flex-wrap:wrap; align-items:flex-start; padding:24rpx; margin-top:var(--care-gutter); border-radius:var(--care-radius); background:white; gap:20rpx; }
.portrait-box { width:176rpx; flex:none; }
.portrait { display:block; width:176rpx; height:176rpx; border-radius:10rpx; }
.initial { display:flex; align-items:center; justify-content:center; background:var(--care-tint); color:var(--care-link); font-size:60rpx; }
.rating-line { font-size:23rpx; color:var(--care-muted); text-align:center; padding-top:10rpx; }
.bio { flex:1; min-width:0; overflow-wrap:anywhere; }
.person-name { display:flex; align-items:center; flex-wrap:wrap; gap:12rpx; font-size:32rpx; line-height:1.35; font-weight:650; }
.verified { font-size:20rpx; color:var(--care-link); border:1px solid #efbc9b; border-radius:6rpx; padding:2rpx 7rpx; font-weight:400; }
.career,.intro { font-size:23rpx; line-height:1.5; margin-top:8rpx; color:var(--care-muted); }
.intro { font-size:25rpx; color:var(--care-text); }
.skills,.actions { display:flex; align-items:center; gap:12rpx; }
.skills { margin-top:12rpx; flex-wrap:wrap; }
.skills text { padding:5rpx 12rpx; font-size:22rpx; color:var(--care-link); border-radius:6rpx; background:var(--care-tint); }
.actions { flex-basis:100%; border-top:1px solid var(--care-border); padding-top:16rpx; }
.from { margin-right:auto; color:var(--care-price); font-size:36rpx; font-weight:650; white-space:nowrap; }
.from text { color:var(--care-muted); font-size:22rpx; font-weight:400; margin-left:4rpx; }
.ask,.choose { text-align:center; line-height:40px; border-radius:var(--care-button-radius, 9rpx); font-size:26rpx; }
.ask { width:126rpx; color:var(--care-link); box-shadow:inset 0 0 0 1px #efbc9b; }
.choose { color:white; width:168rpx; background:var(--care-cta, linear-gradient(180deg,#cc4f0d,#b94208)); box-shadow:var(--care-cta-shadow, none); }
@media (max-width:340px) { .intro,.choose,.ask { font-size:12px; } .career,.rating-line { font-size:11px; } }
/* #endif */
/* #ifndef PEIZHEN_PREVIEW */
.person-list { padding:var(--care-gutter); display:flex; flex-direction:column; gap:var(--care-gutter); }
.directory-card {
  padding:15px 14px 10px; background:var(--care-card); border-radius:var(--care-radius);
  box-shadow:var(--care-shadow); overflow-wrap:anywhere;
}
.identity,.headline,.specialties,.card-footer,.card-buttons,.action { display:flex; align-items:center; }
.identity { gap:12px; }
.directory-card .initial {
  display:flex; align-items:center; justify-content:center; flex:none; width:52px; height:52px;
  border-radius:50%; background:var(--care-tint); color:var(--care-link); font-size:21px; font-weight:600;
}
.details { min-width:0; flex:1; }
.headline { flex-wrap:wrap; gap:4px 8px; }
.headline .name { min-width:0; font-size:17px; font-weight:650; line-height:24px; }
.role { min-width:0; font-size:12px; color:var(--care-link); }
.reviews { margin-top:4px; font-size:12px; line-height:18px; color:var(--care-muted); }
.specialties { flex-wrap:wrap; gap:6px; margin-top:12px; }
.specialties text { min-width:0; padding:3px 9px; font-size:12px; line-height:18px; color:var(--care-link); border-radius:6px; background:var(--care-background); }
.card-footer { gap:6px; flex-wrap:wrap; margin-top:14px; padding-top:8px; border-top:1px solid var(--care-border); }
.price { font-weight:650; color:var(--care-price); font-size:21px; font-variant-numeric:tabular-nums; }
.price text { font-size:14px; margin-right:2px; }
.price .unit { font-size:12px; margin:0 0 0 4px; font-weight:400; color:var(--care-muted); }
.card-buttons { margin-left:auto; gap:8px; }
.action {
  position:relative; isolation:isolate; min-height:44px; padding:0 17px; justify-content:center;
  color:var(--care-link); font-size:13px; font-weight:550; white-space:nowrap;
}
.action::before { content:''; position:absolute; z-index:-1; inset:4px 0; border-radius:var(--care-button-radius); border:1px solid #bcd6cd; }
.primary { color:white; padding:0 19px; }
.primary::before { background:var(--care-cta); box-shadow:var(--care-cta-shadow); border:none; }
.care-second .directory-card .initial { border-radius:10px; background:linear-gradient(145deg,#fff2e5,#ffe1c7); }
.care-second .specialties text { background:var(--care-tint); border-radius:4px; }
.care-second .action:not(.primary)::before { border-color:#efbc9b; }
.more { text-align:center; line-height:44px; }
@media (max-width:340px) { .action { padding:0 13px; } }
/* #endif */
.people-third {
  --care-background:#f4f5f9;
  --care-gutter:24rpx;
  --care-radius:18rpx;
  --care-text:#272d32;
  --care-tint:#e8f8f6;
  --care-brand:#0a7776;
  --care-accent:#19928e;
  --care-link:#096a69;
  --care-action:#087772;
  --care-cta:linear-gradient(180deg,#0d817c,#076e6a);
  --care-cta-shadow:inset 0 1px 0 rgba(255,255,255,.18),0 2px 6px rgba(8,119,114,.2);
  --care-price:#bf4e1c;
  --care-status-ink:#272d32;
  --care-status-muted:#636d77;
  --care-status-action:#087772;
}
.care-page.people-third .care-header { background:white; }
</style>
