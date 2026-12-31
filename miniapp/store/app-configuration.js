import { computed, ref } from 'vue'
import { name as defaultAppName } from '@/manifest.json'
import { loadAppConfiguration, wechatAppId } from '@/request/http.js'
import { applyPresentation, clearPresentationForPause, forgetPresentation } from '@/store/appearance.js'

const appConfiguration = ref(null)
export const configurationStatus = ref('loading')
const disabledListeners = new Set()
let pending
let revision = 0

// 和会话、服务目录一样，本次运行只服务启动时的应用。换应用须重新初始化。
const appId = wechatAppId()
function appChanged() {
  if (wechatAppId() === appId) return false
  revision++
  pending = null
  appConfiguration.value = null
  if (configurationStatus.value !== 'disabled') configurationStatus.value = 'error'
  forgetPresentation()
  return true
}

export function onAppDisabled(listener) {
  disabledListeners.add(listener)
  return () => disabledListeners.delete(listener)
}

function notifyAppDisabled() {
  for (const listener of disabledListeners) listener()
}

export function markAppDisabled() {
  revision++
  if (configurationStatus.value !== 'disabled') clearPresentationForPause()
  appConfiguration.value = null
  configurationStatus.value = 'disabled'
  notifyAppDisabled()
}

export function refreshAppConfiguration({ fresh = false } = {}) {
  if (appChanged()) return Promise.resolve()
  if (pending && !fresh) return pending
  if (configurationStatus.value !== 'disabled') configurationStatus.value = 'loading'

  const started = ++revision
  const request = loadAppConfiguration().then(({ status, config }) => {
    if (started !== revision || appChanged()) return
    if (status === 'ready') {
      applyPresentation(config)
      appConfiguration.value = config
    }
    // #ifndef PEIZHEN_PREVIEW
    if (status === 'demo') applyPresentation(null)
    // #endif
    if (status === 'disabled') {
      if (configurationStatus.value !== 'disabled') clearPresentationForPause()
      appConfiguration.value = null
      configurationStatus.value = 'disabled'
      notifyAppDisabled()
      return
    }
    // 停用已由服务端确认，后续读取失败时仍等待明确恢复。
    if (status !== 'error' || configurationStatus.value !== 'disabled') configurationStatus.value = status
  }).finally(() => { if (pending === request) pending = null })
  pending = request
  return request
}

// 开发样例默认不要求验证。已接入时以当前应用返回的开关为准。
export const bookingPolicy = computed(() => appConfiguration.value?.booking || {})

export const appName = computed(() => {
  const nickname = configurationStatus.value === 'error' ? '' : appConfiguration.value?.nickname
  return (typeof nickname === 'string' && nickname.trim()) || defaultAppName
})

const emptyPageLinks = { home_banner: [], profile_menu: [], staff_menu: [] }
export const pageLinks = computed(() => {
  return appConfiguration.value?.links ?? emptyPageLinks
})

export const contact = computed(() => appConfiguration.value?.contact ?? {})
export const organizationProfile = computed(() => appConfiguration.value?.organization ?? {})
