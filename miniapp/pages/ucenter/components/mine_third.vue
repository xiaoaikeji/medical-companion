<script setup>
import { careIcons } from '@/config/care-icons.js'
import { badgeText } from '@/utils/orders.js'

defineProps({
  appName: String, account: Object, epoch: Number, cards: Array, shortcuts: Array, links: Array,
  saving: Boolean, binding: Boolean, rolePanel: Boolean, scenarios: Array,
})
const emit = defineEmits([
  'roles', 'dismiss', 'staff', 'login', 'logout', 'edit', 'avatar', 'phone', 'denied', 'failed',
  'member', 'cards', 'card', 'orders', 'family', 'saved', 'join', 'income', 'scenario',
])
</script>

<template>
  <view class="care-page mine-page">
    <view class="care-header"><custom-page-header title="我的" /></view>
    <view class="card hero-card">
      <view class="profile-row">
        <custom-account-avatar :key="epoch" :guest="!account" :src="account ? account.avatar : ''"
          :disabled="saving" @login="emit('login')" @choose="emit('avatar', $event)" />
        <view v-if="!account" class="profile-info login" hover-class="pressed" aria-role="button" @tap="emit('login')">
          <view class="nick-name">点击登录 ›</view>
          <view class="muted">登录后查看订单与权益</view>
        </view>
        <view v-else class="profile-info">
          <view class="nickname" hover-class="pressed" aria-role="button" @tap="emit('edit')">
            <text class="nick-name">{{ account.nickname || '微信用户' }}</text><text class="edit">编辑 ›</text>
          </view>
          <view class="badge-row">
            <view class="pill-hit" aria-role="button" hover-class="pressed" @tap="emit('member')">
              <text class="member-pill">{{ account.level }} ›</text>
            </view>
            <view v-if="account.allowed" class="pill-hit" aria-role="button" hover-class="pressed" @tap="emit('roles')">
              <text class="roles-pill">进入工作台 ›</text>
            </view>
          </view>
        </view>
      </view>
      <view v-if="account" class="asset-row">
        <view class="asset" hover-class="pressed" aria-role="button" @tap="emit('member', 'coupons')">
          <view class="number">{{ account.coupons }}</view>优惠券
        </view>
        <view class="asset" hover-class="pressed" aria-role="button" @tap="emit('cards')">
          <view class="number">{{ cards.length }}</view>我的卡券
        </view>
        <view class="asset" hover-class="pressed" aria-role="button" @tap="emit('member', 'points')">
          <view class="number">{{ account.points }}</view>积分
        </view>
      </view>
    </view>
    <template v-if="account">
      <view class="card order-card">
        <view class="section-head" hover-class="pressed" aria-role="button" @tap="emit('orders', '全部')">
          <text class="section-title">我的订单</text><text class="muted">全部订单 {{ account.orders }} ›</text>
        </view>
        <view class="shortcut-grid">
          <view v-for="entry in shortcuts" :key="entry.name" class="shortcut" hover-class="pressed" aria-role="button"
            @tap="emit('orders', entry.name)">
            <view class="order-icon">
              <image class="symbol" :src="careIcons[entry.icon]" mode="aspectFit" />
              <text v-if="entry.count" class="count" :class="entry.icon">{{ badgeText(entry.count) }}</text>
            </view>
            {{ entry.name }}
          </view>
        </view>
      </view>
      <view v-if="cards.length" class="card">
        <view class="section-head" hover-class="pressed" aria-role="button" @tap="emit('cards')">
          <text class="section-title">我的卡券</text><text class="muted">查看全部 ›</text>
        </view>
        <view v-for="card in cards.slice(0, 2)" :key="card.id" class="row card-row" hover-class="pressed"
          aria-role="button" @tap="emit('card', card.id)">
          <image class="icon" :src="careIcons[card.icon]" mode="aspectFit" />
          <view class="grow">{{ card.name }}<view class="muted">{{ card.balance }}</view></view>
          <image class="arrow" :src="careIcons.arrow" />
        </view>
      </view>
      <view class="card">
        <view class="section-head"><text class="section-title">常用服务</text></view>
        <view class="row" hover-class="pressed" aria-role="button" @tap="emit('family')">
          <image class="icon" :src="careIcons.person" /><text class="grow">常用就诊人</text><image class="arrow" :src="careIcons.arrow" />
        </view>
        <view class="row" hover-class="pressed" aria-role="button" @tap="emit('saved')">
          <image class="icon" :src="careIcons.favorite" /><text class="grow">我的收藏</text><image class="arrow" :src="careIcons.arrow" />
        </view>
        <view v-if="account.identity.title" class="row" hover-class="pressed" aria-role="button" @tap="emit('join')">
          <image class="icon" :src="careIcons.shield" /><text class="grow">{{ account.identity.title }}</text>
          <text class="status">{{ account.identity.badge }}</text><image class="arrow" :src="careIcons.arrow" />
        </view>
        <view v-if="account.hasIncome" class="row" hover-class="pressed" aria-role="button" @tap="emit('income')">
          <image class="icon" :src="careIcons.pass" /><text class="grow">我的收入</text><image class="arrow" :src="careIcons.arrow" />
        </view>
      </view>
    </template>
    <view class="card menu">
      <custom-consultation>
        <view class="row" hover-class="pressed">
          <image class="icon" :src="careIcons.support" /><text class="grow">联系客服</text><image class="arrow" :src="careIcons.arrow" />
        </view>
      </custom-consultation>
      <navigator class="row" hover-class="pressed" url="/pages/ucenter/organization">
        <image class="icon" :src="careIcons.about" /><text class="grow">关于{{ appName }}</text><image class="arrow" :src="careIcons.arrow" />
      </navigator>
      <navigator class="row" hover-class="pressed" url="/pages/ucenter/feedback">
        <image class="icon" :src="careIcons.document" /><text class="grow">意见反馈</text><image class="arrow" :src="careIcons.arrow" />
      </navigator>
      <custom-page-link v-for="link in links" :key="link.id" :link="link">
        <view class="row" :hover-class="link.link_type === 'none' ? 'none' : 'pressed'">
          <image v-if="link.icon" class="icon" :src="link.icon" mode="aspectFit" /><text class="grow">{{ link.name }}</text>
          <image v-if="link.link_type !== 'none'" class="arrow" :src="careIcons.arrow" />
        </view>
      </custom-page-link>
    </view>
    <view v-if="account" class="card menu">
      <custom-phone-authorization :key="epoch" label="验证账号手机" :disabled="binding"
        @authorized="emit('phone', $event)" @denied="emit('denied')" @failed="emit('failed')">
        <view class="row" hover-class="pressed">
          <image class="icon" :src="careIcons.mobile" /><text class="grow">{{ binding ? '正在验证…' : account.hasMobile ? '更换手机号' : '绑定手机号' }}</text>
          <image class="arrow" :src="careIcons.arrow" />
        </view>
      </custom-phone-authorization>
      <view class="row" hover-class="pressed" aria-role="button" @tap="emit('edit')">
        <image class="icon" :src="careIcons.settings" /><text class="grow">账号设置</text><image class="arrow" :src="careIcons.arrow" />
      </view>
    </view>
    <view v-if="account" class="card logout" hover-class="pressed" aria-role="button" @tap="emit('logout')">退出登录</view>
    <picker :range="scenarios" @change="emit('scenario', $event.detail.value)"><view class="tools">开发预览 · 测试场景与外观</view></picker>
    <custom-panel v-if="rolePanel && account && account.allowed" title="切换身份" @close="emit('dismiss')">
      <view class="row current" aria-disabled="true">
        <image class="icon" :src="careIcons.person" /><text class="grow">用户端</text>当前身份
      </view>
      <view class="row" hover-class="pressed" aria-role="button" @tap="emit('staff')">
        <image class="icon" :src="careIcons.work" />
        <view class="grow">服务人员<view class="muted">{{ account.identity.badge }}</view></view>
        <text class="edit">进入工作台 ›</text>
      </view>
    </custom-panel>
    <custom-appearance-tab-bar current="/pages/ucenter/index" />
  </view>
</template>

<style scoped>
.mine-page { background:linear-gradient(#dcf7f6,#f4f5f9 500rpx); font-size:max(14px,28rpx); color:#272d32; overflow-wrap:anywhere; }
.mine-page .care-header { background:white; }
.card { margin:20rpx 24rpx 0; padding:0 26rpx 8rpx; background:white; border-radius:20rpx; box-shadow:0 5rpx 20rpx #293a4208; }
.hero-card { padding:18rpx 26rpx; --avatar-bg:#ddf4f2; --avatar-ink:#188983; }
.profile-row,.nickname,.badge-row,.pill-hit,.asset-row,.section-head,.row,.shortcut-grid { display:flex; align-items:center; }
.profile-row { gap:22rpx; }
.profile-info,.grow { flex:1; min-width:0; }
.login,.nickname,.pill-hit,.section-head,.asset,.logout,.tools { min-height:44px; }
.nickname,.section-head { justify-content:space-between; gap:12rpx; }
.nick-name { font-size:max(17px,36rpx); font-weight:650; min-width:0; }
.edit,.muted,.badge-row,.section-head,.asset,.shortcut,.status,.tools { font-size:max(12px,24rpx); }
.muted,.asset,.tools { color:#636d77; }
.edit { flex:none; color:#116d68; }
.badge-row { flex-wrap:wrap; gap:0 14rpx; margin-top:-6rpx; }
.pill-hit { max-width:100%; }
.member-pill,.roles-pill,.status { padding:8rpx 18rpx; font-weight:550; border-radius:40rpx; }
.member-pill { color:#994707; background:#fff3df; }
.roles-pill { color:#fff; background:#10807a; }
.asset-row { border-top:1px solid #edf2f3; padding-top:20rpx; margin-top:14rpx; align-items:stretch; }
.asset,.shortcut { flex:1; min-width:0; text-align:center; }
.number { font-weight:650; color:#172e35; font-size:max(17px,36rpx); font-variant-numeric:tabular-nums; }
.section-title { font-weight:650; font-size:max(15px,30rpx); }
.shortcut { padding:10rpx 0 20rpx; }
.order-icon { position:relative; width:max(26px,56rpx); height:max(26px,56rpx); margin:0 auto 12rpx; }
.symbol { width:100%; height:100%; }
.count { position:absolute; top:-9rpx; left:68%; white-space:nowrap; color:white; background:#e45622; border:1px solid white; border-radius:24rpx; padding:0 8rpx; font-size:max(10px,20rpx); font-weight:600; }
.orderDate,.orderClock { background:#10807a; }
.orderDone { background:#667583; }
.menu { padding-top:8rpx; }
.row { gap:18rpx; min-height:max(46px,94rpx); padding:12rpx 0; line-height:1.5; }
.card-row { border-top:1px solid #f0f2f5; }
.icon { flex:none; width:max(20px,42rpx); height:max(20px,42rpx); }
.arrow { flex:none; width:24rpx; height:24rpx; }
.status,.current { color:#126e6b; background:#e8f7f5; }
.current { padding:20rpx; border-radius:18rpx; }
.logout,.tools { display:flex; justify-content:center; align-items:center; padding:10rpx; }
.tools { margin-bottom:16rpx; }
.pressed { opacity:.72; }
</style>
