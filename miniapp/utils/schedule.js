import { workers } from '../mock/booking.js'
import { day, minute, localTime, chinaOffset } from './format.js'

export const dateKey = (ms) => localTime(ms).slice(0, 10)
export const midnight = (ms) => Math.floor((ms + chinaOffset) / day) * day - chinaOffset
export const weekday = (ms) => new Date(ms + chinaOffset).getUTCDay()
export const overlap = (a, b, c, d) => a < d && b > c
export const hm = (m) => String(Math.floor(m / 60)).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0')
export const parseTime = (t) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3))
export const toMs = (date, time) => Date.parse(date + 'T' + time + ':00+08:00')
export const copy = (x) => JSON.parse(JSON.stringify(x))
export const workEnd = (o) =>
  (o.started || o.start) + (o.item.minutes + (o.extended || 0) + (o.reserved || 0)) * minute
export const roster = (a) => a.team || workers
export function createTeam() {
  return workers.map((w) => ({
    ...copy(w),
    status: '已通过',
    bound: true,
    rest: false,
    disabled: false,
    region: w.cities?.[0] || '上海',
    scope: w.district || '全市',
    week: Array.from({ length: 7 }, () => copy(w.daily)),
    dates: {},
    leaves: [],
    revision: 1,
    history: [],
    excluded: [],
    blocked: [],
    approvals: [],
    certificates: [...w.projects, ...w.languages].map((id) => ({
      id,
      status: '已通过',
      proof: true,
      expires: 0,
    })),
  }))
}

export function ranges(p, date) {
  return p.dates?.[dateKey(date)] ?? p.week?.[weekday(date)] ?? p.daily ?? []
}
export function onLeave(p, start, end) {
  return (
    p.leave?.some(([a, b]) => overlap(a, b, start, end)) ||
    p.leaves?.some((l) => ['待处理', '已批准'].includes(l.status) && overlap(l.start, l.end, start, end))
  )
}
export function covers(p, d, start, end) {
  for (let date = midnight(start); date < end; date += day) {
    let cursor = Math.max(start, date)
    for (const [from, to, ids] of ranges(p, date)) {
      if (ids && !ids.includes(d.item.id)) continue
      if (date + from * minute <= cursor) cursor = Math.max(cursor, date + to * minute)
    }
    if (cursor < Math.min(end, date + day)) return false
  }
  return !onLeave(p, start, end)
}

export function qualified(p, d, end, existing = false) {
  const { item, ability, region, district } = d
  if (
    !p?.user ||
    p.disabled ||
    p.deleted ||
    p.accountDisabled ||
    p.bound === false ||
    (p.status && p.status !== '已通过') ||
    item.stopped ||
    p.blocked?.includes(item.id)
  )
    return false
  if (
    !existing &&
    (p.rest || p.excluded?.includes(item.id) || (p.preference === '仅主地区' && p.region !== region))
  )
    return false
  if (!p.projects.includes(item.id) || (p.until && end > p.until)) return false
  if ((p.cities && !p.cities.includes(region)) || (p.id === 'wang' && !['北京', '上海'].includes(region)))
    return false
  const limit = p.districts?.[region] || p.district
  if (
    (p.districts && !p.districts[region]) ||
    (limit && limit !== district) ||
    (ability && !p.languages?.includes(ability))
  )
    return false
  if (['home-nursing', 'post-op'].includes(item.id) && (!p.medical || !p.institutionVerified)) return false
  if (item.specialApproval && !p.approvals?.includes(item.id)) return false
  const valid = (id) =>
    p.certificates
      ? p.certificates.some(
          (c) => c.id === id && c.status === '已通过' && (!c.expires || c.expires >= end) && c.proof,
        )
      : [...p.projects, ...(p.languages || [])].includes(id)
  // Legacy sample projects each have a single capability with the project id.
  const groups = item.skillGroups ?? (item.noSkillRequired ? [] : [[item.id]])
  if (!!groups.length === !!item.noSkillRequired) return false
  return (
    groups.every((g) => g.some(valid)) &&
    (!ability || valid(ability)) &&
    (d.selectedSkills || []).every((id) => groups.some((g) => g.includes(id)) && valid(id))
  )
}
export function heldBy(o, id, at = Date.now()) {
  return (
    !o.legacy &&
    o.hold === id &&
    o.start &&
    !o.ended &&
    !['已取消', '已完成', '待用户确认完成'].includes(o.status) &&
    (!o.invitation || o.invitation.until > at) &&
    (o.status !== '待付款' || o.payment === '核实中' || !o.deadline || o.deadline > at)
  )
}
export function impacts(p, orders, start, end) {
  return orders.filter((o) => heldBy(o, p.id) && overlap(o.started || o.start, workEnd(o), start, end))
}
export function scheduleChange(p, orders, { date, weekly, restore, slots, revision }, commit = false) {
  if (revision !== p.revision) return { error: '排班已更新，请返回刷新后重试' }
  const dayId = weekday(date),
    key = dateKey(date)
  const next = { ...p, week: p.week.slice(), dates: { ...p.dates }, leaves: [] }
  if (restore && !weekly) delete next.dates[key]
  else {
    const rows = copy(slots).sort((a, b) => a[0] - b[0])
    for (const [i, [from, to, ids]] of rows.entries()) {
      if (!Number.isInteger(from) || !Number.isInteger(to) || from < 0 || to > 1440 || from >= to)
        return { error: '结束须晚于开始，跨日请分两天填写，24:00 仅可作结束' }
      if (i && rows[i - 1][1] > from) return { error: '时段重叠，请调整起止时间' }
      if (ids && (!ids.length || ids.some((id) => !p.projects.includes(id))))
        return { error: '限定项目时至少选择一个可接项目' }
    }
    if (weekly) next.week[dayId] = rows
    else next.dates[key] = rows
  }
  const affected = orders.filter((o) => {
    if (!heldBy(o, p.id)) return false
    const start = o.started || o.start,
      end = workEnd(o)
    for (let t = midnight(start); t < end; t += day) {
      if (weekly ? weekday(t) !== dayId || p.dates[dateKey(t)] : dateKey(t) !== key) continue
      if (!covers(next, o, Math.max(start, t), Math.min(end, t + day))) return true
    }
    return false
  })
  if (commit) {
    p.week = next.week
    p.dates = next.dates
    p.revision++
    p.history.push({ at: Date.now(), by: p.user, key, weekly, affected: affected.map((o) => o.no) })
    for (const o of affected) o.scheduleReview = '排班变化，原安排保留，待客服协调'
  }
  return { affected }
}

export function applyLeave(p, orders, start, end, reason) {
  if (!start || !end || start >= end || !reason.trim()) return '请填写有效起止时间和请假原因'
  if (onLeave(p, start, end)) return '该时段已有请假记录'
  const cases = impacts(p, orders, start, end).map((o) => ({
    no: o.no,
    version: o.version,
    round: o.invitation?.id,
    time: o.time,
    kind: o.started ? '协调交接' : o.assigned ? '退出审核' : o.invitation ? '撤回邀请' : '付款占位复核',
    result: '待协调',
  }))
  p.leaves.unshift({ no: 'L' + ++p.revision, start, end, reason: reason.trim(), cases, status: '待处理' })
}

export function renew(p, id, path, expires, at) {
  const cert = p.certificates.find((c) => c.id === id)
  if (!cert || cert.renewal?.status === '待审核') return '请等待审核结果'
  if (!path || !(expires > at)) return '请选择证明材料和有效期'
  cert.renewal = { path, expires, status: '待审核' }
}
export function reviewProof(cert, pass) {
  const r = cert.renewal
  if (r?.status !== '待审核') return
  r.status = pass ? '已通过' : '已驳回'
  if (pass) Object.assign(cert, { expires: r.expires, proof: r.path, status: '已通过' })
  else r.reason = '材料不清晰，请重新提交'
}
