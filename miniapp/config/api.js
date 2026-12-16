// 开发联调读取 .env.development.local。发行始终读取 .env.production.local。
const API_TARGET = 'development'

export function apiTarget(release) {
  if (release) return 'production'
  if (!['development', 'production'].includes(API_TARGET)) throw new Error('API_TARGET 只能选 development 或 production')
  return API_TARGET
}

// vite.config.js 从所选环境的 .env 文件读取地址，在编译时写入成品。
export const API_ORIGIN = process.env.VITE_PEIZHEN_API_ORIGIN || ''

export function buildApiUrl(appId, path) {
  return API_ORIGIN + '/api/apps/wechat/' + encodeURIComponent(appId) + '/' + path
}
