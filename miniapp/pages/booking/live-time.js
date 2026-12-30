import { computed, ref } from 'vue'
import { bookingWindow } from '@/utils/catalog.js'
import { chinaOffset, day, minute, localTime, formatTime } from '@/utils/format.js'

const midnight = ms => Math.floor((ms + chinaOffset) / day) * day - chinaOffset
const dateText = ms => localTime(ms).slice(0, 10)

// 这里只选择希望开始的时间。提前量和日期来自项目，人员资格、整段排班和冲突由试算核实。
export function bookingCalendar(d, panel, active) {
  const now = ref(Date.now())
  const limit = computed(() => bookingWindow(d.item, d.region, d.days, now.value))
  const dayIndex = ref(0)
  const first = computed(() => midnight(now.value))
  const last = computed(() => limit.value.reason ? '' : dateText(limit.value.end - day))
  const dates = computed(() => {
    if (limit.value.reason) return []
    // 长预约窗口分段显示，原日期栏外的日期仍可按日历选择。
    const offset = Math.floor(dayIndex.value / 31) * 31
    return Array.from({ length: Math.min(31, d.days + 1 - offset) }, (_, index) => {
      const i = offset + index
      const start = first.value + i * day
      return { i, start, date: formatTime(start).slice(0, 5).replace('-', '/'),
        label: ['今天', '明天'][i] || '周' + '日一二三四五六'[new Date(start + chinaOffset).getUTCDay()],
        disabled: start + day <= limit.value.earliest }
    })
  })
  const selectedDay = computed(() => first.value + dayIndex.value * day)
  const periods = computed(() => {
    if (limit.value.reason) return []
    const start = selectedDay.value
    const times = new Set([8, 9, 10, 11, 13, 14, 15, 16, 17, 18].map(hour => start + hour * 60 * minute))
    for (const ms of [limit.value.earliest, d.start]) {
      if (ms >= start && ms < start + day) times.add(ms)
    }
    const groups = [{ label: '上午', slots: [] }, { label: '下午', slots: [] }]
    for (const ms of [...times].sort((a, b) => a - b)) {
      groups[ms < start + day / 2 ? 0 : 1].slots.push({
        start: ms, label: formatTime(ms).slice(-5), disabled: ms < limit.value.earliest,
      })
    }
    return groups
  })
  function calendar() {
    if (!active()) return
    now.value = Date.now()
    const ms = d.start >= limit.value.earliest && d.start < limit.value.end ? d.start : limit.value.earliest
    dayIndex.value = limit.value.reason ? 0 : (midnight(ms) - first.value) / day
    panel.value = '服务时间'
  }
  function chooseDay({ i }) {
    if (!active() || panel.value !== '服务时间' || !Number.isInteger(i) || i < 0 || i > d.days ||
        first.value + (i + 1) * day <= limit.value.earliest) return
    dayIndex.value = i
  }
  function pickDate(event) {
    const ms = Date.parse(event.detail.value + 'T00:00:00+08:00')
    chooseDay({ i: (ms - first.value) / day })
  }
  function selectTime(ms) {
    if (!active() || panel.value !== '服务时间' || !Number.isSafeInteger(ms) || ms % minute ||
        midnight(ms) !== selectedDay.value) return
    now.value = Date.now()
    if (limit.value.reason || ms < limit.value.earliest || ms >= limit.value.end) return calendar()
    d.start = ms
    panel.value = ''
  }
  function pickTime(event) {
    selectTime(Date.parse(dateText(selectedDay.value) + 'T' + event.detail.value + ':00+08:00'))
  }
  return { dates, dayIndex, periods, calendar, chooseDay, selectTime, limit, pickDate, pickTime, last,
    firstDate: computed(() => dateText(first.value)), selectedDate: computed(() => dateText(selectedDay.value)),
    refreshTime() { now.value = Date.now() } }
}
