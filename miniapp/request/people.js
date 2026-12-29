import { nonEmptyText, nonNegativeInt, positiveInt, readAccountItem } from './account-page.js'
import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

const own = (value, key) => Object.prototype.hasOwnProperty.call(value, key)
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const fields = (value, keys) => record(value) && keys.every(key => own(value, key))
const optionalText = value => value === null || nonEmptyText(value)
const pending = new Set()

function inputFor(args, required, optional = []) {
  const input = args[0]
  if (args.length !== 1 || !fields(input, required) ||
      Object.keys(input).some(key => !required.includes(key) && !optional.includes(key))) {
    throw new Error('请核对查询条件和收藏内容')
  }
  const snapshot = { ...input }
  for (const key of required) {
    if (key === 'owner' || key === 'favorite') continue
    if (!positiveInt(snapshot[key])) throw new Error('请核对查询编号')
  }
  for (const key of optional) {
    if (!own(input, key)) snapshot[key] = null
    if (snapshot[key] !== null && !positiveInt(snapshot[key])) throw new Error('请核对查询条件')
  }
  return snapshot
}

function query({ area_id, skill_id, before_id }) {
  let result = '?area_id=' + area_id
  if (skill_id) result += '&skill_id=' + skill_id
  if (before_id) result += '&before_id=' + before_id
  return result
}

function projectRows(raw, project) {
  if (!Array.isArray(raw)) return null
  const ids = new Set()
  const rows = []
  for (let i = 0; i < raw.length; i++) {
    const row = raw[i]
    if (!own(raw, i) || !fields(row, ['id']) || !positiveInt(row.id) || ids.has(row.id)) return null
    const item = project(row)
    if (!item) return null
    ids.add(row.id)
    rows.push(item)
  }
  return rows
}

function page(data, before, project) {
  if (!fields(data, ['items', 'next_before_id']) || !Array.isArray(data.items) || data.items.length > 20) return null
  const items = projectRows(data.items, project)
  if (!items) return null
  let last = before
  for (const item of items) {
    if (last !== null && item.id >= last) return null
    last = item.id
  }
  if (data.next_before_id !== null && (items.length !== 20 || data.next_before_id !== last)) return null
  return { items, next_before_id: data.next_before_id }
}

function service(row) {
  const { id, name, price_cents, duration_minutes, location_type, advance_minutes, version } = row
  if (!fields(row, ['name', 'price_cents', 'duration_minutes', 'location_type', 'advance_minutes', 'version']) ||
      !nonEmptyText(name) || !nonNegativeInt(price_cents) || !positiveInt(duration_minutes) ||
      !['hospital', 'home'].includes(location_type) || !nonNegativeInt(advance_minutes) || !nonNegativeInt(version)) return null
  return { id, name, price_cents, duration_minutes, location_type, advance_minutes, version }
}

function skill(row) {
  if (!fields(row, ['name', 'kind', 'verified']) || !nonEmptyText(row.name) ||
      ![1, 2].includes(row.kind) || typeof row.verified !== 'boolean') return null
  return { id: row.id, name: row.name, kind: row.kind, verified: row.verified }
}

function person(row) {
  const keys = ['id', 'nickname', 'title', 'years', 'tags', 'skills', 'price_cents', 'rating', 'review_count', 'favorite']
  if (!fields(row, keys)) return null
  const { id, nickname, title, years, price_cents, rating, review_count, favorite } = row
  if (!positiveInt(id) || !nonEmptyText(nickname) || Array.from(nickname).length > 100 || !optionalText(title) ||
      (years !== null && !nonNegativeInt(years)) || !Array.isArray(row.tags) || !nonNegativeInt(price_cents) ||
      !nonNegativeInt(review_count) || typeof favorite !== 'boolean') return null
  if (review_count === 0 ? rating !== null : !Number.isFinite(rating) || rating < 1 || rating > 5) return null
  const tags = Array.from(row.tags)
  const skills = projectRows(row.skills, skill)
  if (!skills || !tags.every(nonEmptyText) || new Set(tags).size !== tags.length) return null
  return { id, nickname, title, years, tags, skills, price_cents, rating, review_count, favorite }
}

function review(row) {
  const { id, version, rating, name, content } = row
  if (!fields(row, ['version', 'name', 'rating', 'content']) || !positiveInt(version) ||
      !positiveInt(rating) || rating > 5 || !optionalText(content)) return null
  if (name !== '匿名用户' && !(nonEmptyText(name) && Array.from(name).length === 3 && name.endsWith('＊＊'))) return null
  const item = { id, version, rating, name, content }
  if (own(row, 'photo_count')) {
    if (!positiveInt(row.photo_count)) return null
    item.photo_count = row.photo_count
  }
  return item
}

export async function readPeople(input) {
  const snap = inputFor(arguments, ['area_id'], ['skill_id', 'before_id'])
  return readAccountItem('people' + query(snap), '服务人员列表', data => {
    if (!fields(data, ['area_id', 'skill_id']) || data.area_id !== snap.area_id || data.skill_id !== snap.skill_id) return null
    const result = page(data, snap.before_id, person)
    if (!result || (snap.skill_id && result.items.some(item => !item.skills.some(entry => entry.id === snap.skill_id)))) return null
    return { area_id: snap.area_id, skill_id: snap.skill_id, ...result }
  })
}

export async function readPerson(input) {
  const snap = inputFor(arguments, ['id', 'area_id'], ['before_id'])
  return readAccountItem('people/' + snap.id + query(snap), '人员主页', data => {
    if (!fields(data, ['area_id', 'area_name', 'max_days', 'intro', 'services', 'reviews']) ||
        data.id !== snap.id || data.area_id !== snap.area_id || !nonEmptyText(data.area_name) ||
        (data.max_days !== null && !positiveInt(data.max_days)) || !optionalText(data.intro)) return null
    const card = person(data)
    const services = projectRows(data.services, service)
    const reviews = page(data.reviews, snap.before_id, review)
    if (!card || !services?.length || !reviews || reviews.items.length > card.review_count ||
        services.reduce((minimum, item) => Math.min(minimum, item.price_cents), Infinity) !== card.price_cents) return null
    if (snap.before_id === null && (reviews.items.length !== Math.min(20, card.review_count) ||
        (reviews.next_before_id !== null) !== (card.review_count > 20))) return null
    return { ...card, area_id: snap.area_id, area_name: data.area_name, max_days: data.max_days, intro: data.intro, services, reviews }
  })
}

function favoriteList(collection, args) {
  const snap = inputFor(args, ['area_id'], ['before_id'])
  return readAccountItem(collection + '/favorites' + query(snap), '我的收藏', data => {
    if (!own(data, 'area_id') || data.area_id !== snap.area_id) return null
    const result = page(data, snap.before_id, entry => {
      if (!own(entry, 'item')) return null
      if (entry.item === null) return { id: entry.id, item: null }
      if (!fields(entry.item, ['id']) || entry.item.id !== entry.id) return null
      const item = collection === 'people' ? person(entry.item) : service(entry.item)
      if (!item || (collection === 'people' && item.favorite !== true)) return null
      return { id: entry.id, item }
    })
    return result && { area_id: snap.area_id, ...result }
  })
}

function receipt(row, target) {
  if (!fields(row, ['id', 'area_id', 'favorite']) || row.id !== target.id ||
      row.area_id !== target.area_id || typeof row.favorite !== 'boolean') return null
  return { id: row.id, area_id: row.area_id, favorite: row.favorite }
}

function favoriteStatus(collection, args) {
  const snap = inputFor(args, ['id', 'area_id'])
  return readAccountItem(collection + '/' + snap.id + '/favorite' + query(snap), '收藏状态', data => receipt(data, snap))
}

function checkBuyer(owner) {
  if (demoMode || !signedIn.value || !isSessionAppCurrent() || configurationStatus.value !== 'ready' ||
      !nonEmptyText(owner) || owner !== profile.value?.user_no) throw new Error('请重新核对账号和收藏')
}

// An explicit desired state is safe to verify after a network failure. Never
// replay a write automatically, even when the session has just been renewed.
async function setFavorite(collection, args) {
  const snap = inputFor(args, ['owner', 'id', 'area_id', 'favorite'])
  checkBuyer(snap.owner)
  if (typeof snap.favorite !== 'boolean') throw new Error('请确认收藏操作')
  const path = collection + '/' + snap.id + '/favorite'
  if (pending.has(path)) throw new Error('收藏正在处理，请稍候')
  pending.add(path)
  try {
    const data = { area_id: snap.area_id, favorite: snap.favorite }
    const result = await requestForUser(path, { method: 'POST', data, expectedStatus: 200 }, snap.owner)
    checkBuyer(snap.owner)
    const confirmed = receipt(result, snap)
    if (!confirmed || confirmed.favorite !== snap.favorite) throw new Error()
    return confirmed
  } catch (error) {
    if (error?.stage || error?.code === 'confirmation_required' || (error?.statusCode >= 400 && error.statusCode < 500)) throw error
    throw new Error('收藏结果未确认，请先重新读取收藏状态')
  } finally {
    pending.delete(path)
  }
}

export async function readFavoritePeople(input) { return favoriteList('people', arguments) }
export async function readFavoriteServices(input) { return favoriteList('services', arguments) }
export async function readPersonFavorite(input) { return favoriteStatus('people', arguments) }
export async function readServiceFavorite(input) { return favoriteStatus('services', arguments) }
export async function setPersonFavorite(input) { return setFavorite('people', arguments) }
export async function setServiceFavorite(input) { return setFavorite('services', arguments) }
