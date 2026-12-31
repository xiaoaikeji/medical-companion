<script setup>
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import SharedThird from './components/shared_third.vue'
import { cityProvinces } from '@/mock/catalog.js'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { catalog, openService, region, regions, sheet, error, refreshCatalog, selectRegion } from '@/store/catalog.js'
import { serviceDuration, serviceCards } from '@/utils/catalog.js'
import { openOrders } from '@/store/orders.js'
const choosing = ref(false)
const failed = ref(false)
const items = computed(() => serviceCards(catalog.value, 'sharedchild', region.value))
const hasPrice = price => Number.isFinite(price) && price >= 0
const current = computed(() => !!region.value && regions.value.includes(region.value) && catalog.value?.region === region.value && !error.value)
const rows = computed(() => current.value ? items.value : [])
watch([region, thirdAppearance], () => { choosing.value = false })
watch(rows, () => { if (thirdAppearance.value) choosing.value = false })
// 微信组件事件跨层传递后对象引用可能改变，按当次城市和项目编号回查。
function visit({ id, city }) {
  if (!thirdAppearance.value || sheet.value || city !== region.value) return
  const item = rows.value.find(row => row.id === id)
  if (item) book(item)
}
function chooseService() {
  const list = thirdAppearance.value ? rows.value : items.value
  if (sheet.value || !list.length) return
  if (list.length === 1) book(list[0])
  else choosing.value = true
}
function book(item) {
  if (thirdAppearance.value && (sheet.value || !rows.value.includes(item))) return
  choosing.value = false
  openService(item.id)
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { computed } from 'vue'
import { onReachBottom } from '@dcloudio/uni-app'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { useServiceBrowser } from '@/pages/service/browser.js'
import SharedThird from './components/shared_third.vue'

const { directory, cards, status, area, openService, nextPage, retry, location, openAreas, closeAreas, selectArea } =
  useServiceBrowser('companion')
const fillList = computed(() => !!status.value && !cards.value.length && !directory.value.more)
const city = computed(() => area.value?.path || area.value?.name || '')
const rows = computed(() => cards.value.map(row => ({ ...row, price: row.priceCents / 100 })))
function visit(event) {
  if (event.city === city.value) openService(event.id)
}
onReachBottom(nextPage)
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="sheet || choosing ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="{ 'care-second': secondAppearance, 'shared-third': thirdAppearance }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back
        :title="secondAppearance || thirdAppearance ? '长者陪伴' : '共享儿女'" />
    </view>
    <template v-if="thirdAppearance">
      <shared-third :city="region" :can-pick="regions.length > 1" :rows="rows"
        @region="sheet = regions.length > 1" @visit="visit" />
      <custom-page-status v-if="error" compact theme-class="care-state" kind="error"
        title="陪伴项目加载失败" primary="重新加载" @primary="refreshCatalog" />
      <custom-page-status v-else-if="!regions.length" compact theme-class="care-state" kind="empty"
        title="暂无可预约地区" primary="查看我的订单" @primary="openOrders('全部')" />
      <custom-page-status v-else-if="!region" compact theme-class="care-state" kind="empty"
        title="请选择长者所在地" primary="选择城市" @primary="sheet = true" />
      <custom-page-status v-else-if="!current" compact theme-class="care-state" kind="loading" title="正在加载陪伴项目…" />
      <custom-page-status v-else-if="!rows.length" compact theme-class="care-state" kind="empty"
        title="当地暂无陪伴项目" :primary="regions.length > 1 ? '切换城市' : ''" @primary="sheet = true" />
      <custom-region-third v-if="regions.length > 1" :choosing="sheet" :region="region" :regions="regions"
        :provinces="cityProvinces" @cancel="sheet = false" @confirm="sheet && selectRegion($event)" />
    </template>
    <template v-else-if="secondAppearance">
      <view class="warm-cover">
        <image v-if="!failed" class="cover-art" mode="aspectFill" src="/static/care/shared.png" @error="failed = true" />
        <view class="cover-text">为家中的长者<view>预约陪伴</view><text>聊天 · 兴趣陪练 · 探访</text></view>
      </view>
      <view class="bc-card intro">
        <view class="bc-between"><view class="heading">长者所在地</view>
          <view class="city"><custom-region dark /></view></view>
        <view class="bc-note">在外地也能代订，按长者的实际地址安排上门。可留家人电话，普通陪伴无需医疗资料。</view>
      </view>
      <view class="service-list">
        <view class="heading">选择陪伴服务</view>
        <custom-catalog second :focus="{}" category="sharedchild" @service="openService"
          @retry="refreshCatalog" @orders="openOrders('全部')" />
      </view>
      <custom-region v-if="regions.length > 1" second panel />
    </template>
    <template v-else>
    <view class="shhero"
      ><image class="banner" src="/static/care/shared.png" mode="aspectFill" /><view class="shm" /><view
        class="shc"
        ><view class="k">共享儿女 · 暖心陪伴</view><view class="t">不是儿女，胜似儿女</view
        ><view class="s">子女远程下单 · 上门签到反馈 · 服务全程留痕</view></view
      ></view
    >
    <view class="shintro"
      ><view class="bold">长者陪伴在国外又称“共享儿女”</view
      ><view class="copy"
        >为独居、空巢及入住养老院的长者提供居家陪伴谈心、兴趣陪练、认知友好陪伴与养老院探访。子女异地下单时请选择长者所在地。<text class="no-break">长者无需手机或医疗资料。</text></view
      >
      <text class="shtag">上门服务</text><text class="shtag">实名认证</text><text class="shtag">子女可查</text>
    </view>
    <view class="shpromo"
      ><image class="photo" mode="aspectFill" src="/static/care/talk.png" /><view class="center"
        ><view class="bold">把陪伴，交给「共享儿女」</view
        ><view class="copy">上门签到，及时反馈陪伴情况</view></view
      ></view
    >
    <view class="shsec2"
      ><view class="bold">陪伴服务</view><view class="bc-note">按需选择，温暖到家</view>
      <view v-for="s in items" :key="s.id" class="ptcard" hover-class="bc-press" @tap="openService(s.id)">
        <image v-if="s.photo" class="photo" :src="s.photo" mode="aspectFill" />
        <view v-else class="photo bc-empty-photo">暂无图片</view><view
          class="bc-grow"
        >
          <view class="bold service-name"
            ><text>{{ s.name }}</text><text class="ptdur">{{ serviceDuration(s) }}</text
            ><text v-if="s.tag" class="pthot">{{ s.tag }}</text></view
          >
          <view class="ptdesc">{{ s.desc }}</view
          ><view class="bc-between"
            ><text class="bc-money">¥{{ s.price }}<text class="bc-small"> / 次</text></text
            ><text class="warm">{{ s.reason ? '查看说明' : '立即下单' }}</text></view
          >
        </view>
      </view>
    </view>
    <view class="bc-bar first-bar" v-if="items.length"
      ><view style="width: 88px; flex: none"
        ><custom-consultation><view class="bc-line">咨询客服</view></custom-consultation></view
      ><view class="bc-primary bc-grow" hover-class="bc-press" @tap="openService(items[0].id)"
        >¥{{ items[0].price }} {{ items[0].reason ? '查看说明' : '立即下单' }}</view
      ></view
    >
    </template>
    <template v-if="thirdAppearance ? rows.length : secondAppearance && items.length && region && !error">
      <view class="bc-bar">
        <view class="ask"><custom-consultation><view class="bc-line">咨询客服</view></custom-consultation></view>
        <view class="bc-primary bc-grow reserve" aria-role="button" hover-class="bc-press"
          @tap="chooseService">选择服务</view>
      </view>
      <custom-panel v-if="choosing" :second="secondAppearance" title="选择陪伴服务" @close="choosing = false">
        <view v-for="item in items" :key="item.id" class="bc-row choice" aria-role="button" hover-class="bc-press" @tap="book(item)">
          <view class="bc-grow">{{ item.name }}<view class="bc-note">{{ item.reason || item.duration }}</view></view>
          <text v-if="!thirdAppearance || hasPrice(item.price)" class="bc-money">¥{{ item.price }} ›</text>
        </view>
      </custom-panel>
    </template>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="location.panel ? 'overflow:hidden' : ''" />
  <custom-service-paused v-if="configurationStatus === 'disabled'" />
  <view v-else class="care-page bc" :class="{ 'care-second': secondAppearance, 'shared-third': thirdAppearance, 'care-empty-screen': fillList, 'care-safe-end': fillList }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="长者陪伴" /></view>
    <template v-if="thirdAppearance">
      <shared-third :city="city" :can-pick="location.switchable" :rows="rows" @visit="visit" @region="openAreas" />
      <custom-page-status v-if="status" :fill="fillList" :compact="!fillList" :class="{ 'care-empty-panel': fillList }"
        art="service" theme-class="care-state" :kind="status.kind || 'error'"
        :title="status.title" :primary="status.action" @primary="retry" />
      <custom-region-third v-if="location.switchable" :choosing="!!location.panel" :region="city" :regions="location.areas"
        :current-id="location.id" @cancel="closeAreas" @confirm="selectArea" />
    </template>
    <template v-else>
      <view class="warm-cover">
        <image class="cover-art" mode="aspectFill" src="/static/care/shared.png" />
        <view class="cover-text">为家中的长者<view>预约陪伴</view></view>
      </view>
      <view class="bc-card intro">
        <view class="bc-between"><view class="heading">长者所在地</view>
          <view class="city"><custom-region dark :location="location" @open="openAreas" /></view></view>
        <view class="bc-note">代家人预约时，请选择实际服务地区。</view>
      </view>
      <view v-if="fillList" class="service-list care-empty-panel">
        <view class="heading">选择陪伴服务</view>
        <custom-page-status fill class="care-empty-slot" art="service" theme-class="care-state" :kind="status.kind || 'error'"
          :title="status.title" :primary="status.action" @primary="retry" />
      </view>
      <view v-else class="service-list">
        <view class="heading">选择陪伴服务</view>
        <custom-catalog :second="secondAppearance" :focus="{ title: '长者陪伴' }" :directory="directory"
          @service="openService" @retry="retry" @next="nextPage" />
      </view>
      <custom-region panel :second="secondAppearance" :location="location" @close="closeAreas" @select="selectArea" />
    </template>
  </view>
  <!-- #endif -->
</template>
<style scoped>
.shared-third { --care-background:#f4f5f9; --care-text:#272d32; --care-action:#087772; --care-price:#bf4e1c; --care-status-action:#087772; --care-brand:#0a7776; --care-accent:#19928e; --care-link:#096a69; --care-tint:#e8f7f5; --care-cta:linear-gradient(180deg,#0d817c,#076e6a); --care-cta-shadow:inset 0 1px 0 rgba(255,255,255,.18),0 2px 6px rgba(8,119,114,.2); }
.shared-third .care-header { background:white; }
.shared-third .bc-bar { border:none; box-shadow:0 -5rpx 20rpx #2233440b; }
.shared-third .bc-bar .bc-line,.shared-third .reserve { min-height:44px; border-radius:var(--care-button-radius, 999px); font-size:max(14px,28rpx); }
.shared-third .bc-bar .bc-line { border-color:#aededa; color:#126e6b; }
.shared-third .reserve { background:#10807a; }
.shared-third .choice { overflow-wrap:anywhere; }

.bc-bar{padding:8px 12px calc(12px + env(safe-area-inset-bottom));gap:9px}
.first-bar .bc-line{border-color:#91b6a8;color:#176b51;font-size:12px;min-height:44px;padding:7px 10px}
.first-bar .bc-primary{min-height:44px;background:linear-gradient(135deg,#19785a,#145e49);font-size:13px;font-weight:700}

.bold {
  font-weight: 650;
}
.warm {
  background: linear-gradient(120deg, #f5a629, #f18918);
  color: #482704;
  font-weight: 600;
  flex: none;
  padding: 7px 14px;
  font-size: 12px;
  border-radius: 18px;
}
.shsec2 {
  margin: var(--care-gutter);
}
.shpromo {
  display: flex;
  gap: 9px;
  margin: var(--care-gutter) var(--care-gutter) 0;
  background: #fff;
  border-radius: 12px;
  padding: 9px;
  box-shadow: 0 2px 9px rgba(160, 90, 30, 0.05);
}
.shpromo .photo {
  width: 82px;
  height: 64px;
  border-radius: 8px;
  flex-shrink: 0;
}
.shpromo .center {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  justify-content: center;
}
.shpromo .bold {
  font-size: 13px;
  font-weight: 700;
}
.shpromo .copy {
  font-size: 12px;
  color: #526a5c;
  line-height: 1.5;
  margin-top: 5px;
}
.ptcard {
  display: flex;
  align-items: stretch;
  gap: 9px;
  background: #fff;
  border-radius: 13px;
  padding: 10px;
  margin-bottom: 9px;
  box-shadow: 0 2px 9px rgba(160, 90, 30, 0.05);
}
.ptcard:last-child {
  margin-bottom: 0;
}
.ptcard .photo {
  width: 74px;
  height: 74px;
  border-radius: 8px;
  flex-shrink: 0;
}
.ptcard image.photo {
  background: #f5e6d3;
}
.ptdesc {
  font-size: 12px;
  color: #526a5c;
  line-height: 1.5;
  margin: 5px 0;
}
.ptname {
  font-size: 15px;
  font-weight: 700;
}
.service-name { display:flex; flex-wrap:wrap; align-items:center; gap:4px; }
.ptdur, .pthot { white-space:nowrap; }
.ptdur {
  font-size: 12px;
  color: #526a5c;
  background: #f2efeb;
  border-radius: 4px;
  padding: 3px 7px;
}
.pthot {
  font-size: 11px;
  color: #97460e;
  background: #fff0dc;
  border-radius: 4px;
  padding: 3px 7px;
}
.shhero {
  position: relative;
  height: 180px;
  overflow: hidden;
  border-radius: 0 0 16px 16px;
}
.shhero .banner {
  position: absolute;
  left: 0;
  top: 0;
  width: 100%;
  height: 100%;
}
.shhero .shm {
  position: absolute;
  left: 0;
  top: 0;
  right: 0;
  bottom: 0;
  background: linear-gradient(180deg, rgba(70, 36, 12, 0.28), rgba(70, 36, 12, 0.72));
}
.shhero .shc {
  position: relative;
  z-index: 2;
  padding: 30px 16px 0;
}
.shhero .k {
  font-size: 11px;
  color: #ffd9a0;
}
.shhero .t {
  font-size: 23px;
  font-weight: 700;
  color: #fff;
  margin-top: 6px;
}
.shhero .s {
  font-size: 11px;
  color: rgba(255, 255, 255, 0.85);
  margin-top: 7px;
}
.shintro {
  position: relative;
  z-index: 3;
  margin: -20px 12px 0;
  background: #fff;
  border-radius: 14px;
  padding: 14px;
  box-shadow: 0 4px 14px rgba(160, 90, 30, 0.08);
}
.shintro .bold {
  font-size: 15px;
}
.shintro .copy {
  font-size: 12px;
  text-wrap:pretty;
  color: #526a5c;
  line-height: 1.7;
  margin-top: 7px;
}
.no-break { white-space:nowrap; }
.shtag {
  display: inline-block;
  font-size: 11px;
  color: #924e15;
  background: #fff0dc;
  border-radius: 4px;
  padding: 3px 7px;
  margin: 8px 7px 0 0;
}
.warm-cover { position:relative; height:294rpx; background:linear-gradient(120deg,#fff5e0,#f4ae61); overflow:hidden; }
.cover-art { width:100%; height:100%; }
.cover-text { position:absolute; inset:0; padding:52rpx 34rpx; background:linear-gradient(90deg,#fff2db 0%,#fff2dbec 27%,#fff2db00 76%); color:#82350d; font-size:40rpx; line-height:1.35; font-weight:650; }
.cover-text text { display:block; margin-top:18rpx; font-size:24rpx; font-weight:400; }
.intro { position:relative; margin-top:-24rpx; padding:6rpx 24rpx 24rpx; }
.city { max-width:58%; }
.heading { color:var(--care-text); font-size:30rpx; font-weight:650; }
.intro .bc-note { font-size:25rpx; line-height:1.6; }
.service-list { background:white; padding-bottom:26rpx; }
.service-list .heading { padding:28rpx var(--care-gutter) 8rpx; }
.ask { width:210rpx; min-width:96px; flex:none; }
.ask .bc-line { white-space:nowrap; padding-inline:6px; }
.reserve { white-space:nowrap; }
.care-empty-screen .intro { margin-bottom:0; }
.service-list.care-empty-panel { padding-bottom:0; }
</style>
