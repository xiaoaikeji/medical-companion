import { ref, shallowRef, watch } from 'vue'
import { readServiceAreas, saveServiceArea } from '../request/areas.js'
import { signedIn, sessionEndReason, unverifiedRenewals } from './session.js'
import { configurationStatus, onAppDisabled } from './app-configuration.js'
import { pauseApp } from '../utils/app-access.js'

export const serviceAreas = shallowRef(null)
export const areaError = ref('')
export const savingArea = ref(false)
export const confirmBrowsing = ref(false)
let guestId = null
let revision = 0

// 仅当前应用运行期间的游客手选。登录、换号和停用均丢弃，绝不转写进账号。
function reset() {
  revision++
  guestId = null
  serviceAreas.value = null
  savingArea.value = false
  areaError.value = ''
  confirmBrowsing.value = false
}
onAppDisabled(reset)
watch(unverifiedRenewals, () => {
  reset()
  areaError.value = '登录状态已更新，请重新加载后选择地区'
}, { flush: 'sync' })
watch(signedIn, active => {
  reset()
  if (!active && ['session_expired', 'account_disabled'].includes(sessionEndReason.value)) {
    confirmBrowsing.value = true
    areaError.value = sessionEndReason.value === 'account_disabled'
      ? '账号已停用，仅可浏览公开地区' : '登录已过期，请重新登录或以游客身份浏览'
  }
}, { flush: 'sync', immediate: true })

function selectForVisit(result, id) {
  guestId = id
  serviceAreas.value = { ...result, id, needsSelection: false, notice: '' }
}

export async function refreshServiceAreas(browse = false) {
  if (configurationStatus.value !== 'ready' || savingArea.value || sessionEndReason.value === 'account_changed') return
  if (confirmBrowsing.value && !browse) return
  confirmBrowsing.value = false
  areaError.value = ''
  const current = ++revision
  const personal = signedIn.value
  try {
    const result = await readServiceAreas(personal)
    if (current !== revision) return
    if (!personal && guestId !== null) {
      if (result.areas.some(area => area.id === guestId)) return selectForVisit(result, guestId)
      guestId = null
      result.notice = '上次所选地区已暂停预约，请核对服务地点'
    }
    serviceAreas.value = result
  } catch (error) {
    if (current !== revision) return
    if (error.appDisabled) return pauseApp()
    serviceAreas.value = null
    areaError.value = error.stage === 'session' || error.statusCode === 401
      ? '登录状态未确认，请重试'
      : error.statusCode === 429 ? '请求过于频繁，请稍后重试' : '暂时无法读取服务地区'
  }
}

export async function chooseServiceArea(snapshot, id) {
  if (configurationStatus.value !== 'ready' || savingArea.value || !snapshot?.canSwitch ||
      serviceAreas.value !== snapshot || !snapshot.areas.some(area => area.id === id)) return
  // 游客只更新本次偏好，在途公共目录仍须核验开放范围和应用状态。
  if (!signedIn.value) return selectForVisit(snapshot, id)
  const current = ++revision
  savingArea.value = true
  try {
    const result = await saveServiceArea(id)
    if (current === revision) serviceAreas.value = result
  } catch (error) {
    if (current !== revision) return
    serviceAreas.value = null
    areaError.value = error.code === 'confirmation_required' ? '登录已恢复，请重新选择地区'
      : error.code === 'area_unavailable' ? '该地区已暂停预约'
      : '切换结果未确认，请核对当前地区'
  } finally {
    if (current === revision) savingArea.value = false
  }
}
