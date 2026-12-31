<script setup>
import { computed } from 'vue'
import { careIcons } from '@/config/care-icons.js'

const props = defineProps({
  theme: { type: String, required: true },
  account: Object, epoch: String, ready: Boolean, familyReady: Boolean,
  benefits: Array, links: Array, walletEntry: Boolean, staffLabel: String, roleShortcut: Boolean,
  back: Boolean, showBar: Boolean, saving: Boolean, binding: Boolean,
  actions: { type: Array, default: () => [] }, recovery: Boolean,
})
const emit = defineEmits([
  'login', 'logout', 'retry', 'edit', 'avatar', 'phone', 'denied', 'failed', 'orders',
  'family', 'saved', 'member', 'wallet', 'identity', 'settings',
])

// 账号区的显示顺序：收入与身份切换位置不变，手机和设置按后台顺序排列。
const accountRows = computed(() => {
  const rows = []
  if (props.walletEntry) rows.push('wallet')
  if (props.staffLabel && !props.roleShortcut) rows.push('identity')
  const settings = props.actions.indexOf('settings')
  const phone = props.actions.indexOf('bind_phone')
  if (settings >= 0) rows.push('settings')
  if (phone >= 0) {
    if (settings >= 0 && phone > settings) rows.push('bind_phone')
    else rows.unshift('bind_phone')
  }
  return rows
})
const lastRow = computed(() => accountRows.value[accountRows.value.length - 1])
const member = computed(() => props.benefits.find(link => link.tab === 'member'))
const perks = computed(() => ['coupons', 'cards', 'points']
  .map(key => props.benefits.find(link => link.tab === key)).filter(Boolean))
const orderLinks = [
  { status: 'pending_payment', name: '待支付', icon: '/static/care/profile/receipt.svg' },
  { status: 'scheduled', name: '待服务', icon: '/static/care/profile/date.svg' },
  { status: 'in_service', name: '服务中', icon: '/static/care/profile/time.svg' },
  { status: 'completed', name: '已完成', icon: '/static/care/profile/done.svg' },
]
</script>

<template>
  <view class="care-page center" :class="['theme-' + theme, { 'care-empty-screen': recovery, 'care-safe-end': recovery && !showBar, 'care-second': theme === 'B', 'care-third': theme === 'C' }]">
    <view class="care-header"><custom-page-header title="我的" :inverse="theme === 'A'" :back="back" /></view>
    <view class="hero">
      <view class="person" :class="{ stacked: staffLabel && roleShortcut && ready && !actions.includes('settings') }">
        <image v-if="theme === 'A'" class="scene lake" src="/static/care/profile/lake.svg" aria-hidden="true" />
        <template v-else-if="theme === 'B'">
          <image class="scene" src="/static/care/profile/dawn.svg" mode="aspectFit" aria-hidden="true" />
          <image v-if="!roleShortcut" class="guide" src="/static/care/guide.png" mode="aspectFit" aria-hidden="true" />
        </template>
        <image v-else class="scene clinic" src="/static/care/profile/clinic.svg" mode="aspectFit" aria-hidden="true" />
        <view class="umain" @tap="account ? emit('edit') : emit('login')">
          <view class="portrait">
            <custom-account-avatar :key="epoch" :guest="!account" :src="account?.avatar || '/static/care/profile/avatar.svg'"
              :disabled="saving" @login="emit('login')" @choose="emit('avatar', $event)" />
          </view>
          <view class="profile-title">
            <view class="name-row" aria-role="button">
              <text class="profile-name">{{ account ? account?.nickname : '点击登录' }}</text>
              <text v-if="account?.ready" class="edit" aria-label="修改昵称"></text>
            </view>
            <view v-if="member && theme !== 'B'" class="ustat vip perk-member" hover-class="touch"
              aria-role="button" @tap.stop="emit('member', member.tab)">
              <image :src="member.icon" />{{ member.title }}<text class="chev"></text>
            </view>
            <text v-else-if="!account" class="sub">查看订单和会员权益</text>
            <text v-else-if="account?.ready" class="sub">{{ roleShortcut ? '用户端' : '编辑昵称' }}</text>
          </view>
        </view>
        <view v-if="staffLabel && roleShortcut" class="live-identity switch" aria-role="button" hover-class="touch"
          @tap="emit('identity')">
          <view class="switch-face"><image src="/static/care/profile/swap.svg" />{{ staffLabel }}</view>
        </view>
        <view v-if="ready && !actions.includes('settings')" class="settings-entry" aria-role="button" aria-label="账号设置"
          hover-class="touch" @tap="emit('settings')">
          <image :src="careIcons.settings" />
        </view>
      </view>
      <view v-if="benefits.length" class="wallet">
        <view v-if="member && theme === 'B'" class="ustat vip perk-member" aria-role="button" hover-class="touch"
          @tap="emit('member', member.tab)">
          <image :src="member.icon" />{{ member.title }}<text class="more">查看权益</text><text class="chev"></text>
        </view>
        <view class="perks">
          <view v-for="link in perks" :key="link.tab" class="ustat perk" :class="'perk-' + link.tab"
            aria-role="button" hover-class="touch" @tap="emit('member', link.tab)">
            <image :src="link.icon" />{{ link.title }}
          </view>
          <view v-if="ready && theme === 'B'" class="perk saved" aria-role="button" hover-class="touch" @tap="emit('saved')">
            <image :src="careIcons.favorite" />我的收藏
          </view>
        </view>
      </view>
    </view>
    <custom-page-status v-if="recovery" fill class="care-empty-panel" theme-class="care-state"
      kind="error" title="个人中心加载失败" primary="重新加载" @primary="emit('retry')" />
    <view class="content" :class="{ 'recovery-actions': recovery }">
      <view v-if="ready" class="section orders">
        <view class="orders-header" aria-role="button" hover-class="touch" @tap="emit('orders')">
          <text class="heading">{{ theme === 'B' ? '陪诊订单' : '我的订单' }}</text>
          <text class="more">全部订单</text><text class="chev"></text>
        </view>
        <view class="order-links">
          <view v-for="link in orderLinks" :key="link.status" class="oentry" :class="'order-' + link.status"
            hover-class="touch" aria-role="button" @tap="emit('orders', link.status)">
            <image :src="link.icon" />{{ link.name }}
          </view>
        </view>
      </view>

      <view v-if="ready && theme !== 'B'" class="section items">
        <view v-if="familyReady" class="mi family" hover-class="touch" aria-role="button" @tap="emit('family')">
          <image class="art" src="/static/care/tabbar/b-profile.svg" /><text class="mn">常用就诊人</text>
        </view>
        <view class="mi saved end" hover-class="touch" aria-role="button" @tap="emit('saved')">
          <image class="art" :src="careIcons.favorite" /><text class="mn">我的收藏</text>
        </view>
      </view>

      <view v-if="links.length" class="section">
        <view class="items">
          <view v-for="(link, i) in links" :key="link.id" class="menu-item" :aria-label="link.name">
            <custom-page-link :link="link">
              <view class="mi" :class="{ passive: link.link_type === 'none', end: i === links.length - 1 }"
                :hover-class="link.link_type === 'none' ? 'none' : 'touch'">
                <image class="art" :class="{ original: link.image_url }" :src="link.icon" mode="aspectFit" />
                <text class="mn">{{ link.name }}</text>
              </view>
            </custom-page-link>
          </view>
        </view>
      </view>

      <view v-if="ready && accountRows.length" class="section account-section">
        <view class="items">
          <view v-if="actions.includes('bind_phone')" class="menu-item" :style="{ order: accountRows.indexOf('bind_phone') }">
            <custom-phone-authorization :key="epoch" label="验证账号手机" :disabled="binding" @authorized="emit('phone', $event)"
              @denied="emit('denied')" @failed="emit('failed')">
              <view class="mi phone" :class="{ end: lastRow === 'bind_phone' }" hover-class="touch">
                <image class="art" :src="careIcons.mobile" /><text class="mn">{{ binding ? '正在验证…' : account?.hasMobile ? '更换手机号' : '绑定手机号' }}</text>
              </view>
            </custom-phone-authorization>
          </view>
          <view v-if="walletEntry" class="mi live-wallet" :class="{ end: lastRow === 'wallet' }" :style="{ order: accountRows.indexOf('wallet') }" aria-role="button" hover-class="touch" @tap="emit('wallet')">
            <image class="art" src="/static/care/order-card.svg" /><text class="mn">我的收入</text>
          </view>
          <view v-if="staffLabel && !roleShortcut" class="mi live-identity" :class="{ end: lastRow === 'identity' }" :style="{ order: accountRows.indexOf('identity') }" aria-role="button" hover-class="touch" @tap="emit('identity')">
            <image class="art" :src="careIcons.work" /><text class="mn">{{ staffLabel }}</text>
          </view>
          <view v-if="actions.includes('settings')" class="mi live-settings" :class="{ end: lastRow === 'settings' }" :style="{ order: accountRows.indexOf('settings') }" aria-role="button" hover-class="touch" @tap="emit('settings')">
            <image class="art" :src="careIcons.settings" /><text class="mn">账号设置</text>
          </view>
        </view>
      </view>
      <view v-if="(ready && actions.includes('logout')) || recovery" class="logout" aria-role="button" hover-class="touch" @tap="emit('logout')">退出登录</view>
    </view>
    <custom-appearance-tab-bar v-if="showBar" current="/pages/ucenter/index" />
  </view>
</template>

<style scoped>
.center {
  --paper:#f0f6f3; --top:#155746; --ink:#19352d; --muted:#647b72; --radius:14px;
  --tone:brightness(0) saturate(100%) invert(35%) sepia(27%) saturate(969%) hue-rotate(106deg) brightness(90%);
  background:var(--paper); color:var(--ink);
}
.center .care-header { background:var(--top); }
.hero { position:relative; overflow:hidden; }
.person { position:relative; display:flex; align-items:center; padding:0 18px; min-height:108px; }
.scene,.guide { position:absolute; bottom:0; right:0; height:100%; width:45%; pointer-events:none; }
.lake { width:100%; }
.umain { position:relative; display:flex; flex:1; min-width:0; gap:13px; align-items:center; min-height:90px; }
.portrait { display:flex; flex:none; padding:2px; border-radius:50%; background:#fff; }
.profile-title { flex:1; min-width:0; display:flex; flex-direction:column; align-items:flex-start; }
.name-row { max-width:100%; display:flex; align-items:center; gap:9px; }
.profile-name { font-size:20px; font-weight:600; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.edit,.chev,.mi:not(.passive)::after { content:''; width:6px; height:6px; border:solid currentColor; border-width:1.4px 1.4px 0 0; transform:rotate(45deg); flex:none; }
.edit { opacity:.8; }
.sub { margin-top:5px; font-size:12px; }
.vip,.switch-face,.orders-header { display:flex; align-items:center; gap:6px; }
.vip { font-size:12px; font-weight:500; color:#85501c; }
.vip image { width:16px; height:16px; filter:brightness(0) saturate(100%) invert(44%) sepia(55%) saturate(794%) hue-rotate(357deg); }
.vip .chev { width:5px; height:5px; }
.switch { position:relative; flex:none; display:flex; align-items:center; min-height:44px; margin-right:-18px; margin-left:10px; }
.switch-face { border-radius:18px 0 0 18px; padding:8px 12px; background:rgba(255,255,255,.95); font-size:13px; font-weight:500; color:var(--ink); }
.switch-face image { width:16px; height:16px; filter:var(--tone); }
.perks,.order-links { display:flex; text-align:center; }
.perk,.oentry { flex:1; display:flex; flex-direction:column; align-items:center; gap:6px; font-size:13px; }
.perk image,.oentry image { width:26px; height:26px; }
.content { padding:0 var(--care-gutter) 20px; }
.content.recovery-actions { padding-bottom:var(--care-gutter); }
.recovery-actions .logout { margin-top:0; }
.section,.logout { background:white; border-radius:var(--radius); margin-top:var(--care-gutter); }
.orders { padding:0 0 13px; }
.orders-header { padding-right:18px; color:var(--muted); }
.heading { font-size:16px; line-height:46px; font-weight:600; padding-left:16px; color:var(--ink); }
.more { margin-left:auto; font-size:12px; font-weight:400; }
.order-links { padding:2px 0; }
.oentry { color:var(--ink); }
.oentry image,.art:not(.original) { filter:var(--tone); }
.items { padding:0 16px; }
.account-section .items { display:flex; flex-direction:column; }
.settings-entry { position:absolute; top:0; right:4px; width:44px; height:36px; display:flex; align-items:center; justify-content:center; }
.settings-entry image { width:18px; height:18px; filter:var(--tone); }
.theme-A .settings-entry image { filter:brightness(0) invert(1); }
/* 设置和身份入口同时出现：以原居中线上下排开，40px + 4px 间隔 + 44px，不占用昵称宽度。 */
.person.stacked .switch { top:22px; }
.person.stacked .settings-entry { top:calc(50% - 44px); height:40px; }
/* B 外观底部留白 10px，居中线上移 5px。 */
.theme-B .person.stacked .settings-entry { top:calc(50% - 49px); }
.mi { display:flex; min-height:48px; align-items:center; gap:11px; font-size:15px; padding:10px 2px 10px 0; }
.items .mi { border-bottom:1px solid var(--line,#edf2ef); }
.items .mi.end { border-bottom:0; }
.mi:not(.passive)::after { margin-left:auto; color:#9cafa9; }
.art { flex:none; width:20px; height:20px; }
.mn { min-width:0; overflow-wrap:anywhere; word-break:break-all; line-height:1.45; }
.menu-item .mn { display:-webkit-box; -webkit-box-orient:vertical; -webkit-line-clamp:2; overflow:hidden; }
.touch { opacity:.6; }
.logout { line-height:48px; text-align:center; color:#b84232; font-size:15px; }
.mi.touch,.oentry.touch,.orders-header.touch { opacity:.72; }
.logout.touch { opacity:1; background:#faf0ee; }

.theme-A .hero { border-radius:0 0 22px 22px; background:var(--top); color:#fff; }
.theme-A .person { background:linear-gradient(110deg,#155746 12%,#288063); }
.theme-A .wallet { background:linear-gradient(100deg,#105641,#147359); }
.theme-A .sub { color:#e5f6ec; }
.theme-A .perk image { filter:brightness(0) saturate(100%) invert(96%) sepia(56%) saturate(560%) hue-rotate(315deg); }
.theme-A .perks,.theme-C .perks { padding:13px 0 14px; }
.theme-A .perk + .perk { border-left:1px solid rgba(255,255,255,.19); }
.theme-A .vip,.theme-C .vip { margin-top:6px; padding:4px 10px 4px 8px; background:linear-gradient(105deg,#fff5d9,#ffe3ac); border-radius:20px; }
.theme-A .name-row { text-shadow:0 1px 5px #134638; }
.theme-A .umain { max-width:62%; }

.theme-B { --top:#fff; --paper:#f8f6f4; --line:#f3eee9; --ink:#402d23; --muted:#8c7666; --radius:13px;
  --tone:brightness(0) saturate(100%) invert(48%) sepia(83%) saturate(1589%) hue-rotate(347deg) brightness(94%); }
.theme-B .hero { background:linear-gradient(170deg,#fff1de,#ffdbb8 54%,var(--paper) 88%); }
.theme-B .person { padding-bottom:10px; }
.theme-B .umain { max-width:69%; }
.theme-B .switch,.theme-A .switch { margin-left:auto; }
.theme-B .guide { width:85px; height:98px; right:8%; }
.theme-B .sub { color:#945c30; }
.theme-B .wallet { margin:-10px var(--care-gutter) 0; background:white; border-radius:var(--radius); overflow:hidden; position:relative; }
.theme-B .vip { height:46px; padding:0 18px 0 15px; font-size:15px; gap:8px; background:linear-gradient(104deg,#ffdda6,#fff0d6); }
.theme-B .vip image { width:22px; height:22px; }
.theme-B .perks { padding:15px 0; }
.theme-B .perk image { filter:brightness(0) saturate(100%) invert(52%) sepia(70%) saturate(676%) hue-rotate(351deg); }
.theme-B .mi:not(.passive)::after { color:#c9afa1; }
.theme-B .mi { min-height:46px; }
.theme-B .hero .perk,.theme-B .oentry { flex:0 0 25%; }
.theme-B .hero .perk image,.theme-B .oentry image { width:25px; height:25px; }

.theme-C { --top:#fff; --paper:#f2f5f8; --ink:#192f3b; --muted:#596d7b; --radius:12px;
  --tone:brightness(0) saturate(100%) invert(39%) sepia(56%) saturate(660%) hue-rotate(128deg) brightness(89%); }
.theme-C .hero { margin:var(--care-gutter) var(--care-gutter) 0; background:white; border-radius:var(--radius); }
.theme-C .person { padding:0 15px; background:linear-gradient(120deg,#f2fffc,#ccefe9); }
.theme-C .umain { max-width:66%; }
.theme-C .switch { margin-left:auto; margin-right:-15px; }
.theme-C .clinic { width:41%; }
.theme-C .perk + .perk { border-left:1px solid #edf2f4; }
.theme-C .perk image { filter:var(--tone); }
.theme-C .mi:not(.passive)::after { color:#74a29f; }
</style>
