import { demoMode, isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'
import { nonEmptyText, positiveInt } from './account-page.js'

const pending = new Set()
const fields = ['id', 'area_id', 'review_id', 'version', 'photo_count', 'position']
const exact = (row, names) => row !== null && typeof row === 'object' && !Array.isArray(row) &&
  Object.keys(row).length === names.length && names.every(name => Object.prototype.hasOwnProperty.call(row, name))

function image(type, value) {
  if (typeof value !== 'string' || value.length < 16 || value.length > 13981016 ||
      value.length % 4 || !/^[A-Za-z0-9+/]+={0,2}$/.test(value)) return false
  const padding = value.endsWith('==') ? 2 : value.endsWith('=') ? 1 : 0
  if (value.length / 4 * 3 - padding > 10 * 1024 * 1024) return false
  if (type === 'image/jpeg') return value.startsWith('/9j/')
  if (type === 'image/png') return value.startsWith('iVBORw0KGg')
  if (type !== 'image/webp') return false
  // Decode only the RIFF/WEBP signature. Never write a temporary file.
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  let bytes = ''
  for (let i = 0; i < 16; i += 4) {
    const [a, b, c, d] = Array.from(value.slice(i, i + 4), item => alphabet.indexOf(item))
    bytes += String.fromCharCode((a << 2) | (b >> 4), ((b & 15) << 4) | (c >> 2), ((c & 3) << 6) | d)
  }
  return bytes.slice(0, 4) === 'RIFF' && bytes.slice(8) === 'WEBP'
}

function checkOwner(owner) {
  if (demoMode || !signedIn.value || !nonEmptyText(owner) || profile.value?.user_no !== owner ||
      !isSessionAppCurrent() || configurationStatus.value !== 'ready') throw new Error('请重新核对账号与当前应用')
}

// Always recheck the selected public edition. No reusable URLs or image cache.
export async function readPublicReviewPhoto(target) {
  if (arguments.length !== 1 || !exact(target, ['owner', ...fields])) throw new Error('请重新核对评价和图片位置')
  const { owner, ...selected } = target
  checkOwner(owner)
  const { id, area_id, review_id, version, photo_count, position } = selected
  if (!fields.every(field => positiveInt(selected[field])) || position > photo_count) throw new Error('请重新核对评价和图片位置')
  const key = [id, area_id, review_id, version, position].join('/')
  if (pending.has(key)) throw new Error('图片正在读取，请稍候')
  pending.add(key)
  try {
    const row = await requestForUser('people/' + id + '/reviews/' + review_id + '/photos/read', {
      method: 'POST', expectedStatus: 200, data: { area_id, version, position },
    }, owner)
    checkOwner(owner)
    if (!exact(row, [...fields, 'content_type', 'base64']) || !fields.every(field => row[field] === selected[field]) ||
        !image(row.content_type, row.base64)) throw new Error('图片暂时无法核实，请刷新人员主页')
    return Object.freeze({ ...selected, content_type: row.content_type, base64: row.base64 })
  } finally {
    pending.delete(key)
  }
}
