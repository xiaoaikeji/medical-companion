import { requestForUser } from '../store/session.js'

const pending = new Set()
const integer = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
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

// This explicit POST is audited once per read. No public URL, persistent
// file, response cache, automatic retry or attachment identifier is used.
export async function readAppointmentReviewPhoto(target, selector) {
  if (arguments.length !== 2 || !exact(target, ['owner', 'number', 'version']) ||
      !exact(selector, ['review_version', 'position'])) throw new Error('请重新核对评价和图片位置')
  const { owner, number, version } = target
  const { review_version, position } = selector
  if (typeof owner !== 'string' || !owner.trim() || typeof number !== 'string' || !/^\d{12}$/.test(number) ||
      !integer(version) || !integer(review_version) || !review_version || !integer(position) || !position) {
    throw new Error('请重新核对评价和图片位置')
  }
  const key = [number, version, review_version, position].join('/')
  if (pending.has(key)) throw new Error('图片正在读取，请稍候')
  pending.add(key)
  try {
    const row = await requestForUser('appointments/' + number + '/review/photos/read', {
      method: 'POST', expectedStatus: 200, data: { version, review_version, position },
    }, owner)
    if (!exact(row, ['number', 'version', 'review_version', 'position', 'content_type', 'base64']) ||
        row.number !== number || row.version !== version || row.review_version !== review_version ||
        row.position !== position || !image(row.content_type, row.base64)) throw new Error('请刷新原单核对评价图片')
    return Object.freeze({ ...row })
  } finally {
    pending.delete(key)
  }
}
