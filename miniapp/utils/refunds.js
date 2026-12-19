import { day } from '../mock/booking.js'
import {
  mine,
  groups,
  groupFor,
  left,
  limitOf,
  when,
  nextId,
  net,
  addPoints,
  recover,
  expirePoints,
  upgrade,
  progress,
} from './benefits.js'
import { block, resolve } from './disputes.js'

export const own = (a, o) =>
  !!o && a && !a.closed && o.owner === a.id && (o.kind ? mine(a) : a.orders).includes(o)
export const payments = (o) => [
  o,
  ...(o.segments || []).filter((x) => x.no && !['未付已关闭', '款项待客服核实'].includes(x.status)),
]
export const pending = (x) => (x.refunds || []).filter((r) => !r.closed)
export const held = (x) => pending(x).reduce((n, r) => n + r.amount, 0)
export const available = (x) => net(x) - held(x)
export const activeDispute = (o) => o.complaints?.some((c) => !c.closed) || o.risk || o.issues?.length
export const disputed = (o, x = o) => activeDispute(o) || pending(x).length
export const cents = (s) => (/^\d+(\.\d{1,2})?$/.test(String(s).trim()) ? Math.round(Number(s) * 100) : NaN)
export function cardFor(a, o) {
  const to = a.market.gifts.find((g) => g.card === o.card && g.status === '已领取')?.to
  const holder = to ? a.lookup?.(to) : a
  return holder?.passes.find(
    (c) => c.id === o.card && c.buyer === a.id && c.owner === holder.id && c.order === o.no,
  )
}
export function estimate(x, c, shares) {
  if (!shares?.length) return
  const weights = groups(c).map((g) => (groups(c).length === 1 ? 1 : g.reference))
  if (weights.some((v) => !(v > 0))) return
  let total = 0,
    prior = 0,
    current = 0
  groups(c).forEach((g, i) => {
    total += g.total * weights[i]
    prior += (g.voided || 0) * weights[i]
    current += (shares.find((s) => s.key === g.key)?.n || 0) * weights[i]
  })
  return Math.round((x.amount * (prior + current)) / total) - Math.round((x.amount * prior) / total)
}
const whole = (c) =>
  groups(c)
    .map((g) => ({ key: g.key, n: left(g) }))
    .filter((s) => s.n)
const validShares = (c, shares) =>
  shares.every((s) => Number.isSafeInteger(s.n) && s.n > 0 && s.n <= left(groupFor(c, s.key) || {})) &&
  new Set(shares.map((s) => s.key)).size === shares.length
function impacts(a, x, amount) {
  if (a.level.source !== '自动升级') return false
  const basis = a.market.basis
  return progress(a)[basis] - (basis === 'amount' ? amount : 0) < a.market.levels[a.level.rank][basis]
}
const eligible = (a, o, r, c) => {
  if (
    (o.refunds || []).some((e) => e.no !== r.no) ||
    o.complaints?.length ||
    o.compensation ||
    o.risk ||
    o.issues?.length ||
    o.legacy ||
    !r.amount ||
    r.amount !== o.amount ||
    o.payment !== '已付款'
  )
    return false
  if (!o.kind)
    return (
      o.status === '已取消' &&
      !o.started &&
      o.cancelActor === a.id &&
      !o.arrivalReview &&
      o.cancelReason !== '平台无法安排' &&
      !o.help
    )
  return (
    o.kind === 'card' &&
    r.exit &&
    c?.owner === a.id &&
    !c.everUsed &&
    !c.gift &&
    !c.void &&
    limitOf(c) > when(a) &&
    !impacts(a, o, r.amount) &&
    groups(c).every((g) => !g.held && g.count === g.total)
  )
}
export function planRefund(a, x, amount, manual = {}) {
  const full = amount === net(x)
  const cleared = x.rewardBatch
    ? a.pointLog
        .filter((row) => row.source === x.rewardBatch && row.type === '到期')
        .reduce((n, r) => n - r.amount, 0)
    : 0
  const funded = Math.max(0, (x.reward || 0) - cleared - (x.recovered || 0) - (x.waived || 0))
  const due = Math.max(0, funded - Math.floor(((net(x) - amount) * (x.item?.grantPerYuan ?? 1)) / 100))
  const points = (x.allocations || []).reduce((n, l) => n + l.n - (l.returned || 0), 0)
  const lost = manual.recover ?? due,
    credit = manual.credit ?? (full ? points : 0)
  const c = !x.couponReturned && a.coupons.find((c) => c.id === x.quote?.coupon && c.held === x.no)
  const voucher =
    manual.voucher ?? (c && full ? (c.expires > when(a) ? '返原券' : manual.platform ? '补券' : '') : '')
  if (
    !Number.isSafeInteger(lost) ||
    lost < 0 ||
    lost > funded ||
    !Number.isSafeInteger(credit) ||
    credit < 0 ||
    credit > points ||
    (voucher &&
      (!c || !['返原券', '补券'].includes(voucher) || (voucher === '返原券' && c.expires <= when(a))))
  )
    return { error: '权益冲突，请核实原单' }
  return { recover: lost, waive: Math.max(0, due - lost), credit, voucher, platform: !!manual.platform }
}
function applyPoints(a, x, r) {
  const p = r.plan
  if (p.recover) recover(a, p.recover, x.no)
  x.recovered = (x.recovered || 0) + p.recover
  x.waived = (x.waived || 0) + p.waive
  let n = p.credit
  for (const l of x.allocations || []) {
    const k = Math.min(n, l.n - (l.returned || 0))
    if (!k) continue
    n -= k
    l.returned = (l.returned || 0) + k
    const src = a.batches.find((b) => b.id === l.source)
    const original = a.batches.find((b) => b.id === src?.origin) || src
    if (!original) {
      r.conflict = '原批次待复核'
      continue
    }
    let end = l.expires
    if (end && end <= when(a)) {
      if (p.platform) end = when(a) + 7 * day
      else {
        original.grace ??= when(a) + 7 * day
        end = original.grace
      }
    }
    if (end && end <= when(a)) {
      r.expired = (r.expired || 0) + k
      continue
    }
    const b = addPoints(a, k, r.no, '返还抵扣分', end)
    b.origin = original.id
    b.source = l.source
  }
  if (!p.voucher) return
  const c = a.coupons.find((c) => c.id === x.quote.coupon && c.held === x.no)
  if (!c || x.couponReturned || (p.voucher === '返原券' && c.expires <= when(a)))
    r.conflict = '原券状态变化，待客服核对'
  else {
    if (p.voucher === '补券')
      a.coupons.push({
        ...c,
        id: nextId(a.market, 'V'),
        replacement: c.id,
        issued: when(a),
        expires: when(a) + 7 * day,
        used: false,
        held: '',
      })
    else Object.assign(c, { held: '', used: false })
    x.couponReturned = r.no
  }
}
const priorBlocked = (a, o) =>
  mine(a).some((n) => n.kind === 'fee' && n.quote.from === o.no && !n.revoked && n.status !== '已取消')
export function applyRefund(a, o, x, d) {
  if (!own(a, o) || !payments(o).includes(x) || !['已付款', '权益结清'].includes(o.payment) || o.legacy)
    return { error: '原交易待核实' }
  if (!d.reason?.trim() || !d.key) return { error: '请填写申请原因' }
  const duplicate = x.refunds?.find((r) => r.key === d.key)
  if (duplicate) return { row: duplicate }
  if (!o.kind && !o.started && o.status !== '已取消') return { error: '请从原单取消预约' }
  const cap = available(x),
    kind = x === o ? o.kind || (o.quote.pass ? '退次' : '服务') : '加时'
  if (cap <= 0 && (x.amount || x.restored || pending(x).length)) return { error: '当前无可退额度或已在处理' }
  if (kind === '退次' && (!o.used || o.returned)) return { error: '没有可退的核销' }
  if (kind === 'fee' && priorBlocked(a, o)) return { error: '请先核实后续升级单' }
  const c = kind === 'card' ? cardFor(a, o) : null
  if (kind === 'card' && (!c || c.gift || c.frozen))
    return { error: c?.gift ? '待领卡请先撤回赠送' : '持卡状态待核实' }
  const requested = d.amount
  if (requested != null && (!Number.isSafeInteger(requested) || requested <= 0))
    return { error: '请核对金额，最多两位小数' }
  const unserved =
    o.status === '已取消' || (x !== o && !x.started && (when(a) < x.from || x.status === '未履行待核退'))
  const amount = unserved ? cap : Math.min(requested ?? cap, cap)
  if (d.keep && (kind !== 'fee' || amount >= net(x) || x.revoked)) return { error: '退清须解除本次付费资格' }
  const exit = !!c && !c.void && (!!d.exit || amount === net(x))
  if (exit && (groups(c).some((g) => g.held) || pending(o).length || c.returnPending))
    return { error: '请先核实占用预约、退次和在途退款' }
  const shares = exit ? whole(c) : d.shares || []
  if (shares.length && (!c || c.void || !validShares(c, shares))) return { error: '请核对分组可退次数' }
  const reference = c ? estimate(x, c, shares) : undefined
  const row = {
    key: d.key,
    no: nextId(a.market, 'R'),
    kind,
    at: when(a),
    payment: x.no,
    requested,
    amount,
    reason: d.reason.trim(),
    exit,
    shares: shares.map((s) => ({ ...s })),
    keep: !!d.keep,
    reference,
    suggestion: unserved
      ? cap
      : c
        ? reference == null
          ? undefined
          : Math.min(reference, amount)
        : kind === 'fee' || requested != null
          ? amount
          : undefined,
    status: '待审核',
    unserved,
  }
  if (c) {
    c.pendingRefund = (c.pendingRefund || 0) + 1
    if (exit) c.frozen = true
    for (const s of shares) groupFor(c, s.key).locked += s.n
    row.transferred = c.owner !== a.id
  }
  if (kind === '退次') {
    const pass = a.passes.find((p) => p.id === o.quote.pass)
    if (!pass || pass.void || pass.frozen) return { error: '卡状态待核实' }
    pass.returnPending = (pass.returnPending || 0) + 1
  }
  ;(x.refunds ??= []).push(row)
  block(o, '退款')
  row.auto = eligible(a, o, row, c)
  if (row.auto) refundEvent(a, o, x, row.no, '核准')
  summarize(x)
  return { row }
}
export function cancelBenefits(a, o) {
  if (!o.amount && !o.quote.points && !o.quote.coupon) return
  const r = applyRefund(a, o, o, { key: 'cancel-' + o.no, reason: o.cancelReason || '平台取消' }).row
  if (r && !o.amount && !o.arrivalReview) refundEvent(a, o, o, r.no, '核准')
}
function summarize(x) {
  x.refund = pending(x).length
    ? x.amount
      ? '退款处理中'
      : '权益待处理'
    : x.refunded
      ? net(x)
        ? '部分退款'
        : '已全退'
      : x.restored
        ? '权益已退'
        : '已结案'
}
function finish(a, o, x, r, success) {
  const c = r.kind === 'card' ? cardFor(a, o) : null
  if (c) {
    for (const s of r.shares) {
      const g = groupFor(c, s.key)
      g.locked -= s.n
      if (success) {
        g.count -= s.n
        g.voided = (g.voided || 0) + s.n
      }
    }
    c.pendingRefund--
    if (r.exit) {
      c.frozen = false
      if (success) c.void = true
    }
  }
  if (r.kind === '退次') {
    const pass = a.passes.find((p) => p.id === o.quote.pass),
      g = groupFor(pass, o.quote.group)
    if (pass) pass.returnPending--
    if (success) {
      if (g?.used && !pass.void && !pass.frozen && !o.returned) {
        g.used--
        g.count++
        o.returned = true
      } else r.conflict = '卡状态变化，退次待复核'
    }
  }
  if (success) {
    if (r.kind === 'fee' && !r.keep && !x.revoked) {
      if (priorBlocked(a, o)) r.conflict = '资格已被后单承接，待复核'
      else {
        x.revoked = true
        if (a.level.no === x.no)
          a.level = x.previous || {
            rank: x.quote.prior,
            no: x.quote.from,
            source: x.quote.from ? '付费升级' : '注册',
          }
        else r.conflict = '保留最新资格，原单待核对'
      }
    }
    applyPoints(a, x, r)
    x.refunded = (x.refunded || 0) + r.amount
    if (!x.amount) x.restored = true
    if (c?.void && !net(x) && !c.everUsed) x.stockReleased = true
    if (x !== o && r.unserved && !net(x) && !x.started) {
      x.status = '未履行已退'
      o.extended = Math.max(0, o.extended - x.minutes)
    }
    upgrade(a, true)
    r.status = x.amount ? '退款成功' : '权益已退'
  }
  r.closed = when(a)
  summarize(x)
  if (!payments(o).some((p) => pending(p).length)) resolve(o, '退款')
}
// Only the isolated operator/event picker calls this. One channel operation per original payment.
export function refundEvent(a, o, x, no, event, opts = {}) {
  if (!own(a, o) || !payments(o).includes(x)) return '无权处理'
  const r = x.refunds?.find((r) => r.no === no)
  if (!r || r.closed) return '请查看原记录'
  const c = r.kind === 'card' ? cardFor(a, o) : null
  if (
    (event === '驳回' && r.status === '待审核') ||
    (event === '核实失败' && ['处理中', '结果未知'].includes(r.status))
  ) {
    r.status = event === '驳回' ? '已驳回' : '已失败'
    r.note = opts.reason || '本地核实未退款，可联系平台复核'
    finish(a, o, x, r, false)
    return
  }
  if (event === '核准' && r.status === '待审核') {
    if (pending(x).some((s) => s.no !== r.no && s.plan)) return '须先查清上一笔'
    if (r.auto && !eligible(a, o, r, c)) {
      r.auto = false
      return '转人工复核'
    }
    if (
      c?.gift ||
      (r.exit && (!c || groups(c).some((g) => g.held))) ||
      (r.kind === 'fee' && priorBlocked(a, x))
    )
      return '关联事实变化，请先核实'
    let amount = opts.amount ?? r.suggestion
    if (!x.amount) amount = 0
    if (amount == null) return '缺少依据，请由客服核定金额'
    if (
      !Number.isSafeInteger(amount) ||
      amount < 0 ||
      (x.amount && !amount) ||
      amount > available(x) + r.amount ||
      (r.unserved && amount !== net(x)) ||
      (r.keep && amount === net(x)) ||
      (c && !c.void && amount === net(x) && !r.exit)
    )
      return '方案超出可退范围，请复核'
    if (
      (opts.amount != null || opts.recover != null || opts.credit != null || opts.voucher != null) &&
      !opts.reason
    )
      return '请填写调整依据'
    expirePoints(a)
    const p = planRefund(a, x, amount, opts)
    if (p.error) return p.error
    Object.assign(r, {
      amount,
      plan: p,
      note: opts.reason || '按原单核准',
      status: '处理中',
      approved: when(a),
    })
    if (!amount) finish(a, o, x, r, true)
    summarize(x)
    return
  }
  if (event === '补记' && r.status === '待补记') {
    finish(a, o, x, r, true)
    return
  }
  if (!['处理中', '结果未知'].includes(r.status)) return '请按当前状态核实'
  if (event === '未明') {
    r.status = '结果未知'
    return
  }
  if (['成功', '本地写入失败'].includes(event)) {
    if ((opts.amount != null && opts.amount !== r.amount) || (opts.payment && opts.payment !== x.no))
      return '渠道信息冲突'
    const receipt = opts.receipt || 'local-' + r.no
    const ledger = (a.market.refundReceipts ??= {})
    if (ledger[receipt] && ledger[receipt] !== r.no) return '凭证冲突'
    ledger[receipt] = r.no
    r.receipt = receipt
    if (event === '本地写入失败') r.status = '待补记'
    else finish(a, o, x, r, true)
    return
  }
  return '请按当前状态核实'
}
