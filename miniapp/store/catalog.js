import { computed, ref, shallowRef } from 'vue'
import { loadCatalog } from '@/request/catalog.js'
import { scenarios, regionOptions } from '@/mock/catalog.js'
import { latestRequest, resolveRegion } from '@/utils/catalog.js'
import { configurationStatus, onAppDisabled } from '@/store/app-configuration.js'
import { profile, signIn } from '@/store/session.js'

// 预览数据只由构建环境与应用状态控制，切换外观不影响进行中的请求。
export const preview = computed(() => __PEIZHEN_PREVIEW__ &&
  ['demo', 'ready', 'loading'].includes(configurationStatus.value))
const key = 'peizhen-demo-region:' + uni.getAccountInfoSync?.()?.miniProgram?.appId
const scene = ref('标准')
export const regions = computed(() => regionOptions(scene.value))
export const region = ref('')
export const catalog = shallowRef(null)
export const homeData = computed(() => catalog.value?.home ?? {})
export const error = ref(false)
export const serviceCategory = ref('accompany')
// 首页快捷入口在现有服务页内展示指定分组，详情返回后保留范围。
export const serviceFocus = ref(null)
export const sheet = ref(false)
const loadLatest = latestRequest()
let initialized = false
let loading = false
let attemptedLogin = false
let opening = false

function cancelCatalogLoad() {
  loadLatest.invalidate()
  loading = false
}

onAppDisabled(() => {
  cancelCatalogLoad()
  initialized = false
  serviceFocus.value = null
  error.value = false
  catalog.value = null
  sheet.value = false
})

export function startPreview() {
  const status = configurationStatus.value
  if (status === 'error' && loading) cancelCatalogLoad()
  if (!preview.value || !['ready', 'demo'].includes(status)) return
  if (initialized) {
    // 多个页面同时观察配置恢复，只补载中断的目录，保留选区、场景和可重试的错误。
    if (!catalog.value && !loading && !error.value) refreshCatalog()
    return
  }
  initialized = true
  if (!attemptedLogin && !profile.value) signIn().catch(() => {})
  attemptedLogin = true
  resetRegion()
}

function resetRegion() {
  let saved
  try { saved = uni.getStorageSync(key) } catch { /* no storage */ }
  const fallback = scene.value === '无默认' ? '' : scene.value === '长地名' ? regions.value[0] : '北京'
  region.value = resolveRegion(regions.value, scene.value === '标准' ? saved : '', fallback)
  if (scene.value === '标准' && saved && saved !== region.value) {
    uni.showToast({ title: '上次地区已暂停预约', icon: 'none' })
  }
  sheet.value = !region.value && regions.value.length > 1
  refreshCatalog()
}

export function refreshCatalog() {
  if (!preview.value) return
  loading = true
  error.value = false
  const mode = scene.value
  if (mode === '加载失败') scene.value = '标准'
  return loadLatest(() => loadCatalog(region.value, mode), data => {
    loading = false
    if (preview.value) catalog.value = data
  }, () => {
    loading = false
    if (preview.value) error.value = true
  })
}

export function selectRegion(next) {
  if (!regions.value.includes(next)) return
  sheet.value = false
  if (scene.value === '标准') {
    try { uni.setStorageSync(key, next) } catch { /* selection still applies in memory */ }
  }
  if (region.value === next) return
  region.value = next
  catalog.value = null
  refreshCatalog()
}

export function chooseScenario(index) {
  scene.value = scenarios[index]
  catalog.value = null
  resetRegion()
}

export function pending(name) {
  uni.showToast({ title: name + '暂未接入', icon: 'none' })
}

export function openService(id, person = '') {
  if (opening || !preview.value) return
  if (getCurrentPages().slice(-1)[0]?.route === 'pages/service/detail') return
  opening = true
  uni.navigateTo({
    url: '/pages/service/detail?id=' + encodeURIComponent(id) + (person ? '&person=' + encodeURIComponent(person) : ''),
    fail: () => uni.showToast({ title: '打开失败，请重试', icon: 'none' }),
    complete: () => { opening = false },
  })
}
