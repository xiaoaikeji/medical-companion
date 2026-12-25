import { money } from './format.js'
import { mine, remaining, limitOf, when, couponCount } from './benefits.js'
import { payments, pending } from './refunds.js'
import { totals, usable, wallet, terms } from './income.js'
export function clearance(a, rows) {
  const locks = []
  const add = (title, note, page = '', args = {}) => locks.push({ title, note, page, args })
  const open = (o) => !['已完成', '已取消'].includes(o.status)
  for (const o of [...a.orders, ...mine(a)]) {
    const args = { no: o.no }
    if (open(o)) add(o.name, o.no + ' · ' + o.status, o.kind ? 'benefits/purchase' : 'orders/detail', args)
    if (
      payments(o).some(
        (x) => pending(x).length || x.refunds?.some((r) => r.conflict) || x.refund === '退款处理中',
      )
    )
      add('退款尚未办清', o.no, o.legacy?'orders/detail':'orders/after', args)
    if (o.complaints?.some((c) => !c.closed)) add('投诉处理中', o.no, 'orders/complaint', args)
    if (
      o.risk ||
      o.payment === '核实中' ||
      o.extra?.status === '核实中' ||
      o.segments?.some((x) => x.status === '款项待客服核实')
    )
      add('款项或风险待核实', o.no)
    if (o.kind === 'fee' && o.status === '已完成' && !o.revoked)
      add('付费会员', o.name + ' · 请核实剩余权益', 'benefits/purchase', args)
  }
  for (const c of a.passes)
    if (
      !c.void &&
      (c.gift || c.pendingRefund || c.returnPending || c.frozen || (limitOf(c) > when(a) && remaining(c) > 0))
    )
      add(c.name, c.gift ? '请先处理待领赠送' : '剩余 ' + remaining(c) + ' 次', 'benefits/cards', {
        card: c.id,
      })
  if (a.qualificationReview) add('会员资格待复核', a.qualificationReview)
  if (a.debt || a.points < 0 || a.batches.some((b) => b.locked))
    add('积分待处理', a.points + ' 分 · 请先处理欠分或锁定', 'benefits/index', { tab: 'points' })
  const p = a.application
  if (p?.status === '审核中') add('人员申请审核中', '请联系平台核实')
  for (const { order: o } of rows) {
    if (o.legacy || !p?.id) continue
    const staff = p.id
    if ((o.assigned === staff || o.invitation?.staff === staff) && open(o))
      add('待办服务单', o.no + ' · ' + o.status, 'staff/detail', {
        no: o.no, version: o.version, ...(o.invitation?.staff === staff ? { round: o.invitation.id } : {}),
      })
    if (o.compensation?.user === a.id && o.compensation.status === '待审核')
      add('补偿待核实', o.no, 'staff/detail', { no: o.no, version: o.version })
    if (
      o.status === '已完成' &&
      (o.finishedBy === staff || o.serviceHistory?.some((s) => s.staff === staff)) &&
      payments(o).some((x) => x.started && !x.earning)
    )
      add('履约费用待核定', o.no)
    if (o.appeal?.actor === a.id && !o.appeal.closed) add('评价申诉处理中', o.no, 'orders/review')
  }
  const m = totals(a)
  for (const [key, title] of Object.entries({
    waiting: '待结算',
    paused: '暂停结算',
    free: '可用余额',
    frozen: '冻结款',
    owed: '待追回',
  }))
    if (m[key])
      add(
        title,
        '¥' + money(m[key]) + (key === 'free' && m.free < terms(a).min ? ' · 不足提现门槛，请联系客服' : ''),
        'staff/income',
      )
  if (wallet(a).requests.some((r) => !r.closed))
    add('提现在途', '请先核对打款结果', 'staff/income', { tab: 'records' })
  if (a.identityRisk) add('账号异常', '待客服核实身份归属')
  const points = Math.max(0, a.points),
    coupons = couponCount(a)
  return {
    locks,
    points,
    coupons,
    waiver: points || coupons ? points + ' 积分、' + coupons + ' 张免费券' : '',
  }
}
export function closeAccount(a, actor, rows, proof) {
  if (a !== actor || !usable(a) || !proof?.verified || proof.id !== a.id || !proof.confirm)
    return '请核验本人并明确确认'
  const { locks, waiver } = clearance(a, rows)
  if (locks.length) return '尚有未办事项，请处理后重查'
  if (waiver && proof.waiver !== waiver) return '请先核对并确认放弃免费权益'
  if (a.application) {
    a.application.deleted = true
    a.application.disabled = true
    a.application.bound = false
  }
  for (const o of a.orders) {
    o.grants = {}
    for (const k of [
      'patient',
      'patientId',
      'contact',
      'phone',
      'emergency',
      'emergencyPhone',
      'task',
      'note',
      'report',
      'feedback',
      'code',
      'location',
      'checkin',
      'preferences',
    ])
      delete o[k]
  }
  a.closed = when(a)
  a.waivedBenefits = waiver
  a.avatar = a.nickname = ''
  a.family = []
  a.saved = []
  a.coupons = []
  a.points = 0
  a.batches = []
  delete wallet(a).dest
}
