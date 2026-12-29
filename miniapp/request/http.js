import { photoParts } from './photo-parts.js'
import { API_ORIGIN, buildApiUrl } from '../config/api.js'

export { API_ORIGIN }

export function wechatAppId() {
  const { appId } = uni.getAccountInfoSync?.()?.miniProgram ?? {}
  return appId && appId !== 'touristappid' ? appId : ''
}

export function disabledResponse(appId, { statusCode, data }) {
  return statusCode === 403 && data?.provider === 'wechat' && data.appid === appId && data.status === 'disabled'
}

export function configurationResult(appId, { statusCode, data }) {
  if (data?.provider === 'wechat' && data.appid === appId) {
    if (disabledResponse(appId, { statusCode, data })) return { status: 'disabled' }
    const { home_banner, profile_menu } = data.links ?? {}
    if (statusCode === 200 && ['active', 'auditing'].includes(data.status)
        && Array.isArray(home_banner) && Array.isArray(profile_menu)) {
      return { status: 'ready', config: data }
    }
  }
  return { status: 'error' }
}

export function responseData(appId, response, expectedStatus) {
  if (response.statusCode >= 200 && response.statusCode < 300) {
    if (expectedStatus && response.statusCode !== expectedStatus) throw new Error('服务端尚未确认本次操作')
    return response.data
  }
  const error = new Error(response.data?.message || '服务暂不可用，请重试')
  error.statusCode = response.statusCode
  error.code = response.data?.code
  error.appDisabled = disabledResponse(appId, response)
  throw error
}

export async function requestApp(appId, path, { method = 'GET', data, upload, token, roleVersion, expectedStatus, onConflict, beforeUpload } = {}) {
  if (!appId || !API_ORIGIN) throw new Error('请先配置当前小程序的后台地址')
  let multipart
  if (upload && Object.prototype.hasOwnProperty.call(upload, 'filePaths')) {
    if (!token || method !== 'POST' || typeof beforeUpload !== 'function') throw new Error('请重新确认上传')
    const current = () => {
      beforeUpload()
      if (appId !== wechatAppId()) throw new Error('应用已切换，请重新进入')
    }
    const parts = await photoParts(path, upload, data, current)
    current()
    if (parts.body) multipart = parts
    else upload = parts
  }
  let response
  try {
    const options = { url: buildApiUrl(appId, path), timeout: 15000, header: token ? { Authorization: 'Bearer ' + token } : {} }
    if (roleVersion !== undefined) {
      if (!token || typeof roleVersion !== 'string' || !/^[a-f0-9]{64}$/.test(roleVersion)) throw new Error('身份已变化')
      options.header['X-Role-Version'] = roleVersion
    }
    if (multipart) {
      options.header['content-type'] = multipart.contentType
      response = await uni.request({ ...options, method, data: multipart.body })
    } else if (upload) {
      // WeChat uploads multipart files via POST. Rails reads the intended resource method from the form.
      const formData = method === 'POST' ? { ...data } : { ...data, _method: method }
      response = await uni.uploadFile({ ...options, filePath: upload.filePath, name: upload.name, formData })
      if (typeof response.data === 'string') {
        try { response.data = JSON.parse(response.data) } catch { /* Preserve non-JSON errors for responseData. */ }
      }
    } else {
      // #ifdef MP-WEIXIN
      // 微信传输不直接支持 PATCH。Rails 按请求头还原方法，业务 JSON 不增加 _method。
      if (method === 'PATCH') {
        options.header['X-HTTP-Method-Override'] = 'PATCH'
        method = 'POST'
      }
      // #endif
      // A JSON write must never depend on a transport's default form encoding.
      if (data !== undefined && method !== 'GET') options.header['content-type'] = 'application/json'
      response = await uni.request({ ...options, method, data })
    }
  } catch {
    throw new Error('网络连接失败，请重试')
  }
  // Only the calling operation can project a conflict. Never attach the raw body to an error.
  if (response.statusCode === 409 && onConflict) onConflict(response.data)
  return responseData(appId, response, expectedStatus)
}

export async function loadAppConfiguration() {
  try {
    const appId = wechatAppId()
    // #ifdef PEIZHEN_PREVIEW
    if (!API_ORIGIN && process.env.NODE_ENV !== 'production') return { status: 'demo' }
    // #endif
    if (!appId || !API_ORIGIN) return { status: 'error' }
    const response = await uni.request({
      url: buildApiUrl(appId, 'configuration'),
      timeout: 10000,
    })
    return configurationResult(appId, response)
  } catch {
    return { status: 'error' }
  }
}
