import { money, localTime } from './format.js'
import { groups as cardGroups, left, limitOf, passState, remaining, validity } from './benefits.js'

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

export const isValidPlanPrice = (v) => Number.isSafeInteger(v) && v > 0
export const isValidCents = (v) => Number.isSafeInteger(v) && v >= 0

export function saleRecordAmountText(o) {
  if (!o || !isValidCents(o.amount)) return '金额待核对'
  if (o.payment === '权益结清' && o.amount === 0) return '权益结清 ¥0'
  if (o.amount === 0) return o.status === '待付款' ? '待权益结清 ¥0' : '¥0'
  return '¥' + money(o.amount)
}

export function cardPointsUnavailable(planQuote, item, balance) {
  if (!planQuote || planQuote.reason) return '请先重新选择优惠'
  if (item?.pointsEnabled === false || item?.pointsCap === 0 || item?.pointsRate === 0)
    return '本套餐未开放积分抵扣'
  if (!planQuote.combine) return '当前优惠券不可与积分同用'
  if ((balance || 0) <= 0) return '暂无可用积分'
  if (!planQuote.max) return planQuote.amount ? '本次可抵金额不足 0.01 元' : '优惠已全额抵扣，无需使用积分'
  return ''
}

export function purchaseFeeState(sale, quoteObj, choices, item, balance) {
  const rawOriginal = sale ? (sale.price ?? sale.quote?.price ?? item?.price) : item?.price
  const originalInvalid = !isValidPlanPrice(rawOriginal)
  const originalPrice = originalInvalid ? null : rawOriginal
  const originalPriceText = originalInvalid ? '价格待核对' : '¥' + money(rawOriginal)

  if (sale) {
    const rawPayable = sale.amount
    const amountInvalid = !isValidCents(rawPayable)
    const unknown = amountInvalid
    const couponOff = isValidCents(sale.quote?.off) ? sale.quote.off : 0
    const pointsUsed = isValidCents(sale.quote?.points) ? sale.quote.points : 0
    const pointsCredit = isValidCents(sale.quote?.credit) ? sale.quote.credit : 0
    const totalDiscount = couponOff + pointsCredit
    const payable = amountInvalid ? null : rawPayable
    const zeroDue = !amountInvalid && rawPayable === 0

    let offerSummary = '暂无可用优惠'
    if (amountInvalid) offerSummary = '原单金额待核对'
    else if (couponOff > 0 && pointsCredit > 0) offerSummary = '已选套餐券与积分'
    else if (couponOff > 0) offerSummary = sale.quote?.label || '已选指定套餐券'
    else if (pointsCredit > 0) offerSummary = '已用积分抵扣'

    let payableLabel = '应付金额'
    if (amountInvalid) payableLabel = '原单金额'
    else if (sale.busy || sale.payment === '核实中') payableLabel = '原单金额'
    else if (sale.payment === '已关闭') payableLabel = '原应付'
    else if (sale.payment === '权益结清') payableLabel = '权益结清'
    else if (sale.payment === '已付款') payableLabel = '实付金额'
    else payableLabel = rawPayable === 0 ? '待权益结清' : '待付金额'

    return {
      unknown,
      priceInvalid: false,
      originalInvalid,
      amountInvalid,
      originalPrice,
      originalPriceText,
      couponOff,
      pointsUsed,
      pointsCredit,
      totalDiscount,
      payable,
      zeroDue,
      eligibleCoupons: 0,
      canUsePoints: false,
      offerSummary,
      payableLabel,
      payableText: amountInvalid ? '金额待核对' : '¥' + money(rawPayable),
    }
  }

  const priceInvalid = !isValidPlanPrice(item?.price)
  const quoteInvalid =
    !quoteObj ||
    Boolean(quoteObj.reason) ||
    !isValidPlanPrice(quoteObj.price) ||
    !isValidCents(quoteObj.amount) ||
    quoteObj.amount > quoteObj.price ||
    !isValidCents(quoteObj.off ?? 0) ||
    !isValidCents(quoteObj.credit ?? 0)
  const unknown = priceInvalid || quoteInvalid
  const couponOff = unknown ? 0 : (quoteObj.off || 0)
  const pointsUsed = unknown ? 0 : (quoteObj.points || 0)
  const pointsCredit = unknown ? 0 : (quoteObj.credit || 0)
  const totalDiscount = couponOff + pointsCredit
  const payable = unknown ? null : quoteObj.amount
  const zeroDue = !unknown && payable === 0
  const eligibleCoupons = (choices || []).filter((c) => c.coupon && !c.reason).length
  const canUsePoints = !unknown && !cardPointsUnavailable(quoteObj, item, balance)

  let offerSummary = '暂无可用优惠'
  if (priceInvalid) offerSummary = '套餐价格异常，暂不可购'
  else if (unknown) offerSummary = '原优惠不可用，请重选'
  else if (couponOff > 0 && pointsCredit > 0) offerSummary = '已选套餐券与积分'
  else if (couponOff > 0) offerSummary = quoteObj?.label || '已选指定套餐券'
  else if (pointsCredit > 0) offerSummary = '已用积分抵扣'
  else if (eligibleCoupons > 0) offerSummary = '未选优惠 · ' + eligibleCoupons + ' 张可用券'
  else if (canUsePoints) offerSummary = '未选优惠 · 可抵积分'

  const payableLabel = zeroDue ? '权益结清' : '应付金额'
  const payableText = priceInvalid ? '金额待核对' : unknown ? '待核对' : '¥' + money(payable)

  return {
    unknown,
    priceInvalid,
    originalInvalid,
    amountInvalid: false,
    originalPrice,
    originalPriceText,
    couponOff,
    pointsUsed,
    pointsCredit,
    totalDiscount,
    payable,
    zeroDue,
    eligibleCoupons,
    canUsePoints,
    offerSummary,
    payableLabel,
    payableText,
  }
}

export function passCardTheme(card, index = 0) {
  const planId = String(card?.planId || '')
  if (planId && PLAN_THEME_MAP[planId]) return PLAN_THEME_MAP[planId]
  const name = String(card?.name || '')
  if (name.includes('孝心') || name.includes('6次') || name.includes('六次')) return 'theme-gold'
  if (name.includes('体验')) return 'theme-peach'
  if (name.includes('探访') || name.includes('年')) return 'theme-honey'
  if (name.includes('组合') || (Array.isArray(card?.groups) && card.groups.length > 1)) return 'theme-sand'
  if (name.includes('3次') || name.includes('三次')) return 'theme-apricot'
  return planCardTheme(card, index)
}

export function passCardSummary(card, at, ownerId, gifts = [], serviceById = null) {
  const rawGroups = cardGroups(card)
  const totalHeld = rawGroups.reduce((n, g) => n + (g.held || 0), 0)
  const totalLocked = rawGroups.reduce((n, g) => n + (g.locked || 0), 0)
  const totalVoided = rawGroups.reduce((n, g) => n + (g.voided || g.revoked || 0), 0)
  const expired = !card?.void && limitOf(card) < at
  const rawState = passState(card, at)
  const hasTempHold = !card?.void && (totalHeld > 0 || totalLocked > 0)
  const totalAvailable = card?.void ? 0 : remaining(card)

  let state = rawState
  if (!card?.void && !card?.frozen && !card?.gift && !expired && totalAvailable === 0) {
    if (totalLocked > 0 && totalHeld === 0) state = '售后冻结'
    else if (totalHeld > 0) state = '预约占用中'
  }

  const active = ['可使用', '待激活', '赠送中', '退款中'].includes(rawState) || hasTempHold
  const bookable = ['可使用', '待激活'].includes(rawState)
  const hasFullLock = !card?.void && totalAvailable === 0 && totalLocked > 0
  const isFrozen = Boolean(card?.gift || card?.frozen || hasFullLock)
  const isGiftedIn = Boolean(card?.buyer && ownerId && card.buyer !== ownerId)
  const sourceLabel = isGiftedIn ? '好友赠送' : '本人购买'
  const theme = passCardTheme(card)
  const giftRound = card?.gift ? (gifts || []).find((g) => g.no === card.gift) || null : null

  let periodText = ''
  let periodParts = []
  if (card?.void) {
    periodText = '本卡已作废'
    periodParts = ['本卡已作废']
  } else if (card?.expires) {
    periodText = expired
      ? '已于 ' + localTime(card.expires) + ' 过期'
      : '有效至 ' + localTime(card.expires)
    periodParts = [periodText]
  } else if (card?.activateBy) {
    periodText = expired
      ? '已超激活期限（' + localTime(card.activateBy) + '）'
      : '首用起 ' + validity(card) + ' · ' + localTime(card.activateBy) + ' 前激活'
    periodParts = expired
      ? ['已超激活期限', localTime(card.activateBy)]
      : ['首用起 ' + validity(card), localTime(card.activateBy) + ' 前激活']
  } else {
    periodText = '首次核销激活 · 激活后有效 ' + validity(card)
    periodParts = ['首用起 ' + validity(card), '不限激活期']
  }

  let statusNotice = ''
  if (card?.gift) {
    statusNotice = '赠送中已冻结' + (giftRound?.end ? ' · 领取截止 ' + localTime(giftRound.end) : '') + ' · 暂不可预约'
  } else if (card?.frozen) {
    statusNotice = '整卡退款处理中 · 已冻结，暂不可预约或赠送'
  } else if (!card?.void && !expired && totalAvailable === 0 && totalLocked > 0 && totalHeld === 0) {
    statusNotice = '当前剩余次数均处于售后冻结中，结案或驳回后更新'
  } else if (!card?.void && !expired && totalAvailable === 0 && totalHeld > 0) {
    statusNotice = '次数已被预约占用，服务开始前取消可释放恢复'
  } else if (!card?.void && totalLocked > 0) {
    statusNotice = '其中 ' + totalLocked + ' 次处于售后冻结中'
  }

  const multi = rawGroups.length > 1
  const groups = rawGroups.map((g, idx) => {
    const ids = Array.isArray(g.ids) ? g.ids : []
    const shared = ids.length > 1
    const available = card?.void ? 0 : Math.max(0, left(g))
    const held = g.held || 0
    const used = g.used || 0
    const locked = g.locked || 0
    const voided = g.voided || g.revoked || 0
    const serviceHint = shared
      ? ids
          .map((id) => (typeof serviceById === 'function' ? serviceById(id)?.name : '') || g.name || g.group || '体验陪诊')
          .join(' / ')
      : ''

    let primaryText = '可用 ' + available + ' 次'
    let primaryShowsLocked = false
    let primaryShowsHeld = false

    if (card?.void) {
      primaryText = '已作废'
    } else if (card?.gift) {
      primaryText = '赠送冻结 ' + available + ' 次'
    } else if (card?.frozen) {
      if (locked > 0) {
        primaryText = '售后冻结 ' + locked + ' 次'
        primaryShowsLocked = true
      } else if (available > 0) {
        primaryText = '冻结余 ' + available + ' 次'
      } else {
        primaryText = used > 0 ? '本组已用完' : voided > 0 ? '本组已退清' : '无剩余次数'
      }
    } else if (available === 0 && locked > 0) {
      primaryText = '售后冻结 ' + locked + ' 次'
      primaryShowsLocked = true
    } else if (expired) {
      if (available > 0) {
        primaryText = '余 ' + available + ' 次（已过期）'
      } else if (held > 0) {
        primaryText = '预约占用 ' + held + ' 次'
        primaryShowsHeld = true
      } else {
        primaryText = used > 0 ? '已用完' : voided > 0 ? '已退清' : '无剩余次数'
      }
    } else if (available === 0 && held > 0) {
      primaryText = '预约占用 ' + held + ' 次'
      primaryShowsHeld = true
    } else if (available === 0) {
      primaryText = voided > 0 && !used ? '本组已退清' : '暂无可用次数'
    }

    const secondaryParts = []
    if (card?.frozen && available > 0 && primaryShowsLocked) secondaryParts.push('余 ' + available)
    if (held > 0 && !primaryShowsHeld) secondaryParts.push('已占 ' + held)
    if (used > 0) secondaryParts.push('已用 ' + used)
    if (locked > 0 && !primaryShowsLocked) secondaryParts.push('售后冻结 ' + locked)
    if (voided > 0) secondaryParts.push('已退 ' + voided)
    if (!secondaryParts.length && bookable && available > 0) secondaryParts.push('暂未使用')
    if (!secondaryParts.length && primaryShowsHeld && !expired) secondaryParts.push('开始前取消可释放')

    return {
      key: g.key || g.id || String(idx),
      name: g.group || g.name || '套餐服务',
      shared,
      scopeTag: shared ? ids.length + '项共用' : multi ? '独立计次' : '',
      serviceHint,
      available,
      held,
      used,
      locked,
      voided,
      primaryText,
      secondaryParts,
      secondaryText: secondaryParts.join(' · '),
    }
  })

  return {
    id: card.id,
    name: card.name,
    label: cardLabel(card),
    state,
    active,
    bookable,
    expired,
    isFrozen,
    isGiftedIn,
    sourceLabel,
    theme,
    giftRound,
    periodText,
    periodParts,
    statusNotice,
    actionText: bookable ? '去使用 ›' : card?.gift ? '查看赠送 ›' : '查看详情 ›',
    remaining: totalAvailable,
    totalAvailable,
    totalHeld,
    totalLocked,
    totalVoided,
    multi,
    activated: Boolean(card?.activated),
    firstUse: Boolean(card?.groups && (card?.giftable || card?.firstUse || !card?.activated)),
    groups,
  }
}

export function passCardDetail(card, at, ownerId, gifts = [], serviceById = null, liveServiceById = null, catalogState = null) {
  if (!card) return null
  const summary = passCardSummary(card, at, ownerId, gifts, serviceById)
  const rawGroups = cardGroups(card)
  const expired = summary.expired
  const totalAvailable = summary.totalAvailable

  const periodParts = card.void
    ? ['本卡已作废']
    : card.expires
      ? [
          expired
            ? '已于 ' + localTime(card.expires) + ' 过期'
            : '有效至 ' + localTime(card.expires),
        ]
      : card.activateBy
        ? expired
          ? ['已超激活期限', localTime(card.activateBy)]
          : ['首次核销起 ' + validity(card), localTime(card.activateBy) + ' 前激活']
        : ['首次核销起 ' + validity(card), '不限激活期']

  let statusNotice = summary.statusNotice
  if (!statusNotice) {
    if (card.void) {
      statusNotice = '本卡已作废，不可继续预约或延期'
    } else if (expired) {
      statusNotice = card.expires
        ? '本卡已过有效期，已保留历史与售后入口'
        : '已超激活期限，暂停新预约与赠送，保留售后与记录'
    } else if (totalAvailable === 0 && !summary.totalHeld && !summary.totalLocked) {
      statusNotice = summary.totalVoided > 0 && rawGroups.every((g) => !(g.used || 0))
        ? '本卡次数已全部退清，已保留历史记录'
        : '本卡次数已全部用完，已保留历史记录'
    }
  }

  let activationHint = ''
  if (summary.bookable) {
    if (!summary.activated && summary.isGiftedIn) {
      activationHint = '受赠不重置激活期，验证开始才激活'
    } else if (!summary.activated && summary.firstUse) {
      activationHint = '预约占用不激活，验证开始才激活'
    } else {
      activationHint = '本人和家人都可用，验证开始才核销'
    }
  }

  const groups = rawGroups.map((g, idx) => {
    const ids = Array.isArray(g.ids) ? g.ids : []
    const shared = ids.length > 1
    const available = card.void ? 0 : Math.max(0, left(g))
    const held = g.held || 0
    const used = g.used || 0
    const locked = g.locked || 0
    const voided = g.voided || g.revoked || 0
    const minutes = Number.isSafeInteger(g.minutes) && g.minutes > 0 ? g.minutes : 0
    const scopeTag = shared
      ? ids.length + '项共用'
      : summary.multi
        ? '独立计次'
        : ''
    const scopeDesc = shared
      ? '组内 ' + ids.length + ' 项共用剩余次数，不累加'
      : ''

    const metrics = []
    if (card.gift) {
      metrics.push({ label: '赠送冻结', value: available, tone: 'frozen' })
    } else if (card.frozen && locked === 0 && available > 0) {
      metrics.push({ label: '冻结余次', value: available, tone: 'frozen' })
    } else if (!card.void && expired && available > 0) {
      metrics.push({ label: '已过期余次', value: available, tone: 'muted' })
    } else {
      metrics.push({
        label: '可用',
        value: available,
        tone: available > 0 && summary.bookable ? 'accent' : 'muted',
      })
    }
    metrics.push({ label: '已占', value: held, tone: held > 0 ? 'warm' : 'muted' })
    metrics.push({ label: '已用', value: used, tone: 'muted' })
    if (locked > 0) metrics.push({ label: '售后冻结', value: locked, tone: 'refund' })
    if (voided > 0) metrics.push({ label: '已退', value: voided, tone: 'muted' })

    const fallbackDisabled = card.gift
      ? '赠送中'
      : card.frozen || (available === 0 && locked > 0)
        ? '售后冻结'
        : card.void
          ? '已作废'
          : expired
            ? '已过期'
            : available === 0 && held > 0
              ? '预约占用中'
              : available === 0 && voided > 0 && !used
                ? '已退清'
                : '暂无余次'

    const items = ids.map((id) => {
      const hasLiveLookup = typeof liveServiceById === 'function'
      const base = typeof serviceById === 'function' ? serviceById(id) : null
      const baseName = base?.name || ''
      const itemBookableBase =
        summary.bookable &&
        available > 0 &&
        !card.gift &&
        !card.frozen &&
        !card.void &&
        !expired

      if (catalogState === 'error') {
        return {
          id,
          valid: true,
          stopped: false,
          offSale: false,
          name: baseName || '未匹配服务',
          note: itemBookableBase ? '服务目录加载失败，请稍后重试' : '',
          bookable: false,
          actionText: itemBookableBase ? '目录异常' : fallbackDisabled,
        }
      }
      if (catalogState === 'loading') {
        return {
          id,
          valid: true,
          stopped: false,
          offSale: false,
          name: baseName || '未匹配服务',
          note: itemBookableBase ? '服务目录加载中，请稍候再试' : '',
          bookable: false,
          actionText: itemBookableBase ? '目录加载中' : fallbackDisabled,
        }
      }
      if (hasLiveLookup) {
        const live = liveServiceById(id) || null
        if (!live) {
          if (!base) {
            return {
              id,
              valid: false,
              stopped: false,
              offSale: false,
              name: '未匹配服务',
              note: '该项目已下架或不存在，暂不可预约',
              bookable: false,
              actionText: '项目异常',
            }
          }
          return {
            id,
            valid: true,
            stopped: false,
            offSale: false,
            unavailable: true,
            name: base.name,
            note: '当前服务目录暂未开放此项目，原卡权益保留',
            bookable: false,
            actionText: itemBookableBase ? '暂不可约' : fallbackDisabled,
          }
        }
        if (live.stopped) {
          return {
            id,
            valid: true,
            stopped: true,
            offSale: Boolean(live.offSale),
            name: live.name || baseName || '未匹配服务',
            note: '该项目已停止履约，请联系客服处理',
            bookable: false,
            actionText: '停止履约',
          }
        }
        return {
          id,
          valid: true,
          stopped: false,
          offSale: Boolean(live.offSale),
          name: live.name || baseName || '未匹配服务',
          note: live.offSale ? '已停售 · 本卡仍可兑换' : '',
          bookable: itemBookableBase,
          actionText: itemBookableBase ? '去预约' : fallbackDisabled,
        }
      }
      if (!base) {
        return {
          id,
          valid: false,
          stopped: false,
          offSale: false,
          name: '未匹配服务',
          note: '该项目已下架或不存在，暂不可预约',
          bookable: false,
          actionText: '项目异常',
        }
      }
      if (base.stopped) {
        return {
          id,
          valid: true,
          stopped: true,
          offSale: Boolean(base.offSale),
          name: base.name,
          note: '该项目已停止履约，请联系客服处理',
          bookable: false,
          actionText: '停止履约',
        }
      }
      return {
        id,
        valid: true,
        stopped: false,
        offSale: Boolean(base.offSale),
        name: base.name,
        note: base.offSale ? '已停售 · 本卡仍可兑换' : '',
        bookable: itemBookableBase,
        actionText: itemBookableBase ? '去预约' : fallbackDisabled,
      }
    })

    return {
      key: g.key || '',
      renderKey: g.key || g.id || String(idx),
      name: g.group || g.name || '套餐服务',
      shared,
      scopeTag,
      scopeDesc,
      minutes,
      available,
      held,
      used,
      locked,
      voided,
      metrics,
      items,
      raw: g,
    }
  })

  return {
    ...summary,
    periodParts,
    statusNotice,
    activationHint,
    groups,
  }
}
