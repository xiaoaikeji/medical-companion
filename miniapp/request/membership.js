import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const SOURCES = new Set(['basic', 'auto', 'gift', 'paid', 'manual'])
const BASES = new Set(['count', 'amount'])
const MODES = new Set(['difference', 'full'])
const CODE_PATTERN = /^[a-zA-Z0-9_.-]{1,100}$/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const validCode = value => typeof value === 'string' && CODE_PATTERN.test(value)
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)

function checkContext() {
  if (demoMode) throw new Error('预览模式不支持读取会员信息')
  if (!isSessionAppCurrent()) throw new Error('应用已切换，请重新打开小程序')
  if (configurationStatus.value !== 'ready') throw new Error('应用状态已变化，请重新加载')
  if (!signedIn.value) throw new Error('请先登录')
}

function invalid() {
  throw new Error('会员信息未获确认，请重新加载')
}

function parseNextLevel(value, basis) {
  if (value === null) return null
  if (!isRecord(value) || !validCode(value.code) || !nonEmptyText(value.name)) invalid()
  const threshold = value[basis]
  if (!positiveInt(threshold)) invalid()
  return { code: value.code, name: value.name, [basis]: threshold }
}

function parseOffer(row) {
  if (!isRecord(row) || !validCode(row.target) ||
      !nonEmptyText(row.title) || !validCode(row.plan) || !MODES.has(row.mode) ||
      !positiveInt(row.price) || !nonNegativeInt(row.credit) || row.credit > row.price ||
      (row.mode === 'full' && row.credit !== 0) ||
      !nonNegativeInt(row.due) || row.due !== row.price - row.credit ||
      !nonEmptyText(row.revision)) invalid()
  return {
    target: row.target,
    title: row.title,
    plan: row.plan,
    mode: row.mode,
    price: row.price,
    credit: row.credit,
    due: row.due,
    revision: row.revision,
  }
}

function parseOffers(rows) {
  if (!Array.isArray(rows)) invalid()
  const targets = new Set()
  return Array.from(rows, row => {
    const offer = parseOffer(row)
    if (targets.has(offer.target)) invalid()
    targets.add(offer.target)
    return offer
  })
}

function parseMembership(data) {
  if (!isRecord(data) || !isRecord(data.level) || !validCode(data.level.code) || !nonEmptyText(data.level.name) ||
      !SOURCES.has(data.source) || !isRecord(data.progress) ||
      !nonNegativeInt(data.progress.amount) || !nonNegativeInt(data.progress.count) ||
      !BASES.has(data.basis)) invalid()

  const nextLevel = parseNextLevel(data.next_level, data.basis)
  if (nextLevel === null) {
    if (data.remaining !== null) invalid()
  } else if (!nonNegativeInt(data.remaining)) {
    invalid()
  }

  return {
    level: { code: data.level.code, name: data.level.name },
    source: data.source,
    progress: { amount: data.progress.amount, count: data.progress.count },
    basis: data.basis,
    next_level: nextLevel,
    remaining: data.remaining,
    offers: parseOffers(data.offers),
  }
}

function parseQuote(data, target) {
  if (!isRecord(data) || !nonEmptyText(data.confirmation)) invalid()
  const offer = parseOffer(data.offer)
  if (offer.target !== target) invalid()
  return { offer, confirmation: data.confirmation }
}

async function readForMember(path, options, parse) {
  checkContext()
  const owner = profile.value?.user_no
  const data = await requestForUser(path, options)
  checkContext()
  if (owner && owner !== profile.value?.user_no) throw new Error('账号已切换，请重新读取会员信息')
  return parse(data)
}

// 仅以当前登录会话只读本人会员信息，不接收账号或筛选参数，不做游客或预览回退，也不在本地保存。
export function readMembership() {
  return readForMember('membership', { expectedStatus: 200 }, parseMembership)
}

// 报价仅供本人核对。限时凭据原样返回，零差额也须另行确认。
export async function readMembershipQuote(target) {
  if (!validCode(target)) throw new Error('请选择有效的目标等级')
  return readForMember('membership/quote', { expectedStatus: 200, data: { target } }, data => parseQuote(data, target))
}
