import { computed, shallowRef } from 'vue'
import { API_ORIGIN, wechatAppId } from '@/request/http.js'
import { normalizePresentation, needsCustomTabBar } from '@/config/appearance.js'

let preview = false
// #ifdef PEIZHEN_PREVIEW
preview = typeof __PEIZHEN_PREVIEW__ !== 'undefined' && __PEIZHEN_PREVIEW__
// #endif

function cacheKey() {
  const appId = wechatAppId()
  return API_ORIGIN && appId ? (preview ? 'peizhen.preview.presentation:' : 'peizhen.presentation:') + API_ORIGIN + ':' + appId : ''
}

function initialPresentation() {
  try {
    const key = cacheKey()
    if (key) return normalizePresentation(uni.getStorageSync(key), preview)
  } catch { /* A fresh install or unavailable storage uses the default until the request completes. */ }
  return normalizePresentation(null, preview)
}

const presentation = shallowRef(initialPresentation())
export const thirdAppearance = computed(() => presentation.value.appearance === 'C')
export const firstAppearance = computed(() => presentation.value.appearance === 'A')
export const secondAppearance = computed(() => presentation.value.appearance === 'B')
// #ifdef PEIZHEN_PREVIEW
export const careAppearance = computed(() => firstAppearance.value || (preview && (secondAppearance.value || thirdAppearance.value)))
// #endif
export const customAppearance = computed(() => !firstAppearance.value)
export const appearanceClass = computed(() => thirdAppearance.value ? 'appearance-themed appearance-c' : customAppearance.value ? 'appearance-themed' : '')
export const pausedAppearanceClass = shallowRef('')
export const appearanceTabBar = computed(() => presentation.value.tab_bar)
// #ifndef PEIZHEN_PREVIEW
export const staffTabBar = computed(() => presentation.value.staff_tab_bar)
// #endif
export const homeTabHidden = computed(() => !appearanceTabBar.value.some(tab => tab.icon === 'home'))
export const customTabBar = computed(() => needsCustomTabBar(presentation.value))

// 跨应用的迟到响应不能改写任一应用的持久缓存。
export function forgetPresentation() {
  presentation.value = normalizePresentation(null, preview)
}

export function clearPresentationForPause() {
  pausedAppearanceClass.value = appearanceClass.value
  applyPresentation(null)
}

export function applyPresentation(config) {
  const next = normalizePresentation(config, preview)
  const changed = JSON.stringify(next) !== JSON.stringify(presentation.value)
  if (changed) presentation.value = next
  try {
    const key = cacheKey()
    if (!key) return
    if (!config) uni.removeStorageSync(key)
    else if (changed) uni.setStorageSync(key, next)
  } catch { /* The in-memory presentation still applies when WeChat storage is unavailable. */ }
}
