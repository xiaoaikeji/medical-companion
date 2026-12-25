<script setup>
import { careIcons } from '@/config/care-icons.js'

defineProps({
  identity: Object, board: Object, links: Array, expanded: Boolean,
  avatar: String, saving: Boolean, rating: String,
})
const emit = defineEmits(['user', 'avatar', 'rest', 'navigate', 'select', 'order', 'expand'])
function reception(expired) {
  if (expired) emit('navigate', 'staff/skills')
  else emit('rest')
}
const menu = [
  ['favorite', '我的评价', 'orders/review'],
  ['pass', '我的收入', 'staff/income'],
  ['settings', '账号设置', 'ucenter/account'],
]
</script>

<template>
  <view v-if="identity" class="desk" :class="{ profile: !board }">
    <template v-if="board">
      <view class="welcome row">
        <view class="grow">
          <view class="row who">
            <text class="name">{{ identity.name }}</text>
            <text class="state" :class="{ quiet: identity.rest || identity.expired }">{{ identity.state }}</text>
          </view>
          <view class="region">{{ identity.region }}<text v-if="identity.scope"> · {{ identity.scope }}</text></view>
        </view>
        <view :id="identity.expired ? 'desk-skills' : 'desk-rest'" class="control" aria-role="button" hover-class="bc-press" @tap="reception(identity.expired)">
          <text>{{ identity.action }}</text>
        </view>
      </view>
      <view class="paper schedule">
        <view class="row head">
          <view class="grow title">今日安排<text class="amount">{{ board.today.length }} 单</text></view>
          <view class="action" aria-role="button" hover-class="bc-press" @tap="emit('navigate', links[0][2])">
            {{ board.date }} · 排班 ›
          </view>
        </view>
        <view class="shift">{{ board.work ? '排班时段　' + board.work : '今日未排班' }}</view>
        <view v-if="identity.expired" class="notice">暂不能接新单，请核对资格</view>
        <view v-else-if="identity.rest" class="notice">已暂停接新单，原有安排仍可处理</view>
        <view v-for="(item, i) in board.today" :key="item.no" class="row trip" :class="{ first: !i }"
          aria-role="button" hover-class="bc-press" @tap="emit('order', item)">
          <view class="clock">{{ item.clock }}</view>
          <view class="rail"><view class="dot" /></view>
          <view class="grow">
            <view class="row">
              <view class="grow subject">{{ item.name }}</view>
              <text class="stage">{{ item.title }} ›</text>
            </view>
            <view class="sub">{{ item.area }}</view>
          </view>
        </view>
        <view v-if="!board.today.length" class="blank">今天暂无服务安排</view>
      </view>
      <view class="row keys">
        <view v-for="link in links" :key="link[0]" class="slot">
          <view v-if="link[2]" class="key" hover-class="bc-press" aria-role="button" @tap="emit('navigate',link[2])">
            <view class="orb"><image :src="careIcons[link[0]]" /></view>{{ link[1] }}
          </view>
          <custom-consultation v-else>
            <view class="key"><view class="orb"><image :src="careIcons.support" /></view>联系客服</view>
          </custom-consultation>
        </view>
      </view>
      <view class="paper tasks">
        <view class="row head">
          <view class="title grow">待处理<text class="amount">{{ board.tasks.length }} 项</text></view>
          <view id="desk-invites" class="action" hover-class="bc-press" aria-role="button" @tap="emit('select', 1)">
            {{ board.invites === board.tasks.length ? '待接邀请' : '待接邀请 ' + board.invites }} ›
          </view>
        </view>
        <view v-for="item in (expanded ? board.tasks : board.tasks.slice(0, 3))" :key="item.no" class="task"
          hover-class="bc-press" aria-role="button" @tap="emit('order',item)">
          <view class="row">
            <view class="subject grow">{{ item.name }}</view>
            <text class="deadline" :class="{ urgent: item.urgent }">{{ item.action }} ›</text>
          </view>
          <view class="sub">{{ item.scheduled ? item.time : item.time + ' · ' + item.area }}</view>
        </view>
        <view v-if="board.tasks.length > 3" id="desk-more" class="more" @tap="emit('expand')">
          {{ expanded ? '收起' : '展开全部待办' }}
        </view>
        <view id="desk-pending" class="row pending" hover-class="bc-press" aria-role="button" @tap="emit('select', 2, 2)">
          <image src="/static/care/order-watch.svg" />
          <view class="grow">待用户确认完成</view>
          <text>{{ board.pending }} 单 ›</text>
        </view>
      </view>
      <view class="paper latest">
        <view class="row head">
          <view class="title grow">最近服务</view>
          <view id="desk-history" class="action" hover-class="bc-press" aria-role="button" @tap="emit('select', 2, 3)">历史订单 ›</view>
        </view>
        <view v-for="item in board.recent" :key="item.no" class="row service" hover-class="bc-press" aria-role="button" @tap="emit('order',item)">
          <view class="grow">{{ item.name }}<view class="sub">{{ item.time }}</view></view>
          <text>{{ item.title }} ›</text>
        </view>
        <view v-if="!board.recent.length" class="blank">{{ board.today.length ? '暂无其他服务记录' : '暂无服务记录' }}</view>
      </view>
    </template>
    <template v-else>
      <view class="row person">
        <custom-account-avatar size="112rpx" :src="avatar" :disabled="saving" @choose="emit('avatar',$event)" />
        <view class="grow">
          <view class="name">{{ identity.name }}</view>
          <view class="sub">服务人员<text v-if="identity.title && identity.title !== '服务人员'"> · {{ identity.title }}</text></view>
        </view>
        <view id="desk-user" class="action" hover-class="bc-press" aria-role="button" @tap.stop="emit('user')">切回用户端 ›</view>
      </view>
      <view class="paper reception">
        <view class="row band">
          <image class="satchel" src="/static/care/staff-case.svg" />
          <view class="grow">
            <view class="title">{{ identity.state }}</view>
            <view class="region" v-if="identity.expired">暂不能接新单，请核对资格</view>
            <view class="region" v-else-if="identity.rest">仍可处理已接订单</view>
            <view class="region" v-else>{{ identity.region }}<text v-if="identity.scope"> · {{ identity.scope }}</text></view>
          </view>
          <view :id="identity.expired ? 'profile-skills' : 'profile-rest'" class="control" hover-class="bc-press" aria-role="button" @tap="reception(identity.expired)">
            <text>{{ identity.action }}</text>
          </view>
        </view>
        <view class="row">
          <view v-for="link in links.slice(0,3)" :key="link[0]" class="key" aria-role="button"
            hover-class="bc-press" @tap="emit('navigate',link[2])">
            <image class="gold" :src="careIcons[link[0]]" />{{ link[1] }}
          </view>
        </view>
      </view>
      <view class="paper menu">
        <view v-for="entry in menu" :key="entry[0]" class="row option" aria-role="button" hover-class="bc-press"
          @tap="emit('navigate', entry[2])">
          <view class="tile"><image :src="careIcons[entry[0]]" /></view>
          <view class="grow">{{ entry[1] }}</view>
          <text v-if="entry[0] === 'favorite'">{{ rating || '暂无评价' }}</text><text class="chev">›</text>
        </view>
      </view>
    </template>
  </view>
</template>
<style scoped>
.desk {
  --ink:#6d3b1c;
  --accent:var(--care-link);
  --fine:max(12px,24rpx);
  background:
    linear-gradient(180deg,transparent 22%,var(--care-background)) no-repeat,
    linear-gradient(148deg,#ffe4bd,#fff1db 58%,#fff6ed) no-repeat;
  background-size:100% 490rpx;
  padding:0 0 1px;
  color:var(--care-text);
  font-size:max(14px,27rpx);
  line-height:1.45;
}
.desk view { box-sizing:border-box; }
.row,.control,.key,.orb,.tile { display:flex; align-items:center; }
.grow,.slot { flex:1; min-width:0; overflow-wrap:anywhere; }
.paper { margin:0 26rpx 20rpx; padding:0 26rpx; border-radius:24rpx; background:white; }
.welcome { min-height:154rpx; padding:28rpx 34rpx; gap:16rpx; color:var(--ink); }
.who { gap:8rpx 16rpx; flex-wrap:wrap; }
.name { font-size:max(18px,38rpx); line-height:1.35; font-weight:650; }
.state { display:flex; align-items:center; gap:8rpx; font-size:var(--fine); color:#8b390c; font-weight:600; }
.state::before { content:''; width:13rpx; height:13rpx; border-radius:50%; background:#e86b23; }
.state.quiet { color:#625344; }
.quiet::before { background:#918373; }
.region,.sub,.shift,.notice,.action,.stage,.service text,.pending text,.option text { font-size:var(--fine); }
.region { margin-top:8rpx; color:#755238; }
.control,.action,.more { flex:none; line-height:1.4; min-height:44px; display:flex; align-items:center; color:var(--accent); }
.control text { font-weight:600; font-size:max(13px,25rpx); background:#fffaf3; padding:12rpx 24rpx; border-radius:44rpx; }
.title { font-size:max(16px,32rpx); font-weight:650; }
.head { min-height:max(46px,92rpx); }
.amount { margin-left:14rpx; font-size:var(--fine); color:var(--accent); font-weight:500; }
.shift { margin-top:-5rpx; padding-bottom:20rpx; }
.sub,.shift,.service text,.option text,.blank { color:var(--care-muted); }
.notice { color:var(--accent); padding:12rpx 16rpx; background:var(--care-tint); border-radius:12rpx; }
.sub { margin-top:7rpx; overflow-wrap:anywhere; }
.trip { gap:20rpx; align-items:flex-start; }
.trip>.grow,.clock { padding:24rpx 0; }
.clock { font-size:max(16px,32rpx); font-weight:600; width:108rpx; text-align:center; }
.clock,.shift,.deadline,.amount { font-variant-numeric:tabular-nums; }
.rail { width:18rpx; flex:none; align-self:stretch; position:relative; }
.rail::before { position:absolute; content:''; top:0; bottom:0; width:2rpx; left:8rpx; background:#f5d3b6; }
.first .rail::before { top:46rpx; }
.trip:last-child .rail::before { bottom:auto; height:46rpx; }
.first:last-child .rail::before { display:none; }
.dot { width:18rpx; height:18rpx; background:#edb17c; border-radius:50%; position:relative; margin-top:38rpx; }
.first .dot { background:var(--care-brand); box-shadow:0 0 0 7rpx #ffede1; }
.first .clock { color:var(--accent); font-size:max(18px,37rpx); line-height:1.28; }
.subject { font-size:max(15px,30rpx); font-weight:600; padding-right:8rpx; }
.stage { color:var(--accent); }
.schedule { margin-bottom:0; }
.keys { padding:24rpx 22rpx 28rpx; }
.key { flex:1; justify-content:center; flex-direction:column; gap:12rpx; font-size:var(--fine); min-height:120rpx; }
.orb,.tile { justify-content:center; }
.orb { height:78rpx; width:78rpx; border-radius:50%; background:linear-gradient(150deg,#ffd08a,#ef8037); }
.orb image { width:43rpx; height:43rpx; filter:brightness(0) invert(1); }
.task,.service { padding:20rpx 0; border-top:1px solid var(--care-border); }
.deadline { font-size:max(13px,26rpx); color:var(--accent); font-weight:600; }
.urgent { color:#b6311e; }
.more { justify-content:center; font-size:var(--fine); }
.pending { min-height:max(46px,94rpx); border-top:1px solid var(--care-border); gap:12rpx; }
.pending image { width:38rpx; height:38rpx; }
.pending text { color:var(--accent); }
.blank { padding:22rpx 0 42rpx; text-align:center; font-size:max(13px,26rpx); }
.profile { background-image:linear-gradient(152deg,#fff5e2,#fbf6f4 48%,#f5f5f5 88%); background-size:100% 920rpx; }
.person { min-height:182rpx; padding:24rpx 32rpx; gap:20rpx; --avatar-bg:#ffe4cb; --avatar-ink:#d07939; }
.person .name { font-size:max(17px,34rpx); }
.profile .paper { margin:0 28rpx 22rpx; border-radius:28rpx; }
.reception { padding:0; background:#fffcf6; overflow:hidden; }
.band { min-height:144rpx; padding:20rpx 24rpx; gap:18rpx; background:linear-gradient(105deg,#fff2cf,#f9ddbc); color:#824515; }
.satchel { flex:none; width:74rpx; height:74rpx; }
.band .control text { background:linear-gradient(135deg,#d65c19,#be4910); color:white; }
.profile .key { min-height:156rpx; }
.gold,.tile image { filter:sepia(1) saturate(1.45); }
.gold { width:48rpx; height:48rpx; }
.option { min-height:max(56px,116rpx); gap:18rpx; }
.option + .option { border-top:1px solid var(--care-border); }
.tile { background:#fff6ee; width:60rpx; height:60rpx; border-radius:18rpx; }
.tile image { width:36rpx; height:36rpx; }
.option .chev { font-size:32rpx; }
@media(max-width:350px){
  .paper,.profile .paper { margin-left:20rpx; margin-right:20rpx; }
  .welcome,.person { padding-left:24rpx; padding-right:24rpx; }
  .control text { padding:13rpx 18rpx; }
  .band,.person,.trip { gap:14rpx; }
}
</style>
