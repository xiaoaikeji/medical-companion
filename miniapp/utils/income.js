import { day, localTime } from './format.js'
import { nextId, when } from './benefits.js'
import { payments, disputed } from './refunds.js'
const positive = (v) => Number.isSafeInteger(v) && v > 0
const total = (list, f) => list.reduce((n, x) => n + f(x), 0)
export const usable = (a) => !!a && !a.disabled && !a.closed && !a.accountDisabled
export function wallet(a) {
  return (a.wallet ??= { free: 0, frozen: 0, log: [], requests: [], commission: [] })
}
export const terms = (a) => ({
  min: 1000,
  limit: 1,
  fee: 0,
  methods: ['微信', '银行卡'],
  ...a.market.withdrawal,
})
export function receiveAs(a, method, tail) {
  if (!usable(a) || !terms(a).methods.includes(method)) return
  if (method === '微信') return { method, mask: '本人微信 · 已关联测试身份' }
  if (method === '银行卡' && /^\d{4}$/.test(tail)) return { method, mask: '本人银行卡 · 尾号 ' + tail }
}
function move(a, kind, no, free, frozen = 0, extra = {}) {
  const w = wallet(a)
  w.free += free
  w.frozen += frozen
  const row = {
    id: nextId(a.market, 'F'),
    at: when(a),
    kind,
    no,
    free,
    frozen,
    available: w.free,
    locked: w.frozen,
    ...extra,
  }
  w.log.unshift(row)
  return row
}
const netRecovered = (w, no) =>
  -total(
    w.log.filter((f) => f.no === no && ['追回', '冲正'].includes(f.kind)),
    (f) => f.free,
  )
const due = (w, x) => (x.target || 0) - netRecovered(w, x.no)
export function totals(a) {
  const w = wallet(a)
  const sum = (status) =>
    total(
      w.commission.filter((x) => x.status === status),
      (x) => x.amount,
    )
  return {
    free: w.free,
    frozen: w.frozen,
    waiting: sum('待结算'),
    paused: sum('暂停'),
    owed: total(w.commission, (x) => due(w, x)),
  }
}
// 只从原到账对应的服务或加时取依据。发起投诉、售后本身并不产生追回。
export function recoveryCases(a) {
  const choices = []
  const now = when(a)
  for (const order of a.agenda?.() || []) {
    if (order.owner === a.id || order.legacy || order.kind) continue
    for (const part of payments(order)) {
      if (!part.posted || part.earning?.owner !== a.id || part.earning.no !== part.no) continue
      const add = (kind, r) => {
        if (typeof r.no === 'string' && r.no && positive(r.at) && r.at <= now)
          choices.push({ base: order.no, no: part.no, kind, ref: r.no, at: r.at })
      }
      if (part === order)
        for (const c of order.complaints || []) if (c.status !== '已撤销') add('投诉', c)
      for (const r of part.refunds || [])
        if (r.payment === part.no && r.status !== '已驳回') add('售后', r)
    }
  }
  return choices
}
function offset(a) {
  const w = wallet(a)
  if (!positive(w.free)) return
  const pending = []
  for (const x of w.commission) {
    if (x.owner !== a.id || x.status !== '已到账' || !x.approvals?.length) continue
    let left = due(w, x)
    if (left <= 0) continue
    // 同一争议的补核只累加增量。冲正同步减少目标和净扣，不会把已扣部分重新列为待扣。
    const byRef = new Map()
    for (const { dispute, increase, reason } of x.approvals) {
      if (!positive(dispute?.at) || !dispute.ref || !positive(increase)) continue
      const amount = (byRef.get(dispute.ref)?.amount || 0) + increase
      byRef.set(dispute.ref, { no: x.no, amount, dispute, reason })
    }
    for (const f of w.log) {
      if (f.no === x.no && f.kind === '追回' && byRef.has(f.disputeRef))
        byRef.get(f.disputeRef).amount += f.free
    }
    for (const item of byRef.values()) {
      if (item.amount < 0 || item.amount > left) return
      if (item.amount > 0) pending.push(item)
      left -= item.amount
    }
    if (left > 0) pending.push({ no: x.no, amount: left, reason: x.reason })
  }
  // 单笔旧账或余额足够时可照常扣清。缺少原争议依据的旧账不能臆定先后。
  if (pending.some(p => !p.dispute)) {
    if (pending.length > 1 && total(pending, p => p.amount) > w.free) return
  } else {
    // 同毫秒的模拟投诉和售后共用 nextId 的创建序号。
    pending.sort(({ dispute: a }, { dispute: b }) => a.at - b.at || a.ref.slice(1) - b.ref.slice(1))
  }
  for (const { no, amount, dispute, reason } of pending) {
    if (!w.free) break
    move(a, '追回', no, -Math.min(w.free, amount), 0, { basis: reason, disputeRef: dispute?.ref })
  }
}
export function recoverIncome(a, no, retain, reason, source) {
  const w = wallet(a),
    x = w.commission.find((c) => c.owner === a.id && c.no === no && c.status === '已到账')
  if (!x || !reason?.trim() || !Number.isSafeInteger(retain) || retain < 0 || retain > x.amount ||
      !w.log.some(f => f.id === x.fund && f.no === no && f.kind === x.kind && f.free === x.amount))
    return '须按原单和原到账核实'
  let dispute
  if (source !== undefined) {
    dispute = recoveryCases(a).find(d => d.base === x.base && d.no === no &&
      d.kind === source?.kind && d.ref === source.ref &&
      (source.base === undefined || d.base === source.base) &&
      (source.no === undefined || d.no === source.no) &&
      (source.at === undefined || d.at === source.at))
    if (!dispute || x.approvals?.some(p => p.dispute?.ref === dispute.ref && p.dispute.at !== dispute.at))
      return '请核对原单和争议依据'
  }
  const target = x.amount - retain
  if (target < netRecovered(w, no)) return '已扣部分须走冲正'
  const increase = target - (x.target || 0)
  if (increase <= 0 || x.approvals?.some(p => p.dispute?.ref === dispute?.ref && p.target === target))
    return '没有新增追回额'
  x.target = target
  x.reason = reason
  ;(x.approvals ??= []).push({
    target, increase, dispute, reason, at: when(a), by: '本地运营',
  })
  offset(a)
}
export function correct(a, id, key, amount, reason) {
  const w = wallet(a),
    row = w.log.find((f) => f.kind === '追回' && f.id === id)
  const x = w.commission.find((c) => c.owner === a.id && c.no === row?.no)
  if (!key || !x || !positive(amount) || !reason) return '请核对原扣款'
  const prior = w.log.filter((f) => f.original === id)
  if (prior.some((f) => f.key === key)) return
  if (total(prior, (f) => f.free) + amount > -row.free) return '超过原笔扣款'
  x.target -= amount
  move(a, '冲正', row.no, amount, 0, { key, original: id, basis: reason })
  offset(a)
}
export function compensationResult(a, o, amount, reason) {
  const c = o?.compensation
  if (
    !c ||
    c.status !== '待审核' ||
    o.status !== '已取消' ||
    o.started ||
    !o.cancelReason ||
    c.staff !== o.assigned ||
    c.user !== a.id ||
    o.owner === a.id ||
    !a.team?.some((w) => w.id === c.staff && w.user === a.id) ||
    !c.departure ||
    c.departure > o.cancelledAt ||
    !c.journey ||
    !c.photo ||
    !reason ||
    (!positive(amount) && amount !== 0)
  )
    return '请核实原单与补偿凭据'
  if (wallet(a).log.some((f) => f.no === o.no && f.kind === '补偿')) return '已入账'
  Object.assign(c, { status: amount ? '已入账' : '已驳回', amount, result: reason, reviewedAt: when(a) })
  if (amount) {
    c.fund = move(a, '补偿', o.no, amount, 0, { basis: reason }).id
    offset(a)
  }
}
export function commission(o, x = o) {
  const rule = o.commission || {}
  return x === o
    ? (rule.fixed ?? Math.round((o.price * (rule.percent ?? 80)) / 100))
    : Math.round((x.amount * (rule.extraPercent ?? 100)) / 100)
}
export function verifyPayee(o, x, staff, amount, reason) {
  if (
    o.status !== '已完成' ||
    !o.started ||
    !payments(o).includes(x) ||
    x.posted ||
    x.earning ||
    !reason ||
    !Number.isSafeInteger(amount) ||
    amount < 0
  )
    return '请查原单'
  const start = x.started,
    end = x.ended
  const allowed = [
    ...(o.serviceHistory || []),
    { from: o.lastTransfer || o.started, to: o.ended, staff: o.finishedBy },
  ]
  if (!allowed.some((s) => s.staff === staff && s.from < end && s.to > start)) return '须有实际履约记录'
  x.decision = { staff, amount, reason }
}
export function reconcile(rows, team, lookup, at) {
  for (const { order: o } of rows) {
    if (o.legacy || o.kind || o.status !== '已完成' || !o.completedAt || !o.finishedBy) continue
    for (const x of payments(o)) {
      if (x.posted || !x.started || !x.ended || x.status === '未履行已退') continue
      const decision = x.decision
      if ((o.commissionReview || o.early || x.status === '部分履约待核实') && !decision) continue
      const staff = decision?.staff || (x === o ? o.finishedBy : x.staff)
      const p = team.find((w) => w.id === staff)
      const account =
        x.earning?.owner ||
        decision?.account ||
        (!decision && (x === o ? o.finishedAccount : x.staffAccount)) ||
        p?.user
      if (!account || account === o.owner) continue
      const a = lookup(account)
      if (!a) continue
      const w = wallet(a)
      if (!x.earning) {
        const days = o.commission?.days ?? 3
        const amount = decision?.amount ?? commission(o, x)
        if (!Number.isSafeInteger(amount) || amount < 0) continue
        const end = x.completedAt || o.completedAt
        const line = {
          owner: a.id,
          no: x.no,
          base: o.no,
          name: o.name,
          kind: x === o ? '基础佣金' : '加时佣金',
          amount,
          settleAt: end + days * day,
          at: end,
          staff,
          basis:
            decision?.reason ||
            (x === o
              ? o.commission?.fixed != null
                ? '项目固定金额'
                : '优惠前售价 × ' + (o.commission?.percent ?? 80) + '%'
              : '本段补款 × ' + (o.commission?.extraPercent ?? 100) + '%'),
        }
        x.earning = { owner: a.id, no: x.no }
        w.commission.unshift(line)
      }
      const line = w.commission.find((i) => i.no === x.no && i.owner === account)
      if (!line || line.status === '已到账') continue
      line.status = disputed(o, x) || x.risk ? '暂停' : '待结算'
      if (line.status === '暂停' || at < line.settleAt) continue
      if (line.amount) {
        const paid = move(a, line.kind, x.no, line.amount, 0, { basis: line.basis })
        line.fund = paid.id
        offset(a)
      }
      x.posted = true
      line.status = line.amount ? '已到账' : '已作废'
    }
  }
}
export function cashQuote(a, amount, method, tail) {
  if (!usable(a)) return { error: '请重新核实本人账号' }
  const w = wallet(a),
    t = terms(a),
    to = receiveAs(a, method, tail),
    net = amount - t.fee
  const count = w.requests.filter(
    (r) => localTime(r.at).slice(0, 10) === localTime(when(a)).slice(0, 10),
  ).length
  const error =
    !positive(amount) || amount < t.min
      ? '请核对金额和最低限额'
      : !to
        ? '请选择已开放的本人收款方式'
        : !Number.isSafeInteger(t.fee) || t.fee < 0 || net <= 0
          ? '手续费须低于申请金额'
          : totals(a).owed
            ? '尚有已核准待追回款项'
            : amount > w.free
              ? '可用余额不足'
              : count >= t.limit
                ? '已达当日申请上限'
                : ''
  return { amount, fee: t.fee, net, to, error }
}
export function withdrawFunds(a, actor, q, key) {
  if (!usable(a) || a !== actor || !key) return { error: '当前无权操作' }
  const w = wallet(a),
    prior = w.requests.find((r) => r.key === key)
  if (prior) return { row: prior }
  offset(a)
  const dest = w.dest
  const check = cashQuote(a, q.amount, dest?.method, dest?.tail)
  if (check.error || check.to.mask !== q.to?.mask || q.fee !== check.fee || q.net !== check.net)
    return { error: check.error || '收款资料或费用已变化，请重新确认' }
  const row = { no: nextId(a.market, 'W'), owner: a.id, status: '待审核', at: when(a), key, ...check }
  w.requests.unshift(row)
  move(a, '提现冻结', row.no, -row.amount, row.amount)
  return { row }
}
export function withdrawEvent(a, no, event, d = {}) {
  const w = wallet(a),
    r = w.requests.find((r) => r.no === no && r.owner === a.id)
  if (!r || r.closed) return '请查看原申请'
  if (event === '撤回' && (!usable(a) || d.actor !== a)) return '仅本人可撤回'
  if (r.status === '待审核') {
    if (event === '通过') {
      r.status = '待打款'
      r.reviewed = when(a)
      return
    }
    if (event !== '撤回' && event !== '驳回') return '请先审核'
    if (event === '驳回' && !d.reason) return '请说明原因'
    r.status = event === '撤回' ? '已撤回' : '已驳回'
  } else if (r.status === '待打款') {
    if (event !== '开始打款' || !d.operator) return '已审核，等待运营打款'
    r.status = '打款中'
    r.operator = d.operator
    return
  } else if (r.status === '打款中') {
    if (!d.operator || d.operator !== r.operator) return '请核对原经办人'
    if (event === '未知') {
      r.unknown = true
      return
    }
    if (event === '核实失败' && d.reason) r.status = '打款失败'
    else if (event === '核实成功' && d.receipt && d.amount === r.net && d.mask === r.to.mask) {
      const used = (a.market.transfers ??= {})
      if (used[d.receipt]) return '请查原凭证'
      used[d.receipt] = r.no
      r.status = '已打款'
      r.receipt = d.receipt
    } else return '请先核实原转账'
  } else return '状态已变化'
  r.note = d.reason
  r.unknown = false
  r.closed = when(a)
  const paid = r.status === '已打款'
  move(a, paid ? '提现打款' : '提现解冻', r.no, paid ? 0 : r.amount, -r.amount, { basis: r.status })
  if (!paid) offset(a)
}
