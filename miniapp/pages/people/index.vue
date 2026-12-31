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
// #endif
</script>
<template>
  <page-meta :page-style="sheet ? 'overflow:hidden' : ''" />
  <view class="care-page" :class="{ 'care-second': secondAppearance, 'people-third': thirdAppearance, 'care-empty-screen': emptyScreen, 'care-safe-end': emptyScreen && !showBar }">
    <view class="care-header"
      ><custom-page-header title="优选服务人员" :inverse="!secondAppearance && !thirdAppearance" back />
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="secondAppearance" class="area-band">
        <view class="city"><custom-region second /></view><text>按服务地区选人</text>
      </view>
      <view v-if="thirdAppearance && regions.length" class="area-third">
        <view class="location" :aria-role="regions.length > 1 ? 'button' : 'text'"
          @tap="sheet = regions.length > 1">
          <view class="pin" />{{ region || '选择地区' }}<view v-if="regions.length > 1" class="caret" />
        </view>
        <text v-if="!error && !failed && region && catalog">{{ filtered.length }} 位服务人员</text>
      </view>
      <scroll-view
        v-if="!thirdAppearance || tags.length > 1"
        class="tag-strip"
        scroll-x
        :scroll-into-view="'filter-' + Math.max(0, tags.indexOf(selected) - 2)"
        enhanced
        :show-scrollbar="false"
        ><view class="cfilters" :class="{ rail: secondAppearance }">
          <view
            v-for="(tag, i) in tags"
            :id="'filter-' + i"
            :key="tag" aria-role="button" :aria-selected="selected === tag"
            class="cf"
            :class="{ on: selected === tag }"
            @tap="selected = tag"
            >
            <image v-if="thirdAppearance && selected === tag" class="curve" src="/static/care/c-curve.svg" aria-hidden="true" />
            <text>{{ tag }}</text></view
          >
        </view></scroll-view
      >
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="secondAppearance" class="area-band">
        <view class="city"><custom-region second :location="location" @open="openAreas" /></view><text>按当前地区查看</text>
      </view>
      <view v-if="thirdAppearance && regions.length" class="area-third">
        <view class="location" :aria-role="regions.length > 1 ? 'button' : 'text'"
          @tap="openAreas">
          <view class="pin" />{{ region || '选择地区' }}<view v-if="regions.length > 1" class="caret" />
        </view>
        <text v-if="countLabel">{{ countLabel }}</text>
      </view>
      <scroll-view
        v-if="(!thirdAppearance || filters.length > 1) && (!status || filters.length > 1)"
        class="tag-strip"
        scroll-x
        :scroll-into-view="'filter-' + Math.max(0, activeFilterIndex - 2)"
        enhanced
        :show-scrollbar="false"
        ><view class="cfilters" :class="{ rail: secondAppearance }">
          <view
            v-for="(item, i) in filters"
            :id="'filter-' + i"
            :key="item.id ?? 'all'" aria-role="button" :aria-selected="selectedSkill === item.id"
            class="cf"
            :class="{ on: selectedSkill === item.id }"
            @tap="selectSkill(item.id)"
            >
            <image v-if="thirdAppearance && selectedSkill === item.id" class="curve" src="/static/care/c-curve.svg" aria-hidden="true" />
            <text>{{ item.name }}</text></view
          >
        </view></scroll-view
      >
      <!-- #endif -->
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
    <view v-if="!secondAppearance && !thirdAppearance && regions.length > 1 && region" class="care-message" @tap="sheet = true">{{ region || '选择地区' }} · 切换服务地区 ›</view>
    <custom-region-third v-if="thirdAppearance && regions.length > 1" :choosing="sheet"
      :region="region" :regions="regions" :provinces="cityProvinces"
      @cancel="sheet = false" @confirm="sheet && selectRegion($event)" />
    <custom-region v-else-if="regions.length > 1" :second="secondAppearance" panel />
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="!secondAppearance && !thirdAppearance && regions.length" class="bc-card region-card">
      <custom-region dark :location="location" @open="openAreas" />
    </view>
    <custom-page-status v-if="status" fill :class="status.kind === 'empty' ? 'care-empty-panel' : 'care-empty-slot'" art="provider" theme-class="care-state" :kind="status.kind" :title="status.title"
      :primary="status.action || ''" @primary="reload" />
    <custom-page-status v-else-if="!rows.length && selectedSkill !== null"
      fill class="care-empty-panel" art="provider" theme-class="care-state" kind="empty" title="暂无匹配的服务人员"
      :description="region ? region + ' · 试试其他技能' : '试试其他技能'"
      primary="查看全部" @primary="selectSkill(null)" />
    <custom-page-status v-else-if="!rows.length"
      fill class="care-empty-panel" art="provider" theme-class="care-state" kind="empty" title="当前地区暂无服务人员"
      :primary="regions.length > 1 ? '切换地区' : ''" @primary="openAreas" />
    <people-third v-else-if="thirdAppearance" :people="rows" @open="open" />
    <view v-else-if="secondAppearance" class="results">
      <view v-for="p in rows" :key="p.id" class="person-card" hover-class="bc-press" @tap="open(p)">
        <view class="portrait-box">
          <view class="portrait initial">{{ p.initial }}</view>
          <view class="rating-line">{{ p.score ? '★ ' + p.score : '暂无评价' }}</view>
        </view>
        <view class="bio">
          <view class="person-name">{{ p.name }}</view>
          <view v-if="p.metaLine" class="career">{{ p.metaLine }}</view>
          <view v-if="p.tags.length" class="skills"><text v-for="t in p.tags" :key="t">{{ t }}</text></view>
        </view>
        <view class="actions">
          <view class="from">¥{{ p.price }}<text>起</text></view>
          <view @tap.stop><custom-consultation><view class="ask">咨询</view></custom-consultation></view>
          <view class="choose" aria-role="button" hover-class="bc-press" @tap.stop="open(p)">查看主页</view>
        </view>
      </view>
    </view>
    <view v-else v-for="p in rows" :key="p.id" class="cc2" @tap="open(p)">
      <view class="ct2">
        <view class="av2 bc-empty-photo">{{ p.initial }}</view>
        <view class="bs">
          <view class="nr">
            <text class="nm">{{ p.name }}</text>
            <text v-if="p.title" class="ti">{{ p.title }}</text>
          </view>
          <view class="rt">
            <text v-if="p.score" class="star bc-star filled rating" aria-hidden="true" />{{ p.ratingText }}
          </view>
        </view>
      </view>
      <view v-if="p.tags.length" class="tg">
        <text class="tag" v-for="t in p.tags" :key="t">{{ t }}</text>
      </view>
      <view class="cb2">
        <view class="pr"><text class="small">¥</text>{{ p.price }}<text class="i">起</text></view>
        <view class="ac">
          <view @tap.stop><custom-consultation><view class="g btn">咨询</view></custom-consultation></view>
          <view class="p btn" aria-role="button" @tap.stop="open(p)">查看主页</view>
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
.cfilters {
  display: flex;
  gap: 8px;
  padding: 12px 14px;
  background: #fff;
  overflow-x: auto;
  width: max-content;
}
.cfilters .cf {
  font-size: 11px;
  color: var(--care-muted);
  white-space: nowrap;
  padding: 6px 13px;
  border-radius: 15px;
  background: var(--care-background);
}
.cfilters .cf.on {
  color: #fff;
  background: var(--care-brand, #155746);
}
.cfilters .cf:active {
  opacity: 0.72;
}
.care-page:not(.care-second):not(.people-third) .cfilters .cf {
  position: relative;
}
.care-page:not(.care-second):not(.people-third) .cfilters .cf::before {
  content: '';
  position: absolute;
  top: -9px;
  right: 0;
  bottom: -9px;
  left: 0;
}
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
.area-band { background:var(--care-hero); color:white; display:flex; align-items:center; justify-content:space-between; padding:0 24rpx; font-size:24rpx; }
.city { max-width:58%; }
.cfilters.rail { padding:0 var(--care-gutter); gap:24rpx; background:white; }
.rail .cf { min-width:44px; text-align:center; color:#746a62; padding:0 4rpx; line-height:44px; font-size:27rpx; background:none; border-radius:0; position:relative; }
.rail .cf.on { background:white; color:var(--care-link, #ad390a); text-shadow:.4px 0 0 currentColor; }
.rail .cf::after { content:''; pointer-events:none; height:3px; width:22px; position:absolute; bottom:5px; left:50%; background:var(--care-accent, #ef792b); border-radius:3px; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.rail .cf.on::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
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
@media (max-width:340px) { .intro,.rail .cf,.choose,.ask { font-size:12px; } .career,.rating-line { font-size:11px; } }
.people-third {
  --care-background:#f4f5f9;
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
.people-third .care-header { background:linear-gradient(white 40%,#f4f5f9); }
.area-third,.location { display:flex; align-items:center; gap:14rpx; }
.area-third { justify-content:space-between; padding:0 32rpx; background:linear-gradient(#e0f7f9,#f4f5f9); color:#566870; font-size:max(12px,25rpx); }
.area-third text { flex:none; }
.location { min-height:44px; overflow-wrap:anywhere; font-size:max(14px,28rpx); color:var(--care-text); }
.pin { flex:none; width:.68em; height:.68em; border:.09em solid; border-radius:60% 60% 60% 15%; transform:rotate(-45deg); display:flex; align-items:center; justify-content:center; }
.pin::after { content:''; width:.25em; height:.25em; background:currentColor; border-radius:50%; }
.caret { border:8rpx solid transparent; border-top-color:currentColor; margin-top:8rpx; }
.people-third .tag-strip { width:calc(100% - 48rpx); margin:0 24rpx; border-radius:18rpx 18rpx 0 0; overflow:hidden; background:linear-gradient(102deg,#167a70,#12767e); }
.people-third .cfilters { padding:0; gap:0; background:transparent; }
.people-third .cf { position:relative; flex:none; min-width:44px; padding:0 26rpx; background:none; text-align:center; color:white; line-height:max(44px,86rpx); font-size:max(13px,28rpx); }
.people-third .cf.on { background:transparent; color:#0b746f; text-shadow:.4px 0 0 currentColor; }
.people-third .curve { position:absolute; inset:0; width:100%; height:100%; }
.people-third .cf text { position:relative; }
.people-third .on:first-child::before,.people-third .on:last-child::before { content:''; position:absolute; top:0; bottom:0; width:50%; background:white; }
.people-third .on:first-child::before { left:0; }
.people-third .on:last-child::before { right:0; }
.people-third .cf::after { content:''; pointer-events:none; position:absolute; width:20px; height:3px; background:#0b746f; border-radius:3px; left:50%; bottom:5px; opacity:0; transform:translateX(-50%) scaleX(.92); transition:opacity 90ms cubic-bezier(.2,.8,.2,1),transform 90ms cubic-bezier(.2,.8,.2,1); }
.people-third .cf.on::after { opacity:1; transform:translateX(-50%) scaleX(1); transition-duration:140ms; }
.more { text-align:center; line-height:44px; }
@media (prefers-reduced-motion:reduce) {
  .rail .cf::after,.rail .cf.on::after,.people-third .cf::after,.people-third .cf.on::after { transform:translateX(-50%); transition:none; }
}
.care-empty-screen .region-card { margin-bottom:0; }
</style>
