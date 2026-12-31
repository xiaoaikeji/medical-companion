import { buildApiUrl } from '../config/api.js'
import { requestApp, wechatAppId } from './http.js'
import { requestForUser, signedIn, sessionEndReason } from '../store/session.js'
import { serviceAreas, savingArea, confirmBrowsing } from '../store/areas.js'
import { configurationStatus } from '../store/app-configuration.js'
import { pauseApp } from '../utils/app-access.js'

const appId = wechatAppId()
const positive = n => Number.isSafeInteger(n) && n > 0
const optionalText = value => value === null || typeof value === 'string'
const invalid = () => { throw new Error('服务信息未获确认，请重新加载') }

function changed() {
  const error = new Error('服务地区或登录状态已变化，请重新加载')
  error.code = 'service_context_changed'
  throw error
}

// Use the same area snapshot as the home page. A switch away and back also invalidates old replies.
async function load(path, areaId, query = {}) {
  const snapshot = serviceAreas.value
  const personal = signedIn.value
  if (!positive(areaId) || snapshot?.id !== areaId) throw new Error('请先确认服务地区')
  const current = () => appId && appId === wechatAppId() && configurationStatus.value === 'ready' &&
    !savingArea.value && !confirmBrowsing.value && sessionEndReason.value !== 'account_changed' &&
    snapshot === serviceAreas.value && signedIn.value === personal
  if (!current()) changed()

  const options = { expectedStatus: 200, data: { area_id: areaId, ...query } }
  let data
  try {
    data = personal ? await requestForUser(path, options) : await requestApp(appId, path, options)
  } catch (error) {
    // For signed-in requests the session client handles app/account disablement and GET renewal.
    if (appId !== wechatAppId()) changed()
    if (personal && (error.stage === 'session' || error.appDisabled || error.code === 'account_disabled')) throw error
    if (!current()) changed()
    if (!personal && error.appDisabled) pauseApp()
    throw error
  }
  if (!current()) changed()
  if (data?.area_id !== areaId || !(data.max_days === null || positive(data.max_days))) invalid()
  return data
}

// Only the optional, current service cover may be fetched directly by an image component.
function coverUrl(row, areaId) {
  const url = row.cover_url
  if (typeof url !== 'string') return null
  const prefix = buildApiUrl(appId, 'services/' + row.id + '/cover/')
  const suffix = '?area_id=' + areaId
  return url.startsWith(prefix) && url.endsWith(suffix) && /^[a-f0-9]{64}$/.test(url.slice(prefix.length, -suffix.length))
    ? url : null
}

function summary(row, areaId) {
  if (!positive(row?.id) || !positive(row.category_id) || typeof row.name !== 'string' || !row.name.trim() ||
      !positive(row.price_cents) || !(row.original_price_cents === null || positive(row.original_price_cents)) ||
      !positive(row.duration_minutes) || !Number.isSafeInteger(row.advance_minutes) || row.advance_minutes < 0 ||
      !['hospital', 'home'].includes(row.location_type) || typeof row.recommend !== 'boolean' ||
      typeof row.on_homepage !== 'boolean' || !optionalText(row.intro) || !optionalText(row.tags)) invalid()
  const item = {
    id: row.id, name: row.name, categoryId: row.category_id,
    priceCents: row.price_cents, originalPriceCents: row.original_price_cents,
    durationMinutes: row.duration_minutes, advanceMinutes: row.advance_minutes,
    locationType: row.location_type, recommend: row.recommend, onHomepage: row.on_homepage,
    intro: row.intro, tags: row.tags, coverUrl: coverUrl(row, areaId),
  }
  // Older servers omit the version. Never infer it from the price or default it to zero.
  if (Object.prototype.hasOwnProperty.call(row, 'version')) {
    const version = row.version
    if (!Number.isSafeInteger(version) || version < 0 || Object.is(version, -0)) invalid()
    item.version = version
  }
  return item
}

// 可选推广内容不影响原目录。旧响应、缺项和无效绑定均回到普通轮播。
const validBannerText = (value, max) => typeof value === 'string' && value && value.trim() === value &&
  [...value].length <= max && !/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(value)

function serviceBanner(row, second = false) {
  const limit = second ? 9 : 11
  if (!positive(row?.service_id) || !validBannerText(row.line_one, limit) || !validBannerText(row.line_two, limit)) return null
  const banner = { serviceId: row.service_id, lines: [row.line_one, row.line_two] }
  if (second) return banner
  return validBannerText(row.button, 12) ? { ...banner, button: row.button } : null
}

export async function readServices({ areaId, categoryId = null, page = 1 }) {
  if (categoryId !== null && !positive(categoryId)) throw new Error('请重新选择服务分类')
  if (!positive(page) || page > 1000000) throw new Error('请重新查询服务')
  const query = { page }
  if (categoryId !== null) query.category_id = categoryId
  const data = await load('services', areaId, query)
  if (data.page !== page || data.category_id !== categoryId || !Array.isArray(data.categories) ||
      !Array.isArray(data.items) || typeof data.has_more !== 'boolean' ||
      data.items.length > 20 || (data.has_more && data.items.length !== 20)) invalid()

  const roots = new Set()
  const categories = data.categories.map(row => {
    if (!positive(row?.id) || roots.has(row.id) || typeof row.name !== 'string' || !row.name.trim() ||
        typeof row.on_homepage !== 'boolean') invalid()
    roots.add(row.id)
    return { id: row.id, name: row.name, onHomepage: row.on_homepage }
  })
  if (categoryId !== null && !roots.has(categoryId)) invalid()
  const ids = new Set()
  const items = data.items.map(row => {
    const item = summary(row, areaId)
    if (ids.has(item.id) || !roots.has(item.categoryId) || (categoryId !== null && item.categoryId !== categoryId)) invalid()
    ids.add(item.id)
    return item
  })
  const initial = page === 1 && categoryId === null
  const banner = initial ? serviceBanner(data.service_banner) : null
  const secondBanner = initial ? serviceBanner(data.second_banner, true) : null
  const shortcuts = [], secondShortcuts = []
  if (initial) {
    const entries = data.second_shortcuts
    if (positive(entries?.half_day_service_id)) secondShortcuts.push({ icon: 'clock', target: entries.half_day_service_id })
    for (const icon of ['agency', 'care']) {
      if (roots.has(entries?.[icon])) secondShortcuts.push({ icon, target: entries[icon] })
    }
    for (const icon of ['care', 'agency', 'family']) {
      const category = data.service_shortcuts?.[icon]
      if (roots.has(category)) shortcuts.push({ icon, category })
    }
  }
  // 兼容旧版目录。新字段即使是空对象也代表运营已经关闭入口。
  let home = null
  if (initial && Object.prototype.hasOwnProperty.call(data, 'home_shortcuts')) {
    const entries = data.home_shortcuts
    const links = []
    if (positive(entries?.half_day_service_id)) links.push({ icon: 'clock', target: entries.half_day_service_id })
    for (const icon of ['care', 'agency', 'family']) {
      if (roots.has(entries?.[icon])) links.push({ icon, target: entries[icon] })
    }
    home = { banner: serviceBanner(data.home_promo), shortcuts: links }
  }
  return { areaId, categoryId, page, maxDays: data.max_days, hasMore: data.has_more, categories, items,
    banner, shortcuts, secondBanner, secondShortcuts, home }
}

export async function readService({ areaId, id }) {
  if (!positive(id)) throw new Error('请重新选择服务项目')
  const data = await load('services/' + id, areaId)
  const row = data.item
  const item = summary(row, areaId)
  const extra = row.overtime
  if (item.id !== id || typeof row.requires_presence !== 'boolean' ||
      ![row.steps, row.notice, row.included, row.excluded].every(optionalText) ||
      typeof row.fee_notice !== 'string' || !row.fee_notice.trim() ||
      !(extra === null || (positive(extra?.unit_minutes) && positive(extra?.unit_cents)))) invalid()
  return {
    areaId, maxDays: data.max_days,
    item: {
      ...item, requiresPresence: row.requires_presence, steps: row.steps, notice: row.notice,
      included: row.included, excluded: row.excluded, feeNotice: row.fee_notice,
      overtime: extra && { unitMinutes: extra.unit_minutes, unitCents: extra.unit_cents },
    },
  }
}
