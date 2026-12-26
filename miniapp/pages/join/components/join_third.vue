<script setup>
defineProps({
  intro: Boolean, open: Boolean, requirements: Array, skills: Array, state: Object,
  number: String, applicant: String, area: String, skill: String, expiry: String,
  options: Array, selected: Number, switching: Boolean,
})
const emit = defineEmits(['progress', 'apply', 'workbench', 'review', 'contact'])
</script>

<template>
  <view v-if="intro && open" class="join-third">
    <view class="banner">
      <image src="/static/care/recruit-second.jpg" mode="aspectFill" aria-hidden="true" />
      <view class="mint" />
      <view class="headline">
        <view class="brand">小艾陪诊</view>
        <view class="poster">服务人员<view>申请入驻</view></view>
        <text class="tagline">填写资料 · 提交证明 · 平台审核</text>
      </view>
    </view>
    <view class="paper">
      <view class="heading">加入要求</view>
      <view v-for="(item, i) in requirements" :key="item.title" class="rule">
        <view class="num">{{ i + 1 }}</view>
        <view class="rule-title">{{ item.title }}</view>
        <view>{{ item.desc }}</view>
        <template v-if="item.tipTitle">
          <view v-for="s in skills" :key="s" class="skill">{{ s }}</view>
          <view class="materials">
            <view class="prepare">
              <image src="/static/care/join-progress.svg" aria-hidden="true" />
              <view class="prepare-title">{{ item.tipTitle }}</view>
            </view>
            <view>{{ item.tipDesc }}</view>
            <view class="help" aria-role="button" hover-class="press" @tap="emit('contact')">咨询入驻要求 ›</view>
          </view>
        </template>
      </view>
    </view>
    <view class="dock">
      <view class="lookup" aria-role="button" hover-class="press" @tap="emit('progress')">
        <image src="/static/care/join-progress.svg" />查看入驻进度
      </view>
      <view class="primary apply" aria-role="button" hover-class="press" @tap="emit('apply')">立即加入</view>
    </view>
  </view>
  <view v-else class="progress-third">
    <template v-if="state">
      <view class="status" :class="state.tone"><view class="dot" />{{ state.title }}</view>
      <view class="reason" v-if="state.rejectNote">退回原因　{{ state.rejectNote }}</view>
      <view class="hint">{{ state.next }}</view>
      <view class="line">申请编号<text>{{ number }}</text></view>
      <view class="line">申请人<text>{{ applicant || '未填写' }}</text></view>
      <view class="line">服务地区<text>{{ area }}</text></view>
      <view v-if="skill" class="line">申请技能<text>{{ skill }}</text></view>
      <view v-if="expiry" class="line">证明有效期至<text>{{ expiry }}</text></view>
      <view v-if="state.canRevise" class="primary revise" aria-role="button" hover-class="press" @tap="emit('apply')">修改并补交</view>
      <view v-else-if="state.canEnter" class="primary switch" aria-role="button" :aria-disabled="switching" hover-class="press" @tap="emit('workbench')">进入工作台</view>
    </template>
    <template v-else>
      <image class="empty" src="/static/care/join-progress.svg" aria-hidden="true" />
      <view class="status">{{ open ? '本人暂无入驻申请' : '暂未开放入驻' }}</view>
      <view v-if="open" class="primary apply" aria-role="button" hover-class="press" @tap="emit('apply')">立即加入</view>
    </template>
    <view class="help" aria-role="button" hover-class="press" @tap="emit('contact')">联系平台 ›</view>
    <picker v-if="state" :range="options" :value="selected" @change="emit('review', $event.detail.value)">
      <view class="demo">开发预览 · 模拟审核结果 ›</view>
    </picker>
  </view>
</template>

<style scoped>
.join-third { padding-bottom:calc(153rpx + env(safe-area-inset-bottom)); }
.banner { position:relative; overflow:hidden; height:530rpx; background:#75ccc1; }
.banner image,.mint { position:absolute; inset:0; width:100%; height:100%; }
.mint { background:linear-gradient(0deg,#f4f5f9,transparent 38%),linear-gradient(102deg,#53c4ac 0%,#8cddcf 40%,transparent 61%); }
.headline { position:relative; padding:63rpx 0 0 49rpx; color:white; }
.brand { font-size:30rpx; font-weight:650; letter-spacing:2rpx; }
.poster { transform:skew(-7deg); margin:16rpx 0 26rpx; color:#fa7628; font-size:75rpx; line-height:1.12; font-weight:1000; -webkit-text-stroke:2rpx; letter-spacing:3rpx; text-shadow:0 4rpx #fff,0 -4rpx #fff,4rpx 0 #fff,-4rpx 0 #fff,2rpx 5rpx 0 #fff,0 8rpx 0 #368b7630; }
.poster view { color:#202024; }
.tagline { display:inline-block; background:#d76222; border:2rpx solid #fff; border-radius:30rpx; padding:3rpx 14rpx; font-size:22rpx; }
.paper { position:relative; margin:-100rpx 32rpx 0; border-radius:38rpx; background:white; box-shadow:0 6rpx 26rpx #3339480c; padding:38rpx 44rpx 48rpx 36rpx; }
.heading,.status,.prepare,.dock,.primary,.help,.line,.demo { display:flex; align-items:center; justify-content:center; }
.heading,.status { font-size:36rpx; line-height:1.5; font-weight:600; gap:22rpx; }
.heading::before,.heading::after { content:''; width:22rpx; height:22rpx; background:linear-gradient(90deg,#ffe5d3 28%,transparent 28%,transparent 53%,#ffb782 53%,#ffb782 81%,transparent 81%); border-radius:7rpx; }
.heading::after { transform:scaleX(-1); }
.rule { position:relative; padding-left:51rpx; margin-top:34rpx; color:#62636b; font-size:max(14px,29rpx); line-height:1.65; }
.num { position:absolute; left:0; top:3rpx; width:40rpx; line-height:40rpx; background:#ef762e; border-radius:50%; text-align:center; color:white; font-size:26rpx; font-weight:600; }
.rule-title,.prepare-title { color:#23242a; font-weight:600; font-size:31rpx; line-height:1.5; margin-bottom:5rpx; }
.skill { margin-top:8rpx; }
.skill::before { content:'·'; margin-right:13rpx; font-weight:bold; }
.materials { background:linear-gradient(130deg,#fff2da,#fffaef); border:1rpx solid #fae1b8; border-radius:28rpx; padding:28rpx 28rpx 8rpx; margin-top:28rpx; color:#73573c; font-size:27rpx; }
.prepare { justify-content:flex-start; gap:14rpx; margin-bottom:14rpx; }
.prepare image { width:62rpx; height:62rpx; flex:none; }
.prepare-title { font-size:28rpx; margin:0; }
.help,.demo { font-size:max(13px,27rpx); color:#176f72; min-height:44px; }
.materials .help { color:#af4b11; }
.dock { position:fixed; z-index:4; left:0; right:0; bottom:0; padding:16rpx 40rpx calc(16rpx + env(safe-area-inset-bottom)); background:white; gap:32rpx; border-radius:32rpx 32rpx 0 0; }
.lookup { text-align:center; font-size:max(11px,21rpx); min-height:44px; padding-inline:6rpx; }
.lookup image { display:block; width:44rpx; height:44rpx; margin:6rpx auto 2rpx; }
.primary { flex:1; min-height:44px; height:94rpx; border-radius:52rpx; background:#ef752d; color:white; font-size:34rpx; }
.press { opacity:.7; }
.progress-third { padding:65rpx 54rpx calc(55rpx + env(safe-area-inset-bottom)); }
.status { justify-content:flex-start; gap:16rpx; }
.dot { width:19rpx; height:19rpx; border-radius:50%; background:#f37a31; box-shadow:0 0 0 6rpx #ffeadb; }
.ready .dot,.rest .dot { background:#199c93; box-shadow:0 0 0 6rpx #d7f4ed; }
.stopped .dot { background:#777; box-shadow:0 0 0 6rpx #e9eaec; }
.reason,.hint { font-size:28rpx; line-height:1.58; margin-top:14rpx; overflow-wrap:anywhere; }
.reason { color:#af4618; }
.hint { margin-bottom:30rpx; color:#646671; }
.line { justify-content:space-between; background:#fff; padding:22rpx 26rpx; border-radius:17rpx; font-size:max(14px,28rpx); line-height:1.55; gap:18rpx; margin:16rpx 0; color:#646671; }
.line text { color:#232429; max-width:61%; overflow-wrap:anywhere; text-align:right; }
.progress-third .primary { margin-top:60rpx; }
.progress-third .help { margin-top:16rpx; }
.demo { border-top:1rpx solid #e4e5ec; color:#717582; margin-top:45rpx; font-size:max(12px,24rpx); }
.empty { width:142rpx; height:142rpx; display:block; margin:85rpx auto 28rpx; }
.empty + .status { justify-content:center; }
</style>
