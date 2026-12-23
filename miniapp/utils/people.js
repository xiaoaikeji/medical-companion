import { bookingDays, bookingPeriods } from './booking-time.js'
import { available, checkSlot, windowFor } from './booking.js'

// 地点未选时只按所在市和人员覆盖区预查。填写院区后再按实际地点校验。
export function bookableDates(account, worker, draft, all = false) {
  const d = {
    ...draft,
    requested: worker.id,
    district: draft.location ? draft.district : worker.districts?.[draft.region] || worker.district,
  }
  const limit = windowFor(d)
  if (limit.reason || !available(account, { ...d, start: 0 }, worker)) return []
  const times = []
  // 只查指定人的班次，保留同一份订单占位。与预约页使用相同的可选时间粒度。
  const { id, orders, agenda, travelMinutes, sameCampusMinutes } = account
  const single = { id, team: [worker], orders, agenda, travelMinutes, sameCampusMinutes }
  if (d.start) return checkSlot(single, d).person ? [d.start] : []
  for (const day of bookingDays(d, limit)) {
    if (day.disabled) continue
    const slot = bookingPeriods(single, d, day, limit.earliest)
      .flatMap(period => period.slots).find(s => !s.disabled)
    if (slot) {
      times.push(slot.start)
      if (!all) break
    }
  }
  return times
}

// 有可接项目不一定有公开主页。详情与预约按同一名单选人，只返回用户可见字段。
export function workerOptions(account, draft, team = account.team) {
  return team.filter(w => bookableDates(account, w, draft).length)
    .map(w => ({
      id: w.id, name: w.name, title: w.title || '',
      district: w.districts?.[draft.region] || w.district || '',
    }))
}

export function publicPeople(data, account, at) {
  if (!data?.region) return []
  const { region, days } = data
  return data.people.flatMap(profile => {
    const worker = account.team.find(w => w.id === profile.id)
    if (!worker || worker.user === account.id) return []
    const items = data.items.filter(item =>
      worker.projects.includes(item.id) &&
      bookableDates(account, worker, { region, days, item, clockAt: at }).length
    )
    if (!items.length) return []
    const projects = items.map(item => item.id)
    const tags = profile.tags.filter(tag => projects.includes(profile.tagProjects?.[tag]))
    return [{
      id: profile.id, name: profile.name, title: profile.title, avatar: profile.avatar,
      intro: profile.intro, exp: profile.exp, projects, tags: tags.length ? tags : items.map(item => item.name),
      district: worker.districts?.[region] || worker.district || '',
      price: Math.min(...items.map(item => item.price)),
    }]
  })
}
