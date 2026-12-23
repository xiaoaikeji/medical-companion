import { day, minute, chinaOffset } from './format.js'

export function resolveRegion(regions, saved, fallback) {
  if (regions.includes(saved)) return saved
  if (regions.length === 1) return regions[0]
  return regions.includes(fallback) ? fallback : ''
}

export function categoryItems(category, items) {
  const ids = new Set()
  function visit(node) {
    for (const id of node.ids ?? []) ids.add(id)
    node.children?.forEach(visit)
  }
  if (category) visit(category)
  return items.filter(item => ids.delete(item.id))
}

export function serviceCards(catalog, categoryId, region) {
  if (!catalog) return []
  const category = catalog.categories.find(item => item.id === categoryId)
  return categoryItems(category, catalog.items).map(item => {
    const { reason, advance } = bookingWindow(item, region, catalog.days)
    return { ...item, reason, advance, duration: serviceDuration(item) }
  })
}

// A late success or failure belongs to the request that started it.
export function latestRequest() {
  let generation = 0
  async function run(load, success, failure) {
    const current = ++generation
    try {
      const value = await load()
      if (current === generation) success(value)
    } catch (error) {
      if (current === generation) failure(error)
    }
  }
  run.invalidate = () => { generation++ }
  return run
}

const positiveInteger = value => Number.isSafeInteger(value) && value > 0

export function formatMinutes(value) {
  if (!positiveInteger(value)) return ''
  const hours = Math.floor(value / 60)
  const minutes = value % 60
  return (hours ? hours + '小时' : '') + (minutes ? minutes + '分钟' : '')
}

export function serviceDuration(item) {
  if (!positiveInteger(item.minutes)) return ''
  return item.perVisit ? '预计' + item.minutes + '分钟' : formatMinutes(item.minutes)
}

// 本地样例使用北京时间。今天单独计算，截止到第 days 天结束。
export function bookingWindow(item, region, days, now = Date.now()) {
  if (!item || item.stopped) return { reason: '项目已停止履约' }
  if (item.offSale) return { reason: '已停售，仅限有效旧卡兑换' }
  if (!region) return { reason: '暂无可预约地区' }
  if (!positiveInteger(days)) return { reason: '暂未开放预约，预约天数未配置或无效' }
  if (!positiveInteger(item.minutes)) return { reason: '服务时长未配置或无效，暂不可约' }
  const lead = item.lead === undefined ? 0 : item.lead
  if (!Number.isSafeInteger(lead) || lead < 0) return { reason: '提前预约时间无效，暂不可约' }

  const today = Math.floor((now + chinaOffset) / day) * day - chinaOffset
  const end = today + (days + 1) * day
  let earliest = (Math.ceil(now / minute) + lead) * minute
  // 夜间陪诊跨午夜，必须为整段服务留够时间，不能把白天显示为最早可约。
  if (item.nightWindow) {
    const { from, until } = item.nightWindow
    const clock = ((earliest + chinaOffset) % day) / minute
    if (item.minutes > 1440 - from + until) return { reason: '夜间服务时段不足，暂不可约' }
    if (clock < from && clock + item.minutes > until) earliest += (from - clock) * minute
    else if (clock >= from && clock + item.minutes > 1440 + until) earliest += (1440 - clock + from) * minute
  }
  const advance = lead ? '至少提前' + formatMinutes(lead) + '预约' : '无需提前预约'
  if (earliest >= end) return { reason: '开放日期内没有满足提前预约要求的时段', advance }
  const start = new Date(earliest + chinaOffset)
  const last = new Date(end - minute + chinaOffset)
  const date = d => (d.getUTCMonth() + 1) + '月' + d.getUTCDate() + '日'
  const two = n => String(n).padStart(2, '0')
  const first = date(start) + ' ' + two(start.getUTCHours()) + ':' + two(start.getUTCMinutes())
  return {
    reason: '', advance, earliest, end,
    range: '开放范围为今天及未来' + days + '天，最远可约至' + date(last) + '。',
    start: '按提前预约要求，最早可约' + first + '，具体以排班为准。',
  }
}

export function availability(item, region, days, now) {
  return bookingWindow(item, region, days, now).reason
}
