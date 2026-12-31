<script setup>
import { careIcons } from '@/config/care-icons.js'

let previewMenu = false
let guestNote = '登录后可查看本人资料和管理手机号。'
// #ifdef PEIZHEN_PREVIEW
previewMenu = true
guestNote = '登录后查看订单与权益'
// #endif
defineProps({
  account: Object, epoch: [Number, String], back: Boolean, showBar: { type: Boolean, default: true },
  familyReady: Boolean, links: Array, saving: Boolean, binding: Boolean, benefits: Array,
  // #ifndef PEIZHEN_PREVIEW
  staffLabel: String, walletEntry: Boolean,
  // #endif
  // #ifdef PEIZHEN_PREVIEW
  appName: String, cards: Array, shortcuts: Array, rolePanel: Boolean, scenarios: Array,
  // #endif
})
const emit = defineEmits([
  'login', 'logout', 'edit', 'avatar', 'phone', 'denied', 'failed', 'family', 'saved', 'member', 'orders',
  // #ifndef PEIZHEN_PREVIEW
  'settings', 'identity', 'wallet',
  // #endif
  // #ifdef PEIZHEN_PREVIEW
  'roles', 'dismiss', 'staff', 'cards', 'card', 'join', 'income', 'scenario',
  // #endif
])
</script>

<template>
  <view class="care-page">
    <view class="care-header"><custom-page-header title="我的" inverse :back="back" /></view>
    <view class="uhero">
      <view class="umain" :class="{ dual: account && account.allowed }" @tap="account ? emit('edit') : emit('login')">
        <custom-account-avatar :key="epoch" :guest="!account" :src="account ? account.avatar : ''" :disabled="saving" @login="emit('login')" @choose="emit('avatar', $event)" />
        <view class="umeta">
          <view class="uname">{{ account ? account.nickname : '点击登录' }}</view>
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <view v-if="account && account.allowed" class="role-caption">
            <text>用户端</text>
            <text class="member-link" aria-role="button" hover-class="touch" @tap.stop="emit('member')">{{ account.level }} ›</text>
          </view>
          <!-- #endif -->
          <view v-if="!account || !account.allowed" class="usub">{{ account ? '完善资料，享受专属服务' : guestNote }}</view>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="account && account.allowed" class="role-switch" aria-role="button" hover-class="role-pressed"
          :hover-start-time="0" @tap.stop="emit('roles')">
          <view class="role-face"><image :src="careIcons.swap" aria-hidden="true" />进入工作台</view>
        </view>
        <view v-else-if="account" class="ubadge" hover-class="touch" @tap.stop="emit('member')">{{account.level}}</view>
        <!-- #endif -->
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="account" class="ustats">
        <view class="ustat" hover-class="touch" @tap="emit('member', 'coupons')"><text class="b">{{account.coupons}}</text><text class="span">优惠券</text></view><view class="udiv" />
        <view class="ustat" hover-class="touch" @tap="emit('cards')"><text class="b">{{ cards.length }}</text><text class="span">我的卡券</text></view><view class="udiv" />
        <view class="ustat" hover-class="touch" @tap="emit('member', 'points')"><text class="b">{{account.points}}</text><text class="span">积分</text></view>
      </view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="account && benefits?.length" class="ustats">
        <view v-for="link in benefits" :key="link.tab" class="ustat" hover-class="touch" aria-role="button" @tap="emit('member', link.tab)">
          <image class="benefit-icon" :src="link.icon" mode="aspectFit" /><text class="span">{{ link.title }}</text>
        </view>
      </view>
      <!-- #endif -->
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <template v-if="account">
      <view class="bc-panel sec">
        <view class="sh" hover-class="touch" aria-role="button" @tap="emit('orders', '全部')"><view class="st">我的订单</view><view class="smore">全部订单 {{account.orders}} ›</view></view>
        <view class="oentries">
          <view v-for="entry in shortcuts" :key="entry.name" class="oentry" hover-class="touch" aria-role="button" @tap="emit('orders', entry.name)">
            <view class="order-icon">
              <image class="art" :src="careIcons[entry.icon]" />
              <text v-if="entry.count" class="badge" :class="entry.icon">{{ entry.count > 99 ? '99+' : entry.count }}</text>
            </view>
            <text class="span">{{ entry.name }}</text>
          </view>
        </view>
      </view>
      <view class="bc-panel sec">
        <view class="sh" hover-class="touch" aria-role="button" @tap="emit('cards')"><view class="st">我的卡券</view><view class="smore">查看全部 ›</view></view>
        <view v-for="card in cards" :key="card.id" class="citem" hover-class="touch" aria-role="button" @tap="emit('card', card.id)">
          <image class="art" :src="careIcons[card.icon]" />
          <view class="ci"><text class="cin">{{ card.name }}</text><text class="cid">{{ card.balance }}</text></view>
          <image class="ca" :src="careIcons.arrow" />
        </view>
      </view>
    </template>
    <!-- #endif -->
    <view v-if="account && (previewMenu || familyReady)" class="bc-panel sec menu">
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view class="mi" hover-class="touch" aria-role="button" @tap="emit('orders')"><image class="art" :src="careIcons.calendar" /><text class="mn">我的订单</text><image class="marrow" :src="careIcons.arrow" /></view>
      <!-- #endif -->
      <view class="mi family" hover-class="touch" @tap="emit('family')"><image class="art" :src="careIcons.person" /><text class="mn">常用就诊人</text><text class="mdesc">管理家人就诊信息</text><image class="marrow" :src="careIcons.arrow" /></view>
      <view class="mi saved end" hover-class="touch" @tap="emit('saved')"><image class="art" :src="careIcons.favorite" /><text class="mn">我的收藏</text><image class="marrow" :src="careIcons.arrow" /></view>
    </view>
    <view v-if="previewMenu || links.length" class="bc-panel sec menu">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="account && account.identity.title" class="mi join" hover-class="touch" @tap="emit('join')">
        <image class="art" :src="careIcons.shield" /><text class="mn">{{ account.identity.title }}</text><text class="mbadge">{{ account.identity.badge }}</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <view v-if="account && account.hasIncome" class="mi income" hover-class="touch" @tap="emit('income')"><image class="art" :src="careIcons.pass" /><text class="mn">我的收入</text><image class="marrow" :src="careIcons.arrow" /></view>
      <custom-consultation><view class="mi" hover-class="touch"><image class="art" :src="careIcons.support" /><text class="mn">联系客服</text><image class="marrow" :src="careIcons.arrow" /></view></custom-consultation>
      <navigator class="mi" hover-class="touch" url="/pages/ucenter/organization"><image class="art" :src="careIcons.about" /><text class="mn">关于{{ appName }}</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <navigator class="mi" hover-class="touch" :class="{ end: !links.length }" url="/pages/ucenter/feedback"><image class="art" :src="careIcons.document" /><text class="mn">意见反馈</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <!-- #endif -->
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <custom-page-link v-for="(link,i) in links" :key="link.id" :link="link">
        <view class="mi" :class="{ end: i === links.length - 1 }" :hover-class="link.link_type === 'none' ? 'none' : 'touch'">
          <image v-if="link.icon" class="art" :src="link.icon" mode="aspectFit" />
          <text class="mn">{{ link.name }}</text>
          <image v-if="previewMenu || link.link_type !== 'none'" class="marrow" :src="careIcons.arrow" />
        </view>
      </custom-page-link>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view class="configured-menu">
        <custom-page-link v-for="link in links" :key="link.id" :link="link">
          <view class="menu-item" :hover-class="link.link_type === 'none' ? 'none' : 'touch'">
            <image class="art" :src="link.icon" mode="aspectFit" />
            <text>{{ link.name }}</text>
          </view>
        </custom-page-link>
      </view>
      <!-- #endif -->
    </view>
    <view v-if="account && (previewMenu || account.ready)" class="bc-panel sec menu">
      <custom-phone-authorization :key="epoch" label="验证账号手机" :disabled="binding" @authorized="emit('phone', $event)"
        @denied="emit('denied')" @failed="emit('failed')">
        <view class="mi phone" hover-class="touch"><image class="art" :src="careIcons.mobile" /><text class="mn">{{binding ? '正在验证…' : account.hasMobile ? '更换手机号' : '绑定手机号'}}</text></view>
      </custom-phone-authorization>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view class="mi end" hover-class="touch" @tap="emit('edit')"><image class="art" :src="careIcons.settings" /><text class="mn">账号设置</text><image class="marrow" :src="careIcons.arrow" /></view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="walletEntry" class="mi live-wallet" aria-role="button" hover-class="touch" @tap="emit('wallet')">
        <image class="art" :src="careIcons.work" /><text class="mn">我的收入</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <view v-if="staffLabel" class="mi live-identity" aria-role="button" hover-class="touch" @tap="emit('identity')">
        <image class="art" :src="careIcons.work" /><text class="mn">{{ staffLabel }}</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <view class="mi end live-settings" aria-role="button" hover-class="touch" @tap="emit('settings')">
        <image class="art" :src="careIcons.settings" /><text class="mn">账号设置</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <!-- #endif -->
    </view>
    <view v-if="account" class="logout" @tap="emit('logout')">退出登录</view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <picker :range="scenarios" @change="emit('scenario', $event.detail.value)"><view class="tools">开发预览 · 测试场景与外观</view></picker>
    <custom-panel v-if="rolePanel && account && account.allowed" title="切换身份" @close="emit('dismiss')">
      <view class="identity-row current-role" aria-disabled="true">
        <image class="identity-icon" :src="careIcons.person" aria-hidden="true" />
        <text class="bc-grow">用户端</text>
        <image class="identity-icon tick" :src="careIcons.check" aria-hidden="true" />当前身份
      </view>
      <view class="identity-row tostaff" hover-class="bc-press" aria-role="button" @tap="emit('staff')">
        <image class="identity-icon" :src="careIcons.work" aria-hidden="true" />
        <view class="bc-grow">服务人员<view class="role-state">{{ account.identity.badge }}</view></view>
        <text class="bc-link">进入工作台</text><image class="identity-icon arrow" :src="careIcons.arrow" aria-hidden="true" />
      </view>
    </custom-panel>
    <!-- #endif -->
    <custom-appearance-tab-bar v-if="showBar" current="/pages/ucenter/index" />
  </view>
</template>

<style scoped>
.sec { padding:var(--care-gutter) 14px; }
.sh { display:flex; justify-content:space-between; align-items:center; min-height:36px; }
.st { font-size:16px; font-weight:650; }
.ss { font-size:10px; color:#93A69A; margin-top:2px }
.smore { font-size:12px; color:#90672e; }
.uhero { background:var(--care-hero); padding:20px 16px 0; color:white; border-radius:0 0 20px 20px; }
.umain { display:flex; align-items:center }
.umain .av { width:56px; height:56px; flex:none; border:2px solid rgba(255,255,255,.6); }
.umeta { flex:1; margin:0 8px 0 10px; }
.uname { font-size:17px; font-weight:600 }
.usub { font-size:12px; color:#d4ebdf; margin-top:4px; }
.ubadge { font-size:12px; background:rgba(255,229,180,.09); padding:4px 10px; border-radius:15px; color:#ffe3af; border:1px solid rgba(255,229,180,.42); }
.ustats { display:flex; margin-top:16px; padding:12px 0 14px }
.ustat { flex:1; text-align:center }
.ustat .b { font-size:19px; display:block; font-weight:650; margin-bottom:3px; }
.ustat .span { font-size:12px; color:#e4f1e9; }
.benefit-icon { display:block; width:22px; height:22px; margin:0 auto 4px; background:#fff6df; padding:4px; border-radius:50%; }
.udiv { width:1px; height:24px; background:rgba(255,255,255,.15); margin-top:4px }
.oentries { display:flex; margin:10px -5px 0; }
.oentry { flex:1; min-width:0; display:flex; flex-direction:column; align-items:center; color:#405b4b; font-size:12px; padding:9px 0 3px; }
.order-icon { position:relative; width:24px; height:24px; }
.order-icon .art { display:block; width:100%; height:100%; }
.oentry .span { margin-top:6px; }
.badge {
  position:absolute;
  left:100%;
  top:-7px;
  min-width:16px;
  padding:0 4px;
  box-sizing:border-box;
  line-height:16px;
  text-align:center;
  font-size:11px;
  font-weight:600;
  font-variant-numeric:tabular-nums;
  white-space:nowrap;
  color:white;
  background:#197558;
  border-radius:10px;
}
.badge.orderPay { background:#c4531d; }
.badge.orderDone { color:#53645e; background:#e8eeeb; }
.citem { display:flex; align-items:center; padding:10px 0; border-bottom:1px solid var(--care-border) }
.citem:last-child { border:none }
.citem .art:first-child { width:26px; height:26px }
.citem .ci { flex:1; margin-left:8px; display:flex; flex-direction:column }
.citem .cin { font-size:14px; font-weight:500; }
.citem .cid { font-size:11px; color:#637b6e; margin-top:3px; }
.citem .ca { width:12px; height:12px; opacity:.5 }
.menu { padding:4px 12px }
/* #ifndef PEIZHEN_PREVIEW */
.configured-menu { display:grid; grid-template-columns:repeat(4,minmax(0,1fr)); gap:16px 4px; padding:10px 0; }
.menu-item { display:flex; flex-direction:column; align-items:center; gap:7px; font-size:13px; line-height:18px; text-align:center; overflow-wrap:anywhere; }
.menu-item .art { width:25px; height:25px; }
/* #endif */
.mi { display:flex; align-items:center; min-height:49px; border-bottom:1px solid #edf2ef; }
.mi.end { border:none }
.mi .art { width:21px; height:21px; margin-right:9px }
.mn { min-width:0; font-size:14px; color:#233d30; overflow-wrap:anywhere; }
.mbadge { font-size:10px; color:#896028; background:#fff2da; padding:3px 6px; border-radius:5px; margin-left:7px; }
.mdesc { flex:1; text-align:right; font-size:11px; color:#6b8074; margin-left:8px; }

.logout { margin:14px 12px; background:#fff; border-radius:12px; text-align:center; padding:12px; color:#D96B3B; font-size:13px }
.umain:last-child { padding-bottom:20px; }
.umeta { min-width:0; }
.uname { white-space:nowrap; text-overflow:ellipsis; overflow:hidden; }
.ubadge { flex:none; }

.mi .marrow { width:12px; height:12px; opacity:.55; margin:0 0 0 auto; flex:none; }
.ustats { line-height:1.25; }
.tools { text-align:center; font-size:11px; color:var(--care-muted); padding:15px; }
.touch { opacity:.68; }
.dual .uname { white-space:normal; overflow-wrap:anywhere; display:-webkit-box; -webkit-box-orient:vertical; -webkit-line-clamp:2; }
.role-caption { display:flex; flex-wrap:wrap; align-items:center; gap:2px 7px; margin-top:3px; font-size:12px; color:#e1f1e9; }
.member-link { color:#ffe3af; padding:3px 0; white-space:nowrap; }
.identity-row { display:flex; gap:8px; align-items:center; padding:14px; border-radius:14px; font-size:13px; }
.identity-row .identity-icon { width:22px; height:22px; flex:none; }
.identity-row .bc-grow { font-size:16px; font-weight:600; }
.current-role { color:#526b5f; background:#f2f6f4; }
.current-role .tick { width:17px; height:17px; }
.tostaff { margin-top:10px; border:1px solid #a6cabc; }
.tostaff .arrow { width:13px; height:13px; }
.role-state { margin-top:3px; color:#536e60; font-size:12px; font-weight:400; }
@media(max-width:350px) {
  .role-caption { gap:1px 5px; }
}
</style>
