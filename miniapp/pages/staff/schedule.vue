<script setup>
import { computed, ref } from 'vue'
import { useStaff, nameFor, shortTime, openOrder } from '@/store/staff.js'
import { go, records } from '@/store/local.js'
import { dateKey, weekday, midnight, ranges, hm, impacts, onLeave, workEnd } from '@/utils/schedule.js'
import { day, localTime } from '@/utils/format.js'
const { member: p, toggleRest, time, list } = useStaff()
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
const held = (t) =>
  impacts(
    p.value,
    records().map((r) => r.order),
    t,
    t + day,
  )
const calendar = computed(() => {
  const cells = Array(weekday(start.value)).fill(null)
  for (let t = start.value; dateKey(t).startsWith(month.value); t += day) {
    cells.push({
      t,
      label: dateKey(t).slice(-2),
      today: t === midnight(time.value),
      state: held(t).length
        ? 'busy'
        : onLeave(p.value, t, t + day)
          ? 'leave'
          : ranges(p.value, t).length
            ? 'free'
            : 'off',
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
const shifts = computed(() => ranges(p.value, selected.value))
const jobs = computed(() =>
  held(selected.value).map((o) => ({
    no: o.no,
    start: o.started || o.start,
    end: workEnd(o),
    time: o.time,
    row: list.value.find((r) => r.no === o.no),
  })),
)
const leaves = computed(() =>
  p.value.leaves.filter(
    (l) =>
      l.start < selected.value + day && l.end > selected.value && ['待处理', '已批准'].includes(l.status),
  ),
)
function edit(weekly = false) {
  go('staff/edit', { date: selected.value, weekly: weekly ? 1 : 0 })
}
</script>
<template>
  <view v-if="p" class="care-page bc care-work">
    <view class="care-header"><custom-page-header inverse back title="我的排班" /></view>
    <view class="bc-card">
      <view class="bc-between"
        ><view class="field-title">{{ p.rest ? '休息中' : '接单中' }}</view
        ><view class="backlink toggle" @tap="toggleRest">{{ p.rest ? '恢复接单' : '暂停接单' }} ›</view></view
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
      <view class="bc-alert" v-if="p.rest">休息中，暂不接新单。已接服务安排不变。</view>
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
        >未占用时段 · {{ free }}。接单时还需校验项目、提前量和赶路间隔。</view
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
</template>
<style scoped>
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
</style>
