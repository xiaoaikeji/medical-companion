// A submission is one request. Keep the parts in memory and never stage
// an individual picture under a public URL or an account-independent key.
const MAX_BYTES = 10 * 1024 * 1024
const routes = /^(?:appointments\/\d{12}\/(?:complaints|review\/photos)|staff\/application|staff\/(?:completed_orders\/\d{12}\/review|reviews\/\d{12}\/appeal)\/photos)$/

function rejectPhoto(message = '请重新选择图片') {
  const error = new Error(message)
  error.stage = 'photo'
  throw error
}

function selectedPath(path) {
  return typeof path === 'string' && path === path.trim() && /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/(?!\/))/.test(path) &&
    !/[\u0000-\u001f\u007f\\?#]|%(?:2e|2f|5c)/i.test(path) && !path.split('/').includes('..')
}

function read(manager, method, options) {
  return new Promise((resolve, reject) => {
    manager[method]({ ...options, success: resolve, fail: reject })
  }).catch(() => rejectPhoto('无法读取图片，请重新选择'))
}

function format(bytes) {
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return ['jpg', 'jpeg']
  if ([137, 80, 78, 71, 13, 10, 26, 10].every((b, i) => bytes[i] === b)) return ['png', 'png']
  if (String.fromCharCode(...bytes.subarray(0, 4)) === 'RIFF' &&
      String.fromCharCode(...bytes.subarray(8, 12)) === 'WEBP') return ['webp', 'webp']
  rejectPhoto('请选择 JPG、PNG 或 WebP 图片')
}

// Header values come only from local constants. Escape non-ASCII code
// units in JSON so the byte count is exact even without TextEncoder.
function ascii(value) {
  const result = new Uint8Array(value.length)
  for (let i = 0; i < value.length; i++) result[i] = value.charCodeAt(i)
  return result
}

function contains(bytes, word) {
  for (let i = bytes.indexOf(word[0]); i !== -1; i = bytes.indexOf(word[0], i + 1)) {
    if (word.every((b, j) => bytes[i + j] === b)) return true
  }
  return false
}

export async function photoParts(path, upload, data, current) {
  const files = upload.filePaths
  if (!routes.test(path) || upload.name !== 'photos[]' || Object.keys(upload).length !== 2 ||
      !Array.isArray(files) || !files.length || !Array.from(files).every(selectedPath) ||
      !data || Object.keys(data).length !== 1 || typeof data.payload !== 'string' || !data.payload ||
      typeof current !== 'function') rejectPhoto()
  current()
  if (files.length === 1) return { filePath: files[0], name: upload.name }

  const fs = uni.getFileSystemManager?.()
  if (!fs?.stat || !fs?.readFile) rejectPhoto('当前环境不支持同时上传多张图片')
  const boundary = '----miniapp-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2)
  const payload = data.payload.replace(/[^\x20-\x7e]/g, c => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'))
  if (payload.includes(boundary)) rejectPhoto()
  const prefix = ascii('--' + boundary + '\r\nContent-Disposition: form-data; name="payload"\r\n\r\n' + payload)
  const suffix = ascii('\r\n--' + boundary + '--\r\n')
  const header = (i, ext, type) => ascii('\r\n--' + boundary + '\r\nContent-Disposition: form-data; name="photos[]"; filename="photo-' +
    i + '.' + ext + '"\r\nContent-Type: image/' + type + '\r\n\r\n')
  // Account for the largest header first, then stream each file into the
  // single outgoing buffer. A short read fails the entire submission.
  const sizes = []
  let total = 0, capacity = prefix.length + suffix.length
  for (const path of files) {
    current()
    const size = (await read(fs, 'stat', { path }))?.stats?.size
    if (!Number.isSafeInteger(size) || size <= 0) rejectPhoto()
    total += size
    if (total > MAX_BYTES) rejectPhoto('图片合计超过 10 MB，请压缩后提交')
    capacity += header(sizes.length, 'webp', 'webp').length + size
    sizes.push(size)
  }
  const bytes = new Uint8Array(capacity)
  const marker = ascii('--' + boundary)
  let offset = 0
  function append(part) {
    bytes.set(part, offset)
    offset += part.length
  }
  append(prefix)
  for (let i = 0; i < files.length; i++) {
    current()
    const result = await read(fs, 'readFile', { filePath: files[i], position: 0, length: sizes[i] })
    if (!result?.data || result.data.byteLength !== sizes[i]) rejectPhoto()
    const photo = new Uint8Array(result.data)
    if (contains(photo, marker)) rejectPhoto()
    const [ext, type] = format(photo)
    append(header(i, ext, type))
    append(photo)
  }
  append(suffix)
  return { contentType: 'multipart/form-data; boundary=' + boundary, body: bytes.buffer.slice(0, offset) }
}
