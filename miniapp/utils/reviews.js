import { day } from '../mock/booking.js'
import { nextId, when } from './benefits.js'
import { own } from './refunds.js'
import { block, resolve } from './disputes.js'

export const finished = (o) => !!(o?.finishedBy && o.completedAt && o.status === '已完成')
export function actual(a, o, actor) {
  return (
    own(a, o) &&
    finished(o) &&
    actor &&
    !actor.closed &&
    actor.id !== a.id &&
    (!o.finishedAccount || o.finishedAccount === actor.id) &&
    a.team?.some(
      (w) =>
        w.user === actor.id &&
        w.id === o.finishedBy &&
        w.bound &&
        !w.deleted &&
        !w.disabled &&
        !w.accountDisabled &&
        w.status === '已通过',
    )
  )
}
const anon = (s) =>
  !s || Array.from(s).length < 3 || /[\d@+]|电话|微信/.test(s) ? '匿名用户' : Array.from(s)[0] + '＊＊'
export const live = (r) => !!r && r.state === '已公开' && !r.hidden
export function publicRating(o) {
  const r = o?.rating
  if (!finished(o) || !live(r) || r.staff !== o.finishedBy) return
  return {
    id: r.no,
    name: r.nickname,
    text: r.text,
    stars: r.stars,
    images: [...(r.images || [])],
    at: r.published,
  }
}
export function ratings(rows, id) {
  return rows
    .filter(({ order: o }) => o.finishedBy === id)
    .map(({ order }) => publicRating(order))
    .filter(Boolean)
    .sort((a, b) => b.at - a.at)
}
export function score(rows, id) {
  const list = ratings(rows, id)
  return list.length ? (list.reduce((n, r) => n + r.stars, 0) / list.length).toFixed(1) + ' 分' : ''
}
export function reasonFor(a, o, actor, at = Date.now()) {
  if (!own(a, o) || !finished(o)) return '正式完单后才可评价'
  if (actor !== a) {
    if (!actual(a, o, actor)) return '仅实际陪到结束的人员可评价'
    if (o.reverse) return '本单已评价'
    return
  }
  const r = o.rating
  if (!r) return at >= o.completedAt + (a.reviewDays ?? 15) * day ? '已过首次评价期限' : undefined
  if (r.hidden) return '评价已隐藏，需人工复核'
  if (r.state === '需修改') return
  if (r.state === '检测中') return '请等待检测结果'
  if (r.revised || at >= r.first + (a.editHours ?? 24) * 3600000) return '修改机会已用完或已过期'
}
export function rate(a, o, actor, d, at = Date.now()) {
  const error = reasonFor(a, o, actor, at)
  if (error) return error
  if (!Number.isInteger(d.stars) || d.stars < 1 || d.stars > 5) return '请选择星级'
  const reverse = actor !== a,
    prior = reverse ? null : o.rating
  if ((prior?.version || 0) !== (d.version || 0)) return '评价已更新，请查看当前版本'
  const r = {
    no: prior?.no || nextId(a.market, 'V'),
    version: (prior?.version || 0) + 1,
    stars: d.stars,
    text: d.text?.trim() || '',
    images: [...(d.images || [])],
    at,
    staff: o.finishedBy,
    first: prior?.first,
    revised: !!prior?.first,
    nickname: anon(a.nickname),
    state: '检测中',
  }
  if (reverse) {
    o.reverse = { ...r, state: '已提交' }
    return
  }
  if (prior) (o.versions ??= []).push({ ...prior })
  o.rating = r
  if (!r.images.length && !r.text) moderate(o, r.version, '全部通过', at)
}
// Only the current content version can consume a moderation event.
export function moderate(o, version, event, at = Date.now()) {
  const r = o.rating
  if (!r || r.version !== version) return '旧版结果已忽略'
  if (event === '隐私隐藏' || event === '复核恢复') {
    if (event === '复核恢复' && r.state !== '已公开') return '检测尚未通过'
    r.hidden = event === '隐私隐藏'
    ;(r.audit ??= []).push({
      at,
      event,
      by: '本地客服',
      reason: r.hidden ? '涉及隐私，暂停公开' : '隐私风险已排除',
    })
  } else {
    if (r.state !== '检测中') return '已处理'
    if (event === '结果未知') return
    if (event === '文字通过') r.textPassed = true
    else if (event === '全部通过') {
      r.state = '已公开'
      r.first ??= at
      r.published = at
    } else if (event === '文字未通过' || (event === '图片未通过' && r.images.length)) {
      r.state = '需修改'
      r.reason = event === '文字未通过' ? event : '第 1 张图片未通过，请删除或替换'
    } else return '请核对检测对象'
  }
  o.lowScore = live(r) && r.stars <= (o.lowThreshold ?? 3) ? { no: r.no, version: r.version } : null
}
export function appeal(a, o, actor, d) {
  if (!actual(a, o, actor) || !live(o.rating) || o.rating.version !== d.version || o.appeal)
    return '请核对本人收到的评价与申诉记录'
  if (!d.text?.trim()) return '请说明申诉原因'
  o.appeal = {
    no: nextId(a.market, 'S'),
    actor: actor.id,
    text: d.text.trim(),
    images: [...(d.images || [])],
    version: d.version,
    stars: o.rating.stars,
    at: when(a),
    status: '待核实',
  }
}
export function appealResult(o, hide) {
  const r = o.appeal
  if (r?.status !== '待核实') return
  if (hide && o.rating.version === r.version) moderate(o, r.version, '隐私隐藏')
  r.status =
    o.rating.version !== r.version
      ? '已核实原版，当前版本另行核实'
      : hide
        ? '存在隐私风险，已隐藏'
        : '已核实，维持原评价'
  r.closed = Date.now()
}
export function complain(a, o, d, at = Date.now()) {
  if (!own(a, o) || o.kind || o.legacy) return '无法访问原服务单'
  if (!d.type || !d.text?.trim()) return '请选择类型并填写说明'
  if (o.complaints?.some((c) => !c.closed || c.key === d.key)) return '请查看原投诉进度'
  const t = when(a)
  ;(o.complaints ??= []).unshift({
    no: nextId(a.market, 'C'),
    key: d.key,
    type: d.type,
    text: d.text.trim(),
    images: [...(d.images || [])],
    at: t,
    first: t + (a.replyHours ?? 24) * 3600000,
    due: t + (a.feedbackHours ?? 72) * 3600000,
    status: '待响应',
    replies: [],
  })
  block(o, '投诉', at)
}
export function complaintEvent(a, o, no, event, at = Date.now()) {
  if (!own(a, o)) return '无权操作'
  const c = o.complaints?.find((c) => c.no === no)
  if (!c || c.closed) return '投诉已结束'
  const reply = {
    响应: '客服已受理，将核对本次服务记录',
    进度: '正在核实双方反馈，核实后将告知结论',
    结案: '已核实并反馈处理结果，款项请查看原单售后进度',
  }[event]
  if (!reply && event !== '撤销') return '请核对处理方式'
  if (reply) {
    c.responded ??= when(a)
    if (event !== '响应') c.feedback ??= when(a)
    c.replies.push({ reply, at: when(a) })
    c.status = '处理中'
  }
  if (['撤销', '结案'].includes(event)) {
    c.status = event === '撤销' ? '已撤销' : '已结案'
    c.by = event === '撤销' ? a.id : '本地客服'
    c.closed = when(a)
    if (!o.complaints.some((r) => !r.closed)) resolve(o, '投诉', at)
  }
}
