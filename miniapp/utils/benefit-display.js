import { money } from './format.js'

// 保留原流水类型和金额，只转换用户看到的说明。
export function pointEntry(row) {
  const type = { 锁定: '冻结', 解锁: '解冻' }[row.type] || row.type
  const quantity = row.spent ? row.spent + ' 分' : (row.amount > 0 ? '+' : '') + row.amount
  const balance = row.balance < 0 ? '待补 ' + -row.balance : '可用余额 ' + row.balance
  return { ...row, type, quantity, balance }
}

export function cardLabel(card) {
  if (card.id === 'heart' || card.id === 'first') return '体验样卡'
  return '卡号 ' + card.id
}

export function pointsUnavailable(plan, item, balance) {
  if (plan.reason) return '请重选结算方式'
  if (plan.pass) return '使用次卡不再抵扣积分'
  if (item.pointsEnabled === false || item.pointsCap === 0 || item.pointsRate === 0)
    return '本项目未开放积分抵扣'
  if (!plan.combine) return '该优惠不能与积分同用'
  if (balance <= 0) return '暂无可用积分'
  if (!plan.max) return plan.amount ? '本次可抵金额不足 0.01 元' : '本次无需支付'
  return ''
}

export const discount = level => level.off
  ? '指定服务满' + money(level.minimum) + '元减' + money(level.off) + '元'
  : '暂无指定服务减免'

export const couponPast = (c, now) => !!c.used || (!c.held && c.expires <= now)
export const couponState = (c, now) =>
  c.used ? '已使用' : c.held ? '已占用' : c.expires <= now ? '已过期' : ''

const PLAN_THEMES = ['theme-apricot', 'theme-gold', 'theme-honey', 'theme-peach', 'theme-sand']
const PLAN_THEME_MAP = {
  trial: 'theme-peach',
  three: 'theme-apricot',
  six: 'theme-gold',
  year: 'theme-honey',
  mix: 'theme-sand',
}

export function isPlanOnSale(plan, at) {
  if (!plan?.enabled) return false
  if (plan.starts != null && typeof at === 'number' && at < plan.starts) return false
  if (plan.until != null && typeof at === 'number' && at >= plan.until) return false
  return true
}

export function planTotalCount(plan) {
  return (plan?.groups || []).reduce((sum, g) => sum + (Number(g.total) || 0), 0)
}

export function planStockText(supply, limit) {
  const stock = supply?.stock
  const stockText = stock === '不限' ? '库存不限' : '剩余 ' + (stock ?? 0) + ' 份'
  const limitText = limit ? '每账号限购 ' + limit + ' 份' : ''
  return {
    stockText,
    limitText,
    summary: [stockText, limitText].filter(Boolean).join(' · '),
  }
}

export function planActivationText(plan) {
  const firstUse = Boolean(plan?.giftable || plan?.firstUse)
  const giftable = Boolean(plan?.giftable)
  return {
    firstUse,
    giftable,
    short: firstUse ? '首用激活' : '到账生效',
    mode: firstUse ? '首次核销激活' : '购卡到账生效',
    deadline: firstUse && plan?.activateDays ? '发卡后 ' + plan.activateDays + ' 天内激活' : '',
    gift: giftable ? '未激活整卡可赠亲友，领取不激活' : '仅限购买账号持卡使用，不可转赠',
  }
}

function comparableService(svc, minutes) {
  return Boolean(
    svc &&
    svc.enabled !== false &&
    !svc.saleClosed &&
    typeof svc.price === 'number' &&
    Number.isFinite(svc.price) &&
    svc.price > 0 &&
    svc.minutes === minutes,
  )
}

export function planGroupSummary(plan, serviceById) {
  const rawGroups = Array.isArray(plan?.groups) ? plan.groups : []
  const isCombo = rawGroups.length > 1
  const totalCount = planTotalCount(plan)
  let summaryTag = '共' + totalCount + '次'
  if (isCombo) {
    summaryTag = rawGroups.length + '组独立计次 · 共' + totalCount + '次'
  } else if (rawGroups[0]?.ids?.length > 1) {
    summaryTag = rawGroups[0].ids.length + '项共用' + rawGroups[0].total + '次'
  }
  const groups = rawGroups.map((g, idx) => {
    const ids = Array.isArray(g.ids) ? g.ids : []
    const shared = ids.length > 1
    const items = ids.map((id) => {
      const svc = typeof serviceById === 'function' ? serviceById(id) : null
      return {
        id,
        name: svc?.name || g.name || '体验陪诊',
        minutes: g.minutes,
        comparablePrice: comparableService(svc, g.minutes) ? Math.round(svc.price * 100) : null,
      }
    })
    const quotaLabel = shared
      ? '共用' + g.total + '次'
      : isCombo
        ? '独立' + g.total + '次'
        : '共' + g.total + '次'
    const scopeHint = shared
      ? '以下 ' + items.length + ' 项合计可用 ' + g.total + ' 次，不累加'
      : isCombo
        ? '本组独立计次 · 每次 ' + g.minutes + ' 分钟'
        : '每次 ' + g.minutes + ' 分钟'
    return {
      key: g.key || g.name || String(idx),
      name: g.name || items[0]?.name || '套餐服务',
      total: g.total,
      minutes: g.minutes,
      shared,
      quotaLabel,
      scopeHint,
      items,
    }
  })
  return { isCombo, totalCount, summaryTag, groups }
}

export function planListQuotaTag(plan, summary) {
  if (summary?.isCombo && String(plan?.desc || '').includes('独立计次')) {
    return '共' + summary.totalCount + '次'
  }
  return summary?.summaryTag || ''
}

export function planSavings(plan, serviceById) {
  if (!Number.isSafeInteger(plan?.price) || plan.price <= 0) return null
  if (!Array.isArray(plan?.groups) || plan.groups.length !== 1) return null
  const g = plan.groups[0]
  if (
    !Array.isArray(g?.ids) ||
    g.ids.length !== 1 ||
    !Number.isSafeInteger(g.total) ||
    g.total <= 0 ||
    !Number.isSafeInteger(g.minutes) ||
    g.minutes <= 0
  ) {
    return null
  }
  const svc = typeof serviceById === 'function' ? serviceById(g.ids[0]) : null
  if (!comparableService(svc, g.minutes)) return null
  const singleUnit = Math.round(svc.price * 100)
  const singleTotal = singleUnit * g.total
  const saved = singleTotal - plan.price
  if (saved <= 0) return null
  return {
    serviceName: svc.name,
    count: g.total,
    singleUnit,
    singleTotal,
    planPrice: plan.price,
    average: Math.round(plan.price / g.total),
    saved,
    note:
      '按' +
      svc.name +
      '单买参考价合计 ¥' +
      money(singleTotal) +
      '，全部用完预计省 ¥' +
      money(saved) +
      '；会员、券或积分可能影响实际差额。',
  }
}

export function planCardTheme(plan, index = 0) {
  return PLAN_THEME_MAP[plan?.id] || PLAN_THEMES[Math.abs(Number(index) || 0) % PLAN_THEMES.length]
}
