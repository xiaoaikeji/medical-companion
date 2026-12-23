import { day, minute, formatTime } from './format.js'
import { clock, windowFor, checkSlot } from './booking.js'
import { midnight, weekday } from './schedule.js'

// 先按北京时间划分日期，是否可约仍由预约窗口和原有排班校验决定。
export function bookingDays(d, limit = windowFor(d)) {
  if (limit.reason) return []
  const today = midnight(clock(d))
  return Array.from({ length: (limit.end - today) / day }, (_, i) => {
    const start = today + i * day
    return {
      i,
      start,
      label: ['今天', '明天'][i] || '周' + '日一二三四五六'[weekday(start)],
      date: formatTime(start).slice(0, 5).replace('-', '/'),
      disabled: start + day <= limit.earliest,
    }
  })
}

export function bookingPeriods(account, d, date, earliest) {
  if (!date) return []
  const night = d.item.nightWindow
  const minutes = night
    ? [0, 60, 120, 1320, 1380]
    : [480, 540, 600, 660, 780, 840, 900, 960, 1020, 1080]
  if (earliest >= date.start && earliest < date.start + day) minutes.push((earliest - date.start) / minute)
  const groups = [
    { label: night ? '凌晨' : '上午', slots: [] },
    { label: night ? '晚间' : '下午', slots: [] },
  ]
  for (const m of [...new Set(minutes)].sort((a, b) => a - b)) {
    const start = date.start + m * minute
    const { error, empty } = checkSlot(account, { ...d, start })
    groups[m < 720 ? 0 : 1].slots.push({
      start,
      label: formatTime(start).slice(-5),
      disabled: !!(error || empty),
      unstaffed: !!empty && !error,
    })
  }
  return groups.filter((group) => group.slots.length)
}
