<script setup>
import { computed } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { careIcons } from '@/config/care-icons.js'
// #endif

const props = defineProps({
  appName: String, homeData: Object, people: Array, category: String,
  showRecruitment: Boolean, applied: Boolean, scenarios: Array,
  area: Boolean, tabs: Array, cards: Array, status: Object,
})
const emit = defineEmits([
  'region', 'select', 'service', 'retry', 'orders', 'shortcut', 'plans', 'plan', 'gift',
  'people', 'person', 'shared', 'join', 'pending', 'scenario',
])
const hero = computed(() => props.homeData.banner)
// #ifdef PEIZHEN_PREVIEW
const trustIcons = [careIcons.shield, careIcons.check, careIcons.support]

let startX = 0
let moved = false
function touch(event) {
  startX = event.touches[0]?.clientX
  moved = false
}
function drag(event) {
  if (Math.abs(event.touches[0]?.clientX - startX) > 8) moved = true
}
function deal(name) {
  if (!moved) emit('plan', name)
}
// #endif
</script>

<template>
  <view class="care-page">
    <view class="care-header"><custom-page-header :title="appName" inverse>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="location"><custom-region /></view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view class="location area-row" :aria-role="homeData.switchable ? 'button' : 'text'"
        :aria-label="homeData.path || homeData.city" @tap="emit('region')">
        <view class="pin" /><text>{{ homeData.city }}</text><view v-if="homeData.switchable" class="caret" />
      </view>
      <!-- #endif -->
    </custom-page-header></view>
    <view class="hero" v-if="hero">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <image class="wm" src="/static/care/watermark.png" />
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <image class="wm" src="/static/services/canopy.svg" />
      <!-- #endif -->
      <view class="subline">
        <view class="slogan"><view>{{ hero.slogan[0] }}</view><view v-if="hero.slogan[1]" class="subtitle">{{ hero.slogan[1] }}</view></view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="trust"><view v-for="(label,i) in hero.trust" :key="label" class="span"><image class="art" :src="trustIcons[i]" />{{ label }}</view></view>
        <!-- #endif -->
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="promo" @tap="emit('service', hero.project)">
        <view class="pc"><view v-for="line in hero.title" :key="line" class="pt">{{ line }}</view><view class="pl">{{ hero.action }} ›</view></view>
        <image class="pf" mode="aspectFit" src="/static/care/guide.png" />
      </view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <swiper v-if="homeData.banners.length" class="configured" :indicator-dots="homeData.banners.length > 1"
        :autoplay="homeData.banners.length > 1" :circular="homeData.banners.length > 1">
        <swiper-item v-for="banner in homeData.banners" :key="banner.id">
          <custom-page-link :link="banner">
            <image class="cover" :src="banner.image_url" mode="aspectFill" :aria-label="banner.name" />
          </custom-page-link>
        </swiper-item>
      </swiper>
      <view v-else-if="hero.action" class="promo" aria-role="button" hover-class="touch"
        @tap="area ? emit('select', null) : emit('region')">
        <view class="pc">
          <view v-for="line in hero.title" :key="line" class="pt">{{ line }}</view>
          <view class="pl">{{ hero.action }} ›</view>
        </view>
        <image class="pf" mode="aspectFit" src="/static/services/guide.svg" />
      </view>
      <!-- #endif -->
    </view>
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <slot />
    <view class="quickentry" :class="{ six: homeData.channels.length === 6 }">
      <view v-for="item in homeData.channels" :key="item.icon" class="quickitem" hover-class="touch">
        <custom-consultation v-if="item.icon === 'consult'">
          <view class="qicon"><image class="art" src="/static/services/consult.svg" /></view>
          <view class="qn">{{ item.name }}</view>
        </custom-consultation>
        <view v-else aria-role="button" @tap="emit('shortcut', item)">
          <view class="qicon"><image class="art" :src="'/static/services/' + item.icon + '.svg'" /></view>
          <view class="qn">{{ item.name }}</view>
        </view>
      </view>
    </view>
    <custom-catalog v-if="area" home :tabs="tabs" :cards="cards" :status="status" @select="emit('select', $event)"
      @service="emit('service', $event)" @retry="emit('retry')" />
    <!-- #endif -->
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="homeData.channels" class="quickentry">
      <view v-for="item in homeData.channels" :key="item.icon" class="quickitem" hover-class="touch" aria-role="button" @tap="emit('shortcut', item)">
        <view class="qicon"><image class="art" :src="careIcons[item.icon]" /></view><view class="qn">{{ item.name }}</view>
      </view>
    </view>
    <view v-if="homeData.packages" class="bc-section deals">
      <view class="kkhead bc-between" @tap="emit('plans')">优惠套餐<text class="smore">查看全部 ›</text></view>
      <scroll-view scroll-x enhanced :show-scrollbar="false">
        <view class="kkgrid">
          <view v-for="item in homeData.packages" :key="item.name" class="kk3" aria-role="button" @touchstart="touch" @touchmove="drag" @tap="deal(item.name)">
            <view class="kkimgw"><image class="kkimg" mode="aspectFill" :src="item.photo" /><text v-if="item.tag" class="kktag" :class="{ g: item.tag === '限首次' }">{{ item.tag }}</text></view>
            <view class="kt">
              <view class="kn">{{ item.name }}</view><view class="kd">{{ item.desc }}</view>
              <view class="kp"><text class="yen">¥</text><text class="num">{{ item.price }}</text><text class="unit">/{{ item.unit }}</text></view>
            </view>
          </view>
        </view>
      </scroll-view>
    </view>
    <view v-if="hero" class="anxiang" @tap="emit('gift')">
      <image class="art" src="/static/care/gift.png" /><view class="ax"><view class="al1">{{ hero.gift[0] }}</view><view class="al2">{{ hero.gift[1] }}</view></view><view class="ab">一键赠送 ›</view>
    </view>
    <custom-catalog home :category="category" @select="emit('select', $event)"
      @service="emit('service', $event)" @retry="emit('retry')" @orders="emit('orders')" />
    <view v-if="homeData.people && people.length" class="bc-section recommendations">
      <view class="ch"><view><view class="st">优选执业陪诊师</view><view class="ss">认证上岗 · 服务有保障</view></view><view class="smore" @tap="emit('people')">查看全部 ›</view></view>
      <scroll-view scroll-x>
        <view class="cscroll">
          <view v-for="person in people" :key="person.name" class="ccard" @tap="emit('person', person.id)">
            <view class="ctop">
              <image lazy-load class="av" :src="'/static/care/' + person.avatar + '.png'" />
              <view class="cbase"><view class="cname">{{ person.name }}</view><view class="ctitle">{{ person.title }}</view><view class="cexp">{{ person.exp }}</view></view>
              <text v-if="person.score" class="cstar bc-star filled rating" aria-hidden="true" /><text class="crat">{{ person.score || '暂无评价' }}</text>
            </view>
            <view class="ctags"><text v-for="tag in person.tags" :key="tag" class="span">{{ tag }}</text></view>
            <view class="cbot"><view class="cprice">¥{{ person.price }}<text class="small">起</text></view><view class="cbtn">立即预约</view></view>
          </view>
        </view>
      </scroll-view>
    </view>
    <view v-if="hero" class="shsec" @tap="emit('shared')">
      <view class="shhead">
        <image class="art" lazy-load src="/static/care/shared.png" /><view class="shmask" />
        <view class="shcontent"><view class="shkicker">{{ hero.shared[0] }}</view><view class="shtitle">{{ hero.shared[1] }}</view><view class="shsub">{{ hero.shared[2] }}</view><view class="shmore">进入专区 ›</view></view>
      </view>
    </view>
    <view v-if="hero && showRecruitment" class="aentry" @tap="emit('join')">
      <image class="art" lazy-load src="/static/care/recruit.jpg" /><view class="amask" /><text class="abadge">{{ applied ? '已申请' : '招募中' }}</text>
      <view class="acont"><text class="b">服务人员入驻</text><text class="span">{{ hero.recruit }}</text><text class="i">{{ applied ? '查看进度' : '立即报名' }} ›</text></view>
    </view>
    <view class="promise">
      <view class="div" @tap="emit('pending', '服务保障')"><image class="art" :src="careIcons.shield" />服务保障</view>
      <view class="div" @tap="emit('pending', '实名认证')"><image class="art" :src="careIcons.check" />实名认证</view>
      <view><custom-consultation><view class="div"><image class="art" :src="careIcons.support" />联系客服</view></custom-consultation></view>
    </view>
    <picker aria-label="开发预览，切换地区和服务场景" :range="scenarios" @change="emit('scenario', $event.detail.value)">
      <view class="foot" aria-role="button">{{ appName }} · {{ hero ? hero.footer : "切换场景" }}</view>
    </picker>
    <custom-appearance-tab-bar current="/pages/index/index" />
    <custom-region panel />
    <!-- #endif -->
  </view>
</template>

<style scoped>
.hero { background:linear-gradient(155deg,var(--care-brand),#195842 45%,var(--care-accent)); border-radius:0 0 20px 20px; position:relative; overflow:hidden; padding:0 14px 16px; color:#fff; }
.hero .wm { position:absolute; right:-34px; top:10px; width:180px; height:160px; opacity:.16; z-index:1; pointer-events:none }
.hero .subline { display:flex; align-items:center; justify-content:space-between; padding:9px 2px 2px; position:relative; z-index:2; }
.hero .slogan { font-size:20px; font-weight:700; letter-spacing:1px; }
.trust { display:flex; align-items:center }
.trust .span { display:flex; align-items:center; font-size:11px; color:#fff; margin-left:7px; white-space:nowrap; }
.trust .art { width:12px; height:12px; margin-right:3px; filter:brightness(0) invert(1) }
.promo { position:relative; display:flex; align-items:center; height:88px; margin-top:11px; padding:0 12px; background:linear-gradient(115deg,#F3F8F5,#FFF4DC); border-radius:11px; overflow:hidden; box-shadow:0 4px 12px rgba(18,61,48,.18); z-index:2 }
.promo .pc { flex:1; position:relative; z-index:2 }
.promo .pt { font-size:15px; font-weight:700; color:var(--care-brand); line-height:1.35; }
.promo .pl { display:inline-block; margin-top:6px; font-size:11px; font-weight:700; color:#fff; background:var(--care-action); padding:3px 9px; border-radius:12px }
.promo .pf { position:absolute; right:2px; bottom:-6px; width:89px; height:96px; z-index:1 }
.quickentry { display:flex; margin:10px 12px 0; background:#fff; border-radius:14px; padding:14px 3px 12px; box-shadow:0 3px 12px rgba(26,90,71,.05); }
.quickitem { width:20%; display:flex; flex-direction:column; align-items:center;  }
.quickitem .qicon { width:44px; height:44px; border-radius:50%; background:var(--care-action); display:flex; align-items:center; justify-content:center; box-shadow:0 3px 7px rgba(26,90,71,.22) }
.quickitem .qicon .art { width:23px; height:23px; filter:brightness(0) invert(1) }
.quickitem .qn { font-size:12px; margin-top:7px; color:#243c30; }
/* #ifdef PEIZHEN_PREVIEW */
.kkgrid { display:flex; gap:9px; width:max-content; padding:3px 12px 5px; }
.kk3 { flex:none; width:209px; display:flex; align-items:center; background:white; border-radius:12px; padding:10px; box-shadow:0 2px 8px rgba(26,90,71,.05); }
.kkimgw { position:relative; flex-shrink:0 }
.kk3 .kktag { position:absolute; top:-3px; right:-4px; z-index:2; font-size:11px; color:#fff; background:#196b51; padding:1px 4px; border-radius:6px 6px 6px 0; box-shadow:0 1px 3px rgba(0,0,0,.12) }
.kk3 .kktag.g { background:#ffe2ab; color:#684212 }
.kk3 .kkimg { width:52px; height:52px; border-radius:7px; flex-shrink:0 }
.kk3 .kt { margin-left:7px; min-width:0; overflow:hidden }
.kk3 .kn { font-size:13px; font-weight:650; }
.kk3 .kd { font-size:11px; color:#64796e; margin-top:3px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.kk3 .kp { margin-top:5px; color:var(--care-price); white-space:nowrap }
.kk3 .kp .yen { font-size:11px; font-weight:700 }
.kk3 .kp .num { font-size:18px; font-weight:700 }
.kk3 .kp .unit { font-size:11px; color:#64796e; margin-left:4px; }
.kkhead { min-height:44px; font-size:16px; font-weight:650; padding:0 16px 9px; }
.anxiang { display:flex; align-items:center; margin:8px 12px 0; padding:9px 12px; background:linear-gradient(135deg,#F3F8F5,#FFF4DC); border-radius:12px; box-shadow:0 3px 12px rgba(26,90,71,.07) }
.anxiang .art { width:48px; height:48px; flex-shrink:0; margin-right:8px }
.anxiang .ax { flex:1; min-width:0; overflow:hidden }
.anxiang .al1 { font-size:11px; font-weight:600; color:var(--care-brand); }
.anxiang .al2 { font-size:11px; color:#8c6833; margin-top:3px; }
.anxiang .ab { padding:8px 10px; font-size:11px; color:white; background:#247a60; border-radius:18px; margin-left:4px; }
.deals { margin:16px 0 12px; padding:0; background:transparent; box-shadow:none; }
.st { font-size:15px; font-weight:600 }
.ss { font-size:11px; color:#62786c; margin-top:3px; }
.smore { color:#8f672f; font-size:12px; padding:5px 0 10px; }
.ch { display:flex; justify-content:space-between; align-items:flex-start; padding:0 12px 0 14px }
.cscroll { display:flex; gap:8px; width:max-content; margin-top:11px; padding-bottom:4px }
.ccard { min-width:186px; background:linear-gradient(160deg,#F6FBF8,#fff); border:1px solid var(--care-border); border-radius:10px; padding:10px; flex-shrink:0 }
.ctop { display:flex; align-items:center }
.ctop .av { width:36px; height:36px; border-radius:50%; background:#E4F1E9 }
.cbase { flex:1; margin-left:7px }
.cname { font-size:13px; font-weight:600 }
.ctitle { font-size:11px; color:#196b51; margin-top:2px }
.cexp { font-size:11px; color:#62786c; margin-top:2px; }
.cstar { font-size:12px; }
.crat { font-size:11px; color:#835918; font-weight:600 }
.ctags { margin-top:8px }
.ctags .span { font-size:11px; color:var(--care-brand); background:#E4F1E9; padding:2px 6px; border-radius:4px; margin-right:5px }
.cbot { display:flex; align-items:center; justify-content:space-between; margin-top:8px }
.cprice { font-size:17px; font-weight:700; color:var(--care-price) }
.cprice .small { font-size:11px; font-weight:400 }
.cbtn { font-size:11px; color:white; background:#25785d; padding:6px 11px; border-radius:18px; }
.promise { display:flex; justify-content:space-around; margin:10px 12px; background:#fff; border-radius:14px; padding:12px 0 }
.promise .div { display:flex; align-items:center; font-size:11px; color:var(--care-muted) }
.promise .art { width:17px; height:17px; margin-right:5px }
.aentry { position:relative; height:104px; margin:10px 12px 0; border-radius:14px; overflow:hidden; background:linear-gradient(135deg,#123D30,var(--care-brand)) }
.aentry>.art { position:absolute; left:0; top:0; width:100%; height:100% }
.amask { position:absolute; left:0; top:0; right:0; bottom:0; background:linear-gradient(90deg,rgba(8,52,40,.88),rgba(12,70,55,.5) 55%,rgba(12,70,55,.02)) }
.abadge { position:absolute; top:11px; right:12px; z-index:2; font-size:11px; color:#7A4A00; background:#E4C79A; padding:2px 7px; border-radius:10px }
.acont { position:relative; z-index:2; height:100%; padding:14px; display:flex; flex-direction:column; align-items:flex-start; justify-content:center }
.acont .b { font-size:17px; color:#fff; letter-spacing:1px }
.acont .span { font-size:11px; color:rgba(255,255,255,.82); margin-top:5px }
.acont .i { font-style:normal; margin-top:9px; background:linear-gradient(135deg,#F5A623,#E8871A); color:#482704; font-size:11px; font-weight:700; padding:5px 13px; border-radius:14px }
.foot { color:#6c8075; font-size:11px; text-align:center; padding:10px 0 18px; }
.shsec { margin:10px 12px 0; background:#fff; border-radius:14px; overflow:hidden; box-shadow:0 4px 14px rgba(160,90,30,.07) }
.shhead { position:relative; height:120px; overflow:hidden }
.shhead>.art { position:absolute; left:0; top:0; width:100%; height:100% }
.shmask { position:absolute; left:0; top:0; right:0; bottom:0; background:linear-gradient(90deg,rgba(74,38,16,.82),rgba(112,62,26,.45) 58%,rgba(112,62,26,.05)) }
.shcontent { position:relative; z-index:2; height:100%; padding:15px 14px; display:flex; flex-direction:column; align-items:flex-start; justify-content:center }
.shkicker { font-size:11px; color:#FFD9A0; letter-spacing:1px }
.shtitle { font-size:18px; font-weight:700; color:#fff; margin-top:4px }
.shsub { font-size:11px; color:rgba(255,255,255,.82); margin-top:5px }
.shmore { margin-top:8px; font-size:11px; color:#7A3E00; background:#FFD9A0; padding:3px 9px; border-radius:12px }

.promise .div { white-space:nowrap; }
.recommendations { padding-right:0; }
.ccard { width:186px; }
.acont .b { font-weight:700; }

.kk3 .kp { line-height:21px; }
.kkimgw { height:52px; }
/* #endif */
@media (max-width:340px) {
  .hero .slogan { font-size:18px; }
  .trust .span { margin-left:4px; }
  .trust .art { width:11px; height:11px; margin-right:2px; }
  .anxiang .al1, .anxiang .al2 { white-space:normal; }
}
.location { position:absolute; left:12px; width:calc(27vw - 16px); }
.subtitle { font-size:11px; font-weight:400; color:#f9e7c9; margin-top:2px; }
.touch { opacity:.76; }
/* #ifndef PEIZHEN_PREVIEW */
.care-page { padding-bottom:calc(26px + env(safe-area-inset-bottom)); }
.area-row { display:flex; align-items:center; gap:4px; font-size:12px; min-height:44px; }
.area-row text,.promo .pt { white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.pin { flex:none; width:10px; height:10px; border:1.5px solid; border-radius:50% 50% 50% 0; transform:rotate(-45deg); margin:0 2px 3px; }
.caret { border:4px solid transparent; border-top-color:white; margin-top:5px; }
.configured { position:relative; z-index:2; margin-top:11px; height:302rpx; border-radius:11px; overflow:hidden; }
.cover { width:100%; height:100%; display:block; }
.hero .subtitle { white-space:pre-wrap; overflow-wrap:anywhere; }
.promo .pc { min-width:0; padding-right:86px; }
.quickentry { display:grid; grid-template-columns:repeat(auto-fit,minmax(54px,1fr)); row-gap:14px; }
.quickitem { width:auto; text-align:center; }
.quickitem .qicon { margin:auto; }
@media (max-width:380px) {
  .quickentry.six { grid-template-columns:repeat(3,1fr); }
}
/* #endif */
</style>
