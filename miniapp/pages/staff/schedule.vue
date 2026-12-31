<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref } from 'vue'
import { useStaff, nameFor, shortTime, openOrder } from '@/store/staff.js'
import ScheduleSecond from './components/schedule_second.vue'
import { go, records, user, toast } from '@/store/local.js'
import { dateKey, weekday, midnight, ranges, hm, impacts, onLeave, workEnd } from '@/utils/schedule.js'
import { finish } from '@/utils/booking.js'
import { day, localTime } from '@/utils/format.js'
const { member: p, toggleRest, time, list, shown, tick } = useStaff()
const selected = ref(midnight(time.value))
const month = computed(() => dateKey(selected.value).slice(0, 7))
const start = computed(() => selected.value - (Number(dateKey(selected.value).slice(-2)) - 1) * day)
const names = ['日', '一', '二', '三', '四', '五', '六']
function move(n) {
  if (!n) {
    selected.value = midnight(time.value)
    return
  }
  const next = start.value + (n < 0 ? -1 : 31) * day
  selected.value = next - (Number(dateKey(next).slice(-2)) - 1) * day
}
const orders = computed(() => records().map((r) => r.order))
const held = (t) => p.value ? impacts(p.value, orders.value, t, t + day) : []
const calendar = computed(() => {
  if (!p.value) return []
  const cells = []
  const offset = weekday(start.value)
  const today = midnight(time.value)
  // B 固定六行，月初及月末仍可直接选相邻月份。请假和原单可能同时存在。
  for (let i = 0; i < 42; i++) {
    const t = start.value + (i - offset) * day
    const outside = !dateKey(t).startsWith(month.value)
    if (outside && !secondAppearance.value) {
      if (i < offset) cells.push(null)
      continue
    }
    const busy = !!held(t).length
    const leave = !!onLeave(p.value, t, t + day)
    const working = !!ranges(p.value, t).length
    cells.push({
      t, outside, label: dateKey(t).slice(-2), today: t === today, busy, leave, working,
      state: busy ? 'busy' : leave ? 'leave' : working ? 'free' : 'off',
    })
  }
  return cells
})
const free = computed(() => {
  const base = selected.value
  const busy = jobs.value.map((j) => [j.start, j.end]).concat(leaves.value.map((l) => [l.start, l.end]))
  let segments = shifts.value.map(([a, b]) => [a, b])
  for (const [from, to] of busy) {
    const cut = Math.floor((from - base) / 60000),
      resume = Math.ceil((to - base) / 60000)
    segments = segments.flatMap(([a, b]) =>
      cut >= b || resume <= a
        ? [[a, b]]
        : [
            [a, cut],
            [resume, b],
          ].filter(([s, e]) => s < e),
    )
  }
  return segments.map(([a, b]) => hm(a) + '–' + hm(b)).join('、') || '无'
})
const shifts = computed(() => p.value ? ranges(p.value, selected.value) : [])
const jobs = computed(() =>
  held(selected.value).map((o) => ({
    no: o.no,
    start: o.started || o.start,
    end: workEnd(o),
    paidEnd: finish(o),
    extended: o.extended || 0,
    hold: !o.assigned && !o.invitation,
    time: o.time,
    row: list.value.find((r) => r.no === o.no && r.version === o.version),
  })),
)
const leaves = computed(() =>
  (p.value?.leaves || []).concat((p.value?.leave || []).map(([start, end]) => ({ start, end, status: '已批准' }))).filter(
    (l) =>
      l.start < selected.value + day && l.end > selected.value && ['待处理', '已批准'].includes(l.status),
  ),
)
function edit(weekly = false) {
  if (!p.value || !shown.value) return
  go('staff/edit', { date: selected.value, weekly: weekly ? 1 : 0 })
}

const expired = computed(() => !!p.value?.until && p.value.until <= time.value)
const labelTime = (t) => {
  if (t === selected.value + day) return '24:00'
  return (midnight(t) === selected.value ? '' : localTime(t).slice(5, 10) + ' ') + shortTime(t)
}
const agenda = computed(() => {
  if (!p.value) return
  const key = dateKey(selected.value)
  const daily = p.value.dates[key] != null
  const events = jobs.value.map((j) => ({
    start: j.start,
    span: labelTime(j.start) + ' – ' + labelTime(j.paidEnd),
    title: j.row?.name || (j.hold ? '付款暂留' : '已有安排'),
    state: j.row?.title,
    extra: j.extended,
    reservedTo: j.end > j.paidEnd ? labelTime(j.end) : '',
    link: j.row && { no: j.no, version: j.row.version, round: j.row.round },
  }))
  for (const l of leaves.value) events.push({
    start: l.start, span: labelTime(l.start) + ' – ' + labelTime(l.end),
    title: '请假', state: l.status, leave: true,
  })
  return {
    week: '周' + names[weekday(selected.value)],
    title: Number(key.slice(-2)) + '日',
    daily,
    shifts: shifts.value.map(([a,b,ids]) => ({
      span: hm(a) + ' – ' + hm(b), projects: ids?.map(nameFor).join('、'),
    })),
    events: events.sort((a,b) => a.start - b.start),
    free: free.value,
    same: user.value.sameCampusMinutes ?? 10,
    travel: user.value.travelMinutes ?? 30,
  }
})
function reception() {
  if (!shown.value || !p.value) return
  tick()
  if (!p.value) return
  if (expired.value) return go('staff/skills')
  toggleRest()
}
function leave() {
  if (shown.value && p.value) go('staff/leave', { date: selected.value })
}
function detail(link) {
  if (!link || !shown.value || !p.value) return
  tick()
  const row = jobs.value.find((j) => j.no === link.no)?.row
  if (!row || row.version !== link.version || row.round !== link.round) return toast('安排已变化，请重新查看')
  openOrder(row)
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveShift from './components/live_shift.vue'
import { useLiveSchedule } from './live-shifts.js'
const {
  ready,
  loading,
  error,
  reload,
  selectedDay,
  todayDay,
  isToday,
  weekdayLabel,
  schedule,
  dateLoading,
  dateError,
  selectDate,
  stepDate,
  selectToday,
  retryDate,
  openEdit,
} = useLiveSchedule()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="secondAppearance" class="care-page bc care-second">
    <view class="care-header"><custom-page-header back title="我的排班" /></view>
    <schedule-second v-if="p" class="schedule-b" :calendar="calendar" :month="month" :selected="selected"
      :rest="p.rest" :expired="expired" :agenda="agenda" @move="move" @select="selected = $event"
      @rest="reception" @edit="edit" @leave="leave" @detail="detail" />
    <view v-else class="care-message">{{ user && user.application && user.application.disabled ? '服务人员身份已停用，无法查看排班。' : '当前无法查看排班，请返回核对服务人员身份。' }}</view>
  </view>
  <view v-else-if="p" class="care-page bc care-work" :class="{ 'care-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!thirdAppearance" back title="我的排班" /></view>
    <view class="bc-card">
      <view class="bc-between"
        ><view class="field-title">{{ thirdAppearance && expired ? '资格到期' : p.rest ? '休息中' : '接单中' }}</view
        ><view v-if="thirdAppearance && expired" class="backlink toggle" @tap="reception">查看资格 ›</view
        ><view v-else class="backlink toggle" @tap="thirdAppearance ? reception() : toggleRest()">{{ p.rest ? '恢复接单' : '暂停接单' }} ›</view></view
      >
      <view class="bc-between">
        <view class="arrow prev" @tap="move(-1)" aria-label="上月">‹</view>
        <view class="field-title" @tap="move(0)">{{ month }} <text class="bc-link bc-small">今天</text></view>
        <view class="arrow next" @tap="move(1)" aria-label="下月">›</view>
      </view>
      <view class="grid"
        ><view v-for="s in names" class="weekday" :key="s">{{ s }}</view>
        <view v-for="(d, i) in calendar" :key="i">
          <view
            v-if="d"
            class="cell"
            :class="{ selected: d.t === selected, today: d.today }"
            @tap="selected = d.t"
          >
            {{ d.label }}<view class="dot" :class="d.state" />
          </view>
        </view>
      </view>
      <view class="legend"
        ><text class="dot free" />排班<text class="dot busy" />占用<text class="dot leave" />请假<text
          class="dot off"
        />休息</view
      >
    </view>
    <view class="bc-card">
      <view class="bc-title"
        >{{ dateKey(selected) }} 周{{ names[weekday(selected)] }} ·
        {{ p.dates[dateKey(selected)] ? '单日调整' : '每周排班' }}</view
      >
      <view class="bc-row" v-for="s in shifts" :key="s[0]"
        ><text>{{ hm(s[0]) }} – {{ hm(s[1]) }}</text
        ><text class="bc-val">{{ s[2] ? s[2].map(nameFor).join('、') : '全部可接项目' }}</text></view
      >
      <view class="bc-note" v-if="!shifts.length">全天休息</view>
      <view class="bc-alert" v-if="p.rest && !(thirdAppearance && expired)">休息中，暂不接新单。已接服务安排不变。</view>
      <view v-for="l in leaves" :key="l.no" class="bc-alert"
        >请假 · {{ localTime(l.start) }} 至 {{ localTime(l.end) }}</view
      >
      <view v-for="j in jobs" :key="j.no" class="bc-row" @tap="j.row && openOrder(j.row)">
        <view v-if="j.row"
          >{{ j.row.name }} · {{ j.row.title
          }}<view class="bc-note">{{ localTime(j.start) }} 至 {{ localTime(j.row.slotEnd) }}</view></view
        >
        <view v-else>付款暂留 · {{ j.time }}</view
        ><text class="bc-tag">已占用</text>
      </view>
      <view class="bc-note" v-if="shifts.length && (jobs.length || leaves.length)"
        >未占用时段 · {{ free }}。接单时还需核对服务项目、提前预约时间和路程用时。</view
      >
      <view class="bc-note">已确认同一院区间隔 10 分钟，其他地点 30 分钟。</view>
      <view class="bc-between"
        ><view class="bc-line bc-grow weekly" @tap="edit(true)">编辑每周{{ names[weekday(selected)] }}</view>
        <view class="bc-primary bc-grow daily" @tap="edit()">调整当天</view></view
      >
    </view>
    <view class="bc-bar"
      ><view class="bc-grow">请假与处理进度</view
      ><view class="bc-primary leave" @tap="go('staff/leave', { date: selected })">查看或申请</view></view
    >
  </view>
  <view v-else-if="thirdAppearance" class="care-page care-third">
    <view class="care-header"><custom-page-header back title="我的排班" /></view>
    <custom-page-status compact theme-class="care-state" kind="empty" title="当前无法查看，请返回核对服务人员身份。" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view class="care-page bc" :class="[{ 'care-second': secondAppearance, 'care-third': thirdAppearance },
      (loading || error || !ready) ? 'care-empty-screen care-safe-end' : '']">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="我的排班" />
    </view>
    <custom-page-status
      v-if="loading"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="loading"
      title="正在核对排班…"
    />
    <custom-page-status
      v-else-if="error"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="error"
      :title="error"
      primary="重新加载"
      @primary="reload"
    />
    <live-shift class="live-schedule-content"
      v-else-if="ready"
      :selected-day="selectedDay"
      :is-today="isToday"
      :weekday-label="weekdayLabel"
      :schedule="schedule"
      :date-loading="dateLoading"
      :date-error="dateError"
      @step="stepDate"
      @select="selectDate"
      @today="selectToday"
      @retry="retryDate"
      @edit="openEdit"
    />
    <custom-page-status
      v-else
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="empty"
      title="当前暂不可查看排班"
      primary="重新加载"
      @primary="reload"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.grid {
  display: grid;
  grid-template-columns: repeat(7, minmax(0, 1fr));
  text-align: center;
  gap: 2px;
}
.weekday,
.legend {
  font-size: 12px;
  color: #547064;
  line-height: 32px;
}
.cell,
.arrow {
  height: 44px;
  display: flex;
  align-items: center;
  justify-content: center;
  flex-direction: column;
  gap: 4px;
}
.arrow {
  width: 44px;
  font-size: 26px;
  color: #1e7458;
}
.cell {
  border-radius: 12px;
}
.today {
  color: #137354;
  font-weight: 700;
  background: #edf7f1;
}
.selected {
  color: white;
  background: #1a654f;
}
.legend {
  display: flex;
  gap: 6px;
  align-items: center;
  justify-content: center;
  margin-top: 9px;
}
.dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
}
.free {
  background: #48b48a;
}
.busy {
  background: #e0a040;
}
.dot.leave {
  background: #c16650;
}
.off {
  background: #c6d1ca;
}
.care-third .arrow { color:var(--care-link); }
.care-third .weekday, .care-third .legend { color:var(--care-muted); }
.care-third .today { color:var(--care-link); background:var(--care-tint); }
.care-third .selected { color:white; background:var(--care-action); font-weight:600; }
.care-third .selected .dot { box-shadow:0 0 0 1px white; }
.care-third .legend { border-top:1px solid var(--care-border); padding-top:24rpx; }
/* #endif */
</style>
