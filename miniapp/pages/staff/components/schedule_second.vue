<script setup>
defineProps({
  month: String, calendar: Array, selected: Number, rest: Boolean, expired: Boolean, agenda: Object,
})
const emit = defineEmits(['move', 'select', 'rest', 'edit', 'leave', 'detail'])
const week = ['日', '一', '二', '三', '四', '五', '六']
</script>

<template>
  <view class="roster">
    <view class="line reception">
      <image src="/static/care/staff-case.svg" class="case" />
      <view class="grow">
        <view class="strong">{{ expired ? '资格到期' : rest ? '休息中' : '接单中' }}</view>
        <view v-if="expired || rest" class="minor">{{ expired ? '暂不能接新单' : '新单已暂停，原安排保留' }}</view>
      </view>
      <view class="control toggle" hover-class="bc-press" aria-role="button" @tap="emit('rest')">
        <text>{{ expired ? '查看资格' : rest ? '恢复接单' : '暂停接单' }}</text>
      </view>
    </view>
    <view class="month">
      <view class="line tools">
        <view class="nav prev" aria-role="button" aria-label="上个月" hover-class="bc-press" @tap="emit('move',-1)"><view class="arrow" /></view>
        <view class="stamp">{{ month.slice(0,4) }}年{{ Number(month.slice(5)) }}月</view>
        <view class="nav next" aria-role="button" aria-label="下个月" hover-class="bc-press" @tap="emit('move',1)"><view class="arrow" /></view>
        <view class="today control" hover-class="bc-press" aria-role="button" @tap="emit('move',0)">回到今天</view>
      </view>
      <view class="grid">
        <view v-for="w in week" :key="w" class="week">{{ w }}</view>
        <view v-for="(d,i) in calendar" :key="d.t" :id="'day-'+i" class="cell" aria-role="button"
          :aria-selected="selected === d.t" hover-class="bc-press" @tap="emit('select', d.t)">
          <view class="date" :class="{ outside:d.outside, current:d.today, selected:selected === d.t }">
            <text>{{ d.today ? '今天' : Number(d.label) }}</text>
            <view class="marks">
              <text v-if="d.busy" class="mark busy" />
              <text v-if="d.leave" class="mark away" />
              <text v-if="!d.leave && !d.busy && d.working" class="mark shift" />
            </view>
          </view>
        </view>
      </view>
      <view class="line legend">
        <text class="mark shift" />排班
        <text class="mark busy" />有单
        <text class="mark away" />请假
        <text class="zone">北京时间</text>
      </view>
    </view>
    <view class="paper">
      <view class="line title">
        <text class="strong">{{ agenda.title }} {{ agenda.week }}</text>
        <text class="source">{{ agenda.daily ? '单日调整' : '每周排班' }}</text>
        <view class="leave" aria-role="button" hover-class="bc-press" @tap="emit('leave')">请假与进度 <text class="arrow" /></view>
      </view>
      <view class="line slot" v-for="shift in agenda.shifts" :key="shift.span">
        <image src="/static/care/order-watch.svg" class="clock" />
        <text class="hours">{{ shift.span }}</text>
        <view class="scope">{{ shift.projects || '按资格和接单偏好' }}</view>
      </view>
      <view class="empty" v-if="!agenda.shifts.length">{{ agenda.daily ? '当天已设为全天休息' : '当天没有排班' }}</view>
      <view v-for="(event,i) in agenda.events" :key="i" class="event" :class="{ absence:event.leave }"
        :hover-class="event.link || event.leave ? 'bc-press' : 'none'" @tap="event.leave ? emit('leave') : emit('detail', event.link)">
        <view class="line">
          <view class="grow">
            <view class="line">
              <text class="grow">{{ event.title }}</text>
              <text v-if="event.state" class="status">{{ event.state }}</text>
            </view>
            <view class="minor">{{ event.span }}<text v-if="event.extra"> · 含加时 {{ event.extra }} 分钟</text></view>
            <view class="hold" v-if="event.reservedTo">补款未定，另预留至 {{ event.reservedTo }}</view>
          </view>
          <text v-if="event.link || event.leave" class="arrow" />
        </view>
      </view>
      <view class="gaps" v-if="agenda.shifts.length">
        <view v-if="agenda.events.length">未占用　{{ agenda.free }}</view>
        <view class="minor">接单还需核对项目、完整时段和提前量。赶路预留同院区 {{ agenda.same }} 分钟，其他地点 {{ agenda.travel }} 分钟。</view>
      </view>
    </view>
    <view class="bc-bar">
      <view class="weekly" aria-role="button" hover-class="bc-press" @tap="emit('edit', true)">编辑每{{ agenda.week }}</view>
      <view class="bc-primary bc-grow daily" aria-role="button" hover-class="bc-press" @tap="emit('edit', false)">调整当天</view>
    </view>
  </view>
</template>

<style scoped>
.roster { font-size:max(14px,28rpx); font-variant-numeric:tabular-nums; overflow-wrap:anywhere; }
.line,.nav,.cell,.date,.marks,.leave,.weekly,.control { display:flex; align-items:center; }
.grow { flex:1; min-width:0; }
.strong,.stamp { font-size:max(16px,32rpx); font-weight:650; }
.reception { padding:12rpx 32rpx 36rpx; color:#854413; background:linear-gradient(108deg,#fff4d9,#ffe4c5); }
.case { width:46rpx; height:46rpx; margin-right:16rpx; }
.control,.weekly,.leave { min-height:44px; justify-content:center; color:var(--care-link); font-weight:550; }
.control text { padding:10rpx 24rpx; font-size:max(13px,25rpx); background:#fffefa; border-radius:40rpx; }
.month { margin:-22rpx 0 0; background:white; border-radius:24rpx 24rpx 0 0; padding:0 16rpx; }
.tools { min-height:48px; }
.stamp { min-width:108px; text-align:center; }
.nav { width:44px; height:44px; justify-content:center; }
.arrow { display:inline-block; width:7px; height:7px; border:solid currentColor; border-width:1.5px 1.5px 0 0; transform:rotate(45deg); flex-shrink:0; }
.prev .arrow { transform:rotate(-135deg); }
.today,.leave { margin-left:auto; font-size:max(13px,25rpx); padding:0 12rpx; }
.grid { display:grid; grid-template-columns:repeat(7,minmax(0,1fr)); text-align:center; }
.week,.legend,.minor,.scope,.source,.hold,.status { font-size:max(12px,24rpx); color:var(--care-muted); line-height:1.55; }
.week { line-height:28px; }
.cell { height:44px; justify-content:center; }
.date { width:40px; height:40px; justify-content:center; flex-direction:column; border-radius:10px; font-size:15px; }
.outside { color:#aaa6a1; }
.current { font-weight:650; font-size:13px; color:var(--care-link); background:var(--care-tint); }
.selected { color:white; font-weight:650; background:var(--care-action); }
.marks { gap:3px; height:6px; margin-top:2px; }
.mark { display:inline-block; width:5px; height:5px; border-radius:50%; }
.shift { background:#adaba6; }
.busy { background:var(--care-brand); width:10px; border-radius:3px; }
.away { border-radius:1px; transform:rotate(45deg); background:#8665a3; }
.selected .mark { background:white; }
.selected .shift { opacity:.7; }
.legend { margin:6rpx 14rpx 0; gap:5px; border-top:1px solid var(--care-border); min-height:38px; }
.legend .mark:not(:first-child) { margin-left:16rpx; }
.zone { margin-left:auto; }
.paper { margin:20rpx; padding:0 26rpx 20rpx; background:var(--care-card); border-radius:18rpx; }
.title { min-height:48px; border-bottom:1px solid var(--care-border); gap:16rpx; }
.source { color:var(--care-link); background:var(--care-tint); padding:3rpx 10rpx; border-radius:6rpx; }
.leave { gap:5px; padding-right:4rpx; }
.slot,.empty { min-height:44px; padding:14rpx 0; }
.clock { width:34rpx; height:34rpx; margin-right:10rpx; flex-shrink:0; }
.hours { font-weight:600; white-space:nowrap; }
.scope { flex:1; margin-left:20rpx; text-align:right; }
.event { margin-top:12rpx; padding:14rpx 22rpx; background:#fff8f1; border-left:5rpx solid var(--care-brand); border-radius:6rpx; }
.event .line { gap:12rpx; }
.event .minor { margin-top:4rpx; }
.absence { background:#f8f6fb; border-color:#8665a3; }
.hold,.status { color:var(--care-link); }
.absence .status { color:#70538a; }
.gaps { margin-top:14rpx; font-size:max(13px,25rpx); line-height:1.7; }
.gaps .minor { margin-top:6rpx; }
.weekly { min-width:36%; }
</style>
