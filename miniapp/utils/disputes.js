export function block(o, reason, time = Date.now()) {
  if (o.status !== '待用户确认完成' || o.issues.includes(reason)) return
  if (!o.issues.length) o.left = Math.max(0, o.completeAt - time)
  o.completeAt = 0
  o.issues.push(reason)
}
export function resolve(o, reason, time = Date.now()) {
  if (o.status !== '待用户确认完成' || !o.issues.includes(reason)) return
  o.issues = o.issues.filter((x) => x !== reason)
  if (o.issues.length) return
  o.completeAt = time + o.left
  if (o.early) confirmCompletion(o)
}
export function confirmCompletion(o) {
  if (o.status !== '待用户确认完成' || o.issues.length) return '仍有未处理的异议'
  o.status = '已完成'
  o.completeAt = 0
  o.completedAt = Date.now()
  o.version++
  for (const x of o.segments)
    if (x.status === '待确认完成') {
      x.status = '已完成'
      x.completedAt = o.completedAt
    }
}
