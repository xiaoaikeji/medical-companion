import { computed, ref } from 'vue'
import { name as defaultAppName } from '@/manifest.json'
import { loadAppConfiguration } from '@/request/http.js'
import { applyPresentation, clearPresentationForPause } from '@/store/appearance.js'

const appConfiguration = ref(null)
export const configurationStatus = ref('loading')
const disabledListeners = new Set()
let pending
let revision = 0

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
  if (pending && !fresh) return pending
  if (configurationStatus.value !== 'disabled') configurationStatus.value = 'loading'

  const started = ++revision
  const request = loadAppConfiguration().then(({ status, config }) => {
    if (started !== revision) return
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

// 开发样例默认不要求验证。已接入时以当前应用返回的开关和模板为准。
export const bookingPolicy = computed(() => appConfiguration.value?.booking || {})
export const reminderTemplate = computed(() => appConfiguration.value?.booking?.reminder_template_id || '')

export const appName = computed(() => {
  const nickname = configurationStatus.value === 'error' ? '' : appConfiguration.value?.nickname
  return (typeof nickname === 'string' && nickname.trim()) || defaultAppName
})

const emptyPageLinks = { home_banner: [], profile_menu: [] }
export const pageLinks = computed(() => {
  return appConfiguration.value?.links ?? emptyPageLinks
})

export const contact = computed(() => appConfiguration.value?.contact ?? {})
export const organizationProfile = computed(() => appConfiguration.value?.organization ?? {})
