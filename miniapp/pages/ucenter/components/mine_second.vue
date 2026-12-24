<script setup>
import { badgeText } from '@/utils/orders.js'
import { careIcons } from '@/config/care-icons.js'

defineProps({
  appName: String, account: Object, epoch: Number, cards: Array, shortcuts: Array, links: Array,
  saving: Boolean, binding: Boolean, rolePanel: Boolean, scenarios: Array,
})
const emit = defineEmits([
  'shop', 'roles', 'dismiss', 'staff', 'login', 'logout', 'edit', 'avatar', 'phone', 'denied', 'failed',
  'member', 'cards', 'card', 'orders', 'family', 'saved', 'join', 'income', 'scenario',
])
const symbols = ['wallet', 'visit', 'watch', 'report']
</script>

<template>
  <view class="care-page care-second mine">
    <view class="care-header"><custom-page-header title="我的" /></view>
    <view class="user" style="--avatar-bg:#ffe4cb;--avatar-ink:#d07939" hover-class="bc-press" @tap="account ? emit('edit') : emit('login')">
      <custom-account-avatar size="112rpx" :key="epoch" :guest="!account" :src="account ? account.avatar : ''" :disabled="saving" @login="emit('login')" @choose="emit('avatar', $event)" />
      <view class="meta">
        <view class="name">{{ account ? account.nickname : '点击登录' }}</view>
        <view class="sub">{{ account ? '管理预约与服务进度' : '登录后查看订单与权益' }}</view>
      </view>
      <view v-if="account && account.allowed" class="staff" hover-class="bc-press" @tap.stop="emit('roles')">进入工作台 ›</view>
      <view v-else-if="account" class="edit">个人资料 ›</view>
    </view>
    <template v-if="account">
      <view class="paper vip">
        <view class="member" hover-class="bc-press" @tap="emit('member')">
          <image class="crown" src="/static/care/order-crown.svg" />
          <view class="meta"><view class="name">{{ account.level }}</view><view class="sub">查看等级和可用权益</view></view>
          <view class="pill">查看 ›</view>
        </view>
        <view class="links">
          <view class="item" hover-class="bc-press" @tap="emit('member','coupons')"><image src="/static/care/order-coupons.svg" /><view>优惠券<text class="qty">{{ account.coupons }}</text></view></view>
          <view class="item" hover-class="bc-press" @tap="emit('cards')"><image src="/static/care/order-passes.svg" /><view>我的卡券<text class="qty">{{ cards.length }}</text></view></view>
          <view class="item" hover-class="bc-press" @tap="emit('member','points')"><image src="/static/care/order-points.svg" /><view>我的积分<text class="qty">{{ account.points }}</text></view></view>
          <view class="item" hover-class="bc-press" @tap="emit('saved')"><image src="/static/care/order-saved.svg" />我的收藏</view>
        </view>
      </view>
      <view class="paper orders">
        <view class="all" hover-class="bc-press" aria-role="button" @tap="emit('orders','全部')">
          <text class="caption">陪诊订单</text>全部订单 {{ account.orders }} ›
        </view>
        <view class="links">
          <view v-for="(entry,i) in shortcuts" :id="'shortcut-' + i" :key="entry.name" class="item oentry"
            hover-class="bc-press" aria-role="button" @tap="emit('orders',entry.name)">
            <view class="icon">
              <image :src="'/static/care/order-' + symbols[i] + '.svg'" />
              <text v-if="entry.count" class="badge" :class="entry.icon">{{ badgeText(entry.count) }}</text>
            </view>
            {{ entry.name }}
          </view>
        </view>
      </view>
      <view class="paper family" hover-class="bc-press" @tap="emit('family')">
        <view class="icon"><image class="art" :src="careIcons.document" /></view>
        <view class="meta"><view class="caption">家庭档案</view><view class="sub">查看和维护家人档案</view></view>
        <text>管理档案 ›</text>
      </view>
      <view class="paper gift" hover-class="bc-press" @tap="emit('shop')">
        <image class="crown" src="/static/care/order-crown.svg" />
        <view class="meta"><view class="caption">陪诊次卡</view><view class="sub">查看可选套餐和适用项目</view></view>
        <view class="pill">去选购 ›</view>
      </view>
    </template>
    <view class="paper menu">
      <view class="caption">更多服务</view>
      <custom-consultation><view class="mi" hover-class="bc-press"><image class="art" :src="careIcons.support" /><text class="mn">联系客服</text><image class="marrow" :src="careIcons.arrow" /></view></custom-consultation>
      <navigator class="mi" hover-class="bc-press" url="/pages/ucenter/organization"><image class="art" :src="careIcons.about" /><text class="mn">关于{{ appName }}</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <navigator class="mi" hover-class="bc-press" :class="{ end: !links.length }" url="/pages/ucenter/feedback"><image class="art" :src="careIcons.document" /><text class="mn">意见反馈</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <custom-page-link v-for="(link,i) in links" :key="link.id" :link="link"><view class="mi" :class="{ end: i === links.length - 1 }" hover-class="bc-press"><text class="mn">{{ link.name }}</text><image class="marrow" :src="careIcons.arrow" /></view></custom-page-link>
    </view>
    <view v-if="account" class="paper menu">
      <custom-phone-authorization :key="epoch" label="验证账号手机" :disabled="binding" @authorized="emit('phone', $event)"
        @denied="emit('denied')" @failed="emit('failed')">
        <view class="mi phone" hover-class="bc-press"><image class="art" :src="careIcons.mobile" /><text class="mn">{{binding ? '正在验证…' : account.hasMobile ? '更换手机号' : '绑定手机号'}}</text></view>
      </custom-phone-authorization>
      <view class="mi end" hover-class="bc-press" @tap="emit('edit')"><image class="art" :src="careIcons.settings" /><text class="mn">账号设置</text><image class="marrow" :src="careIcons.arrow" /></view>
    </view>
    <view v-if="account && (account.identity.title || account.hasIncome)" class="paper menu">
      <view class="caption">合作与入驻</view>
      <view v-if="account && account.identity.title" class="mi join" hover-class="bc-press" @tap="emit('join')">
        <image class="art" :src="careIcons.shield" /><text class="mn">{{ account.identity.title }}</text><text class="mbadge">{{ account.identity.badge }}</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <view v-if="account && account.hasIncome" class="mi income" hover-class="bc-press" @tap="emit('income')"><image class="art" :src="careIcons.pass" /><text class="mn">我的收入</text><image class="marrow" :src="careIcons.arrow" /></view>
    </view>
    <view v-if="account" class="logout" @tap="emit('logout')">退出登录</view>
    <picker :range="scenarios" @change="emit('scenario', $event.detail.value)"><view class="tools">开发预览 · 测试场景与外观</view></picker>
    <custom-panel v-if="rolePanel && account && account.allowed" second title="切换身份" @close="emit('dismiss')">
      <view class="identity-row current-role" aria-disabled="true">
        <image :src="careIcons.person" aria-hidden="true" />
        <text class="bc-grow">用户端</text>
        <image class="tick" :src="careIcons.check" aria-hidden="true" />当前身份
      </view>
      <view class="identity-row tostaff" hover-class="bc-press" aria-role="button" @tap="emit('staff')">
        <image :src="careIcons.work" aria-hidden="true" />
        <view class="bc-grow">服务人员<view class="role-state">{{ account.identity.badge }}</view></view>
        <text class="bc-link">进入工作台</text><image class="arrow" :src="careIcons.arrow" aria-hidden="true" />
      </view>
    </custom-panel>
    <custom-appearance-tab-bar current="/pages/ucenter/index" />
  </view>
</template>

<style scoped>
.mine { background:linear-gradient(152deg,#fff5e2,#fbf6f4 48%,#f6f7f9 88%) no-repeat,#f6f7f9; background-size:100% 920rpx; font-size:max(12px,24rpx); color:var(--care-text); }
.user,.all,.member,.links,.item,.mi,.family,.gift,.identity-row,.icon { display:flex; align-items:center; }
.user { min-height:182rpx; padding:0 32rpx; }
.meta { flex:1; min-width:0; padding:0 15rpx 0 21rpx; overflow-wrap:anywhere; }
.name { font-size:34rpx; font-weight:650; line-height:1.4; }
.sub { font-size:max(11px,22rpx); color:#756b62; margin-top:10rpx; line-height:1.4; }
.edit,.all,.mdesc,.logout,.tools { color:var(--care-muted); }
.staff { color:var(--care-link); line-height:44px; }
.paper { margin:0 28rpx 22rpx; background:white; border-radius:28rpx; }
.vip { background:#fffcf6; overflow:hidden; }
.member,.gift { padding:0 23rpx; min-height:140rpx; background:linear-gradient(105deg,#fff2cf,#f9ddbc); color:#89501f; }
.member .sub,.gift .sub { color:#885d35; }
.crown { width:78rpx; height:78rpx; flex:none; }
.pill { border-radius:50px; background:linear-gradient(135deg,#ee9744,#ec7d35); color:white; font-size:25rpx; padding:14rpx 23rpx; }
.links { justify-content:space-around; }
.item { flex-direction:column; flex:1; justify-content:center; min-width:0; font-size:max(12px,23rpx); gap:13rpx; min-height:156rpx; color:#544b44; }
.vip .item { position:relative; }
.vip .item>image { width:44rpx; height:44rpx; }
.qty { color:#975924; font-size:max(10px,21rpx); font-weight:600; position:absolute; top:12rpx; left:58%; background:#fff5dd; border:1px solid #fffcf6; padding:1rpx 8rpx; border-radius:26rpx; max-width:40%; overflow-wrap:anywhere; font-variant-numeric:tabular-nums; }
.all { justify-content:space-between; min-height:max(44px,94rpx); padding:0 26rpx; }
.caption { font-size:max(15px,29rpx); font-weight:650; color:var(--care-text); }
.orders .links { padding-bottom:16rpx; }
.oentry { min-height:146rpx; gap:19rpx; }
.icon { background:#fdf6f0; width:76rpx; height:76rpx; border-radius:23rpx; position:relative; justify-content:center; flex:none; }
.icon image { width:40rpx; height:40rpx; }
.badge { position:absolute; top:-9rpx; left:70%; background:#157e60; color:white; font:600 max(10px,21rpx)/1.42 sans-serif; padding:0 8rpx; min-width:16rpx; text-align:center; border:2px solid white; border-radius:32rpx; font-variant-numeric:tabular-nums; }
.orderPay { background:#cd510f; }
.orderDone { color:#585858; background:#ececec; }
.family { min-height:140rpx; padding:0 22rpx; color:#9a612f; }
.gift { min-height:128rpx; background:linear-gradient(120deg,#fff2da,#fce5d4); }
.gift .caption { color:#9c571f; }
.menu { padding:8rpx 26rpx; }
.menu .caption { padding:22rpx 0 10rpx; }
.mi { min-height:max(44px,96rpx); border-bottom:1px solid #f5f4f2; font-size:max(13px,26rpx); gap:18rpx; overflow-wrap:anywhere; }
.mi:last-child,.end { border:none; }
.art { width:35rpx; height:35rpx; filter:sepia(1) saturate(1.3); }
.mi .art { background:#fff8f2; border-radius:12rpx; padding:9rpx; }
.mn { flex:1; }
.marrow,.arrow { width:22rpx; height:22rpx; }
.mbadge { font-size:24rpx; color:var(--care-link); }
.logout,.tools { text-align:center; line-height:46px; }
.identity-row { min-height:116rpx; gap:20rpx; }
.identity-row image { width:38rpx; height:38rpx; }
@media(max-width:340px){ .paper { margin-inline:20rpx; } .pill { padding:13rpx 15rpx; } }
</style>
