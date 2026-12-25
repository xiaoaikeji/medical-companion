import { now } from '../mock/booking.js'
import { day, localTime, money } from './format.js'
import { levels } from '../mock/benefits.js'
export const when = (a) => a.time?.() ?? now
export const nextId = (m, type) => type + String(++m.serial).padStart(6, '0')
export const mine = (a) => a.market.sales.filter((o) => o.owner === a.id)
export const net = (o) => Math.max(0, (o.amount || 0) - (o.refunded || 0))
export function couponCount(account, at = when(account)) {
  return account.coupons.filter(coupon => !coupon.used && !coupon.held && coupon.expires > at).length
}
export function initBenefits(a, m) {
  a.market = m
  a.level ??= { rank: 0, source: '注册' }
  a.batches ??= []
  a.pointLog ??= []
  a.debt ??= 0
  return a
}
export function progress(a) {
  const p = { count: 0, amount: 0 }
  for (const o of [...a.orders, ...mine(a)]) {
    if (o.owner !== a.id || o.legacy || o.status !== '已完成' || o.kind === 'fee') continue
    if (o.quote.pass) {
      if (o.used && !o.returned && o.countable !== false) p.count++
      continue
    }
    if (!o.kind && net(o) > 0) p.count++
    p.amount += net(o)
  }
  return p
}
export function upgrade(a, refund = false) {
  const p = progress(a),
    key = a.market.basis
  const options = a.market.levels.filter((l) => l.enabled && l[key] > 0)
  const best = options.filter((l) => l[key] <= p[key]).at(-1)
  if (best?.rank > a.level.rank) a.level = { rank: best.rank, source: '自动升级' }
  if (refund && a.level.source === '自动升级' && (best?.rank || 0) < a.level.rank)
    a.qualificationReview = '退款影响升级进度，待客服复核，当前等级保留'
  return p
}
export function feeQuote(a, rank) {
  const m = a.market,
    l = m.levels[rank]
  if (!l?.enabled || rank <= a.level.rank) return { reason: '资格已变化，请返回会员中心' }
  if (l.purchaseEnabled === false || !Number.isSafeInteger(l.price) || l.price <= 0)
    return { reason: '该等级暂不开放购买' }
  const prev = mine(a).find(
    (o) => o.no === a.level.no && o.kind === 'fee' && !o.revoked && o.status === '已完成',
  )
  const off = m.mode === '补差' && prev ? Math.min(l.price, net(prev) + prev.quote.off) : 0
  return {
    id: 'fee',
    rank,
    price: l.price,
    off,
    amount: l.price - off,
    points: 0,
    credit: 0,
    from: a.level.no,
    prior: a.level.rank,
    mode: m.mode,
  }
}
export function memberOffer(a, d) {
  if (d.kind) return
  const rank = a.level?.rank,
    l = (a.market?.levels || levels)[rank]
  const rule = d.item.memberOverrides?.[rank] ?? l
  if (rank && rule && !rule.disabled && rule.mode !== 'off' && rule.off && d.price >= rule.minimum)
    return {
      id: 'member',
      level: rank,
      source: a.level.no,
      label: l.name + '减' + money(rule.off) + '元',
      off: Math.min(rule.off, d.price),
      combine: true,
    }
  // Historic quote regression fixture from the third batch.
  if (!rank && a.member)
    return { id: 'member', label: '样例会员九折', off: Math.floor(d.price / 10), combine: true }
}
export function claimReason(a, c, channel = '主动领取') {
  if (!c?.enabled || !c.channels.includes(channel) || when(a) < c.starts || when(a) >= c.until)
    return '活动未开放或已结束'
  if (c.expires && c.expires <= when(a)) return '已过期'
  if (!c.services && !c.ids?.length && !c.categories?.length && !c.plans?.length) return '未设置适用范围'
  const all = a.market.claims.filter((x) => x.activity === c.id)
  if (channel === '新人' && all.some((x) => x.identity === (a.identity || a.id))) return '本活动新人礼已领取'
  if (all.length >= c.stock) return '已领光'
  if (all.filter((x) => x.owner === a.id).length >= c.limit) return '已达领取上限'
}
export function claim(a, id, channel) {
  const c = a.market.activities.find((x) => x.id === id),
    err = claimReason(a, c, channel)
  if (err) return err
  const no = nextId(a.market, 'V')
  a.market.claims.push({
    activity: id,
    owner: a.id,
    identity: channel === '新人' ? a.identity || a.id : null,
    no,
  })
  a.coupons.push({
    ...JSON.parse(JSON.stringify(c)),
    id: no,
    activity: id,
    issued: when(a),
    expires: c.expires ?? when(a) + day * c.validDays,
  })
}
export function couponReason(c, d, t) {
  if (c.used || c.held) return c.used ? '已使用' : '已占用'
  if (t >= c.expires) return '已过期'
  if (d.price < c.minimum) return '还差 ¥' + money(c.minimum - d.price)
  if (
    d.kind === 'card'
      ? !c.plans?.includes(d.item.id)
      : c.activity && !c.services && !c.ids?.includes(d.item.id) && !c.categories?.includes(d.item.category)
  )
    return '不适用本次购买'
  return ''
}
function movement(a, type, amount, no, source) {
  a.points += amount
  a.pointLog.unshift({ id: nextId(a.market, 'J'), at: when(a), type, amount, no, source, balance: a.points })
}
export function addPoints(a, n, no, type = '消费赠分', expires) {
  if (!Number.isSafeInteger(n) || n <= 0) return
  const until = expires ?? (a.market.pointDays ? when(a) + a.market.pointDays * day : 0)
  const paid = Math.min(a.debt, n)
  const b = { id: nextId(a.market, 'P'), no, at: when(a), expires: until, free: n - paid, locked: 0 }
  a.debt -= paid
  a.batches.push(b)
  movement(a, type, n, no, b.id)
  if (paid) a.pointLog[0].offset = paid
  return b
}
export function ordered(a) {
  return [...a.batches].sort((x, y) => (x.expires || Infinity) - (y.expires || Infinity) || x.at - y.at)
}
export function expirePoints(a) {
  for (const b of a.batches)
    if (b.free && b.expires && when(a) >= b.expires) {
      movement(a, '到期', -b.free, b.no, b.id)
      b.free = 0
    }
}
export function recover(a, n, no) {
  const bs = ordered(a).sort((x, y) => Number(y.no === no) - Number(x.no === no))
  for (const b of bs) {
    const k = Math.min(n, b.free)
    if (k) {
      b.free -= k
      n -= k
      movement(a, '扣回赠分', -k, no, b.id)
    }
  }
  if (n) {
    a.debt += n
    movement(a, '扣回赠分', -n, no)
  }
}
export function holdPoints(a, o, n) {
  if (!a.market) {
    a.points -= n
    return
  }
  expirePoints(a)
  if (n > a.points && n) throw Error('可用积分变化，请重新确认')
  o.allocations = []
  for (const b of ordered(a)) {
    const used = Math.min(n, b.free)
    if (!used) continue
    b.free -= used
    b.locked += used
    n -= used
    o.allocations.push({ source: b.id, n: used, expires: b.expires })
    movement(a, '锁定', -used, o.no, b.id)
  }
  if (n) throw Error('积分批次异常')
}
export function resolvePoints(a, o, paid) {
  if (!a.market) {
    if (!paid) a.points += o.quote.points
    return
  }
  if (o.pointsResolved) return
  for (const line of o.allocations || []) {
    const b = a.batches.find((b) => b.id === line.source)
    b.locked -= line.n
    if (!paid) {
      const repay = Math.min(a.debt, line.n)
      a.debt -= repay
      b.free += line.n - repay
    }
    movement(a, paid ? '抵扣' : '解锁', paid ? 0 : line.n, o.no, b.id)
    if (paid) a.pointLog[0].spent = line.n
  }
  o.pointsResolved = true
  const coupon = a.coupons.find((c) => c.held === o.no)
  if (coupon) Object.assign(coupon, { used: paid, held: paid ? o.no : '' })
  expirePoints(a)
}
export function accrue(a, o) {
  if (!a.market || o.legacy || o.status !== '已完成' || o.accrued || o.owner !== a.id) return
  o.accrued = true
  if (!o.quote.pass && o.kind !== 'fee') {
    o.reward = Math.floor((net(o) * (o.item.grantPerYuan ?? 1)) / 100)
    o.rewardBatch = addPoints(a, o.reward, o.no)?.id
  }
  upgrade(a)
}
export function refreshAccount(a) {
  if (!a.market) return
  expirePoints(a)
  for (const o of a.orders) accrue(a, o)
  upgrade(a)
}
export const groups = (c) => c.groups || [c]
export const groupFor = (c, key) => c && groups(c).find((g) => (g.key || '') === (key || ''))
export const limitOf = (c) => c.expires ?? c.activateBy ?? Infinity
export const left = (g) => g.count - (g.locked || 0)
export const remaining = (c) => groups(c).reduce((n, g) => n + left(g), 0)
export const passState = (c, t) =>
  c.void
    ? '已作废'
    : c.frozen
      ? '退款中'
      : c.gift
        ? '赠送中'
        : limitOf(c) < t
          ? '已过期'
          : !remaining(c)
            ? '暂无可用次数'
            : !c.activated && c.groups
              ? '待激活'
              : '可使用'
export const validity = (c) => (c.months ? c.months + ' 个月' : c.days + ' 天')
export function passOffers(a, d, t) {
  const list = []
  for (const c of [...a.passes].sort((x, y) => limitOf(x) - limitOf(y)))
    for (const g of groups(c)) {
      const reason = !g.ids.includes(d.item.id)
        ? '不适用此项目'
        : !left(g) || c.frozen || c.void || c.gift || (c.owner && c.owner !== a.id)
          ? '无可用次数'
          : Math.max(d.start || 0, t) > limitOf(c)
            ? '超出卡有效期'
            : !d.start
              ? '请先确认时间'
              : ''
      list.push({
        id: g.key ? c.id + '-' + g.key : c.id,
        pass: c.id,
        group: g.key,
        label: c.name + ' · ' + (g.name && g.key ? g.name : g.group),
        price: d.price,
        amount: 0,
        off: d.price,
        credit: 0,
        points: 0,
        info:
          '用1次 · 可用' +
          left(g) +
          '次 · ' +
          (c.expires ? '至 ' + localTime(c.expires).slice(0, 10) : '首用激活 ' + validity(c)),
        reason,
      })
    }
  const first = list.find((x) => !x.reason)
  if (first) first.info = '推荐 · ' + first.info
  return list
}
function activate(c, t) {
  c.activated = t
  if (!c.months) {
    c.expires = t + c.days * day
    return
  }
  const date = new Date(t + 8 * 3600000),
    n = date.getUTCDate()
  date.setUTCMonth(date.getUTCMonth() + c.months, 1)
  const last = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 0)).getUTCDate()
  date.setUTCDate(Math.min(n, last))
  c.expires = date.getTime() - 8 * 3600000
}
export function redeem(a, o, t) {
  const c = a.passes.find((c) => c.id === o.quote.pass),
    g = groupFor(c, o.quote.group)
  if (
    !g ||
    o.used ||
    !o.occupied ||
    g.held < 1 ||
    c.frozen ||
    c.gift ||
    c.void ||
    (c.owner && a.id !== c.owner) ||
    Math.max(o.start, t) > limitOf(c)
  )
    return '次卡需重新核实'
  g.held--
  g.used++
  o.used = true
  c.everUsed = true
  if (!c.activated && c.groups) activate(c, t)
}
export function availability(a, plan, exclude) {
  const rows = a.market.sales.filter(
    (o) =>
      o !== exclude &&
      o.kind === 'card' &&
      o.item.id === plan.id &&
      !o.stockReleased &&
      o.status !== '已取消',
  )
  const stock = plan.stock == null ? '不限' : Math.max(0, plan.stock - rows.length)
  return {
    stock,
    reason:
      !plan.enabled || when(a) < plan.starts || when(a) >= plan.until
        ? '已停售'
        : !stock
          ? '已售罄'
          : rows.filter((o) => o.owner === a.id).length >= plan.limit
            ? '已达限购数量'
            : '',
  }
}
export function issue(a, o) {
  const c = {
    ...JSON.parse(JSON.stringify(o.item)),
    id: nextId(a.market, 'K'),
    buyer: a.id,
    owner: a.id,
    order: o.no,
    issued: when(a),
  }
  for (const g of c.groups) Object.assign(g, { count: g.total, held: 0, used: 0, locked: 0 })
  if (c.activateDays) c.activateBy = c.issued + c.activateDays * day
  if (!c.giftable && !c.firstUse) activate(c, c.issued)
  o.card = c.id
  a.passes.unshift(c)
}
const unavailable = a => !a?.id || a.closed || a.disabled || a.accountDisabled
export const giftDeadline = (a, c, at = when(a)) =>
  Math.min(c.activateBy ?? Infinity, limitOf(c), at + a.market.giftHours * 3600000)

export function giftReason(a, c, current = null, at = a && when(a)) {
  if (unavailable(a)) return '当前账号不可办理赠送'
  if (!c || !a.passes.includes(c) || c.owner !== a.id) return '已不再持有这张卡'
  if (c.buyer !== a.id) return '好友赠送的卡不能再次赠送'
  if (c.gift && c.gift !== current?.no) return '这张卡已在赠送中'
  if (!c.giftable) return '此套餐不支持赠送'
  if (c.void) return '这张卡已失效'
  if (c.activated || c.everUsed) return '已激活或使用过的卡不能赠送'
  if (Math.min(c.activateBy ?? Infinity, limitOf(c)) <= at) return '已过最晚激活时间'
  if (c.frozen || c.pendingRefund || c.returnPending ||
      mine(a).some(o => o.kind === 'card' && o.card === c.id && o.refunds?.some(r => !r.closed)))
    return '售后处理中，暂不能赠送'
  if (groups(c).some(g => g.held || g.locked)) return '次数被占用或冻结，暂不能赠送'
  if (!groups(c).length || groups(c).some(g => g.used || g.voided || g.revoked || !g.total || g.count !== g.total))
    return '只有次数完整的卡可以赠送'
}

export function giftCard(sender, r) {
  if (!sender || !r || !r.key || r.status !== '待领取' || r.owner !== sender.id) return
  return sender.passes.find(c => c.id === r.card && c.gift === r.no && c.owner === sender.id)
}

export function gift(a, c) {
  const error = giftReason(a, c)
  if (error) return { error }
  const m = a.market,
    no = nextId(m, 'G')
  const row = {
    no,
    card: c.id,
    name: c.name,
    owner: a.id,
    status: '待领取',
    key: no + '-' + Math.random().toString(36).slice(2),
    end: giftDeadline(a, c),
  }
  c.gift = no
  m.gifts.push(row)
  return row
}
export function transfer(sender, target, key, action) {
  const r = sender?.market.gifts.find((g) => g.key === key && g.owner === sender.id)
  const c = giftCard(sender, r)
  if (!c) return '本轮赠送已结束'
  if (Math.min(r.end, c.activateBy ?? Infinity, limitOf(c)) <= when(sender)) {
    c.gift = ''
    r.status = '已超时'
    return r.status
  }
  if (unavailable(sender) || unavailable(target)) return '当前账号不可办理赠送'
  if (action === '撤回' && target === sender) r.status = '已撤回'
  else if (
    action === '领取' &&
    target.id !== sender.id &&
    !target.closed &&
    target.market === sender.market
  ) {
    const reason = giftReason(sender, c, r)
    if (reason) return reason
    c.owner = target.id
    sender.passes.splice(sender.passes.indexOf(c), 1)
    target.passes.unshift(c)
    r.to = target.id
    r.status = '已领取'
  } else return '请核实领取账号'
  c.gift = ''
}
